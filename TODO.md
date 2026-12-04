# TODO: specified, not implemented

[← Back to project root](README.md)

This file lists the **gap between what is specified (or decided) and what is implemented**. We often specify more than we build right away; the specs in [docs](docs/README.md) say what the product will be, this file says what it is not yet.

## How to keep it

- **When you specify something you do not implement in the same change, add a line here.** When you implement it, remove the line (and update the `Status` of the spec and the [roadmap](README.md#roadmap)).
- One line per item: what, the spec that defines it, what exists today, and what blocks it or depends on it when that matters.
- An item is *specified, not implemented*, or *implemented, not verified* (written and unit-tested, never run in the real environment). Nothing here is a bug of what exists.
- A spec that is only `proposed` can still change: the item is then a candidate, not a commitment.

## Configuration format of version 2

The format of version 2 is implemented. The format allows more than the validation accepts, and what is left is that gap ([spec: config](docs/spec-config.md#open-questions)).

- [ ] **Several instances of one component on a VM** (two engines, two chat interfaces, a free `name`, designated by a `component_ref`): writable, refused by the validation (`duplicate_component`) because the state of layer 1 has one entry per component; no question in the session.
- [ ] **Several links for one model** (a model shown in several chat interfaces): writable, refused by the validation (`unsupported_count`) ([spec: several VMs](docs/spec-multi-vm.md)).
- [ ] **`plan --config <file> --vm <name>`** for `provisioning llmfit`, to size from a configuration without listing the components again ([spec: model fit](docs/spec-model-fit.md)).

## Scripts for what follows the installation

Specified as a proposal, nothing written ([spec: several VMs](docs/spec-multi-vm.md#follow-up-scripts), [decision](docs/decision-vm-generator.md)): installing, up to the link between VMs, needs no `easy-cs-ai` command typed on a VM. The format of version 2 it relies on is implemented.

- [ ] **`proxy nginx export-link`** and the end of the phase 1 install script of an engine VM, which writes the link file (URL of each model, API key, certificate, `0600`, atomic, run time only) when a link leaves its VM, the links being embedded in the script apart from the slice ([spec](docs/spec-multi-vm.md#proxy-nginx-export-link)).
- [ ] **`run-phase install|link <bundle>`** ([spec](docs/spec-cli.md#run-phase)): the command the generated scripts end on, which holds the logic of both phases (`apply` then `export-link`; the link of the models), with the bundle written by the script; the generated scripts are reduced to the header, the package, the bundle and one call. It also goes in the help and in the tree of commands, apart, marked used by the generated scripts.
- [ ] **Phase 2 link script** (`easy-cs-ai-2-link-<vm>.sh <link-file>...`, a call of `run-phase link`), only for a VM that has something to do that depends on the phase 1 of another VM, with the check of its prerequisites, the choice of the host and `--host` / `--remove-link-files` ([spec](docs/spec-multi-vm.md#the-link-script)).
- [ ] **A folder per generation and new names of the scripts** (`easy-cs-ai-<date-time>/easy-cs-ai-1-install-<vm>.sh`, `--output` becoming the parent folder) with the `Phase:` and `Generation:` header lines: replaces `<output>-<vm>.<ext>` and the list of stale scripts, so the tests that name the scripts change with it.
- [ ] **`--prune` of the link script**, and the mark that `add-endpoint` records on the endpoints a link script creates ([spec](docs/spec-multi-vm.md#the-link-script)).
- [ ] **`guide.txt`**: the new step 7 (scripts in a folder, the `next_steps` to hand to the user, never read a link file) and the `export-link` in step 9, to put in the shipped file with the implementation, not before ([wording](docs/spec-multi-vm.md#for-a-program)); `tests/unit/cli_ai.bats` follows. The documents are specified in [spec: capabilities](docs/spec-capabilities.md#proposed-follow-up-scripts-in-the-documents).
- [ ] **`next_steps` as objects** (`id`, `vm_ref`, `script`, `link`, `text`) naming the scripts and the link file instead of commands ([spec](docs/spec-multi-vm.md#the-next-steps-as-objects)).
- [ ] **Open questions** to settle with the first real use: how the link file travels between VMs, which address the URL uses, the path and lifetime of the file, the size of the user-data ([spec: several VMs](docs/spec-multi-vm.md#open-questions)).

## Release candidate 4

The scope, the decisions and the exit criteria are in [docs/rc4.md](docs/rc4.md) (proposed). Two specifications to write and get approved before any code:

- [ ] **The copy of the link file removed by the link script** at the end of a run, unless the administrator asks to keep it ([rc4](docs/rc4.md#specifications-to-write-first)): changes the behaviour of the follow-up scripts above.
- [ ] **The update of a package on a running stack**: scripts or `apply` run again, models, accounts and data kept ([rc4](docs/rc4.md#specifications-to-write-first)).

## Components

- [ ] **AnythingLLM** as a second chat interface: [ranking](docs/decision-integration-order.md) `proposed`, not integrated.
- [ ] **LibreChat: registration that closes by itself after the first account** ([decision, point 5](docs/decision-librechat-install.md)). Today it stays open until closed with `--allow-registration false`.
- [ ] **LibreChat mail options** (SMTP relay, `public-url`, `registration-domains`, the relay check, `test-mail`) ([spec](docs/spec-librechat-mail-options.md)), proposed, not part of `install --defaults`.
- [ ] **Open questions of the decisions and specs** (secrets handling in the configuration and the generator, `guide` as a packaged skill, specs of another machine stored in the configuration): see the `Open questions` section of each spec; none blocks the implementation.

## Implemented, not verified in the real environment

- [ ] **`.deb` and `.rpm` release workflow**: written, never run ([decision: packaging](docs/decision-packaging.md), `.github/workflows/release.yml`).
- [ ] **nginx certificates `provided` and Let's Encrypt**: unit-tested, not run on a VM ([decision](docs/decision-nginx-certificates.md)); the self-signed case has been run.
- [ ] **Debian and a GPU**: the integration runs were on Ubuntu 24.04, CPU only; `vllm-gpu.sh` is the GPU scenario, written, not run.
- [ ] **vLLM install script**: written and unit-tested ([decision](docs/decision-vllm-install.md), still `proposed`), never run on a GPU: the scenario [`vllm-gpu.sh`](tests/integration/README.md#vllm-on-a-gpu-vllm-gpush-written-not-run) is written and not run. Still to do: the lock file of the dependencies (`install_scripts/templates/vllm/requirements-<version>.txt`), the pinned version and the Python range to check, gated Hugging Face models, the `docker` method (reserved, refused), and the options of a model (`gpu-memory-percent`, `max-model-len`) that `apply` validates but does not pass to `add-model`.
- [ ] **The scenario of several VMs** ([tests](tests/integration/README.md#the-scenario-of-several-vms-multi-vmsh)): written, to be run.

## Apache CloudStack integration

Specification only, nothing written ([spec: CloudStack](docs/spec-cloudstack.md)). The format of version 2 it needs is implemented.

- [ ] **Topology page** (define, create, monitor) as a native section of the CloudStack UI, contributed to `apache/cloudstack`.
- [ ] **Core in Rust**, a library with no input or output, built for Linux (the CLI) and WebAssembly (the page): reopens [decision: scripting language](docs/decision-scripting-language.md), proposed for this part only.
- [ ] **Status document of the proxy** (use of the models: in use, idle, never used; requests, errors, latency), refreshed by a timer and served by the reverse proxy ([spec](docs/spec-cloudstack.md#the-status-document)).
- [ ] **To verify against the CloudStack version targeted**: every statement about its API and UI plugin mechanism is from memory ([to verify](docs/spec-cloudstack.md#to-verify-on-cloudstack)); where a topology is saved and the monitoring key are open questions.
