#!/usr/bin/env bash
# The 640 model inside the recorder: show a real game frame on the screen, record it, and read the labels
# the app writes for those frames - the classes, the boxes, the confidences and the per-frame cost.
set -uo pipefail
OUT="${UITEST_OUT:-/tmp/uitest}"; APK="${UITEST_APK:-$OUT/app.apk}"; PKG="com.aimbuddy.capture19"
: "${GH_TOKEN:=}"; : "${UITEST_REPO:=alhsryahmd266-jpg/aimbuddy-ci}"; FAILS=0
mkdir -p "$OUT"; LOG="$OUT/report.txt"; : > "$LOG"
say() { echo "$@" | tee -a "$LOG"; }
shot() { adb exec-out screencap -p > "$OUT/$1.png" 2>/dev/null; say "screenshot $1.png $(stat -c%s "$OUT/$1.png" 2>/dev/null || echo 0) bytes"; }
log_has() { adb shell logcat -d 2>/dev/null | grep -c "$1" | tr -d '\r'; }
ok() { say "PASS $1 - $2"; }
bad() { say "FAIL $1 - $2"; FAILS=$((FAILS+1)); }
tap() { adb shell input tap "$1" "$2"; }
zones() {
  LINE=$(adb shell logcat -d -s OverlayButton:I 2>/dev/null | grep "bar on screen:" | tail -1 | tr -d '\r'); say "bar: ${LINE:-none}"
  eval "$(printf '%s' "$LINE" | python3 -c '
import re,sys
s=sys.stdin.read()
def pt(k):
    m=re.search(k+r" (-?\d+(?:\.\d+)?),(-?\d+(?:\.\d+)?)", s)
    return (int(float(m.group(1))),int(float(m.group(2)))) if m else (0,0)
r=pt("record"); v=pt("save"); e=pt("send"); c=pt("clear"); x=pt("close")
print("REC_X=%d REC_Y=%d SAVE_X=%d SAVE_Y=%d SEND_X=%d SEND_Y=%d"%(r[0],r[1],v[0],v[1],e[0],e[1]))
')"
  say "zones: record $REC_X,$REC_Y save $SAVE_X,$SAVE_Y send $SEND_X,$SEND_Y"
}
adb start-server >/dev/null 2>&1 || true
adb install -r -g "$APK" 2>&1 | tail -1 | tee -a "$LOG"
PKG=$(adb shell pm list packages 2>/dev/null | grep -o "com\.aimbuddy\.capture[0-9]*" | head -1 | tr -d '\r'); [ -z "$PKG" ] && PKG="com.aimbuddy.capture19"
say "package under test: $PKG"
adb shell pm clear "$PKG" >/dev/null 2>&1
adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1
adb shell appops set "$PKG" PROJECT_MEDIA allow >/dev/null 2>&1
adb shell am start -W -n "$PKG/com.aimbuddy.capture.MainActivity" >/dev/null 2>&1
sleep 10
shot 01-app-screen
adb shell input keyevent KEYCODE_HOME; sleep 3
# his own game frame, on the screen, so the model has something real to find
curl -sL -o /tmp/gameframe.jpg "https://github.com/$UITEST_REPO/releases/download/test-apks/test-frame.jpg"
adb push /tmp/gameframe.jpg /sdcard/Download/gameframe.jpg >/dev/null 2>&1
adb shell am start -a android.intent.action.VIEW -d "file:///sdcard/Download/gameframe.jpg" -t image/jpeg >/dev/null 2>&1
sleep 8
shot 02-game-frame-on-screen
say "screen: $(adb shell dumpsys activity activities 2>/dev/null | grep -m1 ResumedActivity | sed 's/^ *//')"
zones
say "=== record 6 s over that frame, then read the labels"
adb logcat -c >/dev/null 2>&1 || true
tap $REC_X $REC_Y; sleep 6; tap $REC_X $REC_Y; sleep 6
say "first-frame line: $(adb shell logcat -d -s Labeller:V 2>/dev/null | grep -m1 'First frame labelled' | tr -d '\r')"
say "average line: $(adb shell logcat -d -s Labeller:V 2>/dev/null | grep 'ms a frame on average' | tail -1 | tr -d '\r')"
say "model line: $(adb shell logcat -d -s NativeDetector:V MainActivity:I 2>/dev/null | grep -E 'Model loaded|Label model ready' | tail -2 | tr -d '\r')"
shot 03-recording-done
tap $SAVE_X $SAVE_Y; sleep 20
ZP=$(adb shell "ls -t /sdcard/Download/*.zip 2>/dev/null | head -1" | tr -d '\r')
say "zip: ${ZP:-none}"
if [ -n "$ZP" ]; then
  adb pull "$ZP" "$OUT/labels.zip" >/dev/null 2>&1
  python3 - "$OUT/labels.zip" <<'PY' | tee -a "$LOG"
import sys,zipfile,json
z=zipfile.ZipFile(sys.argv[1]); n=z.namelist()
txt=[x for x in n if x.endswith('.txt') and 'classes' not in x]
js=[x for x in n if x.endswith('.json')]
print("LABELS: %d label files, %d sidecars, classes file: %r" % (len(txt), len(js), z.read('aimbuddy-classes.txt').decode().strip() if 'aimbuddy-classes.txt' in n else None))
withboxes=0; total=0; classes=set(); conf=[]
for t in sorted(txt):
    body=z.read(t).decode().strip()
    lines=[l for l in body.splitlines() if l.strip()]
    total+=1
    if lines:
        withboxes+=1
        for l in lines:
            parts=l.split()
            if len(parts)==5:
                classes.add(parts[0]); conf.append(l)
print("frames with boxes: %d of %d; classes seen: %s" % (withboxes, total, sorted(classes)))
for l in conf[:8]: print("  box:", l)
for j in sorted(js)[:1]:
    print("sidecar example:", z.read(j).decode()[:300])
PY
fi
say "SUMMARY: failures=$FAILS"
