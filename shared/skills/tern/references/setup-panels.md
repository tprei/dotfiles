# Floating panels in the workspace plugin

Paths starting with `references/` are relative to the skill folder; other paths are relative to the dotfiles checkout. Everything here was checked on Tern 1.0.2 (`2d7f515`).

## The panel kit (`tern/workspace/panel/`)

- `window.luau` is the window half: `panel.define{ id, keep, corner, width, height?, event, closed?, sized? }`, then `open`, `update`, `toggle`, `unfocus`, `close`. The id is both the `[ui.<id>]` entry and the key of its saved place (`tern.kv` `panel_places`). A `keep` panel stays when Esc gives the keyboard back; the others close, and opening one closes the rest (`closed(cx, replaced)`).
- `frame.luau` is the UI half every panel's entry lists in `modules`: `frame.program{ look, draw, key?, live? }`. It draws the header, footer, buttons, key caps and empty states, and handles drag, resize and focus. `look.keys` maps chords to event names. Over 56 claims spill onto the body node, because one node takes at most 64.
- Panels docked in the same column (agent top right, comments bottom right) split its height 55 to 45.

## Focus

- A panel keeps the keyboard while it is `role="dialog" aria-modal="true"`. Without that, any output in the pane and any `cx:action` moves the focus back to the terminal, unless a text field in the panel has it. Unclaimed global shortcuts still fire, and a click outside hands the keyboard over.
- Don't use `trap = "modal"` for this: `cx.session:view` returns nil under it, so nothing can read the screen, and clicks outside go nowhere.
- Take the keyboard with `ui.layer(ROOT, "popover", { trap = "none", focus = key })`, from `ui.after(0, …)`. Give it back by presenting `"hidden"` and then `"popover"` without `focus`. Present `"hidden"` first when the panel already has it, or Tern remembers the panel itself as the place to return to.
- Inside a text field Tern keeps Alt chords for typing; only Ctrl chords, Enter, Esc and the arrows can be claimed there. The Mac's layout is US-International, where Option types letters and `^ ' ~` are dead keys, so claim chords and never decode typed characters.
- `ui.send` works only while the bundle handles an event. From `mount`, `update` or a timer it is dropped or faults the panel.

## Drawing on a terminal (`tern/workspace/terminal/`)

- `screen.rows` returns the visible rows; `cx:action("scroll_line_up")` and the next `screen.rows` are synchronous, about 1 ms each.
- `cells.paint(owner, marks, cursor?, bubble?)` draws on the focused terminal by cell. In a pseudo-element of `.tn-pane.on .tv-grid`, `1ch` by `1lh` is exactly one cell at any font size. Never set `position` on `.tv-grid`: it collapses to no height.
- The hint letters use the same pseudo-elements, so they run between `cells.suspend(true)` and `cells.suspend(false)`.
- In a chat, marks are native notes. Their elements carry `data-note="<index>"`, the note's 0-based place in the pane's list, and a `::after` on the last mark makes a bubble that scrolls with the text.

## The panels

- **Agent** (`agent/`, `alt+shift+h`): the live percent and cost come from omp's status line, as in the sidebar. The rest comes from `usage.py`, which reads the omp session file on the pane's host: directly, through WSL, or piped over SSH. It runs when the panel shows a chat, after a turn, and every 15 s while the agent works. A remote chat whose session file Tern doesn't report shows a problem instead. The limits come from `https://openclaw.tail2fec5e.ts.net/usage/widget.json`, at most every 5 minutes; the last answer is kept. The `workspace/agent` widget in the widget bar shows context and cost.
- **Comments** (`comments/`): `store` keeps them (`comments`, `comment_links` in `tern.kv`), `marks` draws them, `deliver` sends them. An OMP chat gets them through `cx.agents:try_ask`, any other program as a bracketed paste through `cx:run`. `comments.link(pane, origin)` lets a review block show and deliver another pane's comments. "Comment for the agent" in a git block's diff and file menus adds one too.
- **Copy mode** (`copy/`): `motion` is pure, `terminal` and `chat` are its two text sources. A terminal's rows are collected while scrolling, so a selection can span the scrollback. In a chat the view follows the cursor by estimated line heights, since Tern reports no geometry.
- **Scratch terminal** (`scratch.luau`): one per session, floated with `cx.layout:float` and parked when hidden.

## Tests

`tern plugin test tern/workspace` runs `tests/*.txt` headless in both appearances and writes the shots to a temporary folder; `python3 -m unittest discover -s tern/workspace/tests` covers `usage.py`. Time stands still while a scenario waits for real output, so wait for text (`expect "tick 2"`) before pressing a key that must land after it.
