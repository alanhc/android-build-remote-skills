# Troubleshooting a remote AOSP build

## Contents
- [Connection and access](#connection-and-access)
- [Build never starts](#build-never-starts)
- [Build dies partway](#build-dies-partway)
- [Build fails with a compile error](#build-fails-with-a-compile-error)
- [Images are missing or wrong](#images-are-missing-or-wrong)
- [After flashing](#after-flashing)

---

## Connection and access

**`ssh` asks for a password.** Every script uses `BatchMode=yes`, so a prompt
means key auth is broken and the whole flow stalls. Fix the key rather than
switching to interactive SSH — a build started under an interactive session is
also more likely to be lost.

**`cannot reach ... over SSH`.** Check the tailnet first, since the host has no
public address:

```bash
tailscale status | grep your-build-host
tailscale ping your-build-host
```

`pong ... via <ip>:<port>` means a direct path; `via DERP` means relayed, which
still works but makes the multi-gigabyte rsync much slower.

**`repo: command not found` / `lunch: command not found`.** The command was not
run through a login shell. `repo` lives in `~/bin` and `envsetup.sh` only sets
up `lunch` inside a shell that sourced it. All helpers here use `bash -lc`;
match that if you run something by hand.

---

## Build never starts

**`a build is already running`.** Deliberate. Two ninja runs against one `out/`
corrupt it. Use `build-status.sh` to watch the existing one, or
`build-status.sh --kill` if it is stale.

**`release config '<x>' not found`.** The lunch target's middle segment must
match a file in `build/release/release_configs/`. On `android-15.0.0_r34` the
valid ones are `ap2a ap3a ap4a bp1a eng root trunk_staging user userdebug`.
`bp1a` is the one that corresponds to build id `BP1A.250505.005.B1`. Using a
release config that does not match the manifest tag produces a build that boots
but reports a confusing build id.

**Disk under 60G.** Even incremental builds churn tens of gigabytes of
intermediates. `du -sh ~/aosp/out` and clear old product outputs for devices
that are no longer being built.

---

## Build dies partway

**State `STOPPED without recording an exit code`.** The build process vanished
without `m` returning — almost always the OOM killer, or the host rebooted.
Confirm:

```bash
ssh <host> 'dmesg -T 2>/dev/null | grep -i "killed process" | tail -5; uptime'
```

With 62G of RAM the default job count is usually fine, but a memory-heavy target
plus other work on the box can tip it over. Retry with `--jobs 16`. An
incremental restart picks up almost everything already built, so this is cheap.

**The log stops but the state says RUNNING.** Normal. Some link and dexopt steps
produce no output for many minutes. Check the ninja counter is advancing across
two polls a few minutes apart before concluding anything is wrong.

**The SSH session dropped.** Irrelevant by design — the build is detached via
`setsid`. Reconnect and run `build-status.sh`.

---

## Build fails with a compile error

`build-status.sh --errors` pulls the `FAILED` / `error:` / `ninja: build
stopped` lines, which is much faster than reading a multi-hundred-megabyte log.

**Failures deep in `vendor/google_devices/`** usually mean the vendor blobs do
not match the manifest tag. The driver binaries have to come from the release
matching the build id being built — mixing a `BP1A` tree with blobs extracted
from a different release fails late and confusingly. Check what is present:

```bash
ssh <host> 'ls -d ~/aosp/vendor/google_devices/*/'
```

**A first failure after `repo sync`** is worth retrying once incrementally
before investigating; partially-synced projects produce spurious errors that a
second pass clears.

---

## Images are missing or wrong

**`fetch-images.sh` warns about missing images.** The build did not finish, or
finished for a different lunch target. Check `build-status.sh` reports SUCCESS
and that the build id in `out/target/product/<device>/system/build.prop` is the
expected one.

**The fetched fingerprint matches what is already on the phone.** The build
reproduced the existing output — the intended source change was not picked up,
or the tree is clean. `repo status` in the tree will say whether anything was
modified at all. Flashing an identical build wastes the flash cycle and makes it
look like the change had no effect.

**`super.img` vs the individual logical partitions.** This flow flashes
`super_empty.img` plus each logical partition separately, which is what the
flash skill expects. The monolithic `super.img` (~2.3G) is not needed and is
excluded by default.

---

## After flashing

Flashing itself is the `flash-pixel-aosp` skill's territory — including the
`fastboot flashall` dtbo slot-suffix bug, disabling verity for userdebug builds,
and verifying the launcher actually came up. Go there rather than debugging
fastboot from here.

One cross-cutting check worth doing from this side: after the phone boots,

```bash
adb shell getprop ro.build.fingerprint
```

should match the fingerprint `fetch-images.sh` printed. A mismatch means the
wrong slot was flashed or the flash did not take.
