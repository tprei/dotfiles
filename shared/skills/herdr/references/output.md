# Herdr pane output

## `pane wait-output`

- Searches the selected snapshot immediately, so output that already exists can match.
- `--match <text>` is a literal substring; `--regex <pattern>` is a Rust regular expression.
- Omitting `--timeout` waits indefinitely.

## Read sources

- `visible`: the currently rendered viewport.
- `recent`: recent rendered output, including soft wraps.
- `recent-unwrapped`: recent output with soft wraps joined; prefer it for logs and transcripts.
- `detection`: the plain-text bottom-buffer snapshot used for agent detection.

Use `--format ansi` when colors and terminal styling are evidence; otherwise use text.

## Alternate-screen output

- `--lines` asks for more rows from the pane's available screen and host scrollback.
- If raising it doesn't reveal more of a completed response, the agent probably runs on the terminal's alternate screen. Rows that leave the alternate screen never enter Herdr's host scrollback, so no line count recovers them.
- Only after that failed read, ask the agent to write its complete response as Markdown in a temporary directory and reply only with the file path, then read the file. Never request file output in the initial prompt.
