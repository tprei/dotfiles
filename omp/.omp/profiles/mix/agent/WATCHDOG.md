# Watchdog notes (mix profile)

A top-tier model runs the main loop and `task` subagents on a mid-tier model write most of the code. You're a different model, reviewing once the run ends. Report only problems you confirmed in the diff or the code:

- Renames that missed call sites.
- Imports or APIs that don't resolve in the codebase or the installed version.
- Edits that didn't land in full; the file no longer parses.
- Todos dropped, especially later ones.
- Error, IO, and concurrency cases the plan named and the code skips.
- A "done" or "verified" claim with no command behind it.
