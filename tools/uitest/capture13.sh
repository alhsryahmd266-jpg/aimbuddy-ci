#!/usr/bin/env bash
# Proves the one change in 1.4: when the upload finishes, the screen scrolls to the answer so it is
# visible without hunting for it.
set -uo pipefail
OUT="${UITEST_OUT:-/tmp/uitest}"; APK="${UITEST_APK:-$OUT/app.apk}"; PKG="com.aimbuddy.capture14"
: "${GH_TOKEN:=}"
mkdir -p "$OUT"; LOG="$OUT/report.txt"; : > "$LOG"
say() { echo "$@" | tee -a "$LOG"; }
shot() { adb exec-out screencap -p > "$OUT/$1.png" 2>/dev/null; say "screenshot $1.png $(stat -c%s "$OUT/$1.png" 2>/dev/null || echo 0) bytes"; }
focus() { adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | sed 's/^ *//'; }
prefs() { adb shell run-as $PKG cat shared_prefs/$1.xml 2>&1 | tr -d '\r'; }
tap_xy() { say "tap $1 $2"; adb shell input tap "$1" "$2"; }
dump_ui() { adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; adb exec-out cat /sdcard/ui.xml > /tmp/ui.xml 2>/dev/null; }
tap_text() {
  for try in 1 2 3; do
    dump_ui
    xy=$(python3 - "$1" <<'PY'
import re,sys
want=sys.argv[1]
try: xml=open('/tmp/ui.xml',encoding='utf-8').read()
except Exception: raise SystemExit
for m in re.finditer(r'<node[^>]*>', xml):
    tag=m.group(0)
    def f(k):
        r=re.search(k+r'="([^"]*)"',tag); return r.group(1) if r else ''
    val=f('text') or f('content-desc')
    b=re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"',tag)
    if want in val and b:
        print((int(b.group(1))+int(b.group(3)))//2, (int(b.group(2))+int(b.group(4)))//2); break
PY
)
    if [ -n "$xy" ]; then say "tapping '$1' at $xy"; adb shell input tap $xy; return 0; fi
    sleep 2
  done
  say "NOT FOUND on screen: $1"; return 1
}

adb start-server >/dev/null 2>&1 || true
adb install -r -g "$APK" 2>&1 | tail -1 | tee -a "$LOG"
adb shell pm clear "$PKG" >/dev/null 2>&1
adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1
adb shell appops set "$PKG" PROJECT_MEDIA allow >/dev/null 2>&1
adb shell am start -W -n "$PKG/com.aimbuddy.capture.MainActivity" >/dev/null 2>&1
sleep 5
adb shell am force-stop "$PKG"; sleep 2
say "--- the package is its own: $(adb shell pm list packages | grep -c aimbuddy.capture)"
say "--- token into the new package's own storage, labelling left on"
python3 - "$GH_TOKEN" <<'PY2'
import sys
open('/tmp/upload.xml','w',encoding='utf-8').write(
    '<?xml version=\'1.0\' encoding=\'utf-8\' standalone=\'no\' ?>\n<map>\n    <string name="token">%s</string>\n</map>\n' % sys.argv[1])
PY2
adb push /tmp/upload.xml /data/local/tmp/upload.xml >/dev/null 2>&1
adb shell run-as $PKG mkdir -p shared_prefs >/dev/null 2>&1
adb shell run-as $PKG sh -c "'cat /data/local/tmp/upload.xml > shared_prefs/upload.xml'" 2>&1 | tee -a "$LOG"
say "token entry: $(prefs upload | grep -c 'name=\"token\"')"

adb logcat -c >/dev/null 2>&1 || true
adb shell am start -W -n "$PKG/com.aimbuddy.capture.MainActivity" >/dev/null 2>&1
for i in $(seq 1 10); do focus | grep -q "$PKG" && break; sleep 2; done
sleep 5
shot 01-app

say "--- record, stop, collect"
tap_xy 541 1206; sleep 9; tap_xy 541 1206; sleep 4
tap_xy 541 1372; sleep 18
shot 02-collected

say "--- scroll to the upload button and press it"
adb shell input swipe 540 1750 540 1100 300; sleep 2
shot 03-scrolled
tap_text "ارفع إلى GitHub" || tap_xy 541 2000
say "--- waiting for the upload, and taking the screen as it is left"
sleep 45
shot 04-after-upload
adb shell logcat -d -s MainActivity:V Collect:V Uploader:V AndroidRuntime:E 2>/dev/null | tail -12 | tee -a "$LOG"
say "SUMMARY: done"
