#!/usr/bin/env bash
# Drives the X3 QA build on the emulator and records the detection square being dragged and
# resized, then the start/stop button being pressed. The square is the crop region, and it can
# only be dragged while its editor is open, so the script opens the menu, scrolls the Visuals
# page to the editor button, and then drags.
#
# UITEST_MODE=discover  opens the menu and scrolls, saving a screenshot at every step, and stops.
# UITEST_MODE=record    does the whole thing with the coordinates learned from discover.
set -uo pipefail

OUT="${UITEST_OUT:-/tmp/uitest}"
APK="${UITEST_APK:-$OUT/app.apk}"
MODE="${UITEST_MODE:-discover}"
# The package is taken from what is actually installed, not guessed from the APK: every build ships as
# its own package now, and the manifest carries strings from older ones.
PKG=""
COMP=""
mkdir -p "$OUT"
LOG="$OUT/report.txt"
: > "$LOG"
say() { echo "$@" | tee -a "$LOG"; }

shot() {
  adb exec-out screencap -p > "$OUT/$1.png" 2>/dev/null
  say "screenshot $1.png $(stat -c%s "$OUT/$1.png" 2>/dev/null || echo 0) bytes"
  adb shell logcat -d > "$OUT/logcat-$1.txt" 2>/dev/null || true
  say "logcat $1: $(grep -cE 'OverlayController|AimBuddy|aimbuddy' "$OUT/logcat-$1.txt" 2>/dev/null || echo 0) aim lines"
}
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
        x = (int(b.group(1)) + int(b.group(3))) // 2
        y = (int(b.group(2)) + int(b.group(4))) // 2
        if x > 0 and y > 0:
            print(x, y)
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
wait_re() {
  local regex="$1" secs="${2:-15}" t=0
  while [ "$t" -lt "$secs" ]; do
    dump _last >/dev/null
    [ -n "$(find_xy "$regex")" ] && return 0
    sleep 2
    t=$((t + 2))
  done
  return 1
}
# The panel/menu frame, as "left top right bottom": the biggest APPLICATION_OVERLAY window of the
# package that is not the full-screen drawing layer.
overlay_frame() {
  adb shell dumpsys window windows 2>/dev/null > "$OUT/_windows.txt" || true
  python3 - "$PKG" "$OUT/_windows.txt" <<'PY2'
import re, sys
pkg, path = sys.argv[1], sys.argv[2]
try:
    text = open(path, encoding='utf-8', errors='ignore').read()
except OSError:
    sys.exit(0)
cands = []
for block in re.split(r'\n  Window #', text):
    if pkg not in block or 'APPLICATION_OVERLAY' not in block:
        continue
    m = re.search(r'mAttrs=\{\((-?\d+),(-?\d+)\)\((\d+)x(\d+)\)', block)
    if not m:
        continue
    x, y, w, h = (int(v) for v in m.groups())
    if w < 20 or h < 20:
        continue
    if w > 1000 and h > 1500:
        continue
    cands.append((w * h, x, y, w, h))
if not cands:
    sys.exit(0)
cands.sort(reverse=True)
_, x, y, w, h = cands[0]
print(x, y, x + w, y + h)
PY2
}

adb start-server >/dev/null 2>&1 || true
say "device: $(adb shell getprop ro.product.model 2>/dev/null | tr -d '\r') abi=$(adb shell getprop ro.product.cpu.abi 2>/dev/null | tr -d '\r')"
[ -f "$APK" ] || { say "FAIL: no APK at $APK"; exit 1; }

if ! adb install -r -g "$APK" 2>&1 | tee -a "$LOG" | grep -q "Success"; then
  say "FAIL: install failed"; exit 1
fi
PKG=$(adb shell pm list packages 2>/dev/null | sed 's/^package://' | tr -d '\r' | grep -E '^com\.aimbuddy' | head -1)
if [ -z "$PKG" ]; then
  say "FAIL: nothing named com.aimbuddy* installed; packages: $(adb shell pm list packages 2>/dev/null | grep -i aim | tr '\n' ' ')"
  exit 1
fi
COMP="$PKG/com.aimbuddy.MainActivity"
say "installed $APK as $PKG"
adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1 && say "overlay app-op allowed"
adb logcat -c >/dev/null 2>&1 || true
adb shell am start -W -n "$COMP" 2>&1 | tee -a "$LOG"
if ! adb shell pm list packages 2>/dev/null | grep -q "$PKG"; then
  say "FAIL: $PKG is not installed; installed aim packages: $(adb shell pm list packages 2>/dev/null | grep -i aimbuddy | tr '\n' ' ')"
  exit 1
fi
sleep 8
tap_re '^(Wait|Got it|OK|حسناً|انتظر)$' 'first-run notice' || true
shot 01-launch

# A build that ships its own model already has one; a build without one needs the store. Either way the
# model has to be the one in use before the assist can start.
if tap_re '^Use$' 'use the shipped model'; then
  say "the shipped model is now the one in use"
  sleep 2
  tap_re '^Back$' 'back from Models' || adb shell input keyevent KEYCODE_BACK
  sleep 2
elif tap_re '^Get$' 'store Get button'; then
  say "asked the store for a model; waiting for the download"
  for i in $(seq 1 20); do
    sleep 5
    dump _last >/dev/null
    if ! find_xy '^Get$' >/dev/null 2>&1 || [ -z "$(find_xy '^Get$')" ]; then
      say "the store button is gone after $((i * 5))s, the model is in"
      break
    fi
  done
  shot 01b-model
  tap_re '^(OK|Allow|موافق|السماح|حسناً)$' 'download notice' || true
  dump 01c-models
  tap_re '^Back$' 'back from Models' || adb shell input keyevent KEYCODE_BACK
  sleep 3
fi
# The Ready screen opens with the "Free and open source" notice in front of it.
tap_re '^Got it$' 'free-and-open-source notice' || true
sleep 2
shot 01d-ready

# Touch access is not available on the emulator; the panel draws without it.
if tap_re 'Touch access|الوصول إلى اللمس' 'touch access row'; then
  sleep 1
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1
  sleep 1
fi

# Start aiming so the capture (and the square) is live, and answer the consent dialog.
# The start control on the Ready screen is the big blue play circle; it carries no label of its
# own, so it is tapped where the circle is drawn (1080x2340 display).
START_RE='^(ابدأ|Start)$|^ابدأ التصويب$|^Start aiming$|^Play$'
if ! tap_re "$START_RE" 'start button'; then
  say "tapping the play circle at 541,645"
  adb shell input tap 541 645
  sleep 3
fi
if wait_re 'Start now|ابدأ الآن|بدء الآن|السماح|Allow|Start casting|ابدأ العرض' 20; then
  tap_re 'Start now|ابدأ الآن|بدء الآن|السماح|Allow|Start casting|ابدأ العرض' 'screen-capture consent' || true
else
  say "no consent dialog within 20s (it may already be granted)"
fi
sleep 5
shot 02-after-consent

FRAME=""
for _ in $(seq 1 12); do
  FRAME=$(overlay_frame)
  [ -n "$FRAME" ] && break
  sleep 2
done
[ -n "$FRAME" ] || { say "FAIL: no overlay window appeared"; shot 03-no-overlay; exit 1; }
set -- $FRAME
L=$1; T=$2; R=$3; B=$4
MIDY=$(( (T + B) / 2 ))
LEFTX=$(( L + (R - L) / 4 ))
RIGHTX=$(( L + (R - L) * 3 / 4 ))
say "panel frame: $FRAME menu tap at $LEFTX,$MIDY button tap at $RIGHTX,$MIDY"
shot 03-panel

# --- the menu -----------------------------------------------------------------
# A tap on the icon is the aim switch; the menu opens on a hold.
ICON_X=100; ICON_Y=180
adb shell input swipe "$ICON_X" "$ICON_Y" "$ICON_X" "$ICON_Y" 1200
sleep 3
shot 04-menu
adb shell dumpsys window windows > "$OUT/_windows-menu.txt" 2>/dev/null || true
say "overlay windows while the menu is open: $(grep -c APPLICATION_OVERLAY "$OUT/_windows-menu.txt")"
# The menu's own rectangle, worked out from the app's layout: defaultMenuSize at 440 dpi on a
# 1080x2340 display, placed beside the icon. Its window is the whole screen, so dumpsys cannot
# report the menu inside it.
ML=139; MT=4; MR=964; MB=1544
PAGE_X=550
say "menu rect (computed): L=$ML T=$MT R=$MR B=$MB"

if [ "$MODE" = "discover" ]; then
  for i in 1 2 3; do
    adb shell input swipe "$PAGE_X" 1250 "$PAGE_X" 550 600
    sleep 1
    shot "05-scroll-$i"
  done
  say "discover done"
  exit 0
fi

# --- record -------------------------------------------------------------------------------------
# What the recording has to show: the aim switched on and off from the button above the icon, and the
# detection square dragged, grown and shrunk while its size label follows.
# The start/stop button no longer sits under the status bar: with the icon near the top it is put just
# below the icon instead (icon at y=120, 121 px tall, 22 px gap), so its centre is at y=309.
TOGGLE_X=99; TOGGLE_Y=309
ICON_TAP_X=100; ICON_TAP_Y=180
SQUARE_X=540; SQUARE_Y=1170; HALF=180

adb shell logcat -c >/dev/null 2>&1 || true
adb shell rm -f /sdcard/rec.mp4 >/dev/null 2>&1 || true
adb shell screenrecord --time-limit 90 --bit-rate 4000000 /sdcard/rec.mp4 &
REC_PID=$!
sleep 2

say "icon tap: aim on"
adb shell input tap "$ICON_TAP_X" "$ICON_TAP_Y"; sleep 3
shot 10-aim-on
say "aim switch lines after the first tap: $(grep -E 'Aim switched' "$OUT/logcat-10-aim-on.txt" | tail -2 | tr '\n' ' ')" 

say "start/stop button: aim off"
adb shell input tap "$TOGGLE_X" "$TOGGLE_Y"; sleep 2
shot 11-aim-off

say "start/stop button: aim on again"
adb shell input tap "$TOGGLE_X" "$TOGGLE_Y"; sleep 2
shot 12-aim-on-again

# The app has to be in front for the menu to be drawn over it.
adb shell am start -n "$COMP" >/dev/null 2>&1; sleep 2
say "menu: hold the icon"
# A clean press-and-hold: swipe from a point to itself can carry a move, which the icon reads as a drag
# and never as a hold.
adb shell input motionevent DOWN 100 180; sleep 1.3; adb shell input motionevent UP 100 180; sleep 3
shot 13-menu
say "menu: the Info tab, for the measured numbers"
adb shell input tap 679 182; sleep 2
shot 13b-info
say "menu: back to the shape tab"
adb shell input tap 228 182; sleep 2
say "menu: scroll to the square editor"
adb shell input swipe 550 1250 550 550 600; sleep 1
shot 14-menu-scrolled
say "menu: the page is scrolled; the editor button is at 583,1248"
say "menu: open the square editor"
adb shell input tap 583 1248; sleep 2
shot 15-editor

say "square: drag it down and right"
adb shell input swipe "$SQUARE_X" "$SQUARE_Y" 700 1400 1200; sleep 1
shot 16-square-moved

say "square: grow it from the bottom-right corner"
adb shell input swipe 880 1580 1000 1700 1500; sleep 1
shot 17-square-grown

say "square: shrink it from the same corner"
adb shell input swipe 1000 1700 700 1400 1500; sleep 2
shot 18-square-shrunk

wait $REC_PID 2>/dev/null || true
sleep 1
adb pull /sdcard/rec.mp4 "$OUT/rec.mp4" 2>&1 | tail -1 | tee -a "$LOG"
ls -l "$OUT/rec.mp4" 2>/dev/null | tee -a "$LOG"

say "--- aim switch lines from the app's log"
adb shell logcat -d 2>/dev/null | grep -E 'Aim switched|Aim loop|Thermal|Draw: |Pipeline: ' | tail -25 | tee -a "$LOG"
say "record done"
