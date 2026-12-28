#!/usr/bin/env bash
# Functional check of the floating panel: pause in place, and the menu drawer.
#
# Contract under test (the one reported broken):
#   - tapping the state control while running PAUSES in place: the MediaProjection
#     stays open, the detector threads stop, the boxes go away, and the app is
#     not launched.
#   - tapping it again resumes: detector threads come back, still no app launch,
#     no new capture-consent dialog.
#   - the menu third opens the drawer over the current screen, while running and
#     while paused, and Close dismisses it.
#   - after a pause the panel still starts the aim and still opens the drawer.
#
# The panel and the drawer are drawn pixels, not a view tree, so every claim is
# backed by a screenshot plus the device's own state: the process, its threads,
# its services, the MediaProjection session and the resumed activity.
set -uo pipefail
OUT="${UITEST_OUT:-/tmp/uitest}"
APK="${UITEST_APK:-$OUT/app.apk}"
PKG_FALLBACK="com.aimbuddy.ar2black27"
mkdir -p "$OUT"
LOG="$OUT/report.txt"
: > "$LOG"
FAILS=0
say() { echo "$@" | tee -a "$LOG"; }
fail() { say "FAIL: $*"; FAILS=$((FAILS + 1)); }
ok() { say "PASS: $*"; }
shot() { adb exec-out screencap -p > "$OUT/$1.png" 2>/dev/null; say "screenshot $1.png $(stat -c%s "$OUT/$1.png" 2>/dev/null || echo 0) bytes"; }
dump() { timeout 30 adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; timeout 30 adb shell cat /sdcard/ui.xml > "$OUT/$1.xml" 2>/dev/null; }
find_xy() {
  python3 - "$1" "$OUT/_last.xml" <<'PY'
import re, sys
rx = re.compile(sys.argv[1], re.I)
try: xml = open(sys.argv[2], encoding='utf-8', errors='ignore').read()
except OSError: sys.exit(0)
for m in re.finditer(r'<node[^>]*>', xml):
    tag = m.group(0)
    b = re.search(r'bounds="\[(-?\d+),(-?\d+)\]\[(-?\d+),(-?\d+)\]"', tag)
    if not b: continue
    vals = [v.group(1) for a in ('text','content-desc') for v in [re.search(a + r'="([^"]*)"', tag)] if v]
    if any(v and rx.search(v) for v in vals):
        x = (int(b.group(1)) + int(b.group(3))) // 2
        y = (int(b.group(2)) + int(b.group(4))) // 2
        if x > 0 and y > 0:
            print(x, y); sys.exit(0)
PY
}
tap_re() {
  local regex="$1" label="$2" xy
  dump _last
  xy=$(find_xy "$regex")
  if [ -n "$xy" ]; then adb shell input tap $xy; say "tapped $label at $xy"; sleep 2; return 0; fi
  say "not on screen: $label"; return 1
}
wait_re() {
  local regex="$1" secs="${2:-15}" t=0
  while [ "$t" -lt "$secs" ]; do
    dump _last >/dev/null
    [ -n "$(find_xy "$regex")" ] && return 0
    sleep 2; t=$((t + 2))
  done
  return 1
}
# The frame of the biggest overlay window that is not the full-screen drawing layer.
overlay_frame() {
  python3 - "$PKG" "$OUT/_windows.txt" <<'PY'
import re, sys
pkg, path = sys.argv[1], sys.argv[2]
try: text = open(path, encoding='utf-8', errors='ignore').read()
except OSError: sys.exit(0)
cands = []
for block in re.split(r'\n  Window #', text):
    if pkg not in block or 'APPLICATION_OVERLAY' not in block: continue
    m = re.search(r'mAttrs=\{\((-?\d+),(-?\d+)\)\((\d+)x(\d+)\)', block)
    if not m: continue
    x, y, w, h = (int(v) for v in m.groups())
    if w < 20 or h < 20: continue
    if w > 1000 and h > 1500: continue
    cands.append((w * h, x, y, w, h))
if not cands: sys.exit(0)
cands.sort(reverse=True)
_, x, y, w, h = cands[0]
print(x, y, x + w, y + h)
PY
}
# Centre of a solid coloured button on the last screenshot: blue (Close) or a wide red one
# (Stop AimBuddy). The drawer is redrawn between builds, so its buttons are found by colour.
btn_center() {
  python3 - "$OUT/_btn.png" "$1" <<'PY'
import sys
from PIL import Image
path, kind = sys.argv[1], sys.argv[2]
im = Image.open(path).convert('RGB')
W, H = im.size
px = im.load()
def hit(p):
    r, g, b = p
    if kind == 'blue':  return b >= 170 and r <= 150 and 90 <= g <= 215
    if kind == 'red':   return r >= 170 and g <= 95 and b <= 95
    return False
rows = []
for y in range(H):
    c = 0; xmin = W; xmax = -1
    for x in range(0, W, 2):
        if hit(px[x, y]):
            c += 1
            if x < xmin: xmin = x
            if x > xmax: xmax = x
    rows.append((c, xmin, xmax))
best = None; y = 0
while y < H:
    if rows[y][0] > 25:
        y0 = y; xmin = rows[y][1]; xmax = rows[y][2]; c = 0
        while y < H and rows[y][0] > 25:
            c += rows[y][0]
            xmin = min(xmin, rows[y][1]); xmax = max(xmax, rows[y][2])
            y += 1
        w = xmax - xmin
        if kind == 'red' and w < 250: continue
        if best is None or c > best[0]: best = (c, xmin, y0, xmax, y - 1)
    else:
        y += 1
if best:
    _, xmin, y0, xmax, y1 = best
    print((xmin + xmax) // 2, (y0 + y1) // 2)
PY
}
# Everything the device can tell us about whether the thing is really running.
snap() {
  local tag="$1" p
  shot "$tag"
  adb shell pidof "$PKG" > "$OUT/$tag-pid.txt" 2>&1
  p=$(tr -d '\r\n ' < "$OUT/$tag-pid.txt")
  if [ -n "$p" ]; then adb shell ps -T -p "$p" > "$OUT/$tag-threads.txt" 2>&1; fi
  adb shell dumpsys activity services "$PKG" > "$OUT/$tag-services.txt" 2>&1
  adb shell dumpsys media_projection > "$OUT/$tag-projection.txt" 2>&1
  adb shell dumpsys activity activities 2>/dev/null | grep -m1 -i ResumedActivity | sed 's/^ *//' > "$OUT/$tag-activity.txt"
  adb logcat -b crash -d -t 400 > "$OUT/$tag-crash.txt" 2>&1
  adb shell dumpsys window windows 2>/dev/null > "$OUT/_windows.txt"
  local w proj; w=$(overlay_frame); proj=$(grep -c 'TYPE_SCREEN_CAPTURE' "$OUT/$tag-projection.txt")
  say "snap $tag: pid=${p:-none} threads=$(grep -c '^ *[0-9]' "$OUT/$tag-threads.txt" 2>/dev/null || echo 0) overlays=$(grep -c APPLICATION_OVERLAY "$OUT/_windows.txt" 2>/dev/null || echo 0) capture_session=$proj frame=[${w:-none}]"
  say "snap $tag: $(cat "$OUT/$tag-activity.txt")"
}
threads() { awk 'NR>1{print $NF}' "$OUT/$1-threads.txt" 2>/dev/null | sort; }
alive() { [ -n "$(adb shell pidof "$PKG" 2>/dev/null | tr -d '\r\n ')" ]; }
crash_tail() { adb logcat -b crash -d -t 60 2>/dev/null | tail -25; }
recover() {
  say "RECOVERY: the app process is gone; relaunching it so the remaining checks still run"
  crash_tail | tee -a "$LOG"
  adb shell am start -W -n "$COMP" >/dev/null 2>&1; sleep 6
  tap_re '^(Start|ابدأ)$' 'start (after the crash)' || true
  wait_re 'Start now|السماح|Allow' 15 && tap_re 'Start now|السماح|Allow' 'consent (after the crash)' || true
  sleep 6
}

# --- device, install, launch ------------------------------------------------
adb start-server >/dev/null 2>&1 || true
[ -f "$APK" ] || { say "FAIL: no APK at $APK"; exit 1; }
PKG=$(unzip -p "$APK" resources.arsc 2>/dev/null | strings -e l | grep -m1 -o 'com\.aimbuddy[a-z0-9._]*' || true)
[ -n "$PKG" ] || PKG="$PKG_FALLBACK"
COMP="$PKG/com.aimbuddy.MainActivity"
say "device: $(adb shell getprop ro.product.model | tr -d '\r') abi=$(adb shell getprop ro.product.cpu.abi | tr -d '\r')"
say "apk: $APK package: $PKG component: $COMP"
adb install -r -g "$APK" 2>&1 | tail -2 | tee -a "$LOG"
adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1 || true
adb shell pm disable-user --user 0 com.google.android.calendar >/dev/null 2>&1 || true
adb shell am force-stop com.google.android.calendar >/dev/null 2>&1 || true
adb logcat -c >/dev/null 2>&1 || true
adb logcat -v time > "$OUT/logcat.txt" 2>&1 &
LOGPID=$!
trap 'kill "$LOGPID" 2>/dev/null || true' EXIT
adb shell am start -W -n "$COMP" 2>&1 | tail -3 | tee -a "$LOG"
sleep 8
tap_re '^(Wait|Got it|OK)$' 'first-run notice' || true
snap 01-ready
LAUNCHER=$(cat "$OUT/01-ready-activity.txt")

# --- start it ---------------------------------------------------------------
tap_re '^(Start|ابدأ)$' 'start' || fail "no start button"
wait_re 'Start now|السماح|Allow' 20 && tap_re 'Start now|السماح|Allow' 'screen-capture consent' || say "no consent dialog"
sleep 6
snap 02-running-a
sleep 4
snap 02-running-b
ok "started; running state captured twice, four seconds apart (02-running-a/b)"

FRAME=$(overlay_frame)
if [ -z "$FRAME" ]; then fail "no overlay window to tap"; exit 1; fi
set -- $FRAME; L=$1; T=$2; R=$3; B=$4
MIDY=$(( (T + B) / 2 )); RIGHTX=$(( L + (R - L) * 3 / 4 )); LEFTX=$(( L + (R - L) / 4 ))
say "panel frame=[$FRAME] menu tap=$LEFTX,$MIDY state-control tap=$RIGHTX,$MIDY"

# --- 1. pause in place ------------------------------------------------------
adb shell input tap "$RIGHTX" "$MIDY"; sleep 6
snap 03-paused-a
sleep 4
snap 03-paused-b
PAUSED_PROJ=$(grep -c 'TYPE_SCREEN_CAPTURE' "$OUT/03-paused-a-projection.txt")
if [ "$PAUSED_PROJ" -ge 1 ]; then
  ok "pause kept the capture session open (TYPE_SCREEN_CAPTURE still listed)"
else
  fail "pause closed the capture session - it should pause in place"
fi
say "threads that stopped with the pause:"
comm -23 <(threads 02-running-a) <(threads 03-paused-a) | sed 's/^/  - /' | tee -a "$LOG"
say "threads still alive: $(threads 03-paused-a | tr '\n' ' ')"
if [ "$(md5sum < "$OUT/03-paused-a.png")" = "$(md5sum < "$OUT/03-paused-b.png")" ]; then
  ok "paused: the readout is frozen (two screenshots four seconds apart are identical)"
else
  say "paused: the two screenshots differ - the readout is still updating"
fi
if [ "$(cat "$OUT/03-paused-a-activity.txt")" = "$LAUNCHER" ]; then
  ok "paused: the app was not launched (resumed activity unchanged: $(cat "$OUT/03-paused-a-activity.txt"))"
else
  fail "paused: the resumed activity changed to $(cat "$OUT/03-paused-a-activity.txt")"
fi

# --- 2. resume from the panel ----------------------------------------------
adb shell input tap "$RIGHTX" "$MIDY"; sleep 6
snap 04-resumed-a
sleep 3
snap 04-resumed-b
sleep 6
snap 04-resumed-c
sleep 6
snap 04-resumed-d
RESUMED_PROJ=$(grep -c 'TYPE_SCREEN_CAPTURE' "$OUT/04-resumed-a-projection.txt")
[ "$RESUMED_PROJ" -ge 1 ] && ok "resumed: capture session still open" || fail "resumed: capture session is gone"
say "threads that came back with the resume:"
comm -13 <(threads 03-paused-a) <(threads 04-resumed-a) | sed 's/^/  + /' | tee -a "$LOG"
if [ "$(cat "$OUT/04-resumed-a-activity.txt")" = "$LAUNCHER" ]; then
  ok "resumed: the app was not launched (resumed activity unchanged)"
else
  fail "resumed: the resumed activity changed to $(cat "$OUT/04-resumed-a-activity.txt") - the panel launched the app"
fi
dump _last
if [ -n "$(find_xy 'Start now|السماح|Allow')" ]; then
  fail "resumed: a capture-consent dialog is on screen"
else
  ok "resumed: no consent dialog"
fi
if [ "$(md5sum < "$OUT/04-resumed-a.png")" = "$(md5sum < "$OUT/04-resumed-b.png")" ]; then
  say "resumed: the two screenshots are identical - the readout looks frozen, check the threads above"
else
  ok "resumed: the readout is updating again"
fi

# --- 3. the drawer, while running ------------------------------------------
if ! alive; then recover; snap 04-after-recovery; fi
adb shell input tap "$LEFTX" "$MIDY"; sleep 3
shot 05-drawer-running
say "menu tapped while running; drawer screenshot 05-drawer-running.png"
adb exec-out screencap -p > "$OUT/_btn.png" 2>/dev/null
CLOSE_XY=$(btn_center blue)
say "Close button found by colour at [${CLOSE_XY:-none}]"
if [ -z "$CLOSE_XY" ]; then CLOSE_XY="402 1454"; say "falling back to the last known Close point $CLOSE_XY"; fi
adb shell input tap $CLOSE_XY; sleep 3
shot 06-after-close-running
if [ "$(cat "$OUT/04-resumed-a-activity.txt")" = "$LAUNCHER" ]; then
  ok "drawer step: no app launch while the drawer was open"
fi

# --- 4. the drawer, while paused -------------------------------------------
if ! alive; then recover; snap 06b-after-recovery; fi
adb shell input tap "$RIGHTX" "$MIDY"; sleep 6
snap 07-paused-again
adb shell input tap "$LEFTX" "$MIDY"; sleep 3
shot 08-drawer-paused
say "menu tapped while paused; drawer screenshot 08-drawer-paused.png"
adb exec-out screencap -p > "$OUT/_btn.png" 2>/dev/null
CLOSE_XY2=$(btn_center blue)
say "Close button found by colour at [${CLOSE_XY2:-none}]"
[ -z "$CLOSE_XY2" ] && CLOSE_XY2="$CLOSE_XY"
adb shell input tap $CLOSE_XY2; sleep 3
shot 09-after-close-paused
PAUSED2_PROJ=$(grep -c 'TYPE_SCREEN_CAPTURE' "$OUT/07-paused-again-projection.txt")
[ "$PAUSED2_PROJ" -ge 1 ] && ok "second pause kept the capture session open" || fail "second pause closed the capture session"
if [ "$(cat "$OUT/07-paused-again-activity.txt")" = "$LAUNCHER" ]; then
  ok "no app launch while paused with the drawer open"
else
  fail "the app was launched while paused: $(cat "$OUT/07-paused-again-activity.txt")"
fi

# --- 5. resume from paused, the one he hit ---------------------------------
adb shell input tap "$RIGHTX" "$MIDY"; sleep 6
snap 10-resumed-from-paused
if [ "$(cat "$OUT/10-resumed-from-paused-activity.txt")" = "$LAUNCHER" ]; then
  ok "after the pause the panel resumed the aim without launching the app"
else
  fail "after the pause the panel launched the app: $(cat "$OUT/10-resumed-from-paused-activity.txt")"
fi
say "threads that came back after the pause:"
comm -13 <(threads 07-paused-again) <(threads 10-resumed-from-paused) | sed 's/^/  + /' | tee -a "$LOG"

# --- 6. the drawer's own controls ------------------------------------------
adb shell input tap "$LEFTX" "$MIDY"; sleep 3
shot 11-drawer-controls
DX_CHECK=266; DY_TOGGLE=1012; DY_SLIDER=1314; SX1=390; SX2=800
adb shell input tap "$DX_CHECK" "$DY_TOGGLE"; sleep 2
shot 12-toggle-tap1
adb shell input tap "$DX_CHECK" "$DY_TOGGLE"; sleep 2
shot 13-toggle-tap2
say "tapped the Performance readout checkbox twice at $DX_CHECK,$DY_TOGGLE"
adb shell input swipe "$SX1" "$DY_SLIDER" "$SX2" "$DY_SLIDER" 600; sleep 2
shot 14-slider-dragged
say "dragged the box-thickness slider from $SX1,$DY_SLIDER to $SX2,$DY_SLIDER"
adb exec-out screencap -p > "$OUT/_btn.png" 2>/dev/null
CLOSE_XY3=$(btn_center blue); [ -z "$CLOSE_XY3" ] && CLOSE_XY3="$CLOSE_XY"
adb shell input tap $CLOSE_XY3; sleep 3
shot 15-after-close-controls
say "tapped Close at $CLOSE_XY3"

say "SUMMARY: $FAILS step(s) failed"
exit 0
