#!/usr/bin/env bash
# verify-boot.sh — Verify a freshly-flashed device actually reached the home
# screen, not just "boot_completed".
#
# `sys.boot_completed=1` only proves the system finished booting — it is
# necessary but NOT sufficient proof the launcher rendered. The real signal is
# that the launcher is the resumed (foreground) activity. This script polls for
# both and also reports screen wakefulness (the launcher can be up while the
# screen is Dozing/dark).
#
# Usage: verify-boot.sh [max_seconds]   (default 600)

set -u
MAX="${1:-600}"

command -v adb >/dev/null || { echo "adb not on PATH"; exit 1; }

echo "Waiting up to ${MAX}s for boot + launcher..."
elapsed=0
while (( elapsed < MAX )); do
  state="$(adb get-state 2>/dev/null)"
  booted="$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')"
  resumed="$(adb shell dumpsys activity activities 2>/dev/null | grep -m1 -i 'ResumedActivity' | sed 's/^[[:space:]]*//')"
  echo "[${elapsed}s] state=${state:-none} boot_completed=${booted:-?}"

  if [[ "$booted" == "1" && "$resumed" == *"launcher"* ]]; then
    fp="$(adb shell getprop ro.build.fingerprint 2>/dev/null | tr -d '\r')"
    wake="$(adb shell dumpsys power 2>/dev/null | grep -m1 -o 'mWakefulness=[A-Za-z]*')"
    echo
    echo "✅ Home screen reached."
    echo "   resumed     : $resumed"
    echo "   $wake  (Dozing/Asleep => screen dark; 'adb shell input keyevent WAKEUP' to light it)"
    echo "   fingerprint : $fp"
    exit 0
  fi
  sleep 5
  (( elapsed += 5 ))
done

echo
echo "⚠️  Timed out. boot_completed=${booted:-?}. If it's 1 but no launcher, the"
echo "    build may be stuck before the launcher (check 'adb logcat' for crashes"
echo "    or a dm-verity boot loop — did you flash vbmeta with --disable-verity?)."
exit 2
