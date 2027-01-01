#!/usr/bin/env bash
# Renders the new floating button: the card he designed, over the home screen, recording and idle.
set -uo pipefail
OUT="${UITEST_OUT:-/tmp/uitest}"; APK="${UITEST_APK:-$OUT/app.apk}"; PKG="com.aimbuddy.capture15"
mkdir -p "$OUT"; LOG="$OUT/report.txt"; : > "$LOG"
say() { echo "$@" | tee -a "$LOG"; }
shot() { adb exec-out screencap -p > "$OUT/$1.png" 2>/dev/null; say "screenshot $1.png $(stat -c%s "$OUT/$1.png" 2>/dev/null || echo 0) bytes"; }
focus() { adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | sed 's/^ *//'; }

adb start-server >/dev/null 2>&1 || true
adb install -r -g "$APK" 2>&1 | tail -1 | tee -a "$LOG"
adb shell pm clear "$PKG" >/dev/null 2>&1
adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1
adb shell appops set "$PKG" PROJECT_MEDIA allow >/dev/null 2>&1
adb logcat -c >/dev/null 2>&1 || true
adb shell am start -W -n "$PKG/com.aimbuddy.capture.MainActivity" >/dev/null 2>&1
for i in $(seq 1 10); do focus | grep -q "$PKG" && break; sleep 2; done
sleep 5
shot 01-app
adb shell input keyevent KEYCODE_HOME; sleep 3
shot 02-home-button-idle
say "--- the button's window as the system sees it"
adb shell dumpsys window windows 2>/dev/null | grep -B2 -A6 "OverlayButton" | head -20 | tee -a "$LOG"
say "--- tap it: recording starts"
adb shell input tap 912 1573
sleep 5
shot 03-recording-5s
sleep 10
shot 04-recording-15s
say "--- tap it again: recording stops, the timer holds"
adb shell input tap 912 1573
sleep 3
shot 05-idle-after-stop
adb shell logcat -d -s OverlayButton:V CaptureService:V FrameRecorder:V AndroidRuntime:E 2>/dev/null | tail -12 | tee -a "$LOG"
say "SUMMARY: done"
