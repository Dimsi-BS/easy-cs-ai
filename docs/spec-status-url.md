# Spec: an `URL` column in `easy-cs-ai status`

[← Back to docs](README.md)

**Status:** accepted, implemented (unit-tested; run on a VM on 2026-12-30 by `lifecycle.sh`, see [Tests](#tests)). It extends [`status`](spec-cli.md#status) and the table of [what `status` combines](spec-state-format.md#what-status-combines); once approved, those two sections point here. Each question below has a recommendation, written as the rule of the spec: the developer approves it or changes it.

## Purpose

`status` says what is installed and whether it runs, not **where to reach it**. Today the address of a component is only in its state file (`endpoint.url`, `openai_base_url`, `url`), in `list-upstreams` (what a client of another machine uses for a model) or in `export-link`. The administrator who has just installed a stack, or who is looking for the page to open, has to read JSON. The column puts the addresses of each component in the table, and in `status --json` for a program.

## What exists today

| Component | Where its address is | Nature |
| --- | --- | --- |
| `engine` (Ollama) | `endpoint.url` (`http://127.0.0.1:11434`) and `openai_base_url` in its state | loopback, unless `--bind` says otherwise |
| `engine` (vLLM) | no `endpoint` at the component level: one `port` per model in `models[]` | loopback, one port per model |
| `proxy` (nginx) | nowhere as such: built from `params.server-name`, `listen.port` and `listen.site_port` by the script (`public_url`, `site_url`); `upstreams[]` and `sites[]` hold the **internal** URLs | public (HTTPS) |
| `chat-interface` (LibreChat) | `url` in its state: the public URL of its web site, written once nginx serves it; its local address is built from `params.bind` and `params.port` (`local_url`) | public (HTTPS), and local |
| `provisioning` (llmfit) | none | none |

The CLI reads the state and the `status` of each script; it does not know how a component builds its addresses. The spec keeps it so.

## The rules

### 1. Which addresses: all of them, the one a user reaches first

Show **every address a component answers on**, the local ones included (the `127.0.0.1` of an engine is the one to use to test it from the VM). Each address has a **scope**: `public` (reachable from another machine: a name or an address that is not the loopback) or `local` (the loopback of this VM). The order is fixed: **`public` first, then `local`**, so that the first address of the cell is the one a user opens or gives; inside a scope, in the order the component declares them.

What each type shows:

| Component | Addresses, in this order |
| --- | --- |
| `proxy` | `https://<server-name>:<port>` (the API: the base under which each model is served; the URL of one model stays in `list-upstreams`) |
| `chat-interface` | the HTTPS URL of its site (when the proxy serves it), then its local address |
| `engine` | its local address, or one per model for an engine with one instance per model (vLLM, `http://127.0.0.1:<port>` each) |
| `provisioning` | none |

**Recommendation.** Exactly that. The engine's URL is the one the proxy and the chat interface use, not what a user types, and its place in the table says so: it is on the row of the engine, in `local`.

Not shown, on purpose: the address of the proxy for each model (`https://<name>:<port>/<model>/v1`, as many as models: a table that grows with the models; `list-upstreams` gives them), and the other addresses the certificate of a self-signed proxy also covers (the IP addresses of the machine: they come from the machine at install time, not from the state; the name is the one that validates).

### 2. A component with no address: `-`

`-` in the table, `[]` in `--json`. It is the case of `llmfit`, and of an engine with one instance per model that has no model yet. A component whose state cannot be read keeps its `?` and no URL, as for the other columns ([`status`](spec-cli.md#status)).

**Recommendation.** As written. `-` is already what the `MODELS` column prints for "none".

### 3. Several addresses: separated by a comma in the table, a list in `--json`

In the table, the items of a list cell are joined with `, ` (a comma **and a space**), for the addresses of `URL` and **also for the models of `MODELS`**, which are joined with a bare `,` today: a list is easier to read with the space. The columns are padded, so a reader that splits the table must not rely on whitespace inside a cell; a program uses `--json`. In `--json`, `urls` is an **array of objects**:

```json
"urls": [
  { "url": "https://ai.example.org:8443/", "scope": "public" },
  { "url": "http://127.0.0.1:3080", "scope": "local" }
]
```

`url` and `scope` are always there; `model` is added for an engine with one instance per model (the model that port serves). The array is ordered as the table, always present (`[]` for none), never `null`.

**Recommendation.** An array of objects rather than of strings, because the scope is what a program needs to choose (the first `public` one, or the local one to test), and a string cannot carry it without being parsed. No field says "the" address: the first `public` one is it, else the first one.

### 4. Where the addresses come from: the state, written by the script

The addresses are declared, not observed: they come from what the script wrote, with no probe and so with no delay, and they stay visible when the probe fails. Each script writes an optional **`urls`** field in its state, with the shape of the JSON above, computed with the same functions as its other outputs (`public_url`, `site_url`, `local_url`), so that the CLI never rebuilds an address.

For a component installed before the change, the CLI **falls back** on what the state already holds: `endpoint.url` of an engine (`local`), `url` of a chat interface (`public`). A proxy installed before has none and shows `-` until its `install` is run again (`apply`, `apply --upgrade`, a run with no change that rewrites nothing does not add it: [update](spec-update.md)). A state field is optional, so [no `schema_version` bump](spec-state-format.md#versioning-and-evolution).

**Recommendation.** The state field, rather than the `status` JSON of the script: it needs no change to the [contract of `status`](spec-script-contract.md), it does not depend on the 15 s probe, and the state is already where the other declared things are. Its drawback (an old proxy shows `-`) is small and has a way out.

### 5. The table: `URL` last, nothing cut

```text
COMPONENT     TYPE            VERSION   DEFAULT  RUNNING  HEALTHY  MODELS         URL
ollama        engine          0.5.7     yes      yes      yes      llama3.2:3b    http://127.0.0.1:11434
nginx         proxy           1.24.0    yes      yes      yes      -              https://ai.example.org:8443
libre-chat     chat-interface  0.8.7     yes      yes      yes      -              https://ai.example.org:8444/, http://127.0.0.1:3080
llmfit        provisioning    0.6.2     yes      yes      yes      -              -
```

`URL` is the **last** column, not padded: it is the only one whose width has no limit and may hold several addresses, so it cannot push the others. It is never cut (an address cut is an address wrong), and a terminal narrower than the line wraps it. The existing columns keep their place. `MODELS`, which is last and not padded today, becomes padded (to the longest list of the table, at least its header) to leave room for `URL`.

**Recommendation.** As above: no `--wide` option, no truncation by the width of the terminal (a rendering that depends on the terminal is not the [plain, reproducible one](spec-rendering.md) the table must stay when piped). If one day a line is too long to read, the cell of `URL` can go on its own line: that is a later rendering, not this spec.

Colors: none on `URL` (the existing ones are for `RUNNING` and `HEALTHY` and remain).

## What changes besides the column

- The `MODELS` separator goes from `,` to `, ` (in the table only; `--json` holds an array).

## What does not change

- `status --json` keeps every field and its type; `urls` is **added**. A reader ignores unknown fields ([format rules](spec-state-format.md#writing-rules)), so [`status-document.sh`](spec-cloudstack.md#the-status-document) and the callers of `jq` on `.name`, `.healthy`… are not affected. No version field is added: `status --json` has none.
- The exit codes (0, 6, 1) do not depend on the addresses.
- stdout, stderr and the `WARN` of a pending install: unchanged.
- No secret is shown: an address carries none (an endpoint declared by hand with its key in a file shows no key and no path).

## Tests

- `cli.bats` (fake components): the header with `URL` last; a component with two addresses (the `public` one first, joined by `, `), models joined by `, `, one with none (`-`), one that has no `urls` but has `endpoint.url` / `url` (the fallback), an unreadable state (`?`, no URL); `status --json`: `urls` present, ordered, `[]` for none, the existing fields untouched. The tests that read the table by position keep passing since no column moves.
- `ollama.bats`, `vllm.bats`, `nginx.bats`, `libre-chat.bats`: the `urls` each script writes (loopback and bind, one per model for vLLM, name and ports for nginx, the site and the local address for LibreChat, a re-install that changes the port or the name).
- `lifecycle.sh`, run on a VM on 2026-12-30: step 5d checks the `URL` column and `urls` of `status --json` (the stack of the scenario uses the name `localhost`, so all its addresses are `local`); step 8 (`install --defaults`, the name of the machine) checks that the first URL of the proxy and of the chat interface is `public` and answers.

## Open questions

Every question above has its recommendation. These two are the likeliest to be changed:

- **One address of the proxy, or one per model?** One (`https://<name>:<port>`). The per-model ones are `list-upstreams` and `export-link`; the table would grow with each `add`.
- **`URL` last, or after `RUNNING`/`HEALTHY` and before `MODELS`?** Last, for the reason of the width. The cost: it comes after the models, so a long list of models pushes the address to the right.

## Implementation status

Implemented: `url_scope` and `url_entry` in `lib/common.sh`; the `urls` field written by `ollama.sh`, `vllm.sh` (one per model, kept by `add-model` and `remove-model`), `nginx.sh` and `libre-chat.sh` (the HTTPS site once served, then the local address); the column, the fallback and `urls` of `--json` in `cmd_status`. Unit-tested in `cli.bats`, `ollama.bats`, `vllm.bats`, `nginx.bats` and `libre-chat.bats`. Checked on a VM on 2026-12-30 ([Tests](#tests)).
