---
name: offload
description: Run declared tasks via the off CLI on Sprite workers. Use if offload.toml exists, before heavy tests, or to offload X.
---

# Offload

`off` runs a repo's declared tasks on locked-down Sprite workers. For heavy work, run a declared task with `off run` instead of its command.

Use when the repo's git top level has `offload.toml`, or before heavy tests, builds, typechecks, or soak runs in that repo.

## Workflow

1. Run `off plan` once, from inside the repo. It makes no network calls. It lists each task with its `where`, `shards`, `timeout`, and `run` command. A parallel task shows its step labels in the run column instead.
2. For any listed task, run `off run <task>` instead of its command. It prints nothing while the task runs, then the errors if it failed, the result, and the path of the full log. Don't add `-v`: it streams the whole log into your context. omp blocks the plain command and names the task, except on machines with more memory than the repo's `sprites_up_to_gb` (see Small machines). Put `OFF_LOCAL=1` directly before the command to run it on this machine, only when it needs services or files from this machine, when you need the files it writes, or when `off` itself failed with exit 125. Tasks with `where = "local"` also go through `off run`. They run on this machine in the repo root and return the command's exit code.
3. Pass extra arguments after `--`: `off run <task> -- <args>`. They are shell-quoted and appended to the task command. A parallel task takes none; `off` rejects them.
4. Shards are automatic. Sprite tasks with `shards` above 1 run in parallel on that many workers, and output lines get an `[i/n]` prefix. The exit code is that of the first failing shard, in shard order. Do not start shards yourself. A parallel task runs its steps at once, and a `[label] exited N` line gives the result of each. In the full log, each output line has a `[label]` prefix. Its exit code is that of the first failing step, in declared order.
5. Before a Sprite run, `off` syncs the files `git ls-files -co --exclude-standard` lists to the worker, so uncommitted edits and new files are tested. Anything git ignores, and `.git` itself, is not synced. During a run, network access is limited to the `egress` domains in `offload.toml`.
6. A worker is built from `[setup]` the first time it is used, and again after a change to `[setup]` or to its `inputs` files. Setup sees only the `inputs` files. Expect that run to be slow.
7. Sprite tasks pull their `artifacts` paths back after the run to `~/.local/state/off/artifacts/<repo>/<run_id>/<shard>/` (under `$XDG_STATE_HOME/off` when that is set). A missing path is a warning, not a failure.
8. The user can follow the live log: `off watch RUN_ID [--shard N]` follows a shard's log in any terminal, and `off run` opens a Tern session per Sprite shard only from an interactive terminal, so agent shells never get one.
9. `off exec -- <command>` runs a test, build, lint or typecheck command no task declares, on a Sprite worker, with `--timeout` (default 30m). Use it only when the user asks to offload something no task covers. It refuses anything else with exit 64, before running it: run it locally.

## Small machines

A machine with 8 GB of memory or less freezes when sessions run checks side by side. `off runs-here` exits 0 only on bigger ones. A git hook that runs checks uses it like this, so that any failure of `off` picks the Sprite:

```sh
if ! command -v off >/dev/null || off runs-here; then
  ./check.sh
else
  off run check
fi
```

A repo can set `sprites_up_to_gb = N`, a top-level line in its `offload.toml`:

- Machines with N GB or less send its tasks to Sprites, and count as small there even above 8 GB.
- Bigger machines run its tasks themselves: `off run <task>` starts no Sprite. With `0`, no machine uses Sprites for them, and those with 8 GB or less still queue.
- Without the line, every machine sends declared tasks to Sprites.

`off plan` prints which applies. Before adding the line, check that each task's `run` is safe in a real checkout, where `.git` exists.

On a small machine, omp also blocks tests, builds, linters, typecheckers and Docker that no task covers. In this order:

1. `off run <task> -- <args>` when a declared task fits.
2. `off exec -- '<command>'` for any other test, build, lint or typecheck, without asking first. It needs an `offload.toml` in the repo.
3. `off local -- '<command>'` when the command needs this machine's files or services, the repo has no `offload.toml`, or `off` refused it or exited 125. Use it in place of `OFF_LOCAL=1`. It runs one command at a time across all sessions, at low priority, and waits up to 30 minutes for its turn and 25% free memory. Give the bash call a timeout of 3600 so waiting doesn't kill it.

`off run` of a `where = "local"` task waits in the same queue, so it needs the same timeout. Don't put dev servers in it: they would hold the only slot. Docker goes through `off local` too, with one worker and `--rm`, then `orb stop`. The queue doesn't track what a command leaves running, such as `docker compose up -d`, so stop that yourself.

## Exit codes

- `75` with `gave up waiting`: `off local` never got its turn and nothing ran. Retry once later, then report it.
- `64` with `off: refusing to offload`: `off exec` refused the command before starting a worker. Run it locally.
- Any other non-zero code not listed below is the task's own exit code. `off run` prints the errors: fix the cause or report it. If the cause isn't there, search the full log at the path after `full log:`. Do not rerun it unchanged. For a parallel task, the `[label] exited N` lines name the failing step.
- `124`: the task timed out. Read the log to see where it stopped. Do not rerun it unchanged. Changing `timeout` means editing `offload.toml`, which needs the user.
- `125` with an `off: error: <msg>` line: an off or infrastructure error. Without that line, it's the task's own exit code. Retry once only if the message says the worker was busy or unreachable. A `lost the task` message means off already retried, so don't retry. If it still fails, run the command here with `OFF_LOCAL=1` and include the message in your answer.
- `130`: the run was interrupted, and off stopped the remote task. Don't retry unless the user asks.

## Rules

- Never call `sprite` directly. `off` owns worker creation, network and privilege policy, and sync.
- Never edit `offload.toml` without the user. If no task covers a test, build, lint or typecheck command the user wants offloaded, or this is a small machine, use `off exec`. Quick commands (versions, file reads, git) always run locally.
