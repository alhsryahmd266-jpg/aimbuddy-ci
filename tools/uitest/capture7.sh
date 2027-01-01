#!/usr/bin/env bash
# Proves the labelling: a session writes a .txt beside every frame, and the zip carries them plus the
# class list. Also reports what labelling costs the frame rate.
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

say "--- record for twelve seconds with labelling on"
adb shell input tap 541 1206
sleep 12
shot 02-capturing
adb shell input tap 541 1206
sleep 4
shot 03-stopped
say "--- app log"
adb shell logcat -d -s FrameRecorder:V Labeller:V NativeDetector:V MainActivity:V 2>/dev/null | tail -25 | tee -a "$LOG"

say "--- collect (waits for the frames still being labelled)"
adb shell input tap 541 1372
for i in $(seq 1 30); do Z=$(adb shell "ls /sdcard/Download/*.zip 2>/dev/null | head -1" | tr -d '\r'); [ -n "$Z" ] && break; sleep 5; done
say "zip appeared after $((i*5)) s"
shot 04-collected
adb shell ls -l /sdcard/Download 2>&1 | tail -3 | tee -a "$LOG"
ZIP=$(adb shell "ls -t /sdcard/Download/*.zip 2>/dev/null | head -1" | tr -d '\r')
say "zip on the phone: $ZIP"
if [ -n "$ZIP" ]; then
  adb pull "$ZIP" /tmp/uitest/session.zip >/dev/null 2>&1
  say "pulled $(stat -c%s /tmp/uitest/session.zip) bytes"
  say "jpg files in the zip: $(unzip -l /tmp/uitest/session.zip | grep -c '\.jpg$')"
  say "txt files in the zip: $(unzip -l /tmp/uitest/session.zip | grep -c '\.txt$')"
  say "class list:"; unzip -p /tmp/uitest/session.zip aimbuddy-classes.txt 2>/dev/null | tee -a "$LOG"
  say "first label file:"; unzip -l /tmp/uitest/session.zip | grep '\.txt$' | head -3 | tee -a "$LOG"
  LABEL=$(unzip -l /tmp/uitest/session.zip | grep '\.txt$' | grep -v classes | head -1 | awk '{print $4}')
  if [ -n "$LABEL" ]; then say "contents of $LABEL:"; unzip -p /tmp/uitest/session.zip "$LABEL" | head -10 | tee -a "$LOG"; fi
fi
say "SUMMARY: done"
