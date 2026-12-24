import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import * as z from "@oh-my-pi/omptype/zod";
import { analyzeBashApproval } from "@oh-my-pi/pi-natives";
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { declaredTask } from "../omp/.omp/agent/extensions/offload-guard";

const OFFLOAD = `
version = 1
[tasks.check.parallel]
typecheck = "npx tsc --noEmit"
lint = "npm run lint"
test = "npx vitest run"
[tasks.test]
run = "npx vitest run"
[tasks.extension]
run = "cd extension && npm run build"
[tasks.verify]
run = "git init -q && git add -A && pnpm check"
[tasks.config]
run = "just config-check"
where = "local"
`;

let root: string;
let plain: string;
let broken: string;
let unreadable: string;

async function repo(offload?: string): Promise<string> {
	const directory = await mkdtemp("/tmp/omp-offload-guard-test-");
	await mkdir(join(directory, ".git"));
	await mkdir(join(directory, "extension"));
	if (offload !== undefined) await writeFile(join(directory, "offload.toml"), offload);
	return directory;
}

beforeAll(async () => {
	root = await repo(OFFLOAD);
	plain = await repo();
	broken = await repo("[tasks.test\nrun = ");
	unreadable = await repo();
	await mkdir(join(unreadable, "offload.toml"));
});

afterAll(async () => {
	for (const directory of [root, plain, broken, unreadable]) await rm(directory, { recursive: true });
});

const taskFor = async (command: string, cwd = root) => (await declaredTask(command, cwd, analyzeBashApproval, z))?.task;

describe("commands a declared task covers", () => {
	test.each([
		["npx vitest run", "test"],
		["npx vitest run 2>&1 | tail -20; echo \"exit $?\"", "test"],
		["timeout 600 ./node_modules/.bin/vitest run > /tmp/test.log 2>&1", "test"],
		["npx tsc --noEmit && npx vitest run", "test"],
		["log=$(mktemp /tmp/check.XXXXXX); { npx vitest run; } > \"$log\" 2>&1; echo \"exit $? $log\"", "test"],
		["ROOT=/tmp/x; npx vitest run && ls $ROOT", "test"],
		["export PATH=\"$HOME/node/bin:$PATH\"; npx vitest run", "test"],
		["PATH=/opt/node/bin:$PATH npx vitest run", "test"],
		["npx tsc --noEmit; npm run lint; npx vitest run", "check"],
		["cd extension && npm run build", "extension"],
		["pnpm check", "verify"],
	])("%s", async (command, task) => {
		expect(await taskFor(command)).toBe(task);
	});

	test("found from another directory, with the repo to run it in", async () => {
		expect(await declaredTask(`cd ${root} && npx vitest run`, "/tmp", analyzeBashApproval, z)).toEqual({ root, task: "test" });
		expect(await taskFor("cd .. && npx vitest run", join(root, "extension"))).toBe("test");
		expect(await taskFor("npm run build", join(root, "extension"))).toBe("extension");
	});
});

describe("commands that stay on this machine", () => {
	test.each([
		["one step of a larger task", "npx tsc --noEmit"],
		["selected test files", "npx vitest run src/money.test.ts"],
		["another test config", "npx vitest run --config vitest.integration.config.mts"],
		["a task declared local", "just config-check"],
		["offload itself", "off run test"],
		["a sourced environment", ". ./.env.sh && npx vitest run"],
		["an exported variable", "export API=http://localhost; npx vitest run"],
		["a variable on the command", "OFF_LOCAL=1 npx vitest run"],
		["a variable next to PATH", "PATH=/opt/node/bin:$PATH OFF_LOCAL=1 npx vitest run"],
		["an exported variable next to PATH", "export PATH=/opt/node/bin:$PATH API=http://localhost; npx vitest run"],
		["a variable inside a loop", "for i in 1 2; do OFF_LOCAL=1 npx vitest run; done"],
		["a computed variable on the command", "KEY=$(cat key.txt) npx vitest run > /tmp/out.log 2>&1"],
		["a directory change inside a subshell", "(cd extension && ls) && npm run build"],
		["a move to the home directory", "cd && npx vitest run"],
		["a mention in text", "echo 'npx vitest run'"],
		["the same script in another directory", "npm run build"],
		["a directory only the shell knows", "cd $APP && npx vitest run"],
		["shell the parser rejects", "npx vitest run ) ("],
	])("%s", async (_, command) => {
		expect(await taskFor(command)).toBeUndefined();
	});

	test("repos without offload tasks, or with a broken offload.toml", async () => {
		expect(await taskFor("npx vitest run", plain)).toBeUndefined();
		expect(await taskFor("npx vitest run", broken)).toBeUndefined();
		expect(await taskFor("npx vitest run", unreadable)).toBeUndefined();
		expect(await taskFor("npx vitest run", "/")).toBeUndefined();
	});
});
