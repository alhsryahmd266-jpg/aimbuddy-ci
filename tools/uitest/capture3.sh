#!/usr/bin/env bash
# Proves the whole capture app on the emulator: frames, the zip in Downloads, the one-time token field,
# and a real upload that ends with an asset URL.
set -uo pipefail
: "${GH_TOKEN:=}"
: "${UITEST_REPO:=alhsryahmd266-jpg/aimbuddy-ci}"
REPO="$UITEST_REPO"

OUT="${UITEST_OUT:-/tmp/uitest}"
APK="${UITEST_APK:-$OUT/app.apk}"
PKG="com.aimbuddy.capture"

mkdir -p "$OUT"
LOG="$OUT/report.txt"
: > "$LOG"
say() { echo "$@" | tee -a "$LOG"; }
say "token length: ${#GH_TOKEN}"
shot() { adb exec-out screencap -p > "$OUT/$1.png" 2>/dev/null; say "screenshot $1.png $(stat -c%s "$OUT/$1.png" 2>/dev/null || echo 0) bytes"; }
dump() {
  timeout 30 adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1
  timeout 30 adb shell cat /sdcard/ui.xml > "$OUT/$1.xml" 2>/dev/null
  say "dump $1.xml $(wc -c < "$OUT/$1.xml" 2>/dev/null || echo 0) bytes"
}
pick() {   # pick <regex-on-text-or-desc> <regex-on-class> <file>
  python3 - "$1" "$2" "$3" <<'PY'
import re, sys
text_rx, class_rx, path = sys.argv[1], sys.argv[2], sys.argv[3]
rx = re.compile(text_rx, re.I) if text_rx else None
crx = re.compile(class_rx, re.I) if class_rx else None
try:
    xml = open(path, encoding='utf-8', errors='ignore').read()
except OSError:
    sys.exit(0)
for m in re.finditer(r'<node[^>]*>', xml):
    tag = m.group(0)
    b = re.search(r'bounds="\[(-?\d+),(-?\d+)\]\[(-?\d+),(-?\d+)\]"', tag)
    if not b:
        continue
    if crx and not any(crx.search(v) for v in re.findall(r'class="([^"]*)"', tag)):
        continue
    vals = re.findall(r'(?:text|content-desc)="([^"]*)"', tag)
    if rx and not any(v and rx.search(v) for v in vals):
        continue
    print((int(b.group(1)) + int(b.group(3))) // 2, (int(b.group(2)) + int(b.group(4))) // 2)
    sys.exit(0)
PY
}
tap_re() {
  local regex="$1" label="$2" xy
  dump _last
  xy=$(pick "$regex" "" "$OUT/_last.xml")
  if [ -n "$xy" ]; then adb shell input tap $xy; say "tapped $label at $xy"; sleep 2; return 0; fi
  say "not on screen by text: $label"
  return 1
}
tap_class() {
  local cls="$1" label="$2" xy
  dump _last
  xy=$(pick "" "$cls" "$OUT/_last.xml")
  if [ -n "$xy" ]; then adb shell input tap $xy; say "tapped $label at $xy"; sleep 1; return 0; fi
  say "not on screen by class: $label"
  return 1
}

adb start-server >/dev/null 2>&1 || true
adb install -r -g "$APK" 2>&1 | tail -2 | tee -a "$LOG"
adb shell pm clear "$PKG" >/dev/null 2>&1 && say "app data cleared"
adb shell appops set "$PKG" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1 && say "overlay allowed"
adb shell appops set "$PKG" PROJECT_MEDIA allow >/dev/null 2>&1 || true
adb logcat -c >/dev/null 2>&1 || true

say "--- 1. record a short session"
adb shell am start -W -n "$PKG/.MainActivity" 2>&1 | tail -1 | tee -a "$LOG"
sleep 5
shot 01-app
if ! tap_re 'ابدأ التصوير' 'start'; then adb shell input tap 541 1844; say "tapped start at 541,976"; fi
sleep 3
shot 01b-consent
dump 01b-consent
if tap_re 'ابدأ الآن|بدء الآن|Start now|السماح|Allow|Start' 'consent'; then say "consent answered by its text"; else
  say "the consent dialog was not found by text; tapping where it answered in earlier runs"
  adb shell input tap 858 1516
fi
sleep 3
say "--- crash check after the start tap"
adb shell logcat -d 2>/dev/null | grep -A20 "FATAL EXCEPTION" | head -30 | tee -a "$LOG"
say "--- what the app says after the start tap"
adb shell logcat -d 2>/dev/null | grep -iE "CaptureService|FrameRecorder|MediaProjection|aimbuddy.capture" | tail -12 | tee -a "$LOG"
adb shell dumpsys media_projection 2>/dev/null | head -12 | tee -a "$LOG"
sleep 10
shot 02-capturing
if ! tap_re 'أوقف التصوير' 'stop'; then adb shell input tap 541 1844; say "tapped stop at 541,976"; fi
sleep 3
shot 03-stopped
adb shell logcat -d 2>/dev/null | grep -E 'FrameRecorder' | tail -4 | tee -a "$LOG"

say "--- 2. collect into the public Downloads folder"
if ! tap_re 'اجمعها في ملف واحد' 'collect'; then adb shell input tap 541 2010; say "tapped collect at 541,2010"; fi
sleep 8
shot 04-collected
say "--- crash check after collect"
adb shell logcat -d 2>/dev/null | grep -A30 "FATAL EXCEPTION" | head -45 | tee -a "$LOG"
say "--- Downloads now holds:"
adb shell ls -l /sdcard/Download 2>&1 | tail -6 | tee -a "$LOG"

say "--- 2b. close the share sheet the collect button opened, if it is still up"
FOCUS=$(adb shell dumpsys window 2>/dev/null | grep -m1 mCurrentFocus)
say "focus before: $FOCUS"
case "$FOCUS" in
  *com.aimbuddy.capture*) say "the app already has the screen; no back press" ;;
  *) adb shell input keyevent 4; say "pressed back to close the sheet"; sleep 2 ;;
esac
sleep 2
shot 04b-share-closed
adb shell dumpsys window 2>/dev/null | grep mCurrentFocus | head -2 | tee -a "$LOG"

say "--- 3. paste the token once"
if ! tap_class 'android.widget.EditText' 'the token field'; then adb shell input tap 541 1078; say "tapped the token field at 541,1078"; fi
sleep 2
sleep 2
shot 05-field-focused
if [ -n "$GH_TOKEN" ]; then adb shell input text "$GH_TOKEN"; else say "NO TOKEN IN THE ENVIRONMENT"; fi
sleep 2
# The field's done key saves the token and puts the keyboard away, which is the flow on his phone too.
adb shell input keyevent 66
sleep 2
shot 05a-after-token
dump 05a-after-token
say "token state after typing:"; dump 05b-state
if ! tap_re 'احفظ الرمز' 'save the token'; then adb shell input tap 541 1387; say "tapped save at 541,1457"; fi
sleep 2
shot 05-token-saved

say "--- 4. upload"
if ! tap_re 'ارفع إلى GitHub' 'upload'; then adb shell input tap 541 1553; say "tapped upload at 541,1623"; fi
sleep 2
shot 06a-upload-started
sleep 25
shot 06-uploaded
say "--- what the app logged about the upload"
adb shell logcat -d 2>/dev/null | grep -E 'Uploader|Collect' | tail -8 | tee -a "$LOG"

say "--- 5. the asset on GitHub, checked from outside the app"
curl -s -H "Authorization: Bearer $GH_TOKEN" -H "Accept: application/vnd.github+json" \
  "https://api.github.com/repos/$REPO/releases/tags/captures" \
  | python3 -c 'import json,sys
try:
    data = json.load(sys.stdin)
except Exception:
    print("no release json"); raise SystemExit
assets = data.get("assets") or []
print("release:", data.get("html_url"))
if not assets:
    print("NO ASSETS")
for a in assets:
    print("asset:", a.get("name"), a.get("size"), a.get("browser_download_url"))' | tee -a "$LOG"

say "SUMMARY: done"
