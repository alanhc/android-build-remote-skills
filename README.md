# android-build-remote-skills

Claude Code skills for the full self-built Android loop when the compiler and
the phone live on different machines: **build AOSP on a remote Linux box, pull
the images back to a laptop, flash a Pixel over USB.**

```
  laptop (Claude Code)          remote Linux                 Pixel
        │                            │                         │
        │──ssh (Tailscale)──────────▶│   ~/aosp   m -j28       │
        │◀──────rsync *.img──────────│                         │
        │──────────────── fastboot over USB ─────────────────▶ │
```

The split is the whole point. `adb` is a client/server protocol and can be
tunnelled to the build machine; **`fastboot` talks straight to a USB endpoint
and cannot be forwarded**, so flashing always runs where the phone is plugged
in. These two skills own the two halves.

## Skills

| Skill | Does |
|---|---|
| [`aosp-build-remote`](skills/aosp-build-remote) | Preflight the build host, start a **detached** build that survives SSH drops, poll it, rsync back only the images that get flashed |
| [`flash-pixel-aosp`](skills/flash-pixel-aosp) | Flash a Pixel without `fastboot flashall` — works around the `dtbo` slot-suffix bug, disables verity for userdebug builds, verifies the launcher actually came up |

`flash-pixel-aosp` is mirrored here so a clone gives you the complete flow. Its
canonical home is [alanhc/android-flash-skills](https://github.com/alanhc/android-flash-skills).

## Install

```bash
git clone git@github.com:alanhc/android-build-remote-skills.git
ln -s "$PWD/android-build-remote-skills/skills/aosp-build-remote" ~/.claude/skills/
ln -s "$PWD/android-build-remote-skills/skills/flash-pixel-aosp"  ~/.claude/skills/
```

Then edit `skills/aosp-build-remote/config.env` — it ships with placeholders:

```bash
REMOTE_HOST="${REMOTE_HOST:-you@your-build-host}"
REMOTE_AOSP="${REMOTE_AOSP:-/path/to/aosp}"
DEVICE="${DEVICE:-shiba}"
LUNCH="${LUNCH:-aosp_shiba-bp1a-userdebug}"
```

Every value is also overridable per-invocation (`--device husky`,
`REMOTE_HOST=... scripts/check-env.sh`), so you only edit the file when you
permanently switch machines.

## Requirements

- SSH **key** auth to the build host. Every script runs `ssh -o BatchMode=yes`,
  so a password prompt is a failure, not a question to answer.
- `fastboot` / `adb` on the laptop (`brew install android-platform-tools`).
- An unlocked bootloader on the phone.

## Usage

```bash
cd skills/aosp-build-remote

scripts/check-env.sh                 # read-only preflight, safe any time
scripts/build-remote.sh --dry-run    # show the remote command, change nothing
scripts/build-remote.sh              # start a detached incremental build
scripts/build-status.sh --follow     # stream the log
scripts/fetch-images.sh              # rsync ~3.5G of flashable images back

adb reboot bootloader
../flash-pixel-aosp/scripts/flash-manual.sh ~/shiba-aosp-images   # keeps /data
```

## Two things worth knowing

**Builds run detached.** A full AOSP build is one to two hours. `ssh host "m"`
dies the moment the laptop sleeps or the network flips, taking the build with it
and leaving no log. `build-remote.sh` uses `setsid nohup`, so the build reparents
to init and streams to a log a later session can pick up. It also refuses to
start a second build against the same `out/`, because concurrent `ninja` runs
corrupt it and the failure surfaces later as what looks like a source bug.

**`fetch-images.sh` deliberately skips `bootloader.img` and `radio.img`.** `out/`
is ~13G; a flashable set is ~3.5G. Flashing the bootloader or radio is the real
brick risk, it is unnecessary, and `flashall` never does it either.

## Sharing adb with the build machine

If the build host also needs to reach the phone (logcat, install, testing), do
not expose the laptop's adb server with `adb -a`. adb has no authentication and
cannot bind to a single interface, so `-a` publishes full device control to
every network the laptop is on. Open a reverse tunnel from the laptop instead —
it adds no listening port to the laptop at all:

```bash
ssh -o ExitOnForwardFailure=yes -f -N -R 5038:127.0.0.1:5037 you@your-build-host
# on the build machine:
export ADB_SERVER_SOCKET=tcp:127.0.0.1:5038
adb devices
```

Port 5038 rather than 5037 because the build machine usually runs its own adb
server already.

## License

MIT
