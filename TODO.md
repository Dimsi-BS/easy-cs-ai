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

The scope, the decisions and the exit criteria are in [docs/rc4.md](docs/rc4.md) (proposed). The update of a package ([spec](docs/spec-update.md)) is implemented; what is left of it is to run it.

- [ ] **The `update` step of the integration scenarios is written, not run**: `tests/integration/multi-vm.sh` (step 4) and `lifecycle.sh` (step 1b) install a second package on the VMs with `vm.sh run --update <version> [--upgrade]`, check what is kept and that the script of the old generation stops (`vm.sh run --previous`); no VM was available when it was written, so [exit criterion 3 of rc4](docs/rc4.md#exit-criteria) stands until it is run. Not covered by the step even then: a marker written in a conversation (only the account is checked), and a component that really moves unless `ECSAI_UPDATE_OLLAMA_VERSION` names another release of Ollama ([spec: update](docs/spec-update.md#tests)).
- [ ] **The pending manifest of a component that fails to upgrade** is not asserted by the bats test of the update: the fake components write none, the real ones write the manifest of an install that fails ([spec: state format](docs/spec-state-format.md#pending-manifest)); the scenarios do not make an upgrade fail.

## Maintenance by hand: gaps

[docs/maintenance.md](docs/maintenance.md) documents what the commands do today. These are the tasks of [rc4](docs/rc4.md#4-update-and-maintenance-by-hand) that the commands do not make yet; each needs a specification, approved, before any code ([AGENTS.md](AGENTS.md)). The four commands (two of them now implemented: `relink` and `export-link --refresh`) are specified in [docs/spec-maintenance-commands.md](docs/spec-maintenance-commands.md) (accepted, 2026-12-05), the fifth gap in [docs/decision-reinstall-options.md](docs/decision-reinstall-options.md) (accepted). Each item below is to implement.

- [ ] **`--keep-options`: what is left** ([decision](docs/decision-reinstall-options.md)): the warning, the flag, the `option_reset` and `model_linked_elsewhere` entries of the `warnings` of `--json` and the warning of `easy-cs-ai --dry-run install` are implemented and unit-tested with fake components (not run on a VM). Not done: the step 4 of `lifecycle.sh` (LibreChat) using `--keep-options` and checking the port, never run on a VM.
- [ ] **Not tested**: the restart of the services after a change of the port or the bind of Ollama (needs a VM); the tasks of the page have not been run on a VM.
- [ ] **`show-certificate` and `rotate-key` are unit-tested and were run once on a single Ubuntu 24.04 (WSL) with the real nginx** ([spec](docs/spec-maintenance-commands.md)): the old key got 401 and the new one 200, the certificate equalled the one of the link file, the link file held the new key. Not tested: a real VM of the scenario, and the web VM answering again after the link is made again. The steps `rotate` (401, 200, answer after `relink`) of `multi-vm.sh` are to write and to run.
- [ ] **`relink` and `export-link --refresh`: implemented, not run on a VM** ([spec](docs/spec-maintenance-commands.md#4-easy-cs-ai-relink)): unit-tested with fake components only. The steps `replace` and `rotate` of `tests/integration/multi-vm.sh` (an engine VM replaced, a key rotated, the web VM answering through LibreChat after `relink` with no new generation) are not written, so the real `add-endpoint` repoint, the certificate bundle and the recreation of the API container are unverified. Not written either: the `WARN` of `install proxy nginx` when a link file exists and the server name, the certificate or the key changed, and the report of `key` and `certificate` as `changed|same` in `relink --dry-run` (`list-endpoints` shows no key, so the plan says the key and certificate are set from the file); `--as` makes two recreations of the API container, not one; a link of the file aimed at another web VM is reported as missing here (exit 4).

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

## KVM integration

Specification only, nothing written ([spec: KVM](docs/spec-kvm.md)). Pull requests of this subject target the branch `kvm-v1`, not `main`.

- [ ] **Approve the spec** with the developer (the common specifications are accepted; the decisions of 2026-12-05 and the place of the code, `vm_script/lib/integration-kvm.sh`, 2026-12-11, are in the spec; what stays open: DNS names, whether `multi-vm.sh` calls `kvm apply`) before any code ([AGENTS.md](AGENTS.md)).
- [ ] **The shared library and `easy-cs-ai deliver`**, dependencies of `kvm`, listed in the [section below](#delivery-shared-by-the-cloudstack-and-kvm-integrations).
- [ ] **`kvm plan` and `kvm apply --create-only`** (`vm_script/lib/integration-kvm.sh`, on the common library): checks of the hypervisor, image, disk, seed, `virt-install`, marks; unit tests with fake `virsh`, `virt-install`, `qemu-img`, `xorriso`.
- [ ] **`vm.sh` sources `integration-kvm.sh`** and calls `kvm_create` ([decision 4](docs/spec-kvm.md#decisions)), in a step after the first one; `vm.sh` keeps its network and its `ECSAI_VM_*` variables.
- [ ] **`kvm apply` with delivery, `status`, `destroy`**, then a run on a real hypervisor ([to verify](docs/spec-kvm.md#to-verify-on-a-real-hypervisor)).

## Delivery shared by the CloudStack and KVM integrations

Specification only, nothing written ([spec: deliver](docs/spec-deliver.md)). Pull requests of this subject target the branch `kvm-cloudstack-common`, not `main`; `cloudstack-v1` and `kvm-v1` take it from there.

- [ ] **`script`: replace `--output <parent>` by `--output-in <parent>` and `--output-as <folder>`** (no alias, [spec](docs/spec-integration-commands.md#the-generation)); `plan`, `apply` and `deliver` take only `--generation <folder>` to reuse a generation. Update [spec: several VMs](docs/spec-multi-vm.md#names), the help text and the tests.
- [ ] **The shared library of the integrations** (`vm_script/lib/integration.sh`, layer 3: target file, generation, plan/apply/marks loop, hosts document, `--json`, exit codes; [spec](docs/spec-integration-commands.md), accepted 2026-12-11), with the unit tests common to every integration against a fake of the place; then `kvm` and `cloudstack` on top of it (their own sections).
- [ ] **`easy-cs-ai deliver`**: hosts document, wait for SSH, phase 1 in parallel, phase 2 with the link files, `--json` result; unit tests with a fake `ssh` and `scp`, then `multi-vm.sh` through a hosts document.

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
