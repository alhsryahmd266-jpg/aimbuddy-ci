#!/usr/bin/env bash
# Runs the same UI check the touch-test workflow runs, on whatever device is attached.
#
#   tools/uitest/run-local.sh path/to/app.apk
#   tools/uitest/run-local.sh https://github.com/.../download/AimBuddy-x86_64.apk
#   ANDROID_SERIAL=<serial> tools/uitest/run-local.sh app.apk
#
# Needs adb on PATH and one device with USB debugging allowed. Everything it sees lands in
# /tmp/uitest: report.txt, one screenshot and one UI dump per step, and logcat.txt.
set -euo pipefail

if [ $# -lt 1 ]; then
  echo "usage: $0 <apk-path-or-url>" >&2
  exit 2
fi
SRC="$1"
OUT="${UITEST_OUT:-/tmp/uitest}"
mkdir -p "$OUT"

case "$SRC" in
  http://*|https://*)
    echo "downloading $SRC"
    curl -fL --retry 3 -o "$OUT/app.apk" "$SRC"
    ;;
  *)
    [ -f "$SRC" ] || { echo "no such file: $SRC" >&2; exit 2; }
    cp "$SRC" "$OUT/app.apk"
    ;;
esac

adb start-server >/dev/null 2>&1 || true
if [ -z "$(adb devices | awk 'NR>1 && $2=="device" {print $1}')" ]; then
  echo "no device attached: plug the phone in and allow USB debugging" >&2
  adb devices
  exit 2
fi

echo "device: $(adb shell getprop ro.product.model | tr -d '\r') abi=$(adb shell getprop ro.product.cpu.abi | tr -d '\r')"
UITEST_APK="$OUT/app.apk" UITEST_OUT="$OUT" bash "$(dirname "$0")/on-emulator.sh"
STATUS=$?
echo
echo "report: $OUT/report.txt"
echo "screenshots: $(ls "$OUT"/*.png 2>/dev/null | wc -l) in $OUT"
exit $STATUS
