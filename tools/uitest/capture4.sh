#!/usr/bin/env bash
# Focused: what happens when the start button and then the floating button are tapped.
set -uo pipefail
OUT="${UITEST_OUT:-/tmp/uitest}"
APK="${UITEST_APK:-$OUT/app.apk}"
PKG="com.aimbuddy.capture"
mkdir -p "$OUT"; LOG="$OUT/report.txt"; : > "$LOG"
say() { echo "$@" | tee -a "$LOG"; }
shot() { adb exec-out screencap -p > "$OUT/$1.png" 2>/dev/null; say "screenshot $1.png $(stat -c%s "$OUT/$1.png" 2>/dev/null || echo 0) bytes"; }
applog() { adb shell logcat -d -s CaptureService:V FrameRecorder:V OverlayButton:V Uploader:V Collect:V 2>/dev/null | tail -25 | tee -a "$LOG"; }

adb start-server >/dev/null 2>&1 || true
adb install -r -g "$APK" 2>&1 | tail -1 | tee -a "$LOG"
adb shell pm clear "$PKG" >/dev/null 2>&1
adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1
adb shell appops set "$PKG" PROJECT_MEDIA allow >/dev/null 2>&1
adb logcat -c >/dev/null 2>&1 || true
adb shell am start -W -n "$PKG/.MainActivity" >/dev/null 2>&1
sleep 6
shot 01-app
say "--- did it crash?"
adb shell logcat -d 2>/dev/null | grep -A25 "FATAL EXCEPTION" | head -40 | tee -a "$LOG"
adb shell pidof com.aimbuddy.capture | tee -a "$LOG"
say "--- tap 1: the big start button at 541,976"
adb shell input tap 541 976
sleep 4
shot 02-after-start-tap
applog
say "--- tap 2: the floating button at 945,1554"
adb shell input tap 945 1554
sleep 4
shot 03-after-floating-tap
applog
say "--- current focus"
adb shell dumpsys window 2>/dev/null | grep -E "mCurrentFocus|mFocusedApp" | head -3 | tee -a "$LOG"
say "SUMMARY: done"
