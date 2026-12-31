#!/usr/bin/env bash
# Proves the two things that failed on his phone: the permission screen appears when the overlay
# permission is missing, and the floating button starts and stops capture from over ANOTHER app
# without dragging the capture app in front.
set -uo pipefail

OUT="${UITEST_OUT:-/tmp/uitest}"
APK="${UITEST_APK:-$OUT/app.apk}"
PKG="com.aimbuddy.capture"
mkdir -p "$OUT"
LOG="$OUT/report.txt"
: > "$LOG"
say() { echo "$@" | tee -a "$LOG"; }
shot() { adb exec-out screencap -p > "$OUT/$1.png" 2>/dev/null; say "screenshot $1.png $(stat -c%s "$OUT/$1.png" 2>/dev/null || echo 0) bytes"; }
foreground() { adb shell dumpsys activity activities 2>/dev/null | grep -m1 -E "mResumedActivity|topResumedActivity" | sed 's/^ *//' | tee -a "$LOG"; }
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
    say "tapped $label at $xy"
    sleep 2
    return 0
  fi
  say "not on screen: $label"
  return 1
}
# Where the floating button is drawn: right edge, 72% down, 74dp square.
BTN=$(python3 - <<'PY'
import subprocess, re
size = subprocess.run(['adb','shell','wm','size'], capture_output=True, text=True).stdout
dens = subprocess.run(['adb','shell','wm','density'], capture_output=True, text=True).stdout
w, h = map(int, re.search(r'(\d+)x(\d+)', size).groups())
d = int(re.search(r'(\d+)', dens).group(1)) / 160.0
size_px = 74 * d
x = int(w - size_px - 12 * d + size_px / 2)
y = int(0.70 * h + 42 * d)   # the middle of the disc, which sits at the top of the window
print(x, y)
PY
)
say "floating button is at $BTN"

adb start-server >/dev/null 2>&1 || true
adb install -r -g "$APK" 2>&1 | tail -2 | tee -a "$LOG"
adb shell pm clear "$PKG" >/dev/null 2>&1 && say "app data cleared, so this is a first run"
adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW ignore >/dev/null 2>&1 && say "overlay permission taken away, as on his phone"
adb logcat -c >/dev/null 2>&1 || true

say "--- 1. first run with no overlay permission"
adb shell am start -W -n "$PKG/.MainActivity" 2>&1 | tail -2 | tee -a "$LOG"
sleep 6
shot 01-setup
foreground

say "--- 2. the permission button opens the system page"
if ! tap_re 'افتح إعدادات الصلاحية|Open' 'the permission button'; then
  adb shell input tap 540 487
  say "tapped the permission button where it is drawn: 540,487"
fi
sleep 4
shot 02-overlay-settings
foreground

say "--- 3. the permission is granted and he comes back"
adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1 && say "overlay permission granted"
adb shell am start -n "$PKG/.MainActivity" >/dev/null 2>&1
sleep 4
shot 03-granted
if tap_re 'ابدأ الآن|بدء الآن|Start now|السماح|Allow' 'screen-capture consent'; then
  say "screen-capture consent answered in the setup flow"
else
  say "no consent dialog text found; tapping where it usually is"
  adb shell input tap 858 1516
fi
sleep 3
shot 04-setup-done

say "--- 4. another app in front: the button has to be there"
adb shell am start -a android.settings.SETTINGS >/dev/null 2>&1
sleep 4
shot 05-button-over-settings
foreground
say "--- is the button's window there at all"
adb shell dumpsys window windows 2>/dev/null | grep -iE "aimbuddy|OverlayButton|APPLICATION_OVERLAY" | head -8 | tee -a "$LOG"

say "--- 5. pressing the button must start capture and stay in Settings"
adb shell input tap $BTN
sleep 3
shot 06-after-tap
foreground
say "--- what the app logged"
adb shell logcat -d 2>/dev/null | grep -E 'OverlayButton|CaptureService|FrameRecorder' | tail -12 | tee -a "$LOG"

sleep 6
shot 07-count-rises
sleep 6
shot 08-count-later
foreground

say "--- 6. pressing it again must stop capture, still in Settings"
adb shell input tap $BTN
sleep 3
shot 09-stopped
foreground
adb shell logcat -d 2>/dev/null | grep -E 'OverlayButton|CaptureService|FrameRecorder' | tail -10 | tee -a "$LOG"

say "--- 7. collect must land in the public Downloads folder"
adb shell am start -n "$PKG/.MainActivity" >/dev/null 2>&1
sleep 3
adb shell input tap 540 1284
sleep 6
shot 10-collected
adb shell ls -l /sdcard/Download 2>&1 | tail -6 | tee -a "$LOG"
adb shell logcat -d 2>/dev/null | grep -E 'Collect|MediaStore' | tail -5 | tee -a "$LOG"

say "--- what the app logged in total (errors included)"
adb shell logcat -d 2>/dev/null | grep -E 'CaptureService|OverlayButton|FrameRecorder|AndroidRuntime|FATAL' | tail -30 | tee -a "$LOG"

say "SUMMARY: done"
