#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
bash ImportCatalog.sh
if grep -q '^Unconfigured' Library.catalog; then
  echo "No catalog yet. Run Package.command first, or use Xcode for local-folder testing."
  exit 1
fi
out="J200FSM-$(date +%Y%m%d-%H%M%S).dmg"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
xcodebuild -project J200FSM.xcodeproj -scheme J200FSM -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$tmp/build" ONLY_ACTIVE_ARCH=NO build
app="$tmp/build/Build/Products/Release/J200FSM.app"
if LC_ALL=C grep -aEq 'fsmDiagnostic|Export diagnostics|Test interactions|Test library' "$app/Contents/MacOS/J200FSM"; then
  echo "Diagnostics found in the Release executable. Stopping before DMG creation." >&2
  exit 1
fi
cmp Library.catalog "$app/Contents/Resources/Library.catalog"
cmp Install.sh "$app/Contents/Resources/Install.sh"
cmp Discover.sh "$app/Contents/Resources/Discover.sh"
test ! -e "$app/Contents/Resources/Manuals"
codesign --verify --deep --strict "$app"
mkdir "$tmp/disk"
ditto "$app" "$tmp/disk/J200FSM.app"
ln -s /Applications "$tmp/disk/Applications"
hdiutil create -volname "J200FSM" -srcfolder "$tmp/disk" -format UDZO "$out"
hdiutil verify "$out"
echo "Created $out (ad hoc signed, not notarized)."
