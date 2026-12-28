#!/usr/bin/env bash
# Real-swipe rig, step 1: get a touch route on a userdebug emulator and find out how the
# app's Touch access screen wants to be set up. No aim measurement yet - this run only
# establishes whether injections are possible on this image and what the app offers.
set -uo pipefail
OUT="${UITEST_OUT:-/tmp/uitest}"
APK="${UITEST_APK:-$OUT/app.apk}"
SZK="${UITEST_SHIZUKU:-$OUT/shizuku.apk}"
mkdir -p "$OUT"
LOG="$OUT/report.txt"; : > "$LOG"
say() { echo "$@" | tee -a "$LOG"; }
shot() { adb exec-out screencap -p > "$OUT/$1.png" 2>/dev/null; say "screenshot $1.png $(stat -c%s "$OUT/$1.png" 2>/dev/null || echo 0) bytes"; }
dump() { timeout 30 adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; timeout 30 adb shell cat /sdcard/ui.xml > "$OUT/$1.xml" 2>/dev/null; }
texts() {
  python3 - "$OUT/$1.xml" <<'PY'
import re, sys
try: xml = open(sys.argv[1], encoding='utf-8', errors='ignore').read()
except OSError: sys.exit(0)
for m in re.finditer(r'<node[^>]*>', xml):
    tag = m.group(0)
    b = re.search(r'bounds="\[(-?\d+),(-?\d+)\]\[(-?\d+),(-?\d+)\]"', tag)
    t = re.search(r'text="([^"]*)"', tag); d = re.search(r'content-desc="([^"]*)"', tag)
    v = (t.group(1) if t else '') or (d.group(1) if d else '')
    if v.strip() and b:
        print(f"  [{b.group(1)},{b.group(2)}][{b.group(3)},{b.group(4)}] {v}")
PY
}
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
        print((int(b.group(1)) + int(b.group(3))) // 2, (int(b.group(2)) + int(b.group(4))) // 2); sys.exit(0)
PY
}
tap_re() {
  local regex="$1" label="$2" xy
  dump _last; xy=$(find_xy "$regex")
  if [ -n "$xy" ]; then adb shell input tap $xy; say "tapped $label at $xy"; sleep 2; return 0; fi
  say "not on screen: $label"; return 1
}
wait_re() {
  local regex="$1" secs="${2:-15}" t=0
  while [ "$t" -lt "$secs" ]; do dump _last >/dev/null; [ -n "$(find_xy "$regex")" ] && return 0; sleep 2; t=$((t+2)); done
  return 1
}

adb start-server >/dev/null 2>&1 || true
adb root >/dev/null 2>&1 || true
adb wait-for-device
sleep 3
say "build type: $(adb shell getprop ro.build.type | tr -d '\r')  sdk: $(adb shell getprop ro.build.version.sdk | tr -d '\r')  model: $(adb shell getprop ro.product.model | tr -d '\r')"
say "geometry: $(adb shell wm size | tr -d '\r')  $(adb shell wm density | tr -d '\r')"
say "adb identity: $(adb shell id | tr -d '\r')"
say "su on the image: $(adb shell 'ls -l /system/xbin/su /system/bin/su 2>&1' | tr -d '\r' | tr '\n' ' ')"
say "selinux: $(adb shell getenforce | tr -d '\r')"

# Shizuku, started from adb as the shell user
adb install -r -g "$SZK" 2>&1 | tail -1 | tee -a "$LOG"
say "shizuku packages: $(adb shell pm list packages 2>/dev/null | grep -i shizuku | tr -d '\r' | tr '\n' ' ')"
adb shell monkey -p moe.shizuku.privileged.api -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
sleep 8
shot 01-shizuku-app
say "shizuku data dir: $(adb shell ls -la /sdcard/Android/data/moe.shizuku.privileged.api/ 2>&1 | tr -d '\r' | tr '\n' ' ')"
if [ -f /dev/null ]; then :; fi
if adb shell test -f /sdcard/Android/data/moe.shizuku.privileged.api/start.sh; then
  adb shell sh /sdcard/Android/data/moe.shizuku.privileged.api/start.sh > "$OUT/01-shizuku-start.txt" 2>&1
  say "shizuku start output: $(tr -d '\r' < "$OUT/01-shizuku-start.txt" | tr '\n' ' ' | cut -c1-300)"
else
  say "no start.sh in the shizuku data dir yet"
fi
sleep 5
say "shizuku processes: $(adb shell ps -A 2>/dev/null | grep -i shizuku | tr -d '\r' | tr '\n' ' ')"
shot 02-shizuku-started

# the aim app: it opens on the Models screen, so get past it first
adb install -r -g "$APK" 2>&1 | tail -1 | tee -a "$LOG"
PKG=$(unzip -p "$APK" resources.arsc 2>/dev/null | strings -e l | grep -m1 -o 'com\.aimbuddy[a-z0-9._]*' || true)
say "package: $PKG"
adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1 || true
adb shell am start -W -n "$PKG/com.aimbuddy.MainActivity" 2>&1 | tail -3 | tee -a "$LOG"
sleep 6
tap_re '^(Wait|Got it|OK)$' 'first-run notice' || true
shot 03-app-home
dump 03-app-home
say "text nodes on the app home:"; texts 03-app-home | tee -a "$LOG"

# Models screen -> main screen
tap_re '^Done$' 'Done (leave the Models screen)' || say "no Done button"
sleep 3
tap_re '^(Got it|OK|Close)$' 'about dialog' || say "no about dialog"
sleep 2
shot 04-main-screen
dump 04-main-screen
say "text nodes on the main screen:"; texts 04-main-screen | tee -a "$LOG"

tap_re 'Touch access' 'touch access row' || say "no Touch access row found"
sleep 3
shot 05-touch-access
dump 05-touch-access
say "text nodes on the Touch access screen:"; texts 05-touch-access | tee -a "$LOG"

# try each route the screen offers, and record what happens
for opt in 'Shizuku' 'Root' 'ADB' 'Wireless'; do
  if tap_re "^$opt" "route: $opt"; then
    sleep 4
    shot "06-route-$opt"
    dump "06-route-$opt"
    say "text nodes after choosing $opt:"; texts "06-route-$opt" | tee -a "$LOG"
    tap_re '^(Allow|Allow all the time|OK|Grant|Start|موافق|السماح|تفعيل)$' "permission for $opt" || say "no permission dialog for $opt"
    sleep 3
    shot "07-after-$opt"
    dump "07-after-$opt"
    say "text nodes after the $opt permission:"; texts "07-after-$opt" | tee -a "$LOG"
    break
  fi
done
if [ "${UITEST_CLIP:-}" = "1" ] && [ -f "${UITEST_CLIP_FILE:-/tmp/uitest/clip.mp4}" ]; then
  say "clip phase: pushing the clip and recording the screen while the aim runs"
  adb push "${UITEST_CLIP_FILE:-/tmp/uitest/clip.mp4}" /sdcard/Movies/clip.mp4 2>&1 | tail -1 | tee -a "$LOG"
  adb shell settings put system pointer_location 1
  adb shell am start -n "$PKG/com.aimbuddy.MainActivity" >/dev/null 2>&1; sleep 4
  shot 08-before-start
  tap_re '^(Start|ابدأ)$' 'start' || say "no start button"
  wait_re 'Start now|السماح|Allow' 20 && tap_re 'Start now|السماح|Allow' 'consent' || say "no consent dialog"
  sleep 5
  shot 09-running
  say "touch access state: $(dump 09-running; texts 09-running | grep -i 'touch' | tr '\n' ' ')"
  adb shell am start -a android.intent.action.VIEW -d file:///sdcard/Movies/clip.mp4 -t video/mp4 >/dev/null 2>&1
  sleep 3
  shot 10-player
  adb shell screenrecord --time-limit 30 --bit-rate 8000000 /sdcard/rec.mp4 >/dev/null 2>&1 &
  RECPID=$!
  sleep 32
  wait $RECPID 2>/dev/null || true
  adb pull /sdcard/rec.mp4 "$OUT/rec.mp4" 2>&1 | tail -1 | tee -a "$LOG"
  shot 11-after-record
  say "recording: $(stat -c%s "$OUT/rec.mp4" 2>/dev/null || echo 0) bytes"
  adb shell settings put system pointer_location 0
fi
shot 07-end
say "SUMMARY: done"
