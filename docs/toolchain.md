# Sandbox toolchain: package managers, mise, egress hosts

Applies to `sandbox-base:1.19.6-2` and its variants (`sandbox-go:1.19.6-2`); the egress tests were run with 1.19.6-1, which has the same package managers.
"Tested" means run in the image as uid 1000 with a read-only root
filesystem, tmpfs `/tmp` and `/home/opencode`, and a volume on
`/workspace`.

## Egress proxy

The image contains no proxy configuration. The pod sets `HTTP_PROXY`,
`HTTPS_PROXY` and `NO_PROXY` (upper case is enough). Tested on a Docker
`--internal` network whose only way out was an HTTP CONNECT proxy:

| Tool | Honours `HTTPS_PROXY` | Notes |
| --- | --- | --- |
| curl, git (https) | yes | |
| npm 10 | yes | reads the env vars as default `proxy`/`https-proxy` |
| pnpm 12 | yes | |
| corepack 0.36 | yes | downloading `packageManager: pnpm@10.34.9` worked |
| pip 23 | yes | |
| uv 0.13 | yes | including `uv python install` |
| mise 2026.11 | yes | node from nodejs.org, GitHub release tools (shellcheck) |
| go 1.27 | yes | module download via proxy.golang.org / sum.golang.org |
| gh 2.105 | yes (transport) | every API call needs `GH_TOKEN`; none is in the image |
| Node.js `fetch` | yes | via `NODE_USE_ENV_PROXY=1` (set in the image) |
| ssh (git over ssh) | no (not HTTP) | use `ProxyCommand /usr/local/bin/http-connect <proxy host:port> %h %p` |

No tool needed extra configuration.

## Hosts for the egress allowlist

Hosts marked (observed) appeared in the proxy log during the tests above;
the others come from the tools' documentation and were not exercised:

| Purpose | Hosts |
| --- | --- |
| GitHub (git, gh, release downloads used by mise) | `github.com` (observed), `release-assets.githubusercontent.com` (observed), `api.github.com`, `objects.githubusercontent.com`, `codeload.github.com`, `raw.githubusercontent.com` |
| npm, pnpm, corepack | `registry.npmjs.org` (observed) |
| Python packages | `pypi.org`, `files.pythonhosted.org` (both observed) |
| uv managed Python | `releases.astral.sh` (default in uv 0.13; observed), `github.com` (python-build-standalone) |
| Node.js via mise | `nodejs.org` (observed) |
| mise version lists | `mise-versions.jdx.dev` (observed) |
| Go modules | `proxy.golang.org`, `sum.golang.org` (both observed) |
| Go toolchains (mise `go`, `GOTOOLCHAIN` switch) | `dl.google.com` (observed for mise), `go.dev`, `proxy.golang.org` (GOTOOLCHAIN) |

`api.github.com` is rate limited to 60 requests/hour without a token; mise
uses it for some backends (`github:`/`aqua:` version listing, not tested).

## Where state lives

| Tool | Location | Env |
| --- | --- | --- |
| npm cache | `/workspace/.cache/npm` | `npm_config_cache` |
| pnpm store | `/workspace/.cache/pnpm-store` | `pnpm_config_store_dir` (pnpm 12 ignores `npm_config_store_dir`) |
| pnpm home (global bins, self-managed versions) | `/workspace/.local/pnpm` | `PNPM_HOME` |
| corepack | `/opt/corepack` (image, read-only), `/workspace/.cache/corepack` at runtime | `COREPACK_HOME` (switched by entrypoint.sh) |
| pip cache | `/workspace/.cache/pip` | `PIP_CACHE_DIR` |
| uv cache, uv pythons | `/workspace/.cache/uv`, `/workspace/.local/uv/python` | `UV_CACHE_DIR`, `UV_PYTHON_INSTALL_DIR` |
| mise installs, shims, cache | `/workspace/.mise`, `/workspace/.mise/shims`, `/workspace/.mise/cache` | `MISE_DATA_DIR`, `MISE_CACHE_DIR` |
| mise global config, state | `/home/opencode/.config/mise`, `/home/opencode/.local/state/mise` | `MISE_CONFIG_DIR`, `MISE_STATE_DIR` |
| Go | `GOPATH=/workspace/.go`, `GOMODCACHE=/workspace/.go/pkg/mod`, `GOCACHE=/workspace/.cache/go-build` | `GOFLAGS=-modcacherw` (cache deletable) |
| golangci-lint | `/workspace/.cache/golangci-lint` | `GOLANGCI_LINT_CACHE` |

Install targets that are read-only at runtime: `/usr/local` (so `npm i -g`
fails; use `npx`, `pnpm dlx` or a project dependency) and the system Python
(`pip install` outside a venv falls back to `--user` in `HOME`; use
`python3 -m venv` or `uv`).

## Package manager versions

- Default `pnpm` is 12.21.0 through corepack; it works offline and with an
  empty `HOME` (tested with `--network none`).
- A repo with `"packageManager": "pnpm@<other>"` (yarn likewise, not tested) makes corepack
  download that version into the writable `COREPACK_HOME` that
  `entrypoint.sh` sets up (tested: pnpm 9.15.9 and 10.34.9). This needs
  `registry.npmjs.org` and the entrypoint; without the entrypoint corepack
  fails with `EROFS` on `/opt/corepack`.
- `COREPACK_ENABLE_AUTO_PIN=0`: corepack does not write a
  `packageManager` field into the repo's `package.json`.
- Python: `python3`/`python`/`pip`/`pip3` resolve to 3.12 via
  `/usr/local/bin`; `/usr/bin/python3` stays 3.9 for system scripts. uv
  picks 3.12 by default and downloads other versions on demand.
- Go (sandbox-go): `GOTOOLCHAIN` is left at `auto`, so a `go.mod` that
  requires a newer Go downloads that toolchain into the module cache.

## mise policy

### Shims first in PATH

`PATH=/workspace/.mise/shims:/usr/local/sbin:/usr/local/bin:...`

A version pinned by the repo (`mise.toml`, `.mise.toml`,
`.tool-versions`) must win over the preinstalled one, otherwise pinning is
pointless. With the shims after the system paths, the system `node` would
always shadow the shim. With the shims first:

- In a project that pins a tool: the shim runs the pinned version
  (tested: `node` 20.19.5 in a repo with `.mise.toml`, `go` 1.26.3 in a
  repo pinning go).
- Anywhere else: the shim finds no configured version and runs the next
  `node` on `PATH`, the preinstalled one (tested: v22.23.5 outside the
  repo).
- Before `mise install` there is no shim, so the preinstalled tool runs.

Shims only exist for tools mise has installed; a fresh workspace has none.
`auto_install` is left on: running a shim for a pinned but missing version
installs it (needs network). Shells keep a command hash; a shell that ran
`node` before `mise install` keeps the old path until `hash -r`.

### Trusting /workspace

`MISE_TRUSTED_CONFIG_PATHS=/workspace` trusts every mise config under the
workspace, which is where the (untrusted) repo is cloned. Accepted because:

- Without trust mise refuses the repo's config, and the agent would run
  `mise trust` anyway.
- Trust allows a repo config to run code: `[env] _.source = "script.sh"`,
  `exec()` templates and tasks (tested: an `_.source` script ran when a
  shim was used). This is no new capability for the repo: the agent
  already runs repo code with `make`, `npm test`, `go generate`, and the
  sandbox (no credentials, egress proxy, non-root, read-only root fs,
  network policy) is the security boundary, not mise.
- Hooks (`[hooks]`) need experimental mode and only run under
  `mise activate` shell integration, which the images do not set up.
- What reviewers should know: with a trusted repo config, a harmless
  looking command (`node --version`) can execute repo-defined scripts via
  `[env]`. Approving a shell command in a repo means approving whatever
  the repo wires into it.

mise has no setting to disable `[env]` directives for trusted configs
(checked `mise settings ls --all` in 2026.11.12). `paranoid` mode does not
help once a path is trusted.

### Offline

`mise --version`, `mise ls` and running already installed tools work with
`--network none` (tested). `MISE_HIDE_UPDATE_WARNING=1` avoids the update
check output. `MISE_YES=1` answers prompts. mise writes no `mise.lock`
into the repo by default (checked: `git status` shows only the files the
test created).
