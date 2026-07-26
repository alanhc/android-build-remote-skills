#!/usr/bin/env bash
# Report on the detached remote build. Read-only unless --kill is passed.
#
# Usage:
#   build-status.sh              one-shot status + last 20 log lines
#   build-status.sh --follow     stream the log until the build ends
#   build-status.sh --tail N     last N log lines
#   build-status.sh --errors     just the error/failure lines
#   build-status.sh --kill       stop the running build
#
# A build survives SSH drops, so "no output for a while" is normal — check
# progress by the ninja counter in the log, not by whether the connection is up.

source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

MODE=status; N=20
while [ $# -gt 0 ]; do
  case "$1" in
    --follow|-f) MODE=follow; shift ;;
    --tail) N="$2"; MODE=tail; shift 2 ;;
    --errors) MODE=errors; shift ;;
    --kill) MODE=kill; shift ;;
    --device) DEVICE="$2"; shift 2 ;;
    -h|--help) sed -n '2,14p' "$0" | sed 's/^# \?//'; exit 0 ;;
    *) die "unknown flag: $1" ;;
  esac
done
BUILD_LOG="$REMOTE_RUN_DIR/${DEVICE}-build.log"
BUILD_PID="$REMOTE_RUN_DIR/${DEVICE}-build.pid"
BUILD_RC="$REMOTE_RUN_DIR/${DEVICE}-build.rc"

require_remote

case "$MODE" in
  follow)
    info "streaming $BUILD_LOG (ctrl-c to stop watching — the build keeps going)"
    ssh -o BatchMode=yes "$REMOTE_HOST" "tail -f -n 40 '$BUILD_LOG'"
    ;;
  kill)
    rsh_soft "pid=\$(cat '$BUILD_PID' 2>/dev/null); [ -n \"\$pid\" ] && kill -TERM -\$pid 2>/dev/null; sleep 2; kill -KILL -\$pid 2>/dev/null; echo killed \$pid"
    warn "out/ may be in a partial state; the next incremental build will fix it up."
    ;;
  errors)
    rsh_soft "grep -nE 'FAILED|error:|ninja: build stopped|No such file' '$BUILD_LOG' 2>/dev/null | tail -40 || echo 'no error lines'"
    ;;
  tail)
    rsh_soft "tail -n $N '$BUILD_LOG' 2>/dev/null || echo 'no log yet'"
    ;;
  status)
    rsh_soft "
      if [ ! -f '$BUILD_LOG' ]; then echo 'state    : no build has been started for $DEVICE'; exit 0; fi
      if [ -f '$BUILD_PID' ] && kill -0 \$(cat '$BUILD_PID') 2>/dev/null; then
        echo \"state    : RUNNING (pid \$(cat '$BUILD_PID'))\"
      elif [ -f '$BUILD_RC' ]; then
        rc=\$(cat '$BUILD_RC')
        [ \"\$rc\" = 0 ] && echo 'state    : SUCCESS' || echo \"state    : FAILED (exit \$rc)\"
      else
        echo 'state    : STOPPED without recording an exit code (killed, OOM, or host reboot)'
      fi
      echo \"started  : \$(stat -c %y '$BUILD_LOG' 2>/dev/null | cut -d. -f1)\"
      echo \"log size : \$(du -h '$BUILD_LOG' 2>/dev/null | cut -f1)\"
      prog=\$(grep -oE '^\[ *[0-9]+% [0-9]+/[0-9]+\]' '$BUILD_LOG' 2>/dev/null | tail -1)
      [ -n \"\$prog\" ] && echo \"progress : \$prog\"
      echo; echo '--- last 20 lines ---'; tail -20 '$BUILD_LOG'
    "
    ;;
esac
