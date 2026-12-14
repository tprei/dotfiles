import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { mkdtemp, rm } from "node:fs/promises";
import { homedir, tmpdir } from "node:os";
import { join } from "node:path";
import type {
	BashToolResultEvent,
	CustomToolResultEvent,
	EditToolResultEvent,
	ToolResultEvent,
	WriteToolResultEvent,
} from "@oh-my-pi/pi-coding-agent/extensibility/shared-events";
import * as parser from "@oh-my-pi/pi-natives";
import {
	editedPaths,
	formatFindings,
	type Finding,
	langFor,
	LINE_RULES,
	lintFindings,
	LINTERS,
	PATTERN_RULES,
	slopFindings,
	type Lang,
} from "../omp/.omp/agent/extensions/slop-lint";

type EditDetails = NonNullable<EditToolResultEvent["details"]>;

const EXT_BY_LANG: Record<Lang, string> = {
	typescript: "ts",
	tsx: "tsx",
	javascript: "js",
	python: "py",
	bash: "sh",
};

const LINE_SAMPLE_PATHS: Record<string, string | undefined> = {
	"no-python-suppression": "sample.py",
	"no-js-suppression": "sample.ts",
	"no-advisory-gate": ".github/workflows/ci.yml",
};

function editEvent(details: EditDetails): EditToolResultEvent {
	return { type: "tool_result", toolCallId: "e1", toolName: "edit", input: {}, content: [{ type: "text", text: "ok" }], isError: false, details };
}

function writeEvent(inputPath: string): WriteToolResultEvent {
	return { type: "tool_result", toolCallId: "w1", toolName: "write", input: { path: inputPath }, content: [{ type: "text", text: "ok" }], isError: false, details: undefined };
}

function customEvent(toolName: string, details: unknown): CustomToolResultEvent {
	return { type: "tool_result", toolCallId: "c1", toolName, input: {}, content: [{ type: "text", text: "ok" }], isError: false, details };
}

function bashEvent(toolCommands: unknown[]): BashToolResultEvent {
	const details: BashToolResultEvent["details"] = Object.assign({}, { toolCommands });
	return { type: "tool_result", toolCallId: "b1", toolName: "bash", input: { command: "ast_edit …; resolve" }, content: [{ type: "text", text: "ok" }], isError: false, details };
}

const appliedRename = { action: "apply", reason: "ok", sourceToolName: "ast_edit", label: "AST Edit", sourceResultDetails: { applied: true, files: ["src/a.ts", "b.ts"] } };

describe("langFor", () => {
	test("maps extensions to languages", () => {
		expect(langFor("a.ts")).toBe("typescript");
		expect(langFor("a.mts")).toBe("typescript");
		expect(langFor("a.cts")).toBe("typescript");
		expect(langFor("a.tsx")).toBe("tsx");
		expect(langFor("a.js")).toBe("javascript");
		expect(langFor("a.mjs")).toBe("javascript");
		expect(langFor("a.cjs")).toBe("javascript");
		expect(langFor("a.jsx")).toBe("javascript");
		expect(langFor("a.py")).toBe("python");
		expect(langFor("a.pyi")).toBe("python");
		expect(langFor("a.sh")).toBe("bash");
		expect(langFor("a.bash")).toBe("bash");
		expect(langFor("a.md")).toBeUndefined();
	});

	test("linters apply by extension or shebang", () => {
		const ruff = LINTERS.find((linter) => linter.name === "ruff");
		const shellcheck = LINTERS.find((linter) => linter.name === "shellcheck");
		expect(ruff?.applies("a.py", "")).toBe(true);
		expect(ruff?.applies("a.pyi", "")).toBe(true);
		expect(ruff?.applies("a.ts", "")).toBe(false);
		expect(shellcheck?.applies("a.sh", "")).toBe(true);
		expect(shellcheck?.applies("a.bash", "")).toBe(true);
		expect(shellcheck?.applies("run", "#!/bin/sh\nset -eu\n")).toBe(true);
		expect(shellcheck?.applies("run", "#!/usr/bin/env python3\n")).toBe(false);
		expect(shellcheck?.applies("a.py", "")).toBe(false);
	});
});

describe("pattern rules", () => {
	for (const rule of PATTERN_RULES) {
		for (const lang of rule.langs) {
			const path = `sample.${EXT_BY_LANG[lang]}`;
			test(`${rule.id} flags its invalid samples in ${lang}`, async () => {
				for (const source of rule.invalid) {
					const findings = await slopFindings(path, source, parser);
					expect(findings.find((finding) => finding.rule === rule.id)).toBeDefined();
				}
			});
			test(`${rule.id} passes its valid samples in ${lang}`, async () => {
				for (const source of rule.valid) {
					const findings = await slopFindings(path, source, parser);
					expect(findings.find((finding) => finding.rule === rule.id)).toBeUndefined();
				}
			});
		}
	}
});

describe("line rules", () => {
	for (const rule of LINE_RULES) {
		const path = LINE_SAMPLE_PATHS[rule.id];
		if (path === undefined) throw new Error(`no sample path for ${rule.id}`);
		test(`${rule.id} flags its invalid samples`, async () => {
			for (const source of rule.invalid) {
				const findings = await slopFindings(path, source, parser);
				expect(findings.find((finding) => finding.rule === rule.id)).toBeDefined();
			}
		});
		test(`${rule.id} passes its valid samples`, async () => {
			for (const source of rule.valid) {
				const findings = await slopFindings(path, source, parser);
				expect(findings.find((finding) => finding.rule === rule.id)).toBeUndefined();
			}
		});
	}
});

describe("editedPaths", () => {
	test("single-file edit resolves against cwd", () => {
		const event = editEvent({ diff: "", path: "src/a.ts" });
		expect(editedPaths(event, "/repo")).toEqual(["/repo/src/a.ts"]);
	});

	test("multi-file edit skips error and delete entries", () => {
		const event = editEvent({
			diff: "",
			perFileResults: [
				{ path: "src/a.ts", diff: "" },
				{ path: "src/b.ts", diff: "", isError: true },
				{ path: "src/c.ts", diff: "", op: "delete" },
			],
		});
		expect(editedPaths(event, "/repo")).toEqual(["/repo/src/a.ts"]);
	});

	test("edit move lints the destination", () => {
		const event = editEvent({ diff: "", path: "src/new.ts", move: "src/new.ts", sourcePath: "src/old.ts" });
		expect(editedPaths(event, "/repo")).toEqual(["/repo/src/new.ts"]);
	});

	test("write resolves the input path", () => {
		expect(editedPaths(writeEvent("src/new.ts"), "/repo")).toEqual(["/repo/src/new.ts"]);
	});

	test("write expands home and skips internal URLs", () => {
		expect(editedPaths(writeEvent("~/notes/a.py"), "/repo")).toEqual([join(homedir(), "notes/a.py")]);
		expect(editedPaths(writeEvent("local://plan.md"), "/repo")).toEqual([]);
	});

	test("ast_edit preview lists nothing because resolve applies it", () => {
		const event = customEvent("ast_edit", { applied: false, cwd: "/repo", files: ["a.ts"] });
		expect(editedPaths(event, "/repo")).toEqual([]);
	});

	test("direct resolve of an ast_edit lists the applied files", () => {
		expect(editedPaths(customEvent("resolve", appliedRename), "/repo")).toEqual(["/repo/src/a.ts", "/repo/b.ts"]);
	});

	test("resolve dispatched through bash lists the applied files", () => {
		const event = bashEvent([
			{ tool: "ast_edit", mode: "execute", exitCode: 0, inner: { applied: false, files: ["x.ts"] } },
			{ tool: "resolve", mode: "execute", exitCode: 0, inner: appliedRename },
		]);
		expect(editedPaths(event, "/repo")).toEqual(["/repo/src/a.ts", "/repo/b.ts"]);
	});

	test("discarded or failed resolves list nothing", () => {
		const discarded = { ...appliedRename, action: "discard" };
		const failed = bashEvent([{ tool: "resolve", mode: "execute", exitCode: 1, inner: appliedRename }]);
		expect(editedPaths(customEvent("resolve", discarded), "/repo")).toEqual([]);
		expect(editedPaths(failed, "/repo")).toEqual([]);
	});

	test("non-editing tool result lists nothing", () => {
		const event: ToolResultEvent = customEvent("read", { lines: 3 });
		expect(editedPaths(event, "/repo")).toEqual([]);
	});
});

describe("formatFindings", () => {
	test("returns undefined for an empty map", () => {
		expect(formatFindings(new Map(), "/repo")).toBeUndefined();
	});

	test("prints relative paths and sorts findings by line", () => {
		const first: Finding = { line: 9, rule: "ruff F401", message: "`os` imported but unused" };
		const second: Finding = { line: 12, rule: "no-as-any", message: "erases the type" };
		const third: Finding = { line: 3, rule: "no-empty-catch", message: "swallows the error" };
		const byFile = new Map([
			["/repo/src/b.ts", [first]],
			["/repo/src/a.ts", [second, third]],
		]);
		expect(formatFindings(byFile, "/repo")).toBe([
			"Lint found issues in files you just edited. Fix every one, including findings you did not introduce.",
			"src/b.ts",
			"  9  ruff F401  `os` imported but unused",
			"src/a.ts",
			"  3  no-empty-catch  swallows the error",
			"  12  no-as-any  erases the type",
		].join("\n"));
	});

	test("caps at 40 lines per file", () => {
		const findings: Finding[] = Array.from({ length: 45 }, (_, index) => ({ line: index + 1, rule: "r", message: "m" }));
		const text = formatFindings(new Map([["/repo/a.py", findings]]), "/repo");
		expect(text?.split("\n")).toHaveLength(43);
		expect(text?.endsWith("  … 5 more in this file")).toBe(true);
	});
});

describe("lintFindings", () => {
	let dir: string;

	beforeAll(async () => {
		dir = await mkdtemp(join(tmpdir(), "slop-lint-"));
	});

	afterAll(async () => {
		await rm(dir, { recursive: true, force: true });
	});

	test("ruff flags an unused import", async () => {
		const path = join(dir, "messy.py");
		await Bun.write(path, "import os\n");
		const findings = await lintFindings(path, "import os\n");
		expect(findings.find((finding) => finding.rule === "ruff F401" && finding.line === 1)).toBeDefined();
	}, 120_000);

	test("ruff reports syntax errors and drops the fix marker", async () => {
		const path = join(dir, "broken.py");
		await Bun.write(path, "import os\ndef f(:\n");
		const findings = await lintFindings(path, "import os\ndef f(:\n");
		expect(findings.find((finding) => finding.rule === "ruff invalid-syntax" && finding.line === 2)).toBeDefined();
		expect(findings.some((finding) => finding.message.startsWith("[*]"))).toBe(false);
	}, 120_000);

	test("ruff passes a clean python file", async () => {
		const path = join(dir, "clean.py");
		await Bun.write(path, "print(\"ok\")\n");
		expect(await lintFindings(path, "print(\"ok\")\n")).toEqual([]);
	}, 120_000);

	test("shellcheck flags unquoted expansion", async () => {
		const path = join(dir, "messy.sh");
		await Bun.write(path, "echo $1\n");
		const findings = await lintFindings(path, "echo $1\n");
		expect(findings.find((finding) => finding.rule === "shellcheck SC2086" && finding.line === 1)).toBeDefined();
	}, 120_000);

	test("shellcheck lints an extensionless script via shebang", async () => {
		const path = join(dir, "run");
		await Bun.write(path, "#!/bin/sh\necho $1\n");
		const findings = await lintFindings(path, "#!/bin/sh\necho $1\n");
		expect(findings.find((finding) => finding.rule === "shellcheck SC2086")).toBeDefined();
	}, 120_000);

	test("files with no applicable linter produce no findings", async () => {
		const path = join(dir, "notes.md");
		await Bun.write(path, "# notes\n");
		expect(await lintFindings(path, "# notes\n")).toEqual([]);
	}, 120_000);
});
