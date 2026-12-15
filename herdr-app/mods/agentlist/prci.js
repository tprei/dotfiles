export const INTERVAL = 60000;
export const MAX_IN_FLIGHT = 2;
export const GH_ARGS = ["pr", "view", "--json", "number,url,state,isDraft,statusCheckRollup"];
const DEFAULT_BRANCHES = new Set(["master", "main"]);

export function lookupKey(machine, cwd, branch) {
  if (!cwd || !branch || DEFAULT_BRANCHES.has(branch)) return null;
  return JSON.stringify([machine ?? null, cwd, branch]);
}

export function prState(pr) {
  const state = String(pr?.state ?? "").toUpperCase();
  if (state === "MERGED") return "merged";
  if (state === "CLOSED") return "closed";
  if (state === "OPEN") return pr.isDraft ? "draft" : "open";
  return null;
}

const FAILED = new Set(["FAILURE", "TIMED_OUT", "STARTUP_FAILURE", "ACTION_REQUIRED", "ERROR"]);
const PASSED = new Set(["SUCCESS", "NEUTRAL", "SKIPPED"]);
const STOPPED = new Set(["CANCELLED", "STALE"]);

export function checkState(c) {
  if (c?.__typename === "StatusContext") {
    const s = String(c.state ?? "").toUpperCase();
    if (FAILED.has(s)) return "fail";
    if (PASSED.has(s)) return "pass";
    return "running";
  }
  if (String(c?.status ?? "").toUpperCase() !== "COMPLETED") return "running";
  const conclusion = String(c.conclusion ?? "").toUpperCase();
  if (FAILED.has(conclusion)) return "fail";
  if (STOPPED.has(conclusion)) return "stopped";
  if (PASSED.has(conclusion)) return "pass";
  return "unknown";
}

const checkName = (c) => c?.name ?? c?.context ?? "";
const checkUrl = (c) => c?.detailsUrl || c?.targetUrl || null;

export function ciState(rollup) {
  const all = Array.isArray(rollup) ? rollup.filter((c) => c && typeof c === "object") : [];
  const builds = all.filter((c) => checkName(c).startsWith("build:"));
  const checks = builds.length ? builds : all;
  if (!checks.length) return null;
  const states = checks.map(checkState);
  const state = ["fail", "running", "stopped", "unknown"].find((s) => states.includes(s)) ?? "pass";
  const at = states.indexOf(state);
  return { state, url: checkUrl(checks[at]) ?? checks.map(checkUrl).find(Boolean) ?? null };
}

export function parsePr(stdout) {
  let pr;
  try { pr = JSON.parse(stdout); } catch { return null; }
  const state = prState(pr);
  if (!state || !Number.isInteger(pr.number) || typeof pr.url !== "string") return null;
  return { number: pr.number, url: pr.url, state, ci: ciState(pr.statusCheckRollup) };
}

const SHARED_CI = new Set(["pass", "fail", "running"]);

export function sharedEntry(pr) {
  if (!pr) return null;
  const ci = SHARED_CI.has(pr.ci?.state) ? pr.ci.state : "none";
  return { number: pr.number, url: pr.url, state: pr.state, ci, ciUrl: pr.ci?.url ?? null };
}

export function sharedPrci(prKeys, cache) {
  const out = {};
  for (const [address, key] of prKeys) {
    const entry = sharedEntry(cache.get(key)?.result);
    if (entry) out[address] = entry;
  }
  return out;
}

export function dueKeys(keys, cache, inFlight, now) {
  const free = MAX_IN_FLIGHT - inFlight.size;
  if (free <= 0) return [];
  return [...new Set(keys)]
    .filter((k) => !inFlight.has(k) && now - (cache.get(k)?.at ?? -Infinity) >= INTERVAL)
    .sort((a, b) => (cache.get(a)?.at ?? -Infinity) - (cache.get(b)?.at ?? -Infinity))
    .slice(0, free);
}

export function prune(cache, keys) {
  const keep = new Set(keys);
  for (const k of cache.keys()) if (!keep.has(k)) cache.delete(k);
}
