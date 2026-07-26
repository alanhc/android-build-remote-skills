#!/usr/bin/env bash
# Shared helpers. Source this, don't execute it.

set -euo pipefail

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../config.env
source "$SKILL_DIR/config.env"

# The remote build is driven through a login shell because AOSP's envsetup.sh
# and the user's PATH (repo lives in ~/bin) only exist there. Without -l you get
# "repo: command not found" and a very confusing failure.
rsh() { ssh -o BatchMode=yes -o ConnectTimeout=10 "$REMOTE_HOST" "bash -lc $(printf '%q' "$1")"; }

# Same, but tolerates a nonzero exit so callers can inspect the status.
rsh_soft() { ssh -o BatchMode=yes -o ConnectTimeout=10 "$REMOTE_HOST" "bash -lc $(printf '%q' "$1")" || true; }

die() { printf '\033[31merror:\033[0m %s\n' "$*" >&2; exit 1; }
info() { printf '\033[36m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[33mwarn:\033[0m %s\n' "$*" >&2; }

require_remote() {
  ssh -o BatchMode=yes -o ConnectTimeout=10 "$REMOTE_HOST" true 2>/dev/null \
    || die "cannot reach $REMOTE_HOST over SSH.
  Check: tailscale status | grep ${REMOTE_HOST#*@}
  If SSH asks for a password, key auth is not set up — that breaks every
  non-interactive step here, so fix it before continuing."
}

# Paths derived from config, used by more than one script.
BUILD_LOG="$REMOTE_RUN_DIR/${DEVICE}-build.log"
BUILD_PID="$REMOTE_RUN_DIR/${DEVICE}-build.pid"
BUILD_RC="$REMOTE_RUN_DIR/${DEVICE}-build.rc"
PRODUCT_OUT="$REMOTE_AOSP/out/target/product/$DEVICE"
