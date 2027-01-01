#!/usr/bin/env bash
# Diagnose why the rebuilt APK writes no label files: dump the app's own logs and its model dir.
set -uo pipefail
OUT="${UITEST_OUT:-/tmp/uitest}"; APK="${UITEST_APK:-$OUT/app.apk}"
mkdir -p "$OUT"; LOG="$OUT/report.txt"; : > "$LOG"
say() { echo "$@" | tee -a "$LOG"; }
adb start-server >/dev/null 2>&1 || true
adb install -r -g "$APK" 2>&1 | tail -1 | tee -a "$LOG"
PKG=$(adb shell pm list packages 2>/dev/null | grep -o "com\.aimbuddy\.capture[0-9]*" | head -1 | tr -d '\r'); [ -z "$PKG" ] && PKG="com.aimbuddy.capture110"
say "package under test: $PKG"
adb shell pm clear "$PKG" >/dev/null 2>&1
adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1
adb shell am start -W -n "$PKG/com.aimbuddy.capture.MainActivity" >/dev/null 2>&1
sleep 12
adb shell run-as "$PKG" ls -l files/models/r-neg 2>&1 | tee -a "$LOG"
adb shell input keyevent KEYCODE_HOME; sleep 3
adb logcat -c >/dev/null 2>&1 || true
LINE=$(adb shell logcat -d -s OverlayButton:I 2>/dev/null | grep "bar on screen:" | tail -1 | tr -d '\r'); say "bar: ${LINE:-none}"
eval "$(printf '%s' "$LINE" | python3 -c '
import re,sys
s=sys.stdin.read()
def pt(k):
    m=re.search(k+r" (-?\d+(?:\.\d+)?),(-?\d+(?:\.\d+)?)", s)
    return (int(float(m.group(1))),int(float(m.group(2)))) if m else (0,0)
r=pt("record"); print("REC_X=%d REC_Y=%d"%(r[0],r[1]))
')"
adb logcat -c >/dev/null 2>&1 || true
adb shell input tap $REC_X $REC_Y; sleep 8; adb shell input tap $REC_X $REC_Y; sleep 8
say "--- logcat (aimbuddy/labeler/native) ---"
adb logcat -d 2>/dev/null | grep -iE "labeller|nativedetector|captureservice|ncnn|UnsatisfiedLink|liblabeler|FATAL|SIGSEGV" | tail -40 | tee -a "$LOG"
say "--- end logcat ---"
adb shell run-as "$PKG" ls -l files 2>&1 | tail -5 | tee -a "$LOG"
say "SUMMARY done"
