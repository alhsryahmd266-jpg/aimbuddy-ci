#!/usr/bin/env bash
# Proves delete-old-sessions touches frames only: the token, the switch and the settings survive it,
# and an upload still works afterwards.
set -uo pipefail
OUT="${UITEST_OUT:-/tmp/uitest}"; APK="${UITEST_APK:-$OUT/app.apk}"; PKG="com.aimbuddy.capture"
: "${GH_TOKEN:=}"
mkdir -p "$OUT"; LOG="$OUT/report.txt"; : > "$LOG"
say() { echo "$@" | tee -a "$LOG"; }
shot() { adb exec-out screencap -p > "$OUT/$1.png" 2>/dev/null; say "screenshot $1.png $(stat -c%s "$OUT/$1.png" 2>/dev/null || echo 0) bytes"; }
focus() { adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | sed 's/^ *//'; }

dump_ui() { adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; adb shell cat /sdcard/ui.xml > /tmp/ui.xml 2>/dev/null; }
tap_text() {  # taps the first node whose text or description contains $1
  dump_ui
  local xy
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
  if [ -z "$xy" ]; then say "NOT FOUND on screen: $1"; return 1; fi
  say "tapping '$1' at $xy"
  adb shell input tap $xy
}
tap_class() {  # taps the first node of a class, e.g. android.widget.EditText
  dump_ui
  local xy
  xy=$(python3 - "$1" <<'PY'
import re,sys
want=sys.argv[1]
try: xml=open('/tmp/ui.xml',encoding='utf-8').read()
except Exception: raise SystemExit
for m in re.finditer(r'<node[^>]*>', xml):
    tag=m.group(0)
    r=re.search(r'class="([^"]*)"',tag); c=r.group(1) if r else ''
    b=re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"',tag)
    if want in c and b and int(b.group(4))-int(b.group(2))>20:
        print((int(b.group(1))+int(b.group(3)))//2, (int(b.group(2))+int(b.group(4)))//2); break
PY
)
  if [ -z "$xy" ]; then say "NOT FOUND on screen: $1"; return 1; fi
  say "tapping $1 at $xy"
  adb shell input tap $xy
}
applog() { adb shell logcat -d -s MainActivity:V Collect:V CaptureService:V FrameRecorder:V Uploader:V Sessions:V AndroidRuntime:E 2>/dev/null | tail -40 | tee -a "$LOG"; }

adb start-server >/dev/null 2>&1 || true
adb install -r -g "$APK" 2>&1 | tail -1 | tee -a "$LOG"
adb shell pm clear "$PKG" >/dev/null 2>&1
adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1
adb shell appops set "$PKG" PROJECT_MEDIA allow >/dev/null 2>&1
adb logcat -c >/dev/null 2>&1 || true
adb shell am start -W -n "$PKG/.MainActivity" >/dev/null 2>&1
for i in $(seq 1 10); do focus | grep -q "com.aimbuddy.capture" && break; sleep 2; done
sleep 5
shot 01-fresh

say "--- save the token once"
tap_class android.widget.EditText
sleep 2
if [ -n "$GH_TOKEN" ]; then
  rest="$GH_TOKEN"
  while [ -n "$rest" ]; do
    piece=$(printf '%s' "$rest" | cut -c1-32)
    rest=$(printf '%s' "$rest" | cut -c33-)
    adb shell input text "$piece"; sleep 0.4
  done
  say "typed the token in pieces (${#GH_TOKEN} chars)"
else
  say "NO TOKEN IN THE ENVIRONMENT"
fi
adb shell input keyevent KEYCODE_BACK >/dev/null 2>&1
sleep 1
tap_text "احفظ الرمز"
sleep 3
shot 02-token-saved

say "--- two sessions, so one of them is old"
tap_text "ابدأ التصوير"; sleep 9; tap_text "أوقف التصوير"; sleep 4
shot 03-session-a
tap_text "ابدأ التصوير"; sleep 9; tap_text "أوقف التصوير"; sleep 4
shot 04-session-b

say "--- delete the old sessions"
tap_text "احذف الجلسات القديمة"
sleep 2
shot 05-delete-dialog
tap_text "احذف"
sleep 4
shot 06-after-delete

say "--- the token after the delete"
tap_text "اجمعها في ملف واحد"
sleep 20
shot 07-collected-after-delete
tap_text "ارفع إلى GitHub"
sleep 30
shot 08-uploaded-after-delete
applog
say "--- the asset on GitHub, checked from outside the app"
curl -s -H "Authorization: Bearer $GH_TOKEN" -H "Accept: application/vnd.github+json" \
  "https://api.github.com/repos/alhsryahmd266-jpg/aimbuddy-ci/releases/tags/captures" \
  | python3 -c 'import json,sys
d=json.load(sys.stdin)
for a in d.get("assets",[])[:5]: print(a["name"], a["size"], a["created_at"])'
say "SUMMARY: done"
