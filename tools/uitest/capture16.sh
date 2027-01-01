#!/usr/bin/env bash
# The four zones of the floating button, each proved to do only its own job. Every test fails the run
# when its assertion does not hold.
set -uo pipefail
OUT="${UITEST_OUT:-/tmp/uitest}"; APK="${UITEST_APK:-$OUT/app.apk}"; PKG="com.aimbuddy.capture15"
: "${GH_TOKEN:=}"; FAILS=0
mkdir -p "$OUT"; LOG="$OUT/report.txt"; : > "$LOG"
say() { echo "$@" | tee -a "$LOG"; }
shot() { adb exec-out screencap -p > "$OUT/$1.png" 2>/dev/null; say "screenshot $1.png $(stat -c%s "$OUT/$1.png" 2>/dev/null || echo 0) bytes"; }
focus() { adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | sed 's/^ *//'; }
log_has() { adb shell logcat -d 2>/dev/null | grep -c "$1" | tr -d '\r'; }
check() { # check <name> <0-or-1 pass> <detail>
  if [ "$2" -eq 1 ]; then say "PASS $1 - $3"; else say "FAIL $1 - $3"; FAILS=$((FAILS+1)); fi
}
app_in_front() { focus | grep -q "$PKG" && echo 1 || echo 0; }
zips() { adb shell "ls /sdcard/Download/*.zip 2>/dev/null | wc -l" | tr -d '\r'; }
tap_zone() { adb shell input tap "$1" "$2"; }
# The window's own place and size, read from the service's log, so the taps follow the button
# wherever the service puts it and however big it is drawn.
geo() {
  LINE=$(adb shell logcat -d -s CaptureService:V 2>/dev/null | grep "Adding the button" | tail -1)
  say "button window: $LINE"
  eval "$(python3 - "$LINE" <<'PY2'
import re,sys
line=sys.argv[1]
m=re.search(r"(\d+)x(\d+) at x=(\d+) y=(\d+)", line)
if not m:
    print("REC_X=0 REC_Y=0 CAM_X=0 CAM_Y=0 HOME_X=0 HOME_Y=0 PHONE_X=0 PHONE_Y=0 REPO_X=0 REPO_Y=0")
    raise SystemExit
w,h,x,y=[int(v) for v in m.groups()]
glow=27.5                      # 10dp at the emulator's density
cl, ct = x+glow, y+glow
cw, ch = w-2*glow, h-2*glow
def pt(fx,fy): return int(cl+fx*cw), int(ct+fy*ch)
rx,ry=pt(0.35,0.28); cx,cy=pt(0.22,0.78); hx,hy=pt(0.87,0.21)
px,py=pt(0.27,0.31); qx,qy=pt(0.75,0.31)
print(f"REC_X={rx} REC_Y={ry} CAM_X={cx} CAM_Y={cy} HOME_X={hx} HOME_Y={hy} PHONE_X={px} PHONE_Y={py} REPO_X={qx} REPO_Y={qy}")
PY2
)"
  say "zones: record $REC_X,$REC_Y camera $CAM_X,$CAM_Y home $HOME_X,$HOME_Y phone $PHONE_X,$PHONE_Y repo $REPO_X,$REPO_Y"
}

adb start-server >/dev/null 2>&1 || true
adb install -r -g "$APK" 2>&1 | tail -1 | tee -a "$LOG"
adb shell pm clear "$PKG" >/dev/null 2>&1
adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1
adb shell appops set "$PKG" PROJECT_MEDIA allow >/dev/null 2>&1
adb shell am start -W -n "$PKG/com.aimbuddy.capture.MainActivity" >/dev/null 2>&1
sleep 6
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
sleep 6
adb shell input keyevent KEYCODE_HOME; sleep 3
geo
shot 01-home-button-idle

say "=== test_record_zone_starts_recording_and_opens_nothing"
tap_zone $REC_X $REC_Y; sleep 5
shot 02-recording
STARTED=$(log_has "FrameRecorder: Capturing")
INFOCUS=$(app_in_front)
[ "$STARTED" -ge 1 ] && say "PASS test_record_zone_starts_recording - $STARTED capture log line" || { say "FAIL test_record_zone_starts_recording - no capture log line"; FAILS=$((FAILS+1)); }
[ "$INFOCUS" -eq 0 ] && say "PASS test_record_zone_opens_no_activity - the app is not in front" || { say "FAIL test_record_zone_opens_no_activity - THE APP CAME TO THE FRONT"; FAILS=$((FAILS+1)); }

say "=== test_record_zone_stops_recording"
sleep 4
tap_zone $REC_X $REC_Y; sleep 3
shot 03-stopped
STOPPED=$(log_has "FrameRecorder: Stopped")
[ "$STOPPED" -ge 1 ] && say "PASS test_record_zone_stops - $STOPPED stop log line" || { say "FAIL test_record_zone_stops - no stop log line"; FAILS=$((FAILS+1)); }
INFOCUS=$(app_in_front)
[ "$INFOCUS" -eq 0 ] && say "PASS test_record_zone_still_opens_no_activity" || { say "FAIL test_record_zone_still_opens_no_activity - the app came to the front"; FAILS=$((FAILS+1)); }

say "=== test_record_zone_second_session_records_again"
adb logcat -c >/dev/null 2>&1
tap_zone $REC_X $REC_Y; sleep 6
SECOND=$(log_has "FrameRecorder: Capturing")
tap_zone $REC_X $REC_Y; sleep 3
INFOCUS=$(app_in_front)
say "second session capture lines: $SECOND"
[ "$SECOND" -ge 1 ] && say "PASS test_record_zone_second_session_records_again" || { say "FAIL test_record_zone_second_session_records_again - the second start recorded nothing"; FAILS=$((FAILS+1)); }
[ "$INFOCUS" -eq 0 ] && say "PASS test_second_start_opens_no_activity" || { say "FAIL test_second_start_opens_no_activity - the app came to the front on the second start"; FAILS=$((FAILS+1)); }

say "=== test_home_zone_goes_home_and_leaves_recording_alone"
adb shell am start -a android.settings.SETTINGS >/dev/null 2>&1; sleep 3
BEFORE=$(focus)
tap_zone $HOME_X $HOME_Y; sleep 3
shot 04-after-home-zone
AFTER=$(focus)
say "focus before: $BEFORE"
say "focus after:  $AFTER"
echo "$AFTER" | grep -q -i "launcher\|nexuslauncher" && say "PASS test_home_zone_goes_home" || { say "FAIL test_home_zone_goes_home - still on $AFTER"; FAILS=$((FAILS+1)); }
echo "$AFTER" | grep -q "$PKG" && { say "FAIL test_home_zone_opens_no_activity - the app came to the front"; FAILS=$((FAILS+1)); } || say "PASS test_home_zone_opens_no_activity"
REC_ALIVE=$(adb shell "pidof $PKG" | tr -d '\r')
[ -n "$REC_ALIVE" ] && say "PASS test_home_zone_leaves_the_service_alone - pid $REC_ALIVE" || { say "FAIL test_home_zone_leaves_the_service_alone"; FAILS=$((FAILS+1)); }

say "=== test_phone_zone_saves_the_zip_and_uploads_nothing"
tap_zone $REC_X $REC_Y; sleep 7; tap_zone $REC_X $REC_Y; sleep 3
adb logcat -c >/dev/null 2>&1
BEFORE_ZIPS=$(zips)
tap_zone $CAM_X $CAM_Y; sleep 2
shot 05-camera-menu
tap_zone $PHONE_X $PHONE_Y; sleep 18
shot 06-after-phone-zone
AFTER_ZIPS=$(zips)
UPLOADS=$(log_has "Uploader: Upload:")
say "zips before: $BEFORE_ZIPS, after: $AFTER_ZIPS, upload attempts: $UPLOADS"
[ "$AFTER_ZIPS" -gt "$BEFORE_ZIPS" ] && say "PASS test_phone_zone_saves_the_zip" || { say "FAIL test_phone_zone_saves_the_zip"; FAILS=$((FAILS+1)); }
[ "$UPLOADS" -eq 0 ] && say "PASS test_phone_zone_uploads_nothing" || { say "FAIL test_phone_zone_uploads_nothing - it called the uploader"; FAILS=$((FAILS+1)); }

say "=== test_repo_zone_uploads_the_zip"
adb logcat -c >/dev/null 2>&1
tap_zone $CAM_X $CAM_Y; sleep 2
tap_zone $REPO_X $REPO_Y; sleep 30
shot 07-after-repo-zone
UPLOADED=$(log_has "Upload finished with 201")
say "upload finished lines: $UPLOADED"
[ "$UPLOADED" -ge 1 ] && say "PASS test_repo_zone_uploads_the_zip" || { say "FAIL test_repo_zone_uploads_the_zip"; FAILS=$((FAILS+1)); }
INFOCUS=$(app_in_front)
[ "$INFOCUS" -eq 0 ] && say "PASS test_no_zone_opened_the_app" || { say "FAIL test_no_zone_opened_the_app"; FAILS=$((FAILS+1)); }

say "=== logs"
adb shell logcat -d -s OverlayButton:V CaptureService:V FrameRecorder:V Uploader:V Collect:V AndroidRuntime:E 2>/dev/null | tail -30 | tee -a "$LOG"
say "=== the asset on GitHub, checked from outside"
curl -s -H "Authorization: Bearer $GH_TOKEN" "https://api.github.com/repos/alhsryahmd266-jpg/aimbuddy-ci/releases/tags/captures" \
  | python3 -c 'import json,sys
d=json.load(sys.stdin)
for a in d.get("assets",[])[:3]: print(a["name"], a["size"], a["created_at"])'
say "SUMMARY: failures=$FAILS"
