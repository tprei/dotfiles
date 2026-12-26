import type { ExtensionAPI } from "@oh-my-pi/pi-coding-agent";
import type * as Natives from "@oh-my-pi/pi-natives";
import { existsSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { homedir, totalmem } from "node:os";
import { basename, dirname, join, resolve } from "node:path";
import { findProgram } from "../lib/user-path";

// off's local.py has the same limit.
const SMALL_MACHINE_GB = 8;

type Analyze = typeof Natives.analyzeBashApproval;
type Zod = ExtensionAPI["zod"];
type Task = { run?: string; parallel?: Record<string, string>; where?: string };
type Config = { tasks: Record<string, Task>; sprites_up_to_gb?: number };
type Match = { root: string; task: string };
type Kind = "check" | "docker";
type Heavy = { kind: Kind; directory: string | undefined };

const ENVIRONMENT_COMMAND = /^(?:export(?! PATH=\S*$)|source|\.|unset|env) /;
const ASSIGNMENT = /^(?:PATH=\S* )*(?!PATH=)[A-Za-z_]\w*=/;
const SUBSHELL_CD = /\([^()]*\bcd\b/;
const WRAPPER = /^(?:time |timeout (?:-\S+ )*\d\S* )+/;
const LAUNCHER = /^(?:npx |bunx |pnpm exec |(?:\.\/)?node_modules\/\.bin\/)/;

const ASSIGNED = /^[A-Za-z_]\w*=/;
const QUERY = /^(?:-[vVh]|--?version|--?list|--help)$/;
const VALUE_OPTION =
	/^(?:-[CFHcfgknpsuw]|--(?:config|context|cwd|dir|directory|env-file|extra|file|filter|group|host|kill-after|package|prefix|profile|project|project-directory|project-name|python|signal|with|with-editable|with-requirements|workspace))$/;
const WRAPPER_TOOL = /^(?:env|command|exec|nohup|time|nice|caffeinate)$/;
const SHELL = /^(?:bash|sh|zsh)$/;
const PACKAGE_MANAGER = /^(?:npm|pnpm|yarn|bun)$/;
const PACKAGE_RUNNER = /^(?:npx|bunx|uvx)$/;
const CHECK_NAME = /(?:^|[:_-])(?:tests?|lint|build|check|typecheck|tsc|e2e|ci|verify)(?:[:_-]|$)/;
const CHECK_TOOL =
	/^(?:tsc|vue-tsc|vitest|jest|mocha|ava|eslint|svelte-check|webpack|pytest|mypy|pyright|tox|nox|ctest|cypress|ninja|make|mvn|xcodebuild|check\.sh)$/;
const CHECK_SUBCOMMANDS: Record<string, RegExp> = {
	playwright: /^test$/,
	biome: /^(?:check|lint|ci)$/,
	vite: /^build$/,
	next: /^(?:build|lint)$/,
	astro: /^(?:build|check)$/,
	turbo: CHECK_NAME,
	nx: CHECK_NAME,
	just: CHECK_NAME,
	gradle: /test|lint|build|check|assemble/i,
	gradlew: /test|lint|build|check|assemble/i,
	cargo: /^(?:build|test|check|clippy|bench|nextest)$/,
	go: /^(?:build|test|vet)$/,
	swift: /^(?:build|test)$/,
	deno: /^(?:test|check|lint|bench|compile)$/,
	dotnet: /^(?:build|test)$/,
};
const MAKE_CHORE = /^(?:clean|distclean|install|help)$/;
const PYTHON = /^python[\d.]*$/;
const PYTHON_CHECK = /(?:^| )-m (?:pytest|mypy|pyright|unittest)(?: |$)/;
const DOCKER_WORK = /^(?:run|build|bake|start|restart|create|up|watch)$/;
const DOCKER_GROUP = /^(?:container|image|buildx|compose)$/;

function commandsByDirectory(command: string, start: string, analyze: Analyze): Map<string, Set<string>> | undefined {
	if (SUBSHELL_CD.test(command)) return;
	const { valid, restrictionIncomplete, restrictionSegments } = analyze(command);
	if (!valid || restrictionIncomplete) return;
	const setsEnvironment = restrictionSegments.some(
		segment =>
			ENVIRONMENT_COMMAND.test(segment) ||
			(ASSIGNMENT.test(segment) && restrictionSegments.some(command => segment.endsWith(` ${command}`))),
	);
	if (setsEnvironment) return;
	const commands = new Map<string, Set<string>>();
	let directory = start;
	for (const segment of restrictionSegments) {
		const target = segment === "cd" ? "~" : /^cd (.+)$/.exec(segment)?.[1];
		if (target === undefined) {
			const known = commands.get(directory) ?? new Set();
			commands.set(directory, known.add(segment.replace(WRAPPER, "").replace(LAUNCHER, "")));
		} else if (target === "-" || /[$`*]/.test(target)) {
			return;
		} else {
			directory = resolve(directory, target.replace(/^~(?=\/|$)/, homedir()));
		}
	}
	return commands;
}

function gitRoot(directory: string): string | undefined {
	for (let current = directory; ; current = dirname(current)) {
		if (existsSync(join(current, ".git"))) return current;
		if (current === dirname(current)) return;
	}
}

async function readConfig(root: string, z: Zod): Promise<Config> {
	const config = z.object({
		sprites_up_to_gb: z.number().int().min(0).max(4096).optional(),
		tasks: z.record(
			z.string(),
			z.object({
				run: z.string().optional(),
				parallel: z.record(z.string(), z.string()).optional(),
				where: z.string().optional(),
			}),
		),
	});
	let data: unknown;
	try {
		data = Bun.TOML.parse(await readFile(join(root, "offload.toml"), "utf8"));
	} catch (error) {
		if (error instanceof SyntaxError || (error instanceof Error && "code" in error)) return { tasks: {} };
		throw error;
	}
	const parsed = config.safeParse(data);
	return parsed.success ? parsed.data : { tasks: {} };
}

/** Whether checks in `directory` can freeze this machine. A repo's `sprites_up_to_gb` can raise the limit but not lower it. */
export async function smallMachine(directory: string | undefined, z: Zod, memory = totalmem()): Promise<boolean> {
	const root = directory === undefined ? undefined : gitRoot(directory);
	const limit = root === undefined ? undefined : (await readConfig(root, z)).sprites_up_to_gb;
	return memory <= Math.max(SMALL_MACHINE_GB, limit ?? 0) * 1024 ** 3;
}

function coveredCommands(task: Task, root: string, commands: Map<string, Set<string>>, analyze: Analyze): number {
	let covered = 0;
	for (const line of task.run === undefined ? Object.values(task.parallel ?? {}) : [task.run]) {
		const required = commandsByDirectory(line, root, analyze);
		if (!required) return 0;
		for (const [directory, texts] of required) {
			for (const text of texts) {
				if (text.startsWith("git ")) continue;
				if (!commands.get(directory)?.has(text)) return 0;
				covered++;
			}
		}
	}
	return covered;
}

export async function declaredTask(
	command: string,
	cwd: string,
	analyze: Analyze,
	z: Zod,
	memory = totalmem(),
): Promise<Match | undefined> {
	const commands = commandsByDirectory(command, cwd, analyze);
	if (!commands) return;
	for (const root of new Set([...commands.keys()].map(gitRoot))) {
		if (root === undefined) continue;
		const { tasks, sprites_up_to_gb: limit } = await readConfig(root, z);
		if (limit !== undefined && memory > limit * 1024 ** 3) continue;
		let best: Match | undefined;
		let most = 0;
		for (const [task, spec] of Object.entries(tasks)) {
			if (spec.where === "local") continue;
			const covered = coveredCommands(spec, root, commands, analyze);
			if (covered > most) {
				most = covered;
				best = { root, task };
			}
		}
		if (best) return best;
	}
}

function shellWords(text: string): string[] {
	return (text.match(/(?:"[^"]*"|'[^']*'|[^\s"'])+/g) ?? []).map(word => word.replace(/"([^"]*)"|'([^']*)'/g, "$1$2"));
}

function afterOptions(words: string[]): string[] {
	let index = 0;
	while (words[index]?.startsWith("-") || words[index]?.startsWith("+")) {
		index += VALUE_OPTION.test(words[index]) ? 2 : 1;
	}
	return words.slice(index);
}

function dockerWork(args: string[]): boolean {
	const [first = "", ...rest] = afterOptions(args);
	return DOCKER_WORK.test(DOCKER_GROUP.test(first) ? (afterOptions(rest)[0] ?? "") : first);
}

function packageScriptIsCheck(manager: string, args: string[]): boolean {
	const [first = "", second = ""] = args;
	if (first === "t") return true;
	const script = first === "run" || first === "run-script" ? second : manager === "npm" && first !== "test" ? "" : first;
	return !/[./]/.test(script) && CHECK_NAME.test(script);
}

function workKind(words: string[], analyze: Analyze): Kind | undefined {
	const [head, ...args] = words;
	if (head === undefined) return;
	if (ASSIGNED.test(head)) return workKind(args, analyze);
	const tool = basename(head).replace(/(?<=.)@.*$/, "");
	const positionals = afterOptions(args);
	if (WRAPPER_TOOL.test(tool)) return workKind(positionals, analyze);
	if (tool === "timeout") return workKind(positionals.slice(1), analyze);
	if (SHELL.test(tool)) {
		const script = args.findIndex(arg => /^-\w*c$/.test(arg));
		if (script === -1) return workKind(positionals, analyze);
		return heavyCommand(args.slice(script + 1).join(" "), "/", analyze)?.kind;
	}
	if (PACKAGE_RUNNER.test(tool)) return workKind(positionals, analyze);
	if (tool === "uv" && args[0] === "run") {
		return PYTHON_CHECK.test(args.join(" ")) ? "check" : workKind(afterOptions(args.slice(1)), analyze);
	}
	if (tool === "docker" || tool === "docker-compose") return dockerWork(args) ? "docker" : undefined;
	if (tool === "orb" || tool === "orbctl") {
		const starts = args[0] === "start" || args[0] === "restart" || (tool === "orb" && args.length === 0);
		return starts ? "docker" : undefined;
	}
	if (tool === "open") return args.some(arg => arg.includes("OrbStack")) ? "docker" : undefined;
	if (tool === "supabase") {
		return /^(?:start|test|db (?:start|reset))\b/.test(positionals.join(" ")) ? "docker" : undefined;
	}
	if (tool === "node") {
		return args.includes("--test") ? "check" : workKind(/\/\.bin\//.test(positionals[0] ?? "") ? positionals : [], analyze);
	}
	if (PYTHON.test(tool)) return PYTHON_CHECK.test(args.join(" ")) ? "check" : undefined;
	if (args.some(arg => QUERY.test(arg))) return;
	if (PACKAGE_MANAGER.test(tool)) {
		if (["exec", "dlx", "x"].includes(positionals[0] ?? "")) return workKind(afterOptions(positionals.slice(1)), analyze);
		return packageScriptIsCheck(tool, positionals) ? "check" : undefined;
	}
	if (tool === "make" && args.some(arg => MAKE_CHORE.test(arg))) return;
	if (tool === "cmake") return args.includes("--build") ? "check" : undefined;
	return CHECK_TOOL.test(tool) || CHECK_SUBCOMMANDS[tool]?.test(positionals[0] ?? "") ? "check" : undefined;
}

export function heavyCommand(command: string, cwd: string, analyze: Analyze): Heavy | undefined {
	let directory: string | undefined = cwd;
	for (const segment of analyze(command).restrictionSegments) {
		const words = shellWords(segment);
		if (words[0] === "cd") {
			const target = (words[1] ?? "~").replace(/^(?:~|\$HOME|\$\{HOME\})(?=\/|$)/, homedir());
			const known = target !== "-" && !/[$`*]/.test(target);
			directory = known && (directory !== undefined || target.startsWith("/")) ? resolve(directory ?? "/", target) : undefined;
			continue;
		}
		const kind = workKind(words, analyze);
		if (kind !== undefined) return { kind, directory };
	}
}

function smallMachineReason({ kind, directory }: Heavy): string {
	const queue =
		"`off local -- '<command>'`. It runs one heavy command at a time across all sessions and waits for free memory, so give the bash call a timeout of 3600";
	if (kind === "docker") {
		return `This machine is too small to run Docker freely. Prefer CI or a Sprite task. If it has to run here, use ${queue}. Use one worker, pass \`--rm\`, and run \`orb stop\` when you finish.`;
	}
	const root = directory === undefined ? undefined : gitRoot(directory);
	if (directory !== undefined && (root === undefined || !existsSync(join(root, "offload.toml")))) {
		return `This machine is too small to run checks freely, and this repo has no offload.toml. Run it with ${queue}.`;
	}
	return `This machine is too small to run checks freely. In a repo with an offload.toml, run it on a Sprite: \`off run <task> -- <args>\` when a declared task fits (\`off plan\` lists them), otherwise \`off exec -- '<command>'\`. Only when the repo has no offload.toml, the command needs files or services from this machine, or off refused it or failed with exit 125, use ${queue}.`;
}

export default async function offloadGuard(pi: ExtensionAPI): Promise<void> {
	if (findProgram("off") === null || !existsSync(join(homedir(), ".config/off/org"))) return;
	const { analyzeBashApproval } = await import("@oh-my-pi/pi-natives");
	pi.on("tool_call", async (event, ctx) => {
		if (event.toolName !== "bash" || typeof event.input.command !== "string") return;
		const cwd = typeof event.input.cwd === "string" ? resolve(ctx.cwd, event.input.cwd) : ctx.cwd;
		const match = await declaredTask(event.input.command, cwd, analyzeBashApproval, pi.zod);
		if (match) {
			const local = (await smallMachine(match.root, pi.zod))
				? "Use `off local -- '<command>'` to run it on this machine"
				: "Put OFF_LOCAL=1 directly before the declared command to run it on this machine";
			return {
				block: true,
				reason: `${match.root}/offload.toml declares this as the "${match.task}" task. Run \`off run ${match.task}\` in ${match.root} instead, separately from the rest of this command. ${local}, only when it needs services or files from this machine, when you need the files it writes, or when off itself failed with exit 125.`,
			};
		}
		const heavy = heavyCommand(event.input.command, cwd, analyzeBashApproval);
		if (heavy && (await smallMachine(heavy.directory, pi.zod))) return { block: true, reason: smallMachineReason(heavy) };
	});
}
