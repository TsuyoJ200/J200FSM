#!/bin/bash
set -euo pipefail
export LC_ALL=C COPYFILE_DISABLE=1
fail(){ echo "$*" >&2; exit 1; }
project=$(cd "$(dirname "$0")" && pwd -P)
interactive=0
if [ "$#" -eq 0 ]; then
  interactive=1
  src=$(osascript -e 'POSIX path of (choose folder with prompt "Choose your existing Manuals folder")')
  repo="${J200_REPOSITORY:-}"
  if [ -z "$repo" ]; then read -r -p 'GitHub username or OWNER/J200FSM: ' repo; fi
  case "$repo" in */*) ;; *) repo="$repo/J200FSM";; esac
  read -r -p 'New library tag [manuals-v1]: ' tag
  [ -n "$tag" ] || tag=manuals-v1
  set -- "$src" "$repo" "$tag" "$project/Release-$tag"
fi
[ "$#" -eq 4 ] || fail "Usage: bash Package.command Manuals OWNER/REPO TAG NEW_OUTPUT"
src=$1
repo=${2#https://github.com/}
repo=${repo%/}
repo=${repo%.git}
tag=$3
out=$4
[[ "$repo" =~ ^[a-zA-Z0-9_-]+/[a-zA-Z0-9_.-]+$ && "$tag" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]] || fail "Use OWNER/REPO and a simple release tag."
src=$(cd "$src" && pwd -P)
[ -d "$src" ] && [ "$src" != / ] || fail "Choose the Manuals folder."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
names=(RM0814E RM19U2E RM22W1E RM22W1E_V2 RM2661E N00244)
entries=()
for f in "${names[@]}"; do
  case "$f" in
    RM0814E) entry=xmlweb/rm0814e/index.html;;
    RM19U2E) entry=xmlweb/rm19u2e/index.html;;
    RM22W1E) entry=rm22w1e/MANUAL.HTM/rm22w1e/index2.html;;
    RM22W1E_V2) entry=xmlweb/rm22w1e/index.html;;
    RM2661E) entry=rm2661e/MANUAL.HTM/rm2661e/index2.html;;
    N00244) entry=N00244/pgm/top.html;;
  esac
  entries+=("$entry")
done
bash "$project/Discover.sh" "${entries[@]}" -- "$src" > "$work/results"
mkdir "$work/stage"
folders=()
while IFS= read -r -d '' found && IFS= read -r -d '' root; do
  for i in "${!entries[@]}"; do
    [ "${entries[$i]}" = "$found" ] || continue
    f="${names[$i]}"
    [ ! -L "$work/stage/$f" ] || fail "Duplicate $f. Choose a folder with only one copy of each publication."
    case "$work/" in "$root/"*) fail "Choose an individual library folder.";; esac
    printf '%s  ->  %s\n' "$f" "$root"
    ln -s "$root" "$work/stage/$f"
    folders+=("$f")
  done
done < "$work/results"
[ -s "$work/results" ] || fail "No recognized publication folders. Choose the folder you selected in the app."
if [ "$interactive" = 1 ]; then
  echo "Found ${#folders[@]} of 6 publications. Each entire listed directory will be packaged."
  read -r -p 'Check these paths. Type PACK to continue locally: ' ok
  [ "$ok" = PACK ] || fail "Canceled."
fi
mkdir "$out" || fail "Choose a new output folder or tag."
out=$(cd "$out" && pwd -P)
case "$out/" in "$src/"*) rmdir "$out"; fail "Keep output outside the selected folder.";; esac
cd "$work/stage"
find -H "${folders[@]}" ! -type f ! -type d -print > "$out/special.txt"
[ ! -s "$out/special.txt" ] || fail "Links or special files found. Review special.txt."
rm "$out/special.txt"
# Remove account names from tar headers. Preserve relative paths.
if tar --version 2>&1 | grep -q bsdtar; then
  set -- -H --uid 0 --gid 0 --uname root --gname wheel
else
  set -- --dereference --owner=0 --group=0 --numeric-owner
fi
tar "$@" --exclude='.DS_Store' --exclude='._*' --exclude='.git' -cf - "${folders[@]}" |
 gzip -1 | split -b "${PART_BYTES:-1900000000}" - "$out/raw-"
cd "$out"
printf '%s\n%s\n' "$repo" "$tag" > Library.pending
n=0
for f in raw-*; do
  n=$((n+1))
  name=$(printf 'Library.tar.gz.%03d' "$n")
  mv "$f" "$name"
  echo "Verifying $name"
  size=$(wc -c < "$name" | tr -d ' ')
  hash=$(shasum -a 256 "$name" | cut -d ' ' -f1)
  printf '%s %s %s\n' "$hash" "$size" "$name" >> Library.pending
done
cat Library.tar.gz.??? | tar -tzf - > "$work/archive-list"
for i in "${!names[@]}"; do
  if [ -L "$work/stage/${names[$i]}" ]; then
    grep -Fxq "${names[$i]}/${entries[$i]}" "$work/archive-list" || fail "Missing entry after archiving ${names[$i]}. No catalog generated."
  fi
done
mv Library.pending Library.catalog
if [ "$interactive" = 1 ]; then
  cp Library.catalog "$project/Library.catalog.new"
  mv "$project/Library.catalog.new" "$project/Library.catalog"
  echo "Configured the Xcode project. Release files are in $out"
  open "$out" || true
fi
echo "Ready: $n parts. Review the archive before sharing."
