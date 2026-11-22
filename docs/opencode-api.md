# OpenCode 1.19.6 server API (as used by the agentable console)

All facts below were checked against the running `opencode` 1.19.6 binary
inside this image (`opencode serve`, `curl` from inside the container), not
against the online docs. The full machine-readable spec is
[`opencode-1.19.6-openapi.json`](opencode-1.19.6-openapi.json), fetched from
`GET /doc` of the running server. Generate clients from that file.

Items marked *(read only)* were taken from the OpenAPI spec or the binary
and were not exercised end to end.

## 0. Basics

- Start: `opencode serve --hostname 127.0.0.1 --port 4096` (default port is
  `0` = random, so always pass `--port`). The working directory of the
  process is the project; every route also accepts `?directory=<path>` to
  address another project directory.
- OpenAPI 3.1 document: `GET /doc` (JSON). Unknown paths are answered by the
  embedded web UI (HTML, status 200), so do not probe with `/openapi.json`.
- Health: `GET /global/health` -> `{"healthy":true,"version":"1.19.6"}`.
- IDs are prefixed: `ses_` session, `msg_` message, `prt_` part, `per_`
  permission request, `que_` question, `evt_` event.
- Two API generations exist in this build: the classic routes (`/session`,
  `/event`, `/permission`, ...) and newer routes under `/api/...`
  (`v2.*` operation ids, e.g. `POST /api/session/{id}/prompt`). Everything
  below uses the classic routes, which are what the built-in clients use and
  what was tested. The `/api/...` routes are *(read only)*.

## 1. Authentication

`opencode serve` has no auth flag. Auth is enabled by environment:

| Variable | Meaning |
| --- | --- |
| `OPENCODE_SERVER_PASSWORD` | Enables HTTP Basic auth for every route (including `/doc` and `/global/health`). Unset -> server prints `Warning: OPENCODE_SERVER_PASSWORD is not set; server is unsecured.` |
| `OPENCODE_SERVER_USERNAME` | Basic auth username, default `opencode`. |

Accepted credentials (tested):

- Header `Authorization: Basic base64(user:password)`.
- Query parameter `?auth_token=base64(user:password)` (meant for EventSource
  / WebSocket clients that cannot set headers).

Missing or wrong credentials -> `401` with
`www-authenticate: Basic realm="Secure Area"`. There is no bearer token,
pairing code or session token mechanism for the HTTP API in 1.19.6 (the
only "ticket" is a one-time PTY connect token from
`POST /pty/{ptyID}/connect-token`, *(read only)*).

Note: `GET /config` returns the resolved config including provider
`options.apiKey` in clear text, so anyone with API access can read the
model ticket. Only the console backend must reach the server.

## 2. Sessions

Create (tested):

```
POST /session
{"title": "poc-test"}                       # all fields optional
-> 200 {"id":"ses_dfb3...","slug":"tidy-orchid","projectID":"...","directory":"/workspace",
        "title":"poc-test","version":"1.19.6","time":{"created":...,"updated":...}, ...}
```

Optional body fields: `parentID`, `title`, `agent`, `model`
(`{"providerID","id"}`), `metadata`, `permission` (PermissionRuleset, a
per-session override, *(read only)*), `workspaceID`.

Other session routes: `GET /session` (list, tested), `GET /session/{id}`,
`PATCH /session/{id}`, `DELETE /session/{id}`, `POST /session/{id}/fork`,
`GET /session/status` (map of busy sessions, `{}` when all idle, tested),
`GET /session/{id}/children`, `GET /session/{id}/todo`.

`projectID` is `"global"` if the working directory is not a git repository
at server start. In that case snapshots / diffs are not tracked. Clone the
repository before starting the server.

## 3. Send a prompt

Synchronous (blocks until the assistant turn is complete, tested):

```
POST /session/{id}/message
{"parts":[{"type":"text","text":"create hello.txt"}],
 "model":{"providerID":"agentable","modelID":"mock-1"}}      # model optional
-> 200 {"info":{AssistantMessage...,"finish":"stop"},"parts":[{"type":"step-start"},{"type":"text","text":"..."},...]}
```

Other body fields: `messageID`, `agent`, `noReply`, `tools`
(`{"bash":false}`), `format`, `system`, `variant`. Part inputs:
`TextPartInput`, `FilePartInput`, `AgentPartInput`, `SubtaskPartInput`.

Asynchronous (returns immediately, tested):

```
POST /session/{id}/prompt_async      same body as above
-> 204 No Content
```

Progress then arrives only via the event stream (section 6).

## 4. Messages

```
GET /session/{id}/message[?limit=N&before=<msgID>]
-> [{"info":{"id":"msg_...","role":"user"|"assistant",...},"parts":[Part...]}, ...]
GET /session/{id}/message/{messageID}
```

Part types: `text`, `reasoning`, `tool`, `step-start`, `step-finish`,
`patch`, `snapshot`, `file`, `agent`, `subtask`, `retry`, `compaction`.
A tool part looks like
`{"type":"tool","tool":"bash","callID":"call_1","state":{"status":"pending|running|completed|error","input":{...},"output":"...","error":"..."}}`.

## 5. Diff and abort

Diff (tested):

- `GET /session/{id}/diff?messageID=<user msg id>` -> `[SnapshotFileDiff]`
  (`{file, patch, additions, deletions, status: added|deleted|modified}`)
  for the changes made in reply to that user message. The same data is in
  the user message `info.summary.diffs`.
- `GET /session/{id}/diff` **without** `messageID` returned `[]` in all
  tests even after files were changed (session `summary` also stayed at 0
  files). Do not rely on it.
- For "everything the session changed versus HEAD" use the VCS routes:
  `GET /vcs/status` and `GET /vcs/diff?mode=git` (`mode` is required,
  `git` or `branch`; tested with `git`), or `GET /vcs/diff/raw`.

Abort (tested):

```
POST /session/{id}/abort   -> 200 true
```

The running tool process (here `sleep 120`) is killed, the assistant message
gets `error.name = "MessageAbortedError"`, session status becomes idle.

## 6. Event stream

```
GET /event            # events of the server's project directory (tested)
GET /global/event     # all directories, wrapped as GlobalEvent (read only)
Accept: text/event-stream
```

Plain SSE, one JSON object per `data:` line, no `event:` or `id:` lines:

```
data: {"id":"evt_...","type":"server.connected","properties":{}}

data: {"id":"evt_...","type":"message.part.delta","properties":{"sessionID":"ses_...","messageID":"msg_...","partID":"prt_...","field":"text","delta":"File "}}
```

The first event is `server.connected`; `server.heartbeat` arrives
periodically. Events are not filtered by session; filter on
`properties.sessionID`.

Relevant types (all observed in tests unless marked):

| Type | Use |
| --- | --- |
| `session.created`, `session.updated`, `session.deleted` (read only) | session metadata (`properties.info`) |
| `session.status` | `properties.status.type`: `busy`, `idle`, `retry` |
| `session.idle` | turn finished (maps to `session.idle` platform event) |
| `session.error` (read only) | `properties.error` (ProviderAuthError, APIError, MessageAbortedError, ...) |
| `session.diff` | `properties.diff` (SnapshotFileDiff list) |
| `message.updated` | message info (role, tokens, cost, finish, error) |
| `message.part.updated` | full part snapshot: text, tool (with `state.status` pending -> running -> completed/error), step-start, step-finish, patch |
| `message.part.delta` | streaming text delta: append `delta` to `field` of part `partID` |
| `permission.asked` | permission request, see section 7 |
| `permission.replied` | `{sessionID, requestID, reply}` |
| `question.asked` / `question.replied` / `question.rejected` (read only) | question tool (answer via `POST /question/{id}/reply` or `/reject`) |
| `todo.updated`, `file.edited` (read only) | todo list, edited files |

Chat streaming recipe: render text from `message.part.delta` (field
`text`), replace with `message.part.updated` when it arrives, render tool
calls from `message.part.updated` parts with `type == "tool"`, end the turn
on `session.idle` (or `session.status` `idle`).

The spec also lists `session.next.*` events (text/tool/step deltas of the
newer engine) and `permission.v2.*`; they were not emitted in these tests.

## 7. Permission requests

A tool call that needs approval pauses and emits (tested):

```
data: {"type":"permission.asked","properties":{
  "id":"per_204cc6e36001QyQ9IDQhSiQxcK","sessionID":"ses_...",
  "permission":"bash","patterns":["echo hello > hello.txt"],
  "metadata":{"command":"echo hello > hello.txt"},
  "always":["echo *"],
  "tool":{"messageID":"msg_...","callID":"call_1"}}}
```

For edits: `"permission":"edit","patterns":["notes.md"],"metadata":{"filepath":"/workspace/notes.md","diff":"Index: ..."}`.

Pending requests can also be listed: `GET /permission` -> `[PermissionRequest]`.

Reply (tested):

```
POST /permission/{requestID}/reply
{"reply":"once"}                                   # once | always | reject
{"reply":"reject","message":"not allowed by reviewer"}
-> 200 true
```

`always` stores the `always` patterns for the rest of the session. On
`reject` the tool part ends with `state.status = "error"` and
`state.error = "The user rejected permission to use this specific tool call
with the following feedback: <message>"`, and the model continues.

Deprecated alternative: `POST /session/{id}/permissions/{permissionID}`
with `{"response":"once|always|reject"}` *(read only)*.

## 8. Configuration (`opencode.json`)

Config file location:

- `OPENCODE_CONFIG=/etc/opencode/opencode.json` (tested) - extra config file.
- `OPENCODE_CONFIG_CONTENT='{...}'` (tested) - inline JSON.
- `OPENCODE_CONFIG_DIR` - extra config directory *(read only)*.
- Also read: `$XDG_CONFIG_HOME/opencode/opencode.json` and
  `opencode.json` / `.opencode/` in the project (disable with
  `OPENCODE_DISABLE_PROJECT_CONFIG=true`, *(read only)*). A repository can
  therefore ship its own `opencode.json` that loosens permissions; set
  `OPENCODE_DISABLE_PROJECT_CONFIG=true` for untrusted repositories
  (not tested).
- `OPENCODE_PERMISSION='{"bash":"allow"}'` - permission override (tested
  with `opencode run`).

`{env:VAR}` substitution works (tested: `"apiKey":"{env:AGENTABLE_TICKET}"`
arrived at the gateway as `Authorization: Bearer <ticket>`).
`{file:path}` exists as well *(read only)*.

Custom OpenAI-compatible provider (tested offline against a mock gateway;
accepted by `GET /config`, `GET /config/providers`, `GET /provider`
(`connected: ["agentable"]`) and `opencode models` -> `agentable/mock-1`):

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
  "instructions": ["/etc/opencode/AGENTS.md"],
  "permission": { "edit": "ask", "bash": "ask", "webfetch": "ask" }
}
```

OpenCode calls `POST {baseURL}/chat/completions` with `stream: true` and
`Authorization: Bearer <apiKey>`. `@ai-sdk/openai-compatible` (and
`@ai-sdk/openai`, `@ai-sdk/anthropic`, ...) are bundled in the binary; no
npm download happens for them. `enabled_providers` hides all other
built-in providers.

`instructions`: list of files (or globs) appended to the system prompt
(tested: content of `/etc/opencode/AGENTS.md` appeared in the request to
the gateway). `AGENTS.md` in the project root is picked up as well
*(read only)*.

Permissions: key per tool family, value `ask` | `allow` | `deny`, or an
object of pattern -> action:

```json
"permission": {
  "edit": "ask",
  "bash": { "*": "ask", "git status*": "allow", "rm *": "deny" },
  "webfetch": "deny",
  "external_directory": "deny"
}
```

Keys in the schema: `read`, `edit` (covers edit/write/patch tools),
`glob`, `grep`, `list`, `bash`, `task`, `external_directory`, `todowrite`,
`question`, `webfetch`, `websearch`, `lsp`, `doom_loop`, `skill`. A single
string (`"permission":"ask"`) applies to all. The effective ruleset per
agent is visible in `GET /agent` (`[].permission`). Defaults in 1.19.6:
everything `allow` except `external_directory` and `doom_loop` (`ask`) and
reading `*.env` files (`ask`). So `edit`, `bash` and `webfetch` must be set
to `ask` explicitly.

## 9. `opencode run` (non-interactive)

```
opencode run [--format json] [-m provider/model] [--agent build] [--title T]
             [-f file]... [-s ses_id | -c] [--attach http://host:4096 -p pw]
             [--dir path] [--auto] "prompt text"
```

- `--format json` prints one JSON event per line (tested):
  `{"type":"step_start",...}`, `{"type":"tool_use","part":{"type":"tool",...}}`,
  `{"type":"text","part":{"text":"..."}}`, `{"type":"step_finish",...}`.
- `ask` permissions are **auto-rejected** in `run` (stderr:
  `permission requested: bash (...); auto-rejecting`), the tool part ends
  with `state.status = "error"`. Use `allow`/`deny` in the config (or
  `OPENCODE_PERMISSION`) for unattended steps. `--auto` approves everything
  that is not explicitly denied.
- `--attach` runs against an existing server instead of starting an
  in-process one; `-p/--password` / `OPENCODE_SERVER_PASSWORD` for auth.
- Exit code 0 after the turn finishes (tested on native arm64, ~1 s).
  Under amd64 emulation on an arm64 Mac the process did not exit after
  finishing unless `OPENCODE_EXPERIMENTAL_DISABLE_FILEWATCHER=true` was set
  (looks like an emulation issue with the file watcher; not seen natively).

## 10. Network access at runtime

Checked with `docker run --network none` (both arches): server starts,
sessions are created, prompts work against an in-pod mock gateway.
Outbound lookups found in the binary and their switches:

| Lookup | Behaviour offline | Switch |
| --- | --- | --- |
| models.dev catalog (`https://models.opencode.ai/api.json`) | logged as ERROR, harmless | `OPENCODE_DISABLE_MODELS_FETCH=true` (set in image); `OPENCODE_MODELS_PATH=<file>` / `OPENCODE_MODELS_URL` to supply a catalog |
| ripgrep download from GitHub (if `rg` not on PATH) | grep/glob tools fail | `rg` 15.1.0 is installed in the image |
| LSP server downloads | - | `OPENCODE_DISABLE_LSP_DOWNLOAD=true` (set in image) |
| self-update | - | `OPENCODE_DISABLE_AUTOUPDATE=true` (set in image), `"autoupdate": false` |
| npm install of `@opencode-ai/plugin` into `$XDG_CONFIG_HOME/opencode` (background, for local plugins) | WARN `background dependency install failed`, harmless | none found; only needed for custom JS plugins |
| session sharing | - | `"share": "disabled"` |

Provider SDK packages are bundled, nothing is fetched from npm for them.
