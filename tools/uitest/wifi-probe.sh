#!/usr/bin/env bash
# Probe run: can this emulator offer Shizuku its "Start via Wireless debugging" route?
# Nothing here touches the aim app. It answers three questions:
#   1. does the emulator's virtual Wi-Fi come up and get an address,
#   2. does turning on wireless debugging open the pairing port,
#   3. can the host reach that port through an adb forward, which is what `adb pair` needs.
set -uo pipefail
OUT="${UITEST_OUT:-/tmp/uitest}"
mkdir -p "$OUT"
LOG="$OUT/report.txt"; : > "$LOG"
say() { echo "$@" | tee -a "$LOG"; }

adb start-server >/dev/null 2>&1 || true
adb root >/dev/null 2>&1 || true
adb wait-for-device
sleep 3
say "model: $(adb shell getprop ro.product.model | tr -d '\r')  sdk: $(adb shell getprop ro.build.version.sdk | tr -d '\r')"

say "wifi enable: $(adb shell svc wifi enable 2>&1 | tr -d '\r' | tr '\n' ' ')"
sleep 15
say "wlan0: $(adb shell 'ip addr show wlan0 2>&1' | tr -d '\r' | tr '\n' ' ')"
say "wifi state: $(adb shell 'dumpsys wifi 2>/dev/null | head -40' | tr -d '\r' | grep -iE 'Wi-Fi is|current SSID|mWifiInfo' | tr '\n' ' ')"

say "adb_wifi_enabled before: $(adb shell settings get global adb_wifi_enabled | tr -d '\r')"
adb shell settings put global adb_wifi_enabled 1
sleep 12
say "adb_wifi_enabled after: $(adb shell settings get global adb_wifi_enabled | tr -d '\r')"
say "service.adb.tcp.port: $(adb shell getprop service.adb.tcp.port | tr -d '\r')"
say "adb tcp ports: $(adb shell getprop | grep -i 'adb.tcp' | tr -d '\r' | tr '\n' ' ')"
say "listening sockets: $(adb shell 'netstat -ltn 2>/dev/null | head -30' | tr -d '\r' | tr '\n' ' ')"
adb exec-out screencap -p > "$OUT/wifi-1.png" 2>/dev/null

# the wireless debugging screen itself
adb shell am start -a android.settings.APPLICATION_DEVELOPMENT_SETTINGS >/dev/null 2>&1
sleep 6
adb exec-out screencap -p > "$OUT/wifi-2.png" 2>/dev/null
adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1
adb shell cat /sdcard/ui.xml > "$OUT/wifi-2.xml" 2>/dev/null
say "dev settings text nodes:"
grep -o 'text="[^"]*"' "$OUT/wifi-2.xml" 2>/dev/null | sed 's/text="//; s/"$//' | grep -v '^$' | head -40 | tee -a "$LOG"

# try to reach a pairing port from the host through a forward
for port in 37000 37100 37200 37899 37999 40000; do
  if adb shell "netstat -ltn 2>/dev/null | grep -q ':$port '" 2>/dev/null; then
    say "device is listening on $port"
    adb forward "tcp:$port" "tcp:$port" >/dev/null 2>&1 && say "forwarded $port"
  fi
done
say "forwards: $(adb forward --list 2>&1 | tr -d '\r' | tr '\n' ' ')"
adb exec-out screencap -p > "$OUT/wifi-3.png" 2>/dev/null
say "SUMMARY: wifi probe done"
