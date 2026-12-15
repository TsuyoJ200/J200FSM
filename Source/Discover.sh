#!/bin/bash
# Arguments: list of relative entry pages, --, selected folders.
# Output: NUL-delimited (entry page, root) pairs. Never execute manual content.
set -eo pipefail
shopt -s nullglob
entries=()
while [ "$#" -gt 0 ] && [ "$1" != -- ]; do entries+=("$1"); shift; done
shift
probe(){
  local root="$1" entry hits=0
  for entry in "${entries[@]}"; do
    if [ -f "$root/$entry" ] && [ -r "$root/$entry" ]; then
      printf '%s\0%s\0' "$entry" "$root"
      hits=1
    fi
  done
  [ "$hits" = 1 ]
}
walk(){
  local root="$1" depth="$2" child
  if probe "$root"; then return 0; fi
  [ "$depth" -gt 0 ] || return 0
  for child in "$root"/*/; do
    child=${child%/}
    [ ! -L "$child" ] || continue
    case "$child" in
      *.app) if [ -d "$child/Contents/Resources/Manuals" ]; then walk "$child/Contents/Resources/Manuals" 1; fi; continue;;
      *.xcodeproj|*.xcworkspace|*/DerivedData|*/node_modules|*/__MACOSX) continue;;
    esac
    walk "$child" "$((depth-1))"
  done
  return 0
}
for chosen in "$@"; do
  [ -d "$chosen" ] || continue
  chosen=$(cd "$chosen" && pwd -P) || continue
  [ "$chosen" != / ] || continue
  # If the user chose a nested folder on an entry path, recover that manual only.
  parent="$chosen"
  matched=0
  for level in 1 2 3; do
    parent=$(dirname "$parent")
    for entry in "${entries[@]}"; do
      case "$parent/$entry" in
        "$chosen"/*)
          if [ -f "$parent/$entry" ] && [ -r "$parent/$entry" ]; then
            printf '%s\0%s\0' "$entry" "$parent"
            matched=1
          fi;;
      esac
    done
  done
  if [ "$matched" = 0 ]; then walk "$chosen" 3; fi
done
