import { existsSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

/**
 * Find a program, after adding the user's bin folders to PATH for everything this process starts.
 *
 * Tern restores some sessions after a reboot without the login shell, which leaves them macOS's bare PATH.
 * Bun looks programs up in the PATH it started with unless it is given another, so pass `env: process.env` to
 * `Bun.spawn` too.
 */
export function findProgram(name: string): string | null {
	const current = (process.env.PATH ?? "").split(":").filter(Boolean);
	const missing = [join(homedir(), ".local/bin"), "/opt/homebrew/bin"].filter(
		directory => existsSync(directory) && !current.includes(directory),
	);
	process.env.PATH = [...missing, ...current].join(":");
	return Bun.which(name, { PATH: process.env.PATH });
}
