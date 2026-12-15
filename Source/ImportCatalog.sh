#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if ! grep -qx 'Unconfigured' Library.catalog; then exit 0; fi
src="/Applications/J200FSM.app/Contents/Resources/Library.catalog"
if [ ! -f "$src" ] || grep -qx 'Unconfigured' "$src"; then
  src=$(osascript -e 'POSIX path of (choose file with prompt "Choose Library.catalog from the original release build")')
fi
if ! awk 'NR==1 { ok=($0=="TsuyoJ200/J200FSM") }
  NR==2 { if ($0!="manuals-v1") ok=0 }
  NR>2 { if (NF!=3 || length($1)!=64 || $1 !~ /^[0-9a-f]+$/ || $2 !~ /^[0-9]+$/ || $2+0<1 || $2+0>=2147483648 || $3!=sprintf("Library.tar.gz.%03d",NR-2)) ok=0 }
  END { exit !(ok && NR==5) }' "$src"; then
  echo "Expected the three-part TsuyoJ200/J200FSM manuals-v1 catalog. No files changed." >&2
  exit 1
fi
cp "$src" Library.catalog.new
mv Library.catalog.new Library.catalog
echo "Imported the three original checksums from $src"
