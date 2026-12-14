# TODO: specified, not implemented

[← Back to project root](README.md)

This file lists the **gap between what is specified (or decided) and what is implemented**. We often specify more than we build right away; the specs in [docs](docs/README.md) say what the product will be, this file says what it is not yet.

## How to keep it

- **When you specify something you do not implement in the same change, add a line here.** When you implement it, remove the line (and update the `Status` of the spec and the [roadmap](docs/status.md#roadmap)).
- One line per item: what, the spec that defines it, what exists today, and what blocks it or depends on it when that matters.
- An item is *specified, not implemented*, or *implemented, not verified* (written and unit-tested, never run in the real environment). Nothing here is a bug of what exists.
- A spec that is only `proposed` can still change: the item is then a candidate, not a commitment.

## Configuration format of version 2

The format of version 2 is implemented. The format allows more than the validation accepts, and what is left is that gap ([spec: config](docs/spec-config.md#open-questions)).

- [ ] **Several instances of one component on a VM** (two engines, two chat interfaces, a free `name`, designated by a `component_ref`): writable, refused by the validation (`duplicate_component`) because the state of layer 1 has one entry per component; no question in the session.
- [ ] **Several links for one model** (a model shown in several chat interfaces): writable, refused by the validation (`unsupported_count`) ([spec: several VMs](docs/spec-multi-vm.md)).
- [ ] **`plan --config <file> --vm <name>`** for `provisioning llmfit`, to size from a configuration without listing the components again ([spec: model fit](docs/spec-model-fit.md)).

## Scripts for what follows the installation

Unit-tested with fake components, and run for real by `tests/integration/multi-vm.sh` on three libvirt VMs (Ubuntu 24.04, 2026-12-04, 76 checks) and, since, on two (an engine VM and a web VM, 2026-12-11) ([spec: several VMs](docs/spec-multi-vm.md#follow-up-scripts), [decision](docs/decision-vm-generator.md)): `proxy nginx export-link`, `run-phase install|link`, a folder per generation (`easy-cs-ai-<date-time>/`) holding `easy-cs-ai-1-install-<vm>.sh` for every VM and `easy-cs-ai-2-link-<vm>.sh` for each VM that shows a model of another VM. What is left:

 [ ] **Open questions** to settle with the first real use: which address the URL uses after the install (the re-run that renews the certificate, an address that changes), the stale link file ([spec: several VMs](docs/spec-multi-vm.md#open-questions)). How the file travels and the size of the user-data are closed as out of scope of rc4.

## Release candidate 4

The scope, the decisions and the exit criteria are in [docs/rc4.md](docs/rc4.md) (proposed). The update of a package ([spec](docs/spec-update.md)) is implemented and was run on VMs on 2026-12-11 (`lifecycle.sh` step 1b, `multi-vm.sh` step 4), like the conversation through LibreChat, the link and the maintenance commands; what is left is below.

- [ ] **The update: what its step does not cover** ([spec: update](docs/spec-update.md#tests)): a message written in a conversation before the update is not read back after it (only the account is checked), and no component really moves unless `ECSAI_UPDATE_OLLAMA_VERSION` names another release of Ollama for the second package: without it the step proves that nothing changes, not that a component follows the new package.
- [ ] **`vm.sh run --reuse` when the network was made again** stops with a message (the scripts name another address than the network has): tried against fake XML and a local server only, the case was not provoked on a VM. The reading of the gateway from libvirt was run (the network `ecsai-net` named `192.168.157.1`, the VMs downloaded the package).

## Maintenance by hand: gaps

[docs/maintenance.md](docs/maintenance.md) documents what the commands do today. These are the tasks of [rc4](docs/rc4.md#4-update-and-maintenance-by-hand) that the commands do not make yet; each needs a specification, approved, before any code ([AGENTS.md](AGENTS.md)). The four commands (`show-certificate`, `rotate-key`, `export-link --refresh` and `relink`: all implemented and unit-tested with fake components, none run on a VM) are specified in [docs/spec-maintenance-commands.md](docs/spec-maintenance-commands.md) (accepted, 2026-12-05), the fifth gap in [docs/decision-reinstall-options.md](docs/decision-reinstall-options.md) (accepted). Run on VMs on 2026-12-11 (`lifecycle.sh`, `multi-vm.sh`): `remove`, `--keep-options`, a new port of Ollama, `show-certificate`, `rotate-key`, `export-link --refresh`, `relink` and the replacement of an engine VM. What is left below is what those runs do not cover.

- [ ] **A command that repoints the chain after a new port (or bind) of Ollama.** Decided: the install warns and does not repoint. `add` writes the URL the engine has at that time in the upstream of the proxy and the endpoint of the chat interface; installing the engine again repoints neither (each component only knows itself). `ollama.sh` prints a WARN (with `--dry-run` too, and an `engine_address_changed` entry in the `warnings` of `--json`) that names the models and the way out (`remove` then `add`, or keep the address); unit-tested in `ollama.bats` and run on a VM (step 5b of `tests/integration/lifecycle.sh`, 2026-12-11: the warning, the chain still on the old address, no answer through the API). What is left: a command that repoints the chain would be an enclosing command of the CLI, specified first ([AGENTS.md](AGENTS.md)) if the warning proves not enough, and vLLM (a port per model) is not covered.
- [ ] **`relink --dry-run`, `relink --as` and the `--replaces` and `--dry-run` of `add-endpoint`: implemented and unit-tested with fake components, not run on a VM** ([spec](docs/spec-maintenance-commands.md#4-easy-cs-ai-relink)). The steps `rotate` and `replace` of `tests/integration/multi-vm.sh` (run on 2026-12-11) cover `rotate-key`, `show-certificate`, `export-link --refresh`, `relink`, `relink --endpoint` (the endpoint added by hand), a second `relink` that changes nothing, the replacement of an engine VM with no new generation, the certificate bundle and the recreation of the API container; they do not use those options.

## Components

- [ ] **AnythingLLM** as a second chat interface: [ranking](docs/decision-integration-order.md) `proposed`, not integrated.
- [ ] **LibreChat: registration that closes by itself after the first account** ([decision, point 5](docs/decision-librechat-install.md)). Today it stays open until closed with `--allow-registration false`.
- [ ] **LibreChat mail options** (SMTP relay, `public-url`, `registration-domains`, the relay check, `test-mail`) ([spec](docs/spec-librechat-mail-options.md)), proposed, not part of `install --defaults`.
- [ ] **Open questions of the decisions and specs** (secrets handling in the configuration and the generator, `guide` as a packaged skill, specs of another machine stored in the configuration): see the `Open questions` section of each spec; none blocks the implementation.

## Implemented, not verified in the real environment

- [ ] **`.deb` and `.rpm` release workflow**: written, never run ([decision: packaging](docs/decision-packaging.md), `.github/workflows/release.yml`).
- [ ] **Let's Encrypt against the real service**: the `provided` and `letsencrypt` cases of [`certificates.sh`](tests/integration/README.md#the-scenario-of-the-certificates-certificatessh) ran on a VM, the second against Pebble (a test ACME server) only; staging or production need a public name and the port 80 reachable from the Internet ([decision](docs/decision-nginx-certificates.md)).
- [ ] **Debian and a GPU**: the integration runs were on Ubuntu 24.04, CPU only; `vllm-gpu.sh` is the GPU scenario, written, not run. **Debian is out of rc4** (decided 2026-12-12, [details](docs/supported-distributions.md#debian-12-and-13-out-of-rc4)): `debian.sh` has not run to its end. Still to do: decide the `llmfit` version or the Debian 12 support (the C library finding is reported, not yet checked on the host), then run `debian.sh` on 12 and on 13.
- [ ] **vLLM install script**: written and unit-tested ([decision](docs/decision-vllm-install.md), still `proposed`), never run on a GPU: the scenario [`vllm-gpu.sh`](tests/integration/README.md#vllm-on-a-gpu-vllm-gpush-written-not-run) is written and not run. Still to do: the lock file of the dependencies (`install_scripts/templates/vllm/requirements-<version>.txt`), the pinned version and the Python range to check, gated Hugging Face models, the `docker` method (reserved, refused), and the options of a model (`gpu-memory-percent`, `max-model-len`) that `apply` validates but does not pass to `add-model`.
- [ ] **What a failed script prints** (the journal, run the same script again, [spec](docs/spec-multi-vm.md#when-a-script-fails)): unit-tested with fake components, never seen on a VM after a real failure; [docs/several-vms.md](docs/several-vms.md) says the same.

## Apache CloudStack page in the UI (long term)

Specification only, nothing written ([spec: CloudStack page](docs/spec-cloudstack.md)). **Much later than the integration through the CloudStack API** (`easy-cs-ai cloudstack`, specified on the branch `cloudstack-v1`, tracked there with `deliver` and `kvm`): the page comes after that integration has run on a real CloudStack. The format of version 2 it needs is implemented.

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
