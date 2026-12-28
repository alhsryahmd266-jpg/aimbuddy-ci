#!/usr/bin/env bash
# Real-swipe rig v4.
# A userdebug API 30 emulator at his phone's geometry (1080x2340, 440 dpi). The app's aim
# only swipes when it has a touch route (Shizuku or root), so this run gets one:
#   1. ask the app itself first ("Test touch access") on the stock image, whose su is AOSP su
#      and only takes a uid/gid - a build with an AOSP su fallback can work as it is;
#   2. only if the app still says "No route was available", turn dm-verity off, remount and
#      install a Magisk-shaped su (a setuid copy of sh, so "su -c cmd" works), then ask again.
# Then the clip phases: A synthetic portrait (exact ground truth), B real clip landscape,
# C real clip portrait. Measurement is the pointer overlay in the recording plus the raw
# input events from getevent.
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
HERE="$(cd "$(dirname "$0")" && pwd)"
cat > "$OUT/panelcolor.py" <<'PYEOF'
import sys
from PIL import Image
# the panel is green while aim assist is on and grey while it is off
path, x0, y0, x1, y1 = sys.argv[1], *[int(v) for v in sys.argv[2:6]]
im = Image.open(path).convert('RGB').crop((x0, y0, x1, y1))
px = list(im.getdata())
green = sum(1 for r, g, b in px if g > r + 25 and g > b + 25)
print(1 if green > len(px) * 0.05 else 0)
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
overlay_frame() { adb shell dumpsys window windows > "$OUT/_windows.txt" 2>/dev/null; python3 "$OUT/frame.py" "$PKG" "$OUT/_windows.txt"; }

panel_coupling() {
  local FRAME L T R B MIDY RIGHTX LEFTX
  FRAME=$(overlay_frame)
  if [ -z "$FRAME" ]; then say "coupling: no panel on screen"; return 1; fi
  set -- $FRAME; L=$1; T=$2; R=$3; B=$4
  MIDY=$(( (T + B) / 2 )); RIGHTX=$(( L + (R - L) * 3 / 4 )); LEFTX=$(( L + (R - L) / 4 ))
  say "coupling: panel frame=[$FRAME] switch=$RIGHTX,$MIDY menu=$LEFTX,$MIDY"
  shot 11-coupling-a
  adb shell input tap "$RIGHTX" "$MIDY"; shot 11-coupling-b
  sleep 3
  adb shell input tap "$RIGHTX" "$MIDY"; shot 11-coupling-c
  sleep 3
  adb shell input tap "$LEFTX" "$MIDY"; sleep 3
  adb shell input tap 538 265; sleep 2
  shot 11-coupling-drawer
  say "coupling: four frames captured (panel before, immediately after the tap, after the second tap, drawer on the Aim assist tab)"
  adb shell input keyevent 4; sleep 2
  return 0
}

enable_assist() { # leave the panel green (aim assist on), whatever state it starts in
  local FRAME L T R B MIDY RIGHTX state i
  FRAME=$(overlay_frame)
  if [ -z "$FRAME" ]; then say "no overlay panel to tap"; return 1; fi
  set -- $FRAME; L=$1; T=$2; R=$3; B=$4
  MIDY=$(( (T + B) / 2 )); RIGHTX=$(( L + (R - L) * 3 / 4 ))
  say "panel frame=[$FRAME] assist tap=$RIGHTX,$MIDY"
  i=0
  while [ "$i" -lt 3 ]; do
    adb exec-out screencap -p > "$OUT/_panel.png" 2>/dev/null
    state=$(python3 "$OUT/panelcolor.py" "$OUT/_panel.png" "$L" "$T" "$R" "$B" 2>/dev/null || echo 0)
    if [ "$state" = "1" ]; then say "panel is green: aim assist on"; return 0; fi
    say "panel is not green (attempt $((i + 1))): tapping the switch"
    adb shell input tap "$RIGHTX" "$MIDY"; sleep 3
    i=$((i + 1))
  done
  adb exec-out screencap -p > "$OUT/_panel.png" 2>/dev/null
  state=$(python3 "$OUT/panelcolor.py" "$OUT/_panel.png" "$L" "$T" "$R" "$B" 2>/dev/null || echo 0)
  say "panel green after the taps: $state"
  return 0
}

open_app() {
  adb shell am start -n "$PKG/com.aimbuddy.MainActivity" >/dev/null 2>&1; sleep 5
  tap_re '^(Wait|Got it|OK)$' 'first-run notice' || true
  tap_re '^Done$' 'Done (leave the Models screen)' || true
  sleep 2
  tap_re '^(Got it|OK|Close)$' 'about dialog' || true
  sleep 2
}

goto_touch_access() {
  open_app
  dump _last
  say "main screen:"; texts _last | tee -a "$LOG"
  tap_re 'Touch access' 'touch access row' || { say "no Touch access row"; return 1; }
  sleep 3
  dump _last
  say "touch access screen:"; texts _last | tee -a "$LOG"
}

# tap the app's own Test button and print its verdict; returns 0 when the app says it has a route
test_touch() {
  local tag="$1"
  adb shell 'rm -f /data/local/tmp/su.log' >/dev/null 2>&1 || true
  tap_re '^Test touch access$' "Test touch access ($tag)" || { say "no Test button ($tag)"; return 1; }
  sleep 6
  shot "05b-test-touch-$tag"
  dump "05b-test-touch-$tag"
  say "text after Test touch access ($tag):"; texts "05b-test-touch-$tag" | tee -a "$LOG"
  say "RootShell tag ($tag): $(adb shell 'logcat -d -s RootShell:* 2>/dev/null | tail -15' 2>&1 | tr -d '\r' | tr '\n' '|')"
  say "su.log after the test ($tag): $(timeout 20 adb shell 'cat /data/local/tmp/su.log 2>/dev/null | tail -20' 2>&1 | tr -d '\r' | tr '\n' '|')"
  say "avc denials ($tag): $(adb shell 'dmesg 2>/dev/null | grep -i "avc:" | tail -6' | tr -d '\r' | tr '\n' ' ')"
  if texts "05b-test-touch-$tag" | grep -qiE 'No route was available|not available|Not running|has to be running|was not granted'; then
    say "verdict ($tag): NO ROUTE"
    return 1
  fi
  say "verdict ($tag): the app reports a touch route"
  return 0
}

shim_root() {
  say "--- installing a Magisk-shaped su (setuid sh) so 'su -c cmd' works"
  say "overlay attempt: $(adb shell 'mkdir -p /data/local/tmp/ovl/upper /data/local/tmp/ovl/work; mount -t overlay overlay -o lowerdir=/system,upperdir=/data/local/tmp/ovl/upper,workdir=/data/local/tmp/ovl/work /system 2>&1; touch /system/bin/.rwtest && echo WRITABLE || echo READONLY' 2>&1 | tr -d '\r' | tr '\n' ' ')"
  adb shell 'rm -f /system/bin/.rwtest 2>/dev/null' >/dev/null 2>&1 || true
  if ! adb shell 'touch /system/bin/.rwtest 2>/dev/null && rm -f /system/bin/.rwtest' >/dev/null 2>&1; then
    say "overlay did not take, falling back to verity off and a reboot"
    say "verity: $(adb shell 'avbctl disable-verification' 2>&1 | tr -d '\r' | tr '\n' ' ')"
  adb disable-verity 2>&1 | tr -d '\r' | tee -a "$LOG" || true
  adb reboot >/dev/null 2>&1 || true
  sleep 12
  timeout 180 adb wait-for-device
  local t=0
  while [ "$t" -lt 240 ]; do
    [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ] && break
    sleep 3; t=$((t + 3))
  done
  adb root >/dev/null 2>&1 || true
  sleep 6
  timeout 180 adb wait-for-device
  adb shell setenforce 0 >/dev/null 2>&1 || true
  adb shell settings put system pointer_location 1 >/dev/null 2>&1 || true
  say "boot_completed: $(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')  selinux: $(adb shell getenforce 2>/dev/null | tr -d '\r')"
  # a real remount of the dm device, not the overlayfs that adb remount builds on top of
  # /data: an overlay upper on /data is nosuid, so a setuid su there never becomes root.
  say "real remount: $(adb shell 'mount -o rw,remount / 2>&1; mount -o rw,remount /system 2>&1' | tr -d '\r' | tr '\n' ' ')"
  say "system mount: $(adb shell 'mount | grep -E " /system " ' 2>&1 | tr -d '\r' | tr '\n' ' ')"
  if ! adb shell 'touch /system/xbin/.rwtest 2>/dev/null && rm -f /system/xbin/.rwtest' >/dev/null 2>&1; then
    say "real remount did not take, falling back to adb remount (overlayfs)"
    say "remount: $(adb remount 2>&1 | tr -d '\r' | tr '\n' ' ')"
  fi
  say "system mount now: $(adb shell 'mount | grep -E " /system " ' 2>&1 | tr -d '\r' | tr '\n' ' ')"
  say "system rw: $(adb shell 'touch /system/xbin/.rwtest && echo WRITABLE || echo READONLY' 2>&1 | tr -d '\r' | tr '\n' ' ')"
  adb shell 'rm -f /system/xbin/.rwtest 2>/dev/null' >/dev/null 2>&1 || true
  # The app looks for su the way a Magisk phone has it: a real su binary on PATH
  # (/system/bin), executable by an app, taking "su -c cmd" and "su 0 cmd" and answering
  # "su -v". The stock /system/xbin/su is AOSP su (uid/gid only) at mode 4750 root:shell,
  # so an app cannot even run it. tools/uitest/su is that binary: raw syscalls, static.
  fi
  adb push "$HERE/su" /data/local/tmp/su 2>&1 | tail -1 | tee -a "$LOG"
  for dst in /system/bin/su /system/xbin/su; do
    adb shell "cp -f /data/local/tmp/su $dst 2>/dev/null; chown root:shell $dst 2>/dev/null; chmod 4755 $dst 2>/dev/null" >/dev/null 2>&1 || true
  done
  say "su paths now: $(adb shell 'ls -l /system/bin/su /system/xbin/su 2>&1' | tr -d '\r' | tr '\n' ' ')"
  # an app has to be able to write the log for it to mean anything, and the app runs as
  # its own uid, so make the log world-writable before the app's probe runs
  adb shell 'chmod 777 /data/local/tmp; : > /data/local/tmp/su.log; chmod 666 /data/local/tmp/su.log' >/dev/null 2>&1 || true
  say "su -v: $(timeout 20 adb shell 'su -v' 2>&1 | tr -d '\r' | tr '\n' ' ')"
  # the app calls ProcessBuilder("su","-c","id") as its own uid; check that an app uid can
  # exec the binary at all, and whether the setuid bit survives the overlay
  say "su stat: $(adb shell 'stat -c "%A %U %G %n" /system/bin/su /system/xbin/su' 2>&1 | tr -d '\r' | tr '\n' ' ')"
  say "mounts: $(adb shell 'mount | grep -E " /system | /data | /data/local/tmp " ' 2>&1 | tr -d '\r' | tr '\n' ' ')"
  say "exec as an app uid: $(timeout 20 adb shell 'su 10167 /system/bin/su -c id' 2>&1 | tr -d '\r' | tr '\n' ' ')"
  say "avc exec denials: $(adb shell 'dmesg 2>/dev/null | grep -iE "avc:.*(execute|execmod|su_exec)" | tail -10' 2>&1 | tr -d '\r' | tr '\n' ' ')"
  say "avc untrusted_app: $(adb shell 'dmesg 2>/dev/null | grep -i "untrusted_app" | tail -10' 2>&1 | tr -d '\r' | tr '\n' ' ')"
  say "su -c id after the shim: $(timeout 20 adb shell 'su -c id' 2>&1 | tr -d '\r' | tr '\n' ' ')"
  say "su 0 id after the shim: $(timeout 20 adb shell 'su 0 id' 2>&1 | tr -d '\r' | tr '\n' ' ')"
}

shizuku_probe() {
  say "--- shizuku probe"
  adb install -r -g "$OUT/shizuku.apk" 2>&1 | tail -1 | tee -a "$LOG"
  adb shell pm grant moe.shizuku.privileged.api android.permission.WRITE_SECURE_SETTINGS >/dev/null 2>&1 || true
  adb shell monkey -p moe.shizuku.privileged.api -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
  sleep 10
  shot 13-shizuku-home
  dump 13-shizuku-home
  say "shizuku screen:"; texts 13-shizuku-home | tee -a "$LOG"
  say "shizuku internal files: $(adb shell 'ls -la /data/data/moe.shizuku.privileged.api/files/ 2>&1' | tr -d '\r' | tr '\n' ' ')"
  # we are root from adb: start Shizuku's own server with its own starter, no app root needed
  for f in /data/data/moe.shizuku.privileged.api/files/start.sh /data/user/0/moe.shizuku.privileged.api/files/start.sh; do
    if adb shell test -f "$f"; then
      say "starting shizuku with $f"
      adb shell "sh $f" > "$OUT/13-shizuku-start.txt" 2>&1
      say "start output: $(tr -d '\r' < "$OUT/13-shizuku-start.txt" | tr '\n' ' ' | cut -c1-400)"
      break
    fi
  done
  sleep 10
  say "shizuku process after the starter: $(adb shell ps -A 2>/dev/null | grep -i shizuku | tr -d '\r' | tr '\n' ' ')"
  # the app's Shizuku screen also offers "Start (for rooted devices)" - the button sits at
  # 238,1166 in the dump of this screen; tap it as well in case the starter did not take
  adb shell input tap 238 1166; sleep 10
  say "shizuku process after the Start button: $(adb shell ps -A 2>/dev/null | grep -i shizuku | tr -d '\r' | tr '\n' ' ')"
  dump 13b-shizuku-after
  say "shizuku screen after the start attempts:"; texts 13b-shizuku-after | tee -a "$LOG"
  shot 13b-shizuku-after
}

collect_app_logs() { # $1 tag
  say "app logs ($1):"
  adb shell logcat -d 2>/dev/null | grep -iE 'swipe|inject|motion|aimbuddy|RootShell|Shizuku' | tail -200 > "$OUT/app-$1.log"
  say "  logcat lines kept: $(wc -l < "$OUT/app-$1.log" 2>/dev/null || echo 0)"
  say "  files dir: $(adb shell "ls -la /sdcard/Android/data/$PKG/files/ 2>&1" | tr -d '\r' | tr '\n' ' ')"
  for f in $(adb shell "ls /sdcard/Android/data/$PKG/files/* 2>/dev/null" | tr -d '\r'); do
    adb pull "$f" "$OUT/" 2>&1 | tail -1 | tee -a "$LOG"
  done
}

play_clip() { # $1 remote path, $2 label
  adb shell am force-stop com.android.gallery3d >/dev/null 2>&1 || true
  adb shell am start -a android.intent.action.VIEW -d "file://$1" -t video/mp4 >/dev/null 2>&1
  sleep 4
  adb shell input keyevent 126; sleep 1
  shot "p-$2-a"; sleep 1; shot "p-$2-b"
  if cmp -s "$OUT/p-$2-a.png" "$OUT/p-$2-b.png"; then
    say "player looks paused on $2, tapping the middle of the video"
    adb shell input tap 270 585 >/dev/null 2>&1; sleep 1
    shot "p-$2-c"; sleep 1; shot "p-$2-d"
    cmp -s "$OUT/p-$2-c.png" "$OUT/p-$2-d.png" && say "STILL PAUSED on $2" || say "playing after the tap on $2"
  else
    say "player is advancing on $2"
  fi
}

record() { # $1 seconds, $2 out name
  adb shell rm -f /sdcard/rec.mp4 >/dev/null 2>&1
  adb shell "rm -f /sdcard/ge-$2.txt" >/dev/null 2>&1
  adb shell "nohup getevent -lt > /sdcard/ge-$2.txt 2>&1 &" >/dev/null 2>&1 || true
  adb shell screenrecord --time-limit "$1" --size 540x1170 --bit-rate 4000000 /sdcard/rec.mp4 >/dev/null 2>&1 &
  local p=$!
  sleep $(( $1 + 3 ))
  wait $p 2>/dev/null || true
  adb shell "pkill -f 'getevent -lt'" >/dev/null 2>&1 || true
  timeout 120 adb pull /sdcard/rec.mp4 "$OUT/$2.mp4" 2>&1 | tail -1 | tee -a "$LOG"
  timeout 60 adb pull "/sdcard/ge-$2.txt" "$OUT/ge-$2.txt" 2>&1 | tail -1 | tee -a "$LOG"
  say "recording $2: $(stat -c%s "$OUT/$2.mp4" 2>/dev/null || echo 0) bytes, input events $2: $(wc -l < "$OUT/ge-$2.txt" 2>/dev/null || echo 0) lines"
}

adb start-server >/dev/null 2>&1 || true
adb root >/dev/null 2>&1 || true
timeout 180 adb wait-for-device
sleep 3
say "build type: $(adb shell getprop ro.build.type | tr -d '\r')  sdk: $(adb shell getprop ro.build.version.sdk | tr -d '\r')  model: $(adb shell getprop ro.product.model | tr -d '\r')"
# the rig panel is set to his phone's own resolution and density, not the AVD's
adb shell wm size 1080x2400 >/dev/null 2>&1 || true
adb shell wm density 440 >/dev/null 2>&1 || true
say "cores: $(adb shell cat /proc/cpuinfo 2>/dev/null | grep -c processor)  mem: $(adb shell cat /proc/meminfo 2>/dev/null | grep MemTotal | tr -d '\r')"
say "geometry: $(adb shell wm size | tr -d '\r')  $(adb shell wm density | tr -d '\r')"
say "adb identity: $(adb shell id | tr -d '\r')"
say "su on the image: $(adb shell 'ls -l /system/xbin/su /system/bin/su 2>&1' | tr -d '\r' | tr '\n' ' ')"
say "selinux before: $(adb shell getenforce | tr -d '\r')"
adb shell setenforce 0 >/dev/null 2>&1 || true
say "selinux after setenforce 0: $(adb shell getenforce | tr -d '\r')"
say "su -c id on the stock image: $(adb shell 'su -c id' 2>&1 | tr -d '\r' | tr '\n' ' ')"
say "su 0 id on the stock image: $(adb shell 'su 0 id' 2>&1 | tr -d '\r' | tr '\n' ' ')"
adb shell settings put system pointer_location 1

adb install -r -g "$APK" 2>&1 | tail -1 | tee -a "$LOG"
PKG=$(unzip -p "$APK" resources.arsc 2>/dev/null | strings -e l | grep -m1 -o 'com\.aimbuddy[a-z0-9._]*' || true)
say "package: $PKG"
say "versionCode: $(adb shell dumpsys package "$PKG" 2>/dev/null | grep -m1 versionCode | tr -d '\r')"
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

# hook mode: the QA build can be told to publish the exact helper start line and to accept a
# helper that adb root started. Nothing about the helper itself changes.
if [ "${UITEST_HOOK:-0}" = "1" ]; then
  say "=== hook mode: start the helper as adb root, then let the app use it"
  adb shell am force-stop "$PKG" >/dev/null 2>&1 || true
  adb shell am start -n "$PKG/com.aimbuddy.MainActivity" --ez rig_helper 1 2>&1 | tail -2 | tee -a "$LOG"
  sleep 8
  say "RigHelper log: $(adb shell 'logcat -d -s RigHelper:* 2>/dev/null | tail -20' 2>&1 | tr -d '\r' | tr '\n' '|')"
  CMDLINE=$(adb shell "cat /sdcard/Android/data/$PKG/files/rig_helper_cmd.txt 2>/dev/null" | tr -d '\r')
  say "rig_helper_cmd.txt: $CMDLINE"
  if [ -n "$CMDLINE" ]; then
    adb shell "nohup $CMDLINE > /data/local/tmp/helper.log 2>&1 &" >/dev/null 2>&1 || true
    sleep 6
    say "helper log: $(adb shell 'cat /data/local/tmp/helper.log 2>/dev/null | tail -20' 2>&1 | tr -d '\r' | tr '\n' '|')"
    say "helper process: $(adb shell 'ps -A 2>/dev/null | grep -iE "aim|helper" ' 2>&1 | tr -d '\r' | tr '\n' ' ')"
  else
    say "no helper command published by the app"
  fi
  say "RigHelper log after the start: $(adb shell 'logcat -d -s RigHelper:* 2>/dev/null | tail -20' 2>&1 | tr -d '\r' | tr '\n' '|')"
  adb shell input keyevent 4; sleep 2
fi

goto_touch_access || say "could not open Touch access"
ROUTE_OK=0
if [ "${UITEST_ROOT:-0}" = "1" ]; then
  # root-probe check: install a real su, then ask the app whether it can see it
  say "=== root-probe mode: install a su an app can execute, then let the app judge it"
  test_touch stock || true
  shim_root
  goto_touch_access || say "could not reopen Touch access after the shim"
  tap_re '^Root$' 'route: Root' || say "no Root option"
  sleep 3
  if test_touch root_after_shim; then ROUTE_OK=1; fi
  say "su.log after the root probe: $(timeout 20 adb shell 'cat /data/local/tmp/su.log 2>/dev/null | tail -20' 2>&1 | tr -d '\r' | tr '\n' '|')"
  say "RootShell tag after the root probe: $(timeout 20 adb shell 'logcat -d -s RootShell:* 2>/dev/null | tail -25' 2>&1 | tr -d '\r' | tr '\n' '|')"
  say "route available: $ROUTE_OK"
  shot 06-route-final
  dump 06-route-final
  say "text nodes after the root probe:"; texts 06-route-final | tee -a "$LOG"
  adb shell input keyevent 4; sleep 2
elif test_touch stock; then
  say "the stock image's su is enough for this build"
  tap_re '^Root$' 'route: Root' || say "no Root option"
  ROUTE_OK=1
else
  say "stock image has no route for this build; going to Shizuku (the route his phone uses)"
  shizuku_probe
  goto_touch_access || say "could not reopen Touch access for the shizuku route"
  tap_re '^Shizuku$' 'route: Shizuku' || say "no Shizuku option"
  sleep 3
  if test_touch shizuku; then
    ROUTE_OK=1
  else
    tap_re '^(Allow|Allow all the time|OK|Grant|Always allow)$' 'shizuku grant dialog' || say "no shizuku grant dialog"
    sleep 3
    if test_touch shizuku2; then ROUTE_OK=1; fi
  fi
  # leave the app on the Shizuku route, never switch it back to Root
  tap_re '^Shizuku$' 'route: Shizuku (final)' || true
  sleep 2
fi
say "route available: $ROUTE_OK"
sleep 2
shot 06-route-final
dump 06-route-final
say "text nodes after the route was chosen:"; texts 06-route-final | tee -a "$LOG"
adb shell input keyevent 4; sleep 2

start_aim() {
  open_app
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
  adb shell dumpsys window windows 2>/dev/null | grep -iE 'APPLICATION_OVERLAY' | head -8 | tee -a "$LOG"
  say "logcat:"; adb shell logcat -d -t 400 2>/dev/null | grep -iE 'aimbuddy|inject|su:|root|touch' | tail -30 | tee -a "$LOG"
  panel_coupling || say "coupling check skipped"
  enable_assist || say "assist switch not tapped"
  shot 12-assist-final
  say "panel state after the assist tap: $(overlay_frame)"
  return 0
}

start_aim || say "aim did not start"

say "=== phase A: synthetic clip, portrait"
adb push "${UITEST_CLIP_FILE:-$OUT/clip.mp4}" /sdcard/Movies/clip.mp4 2>&1 | tail -1 | tee -a "$LOG"
play_clip /sdcard/Movies/clip.mp4 A
shot p-A-before
record 27 recA
collect_app_logs A
shot p-A-after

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
  collect_app_logs B
  shot p-B-after
  say "=== phase C: real clip, portrait"
  adb shell settings put system user_rotation 0
  sleep 4
  start_aim || say "aim did not start in portrait"
  play_clip /sdcard/Movies/real.mp4 C
  record 13 recC
  collect_app_logs C
  shot p-C-after
fi

say "--- health at the end of the run"
say "app pid: $(adb shell pidof "$PKG" 2>/dev/null | tr -d '\r')"
say "fatal/ANR count: $(adb shell logcat -d 2>/dev/null | grep -cE 'FATAL EXCEPTION|ANR in com\.aimbuddy|Force finishing')"
adb shell logcat -d 2>/dev/null | grep -E 'FATAL EXCEPTION|ANR in com\.aimbuddy|Force finishing|Process com\.aimbuddy.*died' | tail -20 | tee -a "$LOG"
say "app logcat (last 40 aim lines):"
adb shell logcat -d 2>/dev/null | grep -iE 'aimbuddy|inject|swipe|touch' | tail -40 | tee -a "$LOG"
adb shell settings put system pointer_location 0
adb shell settings put system user_rotation 0
shot 07-end
say "SUMMARY: done"
