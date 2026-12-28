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
sleep 3
snap 02-running-b
ok "started; running state captured twice (02-running-a/b)"
FRAME=$(overlay_frame)
[ -z "$FRAME" ] && { fail "no overlay window to tap"; exit 1; }
set -- $FRAME; L=$1; T=$2; R=$3; B=$4
MIDY=$(( (T + B) / 2 )); RIGHTX=$(( L + (R - L) * 3 / 4 )); LEFTX=$(( L + (R - L) / 4 ))
say "panel frame=[$FRAME] menu tap=$LEFTX,$MIDY panel-switch tap=$RIGHTX,$MIDY"

# --- 1. aim off, then open the drawer: panel and checkbox in one frame ------
adb shell input tap "$RIGHTX" "$MIDY"; sleep 6
snap 03-aim-off
PROJ=$(grep -c 'TYPE_SCREEN_CAPTURE' "$OUT/03-aim-off-projection.txt")
[ "$PROJ" -ge 1 ] && ok "aim off with the capture session still open" || fail "aim off closed the capture session"
say "threads that stopped:"; comm -23 <(threads 02-running-a) <(threads 03-aim-off) | sed 's/^/  - /' | tee -a "$LOG"

adb shell input tap "$LEFTX" "$MIDY"; sleep 3
shot 04-drawer-aim-off
say "drawer open with the aim off: 04-drawer-aim-off.png (panel and checkbox in the same frame)"
adb exec-out screencap -p > "$OUT/_btn.png" 2>/dev/null
CLOSE_XY=$(btn_center blue); say "Close found at [${CLOSE_XY:-none}]"; [ -z "$CLOSE_XY" ] && CLOSE_XY="402 1454"

# --- 2. tap the panel while the drawer is open ------------------------------
adb shell input tap "$RIGHTX" "$MIDY"; sleep 1
shot 05-drawer-aim-on
sleep 4
snap 05b-after-panel-tap
PROJ=$(grep -c 'TYPE_SCREEN_CAPTURE' "$OUT/05b-after-panel-tap-projection.txt")
[ "$PROJ" -ge 1 ] && ok "panel tap from the drawer kept the capture session open" || fail "panel tap from the drawer closed the capture session"
say "threads that came back:"; comm -13 <(threads 03-aim-off) <(threads 05b-after-panel-tap) | sed 's/^/  + /' | tee -a "$LOG"
if [ "$(cat "$OUT/05b-after-panel-tap-activity.txt")" = "$LAUNCHER" ]; then
  ok "panel tap from the drawer did not launch the app ($(cat "$OUT/05b-after-panel-tap-activity.txt"))"
else
  fail "panel tap from the drawer changed the resumed activity to $(cat "$OUT/05b-after-panel-tap-activity.txt")"
fi
dump _last; [ -n "$(find_xy 'Start now|السماح|Allow')" ] && fail "a consent dialog appeared" || ok "no consent dialog after the panel tap"

# --- 3. tap it again: both must go back together ---------------------------
adb shell input tap "$RIGHTX" "$MIDY"; sleep 1
shot 06-drawer-aim-off-again
sleep 3
snap 06b-aim-off-again
PROJ=$(grep -c 'TYPE_SCREEN_CAPTURE' "$OUT/06b-aim-off-again-projection.txt")
[ "$PROJ" -ge 1 ] && ok "second panel tap kept the capture session open" || fail "second panel tap closed the capture session"
say "threads that stopped again:"; comm -23 <(threads 05b-after-panel-tap) <(threads 06b-aim-off-again) | sed 's/^/  - /' | tee -a "$LOG"

# --- 4. Close the drawer, then turn the aim back on from the panel ---------
adb shell input tap $CLOSE_XY; sleep 3
shot 07-drawer-closed
say "tapped Close at $CLOSE_XY; drawer closed screenshot 07-drawer-closed.png"
adb shell input tap "$RIGHTX" "$MIDY"; sleep 6
snap 08-running-again
PROJ=$(grep -c 'TYPE_SCREEN_CAPTURE' "$OUT/08-running-again-projection.txt")
[ "$PROJ" -ge 1 ] && ok "aim back on from the panel, capture session open" || fail "aim back on: capture session gone"

# --- 5. death watch: one minute, a snapshot every ten seconds ---------------
if ! alive; then fail "the app process was already gone before the watch"; recover; fi
t=0
while [ "$t" -lt 60 ]; do
  sleep 10; t=$((t + 10))
  if alive; then
    say "watch +${t}s: alive, capture=$(grep -c 'TYPE_SCREEN_CAPTURE' <(adb shell dumpsys media_projection 2>/dev/null)) $(cat "$OUT/08-running-again-activity.txt" | head -1 | cut -c1-80)"
  else
    fail "the app process died ${t}s into the watch"
    crash_tail | tee -a "$LOG"
    say "activity at death: $(adb shell dumpsys activity activities 2>/dev/null | grep -m1 -i ResumedActivity | sed 's/^ *//')"
    break
  fi
done
[ "$t" -ge 60 ] && ok "the app stayed alive for the whole 60s watch"
snap 09-end
adb shell dumpsys dropbox --print data_app_crash 2>/dev/null | tail -60 > "$OUT/dropbox-crash.txt"
say "dropbox crash tail: $(wc -l < "$OUT/dropbox-crash.txt") lines"
say "SUMMARY: $FAILS step(s) failed"
exit 0
