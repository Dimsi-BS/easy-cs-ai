# All-in-one zero-conf local AI

This project is a toolbox that wraps the best open-source AI tools available out there.

> **Status: early development.** Ollama, llmfit, nginx (self-signed certificate) and LibreChat install, run and uninstall on an Ubuntu 24.04 VM (see [tests](tests/README.md#integration-tests-on-a-vm)), through the CLI (`status`, `install`, `uninstall`, `add`, `remove`, `apply`, `config new`, `config edit`, `script`) and the VM script generator. The vLLM script is written and unit-tested but has never run on a GPU, AnythingLLM is not integrated yet, Debian 12 and 13 are targeted and unit-tested but have not been run on a machine (see [supported distributions](#supported-distributions)), a GPU and Let's Encrypt itself (the `provided` certificate ran on a VM, Let's Encrypt only against a test ACME server) are untested, and the `.deb`/`.rpm` packages are built and installed in clean Ubuntu 24.04 and Fedora containers (`tests/packaging`), and the GitHub release workflow has published the pre-releases `v0.1.0-rc1` to `v0.1.0-rc3`. See [Roadmap](#roadmap) for what's built vs. planned.

Built on [Ollama](https://ollama.com), [LibreChat](https://www.librechat.ai), [llmfit](https://github.com/AlexsJones/llmfit) and [nginx](https://nginx.org), with [FerretDB](https://www.ferretdb.com) on [PostgreSQL](https://www.postgresql.org) for LibreChat's data, run by [Docker](https://www.docker.com). [jq](https://jqlang.org) is a dependency of the CLI; it is packaged with [nfpm](https://nfpm.goreleaser.com) and tested with [bats](https://github.com/bats-core/bats-core) and [ShellCheck](https://www.shellcheck.net). This project only wraps existing open-source tools, each installed from its own source and kept under its own licence; more are credited here as they are integrated.

## Features

Install AI models locally and access them through a web API with an API key.

Chat with your local AI models through a web interface.

Generate customized install scripts for your local server or your VMs (Virtual Machines).

## Getting started

What works today (tested on a throw-away Ubuntu 24.04 VM, CPU only): installing an inference engine (Ollama), the HTTPS and API key reverse proxy (nginx, self-signed certificate), a chat interface (LibreChat) and a first model, then using them. vLLM (needs an NVIDIA GPU) is written but untested on one, and AnythingLLM is not integrated yet.

You need an Ubuntu 24.04 machine (a VM is ideal; Debian 12 or 13 is targeted too, but not run yet, see [supported distributions](#supported-distributions)), root access, internet access, and about 10 GB of disk and 6 GB of RAM for the default model.

**1. Install the CLI** from the [releases](https://github.com/Dimsi-BS/easy-cs-ai/releases) (a version marked *Pre-release* is a test version; check the exact version there):

```bash
VERSION=0.1.0-rc3
curl -fsSLO "https://github.com/Dimsi-BS/easy-cs-ai/releases/download/v$VERSION/easy-cs-ai_${VERSION}_all.deb"
curl -fsSLO "https://github.com/Dimsi-BS/easy-cs-ai/releases/download/v$VERSION/easy-cs-ai_${VERSION}_all.deb.sha256"
sha256sum -c "easy-cs-ai_${VERSION}_all.deb.sha256"
sudo apt install "./easy-cs-ai_${VERSION}_all.deb"
```

The `.rpm` and the `.tar.gz` are published next to it (see [docs/decision-packaging](docs/decision-packaging.md)); the scripts target Ubuntu/Debian. Installing the package only drops files: nothing is started.

The command is `easy-cs-ai`, and `ecsai` (**e**asy-**cs**-**ai**) is installed next to it as a short name: both run the same program, so `ecsai status` is `easy-cs-ai status`. The documentation uses the full name.

**2. Install the default stack and a first model** (llmfit, nginx, Ollama, LibreChat, then `llama3.2:3b`, about 2 GB to download):

```bash
sudo easy-cs-ai install --defaults
easy-cs-ai status
```

**3. Use it**

- Chat: open `https://<hostname>:8443` (the site is on port 8443 and the certificate is self-signed, so the browser warns once). **Registration is open: the first account becomes the administrator.** Close it afterwards with `sudo easy-cs-ai install chat-interface librechat --allow-registration false`.
- API: the models are served under `https://<hostname>/ollama-llama3.2-3b/v1` with the key of the proxy, which is created at install:

```bash
KEY="$(sudo easy-cs-ai component proxy nginx show-key)"
curl -k -H "Authorization: Bearer $KEY" "https://$(hostname)/ollama-llama3.2-3b/v1/models"
```

- Another model: `sudo easy-cs-ai add <model>` (llmfit checks that it fits the machine, then the model is served and offered in the chat). `sudo easy-cs-ai remove <model>` takes it away.

**4. Remove everything**: `sudo easy-cs-ai uninstall --all` (add `--purge` to delete the data too: models, databases, accounts).

For a fleet of VMs, `easy-cs-ai config new` asks a few questions and writes the [configuration file](docs/spec-config.md), and `easy-cs-ai script <file>` turns it into a post-install script that installs the package and the chosen stack on a new VM. For a stack spread over several VMs (an engine VM and a web VM, say), [docs/several-vms](docs/several-vms.md) goes from `config new` to the install scripts and the link scripts, in the order the administrator does it. All commands are in [docs/cli-commands](docs/cli-commands.md).

An AI agent with a shell can drive all of this for you: `easy-cs-ai guide` tells it how, `easy-cs-ai catalog --json`, `host --json` and `config validate <file> --json` give it what it needs, and `--json` always means one JSON document on stdout for programs, the human output otherwise (see [the journey](docs/spec-journey.md) and [renderings](docs/spec-rendering.md)).

## Requirements

Targeting Ubuntu/Debian (see [supported distributions](#supported-distributions)), primarily for provisioning fleets of VMs sized with just the necessary resources. Other Linux distributions (`.rpm`, or the tarball with `bash` and `curl`) may work but are not a design target yet. Scripts are written in bash, see [docs/decision-scripting-language](docs/decision-scripting-language.md). Other design choices are listed in [docs](docs/README.md).

### Supported distributions

| Distribution | Unit tests (bats, `EASY_CS_AI_ROOT` mode) | Run on a real VM |
| --- | --- | --- |
| Ubuntu 24.04 | yes | **yes**: the whole life of the default stack, CPU only |
| Debian 12 (bookworm) | yes: detection, Docker's `debian` repository and codename | **no**: scenario written ([tests/integration/debian.sh](tests/integration/debian.sh)), never run |
| Debian 13 (trixie) | yes, as Debian 12 | **no**: same scenario, never run |
| Other releases (Ubuntu 22.04, Debian 11, testing/unstable) and derivatives (Mint, Raspberry Pi OS…) | detection only | no: the script logs a warning and goes on; Docker's repository needs a release codename, so testing and unstable are refused |

Required on any of them: systemd as init, `x86_64` or `aarch64`, root, internet. "Targeted" means the scripts have nothing specific to Ubuntu left (Docker's repository, the codename and the signing key follow `/etc/os-release`; packages have the same names), not that a Debian has been seen working. One difference to know about: Debian 12 ships `jq` 1.6 where Ubuntu 24.04 has 1.7; the scripts use no 1.7-only construct that was found by reading them, but they have not been run against 1.6. Other distributions (the `.rpm`, the tarball) are not supported by the install scripts. The vLLM script needs a Python that its wheel supports (3.9 to 3.12): Debian 13 ships 3.13, which it refuses (see [decision](docs/decision-vllm-install.md#implementation-notes)).

## Architecture

Three layers, each wrapping the previous one and usable on its own:

1. **[Install scripts](install_scripts/README.md)**: one script per component, to install and configure it in one go, with no CLI needed (a single server).
2. **[Package / CLI](package/README.md)**: the `easy-cs-ai` command (tarball, `.deb`, `.rpm`) that chains the scripts, mirrors each component's commands and applies a [configuration file](docs/spec-config.md).
3. **[VM post-install script](vm_script/README.md)**: a generator that writes one small script per VM from that configuration (a fleet of VMs, a stack spread over several of them).

**Principle: installing needs no `easy-cs-ai` command typed on a VM.** A person runs a script the generator wrote, or nothing when the cloud runs it as user-data.

On top, specified and not implemented: commands that create the VMs and deliver the scripts (`kvm`, `cloudstack`, `deliver`) and a page in the Apache CloudStack UI. The diagrams, the machine and the VMs it draws, the files passed between the parts and the details of each layer (the commands, the generated scripts, CloudStack) are in **[docs/architecture](docs/architecture.md)**.

## Project Layout

- [install_scripts](install_scripts/README.md) — Layer 1: install-and-configure scripts
- [package](package/README.md) — Layer 2: package and CLI
- [vm_script](vm_script/README.md) — Layer 3: VM post-install script generator
- [search](search/README.md) — findings on candidate components and tools
- [docs](docs/README.md) — design decisions and write-ups
- [tests](tests/README.md) — tests validating scripts, package and VM provisioning
- [.github/workflows](.github/workflows/README.md) — CI workflows

## Components

### AI Inference Engines

Several AI inference engines are supported, in integration order (see [docs/decision-integration-order](docs/decision-integration-order.md)):

1. Ollama
2. vLLM

### Authentication

Some inference engines do not provide authentication nor HTTPS so a reverse proxy wraps them to provide HTTPS and an API Key access.

- nginx

### AI Model Provisioning

- llmfit

### Chat Interface Websites

In integration order, see [docs/decision-integration-order](docs/decision-integration-order.md):

1. LibreChat
2. AnythingLLM

## Roadmap

Planned work, in dependency order:

| Layer           | Item                             | Status      |
| --------------- | -------------------------------- | ----------- |
| Install scripts | Ollama install script            | Written, unit-tested, run on an Ubuntu 24.04 VM (see [tests](tests/integration/README.md)): install, re-run, reboot, uninstall |
| Install scripts | vLLM install script              | Written (Python environment, one `vllm@` instance per model, see [decision](docs/decision-vllm-install.md)), unit-tested without a GPU; never run on a machine with a GPU, no lock file of the dependencies yet |
| Install scripts | llmfit install script            | Written, unit-tested, run on an Ubuntu 24.04 VM (see [tests](tests/integration/README.md)) (CPU-only) |
| Install scripts | Reverse proxy (HTTPS + API key)  | nginx written and unit-tested (self-signed, provided or Let's Encrypt certificate); the self-signed and `provided` cases run on an Ubuntu 24.04 VM, and the Let's Encrypt case run there against Pebble, a test ACME server (see [tests](tests/integration/README.md)); Let's Encrypt itself (staging or production, a real domain) not tested |
| Install scripts | LibreChat install script         | Written, unit-tested, run on an Ubuntu 24.04 VM (see [tests](tests/integration/README.md)): Docker installed from its repository, install, re-run, reboot, uninstall (kept and purged data), real chat through Ollama |
| Package / CLI   | CLI dispatcher + tarball/deb/rpm | Dispatcher and tarball written and unit-tested; `.deb`/`.rpm` built with nfpm and checked (contents, modes, dependencies, `ecsai` link, install and removal on `ubuntu:24.04` and `fedora:latest`, pre-release naming); release workflow run for the pre-releases `v0.1.0-rc1` to `v0.1.0-rc3` (the packages checked here include the file-mode fix, not yet released) |
| Package / CLI   | `status` command                 | Written, unit-tested |
| Package / CLI   | `install` command                | Written, unit-tested |
| Package / CLI   | `add` / `remove` model commands  | Written, unit-tested with fake components; `remove` is step 5c of `lifecycle.sh`, written, **not run on a VM** |
| Package / CLI   | `install --keep-options` and the warning of the options an install again resets | Written, unit-tested with fake components ([decision](docs/decision-reinstall-options.md), [maintenance](docs/maintenance.md#change-the-options-of-a-component)); step 4 of `lifecycle.sh` uses the flag, written, **not run on a VM** |
| Package / CLI   | `remove` warning when a link file names the model (moving a model is out of rc4) | Warning written, unit-tested with fake components, not run on VMs |
| Package / CLI   | `apply` command                  | Written, unit-tested with fake components |
| Package / CLI   | Update of a package (`apply --upgrade`, `script --upgrade`, no downgrade by an old install script, `unchanged` / `reconfigured` / `upgraded` statuses) | Written, unit-tested with fake components ([docs/spec-update](docs/spec-update.md), [maintenance](docs/maintenance.md#update-to-a-newer-package)); the `update` step of `lifecycle.sh` and `multi-vm.sh` is written and **not run on a VM** |
| Package / CLI   | `relink` and `export-link --refresh` (repoint a web VM to a replaced, re-keyed or renamed engine VM, with no new generation) | Written, unit-tested with fake components ([docs/spec-maintenance-commands](docs/spec-maintenance-commands.md#4-easy-cs-ai-relink), [maintenance](docs/maintenance.md#link-again-after-a-change-of-the-engine-vm)); **not run on a VM** |
| Package / CLI   | `config new`, `config edit` and `script` commands | Written (hand over to the generator) |
| Package / CLI   | `component proxy nginx show-certificate` and `rotate-key` | Written, unit-tested with fake components ([spec](docs/spec-maintenance-commands.md), [maintenance](docs/maintenance.md#rotate-the-api-key)); run once on Ubuntu (WSL) with the real nginx (401 of the old key, 200 of the new); **not run on a VM** of the scenario |
| Package / CLI   | `component` and `exec` commands  | Written, unit-tested with fake components (`component` replaces the types as commands of the root) |
| VM post-install | Engine and web interfaces on several VMs | Written, unit-tested (one script per VM, the next steps, the certificate and the endpoint link); the [several-VM scenario](tests/integration/README.md#the-scenario-of-several-vms-multi-vmsh) is written, its conversation through the chat route of LibreChat **not run on a VM** |
| VM post-install | Post-install script              | Written (emitted by the generator), unit-tested |
| VM post-install | Script generator (`config new`, `config edit`, `script`) | Written, unit-tested |
| VM post-install | Follow-up scripts (no `easy-cs-ai` command typed on a VM) | Written, unit-tested with fake components and run on three VMs by `multi-vm.sh` ([docs/spec-multi-vm](docs/spec-multi-vm.md#follow-up-scripts)): `proxy nginx export-link`, `run-phase`, the folder per generation with the install script of each VM (phase 1) and the link script of each web VM (phase 2). Not run on VMs yet; the other scenarios were not run again |
| CloudStack      | Topology page (define, create, monitor) | Specified ([docs/spec-cloudstack](docs/spec-cloudstack.md)), not started; depends on the models of the format of version 2 (a model names its engine and its chat interface) and the editor of [several VMs](docs/spec-multi-vm.md) (proposed) |
| CloudStack      | Status document of the proxy (use of the models) | Generation written and unit-tested (`install_scripts/lib/status-document.sh`: components, models with their use counted from the access log, endpoints, certificate, system); publication by the proxy (access log format, timer, status path, monitoring key, origin) specified, not written |
