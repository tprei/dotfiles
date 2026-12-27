import type { ExtensionAPI, ExtensionApprovalAnswer, ExtensionApprovalPrompt } from "@oh-my-pi/pi-coding-agent";
import type * as Natives from "@oh-my-pi/pi-natives";
import { basename } from "node:path";

export type GitRisk = { skipHooks: boolean; forcePush: boolean };
export type BashParser = Pick<typeof Natives, "analyzeBashApproval" | "astMatch">;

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
			else if (verb === "push" && (arg === "--force" || (arg.length >= 3 && "--mirror".startsWith(arg)))) forcePush = true;
		} else if (options && arg.startsWith("-") && arg.length > 1) {
			for (let short = 1; short < arg.length; short++) {
				const flag = arg[short];
				if (shortValues.includes(flag)) {
					if (short === arg.length - 1) index++;
					break;
				}
				if (verb === "commit" && (flag === "S" || flag === "u")) break;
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

function describeRisk(risk: GitRisk): { action: string; alternative: string } {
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
	return { action, alternative };
}

export async function approveGitRisk(risk: GitRisk, command: string, cwd: string, approve: Approve | undefined): Promise<Block | undefined> {
	const { action, alternative } = describeRisk(risk);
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

function recordApproval(pi: ExtensionAPI, toolCallId: string, reason: string, approve: Approve): Approve {
	const append = (customType: string, data: Record<string, unknown>): void => {
		try {
			pi.appendEntry(customType, { toolCallId, toolName: "bash", reason, ...data });
		} catch (error) {
			pi.logger.warn(`git-risk-approval: could not write ${customType}`, { error });
		}
	};
	return async (prompt) => {
		append("tool_approval_requested", { approvalMode: "always-ask", requestedAt: new Date().toISOString() });
		let approved = false;
		try {
			const answer = await approve(prompt);
			approved = answer === "once";
			return answer;
		} finally {
			append("tool_approval_resolved", { approved, by: "local", resolvedAt: new Date().toISOString() });
		}
	};
}

export async function bashGitRisk(command: string, parser: BashParser): Promise<GitRisk | "unparsed" | undefined> {
	const unparsed = /\bgit\b/.test(command) ? "unparsed" : undefined;
	let skipHooks = false;
	let forcePush = false;
	const exact = new Set<string>();
	const limit = 128;
	try {
		const whole = parser.analyzeBashApproval(command);
		if (!whole.valid || whole.restrictionIncomplete) return unparsed;
		for (let offset = 0, total = limit; offset < total; offset += limit) {
			const result = await parser.astMatch({ source: command, lang: "bash", patterns: COMMAND_PATTERNS, limit, offset });
			if (result.parseErrors?.length) return unparsed;
			total = result.totalMatches;
			for (const match of result.matches) {
				const argv = parser.analyzeBashApproval(match.text).single?.argv;
				if (!argv) continue;
				exact.add(argv.join(" "));
				const found = gitRisk(argv);
				if (!found) continue;
				skipHooks ||= found.skipHooks;
				forcePush ||= found.forcePush;
			}
		}
		for (const segment of whole.restrictionSegments) {
			if (exact.has(segment)) continue;
			const argv = parser.analyzeBashApproval(segment).single?.argv;
			const found = argv && gitRisk(argv);
			if (!found) continue;
			skipHooks ||= found.skipHooks;
			forcePush ||= found.forcePush;
		}
	} catch {
		return unparsed;
	}
	if (skipHooks || forcePush) return { skipHooks, forcePush };
}

export function registerGitRiskApproval(pi: ExtensionAPI, parser: BashParser): void {
	pi.on("tool_call", async (event, ctx) => {
		if (event.toolName !== "bash" || typeof event.input.command !== "string") return;
		const command = event.input.command;
		const risk = await bashGitRisk(command, parser);
		if (risk === "unparsed") return PARSE_BLOCK;
		if (!risk) return;
		const approve = ctx.hasUI ? ctx.ui.approve?.bind(ctx.ui) : undefined;
		const recorded = approve && recordApproval(pi, event.toolCallId, describeRisk(risk).action, approve);
		return approveGitRisk(risk, command, ctx.cwd, recorded);
	});
}

export default async function gitRiskApproval(pi: ExtensionAPI): Promise<void> {
	registerGitRiskApproval(pi, await import("@oh-my-pi/pi-natives"));
}
