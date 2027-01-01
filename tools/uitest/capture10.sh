#!/usr/bin/env bash
# Collect, twice: once normally after a session recorded and stopped from the floating button, and once
# after the app's process has been killed the way a phone kills it - reopened, then collect pressed.
set -uo pipefail
OUT="${UITEST_OUT:-/tmp/uitest}"; APK="${UITEST_APK:-$OUT/app.apk}"; PKG="com.aimbuddy.capture"
mkdir -p "$OUT"; LOG="$OUT/report.txt"; : > "$LOG"
say() { echo "$@" | tee -a "$LOG"; }
shot() { adb exec-out screencap -p > "$OUT/$1.png" 2>/dev/null; say "screenshot $1.png $(stat -c%s "$OUT/$1.png" 2>/dev/null || echo 0) bytes"; }
focus() { adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | sed 's/^ *//'; }
count_zips() { adb shell "ls /sdcard/Download/*.zip 2>/dev/null | wc -l" | tr -d '\r'; }

adb start-server >/dev/null 2>&1 || true
adb install -r -g "$APK" 2>&1 | tail -1 | tee -a "$LOG"
adb shell pm clear "$PKG" >/dev/null 2>&1
adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1
adb shell appops set "$PKG" PROJECT_MEDIA allow >/dev/null 2>&1
adb logcat -c >/dev/null 2>&1 || true
adb shell am start -W -n "$PKG/.MainActivity" >/dev/null 2>&1
for i in $(seq 1 10); do focus | grep -q "com.aimbuddy.capture" && break; sleep 2; done
sleep 5

say "=== A: record and stop from the floating button, then collect"
adb shell input keyevent KEYCODE_HOME; sleep 3
adb shell input tap 945 1540; sleep 9
adb shell input tap 945 1540; sleep 4
adb shell am start -W -n "$PKG/.MainActivity" >/dev/null 2>&1; sleep 4
shot 01-before-collect-a
say "zips before: $(count_zips)"
adb shell input tap 541 1372; sleep 15
shot 02-after-collect-a
say "zips after: $(count_zips)"

say "=== B: record again, then kill the app's process the way the phone does, reopen and collect"
adb shell input tap 541 1206; sleep 9
adb shell input tap 541 1206; sleep 4
adb shell am force-stop "$PKG"; sleep 3
say "process killed: $(adb shell "pidof $PKG" | tr -d '\r' | sed 's/^$/gone/')"
adb shell am start -W -n "$PKG/.MainActivity" >/dev/null 2>&1; sleep 5
shot 03-after-restart
adb shell input tap 541 1372; sleep 15
shot 04-after-collect-b
say "zips after restart collect: $(count_zips)"

say "=== logs"
adb shell logcat -d -s MainActivity:V Collect:V CaptureService:V FrameRecorder:V AndroidRuntime:E 2>/dev/null | tail -30 | tee -a "$LOG"
say "=== downloads"
adb shell ls -l /sdcard/Download 2>&1 | tail -5 | tee -a "$LOG"
say "SUMMARY: done"
