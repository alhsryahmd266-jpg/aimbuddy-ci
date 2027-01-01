#!/usr/bin/env bash
# The acceptance test he set: press start, it records, nothing opens the app; press stop, it stops,
# nothing opens the app. Then the same for the camera zone's two choices and the home zone.
set -uo pipefail
OUT="${UITEST_OUT:-/tmp/uitest}"; APK="${UITEST_APK:-$OUT/app.apk}"; PKG="com.aimbuddy.capture15"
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
geo() {
  LINE=$(adb shell logcat -d -s CaptureService:V 2>/dev/null | grep "Adding the button" | tail -1)
  say "button window: $LINE"
  eval "$(python3 - "$LINE" <<'PY2'
import re,sys
m=re.search(r"(\d+)x(\d+) at x=(\d+) y=(\d+)", sys.argv[1])
if not m:
    print("REC_X=0 REC_Y=0 CAM_X=0 CAM_Y=0 HOME_X=0 HOME_Y=0 PHONE_X=0 PHONE_Y=0 REPO_X=0 REPO_Y=0")
    raise SystemExit
w,h,x,y=[int(v) for v in m.groups()]
glow=27.5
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
say "--- open the app once, the way he does, so the system's screen-capture question is answered once"
adb shell am start -W -n "$PKG/com.aimbuddy.capture.MainActivity" >/dev/null 2>&1
sleep 8
shot 01-app-first-open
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
geo
say "--- a bright, busy screen behind it, the way a game is"
adb shell am start -n com.android.chrome/com.google.android.apps.chrome.Main -d "https://picsum.photos/1080/2072" >/dev/null 2>&1
sleep 10
shot 02-button-on-home

say "=== test_start_records_and_opens_nothing"
tap_zone $REC_X $REC_Y; sleep 6
shot 03-recording
CAP=$(log_has "FrameRecorder: Capturing")
INAPP=$(no_app)
[ "$CAP" -ge 1 ] && ok test_start_records "$CAP capture line, $(adb shell logcat -d -s FrameRecorder:V | grep -m1 Capturing | tr -d '\r')" || bad test_start_records "no capture line in the log"
[ "$INAPP" -eq 0 ] && ok test_start_opens_nothing "$(resumed)" || bad test_start_opens_nothing "resumed: $(resumed)"

say "=== test_stop_stops_and_opens_nothing"
tap_zone $REC_X $REC_Y; sleep 4
shot 04-stopped
STOP=$(log_has "FrameRecorder: Stopped")
INAPP=$(no_app)
[ "$STOP" -ge 1 ] && ok test_stop_stops "$STOP stop line" || bad test_stop_stops "no stop line in the log"
[ "$INAPP" -eq 0 ] && ok test_stop_opens_nothing "$(resumed)" || bad test_stop_opens_nothing "resumed: $(resumed)"

say "=== test_second_start_records_again_without_a_dialog"
adb logcat -c >/dev/null 2>&1
tap_zone $REC_X $REC_Y; sleep 6
CAP2=$(log_has "FrameRecorder: Capturing")
INAPP=$(no_app)
[ "$CAP2" -ge 1 ] && ok test_second_start_records_again "$CAP2 capture line" || bad test_second_start_records_again "second start recorded nothing"
[ "$INAPP" -eq 0 ] && ok test_second_start_opens_nothing "$(resumed)" || bad test_second_start_opens_nothing "resumed: $(resumed)"

say "=== test_home_zone_goes_home_and_leaves_the_recording"
tap_zone $HOME_X $HOME_Y; sleep 4
shot 05-after-home-zone
resumed | grep -qi "launcher" && ok test_home_zone_goes_home "$(resumed)" || bad test_home_zone_goes_home "$(resumed)"
log_has "CaptureService: The home zone" >/dev/null && ok test_home_zone_logged "the home zone ran"
[ -n "$(adb shell "pidof $PKG" | tr -d '\r')" ] && ok test_home_zone_leaves_the_service "service still running" || bad test_home_zone_leaves_the_service "the service died"
RECSTILL=$(adb shell logcat -d -s FrameRecorder:V | grep -c "Stopped")
[ "$RECSTILL" -eq 0 ] && ok test_home_zone_leaves_the_recording "no stop line after the home tap" || bad test_home_zone_leaves_the_recording "the home tap stopped the recording"

say "=== test_phone_zone_saves_and_uploads_nothing"
tap_zone $REC_X $REC_Y; sleep 7; tap_zone $REC_X $REC_Y; sleep 3
adb logcat -c >/dev/null 2>&1
B=$(zips)
tap_zone $CAM_X $CAM_Y; sleep 2
shot 06-camera-menu
tap_zone $PHONE_X $PHONE_Y; sleep 20
shot 07-after-phone-zone
A=$(zips)
say "zips: $B -> $A"
[ "$A" -gt "$B" ] && ok test_phone_zone_saves_the_zip "a new zip in Downloads" || bad test_phone_zone_saves_the_zip "no new zip"
[ "$(log_has 'Uploader: Upload:')" -eq 0 ] && ok test_phone_zone_uploads_nothing "no upload attempt" || bad test_phone_zone_uploads_nothing "it called the uploader"

say "=== test_repo_zone_uploads"
adb logcat -c >/dev/null 2>&1
tap_zone $CAM_X $CAM_Y; sleep 2
tap_zone $REPO_X $REPO_Y; sleep 30
shot 08-after-repo-zone
[ "$(log_has 'Upload finished with 201')" -ge 1 ] && ok test_repo_zone_uploads "201 from GitHub" || bad test_repo_zone_uploads "no 201"
[ "$(no_app)" -eq 0 ] && ok test_no_zone_opened_the_app "$(resumed)" || bad test_no_zone_opened_the_app "resumed: $(resumed)"

say "=== logs"
adb shell logcat -d -s CaptureService:V FrameRecorder:V OverlayButton:V Uploader:V Collect:V ConsentActivity:V AndroidRuntime:E 2>/dev/null | tail -35 | tee -a "$LOG"
say "=== the release, checked from outside"
curl -s -H "Authorization: Bearer $GH_TOKEN" "https://api.github.com/repos/alhsryahmd266-jpg/aimbuddy-ci/releases/tags/captures" \
  | python3 -c 'import json,sys
d=json.load(sys.stdin)
for a in d.get("assets",[])[:3]: print(a["name"], a["size"], a["created_at"])'
say "SUMMARY: failures=$FAILS"
