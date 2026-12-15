#!/bin/bash
set -euo pipefail
export LC_ALL=C COPYFILE_DISABLE=1
catalog=$1
home=$2
fail(){ echo "$*" >&2; exit 1; }
mkdir -p "$home"
cd "$home"
mkdir lock 2>/dev/null || fail "Another install is active. If the app crashed, remove the stale lock folder."
stage=''
cleanup(){ if [ -n "$stage" ]; then rm -rf "$stage"; fi; rmdir lock; }
trap cleanup EXIT
trap 'exit 1' INT TERM
[ ! -e Manuals ] || fail "Existing library left untouched."
exec 3< "$catalog"
read -r repo <&3
read -r tag <&3
[[ "$repo" =~ ^[a-zA-Z0-9_-]+/[a-zA-Z0-9_.-]+$ && "$tag" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]] || fail "Invalid release."
mkdir -p parts
files=()
n=0
while read -r hash size file <&3; do
  n=$((n+1))
  [[ "$file" == "$(printf 'Library.tar.gz.%03d' "$n")" && "$hash" =~ ^[0-9a-f]{64}$ && "$size" =~ ^[0-9]+$ ]] || fail "Invalid catalog."
  path="parts/$file"
  check(){ [ -f "$1" ] && [ "$(wc -c < "$1")" -eq "$size" ] && [ "$(shasum -a 256 "$1" | cut -d ' ' -f1)" = "$hash" ]; }
  if ! check "$path"; then
    rm -f "$path"
    url="https://github.com/$repo/releases/download/$tag/$file"
    if [ -f "$path.partial" ] && [ "$(wc -c < "$path.partial")" -ge "$size" ]; then
      if ! check "$path.partial"; then rm -f "$path.partial"; fi
    fi
    if ! check "$path.partial"; then
      curl -q -fsSL --proto '=https' --retry 3 --connect-timeout 30 --speed-limit 1 --speed-time 120 -C - -o "$path.partial" "$url" || {
        code=$?
        if [ "$code" = 33 ]; then rm -f "$path.partial"; fi
        fail "Download failed for $file. Check the release and retry."
      }
    fi
    check "$path.partial" || { rm -f "$path.partial"; fail "Checksum mismatch for $file. Retry."; }
    mv "$path.partial" "$path"
  fi
  files+=("$path")
done
[ "$n" -gt 0 ] || fail "Empty catalog."
stage=$(mktemp -d ./staging.XXXXXXXX)
cat "${files[@]}" | tar -xzf - -C "$stage"
valid=0
for entry in RM0814E/xmlweb/rm0814e/index.html RM19U2E/xmlweb/rm19u2e/index.html RM22W1E/rm22w1e/MANUAL.HTM/rm22w1e/index2.html RM22W1E_V2/xmlweb/rm22w1e/index.html RM2661E/rm2661e/MANUAL.HTM/rm2661e/index2.html N00244/N00244/pgm/top.html; do
  if [ -f "$stage/$entry" ]; then valid=1; fi
done
[ "$valid" = 1 ] || fail "No recognized manual entry pages."
mv "$stage" Manuals
stage=''
rm -f "${files[@]}"
rmdir parts 2>/dev/null || true
