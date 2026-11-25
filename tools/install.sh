#!/usr/bin/env bash
# Build the module zip and install it on a device via KernelSU's ksud.
# Usage: tools/install.sh [adb-serial]
set -euo pipefail
cd "$(dirname "$0")/.."
SERIAL=${1:-${ANDROID_SERIAL:-}}
ADB=(adb)
[ -n "$SERIAL" ] && ADB=(adb -s "$SERIAL")

ZIP=$(python tools/build.py)
NAME=$(basename "$ZIP")
echo "built: $ZIP"
MSYS_NO_PATHCONV=1 "${ADB[@]}" push "$ZIP" "/data/local/tmp/$NAME"
MSYS_NO_PATHCONV=1 "${ADB[@]}" shell su -c "'ksud module install /data/local/tmp/$NAME && rm -f /data/local/tmp/$NAME'"
echo "installed. Reboot the device to activate the module (adb reboot)."
