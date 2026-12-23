/**
 * Model-role profile switcher (`/use`, Alt+U).
 *
 * Switches every model role to one provider in one shot, for when another
 * provider is down or out of quota. /use or Alt+U lists the profiles (current
 * one marked); `/use <key>` (or a unique prefix) applies it directly; Tab
 * completes keys.
 *
 * A profile names one model per kind of work, so coding and exploration stay on
 * cheap models after a switch. The live session model flips to `think`.
 */
import type { ExtensionAPI, ExtensionCommandContext, ExtensionContext } from "@oh-my-pi/pi-coding-agent";

type Work = "think" | "plan" | "design" | "build" | "check" | "explore" | "quick";

const WORK_BY_ROLE = {
	default: "think",
	slow: "plan",
	plan: "plan",
	strategy: "plan",
	design: "design",
	task: "build",
	advisor: "check",
	review: "check",
	explore: "explore",
	survey: "explore",
	vision: "quick",
	commit: "quick",
	smol: "quick",
	tiny: "quick",
} as const satisfies Record<string, Work>;

interface Profile {
	name: string;
	models: Record<Work, string>;
}

type ProfileKey = "cld" | "glm" | "oc" | "gpt";

const PROFILES: Record<ProfileKey, Profile> = {
	cld: {
		name: "Claude (Anthropic)",
		models: {
			think: "anthropic/claude-opus-5-6:medium",
			plan: "anthropic/claude-opus-5-6:high",
			design: "anthropic/claude-opus-5-6:xhigh",
			build: "anthropic/claude-sonnet-5-6:medium",
			check: "anthropic/claude-opus-5-6:high",
			explore: "anthropic/claude-haiku-5-5:high",
			quick: "anthropic/claude-haiku-5-5:low",
		},
	},
	glm: {
		name: "GLM (Z.AI)",
		models: {
			think: "zai/glm-5.3:max",
			plan: "zai/glm-5.3:max",
			design: "zai/glm-5.3:max",
			build: "zai/glm-5.3-flash:max",
			check: "zai/glm-5.3:max",
			explore: "zai/glm-5.3-flash:max",
			quick: "zai/glm-5.3-flash:max",
		},
	},
	oc: {
		name: "OpenCode",
		models: {
			think: "opencode-go/glm-5.3:high",
			plan: "opencode-go/glm-5.3:high",
			design: "opencode-go/glm-5.3:high",
			build: "opencode-go/deepseek-v4.1-flash:high",
			check: "opencode-go/glm-5.3:high",
			explore: "opencode-go/deepseek-v4.1-flash:high",
			quick: "opencode-go/muse-spark-1.3-contributor:minimal",
		},
	},
	gpt: {
		name: "Codex (OpenAI)",
		models: {
			think: "openai-codex/gpt-6.3-astra:medium",
			plan: "openai-codex/gpt-6.3-astra:high",
			design: "openai-codex/gpt-6.3-astra:medium",
			build: "openai-codex/gpt-6.2-sol:high",
			check: "openai-codex/gpt-6.3-astra:high",
			explore: "openai-codex/gpt-6-luna:high",
			quick: "openai-codex/gpt-6-luna:low",
		},
	},
};

function rolesFor(p: Profile): Record<string, string> {
	return Object.fromEntries(Object.entries(WORK_BY_ROLE).map(([role, work]) => [role, p.models[work]]));
}

function isProfileKey(key: string): key is ProfileKey {
	return Object.hasOwn(PROFILES, key);
}

const PROFILE_KEYS = Object.keys(PROFILES).filter(isProfileKey);

/** One-line model summary, provider prefix stripped so it fits the picker column. */
function summary(p: Profile): string {
	const id = (work: Work) => p.models[work].slice(p.models[work].indexOf("/") + 1);
	return `think ${id("think")} \u00b7 build ${id("build")} \u00b7 explore ${id("explore")}`;
}

function currentKey(pi: ExtensionAPI): string | undefined {
	const s = pi.pi.settings;
	return PROFILE_KEYS.find(key =>
		Object.entries(rolesFor(PROFILES[key])).every(([role, model]) => s.getModelRole(role) === model),
	);
}

async function apply(pi: ExtensionAPI, ctx: ExtensionContext, key: ProfileKey): Promise<void> {
	const p = PROFILES[key];
	const missing = [...new Set(Object.values(p.models))].filter(model => !ctx.models.resolve(model));
	const live = ctx.models.resolve(p.models.think);
	if (missing.length > 0 || !live) {
		ctx.ui.notify(`Profile "${key}" can't resolve ${missing.join(", ")}. Run /setup providers.`, "warning");
		return;
	}

	pi.pi.settings.overrideModelRoles(rolesFor(p));

	const ok = await pi.setModel(live);
	if (!ok) {
		ctx.ui.notify(`Switched ${p.name}, but no API key for live default ${p.models.think}.`, "warning");
		return;
	}
	ctx.ui.notify(`Profile: ${key} \u00b7 ${p.name}`);
}

async function pick(pi: ExtensionAPI, ctx: ExtensionContext): Promise<void> {
	if (!ctx.hasUI) {
		ctx.ui.notify("Profile picker requires interactive mode.", "warning");
		return;
	}

	const cur = currentKey(pi);
	const options = Object.entries(PROFILES).map(([k, p]) => ({
		label: `${k} \u00b7 ${p.name}`,
		description: k === cur ? `${summary(p)} \u00b7 current` : summary(p),
	}));

	const curIdx = cur ? Object.keys(PROFILES).indexOf(cur) : -1;
	const initialIndex = Math.max(0, curIdx);
	const chosen = await ctx.ui.select("Switch profile", options, { initialIndex });
	if (chosen === undefined) return;
	const key = chosen.slice(0, chosen.indexOf(" "));
	if (!isProfileKey(key)) return;
	await apply(pi, ctx, key);
}

export default function profilePicker(pi: ExtensionAPI) {
	pi.registerShortcut("alt+u", { description: "Pick model-role profile", handler: ctx => pick(pi, ctx) });

	pi.registerCommand("use", {
		description: "Switch model-role profile (cld, glm, oc, gpt)",
		getArgumentCompletions: prefix => {
			const q = prefix.trim().toLowerCase();
			const keys = PROFILE_KEYS.filter(k => k.startsWith(q));
			if (keys.length === 0) return null;
			return keys.map(k => ({
				value: k,
				label: `${k} \u00b7 ${PROFILES[k].name}`,
				description: summary(PROFILES[k]),
			}));
		},
		handler: async (args, ctx: ExtensionCommandContext) => {
			const q = args.trim().toLowerCase();
			if (q.length === 0) {
				await pick(pi, ctx);
				return;
			}
			if (isProfileKey(q)) {
				await apply(pi, ctx, q);
				return;
			}
			const matches = PROFILE_KEYS.filter(k => k.startsWith(q));
			if (matches.length === 1) {
				await apply(pi, ctx, matches[0]);
				return;
			}
			if (matches.length > 1) {
				await pick(pi, ctx);
				return;
			}
			ctx.ui.notify(`Unknown profile "${args}". Profiles: ${Object.keys(PROFILES).join(", ")}`, "warning");
		},
	});
}
