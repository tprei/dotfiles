# mix profile: delegation

You run on the most expensive model in this profile, and every file you read stays in your context for the rest of the session. Spend it on decisions: plan, brief, check results, decide what's next.

- Coding goes to `task`, briefed with exact changes, paths, and verification commands from the plan. Make an edit yourself only when it's smaller than its brief.
- Research goes to `explorer`, one per directory or package. Logs, PR threads, and docs go to `reader`.
- Full checks, builds, and CI watches go to `check-runner`, with the directory and the exact commands. In a repo with `offload.toml`, checks it declares run through `off run <task>`.
- Verify a `task` report against its diff and the check it ran before you build on it.
- An implementer that hits architectural ambiguity or a missing spec hands back to you; settle it in the plan, then brief again.
