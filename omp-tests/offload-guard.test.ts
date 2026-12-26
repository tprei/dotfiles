import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import * as z from "@oh-my-pi/omptype/zod";
import { analyzeBashApproval } from "@oh-my-pi/pi-natives";
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { homedir } from "node:os";
import { join } from "node:path";
import { declaredTask, heavyCommand, smallMachine } from "../omp/.omp/agent/extensions/offload-guard";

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
let limited: string;
let alwaysHere: string;
let invalid: string;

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
	limited = await repo(`sprites_up_to_gb = 16\n${OFFLOAD}`);
	alwaysHere = await repo(`sprites_up_to_gb = 0\n${OFFLOAD}`);
	invalid = await repo(`sprites_up_to_gb = -1\n${OFFLOAD}`);
	unreadable = await repo();
	await mkdir(join(unreadable, "offload.toml"));
});

afterAll(async () => {
	for (const directory of [root, plain, broken, unreadable, limited, alwaysHere, invalid]) await rm(directory, { recursive: true });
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

describe("commands a small machine doesn't run directly", () => {
	const kindOf = (command: string) => heavyCommand(command, "/work", analyzeBashApproval)?.kind;

	test.each([
		["npx vitest run src/money.test.ts", "check"],
		["OFF_LOCAL=1 npx vitest run", "check"],
		["export API=http://localhost; npx vitest run", "check"],
		["cd web && npm run lint 2>&1 | tail -20", "check"],
		["(cd web && npx tsc --noEmit)", "check"],
		["log=$(mktemp); { ./check.sh; } > \"$log\" 2>&1", "check"],
		["bash check.sh", "check"],
		["pnpm exec tsc -p tsconfig.app.json --noEmit", "check"],
		["node node_modules/.bin/eslint --max-warnings 0 src", "check"],
		["timeout 600 ./node_modules/.bin/vitest run", "check"],
		["uv run --with pytest pytest -q tests", "check"],
		[".venv/bin/python -m pytest -q", "check"],
		["npm test", "check"],
		["pnpm --filter web test", "check"],
		["just check", "check"],
		["cargo test", "check"],
		["pnpm --filter web exec tsc --noEmit", "check"],
		["npm exec -- tsc --noEmit", "check"],
		["npx vitest@latest run", "check"],
		["npx -p typescript tsc --noEmit", "check"],
		["node --test", "check"],
		["pnpm verify:fast", "check"],
		["just ci", "check"],
		["uvx mypy@2.4.1 --strict src", "check"],
		["uv run --python 3.12 --no-project -m unittest discover", "check"],
		["make -j8", "check"],
		["cmake --build build -j 8", "check"],
		["cargo +nightly test", "check"],
		["go -C web test ./...", "check"],
		["bash -c \"npm test\"", "check"],
		["env -i PATH=/usr/bin npm test", "check"],
		["timeout -k 5 60 npm test", "check"],
		["docker container run --rm alpine true", "docker"],
		["docker image build .", "docker"],
		["docker --context orbstack run alpine", "docker"],
		["docker run --rm alpine uname --version", "docker"],
		["orb", "docker"],
		["docker run --rm mcr.microsoft.com/playwright:v1.60.0-noble true", "docker"],
		["docker compose -f dev.yml up -d", "docker"],
		["orb start 2>&1 | tail -2; docker info", "docker"],
		["npx supabase start", "docker"],
		["open -a OrbStack", "docker"],
	] as const)("%s", (command, kind) => {
		expect(kindOf(command)).toBe(kind);
	});

	test.each([
		"off run check",
		"off exec -- 'npx vitest run src/money.test.ts'",
		"off local -- 'npx vitest run'",
		"off local -- docker run --rm alpine true",
		"on oracle 'npm test'",
		"npm run dev",
		"npm ci",
		"npx vitest --version",
		"docker ps",
		"docker stop web",
		"orb stop",
		"echo 'npm test'",
		"git commit -m 'npm test passes'",
		"rg vitest package.json",
		"cat check.sh",
		"node scripts/report.mjs",
		"tsc -v",
		"xcodebuild -list",
		"docker buildx ls",
		"docker compose logs -f build",
		"./gradlew tasks",
		"npm -g ls eslint",
		"pnpm -r why eslint",
		"npm install eslint",
		"npx playwright install chromium",
		"npx biome format --write a.ts",
		"bun scripts/build-index.ts",
		"make clean",
		"pytest --version",
		"orb list",
		"uvx ruff check .",
	])("allows %s", command => {
		expect(kindOf(command)).toBeUndefined();
	});

	test("names the directory the command would run in", () => {
		expect(heavyCommand("cd web && npm test", "/work", analyzeBashApproval)).toEqual({ kind: "check", directory: "/work/web" });
		expect(heavyCommand('cd "$HOME/app" && npm test', "/work", analyzeBashApproval)?.directory).toBe(join(homedir(), "app"));
		expect(heavyCommand("cd $APP && npm test", "/work", analyzeBashApproval)).toEqual({ kind: "check", directory: undefined });
	});
});

describe("machine size", () => {
	const GB = 1024 ** 3;

	test("8 GB or less is always small, and a repo can raise the limit", async () => {
		expect(await smallMachine(root, z, 8 * GB)).toBe(true);
		expect(await smallMachine(root, z, 16 * GB)).toBe(false);
		expect(await smallMachine(undefined, z, 8 * GB)).toBe(true);
		expect(await smallMachine(broken, z, 8 * GB)).toBe(true);
		expect(await smallMachine(alwaysHere, z, 8 * GB)).toBe(true);
		expect(await smallMachine(invalid, z, 8 * GB)).toBe(true);
		expect(await smallMachine(join(limited, "extension"), z, 16 * GB)).toBe(true);
		expect(await smallMachine(limited, z, 64 * GB)).toBe(false);
	});

	test("declared tasks run directly on machines above the repo's limit", async () => {
		const task = async (cwd: string, memory: number) =>
			(await declaredTask("npx vitest run", cwd, analyzeBashApproval, z, memory))?.task;
		expect(await task(limited, 16 * GB)).toBe("test");
		expect(await task(limited, 64 * GB)).toBeUndefined();
		expect(await task(root, 64 * GB)).toBe("test");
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
