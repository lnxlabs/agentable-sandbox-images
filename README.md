# agentable-sandbox-images

Container images for agentable coding-session sandboxes. One pod per
session runs a coding agent (OpenCode) without model keys and without
persistent Git credentials. The model gateway URL, a per-session ticket and
the egress proxy (`HTTP_PROXY`/`HTTPS_PROXY`/`NO_PROXY`) are injected by the
pod at runtime. Each image is meant to back one SandboxProfile.

## Images

Registry: `registry.apps.lnxlabs.de/agentable/`. Tags are
`<OpenCode version>-<image revision>`; all tags are multi-arch manifest
lists (`linux/amd64`, `linux/arm64`).

| Image | Source | Tag | Manifest list digest |
| --- | --- | --- | --- |
| `sandbox-base` | [`images/sandbox-base`](images/sandbox-base) (target `base`) | `1.19.6-2` | `sha256:58d67be66d7ab068db921d49f4e2bf985865263aa0e6627d9f91bb0ecf96ef5c` |
| `sandbox-go` | [`images/sandbox-go`](images/sandbox-go) | `1.19.6-2` | `sha256:2b10a5dc9a88099ece07c6984de55ebe05bdcc178b3bb79cd36b05cd32cc5042` |
| `sandbox-opencode` | [`images/sandbox-base`](images/sandbox-base) (target `opencode`) | `1.19.6-1`, `1.19.6-2` (older builds) | minimal OpenCode-only image |

Sizes (compressed / unpacked, arm64; amd64 is within 2%):
`sandbox-base` 414 MiB / 1.15 GB, `sandbox-go` 503 MiB / 1.45 GB.

### sandbox-opencode (target `opencode`, the shared runtime contract)

- Base `registry.access.redhat.com/ubi9/ubi-minimal`, pinned by digest.
- OpenCode 1.19.6 (`opencode-linux-x64-baseline` / `opencode-linux-arm64`),
  ripgrep 15.1.0.
- git, bash, curl, jq, tar, gzip, findutils, procps-ng, which, python3
  (3.9, system), openssh-clients, ca-certificates, `http-connect` (ssh
  ProxyCommand through the HTTP egress proxy).
- User `opencode` (uid 1000, gid 0), `HOME=/home/opencode`, workdir
  `/workspace`, `safe.directory='*'` for git.

### sandbox-base (target `base`) = sandbox-opencode plus

| Tool | Version | Source |
| --- | --- | --- |
| gh | 2.105.0 | GitHub release, sha256 |
| fd | 10.5.2 | GitHub release (musl), sha256 |
| yq (mikefarah) | 4.54.3 | GitHub release, sha256 |
| uv / uvx | 0.13.9 | GitHub release (musl), sha256 |
| mise | 2026.11.12 | GitHub release (musl), sha256 |
| glab | 1.130.0 | GitLab release, sha256 |
| tea | 0.16.0 | dl.gitea.com, sha256 (Gitea and Forgejo) |
| actionlint | 1.7.12 | GitHub release, sha256 |
| shellcheck | 0.11.0 | GitHub release, sha256 |
| shfmt | 3.14.1 | GitHub release, sha256 |
| hadolint | 2.15.1 | GitHub release, sha256 |
| helm | 4.3.2 | get.helm.sh, sha256 |
| Node.js | 22.23.5 (LTS) | nodejs.org tarball, sha256; npm 10.9.9, corepack 0.36.0 |
| pnpm | 12.21.0 | `corepack prepare pnpm@12.21.0+sha512.<hash>` into `/opt/corepack` |
| Python | 3.12.16 + pip 23.2.1, venv | UBI `python3.12`, `python3.12-pip`; `python3`, `python`, `pip3`, `pip` in `/usr/local/bin` point to 3.12 |
| C toolchain | gcc/g++ 11.5, make 4.3 | UBI |
| misc | patch, diffutils, file, less, unzip, zip, xz, bzip2, iproute, dos2unix | UBI |

Cluster clients (kubectl, oc) are not in the image: their version has to
match the cluster, so a repository pins them in its `mise.toml`.

### sandbox-go = sandbox-base (by digest) plus

| Tool | Version | Source |
| --- | --- | --- |
| Go | 1.27.4 | go.dev tarball, sha256, in `/usr/local/go` |
| golangci-lint | 2.15.0 | GitHub release, sha256 |
| gopls | v0.24.0 (28 MB) | `go install` at build time, verified via go.sum / sum.golang.org |
| govulncheck | v1.10.0 | `go install` at build time; needs `vuln.go.dev` at runtime |

UBI RPMs are not pinned individually; the base image digest is pinned and
the pushed image digest is the reproducible artifact. Downloaded artifacts
are all verified by sha256 (or sha512 for pnpm) at build time.

Details on package managers, mise, caches and egress hosts:
[`docs/toolchain.md`](docs/toolchain.md). OpenCode API notes for this exact
version: [`docs/opencode-api.md`](docs/opencode-api.md), spec
[`docs/opencode-1.19.6-openapi.json`](docs/opencode-1.19.6-openapi.json).

## Runtime contract (all images)

Entrypoint `/usr/local/bin/entrypoint.sh`:

- no arguments: `cd $OPENCODE_WORKDIR && opencode serve --hostname $OPENCODE_HOSTNAME --port $OPENCODE_PORT`
- with arguments: runs them in `$OPENCODE_WORKDIR` (e.g. `opencode run ...`)
- stays PID 1 and forwards SIGTERM/SIGINT. OpenCode ignores SIGTERM when it
  runs as PID 1 itself, so if the pod overrides `command`, keep the
  entrypoint in front: `command: ["/usr/local/bin/entrypoint.sh"]`,
  `args: [...]`.
- sandbox-base and variants: switches `COREPACK_HOME` from the read-only
  `/opt/corepack` to `/workspace/.cache/corepack` (seeded with symlinks) so
  repos pinning another pnpm/yarn version work. Without the entrypoint
  everything still works except downloading other package manager
  versions through corepack.

| Variable | Default | Purpose |
| --- | --- | --- |
| `OPENCODE_HOSTNAME` | `127.0.0.1` | bind address of `opencode serve` |
| `OPENCODE_PORT` | `4096` | port of `opencode serve` |
| `OPENCODE_WORKDIR` | `/workspace` | project directory; pods use `/workspace/repo` |
| `OPENCODE_SERVER_PASSWORD` | unset | enables HTTP Basic auth (user `opencode` or `OPENCODE_SERVER_USERNAME`) |
| `OPENCODE_CONFIG` | unset | path of an `opencode.json`, e.g. a ConfigMap at `/etc/opencode/opencode.json` |
| `OPENCODE_DISABLE_MODELS_FETCH` | `true` | no models.dev catalog download |
| `OPENCODE_DISABLE_LSP_DOWNLOAD` | `true` | no LSP server downloads |
| `OPENCODE_DISABLE_AUTOUPDATE` | `true` | no self-update |

Nothing needed at runtime lives under `HOME` in the image. All images
start OpenCode, create sessions and report tool versions with
`--network none` (tested).

### Volumes (read-only root filesystem)

Run with `readOnlyRootFilesystem: true`, uid 1000, gid 0, no extra
capabilities, and mount:

| Path | Volume | Content |
| --- | --- | --- |
| `/home/opencode` | emptyDir | `HOME`, XDG dirs: OpenCode session DB, snapshots, logs (`.local/share/opencode`), `.config/mise`, `.config/opencode` |
| `/tmp` | emptyDir (must allow exec) | Bun extracts native modules here, `/tmp/opencode` scratch, build temp files |
| `/workspace` | PVC | repo at `/workspace/repo`; tool state next to it: `.mise/` (mise installs, shims, cache), `.cache/` (npm, pnpm store, pip, uv, corepack, go-build, golangci-lint), `.go/` (GOPATH, module cache), `.local/` (pnpm home, uv pythons) |
| `/etc/opencode` | ConfigMap (optional) | `opencode.json`, instructions file |

Keeping caches on the workspace PVC means they survive pod restarts, do
not count against the node's ephemeral storage, and sit on the same
filesystem as the repo (pnpm hard-links from its store).

Example `opencode.json` (gateway ticket from env):

```json
{
  "$schema": "https://opencode.ai/config.json",
  "provider": {
    "agentable": {
      "npm": "@ai-sdk/openai-compatible",
      "name": "agentable",
      "options": {
        "baseURL": "http://gateway/session/v1",
        "apiKey": "{env:AGENTABLE_TICKET}"
      },
      "models": { "mock-1": { "name": "mock-1" } }
    }
  },
  "model": "agentable/mock-1",
  "small_model": "agentable/mock-1",
  "enabled_providers": ["agentable"],
  "share": "disabled",
  "autoupdate": false,
  "permission": { "edit": "ask", "bash": "ask", "webfetch": "ask" }
}
```

## Build and push

Per arch through the Docker daemon, then one manifest list:

```sh
REG=registry.apps.lnxlabs.de/agentable
build() { # build <name> <dir> <tag> [extra buildx args]
  name=$1 dir=$2 tag=$3; shift 3
  for arch in amd64 arm64; do
    docker buildx build --builder desktop-linux --platform linux/$arch --load "$@" \
      -f $dir/Containerfile -t $REG/$name:$tag-$arch $dir
    docker push $REG/$name:$tag-$arch   # push right away, see note below
  done
  docker buildx imagetools create -t $REG/$name:$tag $REG/$name:$tag-amd64 $REG/$name:$tag-arm64
}
build sandbox-base images/sandbox-base 1.19.6-2
# put the new sandbox-base manifest list digest into ARG BASE of each variant
build sandbox-go images/sandbox-go 1.19.6-2
# minimal OpenCode-only image:
build sandbox-opencode images/sandbox-base 1.19.6-3 --target opencode
```

Notes:

- A single `docker buildx build --platform linux/amd64,linux/arm64 --push`
  with a `docker-container` builder fails against this registry
  (`499 Client Closed Request` on the large OpenCode layer; BuildKit
  uploads blobs in one PUT). The Docker daemon uploads in chunks.
- With the Docker Desktop `docker` driver, loading the second arch under
  the same repository name can drop the tag of the first one; push each
  arch right after building it. Always pass `--platform` to `docker run`
  for these local per-arch tags.
- `sandbox-go` cross-compiles gopls on the build platform, so the amd64
  build is fast on an arm64 host.

## Adding a variant

1. Create `images/sandbox-<name>/Containerfile` with
   `ARG BASE=registry.apps.lnxlabs.de/agentable/sandbox-base@sha256:<manifest list digest>`
   and `FROM ${BASE}` (see [`images/sandbox-go`](images/sandbox-go)).
2. Download toolchains in a separate stage; pin version and sha256 per
   arch (`TARGETARCH`), verify with `sha256sum -c`. Prefer
   `FROM --platform=${BUILDPLATFORM}` for stages that only download or
   cross-compile.
3. Keep the contract: no `USER` change in the final stage (the base ends
   as `USER 1000:0`), nothing needed at runtime under `/home/opencode`,
   state and caches under `/workspace/.cache/<tool>` or `/workspace/.<tool>`,
   no proxy settings, no credentials. Copy binaries to `/usr/local/bin`
   or `/usr/local/<tool>` (root-owned, read-only at runtime).
4. If you extend `PATH`, keep `/workspace/.mise/shims` first.
5. Smoke test with `--read-only --tmpfs /tmp:rw,exec --tmpfs
   /home/opencode:rw,uid=1000,gid=0 -v <vol>:/workspace` and with
   `--network none`; build and push both arches; tag
   `<OpenCode version>-<revision>`; add the image to the table above.

## Updating

- OpenCode: change `OPENCODE_VERSION` and both `OPENCODE_SHA256_*` in
  `images/sandbox-base/Containerfile` (`gh release view vX.Y.Z -R
  sst/opencode --json assets` lists asset digests), rebuild everything, then
  re-fetch `/doc` and re-check `docs/opencode-api.md`.
- Other tools: version + `*_SHA256_AMD64`/`*_SHA256_ARM64` build args next
  to each other in the Containerfiles. Node: `SHASUMS256.txt` of the
  release. pnpm: hex of the npm registry `dist.integrity` (sha512).
  Go: `https://go.dev/dl/?mode=json&include=all`.
