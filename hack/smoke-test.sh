#!/usr/bin/env bash
#
# smoke-test.sh checks a sandbox image the way a pod runs it: uid 1000,
# read-only root filesystem, tmpfs on /tmp and /home/opencode, a volume on
# /workspace and no network. Every tool of the image has to report its
# version, the OpenCode server has to become healthy and has to stop on
# SIGTERM.
#
# Usage: hack/smoke-test.sh <image> <opencode|base|go>
set -euo pipefail

image=${1:?usage: $0 <image> <opencode|base|go>}
kind=${2:?usage: $0 <image> <opencode|base|go>}

opencode_tools=(
  "opencode --version" "rg --version" "git --version" "jq --version"
  "curl --version" "ssh -V" "python3 --version"
)
base_tools=(
  "gh --version" "fd --version" "yq --version" "uv --version" "uvx --version"
  "mise --version" "node --version" "npm --version" "pnpm --version"
  "pip --version" "gcc --version" "make --version" "actionlint -version"
  "shellcheck --version" "shfmt --version" "hadolint --version"
  "helm version" "glab --version" "tea --version"
)
go_tools=(
  "go version" "golangci-lint version" "gopls version" "govulncheck -version"
)

case "${kind}" in
  opencode) tools=("${opencode_tools[@]}") ;;
  base) tools=("${opencode_tools[@]}" "${base_tools[@]}") ;;
  go) tools=("${opencode_tools[@]}" "${base_tools[@]}" "${go_tools[@]}") ;;
  *) echo "smoke-test: unknown image kind: ${kind}" >&2; exit 2 ;;
esac

volume=$(docker volume create)
server=""
cleanup() {
  [ -z "${server}" ] || docker rm -f "${server}" >/dev/null 2>&1 || true
  docker volume rm "${volume}" >/dev/null 2>&1 || true
}
trap cleanup EXIT

sandbox=(
  --read-only --network none
  --tmpfs "/tmp:rw,exec" --tmpfs "/home/opencode:rw,uid=1000,gid=0"
  -v "${volume}:/workspace"
)

# shellcheck disable=SC2016 # expanded inside the container
script='set -e; [ "$(id -u)" = 1000 ]'
for tool in "${tools[@]}"; do
  script+="; echo '+ ${tool}'; ${tool}"
done
docker run --rm "${sandbox[@]}" "${image}" bash -c "${script}"

server=$(docker run -d "${sandbox[@]}" "${image}")
healthy=""
for _ in $(seq 1 30); do
  if health=$(docker exec "${server}" curl -fsS --max-time 5 http://127.0.0.1:4096/global/health 2>/dev/null); then
    echo "+ GET /global/health: ${health}"
    case "${health}" in *'"healthy":true'*) healthy=1 ;; esac
    break
  fi
  sleep 1
done
if [ -z "${healthy}" ]; then
  echo "smoke-test: OpenCode server did not become healthy" >&2
  docker logs "${server}" >&2 || true
  exit 1
fi

# The entrypoint forwards SIGTERM; without that the stop runs into the timeout.
start=$(date +%s)
docker stop -t 20 "${server}" >/dev/null
elapsed=$(( $(date +%s) - start ))
if [ "${elapsed}" -ge 15 ]; then
  echo "smoke-test: server ignored SIGTERM (stop took ${elapsed}s)" >&2
  exit 1
fi
echo "smoke-test: ${image} ok"
