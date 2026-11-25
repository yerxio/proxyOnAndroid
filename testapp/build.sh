#!/usr/bin/env bash
# Build the test APK with plain SDK tools (no Gradle, no downloads):
#   clang (NDK) -> libnettest.so, aapt2 link -> base apk, javac -> d8 -> classes.dex,
#   pack -> zipalign -> apksigner (debug keystore).
# Usage: ./build.sh            -> build/proxytest.apk
#        ./build.sh install    -> also adb install (uses $ANDROID_SERIAL if set)
set -euo pipefail
cd "$(dirname "$0")"

SDK=${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$LOCALAPPDATA/Android/Sdk}}
SDK=$(cygpath -u "$SDK" 2>/dev/null || echo "$SDK")
BT=$SDK/build-tools/36.1.0
JAR=$SDK/platforms/android-36.1/android.jar
NDK=$SDK/ndk/26.3.11579264
CLANG=$(ls "$NDK"/toolchains/llvm/prebuilt/*/bin/clang* | grep -E '/clang(\.exe)?$' | head -n 1)
KS=${KEYSTORE:-$HOME/.android/debug.keystore}
win() { cygpath -w "$1" 2>/dev/null || echo "$1"; }

OUT=build
rm -rf "$OUT"
mkdir -p "$OUT/classes" "$OUT/dex" "$OUT/pack/lib/arm64-v8a"

echo "[1/6] native: libnettest.so"
"$CLANG" --target=aarch64-linux-android26 -shared -fPIC -O2 -Wall \
  -Wl,-z,max-page-size=16384 -o "$OUT/pack/lib/arm64-v8a/libnettest.so" jni/nettest.c

echo "[2/6] aapt2 link"
"$BT/aapt2" link -o "$(win "$OUT/base.apk")" -I "$(win "$JAR")" --manifest AndroidManifest.xml \
  --min-sdk-version 26 --target-sdk-version 36 --version-code 1 --version-name 1.0

echo "[3/6] javac"
javac -encoding UTF-8 --release 11 -classpath "$(win "$JAR")" \
  -d "$OUT/classes" $(find src -name '*.java')

echo "[4/6] d8"
"$BT/d8.bat" --release --min-api 26 --lib "$(win "$JAR")" --output "$(win "$OUT/dex")" \
  $(find "$OUT/classes" -name '*.class' | while read -r f; do win "$f"; done)

echo "[5/6] pack + zipalign"
python - "$OUT/base.apk" "$OUT/dex/classes.dex" "$OUT/pack" "$OUT/unsigned.apk" <<'EOF'
import sys, zipfile, pathlib
base, dex, pack, out = sys.argv[1:]
with zipfile.ZipFile(base) as zin, zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as zout:
    for item in zin.infolist():
        zout.writestr(item, zin.read(item.filename))
    zout.write(dex, "classes.dex")
    for p in sorted(pathlib.Path(pack).rglob("*")):
        if p.is_file():
            zout.write(p, p.relative_to(pack).as_posix())
EOF
"$BT/zipalign" -f -p 4 "$(win "$OUT/unsigned.apk")" "$(win "$OUT/aligned.apk")"

echo "[6/6] apksigner"
"$BT/apksigner.bat" sign --ks "$(win "$KS")" --ks-pass pass:android --key-pass pass:android \
  --out "$(win "$OUT/proxytest.apk")" "$(win "$OUT/aligned.apk")"
"$BT/apksigner.bat" verify "$(win "$OUT/proxytest.apk")"
echo "OK -> $OUT/proxytest.apk"

if [ "${1:-}" = "install" ]; then
  adb ${ANDROID_SERIAL:+-s "$ANDROID_SERIAL"} install -r "$(win "$OUT/proxytest.apk")"
fi
