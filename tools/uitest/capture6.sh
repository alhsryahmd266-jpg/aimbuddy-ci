#!/usr/bin/env bash
# One clean pass: record, collect to Downloads, paste the token once, upload, then check the asset
# from outside the app. Every tap is where the screen puts it for this exact sequence.
set -uo pipefail
: "${GH_TOKEN:=}"; : "${UITEST_REPO:=alhsryahmd266-jpg/aimbuddy-ci}"
REPO="$UITEST_REPO"
OUT="${UITEST_OUT:-/tmp/uitest}"; APK="${UITEST_APK:-$OUT/app.apk}"; PKG="com.aimbuddy.capture"
mkdir -p "$OUT"; LOG="$OUT/report.txt"; : > "$LOG"
say() { echo "$@" | tee -a "$LOG"; }
say "token length: ${#GH_TOKEN}"
shot() { adb exec-out screencap -p > "$OUT/$1.png" 2>/dev/null; say "screenshot $1.png $(stat -c%s "$OUT/$1.png" 2>/dev/null || echo 0) bytes"; }
focus() { adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus | sed 's/^ *//' | tee -a "$LOG"; }
applog() { adb shell logcat -d -s CaptureService:V FrameRecorder:V OverlayButton:V Uploader:V Collect:V 2>/dev/null | tail -20 | tee -a "$LOG"; }

adb start-server >/dev/null 2>&1 || true
adb install -r -g "$APK" 2>&1 | tail -1 | tee -a "$LOG"
adb shell pm clear "$PKG" >/dev/null 2>&1
adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1
adb shell appops set "$PKG" PROJECT_MEDIA allow >/dev/null 2>&1
adb logcat -c >/dev/null 2>&1 || true
adb shell am start -W -n "$PKG/.MainActivity" >/dev/null 2>&1
for i in $(seq 1 10); do
  if focus | grep -q "com.aimbuddy.capture"; then break; fi
  sleep 2
done
sleep 3
shot 01-app

say "--- record for ten seconds"
adb shell input tap 541 1844
sleep 10
shot 02-capturing
adb shell input tap 541 1844
sleep 3
shot 03-stopped
applog

say "--- collect into Downloads"
say "screen: $(adb shell wm size | tr -d '\r') density: $(adb shell wm density | tr -d '\r')"
adb shell input tap 541 2005
sleep 4
adb shell input tap 541 2015
sleep 6
shot 04-collected
say "Downloads now holds:"
adb shell ls -l /sdcard/Download 2>&1 | tail -5 | tee -a "$LOG"
focus

say "--- paste the token once, then upload with the button above the field"
adb shell input tap 541 1428
sleep 2
if [ -n "$GH_TOKEN" ]; then
  # adb drops long text, so the token goes in in short pieces
  rest="$GH_TOKEN"
  while [ -n "$rest" ]; do
    piece=$(printf '%s' "$rest" | cut -c1-32)
    rest=$(printf '%s' "$rest" | cut -c33-)
    adb shell input text "$piece"
    sleep 0.4
  done
  say "typed the token in pieces"
else
  say "NO TOKEN IN THE ENVIRONMENT"
fi
sleep 2
shot 05-token-typed
adb shell input tap 541 1127
sleep 25
shot 06-uploaded
applog
say "--- crash trace, if any"
adb shell logcat -d 2>/dev/null | grep -A20 "FATAL EXCEPTION" | head -30 | tee -a "$LOG"

say "--- the asset on GitHub, checked from outside the app"
curl -s -H "Authorization: Bearer $GH_TOKEN" -H "Accept: application/vnd.github+json" \
  "https://api.github.com/repos/$REPO/releases/tags/captures" \
  | python3 -c 'import json,sys
try: data = json.load(sys.stdin)
except Exception: print("no release json"); raise SystemExit
print("release:", data.get("html_url"))
assets = data.get("assets") or []
if not assets: print("NO ASSETS")
for a in assets: print("asset:", a.get("name"), a.get("size"), a.get("browser_download_url"))' | tee -a "$LOG"
say "SUMMARY: done"
