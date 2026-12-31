# Spec: install script contract

[← Back to docs](README.md)

**Status:** accepted. These additions are **implemented**: the `certificate_names` of the `status` of nginx and the addresses of its self-signed certificate ([spec: several VMs](spec-multi-vm.md#the-certificate-of-the-engine-vm)), `proxy list-upstreams`, the `--api-key-file` and `--ca-file` options of `chat-interface add-endpoint` ([spec: several VMs](spec-multi-vm.md#contract-additions); `tests/unit/nginx.bats`, `tests/unit/libre-chat.bats`). The `endpoint.protected` of `describe` (read by the [validation](spec-config.md#what-a-model-needs)) is read when a script declares it, none of the shipped ones does. The `resources` of `describe` and the `--component` / `<model>@<engine>` of `plan` ([spec: model fit](spec-model-fit.md#declared-resources)) are **implemented** (tests/unit/llmfit.bats). Two changes of `plan` are **not additive**: with the declared resources, `gpu_ram.margin_parts` and `disk.margin_parts` of the `plan` document change their keys (see [`provisioning plan`](#type-specific-actions) below), which breaks a caller that reads them; and `plan` with no model and a component (`--chat-interface` alone included) answers with a stack, exit 0, where it was a usage error, exit 2. The totals also change (see the [values of the shipped components](spec-model-fit.md#values-of-the-shipped-components)), which is a change of value, not of shape.

## Purpose

Every layer 1 script (Ollama, vLLM, nginx, llmfit, LibreChat, AnythingLLM…) obeys the same contract. The layer 2 CLI is then a plain dispatcher, the [configuration](spec-config.md) can name any component and option, and a component can be swapped for another of the same type by changing one parameter (see [integration order](decision-integration-order.md), rule 3).

This contract builds on the conventions of [scripting language](decision-scripting-language.md) and [packaging](decision-packaging.md); it does not repeat them. The state written by the scripts is specified in [state format](spec-state-format.md).

## Layout

```text
install_scripts/
  lib/common.sh            shared helpers, sourced by every script
  engine/ollama.sh         one script per component, grouped by type
  engine/vllm.sh
  proxy/nginx.sh
  provisioning/llmfit.sh
  chat-interface/libre-chat.sh
  templates/<component>/   envsubst templates and drop-in files
```

- Component **type** is one of `engine`, `chat-interface`, `proxy`, `provisioning`. The first two are the `<component-type>` values of `easy-cs-ai install` (see [CLI commands](cli-commands.md)).
- The script name is the component name used on the CLI (`install engine ollama` runs `engine/ollama.sh install`).
- A script must work **standalone** (without the CLI): the only external code it needs is `lib/common.sh`. No script may source anything else or locate files relative to itself except through `EASY_CS_AI_LIB`. The one thing a script reads of another is the `describe` of `provisioning llmfit plan`, see [Sizing reads `describe`](#sizing-reads-describe): it stays within this rule, since the siblings are found through `EASY_CS_AI_LIB`, and it works without them. There is no generator at layer 1 (see [decision: VM script generator](decision-vm-generator.md)), so scripts do not have to be concatenable into one file.

## Invocation

```text
<component>.sh <action> [options]
```

Scripts **never prompt**. A missing mandatory parameter is a usage error (exit 2). This is what makes them usable from cloud-init and from the CLI.

### Mandatory actions

| Action | Effect |
| --- | --- |
| `install` | Install and configure the component, start it, verify it, record the state. Also reconfigures when run again with different parameters |
| `uninstall` | Stop and remove what the component installed, remove its state. Never removes shared system packages (Docker, `jq`…) nor user data unless `--purge` is given |
| `status` | Print the live status as JSON (see below) |
| `describe` | Print static metadata as JSON (see below), without needing root or any installed state |

### Type-specific actions

Components of one type expose the same actions, so switching is one parameter:

| Type | Actions |
| --- | --- |
| `engine` | `add-model <name>`, `remove-model <name>`, `list-models` |
| `proxy` | `add-upstream <name> <url>`, `remove-upstream <name>`, `add-site <name> <url>`, `remove-site <name>`, `list-upstreams`, `show-key`, `show-certificate [--names]` (the certificate nginx serves, [spec](spec-maintenance-commands.md#1-component-proxy-nginx-show-certificate)), `rotate-key [--api-key-file]` (a new API key, the link file rewritten, [spec](spec-maintenance-commands.md#2-component-proxy-nginx-rotate-key)), `export-link` (proposed: writes the link file of the VM, [spec: several VMs](spec-multi-vm.md#proxy-nginx-export-link)) |
| `chat-interface` | `add-endpoint <name> <url> [--model <model>] [--api-key-file <path\|->] [--ca-file <path>] [--created-by <who>] [--replaces <old-name>]` (`--replaces` removes the old endpoint, its key and certificate in the same change: one recreation; `--dry-run` prints `{dry_run, url, key, certificate, changed}` with `changed\|same`, never a value), `remove-endpoint <name>`, `list-endpoints` (read-only: `[{name, url, model, created_by}]`, never a key) |
| `provisioning` | `suggest` (text, or JSON with `--json`), `check <model>` (JSON on stdout), `size <model>` (JSON on stdout), `plan [<model>[@<engine>]…] [--component <type>/<name>]… [--json-file <file>]` (text, or JSON with `--json`; `--json-file` also writes the JSON document to a file and keeps the text on stdout, [spec](spec-model-fit.md#writing-resources-in-the-interactive-session)) |

Output of the actions that return something other than the standard `status` / `describe` / `list-models`:

- `proxy add-upstream`, `proxy add-site` and `chat-interface add-endpoint` print `{ "url": "…" }` on stdout: for the proxy, the URL under which the model is now reachable from outside (through HTTPS); for the chat interface, the URL of the declared endpoint, which is the **internal** URL it was given (when linked by `add`, the chat interface and the engine share the machine, see [decision: LibreChat install](decision-libre-chat-install.md#4-reaching-the-models-from-the-container)). The proxy URL is what an external client uses, the CLI does not feed it to the chat interface. Idempotent: calling again with the same arguments prints the same URL.
- `proxy add-site` publishes a **web site** for browsers (the chat interface) on its own HTTPS port, with the proxy's certificate and **without the API key**, and prints its public URL; the API keeps requiring the key on every path (see [decision: LibreChat install](decision-libre-chat-install.md#3-serving-the-web-interface)). `chat-interface add-endpoint` takes the model the endpoint serves in `--model <model>`, which the CLI passes from `add`; without it the chat interface fetches the list of models of the endpoint, which would show every model of the engine under each endpoint. For an engine on another VM, the LibreChat script also takes `--api-key-file` and `--ca-file` (proposed, see [spec: several VMs](spec-multi-vm.md#contract-additions)); `add` never passes them.
- `proxy list-upstreams` prints on stdout a JSON array `[ { "name", "url" } ]` of the models the proxy fronts, `url` being the OpenAI base URL an **external** client uses (the state keeps the internal URL of each model, see [state format](spec-state-format.md#type-specific-fields)). Its behaviour (read-only, exit codes, no secret printed) and what it is for are in [spec: several VMs](spec-multi-vm.md#proxy-nginx-list-upstreams).
- `provisioning` has no service: its `status` reports `running` when the command is present and `healthy` when `llmfit recommend --json` answers with valid JSON, and its state has no `service` or `endpoint`. `provisioning check <model>` prints `{ "fits": true|false|null, "reason": "…" }` and exits 0 in the three cases (`null`: llmfit does not know the model, which is not a verdict, so the caller warns and goes on); a failure to evaluate (llmfit error) is exit 1. It is a thin wrapper, see [Wrapping native tools](#wrapping-native-tools): the verdict is read from llmfit's own output with `jq`, the fit computation is never redone by the project.
- `provisioning recommend` no longer exists: it was a passthrough of `llmfit recommend --json` that added only the `--target-*` translation, which `suggest` and `check` carry. Anyone who wants llmfit's raw output runs `llmfit recommend --json` directly (llmfit's own flags `--ram`, `--memory`, `--cpu-cores`). This removes an action, so it is a breaking change of the contract for a caller that used it; the `status` health check is unaffected, it calls the llmfit binary itself.
- `provisioning suggest` and `provisioning plan` are **for people first**: without `--json` they print a text on stdout (what the interactive generator shows as it is, and what an administrator reads from the command line), with `--json` the document described below, which is what a program or an agent uses. The text is rendered by the action from that same document. For `suggest` the text is a numbered list, one model per line, `<n>) <name> <fit level>, needs <x> GB`, or one sentence when there is none; the generator relies on the `<n>) <name>` start of the lines to let the administrator pick by number, so this part of the text is stable and tested, the rest is not. For `plan` the text is the recommendation as the [generator](spec-model-fit.md#recommended-vm) displays it. The progress lines (`sizing <model> …`) go to stderr in both modes.
- `provisioning suggest --json` prints `{ "models": [ { "name", "llmfit_name", "fit_level", "memory_required_gb", "score" } ] }` (`name` is the Ollama tag, what `add` takes; `llmfit_name` the Hugging Face name), at most `-n <count>` entries (default 10), and `{ "models": [] }` (exit 0) when llmfit finds nothing for these specs. It takes the `--target-*` options like `check`; without any, it sizes for the local machine, which a caller preparing another machine must not do (the generator and the agent give at least one spec).
- `provisioning plan <model>… --json` prints the recommendation of the [generator](spec-model-fit.md#recommended-vm) as one JSON document: `context`, `chat_interface` (as given), one entry per model sized (the figures of `size` and `typed`, the name as given, minus any `@<engine>`), `unsized` (the names llmfit could not size, never guessed), `vcpu` (`--target-cpu-cores`, else `null`), and for each of the two quantisations `best` and `default` the RAM of a VM without GPU, the GPU memory and RAM of a VM with a GPU, and the disk, **each as the model figure, the estimated margin and the total** (`quantisations.<best|default>.<ram_no_gpu|gpu_memory|gpu_ram|disk>`, with `model_gb`, `margin_gb`, `total_gb`, and the parts of the margin in `margin_parts` or `margin_basis`); `quantisations` is `null` when no model could be sized. With the [declared resources](spec-model-fit.md#declared-resources) a model argument may be `<model>@<engine>`, and the entry of the model then carries `name` without the `@<engine>` and an `engine` key (`null` when the argument had none); `--component <type>/<name>` (repeatable) names a component of the VM, `--chat-interface` staying as its shorthand and the document keeping `chat_interface` (true when a chat interface is named); the document gains `components` (one entry per component named: `type`, `name`, `declared`, and for a declared one `ram_gb`, `disk_gb`, `source`) and `undeclared` (the names without `resources`, never guessed). The rules of these arguments, and of a call with components and **no model**, which answers with `models: []`, `quantisations: null` and a `stack` (`vcpu` is kept), are in [spec: model fit](spec-model-fit.md#a-stack-with-no-model). **Breaking change: the keys of two parts.** `gpu_ram.margin_parts` and `disk.margin_parts` change from one lump each to the shape of `ram_no_gpu.margin_parts` (`system`, `engine`, `chat_interface` and one key per other type named, see [spec: model fit](spec-model-fit.md#declared-resources) for the keys and for why the old ones are not kept); the other keys of the document, `ram_no_gpu.margin_parts` and `gpu_memory.margin_basis` included, keep their names. The estimated margin, its constants and its rounding are defined in this action and nowhere else: the generator formats the document and an agent reads it, so neither redoes the arithmetic and the two cannot disagree. Like `size`, it needs no engine and runs whatever this machine is. A model that cannot be sized is listed in `unsized`, and the exit code stays 0 as long as the command itself ran; with no model **and no component** it is a usage error (exit 2).

An engine either serves all its models from **one process** (Ollama), or runs **one instance per model** (vLLM, which serves a single model per process). The `engine` actions are the same in both cases, see [Engines with one instance per model](#engines-with-one-instance-per-model).

These are the "component commands" mirrored by `easy-cs-ai component <type> <name> <action> …` (e.g. `easy-cs-ai component engine ollama list-models`). `easy-cs-ai add` orchestrates them: `provisioning check` → `engine add-model` → `proxy add-upstream` if needed → `chat-interface add-endpoint`.

## Parameters

- Options use `--kebab-case value`. Every option also has an environment variable `EASY_CS_AI_<COMPONENT>_<OPTION>` in upper snake case (`--port` for Ollama → `EASY_CS_AI_OLLAMA_PORT`).
- Precedence: command line > environment > built-in default.
- Parsing lives in one function of the script (`parse_args`), so options are handled in one place.
- Common options, accepted by every action unless it makes no sense: `--help`, `--version`, `--verbose`, `--dry-run`, `--json`.
- **`--version` has two meanings**: alone, it prints the script version (common flag); followed by a value (`--version 0.35.1`, or `--version=0.35.1`), it selects the component version to install. The component version can also come from `EASY_CS_AI_<COMPONENT>_VERSION`.
- `install` also accepts `--default`: make this component the default of its type (see [state format](spec-state-format.md#defaults)). The CLI forwards it as it is, so a generated standalone script behaves the same.
- `install` also accepts `--keep-options` ([decision](decision-reinstall-options.md)): an option that is not given (neither on the command line nor in the environment) takes the value recorded in the `params` of the state instead of its default; an option recorded that the component no longer has is ignored with a `WARN`; with nothing recorded it changes nothing. The other actions refuse it (exit 2), and it is not an option of `apply`. Without the flag, `install` takes an option left out from its default and prints one `WARN` per recorded option that goes back to a different value, before changing anything. The CLI forwards the flag as it is.
- `--dry-run` prints what would be done (packages, files, units) on stderr, changes nothing, and exits 0 if the real run would pass preflight.
- Unknown options are a usage error (exit 2), never ignored. So are an option that does not apply to the action, an option given before the action and an unexpected argument, before anything changes ([spec](spec-cli-options.md)). `<script> check-options <action> …` checks a command line and does nothing else: the CLI calls it before it installs anything.

### Wrapping native tools

**What a tool already does, the tool does.** A script never reimplements a feature of the component it installs (pulling a model, listing models, validating a configuration, hardware detection…): it calls the tool's own command and adds only what the conventions of this contract require.

| Action | Native command it wraps | What the wrapper adds |
| --- | --- | --- |
| `engine list-models` (Ollama) | the engine's own API (`GET /api/tags`; `ollama list` is a table for humans) | JSON on stdout, reduced to `name`, `size`, `modified_at` with `jq` |
| `engine add-model` (Ollama) | `ollama pull` | size-aware wait, state, journal |
| `engine remove-model` (Ollama) | `ollama rm` | state, journal |
| `provisioning size <model>` | llmfit's own output: `llmfit info <name> --json` for a very large machine and for a tiny one, with and without GPU memory, the name found as for `check` | `name`, `moe`, `context` and, for the `best` and the `default` quantisation, `quant`, `disk_gb`, `cpu_gb`, `gpu_gb`, read with `jq`; for the [VM recommendation of the generator](spec-model-fit.md#recommended-vm) |
| `provisioning check <model>` | llmfit's own output: `llmfit info <model> --json`, else `llmfit fit --json` filtered on the Ollama tag (see the [findings](../search/llmfit.md#observed-behaviour-llmfit-1116-run-on-a-cpu-only-machine)) | `fits` (false only for the level `Too Tight`) and `reason` (name, level, mode, memory) read with `jq` |
| `provisioning suggest` | `llmfit recommend --json -n 100000`, with the `--target-*` options translated into llmfit's `--ram`, `--memory` and `--cpu-cores` | the models that carry an Ollama tag and are not `Too Tight`, the best by score first, reduced with `jq` to `name`, `fit_level`, `memory_required_gb`, `score`; for the [model choice](spec-model-fit.md#choosing-models-in-a-session) of the generator and of an agent |
| `provisioning plan <model>…` | one `provisioning size` per model | the [VM recommendation](spec-model-fit.md#recommended-vm): the figures of `size`, plus the estimated margin, computed in one place from the `resources` the components declare (see below) |
| `proxy` configuration check | `nginx -t` before every reload | exit code 6 on failure |

- When the tool's output is already in the required form, it is passed through untouched. Parsing is limited to `jq` over the tool's JSON.
- The component's own commands are reachable, untouched and aimed at the instance the project installed, through `easy-cs-ai exec <type> <name> <command>`, see [spec: CLI](spec-cli.md#native-tool-commands). `describe` declares the program (`native.command`) and the variables to export (`native.env`).

### Secrets

- Never on the command line (see conventions). Accepted channels: `--<name>-file <path>` (file mode must be `0600` or stricter, else exit 2), the environment variable, or `-` to read stdin.
- If a secret is needed and none is given, the script **generates** one (`/dev/urandom`, at least 32 random bytes, base64url) and stores it in `/etc/easy-cs-ai/secrets/<component>.<name>` with mode `0600`, owner root. `install` **never prints a secret**, on a TTY or not: the scripts mostly run unattended (cloud-init in a CloudStack VM, where nobody sees a TTY and the output ends up in `/var/log/cloud-init-output.log`).
- Retrieval channels for a generated secret:
  - the dedicated action, over SSH (`proxy show-key`);
  - to be decided with the [CloudStack integration](spec-cloudstack.md#open-questions) (which does not depend on it: the user pastes the keys): `--credentials-file <path>`, writing the generated secrets to a file (mode `0600`, owner root) at a location chosen by the caller, so an external tool can fetch them without going through the logs.
- When the secret is known in advance (fleet provisioning), the caller passes it through the channels above. Note that on CloudStack the user-data is stored in the CloudStack database, returned by its API and readable from the VM through the metadata service: a secret placed there is not confidential, which the VM post-install layer must document.
- Secrets never appear in logs, `--dry-run` output, `describe`, `status` or the state files.

## Output

- **stderr**: logs, one line each, `[LEVEL] message` with LEVEL in `INFO`, `WARN`, `ERROR`, plus `DEBUG` with `--verbose`.
- **stdout**: reserved for machine-readable output (JSON of `status`, `describe`, `list-models`, `list-upstreams`, `check`, `size`, `suggest --json`, `plan --json`, the `url` of `add-upstream`, `add-site` and `add-endpoint`, or a secret printed on explicit request). Nothing else may write to stdout, including the commands the script runs (redirect them to stderr).
- Dates are ISO 8601 UTC.
- **System journal**: besides stderr, every action that changes the system (`install`, `uninstall`, `add-model`, `remove-model`) writes an event to the journal through `logger -t easy-cs-ai`, see [Action journal](#action-journal).

### Action journal

For support and debugging, each changing action logs two lines, one when it starts and one when it ends, e.g.:

```text
easy-cs-ai: ollama install start version=0.5.7 params=port=11434,bind=127.0.0.1
easy-cs-ai: ollama install end exit=0 duration=48s
```

- Content: component, action, version, **non-secret** parameters (same set as `params` in the state), exit code, duration. Never a secret (same rule as for logs).
- Read with `journalctl -t easy-cs-ai`. Retention and rotation are journald's business; nothing is stored in the [state directory](spec-state-format.md), which stays "declared, not observed".
- Written by one function of `lib/common.sh`, `log_event`, called by the common code around each action so scripts do not repeat it. It is skipped in `EASY_CS_AI_ROOT` mode (replaced by stderr logging like service control).
- Read-only actions (`status`, `describe`, `list-models`, `list-upstreams`, `suggest`, `check`, `size`, `plan`, `show-key`) are not journaled.

### `describe`

```json
{
  "schema_version": 1,
  "name": "ollama",
  "type": "engine",
  "script_version": "0.1.0",
  "component_version": "pinned default, e.g. 0.5.7",
  "requires": [],
  "provides": ["openai-api"],
  "platforms": ["debian", "ubuntu"],
  "health_timeout": 60,
  "service": { "units": ["ollama.service"], "per_model": false, "stop_on_disable": false },
  "native": { "command": "ollama", "env": { "OLLAMA_HOST": "{bind}:{port}" } },
  "resources": { "ram_gb": 1, "disk_gb": 2, "per_model": false, "gpu": { "utilization": 0.9, "fixed_gb": 1 }, "source": "guess", "basis": "…" },
  "options": [
    { "name": "port", "env": "EASY_CS_AI_OLLAMA_PORT", "default": "11434", "secret": false, "description": "…" }
  ],
  "actions": ["install", "uninstall", "status", "describe", "add-model", "remove-model", "list-models"]
}
```

The optional `service` object declares the systemd units of the component (`units`; `per_model: true` when each model also has a unit of its own, listed in the state) and `stop_on_disable: true` when disabling the unit while it runs is not enough to keep the component from starting at boot (LibreChat: its containers restart with Docker): `easy-cs-ai service disable` then stops it too. Adding it is not a bump of `schema_version`, see [spec: service commands](spec-service-commands.md).

`describe` is the single source for `--help` text, CLI completion, and the parameter list that `apply` and the generator validate against.

- `requires` is a list of component **names or types**. A type (e.g. `"proxy"`) means "any installed component of that type"; for the check it is satisfied by any one, and the CLI uses the rank 1 component of the type when it installs the missing requirement with `--defaults` (see [spec: CLI](spec-cli.md#dependencies)).
- An option may carry an optional `warn` entry, `{ "when": "true", "message": "…" }`: the message to show when the option's effective value equals `when` (the default included). The VM script generator shows it in its summary, and the script logs it as a `WARN` at `install`, so a risk that comes with a default (LibreChat's open registration) is read before the VM exists and again when it is installed. Adding the entry is not a bump of `schema_version`.
- An option may declare **when it matters** and **when it is required**, so that a person is asked only what applies and a program learns what a file must hold, with two optional entries of the same shape, `{ "option": "tls", "values": ["provided"] }`: the condition holds when the effective value of the option it names (the default included) is one of `values`. The entry may also be a **list** of such conditions, all of which must hold.
  - `relevant_when`: the option only **matters** when the condition holds. The VM script generator uses it to skip the questions that cannot apply (see [journey, step 3](spec-journey.md#3-options)); nothing else reads it: `install`, `apply` and the validation accept the option whatever the value of the other.
  - `required_when`: the option is **required** when the condition holds, and optional otherwise (an option with no `required_when` is optional). The validation reads it: an option left out of a configuration while its condition holds is the error `missing_option` ([spec: config](spec-config.md#components)), before any side effect, and the generator does not accept an empty answer to it. It is the same rule the script applies at `install` (an `install` without it is exit 2), declared so that it is known **before** running it. `config schema` encodes it, and `catalog`, which prints each `describe` as it is, carries both entries ([spec: capabilities](spec-capabilities.md)).
  - Adding them is not a bump of `schema_version`. The shipped nginx declares, from what its script enforces: `tls-cert` (`relevant_when` and `required_when`, `tls` = `provided`), `tls-email` (`relevant_when`, `tls` = `letsencrypt`; optional, the script says so), `tls-accept-terms` (`relevant_when` and `required_when`, `tls` = `letsencrypt`) and `server-name` (`required_when`, `tls` = `letsencrypt`, which needs an explicit name). `tls-key`, the private key of a `provided` certificate, is a secret **required** with `tls` = `provided` (`required_when`) and **never generated** (`"sources": ["file", "env"]`, below): `{ "generate": true }` for it is the error `secret_source`, so that a configuration that cannot work is refused before the VM exists, not by the script at `install`. Everything a script enforces at `install` about its options is declared this way (nothing is left to be found at run time).
  - A secret option may carry `"sources"`, the list of the sources a configuration may give it among `"file"`, `"env"` and `"generate"` (default: all three, the [channels](#secrets) of the contract). A source outside the list is the error `secret_source` of `config validate`, before any side effect, and `config schema` encodes the object with only the forms allowed. An option whose value cannot be made up (the private key of a certificate, a mail relay password) declares `"sources": ["file", "env"]`: the script never generates it. It is the single mechanism for this need; there is no `generate` flag on the option. The list also lets an option forbid another source (an `env` that the component cannot read, for instance) without a new entry.
- An engine declares the options of **one instance of a model** in `action_options["add-model"]`, the same mechanism as the options of any other action (no key of its own): the `options` of a model of the [configuration](spec-config.md#models) are validated against it and passed to `add-model` as `--<name> <value>`, except the ones that a field of the instance already carries (`force`). It is for an engine that runs one process per model (`per_model`, vLLM) whose instances have their own parameters. Ollama declares none, so every `options` of one of its models is refused (`unknown_option`); the options of vLLM (the share of GPU memory, for instance) are declared when its script is written.
- An option may also carry a `type` (`string`, the default when absent, `integer`, `boolean` or `enum`), `values` (the allowed values of an `enum`) and `min` / `max` (the bounds of an `integer`), so that a program can check a value before running the script: `catalog`, `config schema` and `config validate` use them (see [spec: machine interface](spec-capabilities.md#contract-addition-typed-options-in-describe)). The default stays a string. Adding them is not a bump of `schema_version`.
- An option of an **action** (see `action_options`) may carry `"repeatable": true` (default `false`): it may be given **several times** on one call, each occurrence with its own value (`--component proxy/nginx --component engine/ollama`). It is for action options only: an option of the configuration (`options`) has one value. It combines with `type` (the check applies to each value). A call that repeats an option without it is a usage error (exit 2). Adding it is not a bump of `schema_version`.
- `action_options` is optional: the options of an action other than `install`, keyed by action, in the same form as `options` (`provisioning llmfit` declares there the `--target-*` options of `suggest` and `check`, `--target-cpu-cores` and `--chat-interface` for `plan`, and `--component` (`type` `string`, `repeatable`, value `<type>/<name>`, see [declared resources](spec-model-fit.md#declared-resources))). They are not options of the configuration.
- `resources` is optional (implemented in the shipped scripts and read by `plan`): what the component **adds around the models** on the VM that holds it, as an **estimate for planning**, the input of the [estimated margin](spec-model-fit.md#estimated-margin) of `provisioning llmfit plan`. It is not a minimum, nothing refuses an install that has less, and the script never checks it (the preflight of [`install`](#behaviour-of-install) has its own floors, which `resources` does not replace). Adding it is not a bump of `schema_version`.

  | Field | Meaning |
  | --- | --- |
  | `ram_gb` | RAM the component uses once running, in GB (a number, 0 allowed: the component declares it uses nothing worth counting) |
  | `disk_gb` | Disk the component takes (binaries, images, data at rest), in GB, without the models of an engine, which `plan` counts from llmfit |
  | `source` | How reliable the figures are: `measured` (observed on a real VM), `vendor` (taken from the documentation of the component or of its images) or `guess` (neither). One value for the whole object |
  | `basis` | One sentence saying where the figures come from, shown by `plan` |
  | `per_model` | **Engines only**, default `false`. `true` when the engine runs one instance per model (see [Engines with one instance per model](#engines-with-one-instance-per-model)): `ram_gb` is then counted once per model of that engine, and `plan` also **adds up** the model memory and the GPU memory of its models, since the instances run together (a one-process engine counts its largest model only), see [models loaded together](spec-model-fit.md#models-loaded-together) |
  | `gpu` | **Engines only**, optional: `{ "utilization", "fixed_gb" }`, how the engine turns the model memory into GPU memory (`model ÷ utilization + fixed_gb`). Absent for an engine that has no GPU rule, which `plan` then sizes with a generic one and says so in `gpu_memory.margin_basis` (the component stays declared) |

  `ram_gb`, `disk_gb`, `source` and `basis` are all required when `resources` is present, and a number is never negative. A component **without** `resources` is **undeclared**, which is not the same as declaring 0: `plan` lists it as not covered, like a model it could not size, and never invents a figure for it. `catalog` carries `resources` verbatim, since it prints each `describe` as it is.

  <a id="sizing-reads-describe"></a>

  #### Sizing reads `describe`

  Implemented. `provisioning llmfit plan` needs the `resources` of the components named by `--component <type>/<name>`. It reads them by running `describe` (which needs no root and no state) of `<libdir>/<type>/<name>.sh`, where `<libdir>` is the directory that holds the `<type>/` directories of the package. `EASY_CS_AI_LIB` is the `lib/` directory (the one of `common.sh`, see [Paths and testability](#paths-and-testability)), which is a sibling of the type directories ([Layout](#layout)), so `<libdir>` is its parent: the script reads `$EASY_CS_AI_LIB/../<type>/<name>.sh`. It runs no other action of another script, and writes nothing.

  - **The script stays standalone.** A `plan` run where a named script is absent (llmfit copied alone) does not fail: that component is **undeclared**, listed in `undeclared` and in the `not covered` line, and the exit code stays 0. Nothing is invented.
  - **Same source as the CLI.** The `describe` read is the one `catalog` prints, so the generator, an agent and `catalog` see the same figures. The CLI does not pass them to `plan`.
  - A named component whose `describe` fails or is not valid JSON is undeclared too, with a `WARN` on stderr.
  - The tests of `plan` point `EASY_CS_AI_LIB` at the `lib/` directory of a fake tree whose components (siblings of that `lib/`) declare `resources`, or lack the script, see [spec: model fit](spec-model-fit.md#definition-of-done).
- `endpoint` is optional and for engines: `{ "protected": true | false }`, **whether the engine enforces HTTPS and an API key itself**, so that `add` does not wrap it with the proxy (absent means `false`, as for every shipped engine today). It is the static counterpart of the `endpoint.protected` the script records in its [state](spec-state-format.md#fields): the [validation](spec-config.md#what-a-model-needs) reads it to know whether a model needs a proxy before anything is installed, and the state stays what `add` reads at run time. The two must agree. Adding it is not a bump of `schema_version`.
- `native` is optional: `command` is the component's own program, run by `easy-cs-ai exec <type> <name> <command>`, its arguments untouched (see [spec: CLI](spec-cli.md#native-tool-commands)); `env` maps variables to export to templates over the recorded `params` (`{bind}`, `{port}`…), so the program reaches the instance the project installed. For a Docker Compose component, `command` is `docker compose -f {compose_file}` (from the state `service`). Omitted when the component has nothing to run natively.

### `status`

```json
{ "schema_version": 1, "name": "ollama", "installed": true, "running": true, "healthy": true, "version": "0.5.7" }
```

`status` probes the real system (unit state, health endpoint) and compares it to the recorded state; it does not trust the state file alone. Exit code: 0 if healthy, 6 if installed but not healthy, 4 if not installed. `proxy nginx status` also carries `certificate_names`, the DNS names and addresses of the certificate it serves, probed from the certificate, see [spec: several VMs](spec-multi-vm.md#the-certificate-of-the-engine-vm).

## Exit codes

| Code | Meaning |
| --- | --- |
| 0 | Success, including "nothing to do" |
| 1 | Unexpected runtime error |
| 2 | Usage error: bad or missing option, unknown action |
| 3 | Unsupported platform (distribution, architecture, missing systemd or GPU when required) |
| 4 | Precondition not met: not root, required component not installed or not running, target not installed |
| 5 | Network or download failure (checksum mismatch included) |
| 6 | Post-install verification failed (health check) |

Anything else is reserved. The CLI maps these codes to its own messages.

## Behaviour of `install`

Phases, in order. A failure in any phase stops the script with the matching exit code; the state is written only at the end of a fully verified install. What the script creates along the way is recorded in the [pending manifest](spec-state-format.md#pending-manifest) **before** each creation, so a failed install can always be cleaned by `uninstall`, which does not rely on the state alone.

1. **Preflight**: root, supported platform, `systemd` running as init (see [Platform](#platform)), `requires` satisfied (the script **checks** other components, it never installs them), free disk/RAM when it matters (Ollama: 6 GB on `/usr/local` and 2 GB on `/var/tmp`, the archive weighs about 1.4 GB with its GPU libraries), port not taken by another process (unless the component's own unit is the one listening, on a re-run). No side effect.
2. **Acquire**: take the component lock (see [Locking](#locking); busy → exit 4). Download with checksum verification; versions are **pinned** in the script, `--version` overrides.
3. **Install**: system packages through `apt-get` (non-interactive, `DEBIAN_FRONTEND=noninteractive`), binaries to `/opt` or `/usr/local`, Docker installed by the script when the component needs it and absent.
4. **Configure**: generate whole files from templates or drop-ins (see conventions). Written atomically (temp file in the same directory, then `mv`), with explicit owner and mode.
5. **Start**: enable and start the service (a `systemd` unit, which for a Docker-based component runs `docker compose`).
6. **Verify**: poll the component's health endpoint every 2 s, up to the health timeout. Failure → exit 6. See [Health check](#health-check).
7. **Record**: write the component state, including its `default` flag: true for the first component of its type, or when `--default` is given (see [state format](spec-state-format.md#defaults)). This is done through the `state_*` helpers, which take the state lock for the few seconds of the write; under that same lock, `requires` is checked again, so a dependency uninstalled meanwhile is detected (exit 4, state not written).

### Health check

- Each script has a **default health timeout**, declared in `describe` as `health_timeout` (seconds), and overridable with `--health-timeout <seconds>` (env `EASY_CS_AI_<COMPONENT>_HEALTH_TIMEOUT`). `lib/common.sh` provides one `wait_for_http` used by all scripts, so this is the only mechanism.
- **Fail fast**: if the service unit enters `failed` (or the container exits) while polling, stop at once with exit 6, without waiting for the timeout.
- On failure, log the last probe result and the last lines of the service log (`journalctl` / `docker compose logs`) on stderr, never secrets.
- The check proves the component answers; it does **not** include model pulls or loads, which are the business of `add-model` (size-dependent, with its own wait).
- Starting values, estimated from the component findings and **to be confirmed by the integration tests** (measured on a minimal VM, then set with margin, roughly 3× the observed time). Measured so far on an Ubuntu 24.04 VM with 4 vCPU (see [tests](../tests/README.md#integration-tests-on-a-vm)): LibreChat answers 25 to 30 s after the start with the images present, nginx and Ollama within a few seconds; vLLM and the other platforms are not measured:

| Component | Probe | Default timeout |
| --- | --- | --- |
| nginx | request through the proxy: 401 without key, success with key | 30 s |
| llmfit | `llmfit recommend --json` outputs valid JSON (a command, not a service) | 60 s |
| Ollama | `GET /api/version` | 60 s |
| AnythingLLM | `GET /api/ping` | 120 s |
| LibreChat | `GET /health` (`/readyz` to check) | 300 s |
| vLLM | `GET /health`, depends on the model | 600 s |

### Engines with one instance per model

vLLM cannot start without a model, so for such an engine the phases differ:

- `install` runs Preflight, Acquire, Install and Configure only (software, GPU check, a systemd template unit such as `vllm@.service`; what "software" is for vLLM is proposed in [decision: vLLM install](decision-vllm-install.md)). **Start and Verify are skipped**, since nothing can run yet. The state is recorded with an empty `models` list: "installed, no model" is a valid state.
- `add-model <name>` creates one **instance** for the model (its own unit, port and options), starts it, runs the Verify phase with the engine's health timeout (600 s for vLLM, `--health-timeout` overrides), then records the model with its `unit` and `port` in the state. On failure the instance is removed and the state left untouched (exit 6).
- `remove-model` stops and removes the instance. `list-models` reads the instances from the state.
- The port of an instance is allocated by the script from a base port (`--base-port`, vLLM default 8001), first free one upward, and recorded in the state. The allocation runs under the engine's component lock, which already serializes all its `add-model` actions, so the state lock is not held while the instance starts and is verified (up to 600 s). A port taken by another component is caught by the port probe before the start.
- `status` probes every declared instance. The engine is `healthy` when **all** its instances answer, and an engine with no instance is healthy ("ready to receive a model"). The JSON gains a `models` array of `{ "name", "running", "healthy" }`.
- `uninstall` stops and removes every instance; model data is kept unless `--purge`.
- GPU memory is shared between instances. The [sizing](spec-model-fit.md#models-loaded-together) counts the instances together (a sum over the models, so it is a safe upper estimate). How the share is set (explicit `--gpu-memory-utilization` per model, or computed from the VRAM and the model size given by llmfit) is an open question; until settled, a script may refuse a second model with a clear message (exit 4).

Engines with a single process (Ollama) keep the standard phases and have no `unit` or `port` per model.

### Platform

- **`systemd` is mandatory.** The target is new Debian/Ubuntu VMs built from controlled templates, where it is the default init; the contract relies on it (unit state probes, drop-ins, template units such as `vllm@.service`, fail-fast on a `failed` unit, `journalctl` diagnostics), as do the third-party installers (Ollama, Docker).
- The preflight checks that systemd is the running init (`/run/systemd/system` exists). If not, exit 3 with a message naming the missing prerequisite.
- No `sysvinit` fallback and no "run in a container" mode: the scripts install onto the host (see [packaging](decision-packaging.md)), and a second init path would double the test matrix for no target.
- Service operations stay isolated in a few functions of `lib/common.sh` (`systemd_enable_now` and the like), so a fallback could be added there later without touching the scripts. Revisit only if a distribution without systemd is actually requested.
- Consequence for tests: a plain Docker container has no systemd, so integration tests run on **VMs**, or on system containers that embed systemd (Incus/LXD, or a privileged Docker container with a systemd image). The `bats` unit tests are unaffected, since `EASY_CS_AI_ROOT` mode replaces service control by logging.

### Idempotence

Running `install` again must converge, never break:

| Situation | Behaviour |
| --- | --- |
| Same version, same parameters | No change, exit 0, log `already installed` |
| Same version, different parameters | Re-render configuration, restart only if the rendered files changed, update state |
| Different `--version` | Upgrade in place; user data (models, databases) kept |
| Previous run failed halfway | Resume: every step checks before acting; the pending manifest is kept and completed, not restarted |

A configuration file is rewritten only if its rendered content differs from what is on disk, so a restart is never triggered needlessly.

### `uninstall`

Stops and disables the service, removes the files recorded in the state (`files` list) **and in the pending manifest**, removes the component state and the manifest, and removes it from the defaults. A component with a manifest but no state (failed install) is cleaned the same way and exits 0; "not installed" (exit 4) means neither a state nor a manifest exists. Paths already absent are ignored. Data directories (models, databases) are kept unless `--purge`, which also removes the system user the component created (e.g. `ollama`); without it the user stays, since it owns the kept data. **What a component does with its secrets is its own rule, stated in its finding**: nginx removes its API key and its TLS key with the rest, since they protect no data; LibreChat keeps the secrets that unlock its database (`db.env`, `libre-chat.env`) and removes them only with `--purge`. The API key of an endpoint added for an engine on another VM ([spec: several VMs](spec-multi-vm.md#contract-additions)) follows LibreChat's rule, since it sits with them: kept by `uninstall`, removed by `--purge` or by `remove-endpoint`. That key can be read again on the engine VM with `proxy nginx show-key`, so keeping it costs nothing but a file on a VM that may be decommissioned. A **public** file written by an action after `install` (the certificate of such an endpoint) is recorded in `files`, so `uninstall` always removes it. Uninstalling a component another one depends on (`requires` in the state) fails with exit 4 unless `--force`.

## Locking

Two kinds of lock (`flock`), for two different jobs. Mixing them in one lock would hold it for minutes (a vLLM model start, a LibreChat image pull) and make every other script time out.

| Lock | File | Protects | Held for | If busy |
| --- | --- | --- | --- | --- |
| **State lock** | `/var/lib/easy-cs-ai/.lock` | Read-modify-write of state files, `defaults_set` (see [state format](spec-state-format.md#writing-rules)) | A few seconds at most | Waits up to 60 s, then exit 1 |
| **Component lock** | `/var/lib/easy-cs-ai/locks/<type>-<name>.lock` | Every action that changes that component: `install`, `uninstall`, `add-model`, `remove-model`, `add-upstream`, `remove-upstream`, `add-site`, `remove-site`, `add-endpoint`, `remove-endpoint` | The whole action, including downloads and health waits | **Fails at once**, exit 4: `another action is running on <name> (<action>, pid <n>)`. `--lock-timeout <seconds>` (env `EASY_CS_AI_<COMPONENT>_LOCK_TIMEOUT`) waits instead |

Rules:

1. **Order**: component lock first, then state lock, never the reverse. A script holds at most one component lock, so no deadlock is possible.
2. **Never held over slow work**: the state lock is taken only inside the `state_*` / `defaults_*` helpers of `lib/common.sh`, for the duration of one read-modify-write. Scripts never call `with_state_lock` around code that itself calls those helpers.
3. **Not reentrant**: `flock` is not. `with_state_lock` and `with_component_lock` export `EASY_CS_AI_LOCK_HELD` (list of held locks); taking a lock already in the list is a bug and ends with `die 1` and a clear message, instead of a silent hang.
4. **Descriptors**: a child process inherits the open lock descriptor and would keep the lock after the script ends. `with_state_lock` (descriptor 9) and `with_component_lock` (descriptor 8) therefore run their command with both descriptors closed (`8>&- 9>&-`), the lock staying held by the calling shell until the command returns. Scripts must not use descriptors 8 and 9 for anything else.
5. **Readers take no lock**: `status`, `describe` and the read-only actions rely on atomic writes (`mv`). A reader that finds several defaults for one type re-reads once before failing (see [state format](spec-state-format.md#defaults)).
6. **Crash safety**: `flock` is released when the process dies. Lock files are never removed, an unlocked leftover file is harmless; the `pid` shown when busy is informative only (written in the file after the lock is taken).
7. **Orchestration** (CLI `add`, `remove`, `uninstall --all`) holds no lock itself: each script takes its own component lock, and the CLI's own state writes go through the `state_*` helpers (see [spec: CLI](spec-cli.md#steps)).

## Paths and testability

| Variable | Default | Role |
| --- | --- | --- |
| `EASY_CS_AI_ROOT` | `/` | Prefix applied to every absolute path the script writes (`/etc`, `/var/lib`, `/opt`), so `bats` tests run against a temporary directory without root |
| `EASY_CS_AI_STATE_DIR` | `/var/lib/easy-cs-ai` | State |
| `EASY_CS_AI_CONFIG_DIR` | `/etc/easy-cs-ai` | Generated configuration and secrets |
| `EASY_CS_AI_LIB` | directory of the script `/../lib` | Location of `common.sh` |

With `EASY_CS_AI_ROOT` set, the script skips package installation, service control, user creation, downloads and the health check (they are replaced by logging; the platform and root checks are skipped too), so unit tests exercise argument parsing, templating, state writing and idempotence. Real installs are covered by the integration tests in fresh VMs or systemd-enabled system containers (see [tests](../tests/README.md)).

## `lib/common.sh`

Provides at least:

- logging: `log_info`, `log_warn`, `log_error`, `log_debug` (on with `--verbose`, which exports `EASY_CS_AI_VERBOSE` so child scripts inherit it), `log_event <message…>` (journal, see [Action journal](#action-journal); in `EASY_CS_AI_ROOT` mode it writes an `[INFO] (journal, test mode) …` line on stderr instead), and `die <exit-code> <message>`;
- exit code constants `EXIT_OK`, `EXIT_ERROR`, `EXIT_USAGE`, `EXIT_UNSUPPORTED`, `EXIT_PRECONDITION`, `EXIT_NETWORK`, `EXIT_VERIFY` (see [Exit codes](#exit-codes));
- paths: `is_test_root`, `root_path <absolute-path>` (applies `EASY_CS_AI_ROOT`), `state_dir`, `config_dir` (see [Paths and testability](#paths-and-testability)). `EASY_CS_AI_STATE_DIR` and `EASY_CS_AI_CONFIG_DIR` are logical paths, the prefix is applied to them;
- `require_root` (skipped in `EASY_CS_AI_ROOT` mode), `require_platform`, `require_component <name>`;
- options: `parse_common_options <args…>` consumes `--help`, `--version`, `--verbose`, `--dry-run` and `--json`, read back with `wants_help`, `wants_version`, `is_dry_run` and `wants_json` (private variables, not environment settings), and leaves the other arguments in the array `COMMON_REST`; `set_option <component> <option> <value>` (value from the command line), `set_option_default <component> <option> <default>`, `get_option <component> <option>` (precedence: command line, then environment, then default); `reject_unknown_options <args…>` (exit 2);
- secrets: `read_secret <file|->` (file of mode `0600` or stricter, else exit 2, or stdin), `generate_secret` (32 random bytes, base64url);
- `with_state_lock <command…>` (waits 60 s), `with_state_lock_timeout <seconds> <command…>`, `with_component_lock <type> <name> <action> <command…>`; the lock descriptors 8 and 9 are reserved (see [Locking](#locking));
- `render_template <template> <destination> <mode> <owner>` (envsubst over the environment, atomic, returns 0 when changed and 10 when identical; the template is a real path, the destination a logical absolute path to which `EASY_CS_AI_ROOT` is applied, and the owner is not changed in test mode);
- `apt_install` (skips installed packages), `ensure_docker` (Docker and the Compose v2 plugin from Docker's own apt repository, same package names on Debian and Ubuntu, unless they are already there; shared, so never removed by `uninstall`, see [decision: LibreChat install](decision-libre-chat-install.md#1-docker-installation-ensure_docker)), `docker_ready`, `systemd_enable_now`, `systemd_restart`, `systemd_disable_now`;
- `pending_begin <type> <name>` (selects the component the `track_*` functions record for, creates the manifest or reuses it), `pending_read <name>`, `pending_remove <name>`;
- `wait_for_http <url> <timeout> [<unit> [<interval>]]`: polls every `interval` seconds (default 2), returns 0, or 6 on timeout or as soon as `unit` is failed (`""` to skip that check), and never dies itself (see [Health check](#health-check));
- `track_file <path>`, `track_unit <unit>`, `track_data_dir <path>`: record in the pending manifest **before** creating the file, enabling the unit or creating the data directory (see [state format](spec-state-format.md#pending-manifest)); `render_template` and `systemd_enable_now` call them themselves, so scripts rarely do;
- `state_read <component>`, `state_write <component> <json>`, `state_remove <component>`, `state_list [<type>]`, `defaults_get <type>`, `defaults_set <type> <name>` (see [state format](spec-state-format.md#helpers)). They need `jq` (exit 4 without it).

Every function is covered by `bats` tests; `shellcheck` runs on the library and on every script.

## Definition of done for a script

- Implements the four mandatory actions and the type-specific ones.
- `describe` output is valid against the schema above.
- `shellcheck` clean; `bats` tests for options, secrets handling, idempotence and state in `EASY_CS_AI_ROOT` mode.
- Integration test: `install` twice on a fresh Debian and Ubuntu LTS VM (or system container with systemd, see [Platform](#platform)), `status` healthy, `uninstall` leaves the system as found (except shared packages). Also: an `install` killed after Configure (simulated failure at each phase), then `uninstall`, leaves the system as found.
- Documented in its component finding under [search](../search/README.md) when it differs from the general behaviour.

## Open questions

- Whether a `--credentials-file` option is wanted to hand generated secrets to an external tool (see [Secrets](#secrets)), to be settled with the CloudStack integration.
- Confirm or adjust the health timeouts (see [Health check](#health-check)) with measurements from the integration tests.
- Persistence of the journal (see [Action journal](#action-journal)): on some images it does not survive a reboot unless `/var/log/journal` exists. To check on the CloudStack templates; if needed, the first install creates that directory, or events also go to a file rotated by `logrotate`.
- GPU memory sharing between vLLM instances (see [Engines with one instance per model](#engines-with-one-instance-per-model)), and the actual behaviour with several instances on one GPU, to be tested.
