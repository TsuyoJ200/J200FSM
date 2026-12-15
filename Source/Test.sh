#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export RELEASE="$tmp/Release"
src="$tmp/Original Manuals"
home="$tmp/App Support"
mkdir -p "$src/RM0814E/xmlweb/rm0814e" "$tmp/bin"
dd if=/dev/urandom of="$src/RM0814E/xmlweb/rm0814e/index.html" bs=1024 count=14 2>/dev/null
echo hello > "$src/RM0814E/file with spaces"
echo secret > "$src/notes"
PART_BYTES=4096 bash Package.command "$src" example/LC200 manuals-test "$RELEASE"
cat > "$tmp/bin/curl" <<'MOCK'
#!/bin/bash
while [ "$1" != -o ]; do shift; done
src="$RELEASE/$(basename "$3")"
if [ -f "$2" ]; then
  tail -c "+$(( $(wc -c < "$2") + 1 ))" "$src" >> "$2"
else
  cp "$src" "$2"
fi
MOCK
chmod +x "$tmp/bin/curl"
export PATH="$tmp/bin:$PATH"
run(){ bash Install.sh "$RELEASE/Library.catalog" "$home"; }
part="$RELEASE/Library.tar.gz.002"
cp "$part" "$tmp/good"
echo broken > "$part"
if run; then exit 1; fi
test ! -e "$home/Manuals"
test -f "$home/parts/Library.tar.gz.001"
rm "$RELEASE/Library.tar.gz.001"
mv "$tmp/good" "$part"
head -c 41 "$part" > "$home/parts/Library.tar.gz.002.partial"
run
diff -r "$src/RM0814E" "$home/Manuals/RM0814E"
test ! -e "$home/Manuals/notes"
test ! -e "$home/parts"
if run; then exit 1; fi
echo "PASS: corruption rejected, verified part reused, partial resumed, contents matched, cleanup and overwrite protection verified."
