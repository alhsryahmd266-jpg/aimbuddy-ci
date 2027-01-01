#!/usr/bin/env bash
# Capture-1.9 diagnosis: a recorded session came back with frames and no label files.
# Two questions, in order: does a fresh install label a short session at all, and does the settings
# panel turn the record zone into the labelling switch.
set -uo pipefail
OUT="${UITEST_OUT:-/tmp/uitest}"; APK="${UITEST_APK:-$OUT/app.apk}"; PKG="com.aimbuddy.capture19"
FAILS=0
mkdir -p "$OUT"; LOG="$OUT/report.txt"; : > "$LOG"
say() { echo "$@" | tee -a "$LOG"; }
shot() { adb exec-out screencap -p > "$OUT/$1.png" 2>/dev/null; say "screenshot $1.png $(stat -c%s "$OUT/$1.png" 2>/dev/null || echo 0) bytes"; }
resumed() { adb shell dumpsys activity activities 2>/dev/null | grep -m1 "ResumedActivity" | sed 's/^ *//'; }
log_has() { adb shell logcat -d 2>/dev/null | grep -c "$1" | tr -d '\r'; }
zips() { adb shell "ls /sdcard/Download/*.zip 2>/dev/null | wc -l" | tr -d '\r'; }
ok() { say "PASS $1 - $2"; }
bad() { say "FAIL $1 - $2"; FAILS=$((FAILS+1)); }
tap_zone() { adb shell input tap "$1" "$2"; }
frames_written() {
  N=$(adb shell logcat -d -s FrameRecorder:V 2>/dev/null | grep -o "Stopped: [0-9]* frames" | tail -1 | grep -o "[0-9]*")
  [ -z "$N" ] && N=0
  echo "$N"
}
labels_on_device() { adb shell "ls /sdcard/Android/data/$PKG/files/captures/*/*.txt 2>/dev/null | wc -l" | tr -d '\r'; }
centres() {
  LINE=$(adb shell logcat -d -s MainActivity:I 2>/dev/null | grep "Button centres:" | tail -1 | tr -d '\r')
  say "button centres: ${LINE:-none}"
  eval "$(printf '%s' "$LINE" | python3 -c '
import re,sys
s=sys.stdin.read()
def pt(k,d):
    m=re.search(k+r"=(\d+),(\d+)", s)
    return (int(m.group(1)),int(m.group(2))) if m else d
p=pt("phone",(291,858)); r=pt("repo",(788,858)); c=pt("collect",(540,1727))
print("PHONE_X=%d PHONE_Y=%d REPO_X=%d REPO_Y=%d COLLECT_X=%d COLLECT_Y=%d"%(p[0],p[1],r[0],r[1],c[0],c[1]))
')"
}
open_app() {
  adb logcat -c >/dev/null 2>&1
  adb shell am start -W -S -n "$PKG/com.aimbuddy.capture.MainActivity" >/dev/null 2>&1
  for i in $(seq 1 15); do
    if adb shell logcat -d -s MainActivity:I 2>/dev/null | grep -q "Button centres:"; then break; fi
    sleep 2
  done
  sleep 2
  centres
}
geo() {
  LINE=$(adb shell logcat -d -s CaptureService:V 2>/dev/null | grep "Adding the button" | tail -1)
  say "button window: $LINE"
  eval "$(python3 - "$LINE" <<'PY2'
import re,sys
m=re.search(r"(\d+)x(\d+) at x=(\d+) y=(\d+)", sys.argv[1])
if not m:
    print("REC_X=0 REC_Y=0 SET_X=0 SET_Y=0 PANEL_X=0 PANEL_Y=0"); raise SystemExit
w,h,x,y=[int(v) for v in m.groups()]
glow=27.5; cl,ct=x+glow,y+glow; cw,ch=w-2*glow,h-2*glow
def pt(fx,fy): return int(cl+fx*cw), int(ct+fy*ch)
rx,ry=pt(0.35,0.28); sx,sy=pt(0.22,0.78); px,py=pt(0.50,0.31)
print(f"REC_X={rx} REC_Y={ry} SET_X={sx} SET_Y={sy} PANEL_X={px} PANEL_Y={py}")
PY2
)"
  say "zones: record $REC_X,$REC_Y settings $SET_X,$SET_Y panel $PANEL_X,$PANEL_Y"
}

adb start-server >/dev/null 2>&1 || true
adb install -r -g "$APK" 2>&1 | tail -1 | tee -a "$LOG"
adb shell pm clear "$PKG" >/dev/null 2>&1
adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1
adb shell appops set "$PKG" PROJECT_MEDIA allow >/dev/null 2>&1
adb shell am start -W -n "$PKG/com.aimbuddy.capture.MainActivity" >/dev/null 2>&1
sleep 10
shot 01-fresh-install
say "model lines: $(adb shell logcat -d 2>/dev/null | grep -E 'Label model ready|Model loaded|Model not loaded|Could not copy' | tr -d '\r' | tail -4)"
say "labelling state lines so far: $(adb shell logcat -d -s CaptureService:V 2>/dev/null | grep 'labelling is now' | tr -d '\r' | tail -2)"
adb shell input keyevent KEYCODE_HOME; sleep 3
adb shell am start -n com.android.chrome/com.google.android.apps.chrome.Main -d "https://picsum.photos/1080/2072" >/dev/null 2>&1
sleep 10
geo
shot 02-card-fresh

say "=== A: fresh install, nothing touched: a short session, collected at once"
adb logcat -c >/dev/null 2>&1 || true
tap_zone $REC_X $REC_Y; sleep 3; tap_zone $REC_X $REC_Y; sleep 3
say "capture lines: $(adb shell logcat -d -s FrameRecorder:V 2>/dev/null | grep -c 'Capturing')"
say "frames written: $(frames_written)"
say "labels on the phone right after the stop: $(labels_on_device)"
say "drain: $(adb shell logcat -d -s FrameRecorder:V 2>/dev/null | grep 'Drained:' | tail -1 | tr -d '\r')"
open_app
shot 03-app-before-collect
B=$(zips); tap_zone $PHONE_X $PHONE_Y; sleep 1; tap_zone $COLLECT_X $COLLECT_Y; sleep 12
A=$(zips); say "zips: $B -> $A"
if [ "$A" -gt "$B" ]; then
  ZP=$(adb shell "ls -t /sdcard/Download/*.zip | head -1" | tr -d '\r')
  adb pull "$ZP" "$OUT/session.zip" >/dev/null 2>&1
  python3 - "$OUT/session.zip" 2>&1 <<'PY' | tee -a "$LOG"
import sys,zipfile
z=zipfile.ZipFile(sys.argv[1]); n=z.namelist()
jpg=[x for x in n if x.endswith('.jpg')]; txt=[x for x in n if x.endswith('.txt') and not x.endswith('aimbuddy-classes.txt')]
print("ZIP CONTENTS: %d frames, %d label files, %d entries" % (len(jpg), len(txt), len(n)))
print("ZIP label names: %s" % (txt[:6],))
PY
fi
sleep 30
say "labels on the phone 30 s after the collect: $(labels_on_device)"
say "drain line now: $(adb shell logcat -d -s FrameRecorder:V 2>/dev/null | grep 'Drained:' | tail -1 | tr -d '\r')"
say "label lines now: $(adb shell logcat -d 2>/dev/null | grep -E 'Labeller|NativeDetector' | tr -d '\r' | tail -4)"

say "=== B: a longer session (20 s), stopped and collected at once: does the zip hold what the writer wrote?"
adb shell am force-stop $PKG; sleep 2
open_app >/dev/null 2>&1
adb shell input keyevent KEYCODE_HOME; sleep 3
adb shell am start -n com.android.chrome/com.google.android.apps.chrome.Main -d "https://picsum.photos/1080/2072" >/dev/null 2>&1
sleep 8
geo
adb logcat -c >/dev/null 2>&1 || true
tap_zone $REC_X $REC_Y; sleep 20; tap_zone $REC_X $REC_Y; sleep 4
STOPLINE=$(adb shell logcat -d -s FrameRecorder:V 2>/dev/null | grep 'Stopped:' | tail -1 | tr -d '\r')
DRAINLINE=$(adb shell logcat -d -s FrameRecorder:V 2>/dev/null | grep 'Drained:' | tail -1 | tr -d '\r')
say "stopped: ${STOPLINE:-none}"
say "drained: ${DRAINLINE:-none}"
say "labels on the phone after this stop: $(labels_on_device)"
FOLDER=$(adb shell "ls -d /sdcard/Android/data/$PKG/files/captures/*/ 2>/dev/null | tail -1" | tr -d '\r')
say "newest session folder: $FOLDER"
say "jpgs on disk in it: $(adb shell "ls $FOLDER*.jpg 2>/dev/null | wc -l" | tr -d '\r')"
say "txts on disk in it: $(adb shell "ls $FOLDER*.txt 2>/dev/null | wc -l" | tr -d '\r')"
open_app >/dev/null 2>&1
B2=$(zips); tap_zone $PHONE_X $PHONE_Y; sleep 1; tap_zone $COLLECT_X $COLLECT_Y; sleep 25
A2=$(zips); say "zips: $B2 -> $A2"
if [ "$A2" -gt "$B2" ]; then
  ZP2=$(adb shell "ls -t /sdcard/Download/*.zip | head -1" | tr -d '\r')
  adb pull "$ZP2" "$OUT/session2.zip" >/dev/null 2>&1
  python3 - "$OUT/session2.zip" 2>&1 <<'PY3' | tee -a "$LOG"
import sys,zipfile
z=zipfile.ZipFile(sys.argv[1]); n=z.namelist()
jpg=sorted(x for x in n if x.endswith('.jpg')); txt=[x for x in n if x.endswith('.txt') and not x.endswith('aimbuddy-classes.txt')]
print("ZIP2 CONTENTS: %d frames, %d label files" % (len(jpg), len(txt)))
print("ZIP2 first/last frame: %s ... %s" % (jpg[0] if jpg else '-', jpg[-1] if jpg else '-'))
PY3
fi

say "=== C: with the settings panel open, what does a tap on the record zone do?"
adb shell am force-stop $PKG; sleep 2
open_app >/dev/null 2>&1
adb shell input keyevent KEYCODE_HOME; sleep 3
adb shell am start -n com.android.chrome/com.google.android.apps.chrome.Main -d "https://picsum.photos/1080/2072" >/dev/null 2>&1
sleep 8
geo
adb logcat -c >/dev/null 2>&1 || true
tap_zone $SET_X $SET_Y; sleep 2; shot 04-panel-open
say "panel: $(adb shell logcat -d -s CaptureService:V 2>/dev/null | grep 'settings zone' | tail -1 | tr -d '\r')"
tap_zone $REC_X $REC_Y; sleep 3; shot 05-record-zone-while-open
LBL=$(adb shell logcat -d -s CaptureService:V 2>/dev/null | grep 'labelling is now' | tail -1 | tr -d '\r')
CAP=$(adb shell logcat -d -s FrameRecorder:V 2>/dev/null | grep -c 'Capturing')
say "after tapping the record zone with the panel open: labelling line: ${LBL:-none}; capture started: $CAP"
if [ -n "$LBL" ] && [ "$CAP" -eq 0 ]; then
  ok test_record_zone_is_hijacked_by_the_panel "the record zone toggled labelling instead of recording: $LBL"
else
  bad test_record_zone_is_hijacked_by_the_panel "labelling line: ${LBL:-none}, capture lines: $CAP"
fi

say "=== logs"
adb shell logcat -d 2>/dev/null | grep -E "CaptureService|FrameRecorder|Collect|Labeller|NativeDetector|MainActivity" | tail -40 | tee -a "$LOG"
say "SUMMARY: failures=$FAILS"
