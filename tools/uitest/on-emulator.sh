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

# --- the panel --------------------------------------------------------------
PANEL_RE='قائمة AimBuddy|AimBuddy menu|قائمة|Menu'
if wait_re 'قائمة AimBuddy|AimBuddy menu|إيقاف|Stop' 25; then
  ok "the overlay is drawing"
else
  fail "the overlay never appeared after consent"
fi
shot 03-panel-before
if tap_re "$PANEL_RE" 'overlay panel button'; then
  sleep 2
  shot 03-panel
  dump 03-panel
  ok "the panel opened"
else
  fail "the panel button was not on screen"
  shot 03-panel
fi

# --- start / stop -----------------------------------------------------------
if tap_re '^(إيقاف|Stop)$' 'stop button'; then
  sleep 3
  shot 04-button-stopped
  dump 04-button-stopped
  ok "the stop button answered"
else
  fail "no stop button in the panel"
  shot 04-button-stopped
fi
if tap_re '^(ابدأ|Start)$' 'start button'; then
  sleep 3
  shot 05-button-started
  dump 05-button-started
  ok "the start button answered"
else
  fail "no start button in the panel"
  shot 05-button-started
fi

# --- view mode --------------------------------------------------------------
if tap_re '^(الإعدادات|Settings)$' 'settings row'; then
  sleep 2
  for _ in 1 2 3 4; do
    dump _last >/dev/null
    [ -n "$(find_xy 'المنظور|View mode|منظور الشخص')" ] && break
    adb shell input swipe 540 1800 540 900 300 >/dev/null 2>&1
    sleep 1
  done
  shot 06-switch-before
  dump 06-switch-before
  if tap_re 'المنظور|View mode|منظور الشخص الأول|منظور الشخص الثالث|First person|Third person' 'view-mode switch'; then
    sleep 2
    shot 07-switch-after
    dump 07-switch-after
    ok "the view-mode switch answered"
  else
    fail "the view-mode switch was not on the settings screen"
    shot 07-switch-after
  fi
  # --- readout --------------------------------------------------------------
  for _ in 1 2 3 4; do
    dump _last >/dev/null
    [ -n "$(find_xy 'قراءة الأداء|Performance')" ] && break
    adb shell input swipe 540 1800 540 900 300 >/dev/null 2>&1
    sleep 1
  done
  if [ -n "$(find_xy 'قراءة الأداء|Performance')" ]; then
    tap_re 'قراءة الأداء|Performance' 'performance readout' && ok "the readout is on the settings screen"
  else
    fail "the performance readout was not on the settings screen"
  fi
  shot 08-readout
  dump 08-readout
else
  fail "no Settings row in the panel"
  shot 06-switch-before
fi

# --- what the app said ------------------------------------------------------
adb logcat -d 2>/dev/null | grep -iE 'aimbuddy|AndroidRuntime|FATAL' | tail -80 > "$OUT/logcat.txt" 2>/dev/null || true
say "logcat lines kept: $(wc -l < "$OUT/logcat.txt" 2>/dev/null || echo 0)"
if [ "$FAILS" -eq 0 ]; then
  say "SUMMARY: every step passed"
  exit 0
fi
say "SUMMARY: $FAILS step(s) failed"
exit 1
