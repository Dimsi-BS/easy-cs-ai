# Docs directory

[← Back to project root](../README.md)

This directory contains design decisions and write-ups about the project, complementing the raw findings gathered in [search](../search/README.md).

## Contents

- [Getting started](getting-started.md) — install the CLI, the default stack and a first model, use it, remove it; a fleet of VMs; an AI agent driving it
- [Status and roadmap](status.md) — what is built and what has run on a VM, component by component, on `main`
- [Supported distributions](supported-distributions.md) — Ubuntu 24.04 (run), the others
- [Architecture](architecture.md) — the layers and how they call one another, one machine, several VMs and their link, the integrations that create VMs (`deliver`, `kvm`, `cloudstack`) and the CloudStack page, the files passed between the parts (proposed)
- [Release notes of 0.2.0](release-notes-0.2.0.md) — what changes, how to upgrade, what has not been run
- [Release candidate 4](rc4.md) — what is stabilized for a local AI on several VMs (first install by scripts, maintenance by hand), the work left and the exit criteria (proposed)
- [Decision: branches and delivery](decision-branching.md) — `main` is what is delivered, each version has its own integration branch, `hotfix/<version>` corrects a delivered version (proposed)
- [Maintenance by hand](maintenance.md) — task by task, the command and the state it leaves: see what runs, models, options, API key, link, registration, update (to specify), remove, wipe; what is tested and run (proposed, rc4)
- [Spec: the commands of maintenance that are missing](spec-maintenance-commands.md) — `show-certificate`, `rotate-key`, `export-link --refresh`, `relink` (accepted; moving a model is out of rc4; `show-certificate`, `rotate-key`, `export-link --refresh` and `relink` implemented)
- [Decision: installing again and the options it does not repeat](decision-reinstall-options.md) — keep the reset, warn about it, add `--keep-options` (accepted, implemented)
- [Install on several VMs](several-vms.md) — the administrator's path: `config new`, `script`, the install scripts, the link scripts, and what to do when a script fails
- [CLI commands](cli-commands.md) — the planned `easy-cs-ai` command reference
- [Decision: scripting language](decision-scripting-language.md) — bash (+ `jq`), conventions and when to revisit
- [Decision: packaging and entry point](decision-packaging.md) — single CLI distributed as tarball, `.deb` and `.rpm`; snap dropped
- [Decision: build and install the package from the sources](decision-build-from-source.md) — one script from a checkout (`package/install-from-source.sh`) builds the `.deb` and installs it with `apt-get`; nfpm as its released binary, no Go, shared with the release workflow (accepted, implemented)
- [Decision: integration order](decision-integration-order.md) — ranking of alternative components per function (inference engine, chat interface)
- [Decision: TLS certificates of the reverse proxy](decision-nginx-certificates.md) — self-signed by default, certificate provided by the customer, or Let's Encrypt
- [Decision: how vLLM is installed](decision-vllm-install.md) — Python venv by default, Docker reserved (proposed)
- [Decision: how LibreChat is installed](decision-libre-chat-install.md) — Docker from its own apt repository, FerretDB + PostgreSQL stack pinned by digest, web interface served by a second nginx `server`, registration open until the first account, then closed by itself (specified, not implemented yet), models reached on the loopback
- [Spec: LibreChat options for e-mail verification and domain sign-up](spec-libre-chat-mail-options.md) — SMTP relay, `public-url`, `registration-domains`, the relay check and `test-mail` (proposed, not implemented)
- [Decision: VM script generator](decision-vm-generator.md) — one interactive generator for the VM script, none for layer 1; package downloaded from a pinned source, not embedded
- [Decision: explicit native tool commands](decision-explicit-native-commands.md) — `easy-cs-ai exec <type> <name> <command>` runs a component's own program; a word that is no action of the contract is an error, not a fallback
- [Decision: a `component` command](decision-component-command.md) — `easy-cs-ai component <type> <name> <action>` for the commands of a component; the types are no longer commands of the root
- [Decision: rename `librechat` to `libre-chat`](decision-readable-names.md) — readable names applied to the chat interface, everywhere, with no migration (accepted, implemented, run on VMs)
- [Spec: script contract](spec-script-contract.md) — actions, parameters, secrets, output, exit codes and idempotence rules shared by all install scripts
- [Spec: state format](spec-state-format.md) — layout and JSON schema of `/var/lib/easy-cs-ai/`, feeding `status` and the defaults of `add`
- [Spec: CLI](spec-cli.md) — dispatch, `status`, `install`, `uninstall`, `add` orchestration with rollback, CLI exit codes
- [Spec: an `URL` column in `status`](spec-status-url.md) — which addresses (public first, the local one included), `-` for none, several per component (comma in the table, a list of `{url, scope}` in `--json`), where they come from (a `urls` field of the state), the width of the table (accepted, implemented)
- [Spec: configuration file and `apply`](spec-config.md) — declarative JSON deployment description, interpreted by `apply`, written by the sessions `config new` and `config edit` and read back by `script`; the format of version 2 (a list of VMs holding their components, the models held by their engine, and a root `links` array that says which model is shown in which chat interface) is decided and not implemented; what a model needs (proxy, llmfit) is implemented
- [Spec: VM script generator](spec-vm-generator.md) — the generator as three commands: `config new` and `config edit` (the interactive rendering of the journey, create and edit the configuration) and `script` (configuration to scripts, no prompt), package source, shape of the generated VM script
- [Decision: JSON output without `--json`?](decision-json-output-rule.md) — `--json` accepted everywhere, JSON by default allowed for data-only commands (accepted)
- [Spec: the journey](spec-journey.md) — from a need to a stack, in seven steps defined once and walked either as an interactive session or with arguments and `--json`; rules that keep the two in step
- [Spec: capabilities of the CLI](spec-capabilities.md) — `catalog`, `host`, `config schema` / `validate`, result documents, typed options, secrets; one document per capability
- [Spec: renderings](spec-rendering.md) — the same document shown as text and questions for a person, as `--json` and arguments for a program; the appearance of the text (colour, symbols, aligned columns, no TUI, with a plain fallback); `guide`; parity checks
- [Spec: model fit and VM sizing](spec-model-fit.md) — `suggest`, `check`, `plan` of `provisioning llmfit`, the estimated margin, llmfit as an option; the resources declared by each component and the stack with no model are implemented
- [Spec: Apache CloudStack page](spec-cloudstack.md) — **long term, after the integration through the CloudStack API** (spec on the branch `cloudstack-v1`): a native section of the CloudStack UI, contributed upstream, to define a topology of VMs for a local AI (web VM, engine VM…), create its resources and monitor what concerns the use of the AI; a third rendering of the journey over a Rust core built for WebAssembly, no server, the tagged resources, the read-only status document of the proxy (specified, not implemented)
- [Spec: several VMs, and the editor of the configuration](spec-multi-vm.md) — the VMs of the configuration, any number of VMs with optional roles, one generated script per VM, the generator as creator and editor of the configuration (`config new`, `config edit`) and, apart, `script`, the link between VMs (a model shown in the chat interface of another VM) finished once the VMs are up (proposed: by a generated link script fed by a file the engine VM writes, so that installing needs no command typed on a VM; today by hand), `add-endpoint` with an API key and a certificate; a single machine is a file of one VM (the `vm` field of version 1 and the two-VM session are implemented; the format of version 2, roles, any number of VMs and the editor are proposed)
- [Spec: service commands](spec-service-commands.md) — `service start|stop|enable|disable|status`: the units declared by each component, the scope and the order, `enable`/`disable` on the boot only (and LibreChat), the health wait, root and `--dry-run`, `install`/`apply` bringing a component back, the state of the units, the test plan (implemented, unit-tested, run on a VM except the vLLM units, not part of rc4)
- [Spec: options of the command line](spec-cli-options.md) — unknown, misplaced or useless options refused before anything changes; options go after the command (implemented, run on a VM)
- [Spec: the update of a package on a running stack](spec-update.md) — what the administrator runs after installing a new package (the scripts of a new generation or `apply`), what is kept (models, accounts, data), what changes, a run with no change, the failure cases, and the tests; closes the downgrade by an old script (accepted, implemented)
