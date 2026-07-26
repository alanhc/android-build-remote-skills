#!/usr/bin/env bash
# Preflight for a remote AOSP build. Read-only — safe to run any time, including
# while a build is in progress.
#
# Usage: check-env.sh
# Honours the overrides in ../config.env (REMOTE_HOST, REMOTE_AOSP, DEVICE, LUNCH).

source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

info "remote: $REMOTE_HOST   tree: $REMOTE_AOSP   target: $LUNCH"
require_remote

rsh "
set -u
cd '$REMOTE_AOSP' 2>/dev/null || { echo 'FAIL: tree not found: $REMOTE_AOSP'; exit 1; }

echo '--- host ---'
printf 'cores      : %s\n' \"\$(nproc)\"
printf 'ram        : %s\n' \"\$(free -g | awk '/^Mem:/{print \$2\"Gi total, \"\$7\"Gi available\"}')\"
avail=\$(df -BG --output=avail . | tail -1 | tr -dc '0-9')
printf 'disk free  : %sG\n' \"\$avail\"
# A clean AOSP build needs roughly 150G of headroom; incremental far less. Warn
# rather than fail, because an incremental build on a warm tree is fine at 60G.
if [ \"\$avail\" -lt 60 ]; then echo 'FAIL: under 60G free — even an incremental build will likely die'; fi
if [ \"\$avail\" -lt 150 ]; then echo 'NOTE: under 150G free — enough for incremental, tight for a clean build'; fi

echo
echo '--- toolchain ---'
for t in repo git java python3 make; do
  printf '%-8s : %s\n' \"\$t\" \"\$(command -v \$t || echo MISSING)\"
done
printf 'java     : %s\n' \"\$(java -version 2>&1 | head -1)\"
# build-remote.sh exports USE_CCACHE/CCACHE_EXEC itself, so what matters here is
# whether the binary exists — not whether the remote's shell config sets them.
if [ '$USE_CCACHE' != false ] && [ -x '$CCACHE_EXEC' ]; then
  # ccache 4.x omits the Hits line entirely when nothing has been cached yet,
  # so only mention hit rate once there is one to report.
  size=\$('$CCACHE_EXEC' -s 2>/dev/null | awk -F': *' '/Cache size/{print \$2}')
  hits=\$('$CCACHE_EXEC' -s 2>/dev/null | awk -F': *' '/Hits:/{print \$2; exit}')
  printf 'ccache   : enabled, %s%s\n' \"\$size\" \"\$([ -n \"\$hits\" ] && echo \", hits \$hits\" || echo ', cold')\"
elif [ '$USE_CCACHE' = false ]; then
  echo 'ccache   : disabled in config.env'
else
  echo \"NOTE: ccache not found at '$CCACHE_EXEC' — builds run uncached\"
fi

echo
echo '--- tree ---'
printf 'manifest : %s\n' \"\$(git -C .repo/manifests describe --tags 2>/dev/null || echo unknown)\"
printf 'vendor   : %s\n' \"\$(ls -d vendor/google_devices/*/ 2>/dev/null | tr '\n' ' ' || echo 'MISSING — build will fail late')\"
dirty=\$(repo status 2>/dev/null | grep -v '^\$' | grep -v 'nothing to commit' | head -20)
if [ -n \"\$dirty\" ]; then echo 'local changes:'; echo \"\$dirty\"; else echo 'local changes: none (rebuild reproduces the current out/)'; fi

echo
echo '--- lunch target ---'
rel=\$(echo '$LUNCH' | awk -F- '{print \$2}')
if [ -f \"build/release/release_configs/\$rel.textproto\" ]; then
  echo \"release config '\$rel': ok\"
else
  echo \"FAIL: release config '\$rel' not found. Available:\"
  ls build/release/release_configs/*.textproto 2>/dev/null | xargs -n1 basename | sed 's/.textproto//' | sed 's/^/  /'
fi

echo
echo '--- previous build output ---'
if [ -d '$PRODUCT_OUT' ]; then
  printf 'out size : %s\n' \"\$(du -sh '$PRODUCT_OUT' 2>/dev/null | cut -f1)\"
  printf 'build id : %s\n' \"\$(grep -m1 '^ro.build.id=' '$PRODUCT_OUT/system/build.prop' 2>/dev/null | cut -d= -f2 || echo none)\"
  printf 'imgs     : %s .img files\n' \"\$(ls '$PRODUCT_OUT'/*.img 2>/dev/null | wc -l)\"
else
  echo 'none — first build will be a clean one (expect 1-2h on this host)'
fi

echo
echo '--- build in flight? ---'
if [ -f '$BUILD_PID' ] && kill -0 \"\$(cat '$BUILD_PID')\" 2>/dev/null; then
  echo \"YES: pid \$(cat '$BUILD_PID') is still running — use build-status.sh, do not start another\"
else
  echo 'no'
fi
"

echo
info "preflight done. 'FAIL:' lines block a build; 'NOTE:' lines are advisory."
