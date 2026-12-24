import { describe, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";

const ROOT = join(import.meta.dir, "../..");
const read = (path: string) => readFileSync(join(ROOT, path), "utf8");

type OmpConfig = {
	checkpoint: { enabled: boolean };
	compaction: { enabled?: boolean; thresholdTokens: number; modelThresholds?: Record<string, unknown> };
	task: { eager?: unknown };
	retry: { maxDelayMs: number; waitForUsageReset?: boolean };
	codexResets: Record<string, unknown>;
	claudeResets: Record<string, unknown>;
};
type RuleMeta = { alwaysApply?: boolean; agents?: string[] };

const PROFILES = {
	base: "omp/.omp/agent",
	claude: "omp/.omp/profiles/claude/agent",
	codex: "omp/.omp/profiles/codex/agent",
	china: "omp/.omp/profiles/china/agent",
};

describe.each(Object.entries(PROFILES))("%s profile", (_profile, dir) => {
	const config = Bun.YAML.parse(read(`${dir}/config.yml`)) as OmpConfig;

	test("lets the main agent investigate in a checkpoint", () => {
		expect(config.checkpoint.enabled).toBe(true);
		expect([undefined, "default", "preferred"], "eager: always tells the main agent it must delegate every investigation").toContain(config.task.eager);
	});

	test("carries the detours rule and delegation guidance", () => {
		const rule = Bun.YAML.parse(read(`${dir}/rules/detours.md`).split("---")[1]) as RuleMeta;
		expect(rule).toMatchObject({ alwaysApply: true, agents: ["main"] });
		expect(read(`${dir}/APPEND_SYSTEM.md`)).toContain("`explorer`");
	});

	test("fails fast when a rate limit outlasts every fallback", () => {
		expect(config.retry.maxDelayMs, "0 lets a subagent sleep until the quota resets").toBe(300_000);
		expect(config.retry.waitForUsageReset ?? false).toBe(false);
	});

	test("compacts a long chat before omp's 690k default", () => {
		expect(config.compaction.enabled ?? true).toBe(true);
		expect(config.compaction.thresholdTokens).toBe(300_000);
		expect(config.compaction.modelThresholds ?? {}, "a per-model entry replaces the shared limit").toEqual({});
	});

	test("never spends a saved usage reset on its own", () => {
		expect(config.codexResets).toMatchObject({ autoRedeem5h: "no", autoRedeemWeekly: "no" });
		expect(config.claudeResets).toMatchObject({ autoRedeem5h: "no", autoRedeemWeekly: "no", autoRedeemFable: "no" });
	});
});
