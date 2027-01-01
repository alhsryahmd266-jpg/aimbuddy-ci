#!/usr/bin/env bash
set -uo pipefail
OUT="${UITEST_OUT:-/tmp/uitest}"; APK="${UITEST_APK:-$OUT/app.apk}"
mkdir -p "$OUT"; LOG="$OUT/report.txt"; : > "$LOG"
say() { echo "$@" | tee -a "$LOG"; }
tap() { adb shell input tap "$1" "$2"; }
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
r=pt("record"); print("REC_X=%d REC_Y=%d"%(r[0],r[1]))
')"
adb logcat -c >/dev/null 2>&1 || true
tap $REC_X $REC_Y; sleep 4
adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; adb pull /sdcard/ui.xml /tmp/ui.xml >/dev/null 2>&1
C=$(python3 - <<'PY'
import re
try: x=open('/tmp/ui.xml').read()
except Exception: print(""); raise SystemExit
for m in re.finditer(r'text="([^"]*)"[^>]*bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', x):
    t=m.group(1).lower()
    if 'start' in t:
        x1,y1,x2,y2=map(int,m.groups()[1:]); print((x1+x2)//2,(y1+y2)//2); break
PY
)
[ -n "$C" ] && { tap $C; say "pressed consent $C"; }
sleep 4; sleep 8
tap $REC_X $REC_Y; sleep 12
say "--- pulling the app's own 640 input and the frame it came from ---"
adb shell run-as "$PKG" cat files/models/r-neg/dbg-input.ppm > "$OUT/app-input.ppm" 2>/dev/null; say "app input ppm: $(stat -c%s "$OUT/app-input.ppm" 2>/dev/null || echo 0) bytes"
adb shell run-as "$PKG" ls -l files/models/r-neg 2>&1 | tail -5 | tee -a "$LOG"
SESS=$(adb shell run-as "$PKG" ls files/captures 2>/dev/null | tr -d '\r' | sort | tail -1); say "session: ${SESS:-none}"
if [ -n "$SESS" ]; then adb shell run-as "$PKG" cat "files/captures/$SESS/frame-000001.jpg" > "$OUT/app-frame.jpg" 2>/dev/null; say "frame jpg: $(stat -c%s "$OUT/app-frame.jpg" 2>/dev/null || echo 0) bytes"; fi
adb shell run-as "$PKG" ls files/captures 2>&1 | tail -3 | tee -a "$LOG"
say "--- on-device model files ---"
adb shell run-as "$PKG" cat files/models/r-neg/R-neg.bin | md5sum | tee -a "$LOG"
adb shell run-as "$PKG" cat files/models/r-neg/R-neg.param | md5sum | tee -a "$LOG"
adb shell run-as "$PKG" cat files/models/r-neg/dbg-input.ppm.out > "$OUT/app-out.bin" 2>/dev/null; say "app out dump: $(stat -c%s "$OUT/app-out.bin" 2>/dev/null || echo 0) bytes"
say "--- labeler / detector log ---"
adb logcat -d 2>/dev/null | grep -iE "labeler|nativedetector" | tail -20 | tee -a "$LOG"
say "--- end ---"
say "SUMMARY done"
