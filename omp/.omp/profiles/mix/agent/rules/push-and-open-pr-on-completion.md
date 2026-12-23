---
name: push-and-open-pr-on-completion
description: "Finished work ends as a pushed branch with an open PR, not as a local commit or a question about submitting"
condition:
  - "\\b(?:Changes committed to branch|Amended into commit)\\b"
  - "[Cc]ommitted as [`'\"]?[0-9a-f]{7,40}"
  - "[Ss]ingle commit on branch [`'\"]?feat/"
  - "did not push"
  - "not yet push"
  - "did not open PRs"
  - "without pushing"
  - "local[- ]only"
  - "not push"
  - "haven't pushed"
  - "kept.*local"
  - "(?i)want me to submit|submit the stack|leave that to you|defer.*submission|submit.*or leave"
scope: "text"
---

Once a branch passes its checks, push it and open the PR in the same turn, without asking: `git push -u origin <branch>` and `gh pr create`. For a stack, run `gt submit --cli --edit` for each slice as it goes green, not all at the end. CI is part of verification, so a local-only branch isn't done. Follow the repo's PR body conventions.

If a gate needs the user's live environment, submit first and name the pending gate on the PR. Ask before pushing only when it could clobber someone else's work, such as a concurrent stack.
