# Sofle V2 keymap

The Mechboards wireless Sofle V2 runs ZMK with ZMK Studio enabled. `sofle.keymap` is the keymap as stored on the keyboard, in ZMK devicetree syntax, and `just sofle-dump`, `just sofle-diff`, and `just sofle-apply` read and write it over the same USB RPC that ZMK Studio uses. Nothing here flashes firmware.

![Sofle layers](diagrams/sofle.svg)

## Files

- `sofle.keymap`: the four layers (`default`, `lower`, `raise`, `adjust`) read from the keyboard. Git history of this file is the history of the layout.
- `physical-layout.json`: key positions reported by the keyboard, in 1/100 key units. The local typing trainer draws its on-screen keyboard from this file and `sofle.keymap`.
- `diagrams/sofle.svg`: drawn from `sofle.keymap` by keymap-drawer (`just sofle-draw`).
- `vendor/sofle.keymap`: Mechboards' factory keymap, copied unchanged from [`MechboardsLTD/zmk-config@f33c812`](https://github.com/MechboardsLTD/zmk-config/blob/f33c8122b4c77cba9d39e8ca2bf7946b1bf16be8/config/sofle.keymap) (branch `refresh_mips`). It also holds what the RPC can't read: the encoder bindings, the rule that `lower` plus `raise` gives `adjust`, and the LED and display overrides.
- `tool/`: the Bun CLI behind the recipes.
- `CHANGELOG.md`: one entry per layout change, with the reason.

## Changing keys

The left half must be on a USB cable to the Windows PC, the recipes run in WSL, and no browser tab may have ZMK Studio connected (the serial port is exclusive).

ZMK Studio is the way to change keys. Edit and save there, type on the change on each OS you use, then record it:

```sh
just sofle-dump          # keyboard -> sofle.keymap, physical-layout.json, diagrams/sofle.svg
git diff keyboard/sofle  # review, add a CHANGELOG entry, commit
```

The file can also be written back, which is how a rollback or a replay onto a reset keyboard works without clicking through Studio:

```sh
just sofle-apply         # dry run: lists the bindings that would change
just sofle-apply --yes   # writes those bindings, saves, reads the keymap back, compares, and redraws the diagram
```

The read side of the tool has run against this keyboard. The write side has only run against a fake device in the tests, so make your first few changes in Studio and treat the first `--yes` as a trial: start with one binding you can check at once.

`just sofle-diff` compares the file with the keyboard and exits 1 when they differ. Both recipes take `--file PATH`, relative to the repo root. Before it writes anything, `--yes` copies the keyboard's current keymap to `~/.local/state/sofle/backup-<timestamp>.keymap`. If a write or the save fails, the tool tells the keyboard to discard what it wrote. After a verified apply of `sofle.keymap` the tool rewrites that file with canonical key names, so keep notes out of it.

To roll back, check out an older `sofle.keymap` and apply it. You can also apply a backup directly with `--file`. The tool then leaves `sofle.keymap` alone, because it may hold edits you haven't committed, so that file, the diagram, and the trainer still describe the old keymap. `just sofle-dump` then records what the keyboard holds, and it overwrites `sofle.keymap`. If that file has edits you want to keep, commit or stash them first (`git stash push -- keyboard/sofle/sofle.keymap`). After the dump, run `just sync` in the trainer.

The tool changes key bindings only. It can't add, remove, rename, or reorder layers, change encoders, or touch Bluetooth bonds. It refuses a keyboard whose name isn't `Sofle`, and one with unsaved ZMK Studio edits. Bindings use ZMK names (`&kp MINUS`, `&mo 1`, `&bt BT_SEL 0`), one canonical name per key; a key code it has no name for is written as a hex literal that applies back unchanged. A key bound to a behavior the tool doesn't know (the encoder behavior, an RGB color command) makes the dump stop with the behavior's name instead of guessing.

After a layout change, run `just sync` in the trainer checkout (`~/keybr-sofle`) so its key hints match.

## What is verified

- Read from the keyboard on 2026-12-12 over USB (`1D50:615E`): device name `Sofle`, 60 keys, layers `default`, `lower`, `raise`, `adjust`, Studio unlocked, and 22 behaviors.
- The stored `lower`, `raise`, and `adjust` layers equal the vendor keymap. `default` differs in six keys (see `CHANGELOG.md`): `just sofle-diff --file keyboard/sofle/vendor/sofle.keymap` lists them.
- Not verified: the controller board, PCB revision, display, and the exact firmware build. The vendor repository builds `nice_nano_v2` with `sofle_left nice_view_adapter nice_view_gem` on ZMK `v0.3`; treat that as the likely build, not a confirmed one.

## Recovery

- A wrong binding: apply an older `sofle.keymap` or a backup, or fix the key in ZMK Studio. Studio connects over USB whatever the keymap is, and this firmware has Studio locking off.
- Back to factory keys: ZMK Studio's **Restore Stock Settings** reloads the keymap compiled into the firmware.
- Don't flash `settings_reset` to fix a keymap. It clears all stored settings, including the pairing between the halves and every Bluetooth host.
- Reflashing is only needed for things Studio can't express (new behaviors, macros, combos). Confirm the hardware first, keep the vendor firmware at hand, and graft these bindings into `vendor/sofle.keymap` rather than building this file alone.

## Modifiers by operating system

The keyboard sends plain keys; the OS gives them meaning. Details are in the root README under **Windows keyboard** and **MacBook keyboard**.

| Sofle key | Windows (AutoHotkey, `windows/keyboard.ahk`) | macOS (Karabiner) |
|---|---|---|
| Caps, left of `A` | Hold for GlazeWM workspaces and focus; tap sends Esc in terminals; Caps Lock itself is off | Hold sends Ctrl+Option+Cmd for AeroSpace; tap sends Esc in terminals |
| Ctrl+Space | Raycast | Raycast (sent as Cmd+Space) |
| Left Alt thumb | Alt: Herdr and Tern chords | Right Cmd |
| Left GUI thumb | Win | Option, which is the Alt for Herdr and Tern chords |
| Right Alt thumb | AltGr for Portuguese characters | Option, not remapped |

The Karabiner rules have no device filter, so they apply to the Sofle on a Mac as they do to the built-in keyboard. That column comes from the config, not from a test with the Sofle on the Mac.

## Costs of the current layout

Counted from `sofle.keymap`; the trainer's per-key timings show which ones hurt in practice.

- `_` takes three keys: Shift, Lower, and `X`.
- `-`, `+`, `=`, `` ` ``, and `~` are Lower plus `Y`, `U`, `I`, `O`, and `P`: left thumb holds Lower, right hand types. `~` is on the pinky.
- The older positions still work: Lower plus `X`, `Z`, and `C` for `-`, `=`, and `+`, and the top-right corner key for `` ` ``.
- Backspace is a right-pinky reach above `;`, or Raise plus `'`.
- Arrows are Raise plus `I`, `J`, `K`, `L`, an inverted T, while Vim and the pane keys use `H`, `J`, `K`, `L`.
- Lower repeats `1` to `5` on `Q` to `T`; those five slots are free for symbols.

## Trial in progress

Since 2026-12-12 the right top row of `lower` types `-`, `+`, `=`, `` ` ``, and `~` (see `CHANGELOG.md`). Keep it only if the trainer's timings and your hands agree after a few days. `P` is a pinky key; if `~` there strains, swap it with a key you type less. In Studio's key list, `=` is **Keyboard Equals and Plus**, and `+` is that same key with **L Shift** selected. **Keypad Plus**, **Keypad Equals**, and **Keypad Equal Sign** are different keys: the first dump of this trial had two of them, and the tool shows such a key as a hex code like `&kp 0x00070057`.

## Trials not applied yet

Try one at a time: set the keys in ZMK Studio, check that each one types what you expect on Windows and macOS, then run `just sofle-dump` here and `just sync` in the trainer. Type on it for a few days and keep it only if the trainer's timings and your hands agree. The binding names below are what the dump will show.

1. Underscore without Shift: put `_` (`&kp UNDER`) on a free `lower` slot under a strong finger, for example the `T` position, now `5`.
2. Thumb Backspace, reversible form: in `lower`, set the right inner thumb, now transparent and so Enter, to Backspace (`&kp BSPC`). Left thumb holds Lower, right thumb taps Backspace, and the base layer stays as it is on every other keyboard you use.
3. Thumb Backspace, full swap: in `default`, set the right inner thumb to Backspace and the key above `;` to Enter (`&kp RET`). More comfortable for long edits, but Enter moves away from where a laptop has it, and the old Backspace reflex then presses Enter.
4. Arrows on `H`, `J`, `K`, `L` in `raise`: move Left, Down, Up, Right there and put Page Up and Page Down on `Y` and `N`, with Home and End on `U` and `O`.
