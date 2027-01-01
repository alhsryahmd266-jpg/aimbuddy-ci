#!/usr/bin/env bash
# Capture-1.10: every control on the new bar and on the app screen, each one exercised for real.
# تسجيل starts and stops and lights its dot; تجميع الصور في ملف gathers every session into one zip;
# إرسال uploads it and the file is read back from outside the app; مسح asks then wipes; إغلاق closes
# the bar (stopping a recording first); the drag handle moves it.
set -uo pipefail
OUT="${UITEST_OUT:-/tmp/uitest}"; APK="${UITEST_APK:-$OUT/app.apk}"; PKG="com.aimbuddy.capture19"
: "${GH_TOKEN:=}"; : "${UITEST_REPO:=alhsryahmd266-jpg/aimbuddy-ci}"; FAILS=0
mkdir -p "$OUT"; LOG="$OUT/report.txt"; : > "$LOG"
say() { echo "$@" | tee -a "$LOG"; }
shot() { adb exec-out screencap -p > "$OUT/$1.png" 2>/dev/null; say "screenshot $1.png $(stat -c%s "$OUT/$1.png" 2>/dev/null || echo 0) bytes"; }
resumed() { adb shell dumpsys activity activities 2>/dev/null | grep -m1 "ResumedActivity" | sed 's/^ *//'; }
log_has() { adb shell logcat -d 2>/dev/null | grep -c "$1" | tr -d '\r'; }
zips() { adb shell "ls /sdcard/Download/*.zip 2>/dev/null | wc -l" | tr -d '\r'; }
sessions_on_disk() { adb shell "ls -d /storage/emulated/0/Android/data/$PKG/files/captures/*/ 2>/dev/null | wc -l" | tr -d '\r'; }
ok() { say "PASS $1 - $2"; }
bad() { say "FAIL $1 - $2"; FAILS=$((FAILS+1)); }
tap() { adb shell input tap "$1" "$2"; }
frames_written() {
  N=$(adb shell logcat -d -s FrameRecorder:V 2>/dev/null | grep -o "Stopped: [0-9]* frames" | tail -1 | grep -o "[0-9]*"); [ -z "$N" ] && N=0; echo "$N"; }
centres() {
  LINE=$(adb shell logcat -d -s MainActivity:I 2>/dev/null | grep "Button centres:" | tail -1 | tr -d '\r'); say "button centres: ${LINE:-none}"
  eval "$(printf '%s' "$LINE" | python3 -c '
import re,sys
s=sys.stdin.read()
def pt(k,d):
    m=re.search(k+r"=(\d+),(\d+)", s); return (int(m.group(1)),int(m.group(2))) if m else d
p=pt("phone",(291,858)); c=pt("collect",(540,1727)); d=pt("delete",(540,1900)); l=pt("labelling",(540,819))
print("PHONE_X=%d PHONE_Y=%d COLLECT_X=%d COLLECT_Y=%d DEL_X=%d DEL_Y=%d LAB_X=%d LAB_Y=%d"%(p[0],p[1],c[0],c[1],d[0],d[1],l[0],l[1]))
')"
}
open_app() {
  adb logcat -c >/dev/null 2>&1; adb shell am start -W -S -n "$PKG/com.aimbuddy.capture.MainActivity" >/dev/null 2>&1
  for i in $(seq 1 15); do adb shell logcat -d -s MainActivity:I 2>/dev/null | grep -q "Button centres:" && break; sleep 2; done
  sleep 2; centres; }
zones() {
  LINE=$(adb shell logcat -d -s OverlayButton:I 2>/dev/null | grep "bar on screen:" | tail -1 | tr -d '\r'); say "bar: ${LINE:-none}"
  eval "$(printf '%s' "$LINE" | python3 -c '
import re,sys
s=sys.stdin.read()
def pt(k):
    m=re.search(k+r" (-?\d+(?:\.\d+)?),(-?\d+(?:\.\d+)?)", s)
    return (int(float(m.group(1))),int(float(m.group(2)))) if m else (0,0)
r=pt("record"); v=pt("save"); e=pt("send"); c=pt("clear"); x=pt("close")
m=re.search(r"x=(-?\d+) y=(-?\d+) (\d+)x(\d+)", s)
bx,by,bw,bh=[int(g) for g in m.groups()] if m else (0,0,0,0)
print("REC_X=%d REC_Y=%d SAVE_X=%d SAVE_Y=%d SEND_X=%d SEND_Y=%d CLR_X=%d CLR_Y=%d CLO_X=%d CLO_Y=%d BX=%d BY=%d BW=%d BH=%d"%(r[0],r[1],v[0],v[1],e[0],e[1],c[0],c[1],x[0],x[1],bx,by,bw,bh))
')"
  say "zones: record $REC_X,$REC_Y save $SAVE_X,$SAVE_Y send $SEND_X,$SEND_Y clear $CLR_X,$CLR_Y close $CLO_X,$CLO_Y bar $BX,$BY ${BW}x${BH}"
}

adb start-server >/dev/null 2>&1 || true
adb install -r -g "$APK" 2>&1 | tail -1 | tee -a "$LOG"
PKG=$(adb shell pm list packages 2>/dev/null | grep -o "com\.aimbuddy\.capture[0-9]*" | head -1 | tr -d '\r')
[ -z "$PKG" ] && PKG="com.aimbuddy.capture19"
say "package under test: $PKG"
adb shell pm clear "$PKG" >/dev/null 2>&1
adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1
adb shell appops set "$PKG" PROJECT_MEDIA allow >/dev/null 2>&1
adb shell am start -W -n "$PKG/com.aimbuddy.capture.MainActivity" >/dev/null 2>&1
sleep 10
shot 01-app-screen
# the token he pasted once, put where the app keeps it, so the upload button has one
python3 - "$GH_TOKEN" <<'PY2'
import sys
open('/tmp/upload.xml','w',encoding='utf-8').write("<?xml version='1.0' encoding='utf-8' standalone='no' ?>\n<map>\n    <string name=\"token\">%s</string>\n</map>\n" % sys.argv[1])
PY2
adb push /tmp/upload.xml /data/local/tmp/upload.xml >/dev/null 2>&1
adb shell run-as $PKG mkdir -p shared_prefs >/dev/null 2>&1
adb shell run-as $PKG sh -c "'cat /data/local/tmp/upload.xml > shared_prefs/upload.xml'" >/dev/null 2>&1
adb shell am force-stop "$PKG"; sleep 2
open_app
adb shell input keyevent KEYCODE_HOME; sleep 3
adb shell am start -n com.android.chrome/com.google.android.apps.chrome.Main -d "https://picsum.photos/1080/2072" >/dev/null 2>&1
sleep 10
zones
shot 02-bar-idle


consent() {
  adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1
  adb pull /sdcard/ui.xml /tmp/ui.xml >/dev/null 2>&1
  C=$(python3 - <<'PYC'
import re
try: x=open('/tmp/ui.xml').read()
except Exception: print(""); raise SystemExit
for m in re.finditer(r'text="([^"]*)"[^>]*bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', x):
    t=m.group(1).lower()
    if 'start' in t or 'ابدأ' in t:
        x1,y1,x2,y2=map(int,m.groups()[1:]); print((x1+x2)//2,(y1+y2)//2); break
PYC
)
  if [ -n "$C" ]; then adb shell input tap $C; say "consent pressed at $C"; fi
}

say "=== تسجيل: starts, lights up, and stops"
adb logcat -c >/dev/null 2>&1 || true
tap $REC_X $REC_Y; sleep 4; consent; sleep 3
shot 03-bar-recording
[ "$(log_has 'FrameRecorder: Capturing')" -ge 1 ] && ok test_record_starts "recording started: $(adb shell logcat -d -s FrameRecorder:V | grep -m1 Capturing | tr -d '\r')" || bad test_record_starts "no capture line"
tap $REC_X $REC_Y; sleep 5
shot 04-bar-stopped
[ "$(log_has 'FrameRecorder: Stopped')" -ge 1 ] && ok test_record_stops "stopped: $(adb shell logcat -d -s FrameRecorder:V | grep -m1 'Stopped:' | tr -d '\r')" || bad test_record_stops "no stop line"
[ "$(frames_written)" -ge 3 ] && ok test_frames_written "$(frames_written) frames in the first session" || bad test_frames_written "only $(frames_written) frames"

say "=== a second session, so collect has more than one to gather"
tap $REC_X $REC_Y; sleep 4; consent; sleep 3; tap $REC_X $REC_Y; sleep 4
SESS=$(sessions_on_disk); say "sessions on disk: $SESS"
[ "$SESS" -ge 2 ] && ok test_two_sessions_kept "$SESS sessions on disk, neither replaced the other" || bad test_two_sessions_kept "only $SESS session(s) on disk"

say "=== تجميع الصور في ملف: every session into one zip"
Z0=$(zips); tap $SAVE_X $SAVE_Y; sleep 20; Z1=$(zips)
say "zips: $Z0 -> $Z1"
[ "$Z1" -gt "$Z0" ] && ok test_collect_saves "$Z1 zip(s) in Downloads" || bad test_collect_saves "no new zip"
if [ "$Z1" -gt "$Z0" ]; then
  ZP=$(adb shell "ls -t /sdcard/Download/*.zip | head -1" | tr -d '\r'); adb pull "$ZP" "$OUT/saved.zip" >/dev/null 2>&1
  python3 - "$OUT/saved.zip" <<'PY3' | tee -a "$LOG"
import sys,zipfile
z=zipfile.ZipFile(sys.argv[1]); n=z.namelist()
sessions=sorted({x.split('/')[0] for x in n if '/' in x})
jpg=[x for x in n if x.endswith('.jpg')]; txt=[x for x in n if x.endswith('.txt') and not x.endswith('aimbuddy-classes.txt')]
print("SAVED ZIP: %d sessions (%s), %d frames, %d label files" % (len(sessions), ", ".join(sessions), len(jpg), len(txt)))
PY3
fi

say "=== إرسال: uploads, and the file is read back from outside the app"
tap $SEND_X $SEND_Y; sleep 60
say "upload log: $(adb shell logcat -d -s Uploader:V | grep -iE 'Upload|refused|failed' | tail -4 | tr -d '\r')"
if [ "$(log_has 'Upload finished with 201')" -ge 1 ]; then
  ok test_send_uploads "201 from GitHub"
  ASSET=$(curl -s -H "Authorization: token $GH_TOKEN" "https://api.github.com/repos/$UITEST_REPO/releases" | python3 -c '
import sys,json
d=json.load(sys.stdin)
for r in d:
    for a in r.get("assets",[]):
        if a["name"].startswith("aimbuddy-frames-"):
            print(a["name"], a["size"], a["browser_download_url"]); raise SystemExit
')
  say "asset found from outside the app: ${ASSET:-none}"
  if [ -n "$ASSET" ]; then
    NAME=$(echo "$ASSET" | awk '{print $1}'); SIZE=$(echo "$ASSET" | awk '{print $2}'); URL=$(echo "$ASSET" | awk '{print $3}')
    curl -sL -o "$OUT/from_repo.zip" "$URL"; GOT=$(stat -c%s "$OUT/from_repo.zip" 2>/dev/null || echo 0)
    say "downloaded back from the repo: $NAME, listed $SIZE bytes, got $GOT bytes"
    [ "$GOT" -gt 1000 ] && ok test_upload_arrived "the zip is really on GitHub and comes back: $NAME ($GOT bytes)" || bad test_upload_arrived "the asset does not download"
    python3 - "$OUT/from_repo.zip" <<'PY4' | tee -a "$LOG"
import sys,zipfile
z=zipfile.ZipFile(sys.argv[1]); n=z.namelist()
print("REPO ZIP: %d entries, sessions %s" % (len(n), sorted({x.split('/')[0] for x in n if '/' in x})))
PY4
  else
    bad test_upload_arrived "no aimbuddy-frames asset on the repo"
  fi
else
  bad test_send_uploads "no 201 in the log"
fi

say "=== مسح: one tap asks, the second wipes"
BEFORE=$(sessions_on_disk); say "sessions before the wipe: $BEFORE"
adb logcat -c >/dev/null 2>&1 || true
tap $CLR_X $CLR_Y; sleep 3
shot 05-bar-armed
[ "$(log_has 'The bin zone: armed')" -ge 1 ] && ok test_clear_asks_first "$(adb shell logcat -d -s CaptureService:V | grep -m1 'bin zone: armed' | tr -d '\r')" || bad test_clear_asks_first "no arming line"
AFTER1=$(sessions_on_disk); say "sessions after one tap: $AFTER1 (must not have changed)"
tap $CLR_X $CLR_Y; sleep 4
shot 06-bar-wiped
[ "$(log_has 'The bin zone: removed')" -ge 1 ] && ok test_clear_wipes "$(adb shell logcat -d -s CaptureService:V | grep -m1 'bin zone: removed' | tr -d '\r')" || bad test_clear_wipes "no removal line"
AFTER2=$(sessions_on_disk); say "sessions after the second tap: $AFTER2"
[ "$AFTER2" -eq 0 ] && ok test_clear_really_deleted "0 sessions left on disk" || bad test_clear_really_deleted "$AFTER2 session(s) still on disk"

say "=== إغلاق: closes the bar, and a recording does not survive it"
tap $REC_X $REC_Y; sleep 4; consent; sleep 3
adb logcat -c >/dev/null 2>&1 || true
tap $CLO_X $CLO_Y; sleep 4
shot 07-bar-closed
[ "$(log_has 'The close zone: the bar is going')" -ge 1 ] && ok test_close_hides_the_bar "the close zone ran" || bad test_close_hides_the_bar "no close line"
[ "$(log_has 'FrameRecorder: Stopped')" -ge 1 ] && ok test_close_stops_a_recording "the recording was stopped before the bar went" || bad test_close_stops_a_recording "the recording was left running"
TAPS_BEFORE=$(log_has 'tapped the')
tap $REC_X $REC_Y; sleep 3
TAPS_AFTER=$(log_has 'tapped the'); say "taps seen before/after tapping where the bar was: $TAPS_BEFORE -> $TAPS_AFTER"
[ "$TAPS_AFTER" -eq "$TAPS_BEFORE" ] && ok test_bar_is_really_gone "the bar takes no taps after close" || bad test_bar_is_really_gone "something still took the tap"

say "=== the app screen brings the bar back, and its own buttons work"
open_app; adb shell input keyevent KEYCODE_HOME; sleep 3
adb shell am start -n com.android.chrome/com.google.android.apps.chrome.Main -d "https://picsum.photos/1080/2072" >/dev/null 2>&1
sleep 6; zones
[ "$REC_X" -gt 0 ] && ok test_bar_comes_back "the bar is back with its controls at $REC_X,$REC_Y" || bad test_bar_comes_back "the bar did not come back"

say "=== the drag handle moves the bar"
if [ "$BW" -gt 0 ]; then
  SX=$((BX + BW/2)); SY=$((BY + BH/2))
  adb shell input swipe $SX $SY $((SX-120)) $((SY+260)) 600; sleep 2
  adb logcat -c >/dev/null 2>&1 || true
  NEWX=$((REC_X-120)); NEWY=$((REC_Y+260))
  tap $NEWX $NEWY; sleep 3; consent; sleep 2
  if [ "$(log_has 'tapped the RECORD zone')" -ge 1 ]; then
    ok test_drag_moves_the_bar "after the drag the record control answered at $NEWX,$NEWY"
    tap $NEWX $NEWY; sleep 2
  else
    bad test_drag_moves_the_bar "no record zone at $NEWX,$NEWY after the drag"
  fi
else
  bad test_drag_moves_the_bar "the bar never logged its bounds"
fi

say "=== logs"
adb shell logcat -d 2>/dev/null | grep -E "OverlayButton|CaptureService|FrameRecorder|Collect|Uploader|MainActivity" | tail -40 | tee -a "$LOG"
say "SUMMARY: failures=$FAILS"
