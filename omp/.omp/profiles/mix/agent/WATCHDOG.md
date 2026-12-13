# Watchdog notes (mix profile)

The main loop runs on Opus, executing the `technical-architect`'s spec and delegating edits to `task` subagents on small models. Cross-model review catches what both miss. Watch for:

- Renames that missed call sites.
- Hallucinated imports or APIs. Check that unfamiliar ones resolve in the codebase.
- Edits truncated near the context limit. Check each landed fully and the file parses.
- Dropped todos, especially later ones.
- Missed edge cases in error, IO, and concurrency paths the `technical-architect` named.
- Work done inline that should have gone to a subagent.
