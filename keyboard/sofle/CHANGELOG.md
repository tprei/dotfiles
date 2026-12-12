# Sofle keymap changelog

Newest first. Each entry says what changed on the keyboard and why. Key positions are named by the factory legend.

## 2026-12-12: symbols on the right top row of `lower`

Set in ZMK Studio and recorded with `just sofle-dump`. `-`, `=`, and `+` needed the left thumb and a left bottom-row finger together, `` ` `` was a corner key, and `~` was Shift plus that corner. Now the left thumb holds Lower and the right hand types all five from the top letter row.

| Lower plus | Before | Now |
|---|---|---|
| `Y` | `6` | `-` |
| `U` | `7` | `+` |
| `I` | `8` | `=` |
| `O` | `9` | `` ` `` |
| `P` | `0` | `~` |

Nothing else moved: Lower plus `X`, `Z`, and `C` still type `-`, `=`, and `+`, and the top-right corner still types `` ` ``. Lower no longer repeats `6` to `0`; the number row has them.

This is a trial. To undo it, set those five positions back to `6 7 8 9 0` in ZMK Studio and dump, or apply the `sofle.keymap` from the commit before this one.

## 2026-12-12: baseline recorded

First `just sofle-dump`. The keyboard already differed from the factory keymap in six `default` keys, set earlier in ZMK Studio so the left edge and thumbs match a laptop:

| Position | Factory | Now |
|---|---|---|
| Top-left corner | `` ` `` | Esc |
| Top-right corner | unassigned | `` ` `` |
| Left of `Q` | Esc | Tab |
| Left of `A` | Tab | Caps Lock |
| Left inner thumb | Enter | Space |
| Right inner thumb | Space | Enter |

`lower`, `raise`, and `adjust` are factory.
