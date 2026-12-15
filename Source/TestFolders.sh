#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
entries=()
while IFS= read -r entry; do
  entries+=("$entry")
  file="$tmp/My Project/Manuals/Book ${#entries[@]}/$entry"
  mkdir -p "$(dirname "$file")"
  touch "$file"
done < <(sed -n 's/.*Self(id:"[^"]*",entry:"\([^"]*\)".*/\1/p' J200FSM/J200FSMApp.swift)
test "${#entries[@]}" = 6
base="$tmp/My Project/Manuals"
check(){
  expected=$1; shift
  bash Discover.sh "${entries[@]}" -- "$@" > "$tmp/results"
  count=0
  while IFS= read -r -d '' entry && IFS= read -r -d '' root; do
    test -f "$root/$entry"
    count=$((count+1))
  done < "$tmp/results"
  echo "Expected $expected, found $count"
  test "$count" = "$expected"
}
check 6 "$base"
check 6 "$tmp/My Project"
check 6 "$tmp"
check 1 "$base/Book 1"
check 3 "$base/Book 1" "$base/Book 3" "$base/Book 6"
check 1 "$base/Book 1/xmlweb/rm0814e"
check 1 "$base/Book 6/N00244"
mkdir "$tmp/empty"
check 0 "$tmp/empty"
echo "PASS: all folder tests"
