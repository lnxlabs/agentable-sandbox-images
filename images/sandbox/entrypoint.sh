#!/bin/bash
# Entrypoint for the agentable sandbox images.
#
# Without arguments it starts the OpenCode HTTP server in $OPENCODE_WORKDIR:
#   opencode serve --hostname $OPENCODE_HOSTNAME --port $OPENCODE_PORT
#
# With arguments it runs them instead, e.g. "opencode run ..." or "bash".
#
# The child is not exec'd: OpenCode installs no SIGTERM handler, and as
# PID 1 the kernel would ignore SIGTERM (pod shutdown would always wait for
# the full grace period). This script stays PID 1 and forwards signals.
set -euo pipefail

: "${OPENCODE_HOSTNAME:=127.0.0.1}"
: "${OPENCODE_PORT:=4096}"
: "${OPENCODE_WORKDIR:=/workspace}"

# Create XDG directories on the (emptyDir) home mount if they are missing.
mkdir -p "${XDG_CONFIG_HOME:-$HOME/.config}" \
         "${XDG_DATA_HOME:-$HOME/.local/share}" \
         "${XDG_STATE_HOME:-$HOME/.local/state}" \
         "${XDG_CACHE_HOME:-$HOME/.cache}"

# corepack: the pnpm version prepared at build time lives in the read-only
# /opt/corepack. Use a writable COREPACK_HOME on the workspace volume that
# links to it, so pinned "packageManager" versions can be downloaded.
if [ "${COREPACK_HOME:-}" = /opt/corepack ] && [ -w /workspace ]; then
  ch=/workspace/.cache/corepack
  mkdir -p "${ch}/v1"
  for d in /opt/corepack/v1/*/*; do
    pm="${d%/*}"; pm="${pm##*/}"
    mkdir -p "${ch}/v1/${pm}"
    [ -e "${ch}/v1/${pm}/${d##*/}" ] || ln -s "${d}" "${ch}/v1/${pm}/${d##*/}"
  done
  [ -e "${ch}/lastKnownGood.json" ] || cp /opt/corepack/lastKnownGood.json "${ch}/"
  export COREPACK_HOME="${ch}"
fi

cd "${OPENCODE_WORKDIR}"

if [ "$#" -eq 0 ]; then
  set -- /usr/local/bin/opencode serve \
    --hostname "${OPENCODE_HOSTNAME}" \
    --port "${OPENCODE_PORT}"
fi

# Not PID 1 (e.g. "docker run --init" or a shared process namespace): no
# forwarding needed.
if [ "$$" -ne 1 ]; then
  exec "$@"
fi

# Explicit <&0: bash would otherwise attach background jobs to /dev/null.
"$@" <&0 &
child=$!
trap 'kill -TERM "${child}" 2>/dev/null || true' TERM INT HUP
set +e
wait "${child}"
rc=$?
# wait returns early when a trapped signal arrives; wait for the real exit.
while kill -0 "${child}" 2>/dev/null; do
  wait "${child}"
  rc=$?
done
exit "${rc}"
