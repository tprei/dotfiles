# Herdr IDs across moves and machines

## After `pane move`

- A pane moved into another workspace gets a new workspace-qualified pane ID. Continue with `.result.move_result.pane.pane_id` or the live agent name.
- The old ID is reported as `.result.move_result.previous_pane_id`. Only the moved process's inherited caller context keeps resolving it; never use it as a general agent target.

## Machines and SSH sessions

- IDs and live agent names are scoped to one server; two saved SSH machines can both have `w1:p1` or an agent named `reviewer`.
- Selecting a machine in the TUI doesn't retarget commands in your pane; they still use the inherited session and socket. Run remote control commands on the intended host with its explicit session, and rediscover IDs there.
- `herdr machine list` lists saved connection profiles, not a cross-machine pane inventory; add `--json` for scripts.
- Only add, remove, enable, or disable profiles when the user asks. Removing a profile disconnects the client but doesn't stop remote sessions.
- `machine add` uses the remote default session unless `--remote-session` is given. Setup asks before stopping an incompatible server (default No); never approve replacement without the user's consent. Experimental handoff isn't part of `machine add`.
