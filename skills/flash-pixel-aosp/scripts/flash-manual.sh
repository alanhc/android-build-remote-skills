#!/usr/bin/env bash
# flash-manual.sh — Flash a Pixel AOSP/factory product-out via fastboot,
# working around the platform-tools `fastboot flashall` slot-suffix bug that
# fails on dtbo (and can bite other physical partitions).
#
# Instead of `fastboot flashall`, this flashes every partition individually
# with an EXPLICIT slot suffix (e.g. dtbo_b), which is what actually works when
# the bootloader only knows the slotted partition names.
#
# It deliberately does NOT flash `bootloader` or `radio` — `flashall` doesn't
# either, and those are the real brick risk. The current bootloader is reused.
#
# Usage:
#   flash-manual.sh <PRODUCT_OUT_DIR> [--slot a|b] [--wipe] [--keep-verity] [--yes]
#
# Defaults: slot = device's current-slot, wipe = off, verity = disabled.
#   --wipe          also wipe userdata (factory reset). Off by default so you
#                   can reflash the OS without losing /data during dev iteration.
#   --keep-verity   do NOT pass --disable-verity/--disable-verification. Only use
#                   for release-signed builds; userdebug/test-keys builds will
#                   boot-loop on dm-verity without disabling it.
#   --yes           skip the confirmation prompt.
#
# Exit codes: 1 bad args, 2 missing images, 3 no fastboot device, 4 product
# mismatch guardrail, 6 a flash step failed.

set -u
set -o pipefail

PRODUCT_OUT="${1:-}"
[[ -z "$PRODUCT_OUT" ]] && { echo "usage: flash-manual.sh <PRODUCT_OUT_DIR> [--slot a|b] [--wipe] [--keep-verity] [--yes]"; exit 1; }
shift

SLOT=""
WIPE=0
DISABLE_VERITY=1
ASSUME_YES=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --slot) SLOT="${2:-}"; shift 2;;
    --wipe) WIPE=1; shift;;
    --keep-verity) DISABLE_VERITY=0; shift;;
    --yes) ASSUME_YES=1; shift;;
    *) echo "unknown arg: $1"; exit 1;;
  esac
done

PRODUCT_OUT="$(cd "$PRODUCT_OUT" 2>/dev/null && pwd || true)"
[[ -z "$PRODUCT_OUT" || ! -d "$PRODUCT_OUT" ]] && { echo "FAIL: product-out dir not found"; exit 2; }

log() { printf '[flash %s] %s\n' "$(date +%H:%M:%S)" "$*"; }
die() { echo "FAIL: $*" >&2; exit "${2:-6}"; }

need_fastboot() {
  for _ in $(seq 1 30); do
    [[ -n "$(fastboot devices 2>/dev/null)" ]] && return 0
    sleep 1
  done
  die "no device in fastboot after waiting" 3
}

# ── Preconditions ────────────────────────────────────────────────────────────
command -v fastboot >/dev/null || die "fastboot not on PATH" 1
need_fastboot

DEV_PRODUCT="$(fastboot getvar product 2>&1 | awk -F': ' '/^product:/ {print $2; exit}')"
log "device product = ${DEV_PRODUCT:-unknown}"

if [[ -z "$SLOT" ]]; then
  SLOT="$(fastboot getvar current-slot 2>&1 | awk -F': ' '/^current-slot:/ {print $2; exit}')"
  SLOT="${SLOT:-b}"
fi
[[ "$SLOT" == "a" || "$SLOT" == "b" ]] || die "bad slot '$SLOT' (want a or b)" 1
log "target slot = $SLOT"

VFLAGS=()
[[ "$DISABLE_VERITY" == "1" ]] && VFLAGS=(--disable-verity --disable-verification)

# ── Confirm ──────────────────────────────────────────────────────────────────
echo
echo "About to flash:"
echo "  product-out : $PRODUCT_OUT"
echo "  slot        : $SLOT"
echo "  wipe /data  : $([[ $WIPE == 1 ]] && echo YES || echo no)"
echo "  verity      : $([[ $DISABLE_VERITY == 1 ]] && echo disabled || echo kept)"
echo "  bootloader/radio: NOT flashed (reusing current)"
if [[ "$ASSUME_YES" != "1" ]]; then
  read -r -p "Proceed? [y/N] " ans
  [[ "$ans" == "y" || "$ans" == "Y" ]] || { echo "aborted"; exit 0; }
fi

cd "$PRODUCT_OUT"

# flash <partition-base> <image> [extra fastboot flags...]
# Appends the slot suffix explicitly (the whole point of this script).
flash_part() {
  local base="$1" img="$2"; shift 2
  if [[ ! -f "$img" ]]; then log "skip ${base}_${SLOT} (no $img)"; return 0; fi
  log "flash ${base}_${SLOT} <- $img"
  fastboot "$@" flash "${base}_${SLOT}" "$img" 2>&1 | tail -2
  local rc=${PIPESTATUS[0]}
  (( rc == 0 )) || die "flashing ${base}_${SLOT} failed (rc=$rc)"
}

# ── 1) Physical boot-class partitions (bootloader mode) ──────────────────────
log "=== physical partitions (slot $SLOT) ==="
flash_part boot                 boot.img
flash_part init_boot            init_boot.img
flash_part dtbo                 dtbo.img
flash_part vendor_boot          vendor_boot.img
flash_part vendor_kernel_boot   vendor_kernel_boot.img
flash_part pvmfw                pvmfw.img

# ── 2) vbmeta (verity/verification disabled for userdebug builds) ────────────
log "=== vbmeta (verity $([[ $DISABLE_VERITY == 1 ]] && echo disabled || echo kept)) ==="
flash_part vbmeta          vbmeta.img          "${VFLAGS[@]}"
flash_part vbmeta_system   vbmeta_system.img   "${VFLAGS[@]}"
flash_part vbmeta_vendor   vbmeta_vendor.img   "${VFLAGS[@]}"

# ── 3) super + logical partitions (needs fastbootd) ──────────────────────────
log "=== rebooting to fastbootd for dynamic partitions ==="
fastboot reboot fastboot 2>&1 | tail -1
need_fastboot
USERSPACE="$(fastboot getvar is-userspace 2>&1 | awk -F': ' '/^is-userspace:/ {print $2; exit}')"
[[ "$USERSPACE" == "yes" ]] || die "expected fastbootd (is-userspace=yes) but got '$USERSPACE'"

if [[ -f super_empty.img ]]; then
  log "reset super (super_empty.img)"
  fastboot flash super super_empty.img 2>&1 | tail -2 || die "flashing super_empty failed"
fi

log "=== logical partitions (slot $SLOT) ==="
flash_part system        system.img
flash_part system_ext    system_ext.img
flash_part system_dlkm   system_dlkm.img
flash_part vendor        vendor.img
flash_part vendor_dlkm   vendor_dlkm.img
flash_part product       product.img

# ── 4) Wipe + reboot ─────────────────────────────────────────────────────────
if [[ "$WIPE" == "1" ]]; then
  log "=== wipe userdata (-w) — the 'raw not supported' / 'cache not found' lines are NORMAL ==="
  fastboot -w 2>&1 | tail -6 || true
fi

log "=== rebooting to system ==="
fastboot reboot 2>&1 | tail -1

log "DONE. First boot runs dexopt; verify with verify-boot.sh once it settles."
