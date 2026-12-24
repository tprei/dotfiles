# Working with agent sessions and other machines

Checked on Tern 1.0.3 with omp agents.

A Tern window lists the agents of every machine it is connected to, so reading, waiting on or messaging an agent on the mini needs no SSH. Use SSH (`on`, below) for shell work: files, git, logs, processes.

From WSL call `tern.exe`. The Linux `tern` there looks for a daemon inside WSL and answers "no Tern is running". On the Mac and inside a Tern pane on Linux it is `tern`.

| Want | Run |
|---|---|
| Every agent: id, state, model, title | `tern.exe agents --json` |
| What an agent said and did | `tern.exe agents transcript ID --last N` (`--json` adds tool calls) |
| Wait until an agent is done | `tern.exe agents wait ID --timeout SECONDS --json` |
| Send a prompt | `tern-tell ID 'text'`, or `tern-tell ID - < file` |
| Send a prompt and get the reply | `tern-tell --wait SECONDS ID 'text'` |
| Start an agent on another machine | `on mini "tern new session NAME --cwd DIR -- omp"` prints its id there |
| Run a command on another machine | `on mini 'command'` |

States are `working`, `idle`, `waiting_input` (a question is open) and `exited`.

- An id from `tern.exe agents` differs from the id the same pane has in `tern ls` on its own machine. `tern.exe capture` and `tern.exe send` don't know the mini's panes; run those there: `on mini 'tern capture PANE --surfaces'`.
- `tern agents wait --until waiting_input` times out when a prompt was just delivered and the agent stopped on a question. `tern-tell --wait` handles this: it returns `"now": "waiting_input"`. Otherwise read the state from `tern.exe agents --json`.

## Sending a prompt

`tern-tell` hands the prompt to `cx.agents:try_ask` through the `tell` plugin (`tern/tell`), because Tern's command line has no command for it. `tern send` types into whatever has focus; don't use it to prompt an agent.

`status` in the output:

| Status | Meaning |
|---|---|
| `accepted` | The agent has it. One that is working takes it after the current turn |
| `queued` | Tern holds it until the agent can take it, for example until an open question is answered |
| `draft` | Not sent: the input box holds text the user hasn't sent, and sending would erase it |
| `busy` | Not sent: a prompt is already waiting there |
| `exited` | Not sent: the agent is gone |

It exits 0 for the first two, 1 when nothing was sent, 124 when it was sent and `--wait` ran out.

Another agent's session may be one the user is reading or typing in. Message it only when the user asked for that or it is a session you started. Say who you are in the text, since the prompt looks like the user's own.

## Shell work on another machine

`on HOST 'script'` runs bash on `mini` or `oracle`. The script arrives exactly as written: no second round of quoting, no zsh globbing, and `omp`, `node`, `bun` and `tern` on `PATH`.

- `on -C ~/dividimos mini 'git status'` runs in a folder.
- `on mini - < script.sh` runs a longer script. With a quoted command, standard input goes to the command: `on mini 'tar x -C /tmp' < files.tar`.
- `on --json mini '…'` returns `reached`, `exit`, `seconds`, `stdout` and `stderr`. Output over 20,000 characters is shortened, and `stdout_file` names the whole copy.
- `on --timeout 60 mini '…'` stops the command on the other machine, exit 124.
- `on: could not reach HOST` with exit 255 means the connection failed. Any other failure is the command's own.
- Work that must outlive the call goes in a Tern session there (`tern new session`), where the user can see it.

Copy files with `scp` or `rsync`, for example `scp file mini:/tmp/`. The mini and oracle accept connections only over Tailscale, and its access rules allow only some ports. Don't open ports, change those rules or start tunnels without asking.
