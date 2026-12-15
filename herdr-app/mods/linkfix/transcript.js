import { terminals, panes, exec, readTextFile, appHome } from "herdr";
import { extractUrls, machineOf } from "./links.js";

export async function transcriptUrls(address) {
  const terminal = terminals().find((t) => t.address === address);
  const label = terminal?.labels?.["claude.transcript"] ?? "";
  if (!label && terminal?.program?.key !== "claude") return null;
  const cwd = terminal?.cwd ?? panes().find((p) => p.terminal === address)?.cwd ?? "";
  const source = await readTextFile(`${appHome()}/mods/linkfix/urls.py`);
  if (!source) return null;
  const result = await exec("python3", ["-I", "-c", source, "urls", label, cwd], { on: machineOf(address), timeout: 20000 });
  if (result.code !== 0) return null;
  const data = JSON.parse(result.stdout);
  return data.path ? extractUrls(data.urls.join("\n")) : null;
}
