#!/usr/bin/env bash
# Proves the delete-old-sessions button removes frames and label files only: the token, the switch and
# the settings are still there afterwards, and an upload still works.
set -uo pipefail
OUT="${UITEST_OUT:-/tmp/uitest}"; APK="${UITEST_APK:-$OUT/app.apk}"; PKG="com.aimbuddy.capture"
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
adb shell am start -W -n "$PKG/.MainActivity" >/dev/null 2>&1
sleep 5
adb shell am force-stop "$PKG"; sleep 2

say "--- put the token in the app's own private storage, the way the field does, and switch labelling off"
python3 - "$GH_TOKEN" <<'PY2'
import sys
token = sys.argv[1]
open('/tmp/upload.xml','w',encoding='utf-8').write(
    '<?xml version=\'1.0\' encoding=\'utf-8\' standalone=\'no\' ?>\n<map>\n    <string name="token">%s</string>\n</map>\n' % token)
open('/tmp/label.xml','w',encoding='utf-8').write(
    '<?xml version=\'1.0\' encoding=\'utf-8\' standalone=\'no\' ?>\n<map>\n    <boolean name="on" value="false" />\n</map>\n')
PY2
adb push /tmp/upload.xml /data/local/tmp/upload.xml >/dev/null 2>&1
adb push /tmp/label.xml /data/local/tmp/label.xml >/dev/null 2>&1
adb shell run-as $PKG mkdir -p shared_prefs >/dev/null 2>&1
adb shell run-as $PKG sh -c "'cat /data/local/tmp/upload.xml > shared_prefs/upload.xml'" 2>&1 | tee -a "$LOG"
adb shell run-as $PKG sh -c "'cat /data/local/tmp/label.xml > shared_prefs/label.xml'" 2>&1 | tee -a "$LOG"
say "token entry before: $(prefs upload | grep -c 'name=\"token\"')"
say "switch pref before: $(prefs label | tr -d '\n')"

adb logcat -c >/dev/null 2>&1 || true
adb shell am start -W -n "$PKG/.MainActivity" >/dev/null 2>&1
for i in $(seq 1 10); do focus | grep -q "com.aimbuddy.capture" && break; sleep 2; done
sleep 5
shot 01-token-and-switch-off

say "--- two sessions"
tap_xy 541 1206; sleep 9; tap_xy 541 1206; sleep 4
shot 02-session-a
tap_xy 541 1206; sleep 9; tap_xy 541 1206; sleep 4
shot 03-session-b

say "--- delete the old sessions"
tap_xy 541 1704; sleep 2
shot 04-delete-dialog
dump_ui; say "dialog xml: $(head -c 600 /tmp/ui.xml)"
tap_text "احذف"
sleep 4
shot 05-after-delete

say "--- what survived the delete"
say "token entry after delete: $(prefs upload | grep -c 'name=\"token\"')"
say "token still complete: $(prefs upload | grep -c "$GH_TOKEN")"
say "switch pref after: $(prefs label | tr -d '\n')"
say "sessions left on disk: $(adb shell run-as $PKG ls files/../ 2>/dev/null | tr -d '\r' | tr '\n' ' ')"
say "captures left: $(adb shell run-as $PKG ls files/captures 2>/dev/null | tr -d '\r' | tr '\n' ' ')"

say "--- collect and upload after the delete"
tap_xy 541 1372; sleep 18
shot 06-collected-after-delete
say "--- scroll down to the upload button, then press it"
adb shell input swipe 540 1750 540 1150 300
sleep 2
shot 06b-scrolled
tap_text "ارفع إلى GitHub" || tap_xy 541 2000
sleep 40
shot 07-uploaded-after-delete
adb shell logcat -d -s MainActivity:V Collect:V Uploader:V CaptureService:V FrameRecorder:V AndroidRuntime:E 2>/dev/null | tail -25 | tee -a "$LOG"
say "--- the release on GitHub, checked from outside the app"
curl -s -H "Authorization: Bearer $GH_TOKEN" -H "Accept: application/vnd.github+json" \
  "https://api.github.com/repos/alhsryahmd266-jpg/aimbuddy-ci/releases/tags/captures" \
  | python3 -c 'import json,sys
d=json.load(sys.stdin)
for a in d.get("assets",[])[:4]: print(a["name"], a["size"], a["created_at"])'
say "SUMMARY: done"
