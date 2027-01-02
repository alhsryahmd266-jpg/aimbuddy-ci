#!/usr/bin/env bash
# Runs the ncnn CPU benchmark inside the booted emulator.
set -euo pipefail

DEV=/data/local/tmp/ncnnbench
MODELS=/tmp/ncnnbench/models
RESULTS=/tmp/ncnnbench/results.txt
: > "$RESULTS"

echo "== device =="
adb shell getprop ro.product.cpu.abi
adb shell getprop ro.build.version.sdk
adb shell getprop ro.product.model
adb shell nproc
adb shell "grep -m1 -E 'model name|Hardware' /proc/cpuinfo" || true
adb shell "grep -m1 -o -E 'avx512[a-z]*|avx2|avx|sse4_2|neon' /proc/cpuinfo | tr '\\n' ' '" || true
echo ""

adb shell rm -rf "$DEV"
adb shell mkdir -p "$DEV"
adb push /tmp/ncnnbench/bench "$DEV/bench" >/dev/null
adb push /tmp/ncnnbench/libc++_shared.so "$DEV/libc++_shared.so" >/dev/null
for f in "$MODELS"/*.param "$MODELS"/*.bin; do adb push "$f" "$DEV/" >/dev/null; done
adb shell chmod 755 "$DEV/bench"
echo "== pushed =="
adb shell ls -l "$DEV"

run() {
  local param="$1" bin="$2" size="$3" th="$4" label="$5"
  adb shell "cd $DEV && LD_LIBRARY_PATH=. ./bench $param $bin $size $size $th 40 $label" | tee -a "$RESULTS"
}

echo "== settle =="
sleep 15
echo "== results =="
for th in 1 2 4 6; do run yolo11n-640.param yolo11n-640.bin 640 "$th" yolo11n-640; done
for th in 1 2 4 6; do run yolo11n-320.param yolo11n-320.bin 320 "$th" yolo11n-320; done
for th in 1 2 4 6; do run yolov8n-640.param yolov8n-640.bin 640 "$th" yolov8n-640; done
