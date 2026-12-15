# Herdr agent lifecycle and waits

## States

- `idle` and `done` both mean ready for input. The CLI/API distinguishes them by the server's seen state; explicit focus commands mark the target seen, reads don't. Each TUI client tracks viewed completions independently, so its Done badge can differ from the CLI or another client.
- `working`: the agent is running a turn.
- `blocked`: Herdr recognized an approval or question UI.
- `unknown`: an agent is present but unclassified; it doesn't prove completion.

## `agent start`

- Returns only after Herdr detects the expected agent in that pane, ready for interactive input. Startup timeout defaults to 30 seconds.
- If the agent is blocked during startup, it returns `agent_not_ready` immediately but keeps the name usable for `agent read` and `agent send-keys`. Wait for idle before prompting.

## `agent prompt`

- Honors the pane's live bracketed-paste mode and sends text plus encoded Enter as one ordered submission. Success means both were written, not that the agent started a turn. Submit delay grows with prompt size for Codex on Windows.
- Rejects an agent already at an approval or question dialog with `agent_blocked` before sending any input.
- `--wait` waits for the first settled `idle`, `done`, or `blocked`; don't repeat those defaults with `--until`.
- With `--wait` from a non-working state, the prompt must produce observed `working` or `blocked`. Herdr waits up to 5 seconds after submission; unrelated `idle`, `done`, or session changes don't count. No activity returns `agent_prompt_stalled`; the caller timeout expiring first returns `timeout`.
- The caller timeout includes submission time. Without a timeout, the settled wait is indefinite once activity is observed.
- The wait tracks lifecycle state, not a specific turn; if the agent is already working, completion of the active turn may satisfy it.

## `agent wait` and keys

- Without `--until`, `agent wait` uses the same settled defaults as `agent prompt --wait`. Use `--until` for state-specific workflows, such as waiting for an already-running agent to request input.
- `agent send-keys` takes logical keys (`esc`, `ctrl+c`) and validates all keys before writing any bytes.
- If a wait fails or returns `blocked`, inspect `agent get` and `agent read` before deciding what input to send.
