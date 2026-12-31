#!/usr/bin/env bash
set -uo pipefail
OUT=/tmp/uitest; APK="${UITEST_APK:-$OUT/app.apk}"; PKG=com.aimbuddy.capture
mkdir -p "$OUT"; LOG="$OUT/report.txt"; : > "$LOG"
say() { echo "$@" | tee -a "$LOG"; }
adb start-server >/dev/null 2>&1 || true
adb install -r -g "$APK" 2>&1 | tail -1 | tee -a "$LOG"
adb shell pm clear "$PKG" >/dev/null 2>&1
adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1
adb shell appops set "$PKG" PROJECT_MEDIA allow >/dev/null 2>&1
adb logcat -c >/dev/null 2>&1 || true
say "--- launching"
adb shell am start -W -n "$PKG/.MainActivity" 2>&1 | tee -a "$LOG"
sleep 8
adb exec-out screencap -p > "$OUT/01.png" 2>/dev/null; say "screenshot 01.png $(stat -c%s "$OUT/01.png") bytes"
say "--- focus"; adb shell dumpsys window 2>/dev/null | grep -m2 mCurrentFocus | tee -a "$LOG"
say "--- pid"; adb shell pidof "$PKG" | tee -a "$LOG"
say "--- crash trace"
adb shell logcat -d 2>/dev/null | grep -B3 -A35 "FATAL EXCEPTION" | head -60 | tee -a "$LOG"
say "--- any app line at all"
adb shell logcat -d 2>/dev/null | grep -i "aimbuddy" | tail -15 | tee -a "$LOG"
say "SUMMARY: done"
