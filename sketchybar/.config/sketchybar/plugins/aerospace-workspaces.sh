#!/bin/bash
set -euo pipefail

workspaces=$(aerospace list-workspaces --all --json --format '%{workspace} %{workspace-is-visible} %{workspace-is-focused} %{monitor-appkit-nsscreen-screens-id}')
windows=$(aerospace list-windows --all --json --format '%{workspace} %{app-name}')
displays=$(sketchybar --query displays)

rows=$(jq -r -n \
  --argjson workspaces "$workspaces" \
  --argjson windows "$windows" \
  --argjson displays "$displays" \
  'INDEX($workspaces[]; .workspace) as $ws
  | INDEX($displays[] | select(.["arrangement-id"] > 0); .["arrangement-id"]) as $ds
  | (reduce $windows[] as $w ({}; .[$w["workspace"]] += [$w["app-name"]])) as $groups
  | ["Tern", "Chrome", "Chat", "Spotify", "", "", ""] as $defaults
  | range(7) as $i
  | ($i + 1 | tostring) as $n
  | $ws[$n] as $w
  | ($groups[$n] // []) as $apps
  | (if ($apps | length) == 1 then $apps[0] else $defaults[$i] end | gsub("\\p{Cc}"; " ")) as $name
  | (if $name == "" then $n else "\($n) \($name)" end) as $label
  | ($apps | unique) as $kinds
  | (if ($kinds | length) == 1 and $kinds[0] != "" then $kinds[0] | gsub("\\p{Cc}"; " ") else "-" end) as $app
  | ($ds[($w["monitor-appkit-nsscreen-screens-id"] | tostring)]) as $d
  | if $w == null or $d == null
    then ["workspace.\($n)", "0", $label, "unmatched", $app]
    else ["workspace.\($n)", ($d["arrangement-id"] | tostring), $label, (if $w["workspace-is-focused"] then "focus" elif $w["workspace-is-visible"] then "visible" else "inactive" end), $app]
    end
  | join("\t")')

args=()
while IFS=$'\t' read -r item display label state app; do
  if [[ $app == - ]]; then
    icon=(icon.drawing=off label.padding_left=6)
  else
    icon=(icon.drawing=on "icon.background.image=app.$app" label.padding_left=3)
  fi
  case "$state" in
    focus)
      args+=(--set "$item" "display=$display" "label.string=$label" "${icon[@]}" background.color=0xff8dbcff background.border_width=0 background.drawing=on label.highlight=on drawing=on)
      ;;
    visible)
      args+=(--set "$item" "display=$display" "label.string=$label" "${icon[@]}" background.color=0x00000000 background.border_width=1 background.drawing=on label.highlight=off drawing=on)
      ;;
    inactive)
      args+=(--set "$item" "display=$display" "label.string=$label" "${icon[@]}" background.drawing=off label.highlight=off drawing=on)
      ;;
    unmatched)
      args+=(--set "$item" drawing=off)
      ;;
  esac
done <<< "$rows"

sketchybar "${args[@]}"
