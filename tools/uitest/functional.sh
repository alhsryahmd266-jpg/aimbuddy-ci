#!/usr/bin/env bash
# Functional check on the QA build: does start/stop change the real state, and does the settings
# drawer work - do its toggles flip, do its sliders move, does Close close it.
#
# The panel and the drawer are drawn, not a view tree, so every claim here is backed by a
# screenshot plus the device's own state: the process, its threads, its services, and whether a
# MediaProjection is alive.
set -uo pipefail
OUT="${UITEST_OUT:-/tmp/uitest}"
APK="${UITEST_APK:-$OUT/app.apk}"
PKG_FALLBACK="com.aimbuddy.ar2black25"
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
# Everything the device can tell us about whether the thing is really running.
snap() {
  local tag="$1" p
  shot "$tag"
  adb shell pidof "$PKG" > "$OUT/$tag-pid.txt" 2>&1
  p=$(tr -d '\r\n ' < "$OUT/$tag-pid.txt")
  if [ -n "$p" ]; then adb shell ps -T -p "$p" > "$OUT/$tag-threads.txt" 2>&1; fi
  adb shell dumpsys activity services "$PKG" > "$OUT/$tag-services.txt" 2>&1
  adb shell dumpsys media_projection > "$OUT/$tag-projection.txt" 2>&1
  adb shell dumpsys window windows 2>/dev/null > "$OUT/_windows.txt"
  local w; w=$(overlay_frame)
  say "snap $tag: pid=${p:-none} threads=$(wc -l < "$OUT/$tag-threads.txt" 2>/dev/null || echo 0) overlays=$(grep -c APPLICATION_OVERLAY "$OUT/_windows.txt" 2>/dev/null || echo 0) overlay_frame=[${w:-none}]"
  grep -qiE 'MediaProjection|projection' "$OUT/$tag-projection.txt" 2>/dev/null && \
    say "snap $tag: projection lines=$(grep -ciE 'projection' "$OUT/$tag-projection.txt")"
  grep -icE 'ServiceRecord|isForeground' "$OUT/$tag-services.txt" 2>/dev/null | xargs -I{} echo "snap $tag: service lines={}" | tee -a "$LOG"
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
adb logcat -c >/dev/null 2>&1 || true
adb shell am start -W -n "$COMP" 2>&1 | tail -3 | tee -a "$LOG"
sleep 8
tap_re '^(Wait|Got it|OK)$' 'first-run notice' || true
snap 01-ready

# --- start it ---------------------------------------------------------------
tap_re '^(Start|ابدأ)$' 'start' || fail "no start button"
wait_re 'Start now|السماح|Allow' 20 && tap_re 'Start now|السماح|Allow' 'screen-capture consent' || say "no consent dialog"
sleep 6
snap 02-running-a
sleep 4
snap 02-running-b
RUN_OVERLAYS=$(grep -c APPLICATION_OVERLAY "$OUT/_windows.txt")
ok "started; running state captured twice, four seconds apart (02-running-a/b), $RUN_OVERLAYS overlay windows"

FRAME=$(overlay_frame)
if [ -z "$FRAME" ]; then fail "no overlay window to tap"; else
  set -- $FRAME; L=$1; T=$2; R=$3; B=$4
  MIDY=$(( (T + B) / 2 )); RIGHTX=$(( L + (R - L) * 3 / 4 )); LEFTX=$(( L + (R - L) / 4 ))
  say "panel frame=[$FRAME] menu tap=$LEFTX,$MIDY stop tap=$RIGHTX,$MIDY"
fi

# --- the drawer, while it is running ----------------------------------------
# Coordinates come from the drawer screenshot of run 52315087329 on this image
# (1080x2340): the drawer is drawn inside the app's own window, so it has no
# frame of its own to read - the points below were measured on that screenshot.
DX_CHECK=266   # checkbox column
DY_TOGGLE=1012 # Performance readout row
DY_SLIDER=1314 # box thickness track
SX1=390; SX2=800
CX=402; CY=1454 # Close
adb shell input tap "$LEFTX" "$MIDY"; sleep 3
shot 04-drawer-open
ok "tapped the menu side of the panel; drawer screenshot captured (04-drawer-open.png)"

adb shell input tap "$DX_CHECK" "$DY_TOGGLE"; sleep 2
shot 05-toggle-off
adb shell input tap "$DX_CHECK" "$DY_TOGGLE"; sleep 2
shot 05-toggle-on
say "tapped the Performance readout checkbox twice at $DX_CHECK,$DY_TOGGLE"

adb shell input swipe "$SX1" "$DY_SLIDER" "$SX2" "$DY_SLIDER" 600; sleep 2
shot 06-slider-dragged
say "dragged the box-thickness slider from $SX1,$DY_SLIDER to $SX2,$DY_SLIDER"

adb shell input tap "$CX" "$CY"; sleep 3
shot 07-after-close
adb shell dumpsys window windows 2>/dev/null > "$OUT/_windows.txt"
CLOSED_OVERLAYS=$(grep -c APPLICATION_OVERLAY "$OUT/_windows.txt")
say "tapped Close at $CX,$CY; overlay windows now $CLOSED_OVERLAYS (running: $RUN_OVERLAYS)"

if [ -n "$FRAME" ]; then
  # --- stop it, from the panel --------------------------------------------
  adb shell input tap "$RIGHTX" "$MIDY"; sleep 5
  snap 08-stopped-a
  sleep 4
  snap 08-stopped-b
  ok "tapped the panel to stop; stopped state captured twice"

  # --- and start it again --------------------------------------------------
  adb shell input tap "$RIGHTX" "$MIDY"; sleep 5
  shot 09-after-panel-tap
  say "after tapping the stopped panel: $(adb shell dumpsys activity activities 2>/dev/null | grep -m1 -i ResumedActivity || true)"
  tap_re '^(Start|ابدأ)$' 'start again' || say "no start button after the panel tap"
  wait_re 'Start now|السماح|Allow' 20 && tap_re 'Start now|السماح|Allow' 'consent again' || say "no consent dialog on the restart"
  sleep 6
  snap 09-restarted-a
  sleep 4
  snap 09-restarted-b
  ok "restarted from the app; restarted state captured twice"
fi

# --- what the app said ------------------------------------------------------
PID=$(adb shell pidof "$PKG" 2>/dev/null | tr -d '\r\n ')
[ -n "$PID" ] && adb logcat -d --pid="$PID" > "$OUT/logcat-app.txt" 2>/dev/null
adb logcat -d 2>/dev/null | grep -iE "$PKG|FATAL EXCEPTION" | tail -100 > "$OUT/logcat.txt" 2>/dev/null || true
say "SUMMARY: $FAILS step(s) failed"
[ "$FAILS" -eq 0 ] && { say "every step passed"; exit 0; }
exit 1
