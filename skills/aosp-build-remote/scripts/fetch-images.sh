#!/usr/bin/env bash
# Pull the flashable images from the remote build machine to this Mac.
#
# Usage: fetch-images.sh [--device shiba] [--dest DIR] [--dry-run] [--all]
#
#   --all      also copy the images this flow never flashes (bootloader, radio,
#              super.img, *-debug, *-test-harness) — ~2.5G extra
#   --dry-run  show what rsync would transfer without writing anything
#
# Only the partitions the flash step actually writes are copied. out/ is ~13G
# but a flashable set is ~3.5G, and pulling bootloader.img/radio.img is worse
# than useless: flashing those is the real brick risk and the flash flow
# deliberately skips them.

source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

DRYRUN=""; ALL=0
while [ $# -gt 0 ]; do
  case "$1" in
    --device) DEVICE="$2"; shift 2 ;;
    --dest) LOCAL_IMAGE_DIR="$2"; shift 2 ;;
    --dry-run|-n) DRYRUN="--dry-run"; shift ;;
    --all) ALL=1; shift ;;
    -h|--help) sed -n '2,14p' "$0" | sed 's/^# \?//'; exit 0 ;;
    *) die "unknown flag: $1" ;;
  esac
done
PRODUCT_OUT="$REMOTE_AOSP/out/target/product/$DEVICE"

require_remote

# Exactly what the flash step writes: bootloader-mode partitions, vbmeta, then
# super_empty + the logical partitions flashed from fastbootd.
IMAGES=(boot init_boot dtbo vendor_boot vendor_kernel_boot pvmfw
        vbmeta vbmeta_system vbmeta_vendor
        super_empty system system_ext system_dlkm vendor vendor_dlkm product)

INCLUDES=()
if [ "$ALL" = 1 ]; then
  INCLUDES=(--include='*.img')
else
  for i in "${IMAGES[@]}"; do INCLUDES+=(--include="${i}.img"); done
fi
INCLUDES+=(--include='android-info.txt')

info "checking the remote build is complete before copying"
missing=$(rsh_soft "
  cd '$PRODUCT_OUT' 2>/dev/null || { echo 'NO_OUT'; exit 0; }
  for i in ${IMAGES[*]}; do [ -f \"\$i.img\" ] || echo \"\$i.img\"; done
")
case "$missing" in
  NO_OUT) die "no build output at $PRODUCT_OUT — run build-remote.sh first" ;;
  "") info "all $((${#IMAGES[@]})) required images present" ;;
  *) warn "missing on the remote:"; echo "$missing" | sed 's/^/    /'
     warn "the build may be incomplete or still running (build-status.sh)" ;;
esac

# In an AOSP tree the property inside system/build.prop is
# ro.system.build.fingerprint; ro.build.fingerprint is only assembled on device.
# Check both so this doesn't silently report "unknown".
bid=$(rsh_soft "grep -m1 '^ro.build.id=' '$PRODUCT_OUT/system/build.prop' 2>/dev/null | cut -d= -f2")
fp=$(rsh_soft "grep -m1 -E '^ro\.(system\.)?build\.fingerprint=' '$PRODUCT_OUT/system/build.prop' 2>/dev/null | cut -d= -f2-")
info "remote build id : ${bid:-unknown}"
info "fingerprint     : ${fp:-unknown}"

mkdir -p "$LOCAL_IMAGE_DIR"
info "rsync -> $LOCAL_IMAGE_DIR"
rsync -avP --human-readable $DRYRUN \
  "${INCLUDES[@]}" --exclude='*' \
  "$REMOTE_HOST:$PRODUCT_OUT/" "$LOCAL_IMAGE_DIR/"

if [ -n "$DRYRUN" ]; then info "dry run — nothing written"; exit 0; fi

echo
info "done. Local set:"
du -sh "$LOCAL_IMAGE_DIR"
ls -1 "$LOCAL_IMAGE_DIR"/*.img 2>/dev/null | wc -l | xargs printf '  %s .img files\n'
echo
info "next: flashing is USB-only and must run from this Mac."
echo "  the flash-pixel-aosp skill handles it:"
echo "    adb reboot bootloader"
echo "    ~/.claude/skills/flash-pixel-aosp/scripts/flash-manual.sh $LOCAL_IMAGE_DIR"
echo "  (keeps /data; add --wipe only if you mean to factory-reset the device)"
