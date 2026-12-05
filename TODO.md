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

Unit-tested with fake components, and run for real by `tests/integration/multi-vm.sh` on three libvirt VMs (Ubuntu 24.04, 2026-12-04, 76 checks; the other scenarios were not run again for this change) ([spec: several VMs](docs/spec-multi-vm.md#follow-up-scripts), [decision](docs/decision-vm-generator.md)): `proxy nginx export-link`, `run-phase install|link`, a folder per generation (`easy-cs-ai-<date-time>/`) holding `easy-cs-ai-1-install-<vm>.sh` for every VM and `easy-cs-ai-2-link-<vm>.sh` for each VM that shows a model of another VM. What is left:

 [ ] **Open questions** to settle with the first real use: which address the URL uses after the install (the re-run that renews the certificate, an address that changes), the stale link file ([spec: several VMs](docs/spec-multi-vm.md#open-questions)). How the file travels and the size of the user-data are closed as out of scope of rc4.

## Release candidate 4

The scope, the decisions and the exit criteria are in [docs/rc4.md](docs/rc4.md) (proposed). One specification to get approved before any code (the other one, the copy of the link file, is approved):

- [ ] **The update of a package on a running stack** is specified in [docs/spec-update.md](docs/spec-update.md) (accepted). Nothing below exists yet; each item is to implement:
  - [ ] **No downgrade by an old install script**: `vm_script/templates/vm-script.sh.tpl` compares the installed version with the pinned one (pre-releases ordered) and stops with exit 1 when the installed one is newer or unreadable.
  - [ ] **`apply --upgrade`**: without it, an installed component keeps the version of its state (and `<new> available` is reported); with it, a component with no `version` in the file follows the default of the package.
  - [ ] **`script --upgrade`**: writes `"upgrade": true` in the bundle (`schema_version` stays 1), and `run-phase install` passes it to `apply`.
  - [ ] **`unchanged` / `reconfigured` / `upgraded` statuses** (with both versions) in the output and in `--json` of `apply` and `run-phase`, and `apply --dry-run` showing installed and available versions.
  - [ ] **Tests**: the `bats` cases of the [spec](docs/spec-update.md#tests) (fake components, install-script template, state of the previous release) and the `update` step of `tests/integration/multi-vm.sh` and `lifecycle.sh`, run on a VM before the tag.
  - [ ] **Documentation after the code**: the update task of [docs/maintenance.md](docs/maintenance.md), the `Status` of the spec, [docs/rc4.md](docs/rc4.md) (case of work 4) and the roadmap.

## Maintenance by hand: gaps

[docs/maintenance.md](docs/maintenance.md) documents what the commands do today. These are the tasks of [rc4](docs/rc4.md#4-update-and-maintenance-by-hand) that the commands do not make yet; each needs a specification, approved, before any code ([AGENTS.md](AGENTS.md)). The four commands are specified in [docs/spec-maintenance-commands.md](docs/spec-maintenance-commands.md) (`proposed`, not approved, with its open questions), the fifth gap in [docs/decision-reinstall-options.md](docs/decision-reinstall-options.md) (`proposed`).

- [ ] **Link a web VM again, with no new generation** ([spec](docs/spec-maintenance-commands.md#4-easy-cs-ai-relink)): `easy-cs-ai relink <link-file>...` repoints the existing endpoints of a web VM to the new address, key or certificate of an engine VM, with no bundle and no generation; `component proxy nginx export-link --refresh` makes the link file true after a change by hand. Today `run-phase link` needs a bundle that only `script` writes and refuses a link file of another generation, and `add-endpoint` by hand needs the key and the certificate as two files. Needed to **replace an engine VM**, after a **key rotation** and after a new `--server-name`.
- [ ] **No command prints the certificate of an engine VM** ([spec](docs/spec-maintenance-commands.md#1-component-proxy-nginx-show-certificate)): `component proxy nginx show-certificate [--names]`; today `show-key` prints the key and the certificate is only in the link file.
- [ ] **Move a model from one engine VM to another** ([spec](docs/spec-maintenance-commands.md#5-moving-a-model)): proposed with **no new command**: the sequence is a change of configuration (new generation, install script of the new engine VM, link script with `--prune`, then `remove` on the old one), plus a warning of `remove` when the link file of the VM names the model. Not documented or run yet.
- [ ] **No command generates a new API key** ([spec](docs/spec-maintenance-commands.md#2-component-proxy-nginx-rotate-key)): `component proxy nginx rotate-key [--api-key-file]`, touching the key only, rewriting the link file, the old key getting a 401; today a key is rotated by passing one with `--api-key-file` to an install again (which resets the options not repeated).
- [ ] **Installing again resets the options it does not repeat** ([decision](docs/decision-reinstall-options.md)): proposed to keep the reset (`install` and `apply` are declarations), warn about each option that goes back to its default, and add `--keep-options` to `install`. Waiting for the developer's choice (A keep, B adopt, C recommended).
- [ ] **The update of a package**: [specification to write](#release-candidate-4), the task of the page points to it and describes no sequence.
- [ ] **Not tested**: the restart of the services after a change of the port or the bind of Ollama, the 401 of the old key after a rotation (both need a VM; the step `rotate` of [the spec](docs/spec-maintenance-commands.md#2-component-proxy-nginx-rotate-key) covers the second); the tasks of the page have not been run on a VM.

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
- [ ] **What a failed script prints** (the journal, run the same script again, [spec](docs/spec-multi-vm.md#when-a-script-fails)): unit-tested with fake components, never seen on a VM after a real failure; [docs/several-vms.md](docs/several-vms.md) says the same.
- [ ] **The scenario of several VMs** ([tests](tests/integration/README.md#the-scenario-of-several-vms-multi-vmsh)): written, to be run.

## Apache CloudStack integration

Specification only, nothing written ([spec: CloudStack](docs/spec-cloudstack.md)). The format of version 2 it needs is implemented.

- [ ] **Topology page** (define, create, monitor) as a native section of the CloudStack UI, contributed to `apache/cloudstack`.
- [ ] **Core in Rust**, a library with no input or output, built for Linux (the CLI) and WebAssembly (the page): reopens [decision: scripting language](docs/decision-scripting-language.md), proposed for this part only.
- [ ] **Publish the status document of the proxy.** The generator exists (`install_scripts/lib/status-document.sh generate`, `tests/unit/status_document.bats`, [spec](docs/spec-cloudstack.md#status-document-what-is-written-and-what-is-not)); nothing yet makes a VM serve it. To do, in this order, each as its own change:
  - **Out of rc4** ([docs/rc4.md](docs/rc4.md)): the phases 1-2 (#17) and the debian work are merged, so this can start after the rc4 tag. It edits `nginx.sh` and `templates/nginx/`: do it on its own branch, from an up-to-date `main`.
  - **Settle the monitoring key** with the developer first (options a, b, c of the [open questions](docs/spec-cloudstack.md#open-questions)): the status path needs its own key check, and (b) is an exception to the no-secret-in-user-data rule. Specification before code ([AGENTS.md](AGENTS.md)).
  - **Log**: in the nginx templates, `log_format easy_cs_ai_status '$msec $status $request_time $easy_cs_ai_location'`, the `map $uri` giving the first path segment, an `access_log` of the API server only (never the web site server), and a rotation keeping a little over 24 hours. The format the generator reads is in the spec.
  - **Timer**: a `systemd` timer and oneshot unit (no daemon) running `status-document.sh generate --output <file>` every minute, installed by `nginx.sh install` and tracked for `uninstall`.
  - **Path**: `location = /easy-cs-ai/status.json` serving the file, with the monitoring key accepted there and nowhere else, the API key refused there, and the monitoring key refused on a model path.
  - **Browser access**: the origin option of the proxy (never a wildcard), the CORS and private-network preflight answers, on the status path only.
  - **Tests**: the proxy side of the [definition of done](docs/spec-cloudstack.md#definition-of-done) (`EASY_CS_AI_ROOT` mode): keys, paths, no daemon, absent for a VM with no proxy.
  - **Smaller**: `served` is the state of the engine, to become a live `list-models`; the CLI could expose the document (`status --json` is its local form).
- [ ] **To verify against the CloudStack version targeted**: every statement about its API and UI plugin mechanism is from memory ([to verify](docs/spec-cloudstack.md#to-verify-on-cloudstack)); where a topology is saved and the monitoring key are open questions.
