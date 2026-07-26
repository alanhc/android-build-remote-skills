#!/usr/bin/env bash
# usb-reset.sh — Recover from flaky fastboot USB on macOS.
#
# Symptom: `fastboot devices` lists the device, but commands fail with
#   usb_read/usb_write failed with status e00002ed (or e00002d8 / e00002c0)
# These are macOS IOKit USB I/O errors. The cleanest fix is to bounce the USB
# stack: reboot the device to Android, then re-enter bootloader from adb.
#
# Prereq: the bootloader must be UNLOCKED and the OS bootable. If the device
# can't boot Android (e.g. mid-failed-flash), fix the flash first instead.
#
# Usage: usb-reset.sh

set -u
command -v fastboot >/dev/null || { echo "fastboot not on PATH"; exit 1; }
command -v adb >/dev/null || { echo "adb not on PATH"; exit 1; }

echo "1) killing adb server (a stale server can hold the USB interface)"
adb kill-server 2>/dev/null

echo "2) rebooting device from bootloader to Android"
fastboot reboot 2>&1 | tail -1

echo "3) waiting for Android (adb)"
for _ in $(seq 1 60); do
  [[ "$(adb get-state 2>/dev/null)" == "device" ]] && break
  sleep 2
done
[[ "$(adb get-state 2>/dev/null)" == "device" ]] || { echo "device did not come up in adb"; exit 2; }

echo "4) re-entering bootloader cleanly via adb"
adb reboot bootloader

echo "5) waiting for fastboot"
for _ in $(seq 1 30); do
  [[ -n "$(fastboot devices 2>/dev/null)" ]] && break
  sleep 1
done

echo "6) sanity check: getvar product"
fastboot getvar product 2>&1 | grep -m1 product || { echo "USB still not healthy — try a different cable/port, avoid hubs"; exit 3; }
echo "USB looks healthy again."
