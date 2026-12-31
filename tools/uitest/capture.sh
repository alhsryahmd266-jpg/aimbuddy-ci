#!/usr/bin/env bash
# Starts a capture on the emulator, waits a known time, and counts what was written.
set -uo pipefail

OUT="${UITEST_OUT:-/tmp/uitest}"
APK="${UITEST_APK:-$OUT/app.apk}"
PKG="com.aimbuddy.capture"
mkdir -p "$OUT"
LOG="$OUT/report.txt"
: > "$LOG"
say() { echo "$@" | tee -a "$LOG"; }
shot() { adb exec-out screencap -p > "$OUT/$1.png" 2>/dev/null; say "screenshot $1.png $(stat -c%s "$OUT/$1.png" 2>/dev/null || echo 0) bytes"; }
dump() {
  timeout 30 adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1
  timeout 30 adb shell cat /sdcard/ui.xml > "$OUT/$1.xml" 2>/dev/null
  say "dump $1.xml $(wc -c < "$OUT/$1.xml" 2>/dev/null || echo 0) bytes"
}
find_xy() {
  python3 - "$1" "$OUT/_last.xml" <<'PY'
import re, sys
regex, path = sys.argv[1], sys.argv[2]
rx = re.compile(regex, re.I)
try:
    xml = open(path, encoding='utf-8', errors='ignore').read()
except OSError:
    sys.exit(0)
for m in re.finditer(r'<node[^>]*>', xml):
    tag = m.group(0)
    b = re.search(r'bounds="\[(-?\d+),(-?\d+)\]\[(-?\d+),(-?\d+)\]"', tag)
    if not b:
        continue
    vals = []
    for attr in ('text', 'content-desc'):
        v = re.search(attr + r'="([^"]*)"', tag)
        if v:
            vals.append(v.group(1))
    if any(v and rx.search(v) for v in vals):
        print((int(b.group(1)) + int(b.group(3))) // 2, (int(b.group(2)) + int(b.group(4))) // 2)
        sys.exit(0)
PY
}
tap_re() {
  local regex="$1" label="$2" xy
  dump _last
  xy=$(find_xy "$regex")
  if [ -n "$xy" ]; then
    adb shell input tap $xy
    say "tapped $label ('$regex') at $xy"
    sleep 2
    return 0
  fi
  say "not on screen: $label ('$regex')"
  return 1
}

adb start-server >/dev/null 2>&1 || true
adb install -r -g "$APK" 2>&1 | tail -2 | tee -a "$LOG"
adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1 && say "overlay app-op allowed"
adb shell appops set "$PKG" PROJECT_MEDIA allow >/dev/null 2>&1 || true
adb logcat -c >/dev/null 2>&1 || true
adb shell am start -W -n "$PKG/.MainActivity" 2>&1 | tee -a "$LOG"
sleep 6
shot 01-screen
dump 01-screen

say "starting the capture"
# uiautomator comes back empty for this screen, so the button is tapped where it is drawn: the big
# primary button, centred, under the status line (1080x2340 display).
if tap_re 'ابدأ التصوير|Start capture' 'start button'; then
  say "tapped the start button by its text"
else
  adb shell input tap 541 992
  say "tapped the start button at 541,992"
fi
sleep 3
shot 01b-after-start
if tap_re 'ابدأ الآن|بدء الآن|Start now|Allow|السماح' 'screen-capture consent'; then
  say "consent answered"
else
  say "no consent dialog text found; tapping where it usually is"
  adb shell input tap 858 1516
fi
sleep 3
shot 02-capturing
T0=$(date +%s)
sleep 8
T1=$(date +%s)
ELAPSED=$((T1 - T0))
say "putting a moving screen in front, to see the rate with the screen actually changing"
adb shell am start -a android.settings.SETTINGS >/dev/null 2>&1
sleep 2
for i in $(seq 1 14); do adb shell input swipe 540 1500 540 400 220; done
shot 03-after-8s
adb shell am start -n "$PKG/.MainActivity" >/dev/null 2>&1
sleep 2

say "stopping the capture, so the app reports what it wrote"
adb shell input tap 541 992
sleep 3
shot 04-stopped
say "--- what the app says it wrote"
adb shell logcat -d 2>/dev/null | grep -E 'FrameRecorder' | tail -6 | tee -a "$LOG"
FOLDER=$(adb shell "ls -d /sdcard/Android/data/$PKG/files/captures/*/ 2>/dev/null | tail -1" | tr -d '\r')
say "session folder the app reported (adb cannot read this folder on this Android): ${FOLDER:-unreadable by adb}"
if [ -n "$FOLDER" ]; then
  COUNT=$(adb shell "ls $FOLDER | grep -c '\.jpg$'" | tr -d '\r')
  BYTES=$(adb shell "du -sk $FOLDER" | awk '{print $1}' | tr -d '\r')
  say "frames: $COUNT in ${ELAPSED}s of recording, $((COUNT * 1000 / (ELAPSED * 1000 / 1000) / 1)) per second (raw $COUNT/$ELAPSED), ${BYTES} KB"
  adb shell "ls -l $FOLDER | head -5" | tee -a "$LOG"
  adb pull "$FOLDER" "$OUT/frames" 2>&1 | tail -1 | tee -a "$LOG"
  ls "$OUT/frames" 2>/dev/null | head -5 | tee -a "$LOG"
fi
say "--- the app's own log"
adb shell logcat -d 2>/dev/null | grep -E 'FrameRecorder|CaptureService|AimBuddy' | tail -25 | tee -a "$LOG"
adb shell am force-stop "$PKG"
say "SUMMARY: done"
