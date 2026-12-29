# Spec: CLI

[← Back to docs](README.md)

**Status:** accepted. **Implemented**: the split of the former `generate` into `config new` (creates a configuration), `config edit <file>` (edits one) and `script` (generates the scripts from a configuration), see [`config edit`](#config-new-and-config-edit-the-sessions) and [`script`](#script). What concerns a configuration that names several VMs (`apply --vm`, one script per VM) is implemented for the format of version 1, see [spec: several VMs](spec-multi-vm.md). **Format version 2** ([spec: config](spec-config.md#format): a file always has a `vms` array, even for one machine, and the name of a lone VM is optional) is decided, not implemented: `apply` needs `--vm` only when the file has several VMs, and `script` writes `<output>-<vm>.<extension>` for a VM that has a name (a session always names it), and exactly `<output>` for a lone VM that has none.

## Purpose

The `easy-cs-ai` CLI is the layer 2 entry point. It is a thin `git`-style dispatcher over the layer 1 scripts (see [packaging](decision-packaging.md)), plus the commands that do their own work (`status`, `install`, `uninstall`, `add`, `remove`, `apply`), which combine several scripts. This spec fixes how a command line is resolved, what each command does step by step, how failures are reported and what is undone on error.

It builds on the [script contract](spec-script-contract.md) (actions, `describe`, exit codes) and the [state format](spec-state-format.md); it does not repeat them. [CLI commands](cli-commands.md) stays the short overview.

Out of scope: the interface of the generator behind `config` and `script`, see [spec: VM script generator](spec-vm-generator.md).

## Installed layout

```text
/usr/bin/easy-cs-ai                     the dispatcher
/usr/lib/easy-cs-ai/
  lib/common.sh
  engine/ollama.sh  proxy/nginx.sh  …   the layer 1 tree, as in the contract
  templates/
```

- The dispatcher sets `EASY_CS_AI_LIB` to `/usr/lib/easy-cs-ai/lib` and runs the scripts from there. It sources `lib/common.sh` itself for `log_*`, `die`, the lock helpers (`with_state_lock`, `with_component_lock`) and the state helpers.
- The tarball has the same tree under any directory; the dispatcher finds it through `EASY_CS_AI_HOME` when set, else `../lib/easy-cs-ai` relative to itself, else `../../install_scripts` (the source tree: the dispatcher is `package/bin/easy-cs-ai`), else `/usr/lib/easy-cs-ai`.
- `EASY_CS_AI_ROOT`, `EASY_CS_AI_STATE_DIR` and `EASY_CS_AI_CONFIG_DIR` are honoured and passed through, so the CLI is testable with `bats` like the scripts.

## Command line

```text
easy-cs-ai [global options] <command> [arguments…]
```

| Command | Effect |
| --- | --- |
| `status` | List installed components with their live status |
| `install <type> <name> [options…]` | Install a component |
| `install [<type>] --defaults` | Install the default choices (a whole stack, or the default component of a type) |
| `uninstall <type> <name> [options…]` | Uninstall a component |
| `uninstall --all` or `uninstall <type> --all` | Uninstall everything that is installed (of a type, or all), without naming components |
| `add <model> [--engine <name>] [--chat-interface <name>]` | Add a model to an engine and wire it |
| `remove <model> [--engine <name>]` | Unwire a model and remove it from its engine |
| `remove --all [--engine <name>]` | Remove every model (of one engine, or of all) |
| `apply <file\|-> [--vm <name>] [--prune] [--upgrade]` | Make the machine match a configuration file (`--vm` selects one VM of a file that has several; not needed with one) |
| `config new` | The interactive session that **creates** a configuration and writes the configuration file. It writes no script |
| `config edit <file>` | The interactive session that **edits** a configuration and writes the configuration file. It writes no script |
| `script <file> [--output-in <dir> \| --output-as <dir>] [package options…]` | Generate the parameterless VM post-install script from a configuration, one per VM when it names several. It never prompts |
| `run-phase <install\|link> <bundle> …` | **Proposed, for the generated scripts, not for daily use**: run one phase of the scripts of a VM as a sequence of the other commands, see [`run-phase`](#run-phase) |
| `relink <link-file>… [--host <engine-vm>=<host>] [--endpoint <name>=<model> [--as <new-name>]] [--keep-link-files]` | Repoint the existing endpoints of this web VM to the new address, key or certificate of an engine VM, from its link file: no bundle, no generation (implemented), see [spec: maintenance commands](spec-maintenance-commands.md#4-easy-cs-ai-relink) |
| `catalog`, `host`, `config validate`, `config schema`, `guide` | Read-only discovery and validation for a person as well as for a program or an AI agent, see [spec: capabilities](spec-capabilities.md) |
| `exec <type> <name> <command> [arguments…]` | Run the component's own program (`ollama`, `nginx`…) aimed at the instance installed by easy-cs-ai (its address, its Compose file), the tool's arguments untouched, see [Native tool commands](#native-tool-commands) |
| `component [<type>]` | List the component types and their components, or the components of one type, see [Dispatch](#dispatch) |
| `component <type> <name> <action> [arguments…]` | Component command: an action of the contract, forwarded to the script |
| `integration [<name>]` | List the integrations (a cloud or a hypervisor where the VMs of a configuration are created), or the help of one, see [Integrations](#integrations) |
| `integration <name> plan\|apply\|status\|destroy <file> --target <file> […]` | The four verbs of an integration ([spec](spec-integration-commands.md)): create the VMs of a configuration in the place the target file names, then run [`deliver`](spec-deliver.md) |

- `<type>` is one of `engine`, `chat-interface`, `proxy`, `provisioning` (the contract types). `install` accepts all four, since `proxy` and `provisioning` are required by other commands (see [Dependencies](#dependencies)). The types are values of the commands, never commands: see [the decision](decision-component-command.md).
- **Global options**, accepted before the command: `--help`, `--version`, `--verbose`, `--dry-run`, `--json`. After the command, `status`, `add`, `remove`, `apply`, `config`, `catalog`, `host`, `guide`, `run-phase` and `relink` accept the last three too; for `install` and `uninstall`, `--json` is the CLI's and `--dry-run` goes to the components, which print their own plan; after a component command they are forwarded as they are, since the scripts accept the same ones, and `script` accepts the last three itself (`--json`, `--dry-run`, `--verbose`; `config` takes `--dry-run` and `--verbose`, a session being interactive, `--json` is refused); after `exec` they belong to the tool, so they go **before** `exec`.
- **General commands and component commands are kept apart.** A component is always addressed by its type followed by its name (`engine ollama`), never by its name alone, and its own commands go through `component`. The first word of the command line is therefore always a general command (`status`, `install`, `uninstall`, `exec`, `component`, `integration`, `add`, `remove`, `apply`, `config`, `script`, `catalog`, `host`, `guide`, `help`, `version`): this set is the only reserved one. A component type is never the first word, so a new type (or a new component) takes no word of the root, and a new command cannot clash with a type or a component. **An integration is not a component** (it creates VMs, it installs nothing in one): it has its own group, `integration`, with the same rule ([decision](decision-integration-command.md)).
- **An integration is a value of `integration`, never a command.** `easy-cs-ai integration kvm apply …`, not `easy-cs-ai kvm apply …`; a name of integration as the first word is an unknown command (exit 2) whose hint says `integration`.
- **Readable names: words are separated by hyphens.** Every option, command, type and component name is lowercase words joined by hyphens (`--chat-interface`, `--keep-link-files`, `--server-name`), never run together (`--chatinterface`, `--keeplinkfiles`) and never in camel case or with underscores. This also holds for the environment variables' option names (`EASY_CS_AI_…` is the same name in capitals with underscores) and for the options of the scripts and of the generated VM script. It only concerns **our** names: the options of a tool we call (`virt-install --osinfo`, `ollama`, `docker`) are the tool's and are written as it defines them.
- **The old form is gone.** `easy-cs-ai <type> <name> <action>` and `easy-cs-ai <type>` (without `component`) are no longer commands: the first word is an unknown command (exit 2), whose hint says `component` when it is a type (`unknown command 'engine'`, `try: easy-cs-ai component engine …`).
- Like the scripts, the CLI **never prompts**, with one exception: `config new` and `config edit` (the sessions that create and edit a configuration, see [`config new` and `config edit`](#config-new-and-config-edit-the-sessions)); `script`, `config validate` and `config schema` never prompt. Unknown commands, unknown types, unknown component names and missing arguments are usage errors (exit 2) with a message listing the valid values.

### The tree of commands

The command line has two kinds of words (the general commands, then `component` and what follows it), and a flat list hides it. The help text therefore shows **every command in one tree**, drawn with box-drawing characters, so that the whole interface is seen at once, and the same text is what the bare root command prints.

- **Where.** `easy-cs-ai --help`, `easy-cs-ai help` (stdout, exit 0) and `easy-cs-ai` with nothing else (stderr, exit 2 as today, since a command is missing). Same text in the three cases; it replaces the flat `Commands:` list. `--json` does not change it (a human rendering with no JSON form, like the lists of `component`); `catalog --json` stays the program's way to discover what exists.
- **Box-drawing characters, not dashes.** Branches are `├──`, `└──` and `│`. A run of dashes would be read as an option (`--all`, `--json`), and the tree is full of options; the characters made for drawing trees cannot be mistaken for anything typed on a command line. The tree has no color of its own (the colors of [Output](#output) concern the logs and `status`).
- **ASCII fallback, chosen by the locale.** The characters are used when the locale is UTF-8 (`LC_ALL`, else `LC_CTYPE`, else `LANG`, contains `UTF-8` or `utf8`, in any case), whether or not the output is a terminal. Otherwise (`LANG=C`, a bare console) the tree is drawn with `|`, `+-` and `` `- ``, with the same shape, so the help never shows broken characters. `EASY_CS_AI_CHARSET=unicode|ascii` overrides the detection, as `EASY_CS_AI_COLOR` does for colors.
- **Shape.** The text opens with the usage line (the global options, `<command>`) and the sentence for an AI agent (`easy-cs-ai guide` first); the tree follows, its root being `easy-cs-ai`. Each command is a node with a one-line description on the right, in one column. A command with several forms has them as leaves, with their options; the last child of a node is the one that ends the branch (`└──`). The tree follows the nesting of the command line: `component <type> <name> <action>` is three levels under `component`, `config schema` and `config validate` are two under `config`. A line that would pass 100 columns carries no description: the options are the part that cannot be guessed.
- **The components come from the shipped scripts, not from the help.** Under `component`, the types are the contract types in install order (`provisioning`, `proxy`, `engine`, `chat-interface`) and each lists the components found in `<libdir>/<type>/<name>.sh`, so a new component appears in the tree with no change to the CLI, as in [Dispatch](#dispatch). Only names are read: the tree runs no script and needs no root, and the actions are not listed (they come from `describe`, see `component <type> <name> --help`).
- **After the tree**, the line on `--json`, as today, then a line saying that `ecsai` is the short name of `easy-cs-ai` (the same program, see [packaging](decision-packaging.md)). The commands for an AI agent (`guide`, `catalog`, `host`, `config`) are branches of the tree like the others; the way to use them is the `guide`.

```text
Usage: easy-cs-ai [--verbose] [--dry-run] [--json] <command> [arguments]

AI agent or program: run `easy-cs-ai guide` first, it tells how to use this CLI.

easy-cs-ai
│
├── status                                         installed components, live status
├── install                                        install components
│   ├── <type> <name> [--default] [options]        one component
│   └── [<type>] --defaults                        the default choices
├── uninstall                                      uninstall components
│   ├── <type> <name> [--purge] [--force]          one component
│   └── [<type>] --all [--purge] [--force]         everything installed
├── add                                            add a model to an engine and wire it
│   └── <model> [--engine <n>] [--chat-interface <n>] [--no-chat-interface] [--defaults] [--force]
├── remove                                         unwire a model and remove it
│   ├── <model> [--engine <n>]                     one model
│   └── --all [--engine <n>]                       every model
├── apply <file|-> [--vm <n>] [--prune] [--upgrade]        make the machine match a file
├── config                                         the configuration: edit, check, format
│   ├── edit [<file>]                              create or edit a configuration (session)
│   ├── validate <file|-> [--target] [--vm <n>]    check a file, show its plan
│   └── schema                                     the format, as a JSON Schema
├── script <file> [--output-in <dir> | --output-as <dir>] [package options]
│                                                  VM post-install scripts from a file
├── component                                      the types and their components
│   ├── provisioning
│   │   └── llmfit <action> [arguments]
│   ├── proxy
│   │   └── nginx <action> [arguments]
│   ├── engine
│   │   └── ollama <action> [arguments]
│   └── chat-interface
│       └── librechat <action> [arguments]
├── integration                                    create the VMs of a configuration in a cloud or on a hypervisor
│   ├── cloudstack plan|apply|status|destroy <file> --target <file> […]
│   └── kvm plan|apply|status|destroy <file> --target <file> […]
├── exec <type> <name> <command> [arguments]       the component's own program
├── guide                                          how to use this CLI (AI agent, program)
├── catalog                                        what can be installed
├── host                                           this machine: CPU, memory, disk, GPU
├── help
└── version

--json prints one JSON document on stdout instead of the human output (for programs).

`ecsai` is the short name of `easy-cs-ai`: both run the same program.
```

### Dispatch

The CLI resolves names against the scripts actually shipped (`<libdir>/<type>/<name>.sh`), never against a hardcoded list, so a new component needs no CLI change.

| Command line | Resolved to |
| --- | --- |
| `install engine ollama --port 11435` | `engine/ollama.sh install --port 11435` |
| `uninstall engine ollama --purge` | `engine/ollama.sh uninstall --purge` |
| `component engine ollama list-models` | `engine/ollama.sh list-models` |
| `component proxy nginx show-key` | `proxy/nginx.sh show-key` |
| `component proxy nginx show-certificate --names` | `proxy/nginx.sh show-certificate --names` |
| `component proxy nginx rotate-key` | `proxy/nginx.sh rotate-key` |
| `component provisioning llmfit size llama3.2:3b` | `provisioning/llmfit.sh size llama3.2:3b` (a contract action, not llmfit's own command line) |
| `component engine` | lists the engines shipped and, for each, whether it is installed (no script call except `describe`) |
| `component` | the same for every type, under the heading of the type (`engine`, `chat-interface`, `proxy`, `provisioning`) |

- `install` and `uninstall` add the CLI-level steps described below (dependencies, `--default`); everything else after the component name is forwarded untouched. The script is the judge of its own options (unknown option → exit 2 from the script).
- A component command forwards stdout, stderr and exit code as they are. Type-specific actions that change the component's own models or endpoints (`component engine ollama add-model`, `component chat-interface librechat add-endpoint`) are available this way for expert use, but do **not** do the wiring that `add` does.
- `easy-cs-ai component <type> <name> --help` shows the script's help, generated from its `describe`; with no action at all it is the same.
- `component` with an unknown type or component is a usage error (exit 2) that lists the valid ones, as `install` does. The listing with no component name reads `describe` only and needs no root. It is a human rendering with **no JSON form**: `--json` on `component` or `component <type>` is a usage error (exit 2) whose message points to `catalog --json` (what exists: components, actions and options, see [spec: capabilities](spec-capabilities.md)) and to `status --json` (what is installed), as `exec` refuses `--json` because its output is not the CLI's. On `component <type> <name> <action>`, `--json` is forwarded to the script, which prints its own JSON ([spec: rendering](spec-rendering.md#for-a-program---json)).
- `component <type> <name> <action>` is valid only if the action is listed in `actions` of the component's `describe` (see the [contract](spec-script-contract.md#describe)), or is an option such as `--help`. The CLI keeps no list of actions of its own for this, so an action added to a script needs no CLI change, like a new component. Any other word is a usage error (exit 2) that lists the actions of the component and points to `exec`: it is never taken for a command of the component's program, see [Native tool commands](#native-tool-commands).

### Integrations

**Dispatcher implemented** (`cmd_integration` of `package/bin/easy-cs-ai`, unit-tested with a fake integration; no integration is shipped yet, so the list is empty) ([decision](decision-integration-command.md)). An integration is a layer above the configuration, not a component: `easy-cs-ai integration <name> <verb>` creates the VMs of a configuration where they must live, then hands them to [`deliver`](spec-deliver.md) ([spec: the commands of an integration](spec-integration-commands.md)).

| Command line | Resolved to |
| --- | --- |
| `integration` | lists the integrations shipped (`vm_script/lib/integration-<name>.sh`), no call of the place |
| `integration kvm` | the help of `kvm`: its options and its target file |
| `integration kvm apply site.json --target kvm.json` | the verb `apply` of `kvm`, run by the [common library](spec-integration-commands.md#decisions) |
| `integration cloudstack plan site.json --target acs.json` | the verb `plan` of `cloudstack` |

- The integrations are found in the files shipped, never in a list of the CLI, so a new integration needs no change of the dispatcher (as for a component).
- `integration` with an unknown name, or `integration <name>` with a word that is not `plan`, `apply`, `status` or `destroy`, is a usage error (exit 2) that lists the valid ones. `integration` alone has **no JSON form**: `--json` is a usage error (exit 2), as for `component`.
- `deliver` and `script` stay at the root: `deliver` also runs on VMs that exist without an integration.
- The integrations need no root: the place is reached through its own credentials ([principle 7](spec-integration-commands.md#principles)).

### Native tool commands

**Principle: what a tool already does is executed by the tool, never reimplemented.** The CLI and the scripts only add what the project's conventions require around the call (root check, lock, state, journal, JSON on stdout, exit codes). Why the program is reached through an explicit command and not by any word that is no action: [decision](decision-explicit-native-commands.md).

- **What `exec` is for: the component's own program, aimed at the instance easy-cs-ai installed.** A tool does not know how the project installed it: Ollama listens on the address and port recorded at install (not always its default), and the Compose project of a chat interface is a file the project wrote, not something to remember. `exec` runs the tool as it would run by hand, with the context of the installation added around it, and nothing else: the CLI never rewrites, parses or filters what the tool does.
- `exec <type> <name> <command> [arguments…]` runs the component's own program, declared in `describe` as `native.command` (`ollama`, `nginx`, `llmfit`…), with the command and the arguments exactly as the tool receives them, in the environment prepared for it (below):

  | Command line | Executed |
  | --- | --- |
  | `exec engine ollama run llama3.2:3b` | `OLLAMA_HOST=127.0.0.1:11434 ollama run llama3.2:3b` |
  | `exec engine ollama ps` | `OLLAMA_HOST=127.0.0.1:11434 ollama ps` |
  | `exec chat-interface librechat logs -f` | `docker compose -f <compose_file> logs -f` |
  | `exec proxy nginx -t` | `nginx -t` (no context to add) |
  | `exec provisioning llmfit system` | `llmfit system` (no context to add) |

  The address, port and file above are those recorded in the state of the installation; `127.0.0.1:11434` is the default. Arguments, streams, TTY and exit code are the tool's own (it is `exec`'d, nothing is parsed or filtered). The CLI does not check root here: the tool decides. Everything after `<name>` belongs to the tool, so the global options of the CLI go **before** the command (`easy-cs-ai --dry-run exec engine ollama ps`).
- **Explicit, never guessed.** The verb comes first, as for `install` and `uninstall`, and `component <type> <name> <action>` is only ever an action of the contract. A word that is not one is a usage error that points to `exec`, it no longer falls through to the tool. Otherwise a contract action added later would silently take over the same name of the tool, and a typo would reach the tool instead of being reported. The old forms `<type> <name> <tool command>` and `<type> <name> -- <tool command>` (and the form with no `component`, see [Command line](#command-line)) are gone, `--` included: it was the explicit form of this.
- **What runs is shown, not implied.** The name of a component is not always the name of its program (a Docker Compose component has none of its own), so the CLI states the resolved command, on stderr, never on stdout, which belongs to the tool: `--verbose` logs `exec: OLLAMA_HOST=127.0.0.1:11434 ollama ps` before running it, and `--dry-run` logs `plan: exec OLLAMA_HOST=127.0.0.1:11434 ollama ps`, with the variables it would export, and runs nothing, as the plans of `install` and `uninstall` do.
- **The context is the environment, nothing more.** The CLI only prepares what the tool needs to talk to the instance the project installed: it exports the variables listed in `describe.native.env` (e.g. `OLLAMA_HOST`), built from the `params` recorded in the state. The component must therefore be installed (exit 4 otherwise). Without `exec`, running `ollama ps` by hand reaches the default address, which is another instance, or none, as soon as the install used another `--bind` or `--port`.
- Components without a program of their own (Docker Compose-based chat interfaces) declare `native.command` as `docker compose -f <compose_file>` (from the state `service`), so `exec chat-interface librechat logs -f` is `docker compose -f … logs -f`, and `exec chat-interface librechat exec api npm run create-user` runs Compose's own `exec`. A component with nothing to run natively leaves `native` out, and `exec` on it is a usage error.
- **Refusals.** Exit 2 (usage): no command, no component name, an unknown type or component, a component that declares no `native`, and `--json` before `exec` (the output is the tool's, it is not turned into JSON). Exit 4 (precondition): the component is not installed, or its program is not found on the machine (checked before running, instead of the shell's 127). Otherwise the exit code is the tool's own.
- The type-specific actions of the contract are themselves **thin wrappers** over native commands (`list-models` reads the engine's API, as `ollama list` is a table, `remove-model` runs `ollama rm`, `provisioning suggest` runs `llmfit recommend --json`). They exist only to add the convention-mandated parts: JSON on stdout, state update, journal, a size-aware wait. See the [contract](spec-script-contract.md#wrapping-native-tools).

### Privileges

`install`, `uninstall`, `add`, `remove`, `apply` (except with `--dry-run`), `service start|stop|enable|disable` (except with `--dry-run`) and the changing component actions require root. `service status` does not. The CLI checks it first and fails with exit 4 and a message suggesting `sudo`; it never re-executes itself through `sudo`. `status`, `--help`, `describe` and the read-only actions run unprivileged (the state is world-readable, see [state format](spec-state-format.md#layout)).

`exec` is not checked for root: the tool decides. It is also outside the state, the lock and the journal: a model pulled or removed with `exec engine ollama pull` / `rm` is unknown to `status` and `apply`, as with the expert actions of [Dispatch](#dispatch) that do not do the wiring of `add`. It is for expert use, and an agent never runs it on its own initiative (see [spec: machine interface](spec-journey.md#what-a-program-never-does-on-its-own)).

## Implementation status

Implemented: [the tree of commands](#the-tree-of-commands) in the help text and for the bare root command, with its ASCII fallback (`tree_unicode`, `print_tree` in the dispatcher), dispatch, `status`, `install` (dependencies, `--defaults`, default stack), `uninstall` (single, `--all`, wiring clean-up), component commands. `component` is implemented ([decision](decision-component-command.md)): a type as the first word is an unknown command, and the lists of `component` refuse `--json`. `exec` is implemented, and the actions are checked against the `describe` of the component (the CLI keeps no list of them; only `CHANGING_ACTIONS`, for root, remains). `add` and `remove` are implemented (in `lib/cli-models.sh`) and tested with fake components; they cannot succeed on a real machine before the proxy, llmfit and a chat interface exist (a missing one is the documented exit 4). The signal handling (SIGINT/SIGTERM, rollback, 130/143) is written but not covered by tests yet. `apply` is implemented (in `lib/cli-apply.sh`, see [spec: config](spec-config.md)) and tested with fake components. `config new`, `config edit` and `script` hand over to `vm_script/config.sh` and `vm_script/script.sh` (`$HOME_DIR/vm_script`, else `../vm_script`, which share `vm_script/lib/generator.sh`), exporting `EASY_CS_AI_HOME` and `EASY_CS_AI_CLI_VERSION`, and forwarding `--dry-run` and `--verbose`.

## `status`

Reads every `components/*.json`, then calls `<script> status` for each (live probe, in order, each limited to 15 s: a timeout is reported as not healthy). Output as in [state format](spec-state-format.md#what-status-combines):

```text
COMPONENT     TYPE            VERSION   DEFAULT  RUNNING  HEALTHY  MODELS       URL
ollama        engine          0.5.7     yes      yes      yes      llama3.2:3b  http://127.0.0.1:11434
```

`URL` lists the addresses of the component (the one a user reaches first, then the local one), joined by `, `, `-` when there is none; see [spec: the `URL` column](spec-status-url.md). The models of `MODELS` are joined by `, ` as well.
- `--json` prints one array of objects instead: `name`, `type`, `version`, `default`, `models` (an array of names) and `urls` (an array of `{ url, scope }`, `public` first, `[]` for none) from the state, and `running`, `healthy` from the script's `status` JSON. Sorted by type, then name. Other fields are not repeated: the state files are readable by anyone.
- A component whose state file cannot be read (unknown higher `schema_version`, invalid JSON) is shown with `VERSION` and flags as `?`, and an `ERROR` line on stderr names the file. It is never hidden.
- A pending manifest without state (failed install) is not listed as a component: one `WARN` line on stderr names it and the `uninstall` command that cleans it. It does not change the exit code.
- Nothing installed prints the header and a hint (`easy-cs-ai install engine ollama`) on stderr.
- **Exit code**: 0 when every component is healthy (or nothing is installed), 6 when at least one is installed but not healthy, 1 when a state file is unreadable.

## `install`

```text
easy-cs-ai install <type> <name> [--defaults] [--default] [script options…]
easy-cs-ai install <type> --defaults
easy-cs-ai install --defaults
```

**The CLI never picks a component on its own.** Every choice it would otherwise guess (which component, which dependency) is made only when `--defaults` is given. `--defaults` is a CLI option, not forwarded to the scripts; it is about *which components* are installed, whereas the options of a given component fall back on the script's own built-in defaults as usual. Not to be confused with `--default`, which makes a component the default of its type (see [Defaults](spec-state-format.md#defaults)) and is forwarded to the script.

**`--keep-options`** is forwarded to the script as it is ([decision](decision-reinstall-options.md), [contract](spec-script-contract.md#parameters)): installing again, an option not given keeps its recorded value instead of going back to its default; without it each option that goes back to a different value is announced by a `WARN` of the script. `apply` does not accept it.

| Command line | Effect |
| --- | --- |
| `install engine ollama` | Installs Ollama; a missing requirement fails (see [Dependencies](#dependencies)) |
| `install engine ollama --defaults` | Same, and installs the missing requirements with their defaults |
| `install engine --defaults` | Installs the rank 1 engine (see [integration order](decision-integration-order.md)) |
| `install --defaults` | Installs the **default stack**: the rank 1 component of every type that is not installed yet |
| `install engine` or `install` | Usage error (exit 2) suggesting the `--defaults` form |

Steps for one component:

1. Check root and resolve the script (usage error otherwise).
2. [Resolve dependencies](#dependencies).
3. Run `<script> install` with the remaining options, stdout and stderr passed through.
4. If `--default` was given, the script itself sets the flag; it is forwarded as a script option, so a generated standalone script behaves the same.

The exit code is the script's, except when a dependency failed (that step's code, with a message naming it).

**Default stack** (`install --defaults`): for each type (`provisioning`, `proxy`, `engine`, `chat-interface`), if no component of the type is installed, install the rank 1 one, in an order that satisfies `requires` (computed from `describe`, not hardcoded). Types already installed are left alone, so the command converges and is safe to re-run. It follows the integration order, so a change of rank 1 changes the stack without touching the CLI: the order is the file `ranks.conf` shipped next to the scripts (`<type> <name>` lines, rank 1 first within each type), not code. A type whose rank 1 has no install script yet (or that has no rank) is skipped with a `WARN`, so the command works while the catalogue is being built; naming the type explicitly (`install <type> --defaults`) fails instead. This is the one-line form for the VM post-install layer.

### Default model

An engine with no model leaves the first contact with the product empty (and the model selector of the chat interface too). `install --defaults` (the whole stack, or `install engine --defaults`) therefore adds the **default model** of each engine **it installed**, after every component of the run, so that the chat interface is there to be linked.

- **Where**: `default-models.conf`, shipped next to `ranks.conf` (`<engine> <model>` per line, the model in the engine's own naming). It is data, not code, so changing a default needs no CLI change. An engine with no line gets no model (an `INFO`).
- **Fixed, not chosen from the machine**: the default is a small model that fits any VM (`qwen2.5:1.5b-instruct-q8_0` for Ollama). It was chosen on 2026-12-18 from measurements on a 4 vCPU, 8 GB VM with no GPU and no AVX2 (the generic QEMU CPU): `llama3.2:3b` answered at about 1.5 tokens per second there, too slow for a demonstration, while this model reaches about 7 tokens per second with correct French answers. The Q8_0 quantisation is the choice here: on a CPU with SSE only, Q8_0 ran faster than the Q4 variants of the same models. The licence is Apache 2.0, with no usage policy to pass on (the 3B size of the same family is not under Apache 2.0). Choosing from `provisioning suggest` would make two VMs of the same fleet differ and the result unpredictable for the VM post-install layer; the fit check of `add` still protects a machine too small even for it (llmfit does not know the exact tag of the default model, so for it `add` warns and goes on, see the table of steps).
- **How**: the [`add`](#add) orchestration with `--engine <engine> --defaults` (fit check, wiring, rollback as usual).
- **Failure**: a model that does not fit or cannot be downloaded is a `WARN` naming the `add` command to run; the install still succeeds (exit 0), since the stack is sound and only the model is missing.
- **Only for what the run installed**: an engine already installed is left alone, as for every component, so a model removed with `remove` is not brought back by a re-run, and the command still converges. `--dry-run` announces the model without adding it.
- **Cost**: the download and disk size of the model are added to a default install (about 1.6 GB for `qwen2.5:1.5b-instruct-q8_0`).
- **Refreshing**: model names age (renamed tags, better small models). The file carries a `Last reviewed` date and is reviewed by hand, together with the [integration order](decision-integration-order.md#decision) and the pinned versions of the scripts. A tag that has disappeared shows as the `WARN` above on a default install, not as a failure. No automatic update: a default must be a reviewed, reproducible choice. The [integration test](../tests/integration/README.md) covers it (step 8).

### Dependencies

The scripts only *check* `requires`, they never install another component (see the contract). Resolving is the CLI's job:

- Requirements are read from `<script> describe` (`requires`, a list of component **names or types**).
- A missing requirement **fails with exit 4** and a message giving the exact command to run (`nginx is required by librechat: easy-cs-ai install proxy nginx`).
- With `--defaults`, a missing requirement is installed first with its default options, announced on stderr (`[INFO] installing nginx (required by librechat)`). If the requirement is a type, the rank 1 component of that type is chosen.
- `--dry-run` prints the whole chain and installs nothing.

## `uninstall`

```text
easy-cs-ai uninstall <type> <name> [--purge] [--force]
easy-cs-ai uninstall <type> --all [--purge] [--force]
easy-cs-ai uninstall --all [--purge] [--force]
```

`--all` designates **everything that is installed**, so that a test environment is wiped with one command and no component is named. It has nothing to do with `--defaults` (which is only about installing default choices): it removes whatever is there, including a component that is not rank 1 (e.g. vLLM).

| Command line | Effect |
| --- | --- |
| `uninstall engine ollama` | Uninstalls Ollama, or cleans the leftovers of a failed install (exit 4 if there is neither a state nor a pending manifest, as in the contract) |
| `uninstall engine --all` | Uninstalls every installed engine; none installed → nothing to do, exit 0 |
| `uninstall --all` | Uninstalls **every installed component**, of every type |
| `uninstall engine` or `uninstall` | Usage error (exit 2) suggesting the `--all` form |

- The components are the `components/*.json` of the state, plus the `pending/*.json` manifests of failed installs (see [pending manifest](spec-state-format.md#pending-manifest)), cleaned last since nothing can depend on them. Anything running on the machine but absent from the state is not touched (the state only covers what the tool installed).
- The order puts dependents before what they need (from the `requires` in the state files), so no `--force` is required. Among components with no relation between them, the **reverse of the install order** applies: chat interface, engine, proxy, provisioning. The engine therefore goes before the proxy, and its models are unwired while the proxy and the chat interface can still be reached (see the clean-up below).
- The run stops at the first failure and returns its exit code; running it again resumes with what is left. `--purge` and `--force` apply to every component of the run; without `--purge`, data (models, databases) is kept, as for a single `uninstall`.
- `--dry-run` prints the list of components that would be removed, in order.
- Because this is destructive, `--all` is refused on a command line that names a component: `uninstall engine ollama --all` is a usage error (exit 2). `--defaults` is not accepted by `uninstall` at all (usage error).

For one component, the CLI checks root, then runs `<script> uninstall` with the options. Refusal when another component `requires` this one (exit 4) is the script's; the CLI adds the list of those components to the message by scanning `requires` in the state files. The CLI does **not** cascade: dependents are never removed implicitly.

After the script succeeds, the CLI cleans the wiring left in other components:

- engine removed: nothing else to do for the models it served beyond the next point;
- for each model of the removed engine recorded with `exposed_via` / `linked_to`, run `proxy remove-upstream` and `chat-interface remove-endpoint` (best effort: a failure is a `WARN` and does not change the exit code, since the engine is already gone);
- proxy or chat interface removed: clear the matching `exposed_via` / `linked_to` entries in the engine models.

Defaults are handled by the script (promotion or none, see state format).

## `add`

```text
easy-cs-ai add <model> [--engine <name>] [--chat-interface <name>] [--no-chat-interface] [--defaults] [--force] [--dry-run]
```

`add` is an orchestration of component actions. Every change goes through a script action, so scripts stay the only writers of their own state (one exception, step 5).

### Resolution (no side effect)

1. **Engine**: `--engine`, else the component of type `engine` with `"default": true`. No engine installed → exit 4 (`install an engine first`); several and no default → exit 4 listing the candidates; an unknown name → exit 4.
2. **Chat interface**: `--chat-interface`, else the default one. If none is installed and the option was not given, this step is skipped with an `INFO` (an engine alone, reached by API, is a valid setup); `--no-chat-interface` skips it explicitly. A named but missing chat interface → exit 4.
3. **Needs a proxy?** Read the engine's `endpoint.protected`. If `false` the model must be wrapped by the proxy.
4. **Missing components**: the step 1 and 3 components (llmfit, the proxy) that are not installed make the command fail with exit 4 and the command to run, unless `--defaults` is given, in which case they are installed with their defaults (see [Dependencies](#dependencies)). Nothing is installed implicitly.
5. Print the plan (`--dry-run` stops here, exit 0).

### Steps

| # | Step | Action | Skipped when |
| --- | --- | --- | --- |
| 1 | Check the model fits | `provisioning check <model>`: a model that does not fit is refused (exit 4); a model llmfit does not know (`fits` null) is a `WARN` and the add goes on | `--force` |
| 2 | Add to the engine | `engine add-model <model>` | model already in the engine |
| 3 | Expose through the proxy | `proxy add-upstream <upstream> <url>` | engine is `protected`, or already exposed |
| 4 | Link to the chat interface | `chat-interface add-endpoint <name> <url> --model <model>` | no chat interface, or already linked |
| 5 | Record the wiring | update `models[].exposed_via` / `linked_to` in the engine state | nothing changed in 3 and 4 |

- **Step 1**: a negative verdict stops the command with exit 4 and the reason from llmfit; `--force` bypasses the check, with a `WARN`. With `--force`, llmfit is not needed at all, so it is not counted among the missing components. The check is also skipped when the model is already in the engine.
- **Step 3**: on a resume where the model is already exposed, the step is skipped, so a rollback never removes an upstream that existed (step 4 no longer needs the URL it prints). An engine that records no `endpoint` (one instance per model) is treated as not `protected`, so its models go through the proxy. `<upstream>` is `<engine>-<model slug>` (lowercase, characters outside `[a-z0-9.-]` replaced by `-`), so models of two engines never collide. `<url>` is the model's internal URL: the engine `endpoint.url`, or, for an engine with one instance per model, `http://127.0.0.1:<port>` from the model's entry.
- **Step 4**: `<name>` is the same slug, `--model <model>` is the model being added, and `<url>` is the **internal** OpenAI base URL of the engine, whether or not the model went through the proxy: the engine `endpoint.openai_base_url`, or, for an engine with one instance per model, `http://127.0.0.1:<port>/v1` from the model's entry. The chat interface runs on the same machine, so the link needs neither HTTPS nor an API key; the proxy is for clients outside the machine (see [decision: LibreChat install](decision-librechat-install.md#4-reaching-the-models-from-the-container)). Steps 3 and 4 are independent.
- **Step 5** is the one place where the CLI writes a component's state: `exposed_via` and `linked_to` describe a relation between components, which no single script knows. It uses the `lib/common.sh` state helpers (lock, atomic write, `jq empty`), following the [writing rules](spec-state-format.md#writing-rules), and preserves unknown fields.
- The CLI holds **no lock** across the steps: each script takes its own component lock for its action, and the state helpers take the state lock for the write only (see [Locking](spec-script-contract.md#locking)). A step that finds its component busy fails with exit 4 and triggers the rollback as any failure. Two concurrent `add` of different models are fine; two of the same model converge thanks to the idempotence of the steps.

### Idempotence and resume

`add` is re-runnable. Each step first checks the engine state (model present, `exposed_via`, `linked_to`) and does only what is missing. A `add` that failed at step 4 is completed by running it again; one that is complete exits 0 with `already added`.

### Rollback

On a failure at step *N*, the steps **done by this run** are undone in reverse order:

| Failed step | Undone, in this order |
| --- | --- |
| 5 | `chat-interface remove-endpoint`, `proxy remove-upstream`, `engine remove-model` |
| 4 | `proxy remove-upstream`, `engine remove-model` |
| 3 | `engine remove-model` |
| 2 | nothing (the script cleans after itself, see the contract) |
| 1 | nothing |

- What existed before the run is never undone (a model that was already in the engine stays, so a failed re-run cannot damage a working setup).
- Components installed through `--defaults` (llmfit, nginx) are **kept**: they are shared, harmless, and a retry reuses them.
- The failure is reported with the failing step's exit code. If the rollback itself fails, the leftovers are listed on stderr (`[ERROR] could not undo: proxy upstream ollama-llama3.2-3b`) and the exit code is **7**.
- Step 2 of a large model can be interrupted (Ctrl-C, SIGTERM): the CLI traps the signal, lets the running script finish its own cleanup, then rolls back as for a failure (exit 130 / 143, standard shell convention).

### Journal

`add` and `remove` write `<command> start model=… engine=… chat_interface=…` and `<command> end exit=… duration=…` through `log_event`, around the lines of each script (see [Action journal](spec-script-contract.md#action-journal)).

## `remove`

```text
easy-cs-ai remove <model> [--engine <name>] [--dry-run]
easy-cs-ai remove --all [--engine <name>] [--dry-run]
```

The reverse of `add`: it unwires the model, then deletes it from its engine. Mostly meant to repeat install tests quickly, without reinstalling the engine.

`remove --all` removes **every model** of the engine given by `--engine`, or of every engine when the option is absent, so a test environment goes back to "components installed, no model" in one command. It runs the steps below for each model in turn (engines in state order, models in `models` order). It is refused when a model name is also given (usage error, exit 2), and `--defaults` is not accepted. It stops at the first failing model and returns its exit code; running it again resumes with the models left. Nothing to remove → exit 0.

### Resolution (no side effect)

1. Check root.
2. **Engine** (single model): `--engine`, else the engine whose state lists `<model>` in `models`. Not found anywhere → exit 4 (`model not found`, listing the known models). Held by several engines → exit 4 listing them, to be disambiguated with `--engine`. The default engine is **not** used: a model is searched where it is.
3. Print the plan (`--dry-run` stops here, exit 0). When a link file of this VM (`/var/lib/easy-cs-ai/link-<vm>.json`, `link.json`) names a model to remove, a `WARN` follows each line of the plan that concerns it, naming the endpoint of the other VM that stops answering and the `remove-endpoint` command that unlinks it there; it neither stops nor prompts and changes no exit code ([spec](spec-maintenance-commands.md#the-guard-in-remove)).

### Steps

Reverse order of `add`, so that nothing ever points to a model that no longer exists:

| # | Step | Action | Skipped when |
| --- | --- | --- | --- |
| 1 | Unlink from each chat interface in `linked_to` | `chat-interface remove-endpoint <name>` | `linked_to` is empty |
| 2 | Remove from the proxy | `proxy remove-upstream <upstream>` | `exposed_via` is `null` |
| 3 | Remove from the engine | `engine remove-model <model>` | — |

- After steps 1 and 2 the CLI clears the matching `linked_to` / `exposed_via` in the engine state (same state helpers as `add` step 5), so a failure further on leaves a state that matches reality. Step 3 removes the whole `models` entry.
- A component named in `linked_to` / `exposed_via` that is no longer installed is skipped with a `WARN` (nothing to unwire).
- Data: the model files are deleted by the engine's own command (`ollama rm`). The proxy, the chat interface and the components installed with `--defaults` are never touched.

### Failure and resume

There is **no rollback**: undoing a removal would mean pulling the model again, which is long and may not be possible offline. The command stops at the first failing step and returns its exit code. Because the order unwires first, the model is then at worst *still present but no longer reachable*, a consistent state. Running `remove` again resumes: each step does only what is left, and the last one exits 0 once the model is gone (a model absent everywhere is then the exit 4 of the resolution, as for any unknown model).

## Exit codes

The CLI uses the **script contract codes** with the same meaning, and passes the script's code through when it runs one script; for composite commands it is the code of the failing step.

| Code | Meaning in the CLI |
| --- | --- |
| 0 | Success, including "nothing to do" |
| 1 | Unexpected error, unreadable state |
| 2 | Usage error: unknown command, type or component, missing argument, bad option |
| 3 | Unsupported platform |
| 4 | Precondition not met: not root, nothing to act on (no engine, model does not fit, unknown default), component required by another, a component to `exec` that is not installed or whose program is not found |
| 5 | Network or download failure |
| 6 | Verification failed, or `status` found an unhealthy component |
| 7 | **CLI only**: the command failed and its rollback is incomplete, see stderr for what is left |
| 130, 143 | Interrupted by SIGINT / SIGTERM |

- The CLI adds a human message to each code (first line on stderr, `[ERROR] <what failed> (exit <code>: <meaning>)`) and ends with a hint when there is one. The scripts' own log lines are not filtered.
- Code 7 is reserved by this spec; the contract says "anything else is reserved", so no script may use it.

## Output

- **stderr**: logs, same `[LEVEL] message` format as the scripts, whose stderr is passed through. `--verbose` is forwarded.
- **Colors**: the logs (`ERROR` whole line red, `WARN` whole line yellow, `DEBUG` whole line dim, `INFO` only its green tag, so that routine output stays readable) and the `status` table (bold header, `yes`/`no` of `RUNNING` and `HEALTHY` green/red) are colored, and only when the stream is a terminal. `NO_COLOR` or `TERM=dumb` turns them off; `EASY_CS_AI_COLOR=always|never` overrides the detection. Output that is piped, captured or `--json` is never colored.
- **stdout**: only machine-readable output (`status --json`, forwarded script JSON), except the `status` table, which is the result of the command. With `--json`, tables and plans are replaced by JSON.
- Secrets are never printed, as for the scripts (`component proxy nginx show-key` is the explicit exception, forwarded).

## `apply`

```text
easy-cs-ai apply <file|-> [--vm <name>] [--prune] [--upgrade] [--dry-run]
```

`--vm <name>` applies one VM of a file that has several (it is refused without it, see [spec: config](spec-config.md#slices)); a file with one VM, which is also what a generated script embeds, does not need it. Reads a [configuration file](spec-config.md) and runs the equivalent of `install` for each listed component (in `requires` order), then `add` for each listed model, with the same rollback as `add`. It converges, installs nothing the file does not name, and removes nothing unless `--prune` is given. Exit codes are those of the steps it runs, see [spec: config](spec-config.md#apply) for the semantics, failure and resume. `--upgrade` moves, with the new package, the components whose entry pins no `version` (without it each installed component keeps the version of its state and the run says what is available), see [spec: update](spec-update.md

## `config new` and `config edit` (the sessions)

```text
easy-cs-ai config new [--dry-run]
easy-cs-ai config edit <file> [--dry-run]
```

Hands over to the session of the generator (see [spec: VM script generator](spec-vm-generator.md)), forwarding its streams and exit code. Its job is the **configuration**: `new` **creates** one, `edit <file>` **opens it and edits it** (the [editor](spec-multi-vm.md#editing)). It writes the [configuration file](spec-config.md) and nothing else: **no script**. When it has written the file it says which command turns it into scripts (`easy-cs-ai script <file>`). The options and the questions come from `describe`.

- `config` has four subcommands, all written the same way: `new`, `edit`, `validate`, `schema`. `config` alone is a usage error (exit 2) that lists them.
- `new` and `edit` are the only interactive commands (see [Command line](#command-line)); `--json` is refused (exit 2), a session is interactive.
- **No `--output`: the file is asked.** Before writing, the session asks the name of the file to write, with a default, see [the question of the file](spec-multi-vm.md#the-file-written). The default is the file being edited, or `./easy-cs-ai.json` for a creation; an answer that names a file that exists and is not the one being edited is confirmed first. The same question gives a copy (another name) and a creation anywhere, so no option is needed. With `--dry-run` nothing is asked and nothing is written.
- `new` takes no file and `edit` needs one (a usage error, exit 2, whose message names the other command). A `<file>` that is missing, unreadable or not JSON is a usage error (exit 2): creating is `config new`, so a mistyped name is never a creation (the name of a new file is asked at the end).

## `script`

```text
easy-cs-ai script <file> [--output-in <dir> | --output-as <dir>] [--package-url <url>] [--package-version <v>] [--package-format <f>] [--package-sha256 <hash> | --package-file <path>] [--upgrade] [--dry-run] [--json]
```

Generates the layer 3 scripts from a [configuration](spec-config.md): **one per VM** of the file (one for a file of one VM, see [spec: several VMs](spec-multi-vm.md)), each named by [the names](spec-multi-vm.md#names) (a lone VM with no name has no `-<vm>` part and no `VM:` line in the header). It **never prompts**: `<file>` is required and must be complete, the validation is the one of `config validate --target fresh` and an invalid file is exit 2. The summary is printed on stderr and not asked for confirmation. The [package source](spec-vm-generator.md#package-source) comes from its own options. There is no script for layer 1: the CLI chains components with `apply`.

- Without `<file>`, `script` is a usage error (exit 2) whose message points to `easy-cs-ai config new`, which creates the file.
- `--output-in <dir>` is the **parent** folder (default `.`, which must exist, else exit 2); each run writes a new folder `easy-cs-ai-<date-time>` with all the scripts (`easy-cs-ai-1-install-<vm>.sh`, `easy-cs-ai-2-link-<vm>.sh`), never overwriting an earlier generation ([the names](spec-multi-vm.md#names)).
- `--output-as <folder>` is instead the **folder of the generation itself**, a new one whose name is the identifier of the generation (its parent must exist, else exit 2; the folder must not exist, else exit 1). The two options are exclusive (exit 2) and there is no `--output` any more ([spec: the generation](spec-integration-commands.md#the-generation)).
- The scripts are written together, all or nothing, and the next steps are printed (step 1 always, the steps of a link when one goes to a chat interface of another VM; see [spec: several VMs](spec-multi-vm.md#next-steps)).
- **Proposed:** for such a link `script` also writes a phase 2 link script per chat-interface VM (`easy-cs-ai-2-link-<vm>.sh`, the install scripts becoming `easy-cs-ai-1-install-<vm>.sh`, in a new folder per generation, see [the names](spec-multi-vm.md#names)), and none for a VM with nothing that depends on phase 1, so that no `easy-cs-ai` command has to be typed on a VM ([follow-up scripts](spec-multi-vm.md#follow-up-scripts)); `--json` would list it in its own entry, to specify with the implementation.
- `--json` prints the document of `config validate --target fresh --json` extended with the `script` entry (`scripts`, one entry per VM, and `next_steps`), see [spec: capabilities](spec-capabilities.md#commands).

## `run-phase`

**Implemented** (`install_scripts/lib/cli-phase.sh`, tests in `tests/unit/cli_phase.bats`). A command for the **generated scripts**, not for daily use by a person or an agent: it runs one phase of the scripts of a VM as a sequence of the other commands, so that the generated script stays minimal (the user-data limit, [spec: VM script generator](spec-vm-generator.md#generated-script)) and the logic is in the package, tested, instead of in generated bash. It is not atomic like `install` or `add`, and it is not a shortcut to type: a human has the commands it runs.

```text
easy-cs-ai run-phase install <bundle> [--dry-run] [--json]
easy-cs-ai run-phase link <bundle> [--host <engine-vm>=<host>]... [--prune] [--keep-link-files] [--dry-run] [--json] <link-file>...
```

- **The name** is the phase of the scripts (`easy-cs-ai-1-install-<vm>.sh` calls `run-phase install`, `easy-cs-ai-2-link-<vm>.sh` calls `run-phase link`, see [the names](spec-multi-vm.md#names)).
- **The bundle** (`schema_version` 1, another version is exit 2) is a JSON file that the generated script writes from its embedded block (a quoted heredoc, mode `0600`, owner root, removed when the command ends): `schema_version`, `generation`, `vm` (the name, `null` for a lone VM with no name) and, for `install`, the `slice` of the VM and the `links` that leave it; for `link`, the `links` that arrive on it (the engine VM, the engine and the model, the chat-interface component and the endpoint name). It holds no secret and no address. The shape written by the generator: for `install`, `{ schema_version, phase: "install", generation, vm, slice, links }` with each link `{ model: { engine, model }, to: { vm, component }, endpoint }` (`engine` is the implementation, `ollama`, which is how the proxy names its upstreams); for `link`, `{ schema_version, phase: "link", generation, vm, links }` with each link `{ from: { vm }, model: { engine, model }, chat_interface: { component, implementation }, endpoint }`. A bundle of another `phase` is exit 2.
- **`run-phase install`** runs `apply` on the slice and, once it has succeeded, if a link leaves the VM, [`component proxy nginx export-link`](spec-multi-vm.md#proxy-nginx-export-link) with `--vm`, `--scripts` and the links. If `apply` fails, no link file is written and the exit code is that of the failing step, as for `apply`. If `apply` succeeds and `export-link` fails, the exit code is **1** and the message says that the VM is installed and the link file is **not** written, and to run the script again: a re-run lets `apply` converge (nothing to change) and tries the export again, so the absence of the file always means that the phase 1 of the VM is not finished.
- **`run-phase link`** is the [link script](spec-multi-vm.md#the-link-script) as a command: the prerequisites, the generation check, the choice of the host, `add-endpoint` for each model, `--prune`, the removal of the copies of the link files at the end of a run that succeeded (kept with `--keep-link-files`), with the same exit codes (0, 1, 2, 4).
- Needs root. It takes **no lock of its own**: each command it runs (`apply`, `export-link`, `add-endpoint`) takes its usual lock and is journaled as usual, so the sequence is not atomic. It prints no secret, and `--json` gives the [result document](spec-capabilities.md#result-of-the-changing-commands) of the changing commands, with the steps it ran (`apply`, `export-link`, `add-endpoint`…), their exit codes and `failed_step`.
- It appears in the help and in the tree of commands apart from the others, marked **used by the generated scripts**; an unknown phase is a usage error (exit 2).

## The former `generate`

`generate` is no longer a command. It did two jobs, a session that produces a configuration and the generation of scripts from it, and they have different users (a person, then a program or the same person later) and different rules (one prompts, the other must not). Each is a command now, and `generate` is an unknown command (exit 2) whose hint says `config` and `script`, like the hint for a type used as a command. The old options map as follows:

| Before | Now |
| --- | --- |
| `generate` (session, then script) | `config new`, then `script <file>` |
| `generate --config-only` | `config new` |
| `generate --edit <file>` | `config edit <file>`, then `script <file>` (saving no longer regenerates the scripts) |
| `generate --config <file>` | `script <file>` |
| `generate --config <file> --json` | `script <file> --json` |

## Contract additions

This spec relies on four points that are specified in the [script contract](spec-script-contract.md): `provisioning check <model>` and the `url` printed by `proxy add-upstream` / `chat-interface add-endpoint` (see [Type-specific actions](spec-script-contract.md#type-specific-actions)), `requires` naming a type and the `native` object of `describe` (see [`describe`](spec-script-contract.md#describe)), and `--default` as an option of `install` (see [Parameters](spec-script-contract.md#parameters)).

## Definition of done

- Every command and every row of the dispatch and exit-code tables covered by `bats` tests in `EASY_CS_AI_ROOT` mode, using fake component scripts (success, each exit code, slow, interrupted).
- `add` tested for each rollback row with a fake failing step, and for resume; `remove` tested for each failing step and resume.
- `install` tested with and without `--defaults` (missing requirement, type only, default stack, re-run).
- `uninstall --all` and `remove --all` tested for order (dependents first), resume, a type-scoped run (`uninstall <type> --all`), nothing to remove, leftovers of a failed install (pending manifest only), and the usage errors (`--all` with a name, `--defaults` on `uninstall` or `remove`).
- `component` tested: an action forwarded (stdout, stderr and exit code untouched), `component` and `component <type>` listing, `component <type> <name>` and `--help` showing the help, an unknown type, component or action (exit 2, with the valid values), `--json` refused on the two listings (exit 2, pointing to `catalog` and `status`) and forwarded on an action, a changing action without root (exit 4), and a type as the first word (exit 2, hint pointing to `component`).
- `exec` tested with fake components: the command and its arguments reach the program untouched (options such as `-t` included), the environment of `native.env`, `--verbose` and `--dry-run` showing the resolved command (and `--dry-run` running nothing), each refusal (no command, no component name, no `native`, not installed, program not found, `--json`), and the old forms (`<type> <name> <tool command>` and `--`) refused with a message that points to `exec`. An action added to the `describe` of a fake script is accepted with no change of the CLI, and one that is not listed is refused with the list of the actions.
- `apply`: see the definition of done of [spec: config](spec-config.md#definition-of-done).
- The tree of commands tested: the same text from `--help`, `help` (stdout, exit 0) and the bare root command (stderr, exit 2); the box-drawing characters under a UTF-8 locale and the ASCII fallback (no byte above 0x7F) under `LANG=C`, and `EASY_CS_AI_CHARSET` overriding both; every general command of the [command table](#command-line) present in it; the components listed under their type taken from the scripts shipped (a fake component added to the tree of fake scripts appears, with no change of the CLI), without running any script; `--json` leaving the text unchanged.
- `shellcheck` clean; `--help` text consistent with this spec.
- Integration test on a fresh VM: `install engine ollama`, `add llama3.2:3b`, `status` healthy, `uninstall`. Round trip for repeated tests: `install --defaults`, `add`, `remove --all`, `uninstall --all`, then the system is back as found (except shared packages).

## Open questions

- Whether `status` should probe in parallel once the number of components grows (sequential and bounded by 15 s per component today).
- Shell completion (bash/zsh) built from `describe`: wanted, not specified.
- Which actions change the machine, and so need root: still a list in the CLI (`CHANGING_ACTIONS`), whereas the actions themselves now come from `describe`. A field per action in `describe` would remove the last list.
