---
name: bufo
description: Put bufo emojis (the frog set) on the user's Herdr app UI - which bufo means what, sizing, placement, adding images. Use when adding or changing any overlay, dialog, tab, window, card, button, or comment in the dotfiles' herdr-app/
---

# Bufo

Give every piece of UI you build for the user a bufo, drawn from the images in the dotfiles checkout's `herdr-app/bufo/`, sized and placed the same way everywhere.

**Announce at start:** "I'm using the bufo skill to add bufos."

## When to use

- "Use bufos", "add a bufo to X", "this needs a bufo".
- Any new or changed overlay, dialog, tab, window, card, toast, button, empty state, or comment in a Herdr app mod (`herdr-app/mods/`), even when the user doesn't mention bufos: new UI without one is unfinished.
- Adding bufo images to the set.

## Layout

- `herdr-app/bufo/`: the images, linked to `~/.config/herdr-app/bufo/` by `just herdr-app`. A mod references one as `image("bufo/<file>")`. GIFs render and animate. Every image is an unmodified copy from [all-the-bufo](https://github.com/knobiknows/all-the-bufo); never add one from anywhere else.
- `~/.cache/all-the-bufo/all-the-bufo/`: the full public set (about 1,700 images), present only if the user cloned it.

## Rules

- **Every surface gets one.** An overlay, dialog, card, or window gets a bufo in its header. A comment or annotation gets one beside its note. A primary button gets one before its label. An empty or error state gets one above its text. A notice (`notify`) passes one as `icon`.
- **One per spot.** Never two bufos side by side.
- **Never a bufo alone.** Every button shows a text label next to its bufo, however small the button (`Fork`, `Reader`); a bufo by itself is unreadable at 16 px and never replaces a label.
- **Size explicitly.** `image("bufo/<file>").w(n).h(n).flex_none()`; `.size(n)` is ignored for images and the frog renders huge. Use 16 px in rows, buttons, and beside comments (18 px in the sidebar's scaled rows, through its `scale.js`), 18 to 22 px in headers, and 28 px in empty and error states.
- **Spacing.** A 6 px gap between the bufo and its label. The row's height must not change when the bufo is added.
- **Keep the cues.** A bufo may replace a status glyph (spinner, dot), but color cues and text chips such as "Needs you" stay.
- **Match the meaning.** Pick by what the bufo is doing, from the table. When nothing fits, add an image; don't stretch a meaning.

| Meaning | File |
|---|---|
| Agent working, typing | `bufo-typing.gif` |
| Agent blocked, waiting on the user | `bufo-waiting.png` |
| Agent done | `bufo-done-check.gif` |
| Error, failure, something broke | `bufo-facepalm.png`; `bufo-cone-of-shame.png` when it was our mistake; `bufo-confused.gif` for input that makes no sense |
| Success notice | `bufo-yay-confetti.gif`, `bufo-celebrate.png` (still) |
| Quick confirmation, acknowledged | `bufo-thumbsup.png` |
| Pasted to prompt, sent | `bufo-salute.png` |
| Copied, captured | `bufo-photographer.png` |
| One comment or annotation | `bufo-left-a-comment.png` |
| Several comments, the pending list, the annotations card | `bufo-left-multiple-comments.png` |
| Add a comment, Annotate | `bufo-offers-a-comment.png` |
| Writing, a note being edited | `bufo-writes-a-doc.png` |
| Claude, a Claude session, the Reader's logo | `bufo-holds-claude-code.png` |
| Reading, docs, help, keys | `bufo-leads-the-way-to-better-docs.png` |
| Watching, jump to the agent | `bufo-eyes.png` |
| Rewind | `bufo-isnt-going-to-rewind-the-vhs-before-returning-it.png` |
| Fork, a session inside a session | `bufo-inception.png` |
| A ticket, an issue | `bufo-offers-you-an-urgent-ticket.png` |
| 2FA, a security key | `bufo-offers-yubikey.png` |
| A doc handed over | `bufo-offers-google-doc.png` |
| Search, extract | `bufo-detective.png` |
| Nothing found, empty state | `bufo-shrug.png` |
| A link, open in another page | `bufo-link.png` |
| CI passed / failed / running | `bufo-lgtm.png` / `bufo-everything-is-on-fire.gif` / `bufo-loading.gif` |
| Shipping, a merged PR | `bufo-shipit.png` |
| A group of spaces | `bufo-folder.png` |
| The clock, waiting on time | `bufo-watching-the-clock.png` |
| A notice with no better fit | `bufo-toast.png` |
| Cooking, a long task in progress | `bufo-chef.png` |
| Remote machines | `bufo-offers-the-cloud.png` |
| A new remote machine, a sandbox | `bufo-offers-a-sandbox.png` |
| Confirming a destructive action (stop, detach, delete) | `bufo-im-in-danger.png` |
| Deleting, a delete confirmation, something deleted | `bufo-trash-can.png` |

## Process

### 1. Find what needs a bufo

Read the mod you're changing and list its surfaces: headers, primary buttons, comments, empty and error states, and notices. Check what's already there with `rg -n 'bufo/' herdr-app/mods`.

### 2. Pick or add the image

Pick from the table. For a meaning it doesn't cover, look in `~/.cache/all-the-bufo/all-the-bufo/` (`rg --files ~/.cache/all-the-bufo | rg <word>`), copy the file unchanged into `herdr-app/bufo/`, and add a row to the table in this file. If that folder is missing, ask the user to run `git clone --depth 1 https://github.com/knobiknows/all-the-bufo ~/.cache/all-the-bufo`; the permission classifier blocks an agent from downloading the images, so don't try other routes.

### 3. Place it

Add the image with explicit width and height, following the rules. A mod that uses several keeps the file names in one small `bufo.js` module.

### 4. Verify

Reload and check the mod (`touch -h ~/.config/herdr-app/mods/<name>`, `herdr-app check ~/.config/herdr-app/mods/<name>`, `herdr-app status`), then look at it: `herdr-app shot /tmp/bufo.png` and read the picture. Confirm the size, the gap, and that nothing shifted or overlaps.

## Output

The surfaces that got a bufo and which one, a screenshot path for each you checked, and any image you added to the set.
