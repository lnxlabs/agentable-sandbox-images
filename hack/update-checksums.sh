#!/usr/bin/env bash
#
# update-checksums.sh refreshes the checksums pinned in the Containerfile after
# a version bump. It builds the "checksums" target with CHECKSUMS=record for
# both architectures, which downloads every artifact without verifying it,
# and writes the recorded sha256 values back into the ARG lines. The pnpm
# sha512 comes from the npm registry.
#
# The new values are whatever upstream serves at that moment (trust on first
# use). With --since <git ref> a checksum may only change together with its
# version: a changed checksum for a version that is the same as in <git ref>
# means upstream replaced a released artifact, and the script fails.
#
# Usage: hack/update-checksums.sh [--since <git ref>]
set -euo pipefail

cd "$(dirname "$0")/.."

file=images/sandbox/Containerfile
context=images/sandbox
since=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --since) since=$2; shift 2 ;;
    *) echo "usage: $0 [--since <git ref>]" >&2; exit 2 ;;
  esac
done

tmp=$(mktemp -d)
trap 'rm -rf "${tmp}"' EXIT

# arg <NAME>: value of "ARG <NAME>=" in the working tree.
arg() { sed -n "s/^ARG $1=//p" "${file}"; }
# old_arg <NAME>: the same in ${since}; empty if the file or ARG is missing there.
old_arg() { git show "${since}:${file}" 2>/dev/null | sed -n "s/^ARG $1=//p"; }

for arch in amd64 arm64; do
  docker buildx build --platform "linux/${arch}" --target checksums \
    --build-arg CHECKSUMS=record --output "type=local,dest=${tmp}/${arch}" \
    -f "${file}" "${context}"
done
sort -u "${tmp}"/*/base "${tmp}"/*/go > "${tmp}/checksums"

integrity=$(curl -fsSL --retry 3 "https://registry.npmjs.org/pnpm/$(arg PNPM_VERSION)" | jq -r .dist.integrity)
case "${integrity}" in
  sha512-*) ;;
  *) echo "update-checksums: unexpected pnpm integrity: ${integrity}" >&2; exit 1 ;;
esac
echo "PNPM_SHA512=$(printf '%s' "${integrity#sha512-}" | base64 -d | od -An -v -tx1 | tr -d ' \n')" >> "${tmp}/checksums"

while IFS='=' read -r var sum; do
  cur=$(arg "${var}")
  if [ -z "${cur}" ]; then
    echo "update-checksums: no ARG ${var} in ${file}" >&2
    exit 1
  fi
  [ "${cur}" != "${sum}" ] || continue
  name=${var%%_SHA*}
  if [ -n "${since}" ] && [ "$(arg "${name}_VERSION")" = "$(old_arg "${name}_VERSION")" ]; then
    echo "update-checksums: ${var} changed but ${name}_VERSION is the same as in ${since}" >&2
    echo "update-checksums:   pinned ${cur}" >&2
    echo "update-checksums:   served ${sum}" >&2
    exit 1
  fi
  sed "s/^ARG ${var}=.*/ARG ${var}=${sum}/" "${file}" > "${tmp}/Containerfile"
  cat "${tmp}/Containerfile" > "${file}"
  echo "updated ${var}"
done < "${tmp}/checksums"
