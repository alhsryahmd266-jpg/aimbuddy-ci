#!/usr/bin/env bash
# Proves the floating button's new shape: a rounded rectangle in the style of a Google app icon, with
# the frame count under it, over another screen while it records.
set -uo pipefail
OUT="${UITEST_OUT:-/tmp/uitest}"; APK="${UITEST_APK:-$OUT/app.apk}"; PKG="com.aimbuddy.capture"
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
adb shell am start -W -n "$PKG/.MainActivity" >/dev/null 2>&1
for i in $(seq 1 10); do focus | grep -q "com.aimbuddy.capture" && break; sleep 2; done
sleep 4
shot 01-app

say "--- start recording, then go to the home screen so the button is over another app"
adb shell input tap 541 1206
sleep 8
adb shell input keyevent KEYCODE_HOME
sleep 4
shot 02-button-home
say "--- the button's window, as the system sees it"
adb shell dumpsys window windows 2>/dev/null | grep -A3 "OverlayButton" | head -12 | tee -a "$LOG"
say "--- app log"
adb shell logcat -d -s OverlayButton:V CaptureService:V FrameRecorder:V 2>/dev/null | tail -15 | tee -a "$LOG"

say "--- back to the app and stop"
adb shell am start -W -n "$PKG/.MainActivity" >/dev/null 2>&1
sleep 3
shot 03-app-again
adb shell am force-stop "$PKG" >/dev/null 2>&1
say "SUMMARY: done"
