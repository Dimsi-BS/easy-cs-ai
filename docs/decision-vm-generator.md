# Decision: VM script generator

[← Back to docs](README.md)

**Status:** accepted (secrets handling still open, see [open questions](#open-questions))

## Context

Each layer 1 install script does one thing: install and configure one component (Ollama, nginx, LibreChat…), see the [script contract](spec-script-contract.md). A real deployment chains several of them, each with its own parameters, and the same deployment is often replayed on many VMs.

Two questions were asked: is a generator worth having, since one command can already do each step, and at which layer.

## Decision

- **One interactive generator, for layer 3, in two commands**: `script` produces a small parameterless VM post-install script (one per VM when the configuration names several VMs, see [spec: several VMs](spec-multi-vm.md)) from a configuration file, and `config new` and `config edit` are the sessions that create and change that file, or edits it when it exists: the configuration, not the script, is what a session produces. It downloads the package/CLI from a pinned source, embeds a configuration and runs `easy-cs-ai apply` on it.
- **`config new` and `config edit` write only the configuration file** ([spec: config](spec-config.md)), and that file is what `script <file>` takes, which makes a generation reproducible and testable without prompts. **Why the split** (a decision of 2026-11-06, replacing the single `generate` with its `--config-only`, `--edit` and `--config`): the two jobs have different users and different rules. `config edit` prompts and writes a file; `script` must never prompt, so that a program, a test or a pipeline can call it. In one command the mode decided what the command did (a session, a copy, an edit that regenerated the scripts, a generation with no session), and saving an edit rewrote scripts as a side effect, which needed rules of its own (all-or-nothing writing of the file and the scripts, stale scripts). Apart, saving a configuration changes one file, and generating scripts is an explicit step.
- **No generator for layer 1.** It was planned for the case where layer 2 turned out too hard to build. With `apply`, the CLI chains the components, orders them from `requires` and fixes their parameters from the configuration, so a layer 1 generated script would only duplicate it. Layer 1 scripts stay usable on their own, with their own options.
- **The package is downloaded, not embedded.** The script carries the URL, the version and the sha256 of the package, and verifies it before installing. The source is configurable, so a restricted network points at an internal mirror.
- **Installing, up to the link between VMs, needs no `easy-cs-ai` command typed on a VM** (proposed, not implemented). When a model of an engine VM is shown in the chat interface of another VM, the administrator used to connect to the VMs and type `show-key`, `list-upstreams` and `add-endpoint` with a URL, a key file and a certificate. The generator now also writes the scripts of what follows: besides the install script of each VM (phase 1), a **link script** (phase 2) for a VM that has something to do that depends on phase 1, and none otherwise. The engine VM writes its URL, key and certificate in a **link file** at run time, so no secret is ever generated. Each script ends on one call of a command made for the generated scripts, `run-phase`, so that the user-data stays minimal and the logic is in the package, tested. The scope is the installation, not the use: the commands stay available to a human, documented, and are what the scripts are made of. The details (names, link file, what remains for the administrator, open questions) are in [spec: several VMs](spec-multi-vm.md#follow-up-scripts).

The behaviour is specified in [spec: VM script generator](spec-vm-generator.md).

## Why

- **A generated script is a chain, not a single command.** The components are separate scripts. A deployment such as Ollama, then the reverse proxy with HTTPS and API key, then LibreChat, is several steps with their own parameters.
- **The output is a ready-to-replay artefact.** Parameters are fixed in the embedded configuration, so the script can be handed as-is to cloud-init, user-data or a VM template and run on N machines.
- **The choices depend on each other.** The engine decides what the chat interface must point to, HTTPS requires a domain and an API key, and the hardware (GPU or not) restricts the engine. A guided flow prevents invalid combinations and forgotten steps, which a command line cannot do.
- **The cost is low.** Scripts already expose their options through `describe`, so the generator adds no per-component knowledge.
- **Embedding the package does not fit the target.** VM scripts are mostly passed as user-data, which is size-limited (to be checked on the CloudStack instance: the default is, to our knowledge, 32 KB, `vm.userdata.max.length`; other clouds are in the same range). An archive of the CLI, the scripts and the templates, in base64, would likely exceed it, whereas a configuration is small.
- **A script is simpler to run than a procedure of commands to type.** An administrator runs it as it is, where a procedure is a second product to learn. The VM names, the models, the endpoint name, the proxy options and the `--model` are all in the configuration, so generating the follow-up script removes the places where a person fills a placeholder wrongly. A script is also what a cloud platform can give to a VM to run by itself at first boot (the user-data, run by cloud-init), as CloudStack does for the install script; a procedure to read cannot be handed over that way.
- **Downloading is not weaker once pinned.** The sha256 in the script gives the same integrity as embedding. The mirror covers restricted networks without growing the script.

## Consequences

- `config new` and `config edit` are the **only interactive part** of the project; `script` is not. The scripts and the CLI keep their rule of never prompting, which is what makes the generated script usable unattended.
- The generator never hardcodes a component or an option: it reads the shipped scripts and their `describe`. A new component needs no generator change.
- A generated script is a snapshot: it pins a package version and embeds a configuration, regenerate it to upgrade.
- **The generator also writes the scripts of what follows the installation** (proposed): more files for a configuration with a link between two VMs, written together with the others, all or nothing; the key is produced on the engine VM and only moves when the administrator copies the link file, see [spec: several VMs](spec-multi-vm.md#follow-up-scripts).
- The VM needs network access to the package source at run time. Where the package is hosted is open (see below).
- The layer 1 scripts no longer have to be inlinable by a generator, which relaxes the [script contract](spec-script-contract.md#layout): they must work standalone, and only need `lib/common.sh`.
- A fully offline script (package embedded) is not planned. It would be added if a real need appears, for example a script copied by hand to an isolated machine.

## Alternatives considered

| Option | Why not |
| --- | --- |
| No generator, document the command sequence | Every administrator rewrites the chain by hand and the invalid combinations are found at install time |
| A generator for layer 1 scripts | Duplicates what `apply` does, and constrains the scripts to be inlinable |
| Embed the whole package in the generated script | Too large for user-data, only useful for isolated machines |
| Non-interactive generator only (no `config new` session) | Hides the choices the administrator has to make, the interactive guidance is the point |
| Keep the commands of the link between VMs as next steps, only documented better | The administrator still has to learn the CLI and fill the placeholders (URL, key file, address) in the right order |
| One script that links the VMs by itself, over SSH | The project assumes no access from one VM to another; it would need keys, hosts and ports we cannot know. Kept as a possible option of the link script |
| The key in the generated link script | A script is a snapshot meant to be kept, shared and passed as user-data, and the key does not exist when it is generated |

## Open questions

- **Secrets in a generated script** (API key, admin passwords): the configuration describes a secret by its source (file, environment variable, generated at run time), never by value. Whether a literal in the file is allowed at all is not decided, see [spec: config](spec-config.md#open-questions) and [spec: VM script generator](spec-vm-generator.md#open-questions). This ties in with the [secrets rules](spec-script-contract.md#secrets) of the contract and the CloudStack user-data caveat noted there.
- **Where the packages are hosted**: GitHub Releases at first, an `apt`/`dnf` repository later (see [packaging](decision-packaging.md#consequences)). The generated script depends on it, and a mirror URL must stay possible.
