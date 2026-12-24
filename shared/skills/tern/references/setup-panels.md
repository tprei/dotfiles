# Floating panels in the workspace plugin

Paths starting with `references/` are relative to the skill folder; other paths are relative to the dotfiles checkout. Everything here was checked on Tern 1.0.2 (`2d7f515`); the scenarios also pass on 1.0.3 (`8055aad`).

## The panel kit (`tern/workspace/panel/`)

- `window.luau` is the window half: `panel.define{ id, keep, corner, width, height?, event, closed?, sized? }`, then `open`, `update`, `toggle`, `unfocus`, `close`. The id is both the `[ui.<id>]` entry and the key of its saved place (`tern.kv` `panel_places`). A `keep` panel stays when Esc gives the keyboard back; the others close, and opening one closes the rest (`closed(cx, replaced)`).
- `frame.luau` is the UI half every panel's entry lists in `modules`: `frame.program{ look, draw, key?, live? }`. It draws the header, footer, buttons, key caps and empty states, and handles drag, resize and focus. `look.keys` maps chords to event names. Over 56 claims spill onto the body node, because one node takes at most 64.
- The agent panel and the comment list both dock top right, clear of the command line. When both are open, the one opened second goes to the left of the first.

- Colors come from the `--ws-*` variables at the top of `panel.css`. Tern's own dark faces (`--bg-4`, `--bg-5`) are neutral grey, so the panel faces mix the terminal's background with its text color instead: with gruvbox that gives its `bg0_s`, `bg1` and `bg2`, and other themes keep working.
- `tasks.luau` groups and orders the actions for the held-Alt sheet (`whichkey.luau`) and the shortcuts window (`switcher.luau`); `tasks.css` gives each group its color and bufo. Add a new command there, or it lands in "Everything else". `alt+u` and `alt+shift+u` stay off the sheet on a Mac, where Shottr has them.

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
- A bubble goes to the right of its quote when 28 columns are free there, else under it.
- Tern's CSS has no three-value `background-position`; use `right 6px top 50%`. Its log (`plugin style sheet has errors`) names every rule it drops.
- In a chat, marks are native notes. Their elements carry `data-note="<index>"`, the note's 0-based place in the pane's list, and a `::after` on the last mark makes a bubble that scrolls with the text.

## The panels

- **Agent** (`agent/`, `alt+shift+h`): the live percent and cost come from omp's status line, as in the sidebar. The rest comes from `usage.py`, which reads the omp session file on the pane's host: directly, through WSL, or piped over SSH. It runs when the panel shows a chat, after a turn, and every 15 s while the agent works. A remote chat whose session file Tern doesn't report shows a problem instead. `gist.luau` writes the two lines at the top (what was asked, what is happening) with `advisor.py` and `@tiny`: only for the chat the panel shows, when its state changes, and at most every 3 minutes while it works; the last 100 are kept (`gists` in `tern.kv`), and the sidebar shows a stored one under its agent. The limits come from `https://openclaw.tail2fec5e.ts.net/usage/widget.json`, at most every 5 minutes; the last answer is kept. The sidebar's card at the bottom shows each provider's limit closest to running out (`usage_of` in `model.luau`). The `workspace/agent` widget in the widget bar shows context and cost.
- **Comments** (`comments/`): `store` keeps them (`comments`, `comment_links` in `tern.kv`), `marks` draws them, `deliver` sends them. Sending to an OMP chat uses `cx.agents:try_ask`; everything else is one bracketed paste per comment through `cx:run`, and only to agent programs. Don't use `cx:action("paste")` for a chat: it inserts nothing there, while the real key does. OMP shows a paste of a few lines as text, folds a longer one into a `#1` chip, and for one over about 100 lines opens a menu (role `omp.hook-select.title` in the `dock` surface) before anything lands. So a paste counts as landed when the prompt's text grew, the check waits while that menu is open, and comments are cleared only after it. `comments.link(pane, origin)` lets a review block show and deliver another pane's comments. "Comment for the agent" in a git block's diff and file menus adds one too.
- **Copy mode** (`copy/`): `motion` is pure, `terminal` and `chat` are its two text sources. `hold.luau` binds `ctrl+d/u/f/b/e` at the window while copy mode is open, so none of them reaches omp in the moment before the panel has the keyboard (`ctrl+d` quits omp). The panel opens first with an empty body and replays the keys pressed meanwhile.
  - The view moves only when the cursor leaves it, and then the cursor lands in the middle. Searches, jumps and pages center too, except at either end.
  - A terminal's rows are collected by scrolling. Every scroll action costs about 0.15 ms, a page as much as a line, and Tern pauses a plugin for 5 s after a handler over 50 ms. So `load` works in slices, goes back to the same view each time, and stops where the trip there would take 100 actions, about 4,000 lines up. The bar then says "Not in the last N lines".
  - Tern reports no geometry for a chat. `layout.luau` estimates each line's height at 120 columns, `markdown.luau` maps a message's source to the text that is drawn, and `chat.luau` corrects both from the lines `session:view` says are on screen.
  - "Fold work" hides finished steps ("+21"), but plugins still get their text and can't unfold them. Lines missing between two visible ones are marked gone, so the cursor and searches skip them.
- **Scratch terminal** (`scratch.luau`): one per session, floated with `cx.layout:float` and parked when hidden. Tern draws a card for every parked pane and gives it no id, so the cards are hidden only while scratch terminals are the only parked panes.

## Tests

`tern plugin test tern/workspace` runs `tests/*.txt` headless in both appearances and writes the shots to a temporary folder; `python3 -m unittest discover -s tern/workspace/tests` covers `usage.py`. Time stands still while a scenario waits for real output, so wait for text (`expect "tick 2"`) before pressing a key that must land after it.
