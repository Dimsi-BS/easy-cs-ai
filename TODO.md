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

Unit-tested with fake components, and run for real by `tests/integration/multi-vm.sh` on three libvirt VMs (Ubuntu 24.04, 2026-12-04, 76 checks; the other scenarios were not run again for this change) ([spec: several VMs](docs/spec-multi-vm.md#follow-up-scripts), [decision](docs/decision-vm-generator.md)): `proxy nginx export-link`, `run-phase install|link`, a folder per generation (`easy-cs-ai-<date-time>/`) holding `easy-cs-ai-1-install-<vm>.sh` for every VM and `easy-cs-ai-2-link-<vm>.sh` for each VM that shows a model of another VM. What is left:

 [ ] **Open questions** to settle with the first real use: which address the URL uses after the install (the re-run that renews the certificate, an address that changes), the stale link file ([spec: several VMs](docs/spec-multi-vm.md#open-questions)). How the file travels and the size of the user-data are closed as out of scope of rc4.

## Release candidate 4

The scope, the decisions and the exit criteria are in [docs/rc4.md](docs/rc4.md) (proposed). The update of a package ([spec](docs/spec-update.md)) is implemented; what is left of it is to run it.

- [ ] **The `update` step of the integration scenarios is written, not run**: `tests/integration/multi-vm.sh` (step 4) and `lifecycle.sh` (step 1b) install a second package on the VMs with `vm.sh run --update <version> [--upgrade]`, check what is kept and that the script of the old generation stops (`vm.sh run --previous`); no VM was available when it was written, so [exit criterion 3 of rc4](docs/rc4.md#exit-criteria) stands until it is run. Not covered by the step even then: a marker written in a conversation (only the account is checked), and a component that really moves unless `ECSAI_UPDATE_OLLAMA_VERSION` names another release of Ollama ([spec: update](docs/spec-update.md#tests)).
- [ ] **The conversation through LibreChat in `tests/integration/multi-vm.sh` and `lifecycle.sh` is written, not run** ([decision of rc4](docs/rc4.md#decisions-of-the-review), [tests](tests/integration/README.md#the-conversation-through-librechat)): the test account sends a message through the chat route of LibreChat 0.8.7 (`POST /api/agents/chat/<endpoint>`, the SSE stream, the conversation read back; one helper, `tests/integration/lib/librechat-chat.sh`, shared by both scenarios). `multi-vm.sh` does it after the link, the update, the second run, `rotate` and `replace`; `lifecycle.sh` after the install, both runs of the update, the reboot, step 4 (other ports), step 5 (LibreChat installed again) and `install --defaults`, and checks at step 5c (`remove`) that the endpoint gets no reply. Not asserted: a conversation after step 5b (a new port of Ollama), until the behaviour of the next line is decided. The routes were read in the source of that version, not tried against it: the first run may have to correct the body of the message or the reading of the reply.
- [ ] **`tests/integration/multi-vm.sh` on two VMs is written, not run** ([rc4](docs/rc4.md#goal), [tests](tests/integration/README.md#the-scenario-of-several-vms-multi-vmsh)): one engine VM and one web VM; the link by hand (`add-endpoint`) and `relink --endpoint`, which a third VM covered, are made on a second endpoint of the same web VM. Two endpoints to one model on one LibreChat (the certificate twice in its bundle, two relinks in a row) have not been run.
- [ ] **`tests/integration/vm.sh` reads the gateway from libvirt: written, not run on a VM.** `gateway()` built the address from `$WORK/net-number`, which can name another subnet than a network that already exists (`192.168.158.1` while the bridge is `192.168.157.1`, found running `multi-vm.sh` in WSL): the VMs could not download the package and every install script failed with exit 5. It now reads the `<ip address>` of `virsh net-dumpxml` (`net-number` is only where the numbering of a new network starts), `status` shows that address, and `run` stops with a message when the package is not served at the URL the VM uses, or, with `--reuse`, when the scripts of the generation name another address than the network now has (run again without `--reuse`) (the reading of the XML and the check of the server were tried against fake XML and a local server only). To confirm on the next VM run of `multi-vm.sh`, with no number written by hand in `net-number`.

## Maintenance by hand: gaps

[docs/maintenance.md](docs/maintenance.md) documents what the commands do today. These are the tasks of [rc4](docs/rc4.md#4-update-and-maintenance-by-hand) that the commands do not make yet; each needs a specification, approved, before any code ([AGENTS.md](AGENTS.md)). The four commands (`show-certificate`, `rotate-key`, `export-link --refresh` and `relink`: all implemented and unit-tested with fake components, none run on a VM) are specified in [docs/spec-maintenance-commands.md](docs/spec-maintenance-commands.md) (accepted, 2026-12-05), the fifth gap in [docs/decision-reinstall-options.md](docs/decision-reinstall-options.md) (accepted). What is left below is to run on a VM, or not tested.

- [ ] **`--keep-options`: implemented, not run on a VM** ([decision](docs/decision-reinstall-options.md)): the warning, the flag, the `option_reset` and `model_linked_elsewhere` entries of the `warnings` of `--json` and the warning of `easy-cs-ai --dry-run install` are implemented and unit-tested with fake components. Step 4 of `tests/integration/lifecycle.sh` moves LibreChat off its default ports, checks the warning of `--dry-run` without the flag, then closes the registration with `--keep-options` and checks that the ports are kept: **written, not run on a VM**.
- [ ] **A new port (or bind) of Ollama: the proxy and LibreChat do not follow, and the install says so (a warning, decided; no repoint): implemented, not run on a VM.** `add` writes the URL the engine has at that time in the upstream of the proxy and the endpoint of the chat interface; installing the engine again repoints neither (each component only knows itself). `ollama.sh` now reads its own state and, when the address a client uses changes while a model is exposed or linked, prints a WARN (with `--dry-run` too, and an `engine_address_changed` entry in the `warnings` of `--json`) that names the models and the way out (`remove` then `add`, or keep the address); unit-tested in `ollama.bats`. Step 5b of `tests/integration/lifecycle.sh` checks the warning and that the chain still names the old address: **written, not run on a VM**. Not covered: vLLM (a port per model), and a command that repoints the chain, which would be an enclosing command of the CLI, specified first ([AGENTS.md](AGENTS.md)) if the warning proves not enough. The other tasks of the page have not been run on a VM either; `remove` is step 5c of the same scenario, written, not run.
- [ ] **`show-certificate` and `rotate-key` are unit-tested and were run once on a single Ubuntu 24.04 (WSL) with the real nginx** ([spec](docs/spec-maintenance-commands.md)): the old key got 401 and the new one 200, the certificate equalled the one of the link file, the link file held the new key. Not tested: a real VM of the scenario, and the web VM answering again after the link is made again. The step `rotate` of `multi-vm.sh` (the old key 401, the new one 200, `export-link --refresh`, `show-certificate` against the link file, `relink`, the answer through LibreChat with no new generation) is **written, not run on a VM** (non executé sur VM): to run.
- [ ] **`relink` and `export-link --refresh`: implemented, not run on a VM** ([spec](docs/spec-maintenance-commands.md#4-easy-cs-ai-relink)): unit-tested with fake components only (the `install` warning of a stale link file, the `changed|same` of the key and the certificate in `relink --dry-run`, the single recreation of `--as` and the link of a file for another web VM are done and unit-tested too). The sequence of replacing an engine VM is documented in [docs/maintenance.md](docs/maintenance.md#replace-the-engine-vm). The steps `replace` and `rotate` of `tests/integration/multi-vm.sh` (an engine VM replaced, a key rotated, the web VMs answering through LibreChat after `relink` with no new generation) are **written, not run on a VM** (non executé sur VM), so the real `add-endpoint` repoint (`--replaces`, `--dry-run`), the certificate bundle and the recreation of the API container are unverified.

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

Specification only, nothing written ([spec: KVM](docs/spec-kvm.md)). Pull requests of this subject target the branch `kvm-cloudstack-integration`, not `main`.

- [ ] **Approve the spec** with the developer (the common specifications are accepted; the decisions of 2026-12-05 and the place of the code, `vm_script/lib/integration-kvm.sh`, 2026-12-11, are in the spec; the name prefix `ecsai`, `multi-vm.sh` keeping the creation functions and the scenario `kvm.sh`, 2026-12-11, too; what stays open until the first real run: DNS names) before any code ([AGENTS.md](AGENTS.md)).
- [ ] **The shared library and `easy-cs-ai deliver`**, dependencies of `kvm`, listed in the [section below](#delivery-shared-by-the-cloudstack-and-kvm-integrations).
- [ ] **`kvm plan` and `kvm apply --create-only`** (`vm_script/lib/integration-kvm.sh`, on the common library): checks of the hypervisor, image, disk, seed, `virt-install`, marks; unit tests with fake `virsh`, `virt-install`, `qemu-img`, `xorriso`.
- [ ] **`vm.sh` sources `integration-kvm.sh`** and calls `kvm_create` ([decision 4](docs/spec-kvm.md#decisions)), in a step after the first one; `vm.sh` keeps its network and its `ECSAI_VM_*` variables.
- [ ] **`kvm apply` with delivery, `status`, `destroy`**, then a run on a real hypervisor ([to verify](docs/spec-kvm.md#to-verify-on-a-real-hypervisor)).
- [ ] **The scenario `tests/integration/kvm.sh`** ([decision 9](docs/spec-kvm.md#decisions)): `kvm apply` end to end on a small topology (creation, `deliver`, marks, `destroy`), by hand like the other scenarios; `multi-vm.sh` keeps calling the creation functions.
- [ ] **`name_prefix`** (default `ecsai`) in the common library: validation (letters, digits, hyphens, 63 characters in all), the name `<name_prefix>-<topology>-<vm>`, never a mark ([spec](docs/spec-integration-commands.md#the-target-file)); unit tests common to both integrations.

## Delivery shared by the CloudStack and KVM integrations

Spec accepted; `deliver` is written (see its line), the library and `script --output-in` are not ([spec: deliver](docs/spec-deliver.md)). Pull requests of this subject target the branch `kvm-cloudstack-integration`, not `main`.

- [ ] **`script`: replace `--output <parent>` by `--output-in <parent>` and `--output-as <folder>`** (no alias, [spec](docs/spec-integration-commands.md#the-generation)); `plan`, `apply` and `deliver` take only `--generation <folder>` to reuse a generation. Update [spec: several VMs](docs/spec-multi-vm.md#names), the help text and the tests.
- [ ] **The shared library of the integrations** (`vm_script/lib/integration.sh`, layer 3: target file, generation, plan/apply/marks loop, hosts document, `--json`, exit codes; [spec](docs/spec-integration-commands.md), accepted 2026-12-11), with the unit tests common to every integration against a fake of the place; then `kvm` and `cloudstack` on top of it (their own sections).
- [ ] **`easy-cs-ai deliver`: implemented and unit-tested with a fake `ssh`, `scp`, `ssh-keyscan` and `ssh-keygen`, not run on a VM** (`vm_script/lib/deliver.sh`, [spec](docs/spec-deliver.md#as-implemented)). What is left: **`tests/integration/multi-vm.sh` through a hosts document** (three libvirt VMs, `deliver` instead of the by-hand copy of the scripts and of the link files: the first real run, the three points of [to verify](docs/spec-deliver.md#to-verify-on-a-real-run)), not run, to do as the next step; and **the run under `systemd-run --wait`** (a lost connection should not stop a long install), not written, to decide with the first real run. A lone VM with no name is refused (the hosts document designates VMs by name).

## Apache CloudStack integration (through its API)

Specification only, nothing written ([spec: CloudStack API](docs/spec-cloudstack-api.md)). Pull requests of this subject target the branch `kvm-cloudstack-integration`, not `main`.

- [ ] **First integration through the CloudStack API** (`easy-cs-ai cloudstack plan|apply|status|destroy`: the VMs created through the ACS API, then the common loop and [`deliver`](docs/spec-deliver.md); [spec](docs/spec-cloudstack-api.md), `proposed`, **waiting for the developer's approval before any code**). It is the CloudStack part of [the shared library](docs/spec-integration-commands.md) (`vm_script/lib/integration-cloudstack.sh`), to write after it. Never tried on a CloudStack: the first real run (cloud-init datasource of the template, signature, `createTags`, reaching port 22) is [listed](docs/spec-cloudstack-api.md#to-verify-on-a-real-instance); a VM left untagged by a failed `createTags` is reported, not adopted (decided 2026-12-11).

## Apache CloudStack page in the UI (long term)

Specification only, nothing written ([spec: CloudStack page](docs/spec-cloudstack.md)). **Much later than the integration through the CloudStack API** (`easy-cs-ai cloudstack`, specified in [spec: CloudStack API](docs/spec-cloudstack-api.md), tracked above with `deliver` and `kvm`): the page comes after that integration has run on a real CloudStack. The format of version 2 it needs is implemented.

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
