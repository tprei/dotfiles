import type { ExtensionAPI, ExtensionApprovalAnswer, ExtensionApprovalPrompt } from "@oh-my-pi/pi-coding-agent";
import { basename } from "node:path";

export type GitRisk = { skipHooks: boolean; forcePush: boolean };

type Block = { block: true; reason: string };
type Approve = (prompt: ExtensionApprovalPrompt) => Promise<ExtensionApprovalAnswer>;

const GLOBAL_VALUES: Record<string, true> = {
	"-C": true,
	"-c": true,
	"--git-dir": true,
	"--work-tree": true,
	"--namespace": true,
	"--super-prefix": true,
	"--config-env": true,
};
const COMMIT_VALUES: Record<string, true> = {
	"--message": true,
	"--file": true,
	"--reuse-message": true,
	"--reedit-message": true,
	"--template": true,
	"--author": true,
	"--date": true,
	"--cleanup": true,
	"--fixup": true,
	"--squash": true,
	"--trailer": true,
	"--pathspec-from-file": true,
};
const PUSH_VALUES: Record<string, true> = {
	"--push-option": true,
	"--repo": true,
	"--receive-pack": true,
	"--exec": true,
	"--recurse-submodules": true,
};
const COMMAND_PATTERNS = ["$CMD $$$ARGS"];
const PARSE_BLOCK: Block = {
	block: true,
	reason: "OMP could not inspect the Bash arguments for Git approval. Run the Git command separately.",
};

export function gitRisk(argv: readonly string[]): GitRisk | undefined {
	let index = 0;
	if (argv[index] === "command") {
		index++;
		if (argv[index] === "--") index++;
	}
	const executable = argv[index];
	if (executable === undefined) return;
	const name = basename(executable);
	if (name !== "git" && name !== "git.exe") return;
	for (index++; index < argv.length && argv[index].startsWith("-"); index++) {
		if (Object.hasOwn(GLOBAL_VALUES, argv[index])) index++;
	}
	const verb = argv[index];
	if (verb !== "commit" && verb !== "push") return;
	const longValues = verb === "commit" ? COMMIT_VALUES : PUSH_VALUES;
	const shortValues = verb === "commit" ? "mFCct" : "o";
	let skipHooks = false;
	let forcePush = false;
	let options = true;
	let remoteSeen = false;
	for (index++; index < argv.length; index++) {
		const arg = argv[index];
		if (options && arg === "--") {
			if (verb === "commit") break;
			options = false;
		} else if (options && arg.startsWith("--")) {
			if (Object.hasOwn(longValues, arg)) index++;
			else if (arg.startsWith("--no-ver") && "--no-verify".startsWith(arg)) skipHooks = true;
			else if (verb === "push" && (arg === "--force" || arg === "--mirror")) forcePush = true;
		} else if (options && arg.startsWith("-") && arg.length > 1) {
			for (let short = 1; short < arg.length; short++) {
				const flag = arg[short];
				if (shortValues.includes(flag)) {
					if (short === arg.length - 1) index++;
					break;
				}
				if (verb === "commit" && flag === "S") break;
				if (verb === "commit" && flag === "n") skipHooks = true;
				if (verb === "push" && flag === "f") forcePush = true;
			}
		} else if (verb === "push") {
			if (remoteSeen && (arg.startsWith("+") || arg.startsWith('"+'))) forcePush = true;
			remoteSeen = true;
		}
	}
	if (skipHooks || forcePush) return { skipHooks, forcePush };
}

export async function approveGitRisk(risk: GitRisk, command: string, cwd: string, approve: Approve | undefined): Promise<Block | undefined> {
	let action = "Force-push without a lease";
	let alternative = "Use --force-with-lease for a branch you own.";
	if (risk.skipHooks) {
		action = "Skip Git hooks";
		alternative = "Keep hooks enabled and fix any checks that fail.";
		if (risk.forcePush) {
			action += " and force-push without a lease";
			alternative += " Use --force-with-lease for a branch you own.";
		}
	}
	const reason = `Git approval required: ${action}. ${alternative}`;
	if (approve === undefined) return { block: true, reason: `${reason} This session has no approval dialog.` };
	try {
		const compact = `${action}?\nCommand: ${JSON.stringify(command)}`;
		const full = `${compact}\nWorking directory: ${JSON.stringify(cwd)}`;
		if (await approve({ full, compact }) === "once") return;
	} catch {
		return { block: true, reason: `${reason} The approval dialog did not complete.` };
	}
	return { block: true, reason };
}

export default async function gitRiskApproval(pi: ExtensionAPI): Promise<void> {
	const { analyzeBashApproval, astMatch } = await import("@oh-my-pi/pi-natives");
	pi.on("tool_call", async (event, ctx) => {
		if (event.toolName !== "bash" || typeof event.input.command !== "string") return;
		const command = event.input.command;
		let skipHooks = false;
		let forcePush = false;
		const limit = 128;
		try {
			for (let offset = 0, total = limit; offset < total; offset += limit) {
				const result = await astMatch({ source: command, lang: "bash", patterns: COMMAND_PATTERNS, limit, offset });
				if (result.parseErrors?.length) return PARSE_BLOCK;
				total = result.totalMatches;
				for (const match of result.matches) {
					const { single } = analyzeBashApproval(match.text);
					if (!single) continue;
					const found = gitRisk(single.argv);
					if (!found) continue;
					skipHooks ||= found.skipHooks;
					forcePush ||= found.forcePush;
				}
				if (skipHooks && forcePush) break;
			}
		} catch {
			return PARSE_BLOCK;
		}
		if (skipHooks || forcePush) {
			const approve = ctx.hasUI ? ctx.ui.approve?.bind(ctx.ui) : undefined;
			return approveGitRisk({ skipHooks, forcePush }, command, ctx.cwd, approve);
		}
	});
}
