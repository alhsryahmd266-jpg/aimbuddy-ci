#!/usr/bin/env bash
# Does the 640 model actually find a person on this emulator? Show a portrait, record it, read the labels.
set -uo pipefail
OUT="${UITEST_OUT:-/tmp/uitest}"; APK="${UITEST_APK:-$OUT/app.apk}"; PKG="com.aimbuddy.capture19"
FAILS=0
mkdir -p "$OUT"; LOG="$OUT/report.txt"; : > "$LOG"
say() { echo "$@" | tee -a "$LOG"; }
shot() { adb exec-out screencap -p > "$OUT/$1.png" 2>/dev/null; say "screenshot $1.png $(stat -c%s "$OUT/$1.png" 2>/dev/null || echo 0) bytes"; }
tap() { adb shell input tap "$1" "$2"; }
adb start-server >/dev/null 2>&1 || true
adb install -r -g "$APK" 2>&1 | tail -1 | tee -a "$LOG"
PKG=$(adb shell pm list packages 2>/dev/null | grep -o "com\.aimbuddy\.capture[0-9]*" | head -1 | tr -d '\r'); [ -z "$PKG" ] && PKG="com.aimbuddy.capture19"
say "package under test: $PKG"
adb shell pm clear "$PKG" >/dev/null 2>&1
adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1
adb shell appops set "$PKG" PROJECT_MEDIA allow >/dev/null 2>&1
adb shell am start -W -n "$PKG/com.aimbuddy.capture.MainActivity" >/dev/null 2>&1
sleep 10
adb shell input keyevent KEYCODE_HOME; sleep 3
curl -sL -o /tmp/person.jpg "https://picsum.photos/id/1005/1080/1600"
say "portrait download: $(stat -c%s /tmp/person.jpg 2>/dev/null || echo 0) bytes"
adb push /tmp/person.jpg /sdcard/Pictures/person.jpg >/dev/null 2>&1
adb shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Pictures/person.jpg >/dev/null 2>&1
adb shell am start -a android.intent.action.VIEW -t image/jpeg -d file:///sdcard/Pictures/person.jpg >/dev/null 2>&1
sleep 16
shot 01-portrait-on-screen
say "screen: $(adb shell dumpsys activity activities 2>/dev/null | grep -m1 ResumedActivity | sed 's/^ *//')"
LINE=$(adb shell logcat -d -s OverlayButton:I 2>/dev/null | grep "bar on screen:" | tail -1 | tr -d '\r'); say "bar: ${LINE:-none}"
eval "$(printf '%s' "$LINE" | python3 -c '
import re,sys
s=sys.stdin.read()
def pt(k):
    m=re.search(k+r" (-?\d+(?:\.\d+)?),(-?\d+(?:\.\d+)?)", s)
    return (int(float(m.group(1))),int(float(m.group(2)))) if m else (0,0)
r=pt("record"); v=pt("save")
print("REC_X=%d REC_Y=%d SAVE_X=%d SAVE_Y=%d"%(r[0],r[1],v[0],v[1]))
')"
adb logcat -c >/dev/null 2>&1 || true
tap $REC_X $REC_Y; sleep 6; tap $REC_X $REC_Y; sleep 6
say "first-frame line: $(adb shell logcat -d -s Labeller:V 2>/dev/null | grep -m1 'First frame labelled' | tr -d '\r')"
say "average line: $(adb shell logcat -d -s Labeller:V 2>/dev/null | grep 'ms a frame on average' | tail -1 | tr -d '\r')"
say "model line: $(adb shell logcat -d 2>/dev/null | grep -E 'Model loaded|Model not loaded|Label model ready' | tail -2 | tr -d '\r')"
shot 02-after-recording
tap $SAVE_X $SAVE_Y; sleep 20
ZP=$(adb shell "ls -t /sdcard/Download/*.zip 2>/dev/null | head -1" | tr -d '\r')
say "zip: ${ZP:-none}"
if [ -n "$ZP" ]; then
  adb pull "$ZP" "$OUT/portrait.zip" >/dev/null 2>&1
  python3 - "$OUT/portrait.zip" <<'PY' | tee -a "$LOG"
import sys,zipfile
z=zipfile.ZipFile(sys.argv[1]); n=z.namelist()
txt=sorted(x for x in n if x.endswith('.txt') and 'classes' not in x)
withboxes=0; classes=set(); examples=[]
for t in txt:
    lines=[l for l in z.read(t).decode().splitlines() if l.strip()]
    if lines:
        withboxes+=1
        for l in lines:
            p=l.split()
            if len(p)==5: classes.add(p[0]); examples.append(l)
print("PHOTO: %d frames, %d with boxes, classes seen %s" % (len(txt), withboxes, sorted(classes)))
for e in examples[:6]: print("  box:", e)
js=sorted(x for x in n if x.endswith('.json'))
if js: print("sidecar:", z.read(js[0]).decode()[:300])
PY
fi
say "SUMMARY: failures=$FAILS"
