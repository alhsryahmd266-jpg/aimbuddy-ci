#!/usr/bin/env bash
# Photo check with the system screen-capture consent handled properly.
set -uo pipefail
OUT="${UITEST_OUT:-/tmp/uitest}"; APK="${UITEST_APK:-$OUT/app.apk}"
mkdir -p "$OUT"; LOG="$OUT/report.txt"; : > "$LOG"
say() { echo "$@" | tee -a "$LOG"; }
shot() { adb exec-out screencap -p > "$OUT/$1.png" 2>/dev/null; say "screenshot $1.png $(stat -c%s "$OUT/$1.png" 2>/dev/null || echo 0) bytes"; }
tap() { adb shell input tap "$1" "$2"; }
consent() {
  # press the system "Start now" button of the MediaProjection dialog, whatever it is called
  adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1
  adb pull /sdcard/ui.xml /tmp/ui.xml >/dev/null 2>&1
  python3 - <<'PY'
import re,sys
try: x=open('/tmp/ui.xml').read()
except Exception: print(""); sys.exit()
best=None
for m in re.finditer(r'text="([^"]*)"[^>]*bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', x):
    t=m.group(1).lower()
    if 'start' in t or 'ابدأ' in t:
        x1,y1,x2,y2=map(int,m.groups()[1:]); best=((x1+x2)//2,(y1+y2)//2); break
print("%d %d" % best if best else "")
PY
}
adb start-server >/dev/null 2>&1 || true
adb install -r -g "$APK" 2>&1 | tail -1 | tee -a "$LOG"
PKG=$(adb shell pm list packages 2>/dev/null | grep -o "com\.aimbuddy\.capture[0-9]*" | head -1 | tr -d '\r'); [ -z "$PKG" ] && PKG="com.aimbuddy.capture110"
say "package under test: $PKG"
adb shell pm clear "$PKG" >/dev/null 2>&1
adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1
adb shell am start -W -n "$PKG/com.aimbuddy.capture.MainActivity" >/dev/null 2>&1
sleep 12
adb shell input keyevent KEYCODE_HOME; sleep 3
curl -sL -o /tmp/person.jpg "https://picsum.photos/id/1005/1080/1600"
adb push /tmp/person.jpg /sdcard/Pictures/person.jpg >/dev/null 2>&1
adb shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Pictures/person.jpg >/dev/null 2>&1
adb shell am start -a android.intent.action.VIEW -t image/jpeg -d file:///sdcard/Pictures/person.jpg >/dev/null 2>&1
sleep 12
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
tap $REC_X $REC_Y; sleep 4
C=$(consent); say "consent button: ${C:-none}"
[ -n "$C" ] && { tap $C; say "pressed consent"; }
sleep 3; shot 02-recording
# keep the display changing for the whole 30 s, so the rate is measured on a live screen
for i in 1 2 3 4 5 6 7 8 9 10; do adb shell input swipe 540 1500 540 700 300; sleep 1; adb shell input swipe 540 700 540 1500 300; sleep 2; done
tap $REC_X $REC_Y; sleep 4
say "rate line: $(adb shell logcat -d -s FrameRecorder:I 2>/dev/null | grep 'a second over' | tail -1 | tr -d '\r')"
say "start line: $(adb shell logcat -d -s FrameRecorder:I 2>/dev/null | grep 'at most' | tail -1 | tr -d '\r')"
say "labelled: $(adb shell logcat -d -s Labeller:V 2>/dev/null | grep -c 'First frame labelled' | tr -d '\r') first-frame line(s)"
adb logcat -d -s Labeller:V CaptureService:I MainActivity:I 2>/dev/null | grep -iE "labelled|Model ready|Stop|saved" | tail -6 | tee -a "$LOG"
sleep 6; tap $SAVE_X $SAVE_Y; sleep 25
ZP=$(adb shell "ls -t /sdcard/Download/*.zip 2>/dev/null | head -1" | tr -d '\r')
say "zip: ${ZP:-none}"
if [ -n "$ZP" ]; then
  adb pull "$ZP" "$OUT/photo.zip" >/dev/null 2>&1
  python3 - "$OUT/photo.zip" <<'PY' | tee -a "$LOG"
import sys,zipfile
z=zipfile.ZipFile(sys.argv[1]); n=z.namelist()
txt=sorted(x for x in n if x.endswith('.txt') and 'classes' not in x)
jpg=[x for x in n if x.endswith('.jpg')]
withboxes=0; classes=set(); ex=[]
for t in txt:
    lines=[l for l in z.read(t).decode().splitlines() if l.strip()]
    if lines:
        withboxes+=1
        for l in lines:
            p=l.split()
            if len(p)==5: classes.add(p[0]); ex.append(l)
print("PHOTO: %d frames, %d label files, %d with boxes, classes %s" % (len(jpg), len(txt), withboxes, sorted(classes)))
for e in ex[:5]: print("  box:", e)
js=sorted(x for x in n if x.endswith('.json'))
if js: print("sidecar:", z.read(js[0]).decode()[:250])
PY
fi
say "SUMMARY done"
