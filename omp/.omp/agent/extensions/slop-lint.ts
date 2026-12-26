import { homedir } from "node:os";
import { dirname, extname, join, relative, resolve } from "node:path";
import type { ExtensionAPI } from "@oh-my-pi/pi-coding-agent";
import type { EditToolResultEvent, ToolResultEvent } from "@oh-my-pi/pi-coding-agent/extensibility/shared-events";
import type * as Natives from "@oh-my-pi/pi-natives";
import { findProgram } from "../lib/user-path";

export type Finding = { line: number; rule: string; message: string };
export type SlopParser = Pick<typeof Natives, "astMatch">;
export type Lang = "typescript" | "tsx" | "javascript" | "python" | "bash";
export type PatternRule = { id: string; langs: Lang[]; patterns: string[]; message: string; valid: string[]; invalid: string[] };
export type LineRule = { id: string; files: RegExp; regex: RegExp; message: string; valid: string[]; invalid: string[] };
export type Linter = { name: string; applies: (path: string, source: string) => boolean; argv: (path: string) => string[]; parse: (stdout: string) => Finding[] };

type EditDetails = NonNullable<EditToolResultEvent["details"]>;
type EditPerFile = NonNullable<EditDetails["perFileResults"]>[number];

const SOURCE_PARSE_ERROR = "parse error (syntax tree contains error nodes)";
const AST_MATCH_LIMIT = 4_294_967_295;
const LINT_TIMEOUT_MS = 15_000;
const FORMAT_CAP = 40;

const LANG_BY_EXT: Record<string, Lang> = {
	".ts": "typescript",
	".mts": "typescript",
	".cts": "typescript",
	".tsx": "tsx",
	".js": "javascript",
	".mjs": "javascript",
	".cjs": "javascript",
	".jsx": "javascript",
	".py": "python",
	".pyi": "python",
	".sh": "bash",
	".bash": "bash",
};

export function langFor(path: string): Lang | undefined {
	return LANG_BY_EXT[extname(path)];
}

export const PATTERN_RULES: PatternRule[] = [
	{
		id: "no-as-any",
		langs: ["typescript", "tsx"],
		patterns: ["$X as any"],
		message: "`as any` erases the type. Narrow it or fix the declaration.",
		valid: ["const value = load();", "log(\"treat it as any other case\");"],
		invalid: ["const value = load() as any;", "const config = readConfig() as any;"],
	},
	{
		id: "no-empty-catch",
		langs: ["typescript", "tsx", "javascript"],
		patterns: ["try { $$$B } catch ($E) {}", "try { $$$B } catch {}"],
		message: "Empty catch swallows the error. Handle it or let it propagate.",
		valid: ["try {\n\trun();\n} catch (e) {\n\tlog(e);\n}", "try {\n\trun();\n} finally {\n\tcleanup();\n}"],
		invalid: ["try {\n\trun();\n} catch (e) {}", "try {\n\trun();\n} catch {}"],
	},
	{
		id: "no-swallowed-exception",
		langs: ["python"],
		patterns: [
			"try:\n    $$$B\nexcept Exception:\n    pass",
			"try:\n    $$$B\nexcept Exception as $E:\n    pass",
			"try:\n    $$$B\nexcept:\n    pass",
			"try:\n    $$$B\nexcept BaseException:\n    pass",
		],
		message: "This except swallows every error. Catch the specific exception and handle it.",
		valid: ["try:\n    run()\nexcept ValueError:\n    handle()"],
		invalid: [
			"try:\n    run()\nexcept Exception:\n    pass",
			"try:\n    run()\nexcept Exception as err:\n    pass",
			"try:\n    run()\nexcept:\n    pass",
			"try:\n    run()\nexcept BaseException:\n    pass",
		],
	},
	{
		id: "no-or-true",
		langs: ["bash"],
		patterns: ["$CMD || true"],
		message: "`|| true` hides failures. Handle the failure or use an idempotent form (`rm -f`, `mkdir -p`).",
		valid: ["rm -f \"$TMP\"", "deploy \"stage || true\""],
		invalid: ["run_build || true", "make check || true"],
	},
];

export const LINE_RULES: LineRule[] = [
	{
		id: "no-python-suppression",
		files: /\.pyi?$/,
		regex: /(?:^|[ \t])#[ \t]*(?:(?:type|pyright)[ \t]*:[ \t]*ignore\b|noqa\b|pylint:[ \t]*disable)[^"'`\n]*$/,
		message: "Checker suppression. Remove it and fix the root cause.",
		valid: ["value = load()", "note = \"see the  # type: ignore policy\"", "# run the checks now"],
		invalid: ["value = load()  # type: ignore", "value = load()  # noqa", "value = load()  # pylint: disable=unused-import"],
	},
	{
		id: "no-js-suppression",
		files: /\.[cm]?[jt]sx?$/,
		regex: /(?:^|[ \t{(;])(?:\/\/|\/\*)[ \t]*(?:@ts-(?:ignore|expect-error)\b|eslint-disable|biome-ignore\b)[^"'`\n]*$/,
		message: "Checker suppression. Remove it and fix the root cause.",
		valid: ["const value = load();", "log(\"never treat it // @ts-ignore lightly\");", "// run the checks now"],
		invalid: [
			"// @ts-ignore",
			"const value = load(); // @ts-expect-error",
			"/* eslint-disable no-console */",
			"// biome-ignore lint/suspicious/noExplicitAny: keep it",
		],
	},
	{
		id: "no-advisory-gate",
		files: /(?:^|\/)(?:\.github\/workflows\/[^/]+\.ya?ml|\.gitlab-ci\.yml|[Jj]ustfile|Makefile|lefthook\.yml|\.pre-commit-config\.yaml)$/,
		regex: /continue-on-error:[ \t]*['"]?true\b|allow_failure:[ \t]*['"]?true\b|\|\|[ \t]*true\b|--max-warnings(?:=|[ \t]+)[1-9]\d*\b/,
		message: "Advisory gate. Gates must block; fix the failure instead.",
		valid: ["continue-on-error: false", "bun run check --max-warnings 0", "make -k all"],
		invalid: [
			"continue-on-error: true",
			"allow_failure: true",
			"bun run check || true",
			"bun run lint --max-warnings=5",
		],
	},
];

const RUFF_LINE = /^(?<path>.+?):(?<line>\d+):\d+: (?<code>[A-Za-z][\w-]*):? (?:\[\*\] )?(?<message>.*)$/;
const SHELLCHECK_LINE = /^(?<path>.+?):(?<line>\d+):\d+: (?:error|warning|note|info|style): (?<message>.*) \[(?<code>SC\d+)\]$/;

type ParsedLinterLine = { line: number; code: string; message: string };

function parseLines(stdout: string, regex: RegExp): ParsedLinterLine[] {
	const rows: ParsedLinterLine[] = [];
	for (const text of stdout.split("\n")) {
		const groups = regex.exec(text)?.groups ?? {};
		if (groups.line === undefined || groups.code === undefined || groups.message === undefined) continue;
		rows.push({ line: Number(groups.line), code: groups.code, message: groups.message });
	}
	return rows;
}

export const LINTERS: Linter[] = [
	{
		name: "ruff",
		applies: (path) => /\.pyi?$/.test(path),
		argv: (path) => ["uvx", "--offline", "ruff@0.17.6", "check", "--no-fix", "--output-format", "concise", "--quiet", path],
		parse: (stdout) => parseLines(stdout, RUFF_LINE).map((row) => ({ line: row.line, rule: `ruff ${row.code}`, message: row.message })),
	},
	{
		name: "shellcheck",
		applies: (path, source) => /\.(?:sh|bash)$/.test(path) || /^#!.*\b(?:ba)?sh\b/.test(source),
		argv: (path) => ["uvx", "--offline", "--from", "shellcheck-py@0.11.0.1", "shellcheck", "-f", "gcc", path],
		parse: (stdout) => parseLines(stdout, SHELLCHECK_LINE).map((row) => ({ line: row.line, rule: `shellcheck ${row.code}`, message: row.message })),
	},
];

export async function slopFindings(path: string, source: string, parser: SlopParser): Promise<Finding[]> {
	const lang = langFor(path);
	const patternHits = lang === undefined ? [] : await patternRuleFindings(source, lang, parser);
	return [...patternHits, ...lineRuleFindings(path, source)];
}

async function patternRuleFindings(source: string, lang: Lang, parser: SlopParser): Promise<Finding[]> {
	const rules = PATTERN_RULES.filter((rule) => rule.langs.includes(lang));
	const groups = await Promise.all(rules.map(async (rule) => {
		const result = await parser.astMatch({ source, lang, patterns: rule.patterns, limit: AST_MATCH_LIMIT });
		assertPatternsCompiled(result.parseErrors);
		return result.matches.map((match) => ({ line: match.startLine, rule: rule.id, message: rule.message }));
	}));
	return groups.flat();
}

function assertPatternsCompiled(parseErrors: string[] | undefined): void {
	const unexpected = parseErrors?.filter((error) => error !== SOURCE_PARSE_ERROR) ?? [];
	if (unexpected.length > 0) throw new Error(`ast-grep rejected a slop-lint pattern: ${unexpected.join("; ")}`);
}

function lineRuleFindings(path: string, source: string): Finding[] {
	const findings: Finding[] = [];
	const lines = source.split("\n");
	for (const rule of LINE_RULES) {
		if (!rule.files.test(path)) continue;
		for (const [index, text] of lines.entries()) {
			if (rule.regex.test(text)) findings.push({ line: index + 1, rule: rule.id, message: rule.message });
		}
	}
	return findings;
}

export async function lintFindings(path: string, source: string): Promise<Finding[]> {
	const linters = LINTERS.filter((linter) => linter.applies(path, source));
	const groups = await Promise.all(linters.map((linter) => runLinter(linter, path)));
	return groups.flat();
}

async function runLinter(linter: Linter, path: string): Promise<Finding[]> {
	try {
		const proc = Bun.spawn(linter.argv(path), { cwd: dirname(path), env: process.env, stdout: "pipe", stderr: "pipe", timeout: LINT_TIMEOUT_MS });
		const [stdout, stderr, exitCode] = await Promise.all([
			new Response(proc.stdout).text(),
			new Response(proc.stderr).text(),
			proc.exited,
		]);
		if (exitCode === 0) return [];
		if (exitCode === 1) return linter.parse(stdout);
		const stderrLine = stderr.split("\n").map((line) => line.trim()).find((line) => line.length > 0);
		const detail = proc.signalCode === null ? (stderrLine ?? `exit ${exitCode}`) : `stopped by ${proc.signalCode} after the ${LINT_TIMEOUT_MS / 1000} s limit`;
		return [{ line: 0, rule: linter.name, message: `${linter.name} failed: ${detail}` }];
	} catch (error) {
		const detail = error instanceof Error ? error.message : String(error);
		return [{ line: 0, rule: linter.name, message: `${linter.name} failed: ${detail}` }];
	}
}

export function editedPaths(event: ToolResultEvent, cwd: string): string[] {
	return [...new Set(resultPaths(event, cwd))];
}

function resultPaths(event: ToolResultEvent, cwd: string): string[] {
	if (isEditResult(event)) return editTargets(event.details, cwd);
	if (event.toolName === "write") return writeTarget(event.input.path, cwd);
	if (event.toolName === "resolve") return appliedAstEditFiles(event.details).map((file) => resolve(cwd, file));
	if (event.toolName === "bash") return dispatchedAstEditFiles(event.details).map((file) => resolve(cwd, file));
	return [];
}

function writeTarget(target: unknown, cwd: string): string[] {
	if (typeof target !== "string" || /^[a-z][\w+.-]*:\/\//i.test(target)) return [];
	if (target === "~" || target.startsWith("~/")) return [join(homedir(), target.slice(1))];
	return [resolve(cwd, target)];
}

type AppliedAstEdit = { action: "apply"; sourceToolName: "ast_edit"; sourceResultDetails: { applied: true; files: unknown[] } };
type ResolveDispatch = { tool: "resolve"; exitCode: 0; inner: unknown };

function isAppliedAstEdit(value: unknown): value is AppliedAstEdit {
	if (typeof value !== "object" || value === null) return false;
	if (!("action" in value) || value.action !== "apply") return false;
	if (!("sourceToolName" in value) || value.sourceToolName !== "ast_edit") return false;
	if (!("sourceResultDetails" in value)) return false;
	const applied = value.sourceResultDetails;
	return typeof applied === "object" && applied !== null && "applied" in applied && applied.applied === true && "files" in applied && Array.isArray(applied.files);
}

function isResolveDispatch(value: unknown): value is ResolveDispatch {
	return typeof value === "object" && value !== null && "tool" in value && value.tool === "resolve" && "exitCode" in value && value.exitCode === 0 && "inner" in value;
}

function appliedAstEditFiles(details: unknown): string[] {
	if (!isAppliedAstEdit(details)) return [];
	return details.sourceResultDetails.files.filter((file): file is string => typeof file === "string");
}

function dispatchedAstEditFiles(details: unknown): string[] {
	if (typeof details !== "object" || details === null || !("toolCommands" in details) || !Array.isArray(details.toolCommands)) return [];
	return details.toolCommands.filter(isResolveDispatch).flatMap((command) => appliedAstEditFiles(command.inner));
}

function isEditResult(event: ToolResultEvent): event is EditToolResultEvent {
	return event.toolName === "edit";
}

function editTargets(details: EditDetails | undefined, cwd: string): string[] {
	if (!details) return [];
	const perFile = details.perFileResults;
	if (perFile) return perFile.filter((entry) => !entry.isError).flatMap((entry) => editTarget(cwd, entry));
	return editTarget(cwd, details);
}

function editTarget(base: string, entry: EditPerFile | EditDetails): string[] {
	if (entry.op === "delete") return [];
	const target = entry.move ?? entry.path;
	return typeof target === "string" ? [resolve(base, target)] : [];
}

export function formatFindings(byFile: Map<string, Finding[]>, cwd: string): string | undefined {
	if (byFile.size === 0) return undefined;
	const lines: string[] = ["Lint found issues in files you just edited. Fix every one, including findings you did not introduce."];
	for (const [path, findings] of byFile) {
		lines.push(relative(cwd, path));
		const sorted = [...findings].sort((a, b) => a.line - b.line);
		for (const finding of sorted.slice(0, FORMAT_CAP)) {
			lines.push(`  ${finding.line}  ${finding.rule}  ${finding.message}`);
		}
		if (sorted.length > FORMAT_CAP) {
			lines.push(`  … ${sorted.length - FORMAT_CAP} more in this file`);
		}
	}
	return lines.join("\n");
}

export default async function slopLint(pi: ExtensionAPI): Promise<void> {
	const parser = await import("@oh-my-pi/pi-natives");
	if (findProgram("uvx") === null) throw new Error("slop-lint needs uvx on PATH to run ruff and shellcheck");
	pi.on("tool_result", async (event, ctx) => {
		if (event.isError) return undefined;
		const byFile = new Map<string, Finding[]>();
		await Promise.all(editedPaths(event, ctx.cwd).map(async (path) => {
			const file = Bun.file(path);
			if (!(await file.exists())) return;
			const source = await file.text();
			const [patternHits, linterHits] = await Promise.all([slopFindings(path, source, parser), lintFindings(path, source)]);
			const findings = [...patternHits, ...linterHits];
			if (findings.length > 0) byFile.set(path, findings);
		}));
		const additionalContext = formatFindings(byFile, ctx.cwd);
		return additionalContext === undefined ? undefined : { additionalContext };
	});
}
