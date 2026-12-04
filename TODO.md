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

Written and unit-tested with fake components, **never run on VMs** ([spec: several VMs](docs/spec-multi-vm.md#follow-up-scripts), [decision](docs/decision-vm-generator.md)): `proxy nginx export-link`, `run-phase install|link`, a folder per generation (`easy-cs-ai-<date-time>/`) holding `easy-cs-ai-1-install-<vm>.sh` for every VM and `easy-cs-ai-2-link-<vm>.sh` for each VM that shows a model of another VM. What is left:

- [ ] **`next_steps` as objects** (`id`, `vm_ref`, `script`, `link`, `text`) naming the scripts and the link file instead of commands ([spec](docs/spec-multi-vm.md#the-next-steps-as-objects)): today `script` still prints the four steps with the commands of `component ... show-key` and `add-endpoint`, which the scripts now replace.
- [ ] **`--prune` of the link script** (`run-phase link --prune` is refused for now), and the mark that `add-endpoint` records on the endpoints a link script creates ([spec](docs/spec-multi-vm.md#the-link-script)).
- [ ] **`guide.txt`**: the new step 7 (scripts in a folder, the `next_steps` to hand to the user, never read a link file) and the `export-link` in step 9, to put in the shipped file with the next steps ([wording](docs/spec-multi-vm.md#for-a-program)); `tests/unit/cli_ai.bats` follows.
- [ ] **The integration scenario `multi-vm.sh` runs the follow-up scripts** instead of the commands (it only uses the install scripts of the new folder today), and a bats test that a link script and a link file give the endpoint the commands gave.
- [ ] **Open questions** to settle with the first real use: how the link file travels between VMs, which address the URL uses, the path and lifetime of the file, the size of the user-data ([spec: several VMs](docs/spec-multi-vm.md#open-questions)).

## Components

- [ ] **vLLM install script**: [decision](docs/decision-vllm-install.md) is `proposed`; Python venv by default, `docker` reserved with `--method venv|docker` in the interface from the start. Roadmap: not started.
- [ ] **AnythingLLM** as a second chat interface: [ranking](docs/decision-integration-order.md) `proposed`, not integrated.
- [ ] **LibreChat: registration that closes by itself after the first account** ([decision, point 5](docs/decision-librechat-install.md)). Today it stays open until closed with `--allow-registration false`.
- [ ] **LibreChat mail options** (SMTP relay, `public-url`, `registration-domains`, the relay check, `test-mail`) ([spec](docs/spec-librechat-mail-options.md)), proposed, not part of `install --defaults`.
- [ ] **Open questions of the decisions and specs** (secrets handling in the configuration and the generator, `guide` as a packaged skill, specs of another machine stored in the configuration): see the `Open questions` section of each spec; none blocks the implementation.

## Implemented, not verified in the real environment

- [ ] **`.deb` and `.rpm` release workflow**: written, never run ([decision: packaging](docs/decision-packaging.md), `.github/workflows/release.yml`).
- [ ] **nginx certificates `provided` and Let's Encrypt**: unit-tested, not run on a VM ([decision](docs/decision-nginx-certificates.md)); the self-signed case has been run.
- [ ] **Debian and a GPU**: the integration runs were on Ubuntu 24.04, CPU only.
- [ ] **The scenario of several VMs** ([tests](tests/integration/README.md#the-scenario-of-several-vms-multi-vmsh)): written, to be run.

## Apache CloudStack integration

Specification only, nothing written ([spec: CloudStack](docs/spec-cloudstack.md)). The format of version 2 it needs is implemented.

- [ ] **Topology page** (define, create, monitor) as a native section of the CloudStack UI, contributed to `apache/cloudstack`.
- [ ] **Core in Rust**, a library with no input or output, built for Linux (the CLI) and WebAssembly (the page): reopens [decision: scripting language](docs/decision-scripting-language.md), proposed for this part only.
- [ ] **Status document of the proxy** (use of the models: in use, idle, never used; requests, errors, latency), refreshed by a timer and served by the reverse proxy ([spec](docs/spec-cloudstack.md#the-status-document)).
- [ ] **To verify against the CloudStack version targeted**: every statement about its API and UI plugin mechanism is from memory ([to verify](docs/spec-cloudstack.md#to-verify-on-cloudstack)); where a topology is saved and the monitoring key are open questions.
