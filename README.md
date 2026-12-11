# agentable-sandbox-images

[![CI](https://github.com/lnxlabs/agentable-sandbox-images/actions/workflows/ci.yaml/badge.svg)](https://github.com/lnxlabs/agentable-sandbox-images/actions/workflows/ci.yaml)
[![License](https://img.shields.io/github/license/lnxlabs/agentable-sandbox-images)](LICENSE)

Container images for agentable coding-session sandboxes. One pod per session runs a coding agent (OpenCode) without model keys and without persistent Git credentials. The model gateway URL, a per-session ticket and the egress proxy (`HTTP_PROXY`/`HTTPS_PROXY`/`NO_PROXY`) are injected by the pod at runtime. Each image is meant to back one SandboxProfile.

- 🔒 **Nothing secret inside** - no model keys, no Git credentials, no proxy settings; everything arrives at runtime
- 🧱 **Read-only root filesystem** - uid 1000, gid 0, no extra capabilities; all state lives on `/home/opencode`, `/tmp` and `/workspace`
- 📌 **Pinned and verified** - base image by digest, every downloaded artifact by version and checksum
- 🔏 **Signed with SBOM** - cosign keyless signatures, build provenance, SPDX and CycloneDX SBOMs
- 🌐 **Works offline** - OpenCode starts, creates sessions and all tools report their version without network
- 🖥️ **Multi-arch** - `linux/amd64` and `linux/arm64`

## Images

All images are targets of [`images/sandbox/Containerfile`](images/sandbox/Containerfile), each one built on the previous, and are published as `ghcr.io/lnxlabs/<image>`.

| Image | Target | Content |
| --- | --- | --- |
| `sandbox-opencode` | `opencode` | UBI 9 minimal, OpenCode, ripgrep, git, bash, curl, jq, tar, gzip, findutils, procps-ng, which, system Python, openssh-clients, ca-certificates, `http-connect` (ssh ProxyCommand through the HTTP egress proxy) |
| `sandbox-base` | `base` | `sandbox-opencode` plus gh, glab, tea, fd, yq, uv, mise, Node.js LTS with npm, corepack and pnpm, Python 3.12 with pip, C toolchain (gcc, g++, make), actionlint, shellcheck, shfmt, hadolint, helm, patch, diffutils, file, less, unzip, zip, xz, bzip2, iproute, dos2unix |
| `sandbox-go` | `go` | `sandbox-base` plus Go, golangci-lint, gopls, govulncheck |

Cluster clients (kubectl, oc) are not in the images: their version has to match the cluster, so a repository pins them in its `mise.toml`.

### Versions

This README carries no versions. The pinned versions are the `ARG` lines of the Containerfile, and every [release](https://github.com/lnxlabs/agentable-sandbox-images/releases) lists them together with the image digests. Packages from the UBI repositories are not pinned individually; they are in the SBOMs. The OpenCode version of an image is also in its label `de.lnxlabs.agentable.opencode.version`.

Image tags are the release versions of this repository, plus `latest`. A SandboxProfile should reference an image by digest.

### Verifying an image

```sh
cosign verify ghcr.io/lnxlabs/sandbox-base:<version> \
  --certificate-identity-regexp '^https://github.com/lnxlabs/agentable-sandbox-images/' \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
```

The CycloneDX SBOM of each platform image is attached as a cosign attestation (`cosign verify-attestation --type cyclonedx`) and, together with the SPDX one, as a release asset.

## Runtime contract (all images)

Entrypoint `/usr/local/bin/entrypoint.sh`:

- no arguments: `cd $OPENCODE_WORKDIR && opencode serve --hostname $OPENCODE_HOSTNAME --port $OPENCODE_PORT`
- with arguments: runs them in `$OPENCODE_WORKDIR` (e.g. `opencode run ...`)
- stays PID 1 and forwards SIGTERM/SIGINT. OpenCode ignores SIGTERM when it runs as PID 1 itself, so if the pod overrides `command`, keep the entrypoint in front: `command: ["/usr/local/bin/entrypoint.sh"]`, `args: [...]`.
- sandbox-base and variants: switches `COREPACK_HOME` from the read-only `/opt/corepack` to `/workspace/.cache/corepack` (seeded with symlinks) so repos pinning another pnpm/yarn version work. Without the entrypoint everything still works except downloading other package manager versions through corepack.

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

Nothing needed at runtime lives under `HOME` in the image.

### Volumes (read-only root filesystem)

Run with `readOnlyRootFilesystem: true`, uid 1000, gid 0, no extra capabilities, and mount:

| Path | Volume | Content |
| --- | --- | --- |
| `/home/opencode` | emptyDir | `HOME`, XDG dirs: OpenCode session DB, snapshots, logs (`.local/share/opencode`), `.config/mise`, `.config/opencode` |
| `/tmp` | emptyDir (must allow exec) | Bun extracts native modules here, `/tmp/opencode` scratch, build temp files |
| `/workspace` | PVC | repo at `/workspace/repo`; tool state next to it: `.mise/` (mise installs, shims, cache), `.cache/` (npm, pnpm store, pip, uv, corepack, go-build, golangci-lint), `.go/` (GOPATH, module cache), `.local/` (pnpm home, uv pythons) |
| `/etc/opencode` | ConfigMap (optional) | `opencode.json`, instructions file |

Keeping caches on the workspace PVC means they survive pod restarts, do not count against the node's ephemeral storage, and sit on the same filesystem as the repo (pnpm hard-links from its store).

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

## Local Development

Build one image for the local architecture and test it the way a pod runs it. Always pass `--target`; without it the last stage (`go`) is built.

```sh
docker buildx build --load --target base \
  -f images/sandbox/Containerfile -t sandbox-base:dev images/sandbox
hack/smoke-test.sh sandbox-base:dev base
```

`hack/smoke-test.sh <image> <opencode|base|go>` runs the image as uid 1000 with a read-only root filesystem, tmpfs on `/tmp` and `/home/opencode`, a volume on `/workspace` and `--network none`: every tool reports its version, the OpenCode server becomes healthy and stops on SIGTERM.

| Check | Command |
| --- | --- |
| Containerfile | `hadolint images/sandbox/Containerfile` |
| Shell scripts | `shellcheck hack/*.sh images/sandbox/entrypoint.sh images/sandbox/fetch` |
| Suspicious Unicode | `hack/unicode-lint.sh` |

CI runs the same checks and builds and tests all three images for both architectures on every pull request, without pushing anything. Every image is also scanned with grype and the fixable findings are in the job log. The scan reports only: the published images already carry the same findings, and holding back a release would hold back the fixes of every other component.

## Releases

Images are published by the Release workflow only. It runs on every push to `main`, so merging a pull request is all a release needs, and can also be started by hand. semantic-release derives the version from the Conventional Commits since the last tag, and without a releasable commit nothing is published; the workflow then builds, tests, scans and pushes the three images for both architectures, signs them with cosign (keyless), attaches build provenance and SBOMs, and adds the image digests and the pinned versions to the release notes.

## Updating dependencies

Renovate opens grouped pull requests once a week:

| Group | Content | Merged automatically |
| --- | --- | --- |
| Sandbox tools | every tool pinned in the Containerfile that is not in another group | minor and patch |
| Language toolchains | Go, Node.js, pnpm, golangci-lint, gopls, govulncheck | patch |
| OpenCode | OpenCode | never |
| Container base images | UBI 9 minimal (tag and digest) | yes |
| GitHub Actions | workflow actions | minor and patch |

Renovate changes the `*_VERSION` build arguments but not the checksums next to them. On its pull requests CI runs `hack/update-checksums.sh`, which downloads the artifacts of both architectures, writes the new checksums into the Containerfile and commits them to the branch. A checksum that changes while its version did not fails the job: upstream replaced a released artifact. The same script works by hand after changing a version.

The checksums of a new version are recorded on first use. They pin what was reviewed and tested, on both architectures and for every later rebuild; they do not prove that an upstream release is genuine. New tool releases therefore wait three days before Renovate picks them up.

After an OpenCode update, re-fetch `/doc` from the running server and re-check [`docs/opencode-api.md`](docs/opencode-api.md).

## Adding a variant

1. Add a stage `FROM base AS <name>` at the end of [`images/sandbox/Containerfile`](images/sandbox/Containerfile) (see `go`).
2. Download toolchains in a separate `FROM --platform=${BUILDPLATFORM}` stage with the `fetch` helper: `fetch <url> <NAME> <file>` verifies the download against the build arguments `<NAME>_SHA256_AMD64`/`<NAME>_SHA256_ARM64`. Put a `# renovate:` comment above `ARG <NAME>_VERSION` and copy the stage's `/out/checksums` into the `checksums` stage.
3. Keep the contract: the final stage ends as `USER 1000:0`, nothing needed at runtime under `/home/opencode`, state and caches under `/workspace/.cache/<tool>` or `/workspace/.<tool>`, no proxy settings, no credentials. Copy binaries to `/usr/local/bin` or `/usr/local/<tool>` (root-owned, read-only at runtime).
4. If you extend `PATH`, keep `/workspace/.mise/shims` first.
5. Add the tools to `hack/smoke-test.sh`, a job per workflow to `ci.yaml` and `release.yaml`, and the image to the table above.

## Documentation

- [`docs/toolchain.md`](docs/toolchain.md): package managers, mise, caches and hosts for the egress allowlist
- [`docs/opencode-api.md`](docs/opencode-api.md): notes on the OpenCode server API as the agentable console uses it, with the OpenAPI document of that version next to it

## License

MIT License. The license covers the files of this repository. The images bundle third-party software under its own licenses, among them the GPL-3.0 licensed shellcheck and hadolint; the SBOMs list all components.
