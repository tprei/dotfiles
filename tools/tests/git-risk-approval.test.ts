import { expect, test } from "bun:test";
import type { ExtensionApprovalAnswer, ExtensionApprovalPrompt } from "@oh-my-pi/pi-coding-agent";
import { approveGitRisk, gitRisk } from "../../omp/.omp/agent/extensions/git-risk-approval";

type Risk = Parameters<typeof approveGitRisk>[0];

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
