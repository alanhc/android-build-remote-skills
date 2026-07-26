#!/usr/bin/env bash
# Start an AOSP build on the remote machine, detached from this SSH session.
#
# Usage:
#   build-remote.sh [--target aosp_shiba-bp1a-userdebug] [--device shiba]
#                   [--clean] [--jobs N] [--dry-run] [--yes]
#
#   --clean    run `m clean` first (throws away out/; adds 1-2h)
#   --dry-run  print exactly what would run on the remote, change nothing
#   --yes      skip the confirmation prompt
#
# Why detached: a full AOSP build runs 1-2 hours. A plain `ssh host "m"` dies
# the moment the laptop sleeps, the Wi-Fi flips, or Tailscale re-handshakes,
# and you lose the whole build with no log. setsid+nohup reparents the build to
# init so it survives, and everything goes to a log file this skill can poll.

source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CLEAN=0; DRYRUN=0; ASSUME_YES=0
while [ $# -gt 0 ]; do
  case "$1" in
    --target) LUNCH="$2"; shift 2 ;;
    --device) DEVICE="$2"; shift 2 ;;
    --jobs)   JOBS="$2"; shift 2 ;;
    --clean)  CLEAN=1; shift ;;
    --dry-run) DRYRUN=1; shift ;;
    --yes|-y) ASSUME_YES=1; shift ;;
    -h|--help) sed -n '2,20p' "$0" | sed 's/^# \?//'; exit 0 ;;
    *) die "unknown flag: $1" ;;
  esac
done
# DEVICE may have changed after arg parsing, so re-derive the dependent paths.
BUILD_LOG="$REMOTE_RUN_DIR/${DEVICE}-build.log"
BUILD_PID="$REMOTE_RUN_DIR/${DEVICE}-build.pid"
BUILD_RC="$REMOTE_RUN_DIR/${DEVICE}-build.rc"

require_remote

# Refuse to stack two builds on one out/ directory. Concurrent ninja runs on the
# same output tree corrupt it, and the second one usually fails in a way that
# looks like a source bug, which wastes a lot of time.
if rsh_soft "[ -f '$BUILD_PID' ] && kill -0 \$(cat '$BUILD_PID') 2>/dev/null && echo RUNNING" | grep -q RUNNING; then
  die "a build is already running on $REMOTE_HOST. Check it with build-status.sh, or stop it with build-status.sh --kill."
fi

# Note the `|| true` on these: under `set -e` a bare `[ cond ] && action` aborts
# the whole script when the condition is false, which silently swallowed
# --dry-run the first time this was run.
JOBS_ARG=""
if [ -n "$JOBS" ]; then JOBS_ARG=" -j$JOBS"; fi
CLEAN_STEP=""
if [ "$CLEAN" = 1 ]; then CLEAN_STEP="m clean"; fi

REMOTE_CMD="
set -o pipefail
mkdir -p '$REMOTE_RUN_DIR'
# The build records its own pid rather than the caller capturing \$!. setsid
# makes this shell a session leader, so \$\$ is also the process-group id, which
# is what --kill needs to take down the whole ninja tree.
echo \$\$ > '$BUILD_PID'
# Guarded: pointing CC_WRAPPER at a ccache that is not installed breaks every
# compile, so only opt in when the binary is actually there.
if [ '$USE_CCACHE' != false ] && [ -x '$CCACHE_EXEC' ]; then
  export USE_CCACHE='$USE_CCACHE'
  export CCACHE_EXEC='$CCACHE_EXEC'
  echo \"ccache: enabled via \$CCACHE_EXEC (\$(\$CCACHE_EXEC -s 2>/dev/null | awk -F': *' '/Cache size/{print \$2}'))\"
else
  echo 'ccache: disabled'
fi
cd '$REMOTE_AOSP'
rm -f '$BUILD_RC'
source build/envsetup.sh
lunch $LUNCH
$CLEAN_STEP
m$JOBS_ARG
echo \$? > '$BUILD_RC'
"

if [ "$DRYRUN" = 1 ]; then
  info "dry run — nothing was started. The remote would run, detached:"
  echo "$REMOTE_CMD"
  echo "log -> $BUILD_LOG"
  exit 0
fi

echo
info "about to start a build on $REMOTE_HOST"
printf '  tree   : %s\n  target : %s\n  clean  : %s\n  log    : %s\n' \
  "$REMOTE_AOSP" "$LUNCH" "$([ "$CLEAN" = 1 ] && echo yes || echo 'no (incremental)')" "$BUILD_LOG"
if [ "$CLEAN" = 1 ]; then warn "clean build discards out/ and takes 1-2h on this host"; fi
if [ "$ASSUME_YES" != 1 ]; then
  read -r -p "proceed? [y/N] " a; [ "$a" = y ] || [ "$a" = Y ] || die "aborted"
fi

# setsid detaches from the SSH session's process group; </dev/null keeps it from
# blocking on stdin once the connection goes away.
# Note the `;` rather than `&&` before setsid: with `&&`, the trailing `&`
# backgrounds the *whole* `mkdir && setsid` list, so anything after it races the
# mkdir and the pid file lands in a directory that does not exist yet.
rsh "mkdir -p '$REMOTE_RUN_DIR'; rm -f '$BUILD_PID' '$BUILD_RC'
setsid nohup bash -lc $(printf '%q' "$REMOTE_CMD") > '$BUILD_LOG' 2>&1 < /dev/null &
sleep 2
cat '$BUILD_PID' 2>/dev/null || echo '(build exited before recording a pid — check build-status.sh)'"

echo
info "build started detached. It keeps running if this Mac sleeps or drops off Tailscale."
echo "  watch : scripts/build-status.sh --follow"
echo "  poll  : scripts/build-status.sh"
