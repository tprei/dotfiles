import type { ExtensionAPI } from "@oh-my-pi/pi-coding-agent";
import type * as Natives from "@oh-my-pi/pi-natives";
import { existsSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { homedir } from "node:os";
import { dirname, join, resolve } from "node:path";

type Analyze = typeof Natives.analyzeBashApproval;
type Zod = ExtensionAPI["zod"];
type Task = { run?: string; parallel?: Record<string, string>; where?: string };
type Match = { root: string; task: string };

const ENVIRONMENT_COMMAND = /^(?:export(?! PATH=\S*$)|source|\.|unset|env) /;
const ASSIGNMENT = /^(?:PATH=\S* )*(?!PATH=)[A-Za-z_]\w*=/;
const SUBSHELL_CD = /\([^()]*\bcd\b/;
const WRAPPER = /^(?:time |timeout (?:-\S+ )*\d\S* )+/;
const LAUNCHER = /^(?:npx |bunx |pnpm exec |(?:\.\/)?node_modules\/\.bin\/)/;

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

async function readTasks(root: string, z: Zod): Promise<Record<string, Task>> {
	const config = z.object({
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
		if (error instanceof SyntaxError || (error instanceof Error && "code" in error)) return {};
		throw error;
	}
	const parsed = config.safeParse(data);
	return parsed.success ? parsed.data.tasks : {};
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

export async function declaredTask(command: string, cwd: string, analyze: Analyze, z: Zod): Promise<Match | undefined> {
	const commands = commandsByDirectory(command, cwd, analyze);
	if (!commands) return;
	for (const root of new Set([...commands.keys()].map(gitRoot))) {
		if (root === undefined) continue;
		let best: Match | undefined;
		let most = 0;
		for (const [task, spec] of Object.entries(await readTasks(root, z))) {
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

export default async function offloadGuard(pi: ExtensionAPI): Promise<void> {
	if (Bun.which("off") === null || !existsSync(join(homedir(), ".config/off/org"))) return;
	const { analyzeBashApproval } = await import("@oh-my-pi/pi-natives");
	pi.on("tool_call", async (event, ctx) => {
		if (event.toolName !== "bash" || typeof event.input.command !== "string") return;
		const cwd = typeof event.input.cwd === "string" ? resolve(ctx.cwd, event.input.cwd) : ctx.cwd;
		const match = await declaredTask(event.input.command, cwd, analyzeBashApproval, pi.zod);
		if (!match) return;
		return {
			block: true,
			reason: `${match.root}/offload.toml declares this as the "${match.task}" task. Run \`off run ${match.task}\` in ${match.root} instead, separately from the rest of this command. Put OFF_LOCAL=1 directly before the declared command to run it on this machine, only when it needs services or files from this machine, when you need the files it writes, or when off itself failed with exit 125.`,
		};
	});
}
