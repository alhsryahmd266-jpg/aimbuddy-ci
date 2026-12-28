#!/usr/bin/env bash
# Real-swipe rig v3.
# A userdebug API 30 emulator at his phone's geometry (1080x2340, 440 dpi), root from adb and
# SELinux permissive so the app's root touch route can actually inject, then clip phases:
#   A  synthetic clip, portrait, exact ground truth (aim-rig-clip-1)
#   B  real gameplay clip, landscape (how the game actually runs on his phone)
#   C  real gameplay clip, portrait (letterboxed band)
# Measurement is the system pointer overlay recorded by screenrecord.
set -uo pipefail
OUT="${UITEST_OUT:-/tmp/uitest}"
APK="${UITEST_APK:-$OUT/app.apk}"
mkdir -p "$OUT"
cat > "$OUT/frame.py" <<'PYEOF'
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
PYEOF
LOG="$OUT/report.txt"; : > "$LOG"
say() { echo "$@" | tee -a "$LOG"; }
shot() { adb exec-out screencap -p > "$OUT/$1.png" 2>/dev/null; say "screenshot $1.png $(stat -c%s "$OUT/$1.png" 2>/dev/null || echo 0) bytes"; }
dump() { timeout 40 adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; timeout 40 adb shell cat /sdcard/ui.xml > "$OUT/$1.xml" 2>/dev/null; }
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

adb start-server >/dev/null 2>&1 || true
adb root >/dev/null 2>&1 || true
adb wait-for-device
sleep 3
say "build type: $(adb shell getprop ro.build.type | tr -d '\r')  sdk: $(adb shell getprop ro.build.version.sdk | tr -d '\r')  model: $(adb shell getprop ro.product.model | tr -d '\r')"
say "geometry: $(adb shell wm size | tr -d '\r')  $(adb shell wm density | tr -d '\r')"
say "adb identity: $(adb shell id | tr -d '\r')"
say "su on the image: $(adb shell 'ls -l /system/xbin/su /system/bin/su 2>&1' | tr -d '\r' | tr '\n' ' ')"
say "selinux before: $(adb shell getenforce | tr -d '\r')"
adb shell setenforce 0 >/dev/null 2>&1 || true
say "selinux after setenforce 0: $(adb shell getenforce | tr -d '\r')"
say "su -c id from shell before the shim: $(adb shell 'su -c id' 2>&1 | tr -d '\r' | tr '\n' ' ')"
# The image ships AOSP su, which only takes a uid/gid: "su -c cmd" answers
# "invalid uid/gid '-c'", and the app's own root probe then says "Root: Not available".
# A Magisk phone's su takes -c, which is what the app is written for. So give this image a
# su that behaves the same: a setuid copy of sh (sh -c cmd == su -c cmd). /system is behind
# dm-verity on API 30, so turn verification off, reboot, and remount before writing.
say "verity: $(adb shell 'avbctl disable-verification' 2>&1 | tr -d '\r' | tr '\n' ' ')"
adb disable-verity 2>&1 | tr -d '\r' | tee -a "$LOG" || true
adb reboot >/dev/null 2>&1 || true
sleep 10
adb wait-for-device
t=0
while [ "$t" -lt 180 ]; do
  [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ] && break
  sleep 3; t=$((t + 3))
done
say "boot_completed after the verity reboot: $(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')"
adb root >/dev/null 2>&1 || true
sleep 5
adb wait-for-device
adb shell setenforce 0 >/dev/null 2>&1 || true
say "remount: $(adb remount 2>&1 | tr -d '\r' | tr '\n' ' ')"
say "system rw: $(adb shell 'mount -o rw,remount / 2>&1; mount -o rw,remount /system 2>&1; touch /system/xbin/.rwtest && echo WRITABLE || echo READONLY' 2>&1 | tr -d '\r' | tr '\n' ' ')"
adb shell 'rm -f /system/xbin/.rwtest 2>/dev/null' >/dev/null 2>&1 || true
adb shell 'cp /system/bin/sh /system/xbin/su.new 2>/dev/null; chown root:shell /system/xbin/su.new 2>/dev/null; chmod 4755 /system/xbin/su.new 2>/dev/null; cp -f /system/xbin/su /system/xbin/su.aosp 2>/dev/null; mv -f /system/xbin/su.new /system/xbin/su 2>/dev/null; ls -l /system/xbin/su' 2>&1 | tr -d '\r' | tee -a "$LOG"
say "su -c id from shell after the shim: $(adb shell 'su -c id' 2>&1 | tr -d '\r' | tr '\n' ' ')"
# if the write path did not work, bind-mount the same shim over the stock su instead
if adb shell 'su -c id' 2>&1 | grep -q 'invalid uid'; then
  say "write path did not take, trying a bind mount"
  adb shell 'cp /system/bin/sh /data/local/tmp/su; chown root:shell /data/local/tmp/su; chmod 4755 /data/local/tmp/su; mount --bind /data/local/tmp/su /system/xbin/su 2>&1; mount -o remount,bind,suid /system/xbin/su 2>&1; ls -l /system/xbin/su' 2>&1 | tr -d '\r' | tee -a "$LOG"
  say "su -c id after the bind mount: $(adb shell 'su -c id' 2>&1 | tr -d '\r' | tr '\n' ' ')"
fi
adb shell settings put system pointer_location 1

adb install -r -g "$APK" 2>&1 | tail -1 | tee -a "$LOG"
PKG=$(unzip -p "$APK" resources.arsc 2>/dev/null | strings -e l | grep -m1 -o 'com\.aimbuddy[a-z0-9._]*' || true)
say "package: $PKG"
say "app-uid su test: $(adb shell "run-as $PKG su -c id" 2>&1 | tr -d '\r' | tr '\n' ' ')"
adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1 || true
adb shell am start -W -n "$PKG/com.aimbuddy.MainActivity" 2>&1 | tail -3 | tee -a "$LOG"
sleep 6
tap_re '^(Wait|Got it|OK)$' 'first-run notice' || true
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

say "--- the app's own touch-access test"
tap_re '^Test touch access$' 'Test touch access' || say "no Test button"
sleep 6
shot 05b-test-touch
dump 05b-test-touch
say "text after Test touch access:"; texts 05b-test-touch | tee -a "$LOG"
say "logcat around the test:"; adb shell logcat -d -t 300 2>/dev/null | grep -iE 'aimbuddy|su |root|inject|shizuku' | tail -25 | tee -a "$LOG"
tap_re '^Root$' 'route: Root' || say "no Root option"
sleep 4
shot 06-route-Root
dump 06-route-Root
say "text nodes after choosing Root:"; texts 06-route-Root | tee -a "$LOG"
adb shell input keyevent 4; sleep 2
dump 07-main-again
say "text nodes back on the main screen:"; texts 07-main-again | tee -a "$LOG"

overlay_frame() {
  adb shell dumpsys window windows > "$OUT/_windows.txt" 2>/dev/null
  python3 "$OUT/frame.py" "$PKG" "$OUT/_windows.txt"
}

enable_assist() {
  local FRAME L T R B MIDY RIGHTX
  FRAME=$(overlay_frame)
  if [ -z "$FRAME" ]; then say "no overlay panel to tap"; return 1; fi
  set -- $FRAME; L=$1; T=$2; R=$3; B=$4
  MIDY=$(( (T + B) / 2 )); RIGHTX=$(( L + (R - L) * 3 / 4 ))
  say "panel frame=[$FRAME] assist tap=$RIGHTX,$MIDY"
  adb shell input tap "$RIGHTX" "$MIDY"; sleep 3
  shot 10-assist-on
  return 0
}

start_aim() {
  adb shell am start -n "$PKG/com.aimbuddy.MainActivity" >/dev/null 2>&1; sleep 4
  tap_re '^Done$' 'Done' || true
  tap_re '^(Got it|OK|Close)$' 'about' || true
  dump _last
  say "screen before Start:"; texts _last | tee -a "$LOG"
  tap_re '^(Start|ابدأ)$' 'Start' || { say "NO START BUTTON"; return 1; }
  sleep 5
  tap_re '^(Allow|Grant|OK|موافق|السماح|تفعيل|Start now|Grant access|السماح بالوصول)$' 'grant dialog' || say "no grant dialog"
  sleep 6
  shot 09-running
  dump 09-running
  say "after Start:"; texts 09-running | tee -a "$LOG"
  say "touch access row: $(texts 09-running | grep -i 'touch access' | tr '\n' ' ')"
  say "overlay windows: $(adb shell dumpsys window windows 2>/dev/null | grep -c 'APPLICATION_OVERLAY' | tr -d '\r')"
  adb shell dumpsys window windows 2>/dev/null | grep -iE 'APPLICATION_OVERLAY|aimbuddy' | head -12 | tee -a "$LOG"
  say "logcat:"; adb shell logcat -d -t 400 2>/dev/null | grep -iE 'aimbuddy|inject|su:|root' | tail -30 | tee -a "$LOG"
  enable_assist || say "assist switch not tapped"
  say "panel state after the assist tap: $(overlay_frame)"
  return 0
}

play_clip() { # $1 remote path, $2 label
  adb shell am force-stop com.android.gallery3d >/dev/null 2>&1 || true
  adb shell am start -a android.intent.action.VIEW -d "file://$1" -t video/mp4 >/dev/null 2>&1
  sleep 4
  adb shell input keyevent 126; sleep 1
  shot "p-$2-a"; sleep 1; shot "p-$2-b"
  if cmp -s "$OUT/p-$2-a.png" "$OUT/p-$2-b.png"; then
    say "player looks paused on $2, tapping the middle of the video"
    adb shell input tap 540 1170 >/dev/null 2>&1; sleep 1
    shot "p-$2-c"; sleep 1; shot "p-$2-d"
    cmp -s "$OUT/p-$2-c.png" "$OUT/p-$2-d.png" && say "STILL PAUSED on $2" || say "playing after the tap on $2"
  else
    say "player is advancing on $2"
  fi
}

record() { # $1 seconds, $2 out name
  adb shell rm -f /sdcard/rec.mp4 >/dev/null 2>&1
  adb shell "rm -f /sdcard/ge-$2.txt" >/dev/null 2>&1
  # raw input events too: if the app injects through uinput or sendevent the touch shows up here
  # with exact coordinates, which beats reading the pointer overlay out of the pixels.
  adb shell "nohup getevent -lt > /sdcard/ge-$2.txt 2>&1 &" >/dev/null 2>&1 || true
  adb shell screenrecord --time-limit "$1" --size 540x1170 --bit-rate 4000000 /sdcard/rec.mp4 >/dev/null 2>&1 &
  local p=$!
  sleep $(( $1 + 3 ))
  wait $p 2>/dev/null || true
  adb shell "pkill -f 'getevent -lt'" >/dev/null 2>&1 || true
  adb pull /sdcard/rec.mp4 "$OUT/$2.mp4" 2>&1 | tail -1 | tee -a "$LOG"
  adb pull "/sdcard/ge-$2.txt" "$OUT/ge-$2.txt" 2>&1 | tail -1 | tee -a "$LOG"
  say "recording $2: $(stat -c%s "$OUT/$2.mp4" 2>/dev/null || echo 0) bytes, input events $2: $(wc -l < "$OUT/ge-$2.txt" 2>/dev/null || echo 0) lines"
}

start_aim || say "aim did not start"

# --- phase A: synthetic clip, portrait, exact ground truth
say "=== phase A: synthetic clip, portrait"
adb push "${UITEST_CLIP_FILE:-$OUT/clip.mp4}" /sdcard/Movies/clip.mp4 2>&1 | tail -1 | tee -a "$LOG"
play_clip /sdcard/Movies/clip.mp4 A
shot p-A-before
record 27 recA
shot p-A-after

# --- phase B: real gameplay clip, landscape
if [ -f "$OUT/real.mp4" ]; then
  say "=== phase B: real clip, landscape"
  adb push "$OUT/real.mp4" /sdcard/Movies/real.mp4 2>&1 | tail -1 | tee -a "$LOG"
  adb shell settings put system accelerometer_rotation 0
  adb shell settings put system user_rotation 1
  sleep 4
  say "geometry now: $(adb shell wm size | tr -d '\r')  rotation: $(adb shell settings get system user_rotation | tr -d '\r')"
  shot p-B-rotated
  start_aim || say "aim did not start in landscape"
  play_clip /sdcard/Movies/real.mp4 B
  shot p-B-before
  record 13 recB
  shot p-B-after
  # --- phase C: same clip, portrait
  say "=== phase C: real clip, portrait"
  adb shell settings put system user_rotation 0
  sleep 4
  start_aim || say "aim did not start in portrait"
  play_clip /sdcard/Movies/real.mp4 C
  record 13 recC
  shot p-C-after
fi

adb shell settings put system pointer_location 0
adb shell settings put system user_rotation 0
shot 07-end
say "SUMMARY: done"
