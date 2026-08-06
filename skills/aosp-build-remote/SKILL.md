---
name: aosp-build-remote
description: Build AOSP on a remote Linux machine over SSH/Tailscale, then pull the images back to this Mac for flashing. Use this WHENEVER the user wants to compile AOSP / Android for a Pixel (shiba, husky, ripcurrent, etc.) on a build server rather than locally — phrasings like "幫我編譯 AOSP", "在遠端那台編 shiba", "build machine 上編一版", "遠端 build 跑到哪了", "把編好的 image 抓回來", or naming an AOSP tag/build id (android-15.0.0_r34, BP1A.250505.005.B1) together with a build server. Also use when a remote AOSP build needs to be started detached, polled, resumed after a disconnect, or diagnosed; and when deciding which images to copy back before flashing. Do NOT wait for the user to name this skill. For the flashing step itself, hand off to the flash-pixel-aosp skill — fastboot cannot run over the network.
---

# Remote AOSP build → local flash

## The shape of the problem

Three machines, and the split between them is the whole point:

```
  this Mac                    remote Linux              the phone
  (Claude Code)               (28c / 62G / 1.3T)        (Pixel 8, USB)
      │                             │                        │
      │──ssh over Tailscale────────▶│  ~/aosp   m -j28       │
      │◀─────rsync *.img────────────│                        │
      │──────────────────── fastboot over USB ──────────────▶│
```

`adb` is a client/server protocol and can be tunnelled. **`fastboot` talks
straight to a USB endpoint and cannot be forwarded**, so flashing always runs
on the machine the phone is plugged into. Never try to flash from the build
server; if the user asks, explain this rather than hunting for a workaround
(usbip is not viable on macOS and a dropped link mid-flash bricks the device).

## Defaults

`config.env` holds the environment. Read it before doing anything so you report
real values rather than guesses:

| Setting | Default |
|---|---|
| `REMOTE_HOST` | `you@your-build-host` — any Linux box reachable over SSH with key auth |
| `REMOTE_AOSP` | `/path/to/aosp` — the tree root containing `.repo` |
| `DEVICE` / `LUNCH` | `shiba` / `aosp_shiba-bp1a-userdebug` |
| `LOCAL_IMAGE_DIR` | `~/shiba-aosp-images` |

Override by exporting the variable or passing the matching flag — every script
takes `--device`, and the build takes `--target`. Only edit `config.env` when
the user permanently changes machines.

## Workflow

### 1. Preflight (always, it is cheap and read-only)

```bash
scripts/check-env.sh
```

Reports cores/RAM/disk, toolchain, manifest tag, vendor blobs, whether the tree
has local modifications, whether the lunch release config exists, what the
previous `out/` contains, and whether a build is already in flight. Lines
prefixed `FAIL:` block a build; `NOTE:` lines are advisory.

Two results deserve a comment to the user rather than silence:

- **Tree clean and `out/` already holds the target build id.** Rebuilding
  reproduces what is already there. Ask what they intend to change before
  spending an hour of machine time — often they actually want `fetch-images.sh`
  on the existing output.
- **Vendor blobs missing.** The build runs for a long time and then fails late.
  Google's driver binaries for the matching build id have to be extracted into
  the tree first.

### 2. Build — detached, always

```bash
scripts/build-remote.sh                 # incremental
scripts/build-remote.sh --clean         # discards out/, 1-2h on this host
scripts/build-remote.sh --dry-run       # show the remote command, change nothing
```

Do not run `ssh host "m"` yourself. A full build is one to two hours; a plain
SSH command dies when the Mac sleeps, the Wi-Fi flips, or Tailscale
re-handshakes, and takes the build with it and leaves no log. The script uses
`setsid nohup`, so the build reparents to init, survives every one of those, and
streams to a log a later session can pick up. (This host has no `tmux`; `screen`
and `systemd-run` exist if you ever need an interactive alternative.)

The script refuses to start a second build while one is running. Two `ninja`
runs against one `out/` corrupt it, and the failure surfaces later as what looks
like a source bug.

### 3. Poll

```bash
scripts/build-status.sh            # state + progress + last 20 lines
scripts/build-status.sh --follow   # stream
scripts/build-status.sh --errors   # just the failure lines
scripts/build-status.sh --kill     # stop it
```

Because the build is detached, a quiet connection means nothing. Judge progress
by the ninja counter (`[ 42% 1234/5678]`) in the log, not by liveness of SSH.
Long-running builds are a good fit for a background poll rather than blocking.

### 4. Fetch images

```bash
scripts/fetch-images.sh             # ~3.5G, only what gets flashed
scripts/fetch-images.sh --dry-run
scripts/fetch-images.sh --all       # +2.5G of images this flow never writes
```

`out/` is ~13G; a flashable set is ~3.5G. The default copies only the partitions
the flash step writes and deliberately leaves out `bootloader.img` and
`radio.img` — flashing those is the actual brick risk and the flash flow skips
them on purpose. The script verifies every required image exists and prints the
remote build id and fingerprint first, which is how you catch "I fetched a
half-finished build" before flashing it.

### 5. Flash — hand off

Flashing is a separate skill with its own hard-won details (the `flashall` dtbo
slot-suffix bug, disabling verity for userdebug builds, fastbootd for logical
partitions). Do not reimplement it here:

```bash
adb reboot bootloader
~/.claude/skills/flash-pixel-aosp/scripts/flash-manual.sh ~/shiba-aosp-images
```

No `--wipe`: the flash skill preserves `/data` by default, which is what the
build→flash iteration loop wants. `--wipe` factory-resets the device and is the
user's call to make, not a default to inherit from a handoff snippet. The flash
script stops at a confirmation prompt before writing anything either way.

Before flashing, compare the fetched build against what is on the phone
(`adb shell getprop ro.build.fingerprint`). Identical fingerprints usually mean
the build did not pick up the user's change, which is worth flagging.

## Remote access notes

SSH to the build machine uses key auth and needs no password — every script
runs `ssh -o BatchMode=yes`, so a password prompt means something broke rather
than something to answer. Commands run through `bash -lc` because `repo` lives
in `~/bin` and `envsetup.sh` only makes sense in a login shell.

If the user also wants the build machine to reach the phone (logcat, install,
testing), do not expose the Mac's adb server with `adb -a` — adb has no
authentication and cannot bind to a single interface, so `-a` publishes full
device control to every network the Mac is on. Open a reverse tunnel from the
Mac instead, which adds no listening port to the Mac at all:

```bash
ssh -o ExitOnForwardFailure=yes -f -N -R 5038:127.0.0.1:5037 you@your-build-host
# on the build machine:  export ADB_SERVER_SOCKET=tcp:127.0.0.1:5038
```

Port 5038 because the build machine already runs its own adb server on 5037.

## Troubleshooting

`references/troubleshooting.md` covers build failures, disconnects, disk
exhaustion, vendor blob mismatches, and lunch/release-config errors. Read it
when a build fails rather than guessing at the cause.
