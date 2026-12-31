# Status and roadmap

[← Back to docs](README.md)

**Status:** describes the branch `0.3.0` on 2026-12-30, and `CLI_VERSION` is `0.3.0`, the version in progress (`main` is `0.2.0`, the last delivered one). The [README](../README.md) describes the release; this page says what the development branch has. [TODO](../TODO/README.md) lists the gap between what is specified and what is implemented.

> **Early development.** Ollama, llmfit, nginx (self-signed certificate) and LibreChat install, run and uninstall on an Ubuntu 24.04 VM (see [tests](../tests/README.md#integration-tests-on-a-vm)), through the CLI (`status`, `install`, `uninstall`, `add`, `remove`, `apply`, `config new`, `config edit`, `script`) and the VM script generator. The vLLM script is written and unit-tested but has never run on a GPU, AnythingLLM is not integrated yet, a GPU and Let's Encrypt itself (the `provided` certificate ran on a VM, Let's Encrypt only against a test ACME server) are untested, and the `.deb`/`.rpm` packages are built and installed in clean Ubuntu 24.04 and Fedora containers (`tests/packaging`), and the GitHub release workflow has published the pre-releases `v0.1.0-rc1` to `v0.1.0-rc4` and the release `v0.2.0`.

## Components

### AI inference engines

Several AI inference engines are supported, in integration order (see [decision-integration-order](decision-integration-order.md)):

1. Ollama
2. vLLM

### Authentication

Some inference engines do not provide authentication nor HTTPS so a reverse proxy wraps them to provide HTTPS and an API key access.

- nginx

### AI model provisioning

- llmfit

### Chat interface websites

In integration order, see [decision-integration-order](decision-integration-order.md):

1. LibreChat
2. AnythingLLM

## Roadmap

Planned work, in dependency order:

| Layer           | Item                             | Status      |
| --------------- | -------------------------------- | ----------- |
| Install scripts | Ollama install script            | Written, unit-tested, run on an Ubuntu 24.04 VM (see [tests](../tests/integration/README.md)): install, re-run, reboot, uninstall |
| Install scripts | vLLM install script              | Written (Python environment, one `vllm@` instance per model, see [decision](decision-vllm-install.md)), unit-tested without a GPU; never run on a machine with a GPU, no lock file of the dependencies yet |
| Install scripts | llmfit install script            | Written, unit-tested, run on an Ubuntu 24.04 VM (see [tests](../tests/integration/README.md)) (CPU-only) |
| Install scripts | Reverse proxy (HTTPS + API key)  | nginx written and unit-tested (self-signed, provided or Let's Encrypt certificate); the self-signed and `provided` cases run on an Ubuntu 24.04 VM, and the Let's Encrypt case run there against Pebble, a test ACME server (see [tests](../tests/integration/README.md)); Let's Encrypt itself (staging or production, a real domain) not tested |
| Install scripts | LibreChat install script         | Written, unit-tested, run on an Ubuntu 24.04 VM (see [tests](../tests/integration/README.md)): Docker installed from its repository, install, re-run, reboot, uninstall (kept and purged data), real chat through Ollama; renamed `libre-chat` ([decision](decision-readable-names.md)), run under that name on VMs on 2026-12-30, the refusal on a machine installed by `v0.1.0-rc4` included |
| Package / CLI   | CLI dispatcher + tarball/deb/rpm | Dispatcher and tarball written and unit-tested; the refusal of wrong options ([spec](spec-cli-options.md)) run on a VM on 2026-12-30 (`lifecycle.sh` step 2b); `.deb`/`.rpm` built with nfpm and checked (contents, modes, dependencies, `ecsai` link, install and removal on `ubuntu:24.04` and `fedora:latest`, pre-release naming); release workflow run for the pre-releases `v0.1.0-rc1` to `v0.1.0-rc4` (the file-mode fix is in `v0.1.0-rc4`) |
| Package / CLI   | `status` command                 | Written, unit-tested; the `URL` column and `urls` of `--json` run on a VM on 2026-12-30 (`lifecycle.sh` steps 5d and 8, [spec](spec-status-url.md)) |
| Package / CLI   | `service` command (`start`, `stop`, `enable`, `disable`, `status` of the units) | Written, unit-tested with fake components and a fake `systemctl` ([spec](spec-service-commands.md)), run on a VM on 2026-12-30 (`lifecycle.sh` step 3b: a disabled LibreChat does not come back at boot); not run for the vLLM units (GPU) |
| Package / CLI   | `install` command                | Written, unit-tested |
| Package / CLI   | `add` / `remove` model commands  | Written, unit-tested with fake components; `remove` is step 5c of `lifecycle.sh`, run on a VM on 2026-12-11; `--dry-run`, `--engine`, `--chat-interface`, `remove --all` and `remove-endpoint` are step 5d, run on a VM on 2026-12-19 (the refusal of a model that does not fit is bats only) |
| Package / CLI   | `install --keep-options` and the warning of the options an install again resets | Written, unit-tested with fake components ([decision](decision-reinstall-options.md), [maintenance](maintenance.md#change-the-options-of-a-component)); step 4 of `lifecycle.sh` uses the flag, run on a VM on 2026-12-11 |
| Package / CLI   | `remove` warning when a link file names the model (moving a model is out of rc4) | Warning written, unit-tested with fake components, run on a VM with `--dry-run` on 2026-12-19 (`multi-vm.sh` step 7c: it names the endpoint of the web VM) |
| Package / CLI   | `apply` command                  | Written, unit-tested with fake components |
| Package / CLI   | Update of a package (`apply --upgrade`, `script --upgrade`, no downgrade by an old install script, `unchanged` / `reconfigured` / `upgraded` statuses) | Written, unit-tested with fake components ([spec-update](spec-update.md), [maintenance](maintenance.md#update-to-a-newer-package)); the `update` step of `lifecycle.sh` and `multi-vm.sh` was run on VMs on 2026-12-11 and again on 2026-12-18 on the `.deb` (what is kept, the old generation stopping, a run with no change, Ollama really moving from 0.35.1 to 0.40.24 with its model kept, a message written before the update read back after it) |
| Package / CLI   | `relink` and `export-link --refresh` (repoint a web VM to a replaced, re-keyed or renamed engine VM, with no new generation) | Written, unit-tested with fake components ([spec](spec-maintenance-commands.md#4-easy-cs-ai-relink), [maintenance](maintenance.md#link-again-after-a-change-of-the-engine-vm)); run on VMs on 2026-12-11 by the steps `rotate` and `replace` of `multi-vm.sh` (an engine VM replaced, a key rotated, the web VM answering again through LibreChat, a second `relink` that changes nothing); `relink --dry-run`, `relink --as` and the `--replaces` and `--dry-run` of `add-endpoint` were run on 2026-12-18 (steps `rotate`, `replace` and 7b of `multi-vm.sh`) |
| Package / CLI   | `config new`, `config edit` and `script` commands | Written (hand over to the generator) |
| Package / CLI   | `component proxy nginx show-certificate` and `rotate-key` | Written, unit-tested with fake components ([spec](spec-maintenance-commands.md), [maintenance](maintenance.md#rotate-the-api-key)); run once on Ubuntu (WSL) with the real nginx (401 of the old key, 200 of the new), then on the VMs of `multi-vm.sh` on 2026-12-11 (step `rotate`: the old key refused, the new one accepted, the certificate equal to the one of the link file); `rotate-key --api-key-file -` with a valid then an invalid key run on VMs on 2026-12-19 (`lifecycle.sh` step 5d, `multi-vm.sh` step 7c) |
| Package / CLI   | `component` and `exec` commands  | Written, unit-tested with fake components (`component` replaces the types as commands of the root) |
| VM post-install | Engine and web interfaces on several VMs | Written, unit-tested (one script per VM, the next steps, the certificate and the endpoint link); the [several-VM scenario](../tests/integration/README.md#the-scenario-of-several-vms-multi-vmsh) was run on 2026-12-11 on an engine VM and a web VM, the conversation through the chat route of LibreChat included |
| Package / CLI   | `deliver` command (the scripts of a generation run by SSH on VMs that exist, from a hosts document) | Written, unit-tested with a fake `ssh`, `scp`, `ssh-keyscan`, `ssh-keygen`, `systemd-run` and `systemctl` ([spec](spec-deliver.md)); `multi-vm.sh` run through it on two VMs on 2026-12-30 ([result](spec-deliver.md#first-run-on-vms-2026-12-30)); a lost connection and the re-attach of the [detached run](decision-deliver-detached-run.md) not run on a VM |
| VM post-install | Post-install script              | Written (emitted by the generator), unit-tested |
| VM post-install | Script generator (`config new`, `config edit`, `script`) | Written, unit-tested |
| VM post-install | Follow-up scripts (no `easy-cs-ai` command typed on a VM) | Written, unit-tested with fake components and run on VMs by `multi-vm.sh` ([spec-multi-vm](spec-multi-vm.md#follow-up-scripts)), on three VMs on 2026-12-04 and on two (an engine VM and a web VM) on 2026-12-11 and again on 2026-12-30 (226 checks, with `libre-chat` and the options after the command): `proxy nginx export-link`, `run-phase`, the folder per generation with the install script of each VM (phase 1) and the link script of each web VM (phase 2) |
| Integrations | The command `integration [<name>] [<verb>]` (dispatcher, list read from `vm_script/lib/integration-<name>.sh`) | Written and unit-tested with a fake integration; `kvm` is shipped |
| Integrations | Common library of `kvm` and `cloudstack` (`vm_script/lib/integration.sh`) | Written and unit-tested against a fake integration and a fake `easy-cs-ai` ([spec](spec-integration-commands.md)), with the size warning, `--timeout-s` and the next steps after an `apply` (hook `_size` of `cloudstack` still to write); `cloudstack` not written ([TODO](../TODO/integration-deliver-phases.md)) |
| Integrations | `integration kvm` (`vm_script/lib/integration-kvm.sh`) | Written and unit-tested with a fake `virsh`, `virt-install`, `qemu-img` and `xorriso` ([spec](spec-kvm.md)); run on a real hypervisor by `tests/integration/kvm.sh` (WSL2, Ubuntu 24.04, 2026-12-31: 43 checks passed, [result](spec-kvm.md#run-of-2026-12-31-on-wsl2)); not run: a reboot of the hypervisor, Debian, outside WSL2 |
| CloudStack (UI) | Topology page (define, create, monitor), **long term**, after the integration through the CloudStack API | Specified ([spec-cloudstack](spec-cloudstack.md)), not started; depends on the models of the format of version 2 (a model names its engine and its chat interface) and the editor of [several VMs](spec-multi-vm.md) (proposed) |
| CloudStack (UI) | Status document of the proxy (use of the models), for the page, long term | Generation written and unit-tested (`install_scripts/lib/status-document.sh`: components, models with their use counted from the access log, endpoints, certificate, system); publication by the proxy (access log format, timer, status path, monitoring key, origin) specified, not written |
