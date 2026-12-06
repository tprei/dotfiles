#!/bin/bash
set -euo pipefail

level_glyphs=(
  $'\xf3\xb0\x81\xba'
  $'\xf3\xb0\x81\xbb'
  $'\xf3\xb0\x81\xbc'
  $'\xf3\xb0\x81\xbd'
  $'\xf3\xb0\x81\xbe'
  $'\xf3\xb0\x81\xbf'
  $'\xf3\xb0\x82\x80'
  $'\xf3\xb0\x82\x81'
  $'\xf3\xb0\x82\x82'
  $'\xf3\xb0\x81\xb9'
)
charging_glyph=$'\xf3\xb0\x82\x84'

status=$(pmset -g batt)

if percent=$(grep -Eo -m1 '[0-9]+%' <<< "$status"); then
  if [[ $status == *"; charging;"* ]]; then
    glyph=$charging_glyph
  else
    bucket=$(( (${percent%\%} + 5) / 10 ))
    if (( bucket < 1 )); then
      bucket=1
    elif (( bucket > 10 )); then
      bucket=10
    fi
    glyph=${level_glyphs[bucket - 1]}
  fi
  sketchybar --set "$NAME" "icon=$glyph" "label=$percent" drawing=on
else
  sketchybar --set "$NAME" drawing=off
fi
