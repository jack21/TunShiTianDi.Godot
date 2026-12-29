#!/usr/bin/env bash
# Build 吞食天地.app for Apple Silicon Macs.
#
# Needs Godot 4.8 with its export templates. GODOT points to the editor binary.
# The app contains the save sync token when one is stored, so do not share it. See tools/cloud_saves_config.sh.
# The app is signed ad hoc, so it opens on the Mac that built it. Other Macs will block a downloaded copy.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
godot=${GODOT:-godot}
out=$root/build/macos
app=$out/吞食天地.app
cd "$root"

trap 'rm -f cloud_saves.json' EXIT
tools/cloud_saves_config.sh
rm -rf "$out"
mkdir -p "$out"
"$godot" --headless --path . --import > "$out/import.log" 2>&1
"$godot" --headless --path . --export-release "macOS" "$out/TunShiTianDi.app" 2>&1 | tee "$out/export.log"
if [[ ! -d $out/TunShiTianDi.app ]] || grep -q 'SCRIPT ERROR' "$out/export.log"; then
	echo "Export failed. See $out/export.log" >&2
	exit 1
fi
mv "$out/TunShiTianDi.app" "$app"

# config/name also names the save folder, so rename only what macOS displays, then sign again.
plist=$app/Contents/Info.plist
plutil -replace CFBundleName -string 吞食天地 "$plist"
plutil -replace CFBundleDisplayName -string 吞食天地 "$plist"
find "$app" -name InfoPlist.strings -delete
xattr -cr "$app"
codesign --force --deep --sign - "$app"
codesign --verify --deep --strict "$app"
du -sh "$app"
