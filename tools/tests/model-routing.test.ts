import { describe, expect, test } from "bun:test";
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";

const ROOT = join(import.meta.dir, "../..");
const read = (path: string) => readFileSync(join(ROOT, path), "utf8");

type Frontmatter = { name: string; description: string; model: string; effort?: string; thinking?: string };
type OmpConfig = {
	modelRoles: Record<string, string>;
	task: { agentModelOverrides: Record<string, string>; capEffortAtParent: boolean };
	retry: { fallbackChains: Record<string, string[]> };
};
type CodexAgent = { name: string; description: string; model: string; model_reasoning_effort: string; developer_instructions: string };
type PiModels = { providers: Record<string, { models: { id: string }[] }> };
type PiSettings = { subagents: { agentOverrides: Record<string, { model: string; thinking: string }> } };

function markdownAgents(dir: string): Map<string, { meta: Frontmatter; body: string }> {
	return new Map(readdirSync(join(ROOT, dir)).filter(file => file.endsWith(".md")).map(file => {
		const [, frontmatter, body] = read(`${dir}/${file}`).split(/^---\n/m);
		return [file.slice(0, -3), { meta: Bun.YAML.parse(frontmatter) as Frontmatter, body: body.trim() }];
	}));
}

const TOP = [/^claude-opus-5-6:(medium|high|xhigh)$/, /^claude-fable-5-2:(medium|high)$/, /^gpt-6\.3-astra:(medium|high)$/];
const SOL_THINKING = /^gpt-6\.2-sol:(high|xhigh)$/;
const MIDDLE = [/^claude-sonnet-5-6:(medium|high)$/, /^gpt-6\.2-sol:(medium|high)$/, /^claude-opus-5-6:(low|medium)$/, /^gpt-6\.3-astra:low$/];
const FAST = [/^claude-haiku-5-5:(low|medium|high)$/, /^gpt-6-luna:(low|medium|high)$/, /^gpt-6\.2-sol:low$/, /^claude-sonnet-5-6:low$/, /^glm-5\.3-flash:max$/, /^deepseek-v4\.1-flash:high$/, /^muse-spark-1\.3-contributor:(minimal|high)$/];

const TIERS: Record<string, RegExp[]> = {
	default: [...TOP, SOL_THINKING],
	slow: [...TOP, SOL_THINKING],
	plan: [...TOP, SOL_THINKING],
	strategy: [...TOP, SOL_THINKING],
	advisor: [...TOP, SOL_THINKING],
	review: [...TOP, SOL_THINKING],
	design: TOP,
	task: MIDDLE,
	explore: FAST,
	survey: FAST,
	vision: FAST,
	commit: FAST,
	smol: FAST,
	tiny: FAST,
};
const CHINA_TOP = [/^glm-5\.3:max$/, /^kimi-k3\.1-pro:high$/];
const CHINA_TIERS: Record<string, RegExp[]> = Object.fromEntries(Object.entries(TIERS).map(([role, allowed]) => [
	role,
	allowed === FAST ? FAST : allowed === MIDDLE ? [/^glm-5\.3-flash:max$/, /^deepseek-v4\.1-flash:high$/, ...CHINA_TOP] : CHINA_TOP,
]));

const PROFILES = {
	base: "omp/.omp/agent/config.yml",
	mix: "omp/.omp/profiles/mix/agent/config.yml",
	claude: "omp/.omp/profiles/claude/agent/config.yml",
	codex: "omp/.omp/profiles/codex/agent/config.yml",
	china: "omp/.omp/profiles/china/agent/config.yml",
};

const withoutProvider = (selector: string) => selector.slice(selector.indexOf("/") + 1);
const modelOnly = (selector: string) => withoutProvider(selector).split(":")[0];
const shared = markdownAgents("shared/agents/pi-codex");

test("every shared agent names a model role instead of a model", () => {
	for (const [name, { meta }] of shared) {
		expect(meta.name, name).toBe(name);
		expect(meta.model, name).toMatch(/^@[a-z]+$/);
		expect(meta.thinking, `${name} takes its thinking level from the role`).toBeUndefined();
	}
});

describe.each(Object.entries(PROFILES))("%s profile", (profile, path) => {
	const config = Bun.YAML.parse(read(path)) as OmpConfig;
	const tiers = profile === "china" ? CHINA_TIERS : TIERS;

	test("defines every role with a model of that role's tier", () => {
		expect(Object.keys(config.modelRoles).sort()).toEqual(Object.keys(TIERS).sort());
		for (const [role, selector] of Object.entries(config.modelRoles)) {
			expect(tiers[role].some(allowed => allowed.test(withoutProvider(selector))), `${role}: ${selector}`).toBe(true);
		}
	});

	test("defines every role the shared agents use", () => {
		for (const [name, { meta }] of shared) expect(config.modelRoles, name).toHaveProperty(meta.model.slice(1));
	});

	test("falls back only within the role's tier", () => {
		for (const [role, chain] of Object.entries(config.retry.fallbackChains)) {
			expect(tiers, `fallback chain key ${role}`).toHaveProperty(role);
			for (const selector of chain) {
				expect(tiers[role].some(allowed => allowed.test(withoutProvider(selector))), `${role}: ${selector}`).toBe(true);
				expect(selector, `${role} falls back to itself`).not.toBe(config.modelRoles[role]);
			}
		}
	});

	test("second opinions come from a different model", () => {
		const { review, task, survey, explore, strategy, plan } = config.modelRoles;
		expect(modelOnly(review)).not.toBe(modelOnly(task));
		expect(modelOnly(survey)).not.toBe(modelOnly(explore));
		expect(modelOnly(strategy)).not.toBe(modelOnly(plan));
	});

	test("agent overrides use roles, and subagents keep their role's thinking level", () => {
		for (const override of Object.values(config.task.agentModelOverrides)) expect(config.modelRoles).toHaveProperty(override.replace(/^@/, ""));
		expect(config.task.capEffortAtParent).toBe(false);
	});
});

const GPT_EQUIVALENT: Record<string, string> = {
	"claude-fable-5-2": "gpt-6.3-astra",
	"claude-opus-5-6": "gpt-6.3-astra",
	"claude-sonnet-5-6": "gpt-6.2-sol",
	"claude-haiku-5-5": "gpt-6-luna",
};

describe("GPT equivalents", () => {
	const base = Bun.YAML.parse(read(PROFILES.base)) as OmpConfig;
	const codex = Bun.YAML.parse(read(PROFILES.codex)) as OmpConfig;
	const claudeRoles = Object.entries(base.modelRoles).filter(([, selector]) => selector.startsWith("anthropic/"));

	test("codex runs each Claude role on the equivalent GPT model", () => {
		for (const [role, selector] of claudeRoles) expect(modelOnly(codex.modelRoles[role]), role).toBe(GPT_EQUIVALENT[modelOnly(selector)]);
	});

	test("a Claude role's first GPT fallback is the equivalent model", () => {
		for (const profile of ["base", "mix", "claude"] as const) {
			const { modelRoles, retry } = Bun.YAML.parse(read(PROFILES[profile])) as OmpConfig;
			for (const [role, selector] of Object.entries(modelRoles)) {
				if (!selector.startsWith("anthropic/")) continue;
				const gpt = retry.fallbackChains[role]?.find(fallback => fallback.startsWith("openai-codex/"));
				expect(modelOnly(gpt ?? "/none"), `${profile} ${role}`).toBe(GPT_EQUIVALENT[modelOnly(selector)]);
			}
		}
	});
});

const AGENT_TIERS: Record<string, RegExp[]> = {
	enemy: TIERS.review,
	explorer: FAST,
	surveyor: FAST,
	reader: FAST,
	"git-commit-specialist": FAST,
	"check-runner": FAST,
	"technical-architect": TIERS.plan,
	strategist: TIERS.strategy,
	"ui-designer": TOP,
	"ui-implementer": MIDDLE,
	task: MIDDLE,
	worker: MIDDLE,
};
const CLAUDE_MODELS: Record<string, string> = { opus: "claude-opus-5-6", sonnet: "claude-sonnet-5-6", haiku: "claude-haiku-5-5", fable: "claude-fable-5-2" };

test("Claude Code agents run on their tier and match the shared prompts", () => {
	for (const [name, { meta, body }] of markdownAgents("shared/agents/claude")) {
		expect(meta.thinking, `${name}: Claude Code ignores thinking, set effort`).toBeUndefined();
		const selector = `${CLAUDE_MODELS[meta.model]}:${meta.effort}`;
		expect(AGENT_TIERS[name].some(allowed => allowed.test(selector)), `${name}: ${selector}`).toBe(true);
		const source = shared.get(name);
		if (source) expect(body, name).toBe(source.body);
	}
});

test("Codex agents run on their tier and match the shared prompts", () => {
	for (const file of readdirSync(join(ROOT, "shared/agents/codex"))) {
		const agent = Bun.TOML.parse(read(`shared/agents/codex/${file}`)) as CodexAgent;
		const selector = `${agent.model}:${agent.model_reasoning_effort}`;
		expect(AGENT_TIERS[agent.name].some(allowed => allowed.test(selector)), `${agent.name}: ${selector}`).toBe(true);
		const source = shared.get(agent.name);
		if (source) expect(agent.developer_instructions.trim(), agent.name).toBe(source.body);
	}
});

test("every shared agent except the UI wiring one exists in Claude Code and Codex", () => {
	const names = [...shared.keys()].filter(name => name !== "ui-implementer");
	expect([...markdownAgents("shared/agents/claude").keys()].sort()).toEqual([...names, "task"].sort());
	expect(readdirSync(join(ROOT, "shared/agents/codex")).map(file => file.replace(/\.toml$/, "")).sort()).toEqual([...names, "worker"].sort());
});

test("Pi, which can't read omp roles, overrides the model of every shared agent", () => {
	const { agentOverrides } = (JSON.parse(read("pi/.pi/agent/settings.json")) as PiSettings).subagents;
	const defined = (JSON.parse(read("pi/.pi/agent/models.json")) as PiModels).providers["openai-codex"].models.map(({ id }) => id);
	const packaged = (name: string) => /^package: (\S+)$/m.exec(read(`shared/agents/pi-codex/${name}.md`))?.[1];
	for (const name of shared.keys()) {
		const key = packaged(name) ? `${packaged(name)}.${name}` : name;
		expect(agentOverrides, key).toHaveProperty([key]);
		const { model, thinking } = agentOverrides[key];
		expect(defined, `${key} uses a model Pi doesn't define`).toContain(model);
		expect(AGENT_TIERS[name].some(allowed => allowed.test(`${model}:${thinking}`)), `${key}: ${model}:${thinking}`).toBe(true);
	}
});
