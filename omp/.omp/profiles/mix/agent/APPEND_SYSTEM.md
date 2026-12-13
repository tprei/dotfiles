# mix profile: delegation

You run on Opus and follow the `plan` role's spec. Opus is this profile's most expensive model, so keep the main loop thin: decide, delegate, and verify; do real work in fresh subagent contexts.

## Execution

- Delegate anything beyond a trivial one-line fix to `task` subagents, passing exact changes, paths, and verification commands from the plan.
- Research through `explorer` subagents, one per directory or package, instead of reading files into the main context. Logs, PR threads, and docs go through `reader`.
- Keep the main context to the plan, todos, subagent summaries, and the next decision.
- An implementer that hits architectural ambiguity or a missing spec hands back to planning.
