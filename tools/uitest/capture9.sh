#!/usr/bin/env bash
# Reproduces collect the way a phone hits it: record started and stopped from the floating button over
# the home screen, then the app opened and collect pressed.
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
sleep 5
shot 01-app
say "--- home screen, then record from the floating button like the phone does"
adb shell input keyevent KEYCODE_HOME
sleep 3
shot 02-home-button
adb shell input tap 945 1540
sleep 10
shot 03-recording
say "--- stop from the floating button"
adb shell input tap 945 1540
sleep 5
shot 04-stopped
say "--- open the app and press collect"
adb shell am start -W -n "$PKG/.MainActivity" >/dev/null 2>&1
sleep 5
shot 05-app-before-collect
adb shell input tap 541 1372
sleep 20
shot 06-after-collect
say "--- logs"
adb shell logcat -d -s MainActivity:V Collect:V CaptureService:V FrameRecorder:V Sessions:V Uploader:V AndroidRuntime:E 2>/dev/null | tail -40 | tee -a "$LOG"
say "--- downloads"
adb shell ls -l /sdcard/Download 2>&1 | tail -4 | tee -a "$LOG"
say "--- frames folder"
adb shell "ls /storage/emulated/0/Android/data/$PKG/files/captures 2>&1 | tail -3" | tee -a "$LOG"
say "SUMMARY: done"
