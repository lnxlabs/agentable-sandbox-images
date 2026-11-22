# agentable-sandbox-images

Container images for agentable coding-session sandboxes. One pod per
session runs a coding agent without model keys and without persistent Git
credentials. The model gateway URL and a per-session ticket are injected at
runtime.

## Images

| Image | Path | Tag |
| --- | --- | --- |
| `registry.apps.lnxlabs.de/agentable/sandbox-opencode` | [`images/opencode`](images/opencode) | `1.19.6-1` (OpenCode 1.19.6, image revision 1) |

`sandbox-opencode` contents:

- Base: `registry.access.redhat.com/ubi9/ubi-minimal`, pinned by digest.
- OpenCode 1.19.6 (`opencode-linux-x64-baseline` / `opencode-linux-arm64`
  release assets, sha256 verified at build time).
- ripgrep 15.1.0 (sha256 verified), git, bash, curl, jq, tar, gzip,
  findutils, procps-ng, which, python3, ca-certificates.
- User `opencode` (uid 1000, gid 0), home `/home/opencode`, workdir
  `/workspace`.
- Platforms: `linux/amd64`, `linux/arm64` (one manifest list).

API notes for this exact OpenCode version:
[`docs/opencode-api.md`](docs/opencode-api.md), OpenAPI spec fetched from
the running server: [`docs/opencode-1.19.6-openapi.json`](docs/opencode-1.19.6-openapi.json).

## Runtime contract

Entrypoint `/usr/local/bin/entrypoint.sh`:

- no arguments: `cd $OPENCODE_WORKDIR && opencode serve --hostname $OPENCODE_HOSTNAME --port $OPENCODE_PORT`
- with arguments: runs them in `$OPENCODE_WORKDIR` (e.g. `opencode run ...`)
- stays PID 1 and forwards SIGTERM/SIGINT. OpenCode ignores SIGTERM when it
  runs as PID 1 itself, so if the pod overrides `command`, keep the
  entrypoint in front: `command: ["/usr/local/bin/entrypoint.sh"]`,
  `args: [...]`.

| Variable | Default | Purpose |
| --- | --- | --- |
| `OPENCODE_HOSTNAME` | `127.0.0.1` | bind address of `opencode serve` |
| `OPENCODE_PORT` | `4096` | port of `opencode serve` |
| `OPENCODE_WORKDIR` | `/workspace` | project directory, e.g. `/workspace/repo` |
| `OPENCODE_SERVER_PASSWORD` | unset | enables HTTP Basic auth (user `opencode` or `OPENCODE_SERVER_USERNAME`) |
| `OPENCODE_CONFIG` | unset | path of an `opencode.json`, e.g. a ConfigMap at `/etc/opencode/opencode.json` |
| `OPENCODE_DISABLE_MODELS_FETCH` | `true` | no models.dev catalog download |
| `OPENCODE_DISABLE_LSP_DOWNLOAD` | `true` | no LSP server downloads |
| `OPENCODE_DISABLE_AUTOUPDATE` | `true` | no self-update |

Nothing needed at runtime lives under `HOME` in the image; the OpenCode
provider SDKs are bundled in the binary and `rg` is on `PATH`. The image
works with `--network none` when the gateway is reachable.

### Read-only root filesystem

Run with `readOnlyRootFilesystem: true` and mount:

| Path | Volume | Content |
| --- | --- | --- |
| `/home/opencode` | emptyDir | `HOME` and all XDG dirs: `.local/share/opencode` (SQLite session DB, snapshots, logs, tool output), `.config/opencode`, `.cache/opencode`, `.npm` |
| `/tmp` | emptyDir (must allow exec) | Bun extracts native `.node`/`.so` modules here, `/tmp/opencode` scratch |
| `/workspace` | PVC or emptyDir | the cloned repository (e.g. `/workspace/repo`) |
| `/etc/opencode` | ConfigMap (optional) | `opencode.json`, instructions file |

Pod settings used in testing: uid 1000, gid 0, no root, no extra
capabilities needed. The session DB lives under `/home/opencode`; mount a
persistent volume there if sessions must survive pod restarts.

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

```sh
R=registry.apps.lnxlabs.de/agentable/sandbox-opencode
for arch in amd64 arm64; do
  docker buildx build --builder desktop-linux --platform linux/$arch --load \
    -f images/opencode/Containerfile -t $R:1.19.6-1-$arch images/opencode
  docker push $R:1.19.6-1-$arch
done
docker buildx imagetools create -t $R:1.19.6-1 $R:1.19.6-1-amd64 $R:1.19.6-1-arm64
```

A single `docker buildx build --platform linux/amd64,linux/arm64 --push`
with a `docker-container` builder fails against this registry
(`499 Client Closed Request` on the large OpenCode layer, BuildKit uploads
blobs in one PUT). Pushing per arch through the Docker daemon (chunked
upload) and assembling the manifest list with `imagetools create` works.

To update OpenCode: change `OPENCODE_VERSION` and both `OPENCODE_SHA256_*`
build args (`gh release view vX.Y.Z -R sst/opencode --json assets` lists
the asset digests), rebuild, then re-fetch `/doc` and re-check
`docs/opencode-api.md`.
