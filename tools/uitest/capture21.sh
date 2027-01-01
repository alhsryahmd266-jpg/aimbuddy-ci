#!/usr/bin/env bash
# Capture-1.9: the card, the instructions inside the app, and the two destinations each doing only
# their own job - repo uploads and leaves nothing in Downloads, phone saves and uploads nothing.
#
# Every tap on the app's own screen uses the centres the app logs once it is drawn ("Button centres:"),
# so a layout change can never make a check press empty space and call a working app broken.
set -uo pipefail
OUT="${UITEST_OUT:-/tmp/uitest}"; APK="${UITEST_APK:-$OUT/app.apk}"; PKG="com.aimbuddy.capture19"
: "${GH_TOKEN:=}"; FAILS=0
mkdir -p "$OUT"; LOG="$OUT/report.txt"; : > "$LOG"
say() { echo "$@" | tee -a "$LOG"; }
shot() { adb exec-out screencap -p > "$OUT/$1.png" 2>/dev/null; say "screenshot $1.png $(stat -c%s "$OUT/$1.png" 2>/dev/null || echo 0) bytes"; }
resumed() { adb shell dumpsys activity activities 2>/dev/null | grep -m1 "ResumedActivity" | sed 's/^ *//'; }
log_has() { adb shell logcat -d 2>/dev/null | grep -c "$1" | tr -d '\r'; }
zips() { adb shell "ls /sdcard/Download/*.zip 2>/dev/null | wc -l" | tr -d '\r'; }
ok() { say "PASS $1 - $2"; }
bad() { say "FAIL $1 - $2"; FAILS=$((FAILS+1)); }
no_app() { resumed | grep -q "$PKG" && echo 1 || echo 0; }
tap_zone() { adb shell input tap "$1" "$2"; }
frames_written() {
  N=$(adb shell logcat -d -s FrameRecorder:V 2>/dev/null | grep -o "Stopped: [0-9]* frames" | tail -1 | grep -o "[0-9]*")
  [ -z "$N" ] && N=0
  echo "$N"
}
# The centres the app itself logged when it drew the screen. Falls back to the numbers measured from
# the 1.7 screenshot only if that line is missing, and says so.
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
  say "taps: phone $PHONE_X,$PHONE_Y repo $REPO_X,$REPO_Y collect $COLLECT_X,$COLLECT_Y"
}
open_app() {
  adb logcat -c >/dev/null 2>&1
  adb shell am start -W -S -n "$PKG/com.aimbuddy.capture.MainActivity" >/dev/null 2>&1
  # Wait for the screen to say where its buttons are, up to 30 s: a cold start on this emulator is
  # slower than a fixed sleep, and a tap on an undrawn screen proves nothing.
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
sleep 8
shot 01-app-screen
adb shell am force-stop "$PKG"; sleep 2
python3 - "$GH_TOKEN" <<'PY2'
import sys
open('/tmp/upload.xml','w',encoding='utf-8').write(
    '<?xml version=\'1.0\' encoding=\'utf-8\' standalone=\'no\' ?>\n<map>\n    <string name="token">%s</string>\n</map>\n' % sys.argv[1])
PY2
adb push /tmp/upload.xml /data/local/tmp/upload.xml >/dev/null 2>&1
adb shell run-as $PKG mkdir -p shared_prefs >/dev/null 2>&1
adb shell run-as $PKG sh -c "'cat /data/local/tmp/upload.xml > shared_prefs/upload.xml'" >/dev/null 2>&1
adb logcat -c >/dev/null 2>&1 || true
adb shell am start -W -n "$PKG/com.aimbuddy.capture.MainActivity" >/dev/null 2>&1
sleep 8
adb shell input keyevent KEYCODE_HOME; sleep 3
adb shell am start -n com.android.chrome/com.google.android.apps.chrome.Main -d "https://picsum.photos/1080/2072" >/dev/null 2>&1
sleep 10
geo
shot 02-card-idle-bright

say "=== test_record_zone_records_and_opens_nothing"
tap_zone $REC_X $REC_Y; sleep 6
shot 03-card-recording
[ "$(log_has 'FrameRecorder: Capturing')" -ge 1 ] && ok test_record_zone_records "$(adb shell logcat -d -s FrameRecorder:V | grep -m1 Capturing | tr -d '\r')" || bad test_record_zone_records "no capture line"
[ "$(no_app)" -eq 0 ] && ok test_record_zone_opens_nothing "$(resumed)" || bad test_record_zone_opens_nothing "$(resumed)"

say "=== test_stop_zone_stops_and_opens_nothing"
tap_zone $REC_X $REC_Y; sleep 6
[ "$(log_has 'FrameRecorder: Stopped')" -ge 1 ] && ok test_stop_zone_stops "$(adb shell logcat -d -s FrameRecorder:V | grep -m1 'Stopped:' | tr -d '\r')" || bad test_stop_zone_stops "no stop line"
[ "$(no_app)" -eq 0 ] && ok test_stop_zone_opens_nothing "$(resumed)" || bad test_stop_zone_opens_nothing "$(resumed)"

say "=== test_the_recording_really_wrote_frames"
FR=$(frames_written)
say "frames the recording wrote: $FR (the zip pulled off the phone below counts them again, from outside)"
[ "$FR" -ge 4 ] && ok test_frames_landed "$FR frames written in 7 s" || bad test_frames_landed "the recording wrote $FR frames"

say "=== test_settings_zone_opens_the_switch_and_toggles_labelling"
tap_zone $SET_X $SET_Y; sleep 2
shot 04-card-settings
[ "$(log_has 'The settings zone')" -ge 1 ] && ok test_settings_zone_opens "$(adb shell logcat -d -s CaptureService:V | grep -m1 'settings zone' | tr -d '\r')" || bad test_settings_zone_opens "no settings log line"
tap_zone $PANEL_X $PANEL_Y; sleep 2
[ "$(log_has 'labelling is now')" -ge 1 ] && ok test_settings_switch_toggles_labelling "$(adb shell logcat -d -s CaptureService:V | grep -m1 'labelling is now' | tr -d '\r')" || bad test_settings_switch_toggles_labelling "the switch did not toggle"
[ "$(no_app)" -eq 0 ] && ok test_settings_opens_nothing "$(resumed)" || bad test_settings_opens_nothing "$(resumed)"

say "=== the app screen: title clear of the status bar, destination choice on it, and the frame count"
open_app
shot 05-app-screen
say "=== test_the_repo_is_shown_on_the_screen"
[ "$(log_has 'Repo shown on the screen')" -ge 1 ] && ok test_repo_is_shown "$(adb shell logcat -d -s MainActivity:V | grep -m1 'Repo shown' | tr -d '\r')" || bad test_repo_is_shown "the screen does not name the repo"

say "=== test_there_is_no_instructions_panel_on_the_screen"
# He asked for the panel out of the app entirely: no button, no panel, no text. The screen says where its
# buttons are when it draws, so a help button would show up there, and the panel used to log when it opened.
CENTRE_LINE=$(adb shell logcat -d -s MainActivity:I 2>/dev/null | grep "Button centres:" | tail -1 | tr -d '\r')
say "the screen's own list of buttons: ${CENTRE_LINE:-none}"
if printf '%s' "$CENTRE_LINE" | grep -q "help="; then
  bad test_no_instructions_panel "the screen still carries a help button"
elif [ "$(log_has 'Instructions opened')" -ge 1 ]; then
  bad test_no_instructions_panel "an instructions panel opened"
elif [ -z "$CENTRE_LINE" ]; then
  bad test_no_instructions_panel "the screen did not say where its buttons are"
else
  ok test_no_instructions_panel "no help button on the screen and no instructions panel"
fi
adb shell am force-stop $PKG; sleep 2

say "=== test_nothing_happens_until_he_presses_collect"
# The card has to be up for this one, so it runs with the app started and its button drawn.
open_app
adb logcat -c >/dev/null 2>&1
ZB=$(zips)
tap_zone $REC_X $REC_Y; sleep 7; tap_zone $REC_X $REC_Y; sleep 15
ZA=$(zips)
say "zips while recording and after stopping, with no collect pressed: $ZB -> $ZA; the recording wrote $(frames_written) frames"
[ "$(log_has 'FrameRecorder: Stopped')" -ge 1 ] && say "the recording ran for the whole check" || say "WARNING: no recording ran during this check"
[ "$ZA" -eq "$ZB" ] && ok test_nothing_saved_without_the_button "$ZA zips, unchanged" || bad test_nothing_saved_without_the_button "something saved itself: $ZB -> $ZA"
[ "$(log_has 'Uploader: Upload:')" -eq 0 ] && ok test_nothing_uploaded_without_the_button "no upload attempt" || bad test_nothing_uploaded_without_the_button "something uploaded itself"

say "--- repo first, on a fresh screen, so the buttons are where they were drawn"
adb shell am force-stop $PKG; sleep 2
open_app
adb logcat -c >/dev/null 2>&1
BZ=$(zips)
tap_zone $REPO_X $REPO_Y; sleep 2
shot 06-app-repo-chosen
tap_zone $COLLECT_X $COLLECT_Y; sleep 45
say "collect: $(adb shell logcat -d -s Collect:V | grep -m1 'Collect pressed' | tr -d '\r')"
say "upload: $(adb shell logcat -d -s Uploader:V | grep -m1 'Upload' | tr -d '\r')"
[ "$(log_has 'Upload finished with 201')" -ge 1 ] && ok test_destination_repo_uploads "201 from GitHub" || bad test_destination_repo_uploads "no 201"
AZ=$(zips)
say "zips before repo: $BZ, after: $AZ"
[ "$AZ" -eq "$BZ" ] && ok test_destination_repo_leaves_nothing_in_downloads "$AZ zips, unchanged" || bad test_destination_repo_leaves_nothing_in_downloads "it left a copy: $BZ -> $AZ"
shot 07-app-after-repo

say "--- then the phone, on a fresh screen again"
adb shell am force-stop $PKG; sleep 2
open_app
B=$(zips); adb logcat -c >/dev/null 2>&1
tap_zone $PHONE_X $PHONE_Y; sleep 2
shot 08-app-phone-chosen
tap_zone $COLLECT_X $COLLECT_Y; sleep 25
A=$(zips)
say "zips: $B -> $A"
say "collect: $(adb shell logcat -d -s Collect:V | grep -m1 'Collect pressed' | tr -d '\r')"
[ "$A" -gt "$B" ] && ok test_destination_phone_saves "$A zips in Downloads" || bad test_destination_phone_saves "no new zip"
if [ "$A" -gt "$B" ]; then
  ZP=$(adb shell "ls -t /sdcard/Download/*.zip | head -1" | tr -d '\r')
  adb pull "$ZP" "$OUT/phone.zip" >/dev/null 2>&1
  INZ=$(unzip -l "$OUT/phone.zip" 2>/dev/null | grep -c "\.jpg")
  say "the zip the phone saved holds $INZ frames and $(unzip -l "$OUT/phone.zip" 2>/dev/null | grep -c '\.txt') label files"
  [ "$INZ" -ge 4 ] && ok test_phone_zip_holds_frames "$INZ frames in the saved zip" || bad test_phone_zip_holds_frames "the zip holds $INZ frames"
fi
[ "$(log_has 'Uploader: Upload:')" -eq 0 ] && ok test_destination_phone_uploads_nothing "no upload attempt" || bad test_destination_phone_uploads_nothing "it uploaded anyway"

say "=== logs"
adb shell logcat -d 2>/dev/null | grep -E "CaptureService|FrameRecorder|Collect|Uploader|MainActivity|AndroidRuntime" | tail -30 | tee -a "$LOG"
say "SUMMARY: failures=$FAILS"
