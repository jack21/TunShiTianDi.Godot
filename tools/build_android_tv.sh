#!/usr/bin/env bash
# Build a signed APK for Android TV (32-bit ARM). Works on macOS and Linux.
#
# Needs Godot 4.8 with its export templates, JDK 17 and Android SDK Platform 36. Set the SDK and JDK
# paths in the editor settings first. GODOT points to the editor binary.
# A signing key is created on the first run. Keep it: updates must be signed with the same key.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
godot=${GODOT:-godot}
keys=${TSTD_KEY_DIR:-$HOME/.android/TunShiTianDi}
out=$root/build/android/TunShiTianDi-AndroidTV.apk
cd "$root"

if [[ ! -f $keys/tv-release.p12 ]]; then
	mkdir -p "$keys"
	(umask 077; openssl rand -hex 24 > "$keys/tv-release.pass")
	"${JAVA_HOME:?Set JAVA_HOME to JDK 17}/bin/keytool" -genkeypair -keystore "$keys/tv-release.p12" -storetype PKCS12 \
		-storepass:file "$keys/tv-release.pass" -alias release -keyalg RSA -keysize 3072 -validity 12000 \
		-dname 'CN=TunShiTianDi Android TV'
fi

# Start from the stock Gradle template every time, then add the remote keys and the home screen banner.
case $(uname) in
	Darwin) data="$HOME/Library/Application Support/Godot" ;;
	*) data=${XDG_DATA_HOME:-$HOME/.local/share}/godot ;;
esac
version=$("$godot" --version | grep -oE '^[0-9.]+\.[a-z0-9]+' | tail -1)
templates=${GODOT_TEMPLATES:-$data/export_templates/$version}
rm -rf android/build
mkdir -p build/android android/build
unzip -q "$templates/android_source.zip" -d android/build
printf '%s\n' "$version" > android/.build_version
touch android/build/.gdignore
app=android/build/dataLib/src/main/java/com/godot/game/GodotApp.java
manifest=android/build/src/main/AndroidManifest.xml
python3 - "$app" "$manifest" tools/android_tv/GodotApp.patch.java <<'PY'
import sys
app, manifest, patch = sys.argv[1:]
source = open(app, encoding="utf-8").read().rstrip()
assert source.endswith("}")
open(app, "w", encoding="utf-8").write(source[:-1].rstrip() + "\n" + open(patch, encoding="utf-8").read())
xml = open(manifest, encoding="utf-8").read()
assert xml.count("<application\n") == 1
xml = xml.replace("<application\n", """<uses-feature android:name="android.software.leanback" android:required="false" />
    <uses-feature android:name="android.hardware.touchscreen" android:required="false" />

    <application
        android:banner="@drawable/tv_banner"
""")
open(manifest, "w", encoding="utf-8").write(xml)
PY
mkdir -p android/build/src/main/res/drawable-xhdpi
cp tools/android_tv/tv_banner.png android/build/src/main/res/drawable-xhdpi/

export GODOT_ANDROID_KEYSTORE_RELEASE_PATH=$keys/tv-release.p12
export GODOT_ANDROID_KEYSTORE_RELEASE_USER=release
GODOT_ANDROID_KEYSTORE_RELEASE_PASSWORD=$(cat "$keys/tv-release.pass")
export GODOT_ANDROID_KEYSTORE_RELEASE_PASSWORD
# Exports with save sync contain the token. Do not publish them.
trap 'rm -f "$root/cloud_saves.json"' EXIT
tools/cloud_saves_config.sh
rm -f "$out"
"$godot" --headless --path . --export-release "Android TV" "$out" 2>&1 | tee build/android/export-tv.log
if [[ ! -f $out ]] || grep -q 'SCRIPT ERROR' build/android/export-tv.log; then
	echo "Export failed. See build/android/export-tv.log" >&2
	exit 1
fi
ls -l "$out"
