---
name: flash-pixel-aosp
description: >-
  Flash a self-built AOSP or factory image onto a Pixel device via fastboot,
  reliably — by flashing each partition individually with an explicit slot
  suffix instead of `fastboot flashall`. Use this WHENEVER the user is flashing
  a Pixel / AOSP build and hits `fastboot flashall` failing at `dtbo` with
  "No such file or directory" / "partition size: 0", OR mentions 刷機 / flashing
  a Pixel (shiba/husky/ripcurrent/etc.), a userdebug/test-keys build that
  boot-loops on dm-verity, or flaky fastboot USB errors (e00002ed / usb_write
  failed) on macOS. Also use when they ask to verify a flashed device actually
  reached the home screen. Do NOT wait for the user to name this skill — if they
  say "幫我刷 <codename> image" or paste a failing `flashall`/`fastboot` log,
  trigger it.
---

# Flash a Pixel AOSP build via fastboot (flashall-free)

## Why this exists

`fastboot flashall` is the "official" one-shot flasher, but on recent Pixel
bootloaders + platform-tools it can fail deterministically at **`dtbo`**:

```
Warning: skip copying dtbo image avb footer (dtbo partition size: 0, ...)
Writing 'dtbo'   FAILED (remote: 'No such file or directory')
fastboot: error: Command failed
```

This is **not** a missing partition and **not** a broken image. The partition
table is complete (`fastboot getvar all` shows `dtbo_a`/`dtbo_b` with real
sizes). The bug is that `flashall` fails to append the **`_<slot>` suffix** for
`dtbo`, so it writes to a partition literally named `dtbo`, which the bootloader
doesn't have — it only knows `dtbo_a` / `dtbo_b`.

**The fix is simple: flash every partition yourself with an explicit slot
suffix** (`dtbo_b`, `boot_b`, …). Empirically `fastboot flash dtbo_b dtbo.img`
succeeds where `flashall` fails.

Two traps to avoid:
- **Do NOT "fix" it by flashing the bootloader.** Flashing `bootloader`/`radio`
  is the real brick risk, and it's unnecessary — the partitions already exist
  and `flashall` never flashes them either. Reuse the current bootloader.
- **Userdebug / test-keys builds need verity disabled.** They aren't
  release-signed, so dm-verity fails at boot and causes an infinite reboot loop.
  Flash vbmeta with `--disable-verity --disable-verification`.

## Prerequisites

- `fastboot` and `adb` installed (`brew install android-platform-tools` on macOS).
- Bootloader **unlocked** (`fastboot getvar unlocked` → `yes`). `flash-manual.sh`
  checks this and exits 5 if it is locked. If locked, the user must run
  `fastboot flashing unlock` by hand and confirm on the phone — it erases the
  device. Never auto-unlock.
- A **product-out directory** of raw images: `boot.img`, `init_boot.img`,
  `dtbo.img`, `vendor_boot.img`, `vbmeta*.img`, `super_empty.img`,
  `system.img`, `vendor.img`, `product.img`, etc. Factory zips and
  `*-img-*.zip` extract to this. AOSP builds live at
  `out/target/product/<codename>/`.

## Procedure

### 1. Confirm state before touching anything

```bash
fastboot devices                 # device present?
fastboot getvar product          # matches the build's codename?
fastboot getvar current-slot     # which slot you'll flash (usually b)
fastboot getvar unlocked         # must be yes
```

If `fastboot devices` shows the device but commands error with
`usb_read/usb_write failed status e00002ed` (macOS IOKit USB glitch), reset the
USB stack before continuing — run `scripts/usb-reset.sh` (reboots to Android,
then `adb reboot bootloader` to cleanly re-enumerate). Also prefer a known-good
data cable directly into the machine, no hub.

### 2. Flash (the easy way): run the bundled script

`scripts/flash-manual.sh` does the whole flashall-free sequence — physical
partitions with explicit slots, vbmeta with verity disabled, reboot to
fastbootd, super + logical partitions, optional wipe, reboot.

```bash
scripts/flash-manual.sh <PRODUCT_OUT_DIR>
# e.g. scripts/flash-manual.sh ~/shiba-aosp-images
```

That is the whole command for normal use. It keeps `/data`, targets the
device's current slot, and stops at a confirmation prompt showing exactly what
it is about to do. Add flags only when you mean them.

Before writing anything the script gates on two things and refuses to continue
if either fails:

- **Device identity** — `fastboot getvar product` must match `--codename`, or
  the `require board=` line in the product-out's `android-info.txt`. Mismatch
  exits 4 rather than writing one model's images to another. With neither
  source available the check can't run, and the confirmation prompt reports
  `identity: UNVERIFIED` instead of implying it passed.
- **Bootloader unlocked** — `fastboot getvar unlocked` must be `yes`; otherwise
  it exits 5 and prints the `fastboot flashing unlock` instructions. It never
  unlocks for you: unlocking erases the device and has to be confirmed on the
  phone by a human.

Flags: `--codename NAME` (assert the expected model), `--slot a|b` (default =
current-slot), `--wipe` (factory-reset `/data` — **destructive**, off by
default), `--keep-verity` (only for release-signed builds), `--yes` (skip the
prompt). Read the script header for details.

`--yes` removes the only human checkpoint in the flash path, so keep it out of
examples and shared runbooks — reach for it only in a loop you have already
reviewed once by hand.

### 3. Flash (the manual way): if you need to do it by hand

Bootloader mode — physical partitions, **always with the slot suffix** (`_b`):

```bash
cd <PRODUCT_OUT_DIR>
for p in boot init_boot dtbo vendor_boot vendor_kernel_boot pvmfw; do
  fastboot flash ${p}_b ${p}.img
done
# vbmeta: disable verity for userdebug/test-keys builds
for p in vbmeta vbmeta_system vbmeta_vendor; do
  fastboot --disable-verity --disable-verification flash ${p}_b ${p}.img
done
```

Dynamic partitions live inside `super` and can only be flashed from
**fastbootd** (userspace fastboot):

```bash
fastboot reboot fastboot                 # -> fastbootd
fastboot getvar is-userspace             # expect: yes
fastboot flash super super_empty.img     # reset dynamic partition metadata
for p in system system_ext system_dlkm vendor vendor_dlkm product; do
  fastboot flash ${p}_b ${p}.img
done
```

Wipe (optional) and reboot:

```bash
fastboot -w        # NORMAL noise: "File system type raw not supported" and
                   # "wipe task partition not found: cache" (Pixel 8+ has no
                   # cache partition; /data formats on first boot)
fastboot reboot
```

### 4. Verify it actually reached the home screen

`sys.boot_completed=1` is necessary but **not** proof the launcher rendered —
don't claim "it's at the home screen" from that alone. The real signal is that
the launcher is the **resumed (foreground) activity**. Run:

```bash
scripts/verify-boot.sh        # polls boot_completed AND ResumedActivity=launcher
```

Or by hand:

```bash
adb shell getprop sys.boot_completed                                  # 1
adb shell dumpsys activity activities | grep ResumedActivity          # ...launcher3/...QuickstepLauncher
adb shell dumpsys power | grep mWakefulness                           # Awake vs Dozing
```

Note `mWakefulness=Dozing` means the launcher is up but the **screen is dark** —
`adb shell input keyevent WAKEUP` to light it. Confirm the build with
`adb shell getprop ro.build.fingerprint`.

## Quick reference: partition → image → slot

| Image | Partition (flash target) | Where | Notes |
|-------|--------------------------|-------|-------|
| boot / init_boot / dtbo / vendor_boot / vendor_kernel_boot / pvmfw | `<name>_<slot>` | bootloader | explicit slot suffix |
| vbmeta / vbmeta_system / vbmeta_vendor | `<name>_<slot>` | bootloader | add `--disable-verity --disable-verification` for userdebug |
| super_empty | `super` | fastbootd | resets dynamic metadata |
| system / system_ext / system_dlkm / vendor / vendor_dlkm / product | `<name>_<slot>` | fastbootd | logical partitions |
| bootloader / radio | — | — | **skip** (brick risk, unnecessary) |
