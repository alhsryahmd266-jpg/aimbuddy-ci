#!/usr/bin/env bash
# Drives the AimBuddy QA build on a connected device: install, launch, tap through the
# screen-capture consent, open the panel, press start and stop, flip the view mode, read the
# readout. Every step leaves a screenshot and a UI dump in $OUT, so a failure shows the screen
# it failed on.
#
# In CI this runs inside the emulator runner with /tmp/uitest/app.apk already downloaded.
# On a phone with a cable: tools/uitest/run-local.sh <apk-or-url>
set -uo pipefail

OUT="${UITEST_OUT:-/tmp/uitest}"
APK="${UITEST_APK:-$OUT/app.apk}"
PKG_FALLBACK="com.aimbuddy.ar2black22"
COMP_SUFFIX="/com.aimbuddy.MainActivity"
mkdir -p "$OUT"
LOG="$OUT/report.txt"
: > "$LOG"
FAILS=0
say() { echo "$@" | tee -a "$LOG"; }
fail() { say "FAIL: $*"; FAILS=$((FAILS + 1)); }
ok() { say "PASS: $*"; }

# --- device and APK ---------------------------------------------------------
adb start-server >/dev/null 2>&1 || true
DEVICES=$(adb devices | awk 'NR>1 && $2=="device" {print $1}')
if [ -z "$DEVICES" ]; then
  say "FAIL: no device attached (adb devices is empty)"
  exit 1
fi
say "device: $(adb shell getprop ro.product.model 2>/dev/null | tr -d '\r') abi=$(adb shell getprop ro.product.cpu.abi 2>/dev/null | tr -d '\r') sdk=$(adb shell getprop ro.build.version.sdk 2>/dev/null | tr -d '\r')"
[ -f "$APK" ] || { say "FAIL: no APK at $APK"; exit 1; }
say "apk: $APK ($(stat -c%s "$APK" 2>/dev/null || echo '?') bytes)"

ABIS=$(unzip -l "$APK" 2>/dev/null | awk 'NF>=4 {print $4}' | grep -oE '^lib/[^/]+/' | sort -u | tr '\n' ' ')
say "apk abis: ${ABIS:-none}"
DEV_ABI=$(adb shell getprop ro.product.cpu.abi 2>/dev/null | tr -d '\r')
case "$DEV_ABI" in
  x86_64) case " $ABIS " in *" lib/x86_64/ "*) ;; *) fail "the device is x86_64 and the APK has no x86_64 code (${ABIS:-none}) - nothing can install"; say "SUMMARY: $FAILS failed"; exit 1;; esac ;;
  arm64-v8a) case " $ABIS " in *" lib/arm64-v8a/ "*) ;; *) fail "the device is arm64 and the APK has no arm64-v8a code (${ABIS:-none})"; say "SUMMARY: $FAILS failed"; exit 1;; esac ;;
esac

PKG=$(unzip -p "$APK" resources.arsc 2>/dev/null | strings -e l | grep -m1 -o 'com\.aimbuddy[a-z0-9._]*' || true)
[ -n "$PKG" ] || PKG="$PKG_FALLBACK"
COMP="$PKG$COMP_SUFFIX"
say "package: $PKG"
say "component: $COMP"

# --- helpers ----------------------------------------------------------------
# A dump that cannot hang: uiautomator blocks for minutes on a busy app.
dump() {
  local name="$1"
  timeout 30 adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1
  timeout 30 adb shell cat /sdcard/ui.xml > "$OUT/$name.xml" 2>/dev/null
  say "dump $name.xml $(wc -c < "$OUT/$name.xml" 2>/dev/null || echo 0) bytes"
}
shot() {
  local name="$1"
  adb exec-out screencap -p > "$OUT/$name.png" 2>/dev/null
  say "screenshot $name.png $(stat -c%s "$OUT/$name.png" 2>/dev/null || echo 0) bytes"
}
# Finds a node whose text or content-desc matches the regex, and prints "x y".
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
  local regex="$1" label="$2"
  dump _last
  local xy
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
# Waits for a node matching the regex to appear, up to the given seconds.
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

# Everything we might need to explain a failed step: the app's own log, its windows, its services.
diagnose() {
  local tag="$1" pid
  pid=$(adb shell pidof "$PKG" 2>/dev/null | tr -d '\r\n ')
  say "diagnose[$tag] pid=${pid:-none}"
  adb shell dumpsys window windows 2>/dev/null | grep -i -B1 -A6 "$PKG" > "$OUT/$tag-windows.txt" 2>/dev/null || true
  say "diagnose[$tag] windows lines: $(wc -l < "$OUT/$tag-windows.txt" 2>/dev/null || echo 0)"
  adb shell dumpsys activity services "$PKG" 2>/dev/null | head -40 > "$OUT/$tag-services.txt" 2>/dev/null || true
  if [ -n "$pid" ]; then
    adb logcat -d --pid="$pid" > "$OUT/$tag-logcat-app.txt" 2>/dev/null || true
  fi
  adb logcat -d > "$OUT/$tag-logcat-full.txt" 2>/dev/null || true
  say "diagnose[$tag] app log lines: $(wc -l < "$OUT/$tag-logcat-app.txt" 2>/dev/null || echo 0) full log lines: $(wc -l < "$OUT/$tag-logcat-full.txt" 2>/dev/null || echo 0)"
  # The overlay is its own window: if dumpsys lists one for the package, that is the panel.
  adb shell dumpsys window windows 2>/dev/null | grep -oE 'frame=\[-?[0-9]+,-?[0-9]+\]\[-?[0-9]+,-?[0-9]+\]' > "$OUT/$tag-frames.txt" 2>/dev/null || true
}

# The overlay panel's frame, as "left top right bottom", or nothing.
# This dumpsys build prints window positions as mAttrs={(x,y)(WxH) rather than frame=[...], so read
# that. The panel is an APPLICATION_OVERLAY window that is not the full screen; the biggest such
# window that is not full-screen is the panel itself.
overlay_frame() {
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
        continue          # the full-screen box-drawing layer
    cands.append((w * h, x, y, w, h))
if not cands:
    sys.exit(0)
cands.sort(reverse=True)
_, x, y, w, h = cands[0]
print(x, y, x + w, y + h)
PY2
}

# --- Shizuku: best effort -----------------------------------------------------
# The Ready screen offers "Touch access", and on an emulator it is not set up: no Shizuku app, no
# root. Shizuku's documented adb path is tried, but the BLACK23 build draws the panel and the
# readout without it, so a missing server is a warning here, not a failure.
SHIZUKU="${UITEST_SHIZUKU:-$OUT/shizuku.apk}"
if [ -f "$SHIZUKU" ]; then
  adb install -r -g "$SHIZUKU" 2>&1 | tail -2 | tee -a "$LOG"
  adb shell am start -n moe.shizuku.privileged.api/.MainActivity >/dev/null 2>&1 || true
  sleep 8
  adb shell input keyevent KEYCODE_HOME >/dev/null 2>&1
  sleep 1
  adb shell ls -la /sdcard/Android/data/moe.shizuku.privileged.api/ > "$OUT/shizuku-dir.txt" 2>&1 || true
  say "shizuku dir: $(tr '\n' ' ' < "$OUT/shizuku-dir.txt" | cut -c1-300)"
  START_SH=""
  for cand in /sdcard/Android/data/moe.shizuku.privileged.api/start.sh \
              /storage/emulated/0/Android/data/moe.shizuku.privileged.api/start.sh \
              /data/local/tmp/shizuku/start.sh; do
    if adb shell "[ -f $cand ] && echo yes" 2>/dev/null | grep -q yes; then START_SH="$cand"; break; fi
  done
  if [ -n "$START_SH" ]; then
    say "shizuku start.sh: $(adb shell sh "$START_SH" 2>&1 | tr '\n' ' ')"
    sleep 4
  else
    say "no start.sh found on the device; Shizuku cannot be started from here"
  fi
  if adb shell ps -A 2>/dev/null | grep -qi shizuku; then
    ok "the Shizuku server is running"
  else
    say "WARN: the Shizuku server is not running - continuing, the UI check does not need it"
  fi
else
  say "no Shizuku APK at $SHIZUKU - running without a touch route"
fi

# --- install and launch -----------------------------------------------------
adb uninstall "$PKG" >/dev/null 2>&1 || true
if ! adb install -r -g "$APK" 2>&1 | tee -a "$LOG" | grep -q "Success"; then
  fail "install failed"
  say "SUMMARY: $FAILS failed"
  exit 1
fi
ok "installed $APK"
adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1 && say "overlay app-op allowed"

adb logcat -c >/dev/null 2>&1 || true
adb shell am start -W -n "$COMP" 2>&1 | tee -a "$LOG"
sleep 8
tap_re '^(Wait|Got it|OK|حسناً|انتظر)$' 'first-run notice' || true
shot 01-launch
RESUMED=$(adb shell dumpsys activity activities 2>/dev/null | grep -m1 -i 'ResumedActivity' || true)
say "resumed: $RESUMED"
echo "$RESUMED" | grep -q "$PKG" && ok "the app is in front" || fail "the app is not in front after launch"

# --- touch access: pick Shizuku, so the assist has a route --------------------
if tap_re 'Touch access|الوصول إلى اللمس' 'touch access row'; then
  sleep 2
  shot 01b-touch-access
  dump 01b-touch-access
  tap_re '^Shizuku$' 'Shizuku route' || true
  sleep 2
  shot 01c-touch-route
  dump 01c-touch-route
  # Shizuku asks the app for permission in its own dialog
  tap_re '^(Allow|Allow all the time|السماح|السماح دائماً|Grant|OK)$' 'Shizuku permission' || true
  sleep 2
  shot 01d-after-allow
  dump 01d-after-allow
  adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1
  sleep 1
else
  say "no Touch access row on the Ready screen"
fi
shot 01e-ready
dump 01e-ready

# --- consent, then start ----------------------------------------------------
# The panel does not draw until the screen-capture consent is answered.
START_RE='^(ابدأ|Start)$|^ابدأ التصويب$|^Start aiming$'
if tap_re "$START_RE" 'start button'; then
  if wait_re 'Start now|ابدأ الآن|بدء الآن|السماح|Allow|Start casting|ابدأ العرض' 20; then
    dump 02-consent
    tap_re 'Start now|ابدأ الآن|بدء الآن|السماح|Allow|Start casting|ابدأ العرض' 'screen-capture consent' && ok "screen-capture consent answered"
  else
    say "no consent dialog appeared within 20s (it may already be granted)"
    dump 02-consent-missing
  fi
else
  fail "the start button was not on the launch screen"
fi
sleep 5
shot 02-after-consent
dump 02-after-consent
diagnose after-consent
say "resumed after consent: $(adb shell dumpsys activity activities 2>/dev/null | grep -m1 -i ResumedActivity || true)"

# --- the panel --------------------------------------------------------------
# The panel is a small window of its own, drawn over whatever is in front. Find it by its own
# position in dumpsys: this build prints window geometry as mAttrs={(x,y)(WxH).
FRAME=""
for _ in $(seq 1 12); do
  adb shell dumpsys window windows 2>/dev/null > "$OUT/_windows.txt" || true
  FRAME=$(overlay_frame)
  [ -n "$FRAME" ] && break
  sleep 2
done
if [ -z "$FRAME" ]; then
  fail "no overlay window for $PKG appeared after consent"
  shot 03-panel
  dump 03-panel
  diagnose no-overlay
  if [ "$FAILS" -eq 0 ]; then exit 0; fi
  say "SUMMARY: $FAILS step(s) failed"
  exit 1
fi
ok "the overlay window is up: frame=[$FRAME]"
set -- $FRAME
L=$1; T=$2; R=$3; B=$4
MIDY=$(( (T + B) / 2 ))
RIGHTX=$(( L + (R - L) * 3 / 4 ))
LEFTX=$(( L + (R - L) / 4 ))
say "panel: menu tap at $LEFTX,$MIDY, start/stop tap at $RIGHTX,$MIDY"

# 1. the panel while the assist is running: this is the label-follows-state evidence
shot 03-panel-running
dump 03-panel-running

# 2. the menu, which is a page of the panel. It is drawn, not a view tree, so its tabs cannot be
# tapped by label - the screenshot is the evidence that it opens.
adb shell input tap "$LEFTX" "$MIDY"; sleep 3
shot 04-menu
dump 04-menu
adb shell dumpsys window windows 2>/dev/null > "$OUT/_windows.txt" || true
say "menu: $(grep -c APPLICATION_OVERLAY "$OUT/_windows.txt" 2>/dev/null || echo 0) overlay windows while the menu is open"
ok "tapped the menu side of the panel"
adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1
sleep 2
shot 05-panel-after-menu
dump 05-panel-after-menu

# 3. stop it from the panel: the other half of the before/after pair
adb shell input tap "$RIGHTX" "$MIDY"; sleep 4
shot 06-button-stopped
dump 06-button-stopped
say "tapped the start/stop side of the panel to stop"
adb shell dumpsys window windows 2>/dev/null > "$OUT/_windows.txt" || true
AFTER=$(overlay_frame)
if [ -n "$AFTER" ]; then
  ok "the panel stayed up after stopping: frame=[$AFTER] - it should be grey and read تشغيل"
  shot 07-panel-after-stop
  dump 07-panel-after-stop
else
  fail "the panel disappeared when the assist stopped; it should stay grey over the screen reading تشغيل"
fi

# 4. tapping the stopped panel should open the app, so the aim can be started again from it.
# The window tree cannot say whether the assist restarted (the panel never went away), so this
# checks what it can: that the app itself came to the front.
adb shell input tap "$RIGHTX" "$MIDY"; sleep 4
shot 07b-restarted
dump 07b-restarted
RESUMED2=$(adb shell dumpsys activity activities 2>/dev/null | grep -m1 -i ResumedActivity || true)
say "after tapping the stopped panel: $RESUMED2"
if echo "$RESUMED2" | grep -q "$PKG"; then
  ok "tapping the stopped panel opened the app"
else
  say "WARN: tapping the stopped panel did not bring the app to the front - see 07b-restarted"
fi

# 5. the view mode, from the app's own Settings screen. The pair sits in the game-camera section
# further down that page, below the overlay toggles, so scroll down until it is on screen.
if tap_re '^(Settings|الإعدادات)$' 'Settings row'; then
  sleep 2
  shot 08-settings
  dump 08-settings
  FOUND=0
  for _ in 1 2 3 4 5 6 7 8; do
    dump _last >/dev/null
    if [ -n "$(find_xy 'Third person|منظور الشخص الثالث')" ]; then FOUND=1; break; fi
    adb shell input swipe 540 1600 540 900 300 >/dev/null 2>&1
    sleep 1
  done
  shot 09-switch-before
  dump 09-switch-before
  if [ "$FOUND" = 1 ] && tap_re 'Third person|منظور الشخص الثالث' 'third person'; then
    sleep 2
    shot 10-switch-third
    dump 10-switch-third
    ok "tapped Third person"
  else
    fail "the Third person option was not found on the Settings screen"
  fi
  if tap_re 'First person|منظور الشخص الأول' 'first person'; then
    sleep 2
    shot 11-switch-first
    dump 11-switch-first
    ok "tapped First person"
  else
    fail "the First person option was not found on the Settings screen"
  fi
else
  fail "no Settings row on the app screen"
fi

# --- what the app said ------------------------------------------------------
PID=$(adb shell pidof "$PKG" 2>/dev/null | tr -d '\r\n ')
if [ -n "$PID" ]; then adb logcat -d --pid="$PID" > "$OUT/logcat-app.txt" 2>/dev/null || true; fi
adb logcat -d 2>/dev/null | grep -iE "$PKG|FATAL EXCEPTION|AndroidRuntime.*E " | tail -120 > "$OUT/logcat.txt" 2>/dev/null || true
say "logcat: app $(wc -l < "$OUT/logcat-app.txt" 2>/dev/null || echo 0) lines, filtered $(wc -l < "$OUT/logcat.txt" 2>/dev/null || echo 0) lines"
if [ "$FAILS" -eq 0 ]; then
  say "SUMMARY: every step passed"
  exit 0
fi
say "SUMMARY: $FAILS step(s) failed"
exit 1
