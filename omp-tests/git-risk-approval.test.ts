import { afterEach, beforeEach, describe, expect, setSystemTime, test } from "bun:test";
import type { ExtensionAPI, ExtensionApprovalAnswer, ExtensionApprovalPrompt } from "@oh-my-pi/pi-coding-agent";
import * as parser from "@oh-my-pi/pi-natives";
import { approveGitRisk, bashGitRisk, gitRisk, registerGitRiskApproval } from "../omp/.omp/agent/extensions/git-risk-approval";

type Risk = Parameters<typeof approveGitRisk>[0];
type Approve = NonNullable<Parameters<typeof approveGitRisk>[3]>;

const skipHooksOnly: Risk = { skipHooks: true, forcePush: false };
const forcePushOnly: Risk = { skipHooks: false, forcePush: true };
const skipHooksAndForcePush: Risk = { skipHooks: true, forcePush: true };
const command = "git push --force origin +main";
const cwd = "/work/dotfiles";
const blocked = { block: true, reason: expect.any(String) };

function approver(...answers: ExtensionApprovalAnswer[]) {
	const prompts: ExtensionApprovalPrompt[] = [];
	const approve = async (prompt: ExtensionApprovalPrompt): Promise<ExtensionApprovalAnswer> => {
		prompts.push(prompt);
		const answer = answers.shift();
		if (answer === undefined) throw new Error("unexpected approval prompt");
		return answer;
	};
	return { approve, prompts };
}

type Entry = { customType: string; data: unknown };
type ToolCallHandler = (
	event: { toolName: string; toolCallId: string; input: { command: string } },
	ctx: { cwd: string; hasUI: boolean; ui: { approve?: Approve } },
) => Promise<unknown>;

async function toolCall(ui: { approve?: Approve }, hasUI = true, failing = false) {
	const entries: Entry[] = [];
	const warnings: string[] = [];
	const handlers: ToolCallHandler[] = [];
	const pi = {
		on: (_event: string, handler: ToolCallHandler) => {
			handlers.push(handler);
		},
		appendEntry: (customType: string, data: unknown) => {
			if (failing) throw new Error("writer is frozen");
			entries.push({ customType, data });
		},
		logger: { warn: (text: string) => warnings.push(text) },
	};
	registerGitRiskApproval(pi as unknown as ExtensionAPI, parser);
	const [handler] = handlers;
	if (handler === undefined) throw new Error("no tool_call handler registered");
	const result = await handler({ toolName: "bash", toolCallId: "call-1", input: { command } }, { cwd, hasUI, ui });
	return { result, entries, warnings };
}

test("flags hook skips on commit and push", () => {
	expect(gitRisk(["git", "commit", "--no-verify", "-m", "wip"])).toEqual(skipHooksOnly);
	expect(gitRisk(["git", "commit", "-n", "-m", "wip"])).toEqual(skipHooksOnly);
	expect(gitRisk(["git", "commit", "-nm", "wip"])).toEqual(skipHooksOnly);
	expect(gitRisk(["git", "-C", "repo", "-c", "user.name=x", "commit", "--no-verify"])).toEqual(skipHooksOnly);
	expect(gitRisk(["git", "push", "--no-verify", "origin", "main"])).toEqual(skipHooksOnly);
	expect(gitRisk(["git", "push", "--force-with-lease", "--no-verify", "origin", "feature"])).toEqual(skipHooksOnly);
	expect(gitRisk(["git", "push", "--no-verify", "--force", "origin", "main"])).toEqual(skipHooksAndForcePush);
});

test("flags unconditional force pushes", () => {
	expect(gitRisk(["git", "push", "--force", "origin", "main"])).toEqual(forcePushOnly);
	expect(gitRisk(["git", "push", "-f", "origin", "main"])).toEqual(forcePushOnly);
	expect(gitRisk(["git", "push", "-fu", "origin", "main"])).toEqual(forcePushOnly);
	expect(gitRisk(["git", "push", "origin", "+main"])).toEqual(forcePushOnly);
	expect(gitRisk(["git", "push", "origin", '"+$branch"'])).toEqual(forcePushOnly);
	expect(gitRisk(["git", "push", "--force-with-lease", "origin", "+main"])).toEqual(forcePushOnly);
	expect(gitRisk(["git", "push", "--repo", "backup", "origin", "+feature:refs/heads/feature"])).toEqual(forcePushOnly);
	expect(gitRisk(["git", "push", "--repo=origin", "--force"])).toEqual(forcePushOnly);
	expect(gitRisk(["git", "push", "--", "origin", "+main"])).toEqual(forcePushOnly);
	expect(gitRisk(["git", "push", "--mirror", "origin"])).toEqual(forcePushOnly);
	expect(gitRisk(["git", "push", "--mirro", "origin"])).toEqual(forcePushOnly);
	expect(gitRisk(["git", "push", "--force-with-lease", "--force", "origin", "feature"])).toEqual(forcePushOnly);
});

test("ignores option-like data, quoted text, and non-force operands", () => {
	expect(gitRisk(["git", "status"])).toBeUndefined();
	expect(gitRisk(["git", "commit", "-m", "--no-verify"])).toBeUndefined();
	expect(gitRisk(["git", "commit", "-m", "do not pass --no-verify"])).toBeUndefined();
	expect(gitRisk(["git", "commit", "-m--no-verify"])).toBeUndefined();
	expect(gitRisk(["git", "commit", "-mn"])).toBeUndefined();
	expect(gitRisk(["git", "commit", "-Sn"])).toBeUndefined();
	expect(gitRisk(["git", "commit", "-uno", "-m", "x"])).toBeUndefined();
	expect(gitRisk(["git", "commit", "--", "--no-verify"])).toBeUndefined();
	expect(gitRisk(["git", "push", "-n", "origin", "main"])).toBeUndefined();
	expect(gitRisk(["git", "push", "-o", "--force", "origin", "main"])).toBeUndefined();
	expect(gitRisk(["git", "push", "-o", "-f", "origin", "main"])).toBeUndefined();
	expect(gitRisk(["git", "push", "origin", "main", "--", "--force"])).toBeUndefined();
	expect(gitRisk(["git", "push", "+origin", "main"])).toBeUndefined();
	expect(gitRisk(["git", "push", "--repo", "backup", "+origin", "main"])).toBeUndefined();
	expect(gitRisk(["git", "push", "origin", "main:+feature"])).toBeUndefined();
	expect(gitRisk(["git", "-C", "+repo", "push", "origin", "main"])).toBeUndefined();
	expect(gitRisk(["git", "-C", "--force", "push", "origin", "main"])).toBeUndefined();
});

test("allows ordinary and lease pushes that keep hooks", () => {
	expect(gitRisk(["git", "push", "origin", "main"])).toBeUndefined();
	expect(gitRisk(["git", "push", "--force-with-lease", "origin", "feature"])).toBeUndefined();
	expect(gitRisk(["git", "push", "--force-with-lease=feature", "origin", "feature"])).toBeUndefined();
});

test("authorizes a call only on a literal once answer", async () => {
	const asked = approver("once");
	expect(await approveGitRisk(skipHooksOnly, command, cwd, asked.approve)).toBeUndefined();
	expect(asked.prompts).toHaveLength(1);
});

test("blocks deny, which native cancellation also returns, and every session or reusable grant", async () => {
	const answers: ExtensionApprovalAnswer[] = ["deny", "session", { grant: "folder", always: true }, { grant: "target", always: false }];
	for (const answer of answers) {
		const asked = approver(answer);
		expect(await approveGitRisk(forcePushOnly, command, cwd, asked.approve)).toEqual(blocked);
	}
});

test("asks again on a later call after a once approval", async () => {
	const asked = approver("once", "deny");
	expect(await approveGitRisk(forcePushOnly, command, cwd, asked.approve)).toBeUndefined();
	expect(await approveGitRisk(forcePushOnly, command, cwd, asked.approve)).toEqual(blocked);
	expect(asked.prompts).toHaveLength(2);
});

describe("full Bash commands through the native parser", () => {
	const risky: [string, Risk][] = [
		["git -C repo commit --no-verify -m 'test'", skipHooksOnly],
		["git commit -m '' --no-verify", skipHooksOnly],
		["git commit -nm 'test'", skipHooksOnly],
		["printf 'git commit --no-verify'; (git push --force origin topic)", forcePushOnly],
		["git push origin +HEAD:refs/heads/topic", forcePushOnly],
		["git push --force-with-lease --no-verify origin HEAD", skipHooksOnly],
		["printf '%s' \"$(git push --force origin topic)\"", forcePushOnly],
		["/usr/bin/git push -f origin topic", forcePushOnly],
		["git push >/tmp/push.log --force origin main", forcePushOnly],
		["git commit -m x 2>&1 --no-verify", skipHooksOnly],
		["time git push -f origin main", forcePushOnly],
		["for b in a b; do git push -f origin \"$b\"; done", forcePushOnly],
		["git commit --no-verify -m x && git push -f", skipHooksAndForcePush],
	];
	const safe = [
		"git commit -m '--no-verify'",
		"git commit -m 'mentions --no-verify (no hook bypass)'",
		"git commit -mn",
		"git status && git push --force-with-lease origin HEAD",
		"printf 'git commit --no-verify'; git push --force-with-lease origin HEAD",
		"git commit -m 'fix; git push -f' >/tmp/log",
		"git push --force-with-lease origin HEAD >/tmp/log 2>&1",
		"git commit -m \"$(cat <<'EOF'\nfix: thing\n\nbody --no-verify -n\nEOF\n)\"",
		"git commit -F - <<'EOF'\nmsg --no-verify\nEOF",
		"for b in a b; do git push origin \"$b\"; done",
		"while read -r sha; do git show \"$sha\"; done < <(git rev-list HEAD)",
		"if git diff --quiet; then git commit -am x; fi",
		"git log --oneline | while read -r l; do echo \"$l\"; done",
		"git push origin \"$(git branch --show-current)\"",
		"echo 'unbalanced",
	];

	test.each(risky)("flags %p", async (command, risk) => {
		expect(await bashGitRisk(command, parser)).toEqual(risk);
	});

	test.each(safe)("allows %p", async (command) => {
		expect(await bashGitRisk(command, parser)).toBeUndefined();
	});

	test("refuses unparseable Bash that mentions git", async () => {
		expect(await bashGitRisk("git commit -m 'unbalanced", parser)).toBe("unparsed");
	});
});

test("blocks when no approval dialog is available", async () => {
	expect(await approveGitRisk(skipHooksOnly, command, cwd, undefined)).toEqual(blocked);
});

test("blocks when the dialog throws", async () => {
	const approve = async (): Promise<ExtensionApprovalAnswer> => {
		throw new Error("dialog failed");
	};
	expect(await approveGitRisk(skipHooksOnly, command, cwd, approve)).toEqual(blocked);
});

test("shows the full command and cwd and offers only once and deny", async () => {
	const asked = approver("once");
	await approveGitRisk(forcePushOnly, command, cwd, asked.approve);
	expect(asked.prompts).toEqual([{ full: expect.stringContaining(command), compact: expect.any(String) }]);
	expect(asked.prompts[0]?.full).toContain(cwd);
});

describe("approval journal", () => {
	const action = "Force-push without a lease";
	const requested = {
		customType: "tool_approval_requested",
		data: { toolCallId: "call-1", toolName: "bash", approvalMode: "always-ask", reason: action, requestedAt: "2026-06-01T12:00:00.000Z" },
	};

	beforeEach(() => setSystemTime(new Date("2026-06-01T12:00:00.000Z")));
	afterEach(() => setSystemTime());

	test("requests before the dialog opens and resolves after it answers", async () => {
		const { result, entries } = await toolCall({
			approve: async () => {
				setSystemTime(new Date("2026-06-01T12:00:05.000Z"));
				return "once";
			},
		});
		expect(result).toBeUndefined();
		expect(entries).toEqual([
			requested,
			{ customType: "tool_approval_resolved", data: { toolCallId: "call-1", toolName: "bash", approved: true, reason: action, by: "local", resolvedAt: "2026-06-01T12:00:05.000Z" } },
		]);
	});

	test("records a denial as not approved", async () => {
		const { result, entries } = await toolCall(approver("deny"));
		expect(result).toEqual(blocked);
		expect(entries).toEqual([
			requested,
			{ customType: "tool_approval_resolved", data: { toolCallId: "call-1", toolName: "bash", approved: false, reason: action, by: "local", resolvedAt: "2026-06-01T12:00:00.000Z" } },
		]);
	});

	test("records a dialog that throws as not approved", async () => {
		const { result, entries } = await toolCall({
			approve: async () => {
				throw new Error("dialog failed");
			},
		});
		expect(result).toEqual(blocked);
		expect(entries).toEqual([
			requested,
			{ customType: "tool_approval_resolved", data: { toolCallId: "call-1", toolName: "bash", approved: false, reason: action, by: "local", resolvedAt: "2026-06-01T12:00:00.000Z" } },
		]);
	});

	test("a journal that cannot be written changes no answer", async () => {
		const allowed = await toolCall(approver("once"), true, true);
		expect(allowed.result).toBeUndefined();
		expect(allowed.warnings).toEqual([
			"git-risk-approval: could not write tool_approval_requested",
			"git-risk-approval: could not write tool_approval_resolved",
		]);
		expect((await toolCall(approver("deny"), true, true)).result).toEqual(blocked);
	});

	test("records nothing when no dialog is available", async () => {
		const asked = approver("once");
		const { result, entries } = await toolCall(asked, false);
		expect(result).toEqual(blocked);
		expect(asked.prompts).toEqual([]);
		expect(entries).toEqual([]);
	});
});
