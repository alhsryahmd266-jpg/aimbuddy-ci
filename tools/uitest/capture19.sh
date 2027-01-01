#!/usr/bin/env bash
# Capture-1.7: the card, the instructions inside the app, and the two destinations each doing only
# their own job - repo uploads and leaves nothing in Downloads, phone saves and uploads nothing.
set -uo pipefail
OUT="${UITEST_OUT:-/tmp/uitest}"; APK="${UITEST_APK:-$OUT/app.apk}"; PKG="com.aimbuddy.capture17"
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
dump_ui() {
  adb shell rm -f /sdcard/ui.xml >/dev/null 2>&1
  adb shell uiautomator dump --compressed /sdcard/ui.xml >/dev/null 2>&1
  adb exec-out cat /sdcard/ui.xml > /tmp/ui.xml 2>/dev/null
  say "ui dump: $(stat -c%s /tmp/ui.xml 2>/dev/null || echo 0) bytes"
}
tap_text() {
  for try in 1 2 3 4 5; do
    dump_ui
    xy=$(python3 - "$1" <<'PY2'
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
PY2
)
    if [ -n "$xy" ]; then say "tapping '$1' at $xy"; adb shell input tap $xy; return 0; fi
    sleep 2
  done
  say "NOT FOUND on screen: $1"; return 1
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
tap_zone $REC_X $REC_Y; sleep 4
[ "$(log_has 'FrameRecorder: Stopped')" -ge 1 ] && ok test_stop_zone_stops "stop line present" || bad test_stop_zone_stops "no stop line"
[ "$(no_app)" -eq 0 ] && ok test_stop_zone_opens_nothing "$(resumed)" || bad test_stop_zone_opens_nothing "$(resumed)"

say "=== test_settings_zone_opens_the_switch_and_toggles_labelling"
tap_zone $SET_X $SET_Y; sleep 2
shot 04-card-settings
[ "$(log_has 'The settings zone')" -ge 1 ] && ok test_settings_zone_opens "$(adb shell logcat -d -s CaptureService:V | grep -m1 'settings zone' | tr -d '\r')" || bad test_settings_zone_opens "no settings log line"
tap_zone $PANEL_X $PANEL_Y; sleep 2
[ "$(log_has 'labelling is now')" -ge 1 ] && ok test_settings_switch_toggles_labelling "$(adb shell logcat -d -s CaptureService:V | grep -m1 'labelling is now' | tr -d '\r')" || bad test_settings_switch_toggles_labelling "the switch did not toggle"
[ "$(no_app)" -eq 0 ] && ok test_settings_opens_nothing "$(resumed)" || bad test_settings_opens_nothing "$(resumed)"

say "=== the app screen: title clear of the status bar, destination choice on it"
adb shell am start -W -n "$PKG/com.aimbuddy.capture.MainActivity" >/dev/null 2>&1
sleep 4
shot 05-app-screen
say "=== test_the_repo_is_shown_on_the_screen"
[ "$(log_has 'Repo shown on the screen')" -ge 1 ] && ok test_repo_is_shown "$(adb shell logcat -d -s MainActivity:V | grep -m1 'Repo shown' | tr -d '\r')" || bad test_repo_is_shown "the screen does not name the repo"

say "=== test_instructions_are_in_the_app"
adb logcat -c >/dev/null 2>&1
adb shell input swipe 540 1600 540 700 300; sleep 1
adb shell input swipe 540 1600 540 700 300; sleep 2
shot 09-app-scrolled-down
tap_text "التعليمات" || tap_zone 540 1255
sleep 3
shot 10-instructions
[ "$(log_has 'Instructions opened')" -ge 1 ] && ok test_instructions_are_in_the_app "the panel opened from the button on the screen" || bad test_instructions_are_in_the_app "the button did not open the instructions"
adb shell input keyevent KEYCODE_BACK; sleep 1
adb shell am force-stop $PKG; sleep 2

say "=== test_nothing_happens_until_he_presses_collect"
adb logcat -c >/dev/null 2>&1
ZB=$(zips)
tap_zone $REC_X $REC_Y; sleep 7; tap_zone $REC_X $REC_Y; sleep 15
ZA=$(zips)
say "zips while recording and after stopping, with no collect pressed: $ZB -> $ZA"
[ "$ZA" -eq "$ZB" ] && ok test_nothing_saved_without_the_button "$ZA zips, unchanged" || bad test_nothing_saved_without_the_button "something saved itself: $ZB -> $ZA"
[ "$(log_has 'Uploader: Upload:')" -eq 0 ] && ok test_nothing_uploaded_without_the_button "no upload attempt" || bad test_nothing_uploaded_without_the_button "something uploaded itself"

say "--- repo first, on a fresh screen, so the buttons are where they were drawn"
adb shell am start -W -n "$PKG/com.aimbuddy.capture.MainActivity" >/dev/null 2>&1
sleep 4
adb logcat -c >/dev/null 2>&1
BZ=$(zips)
tap_text "إلى الريبو" || tap_zone 788 940
sleep 2
shot 06-app-repo-chosen
tap_text "اجمعها في ملف واحد" || tap_zone 540 1660
sleep 45
[ "$(log_has 'Upload finished with 201')" -ge 1 ] && ok test_destination_repo_uploads "201 from GitHub" || bad test_destination_repo_uploads "no 201"
AZ=$(zips)
say "zips before repo: $BZ, after: $AZ"
[ "$AZ" -eq "$BZ" ] && ok test_destination_repo_leaves_nothing_in_downloads "$AZ zips, unchanged" || bad test_destination_repo_leaves_nothing_in_downloads "it left a copy: $BZ -> $AZ"
shot 07-app-after-repo

say "--- then the phone, on a fresh screen again"
adb shell am force-stop $PKG; sleep 2
adb shell am start -W -n "$PKG/com.aimbuddy.capture.MainActivity" >/dev/null 2>&1
sleep 5
B=$(zips); adb logcat -c >/dev/null 2>&1
tap_text "إلى الهاتف" || tap_zone 291 940
sleep 2
shot 08-app-phone-chosen
tap_text "اجمعها في ملف واحد" || tap_zone 540 1660
sleep 20
A=$(zips)
say "zips: $B -> $A"
[ "$A" -gt "$B" ] && ok test_destination_phone_saves "$A zips in Downloads" || bad test_destination_phone_saves "no new zip"
[ "$(log_has 'Uploader: Upload:')" -eq 0 ] && ok test_destination_phone_uploads_nothing "no upload attempt" || bad test_destination_phone_uploads_nothing "it uploaded anyway"

say "=== logs"
adb shell logcat -d -s CaptureService:V FrameRecorder:V OverlayButton:V Uploader:V Collect:V AndroidRuntime:E 2>/dev/null | tail -25 | tee -a "$LOG"
say "SUMMARY: failures=$FAILS"
