# All-in-one local AI

Run AI models on your own server, chat with them in a web interface, and call them through an HTTPS API protected by a key. One install command with sensible defaults on a fresh Ubuntu machine, no cloud account, and your prompts stay on your own machine. The defaults are a starting point, not the end of the setup: a few steps stay yours (close the registration, trust or replace the certificate), see [Known limits](#known-limits).

**Latest release: [v0.2.0](https://github.com/Dimsi-BS/easy-cs-ai/releases/tag/v0.2.0)** ([release notes](docs/release-notes-0.2.0.md)). This page describes that release; the [docs](docs/README.md) follow the development branch, see the [status](docs/status.md).

## What you get

- **Models served locally** by [Ollama](https://ollama.com), picked to fit the machine by [llmfit](https://github.com/AlexsJones/llmfit).
- **A chat interface**: [LibreChat](https://www.librechat.ai), already wired to your models.
- **An HTTPS API with an API key** in front of the models, through [nginx](https://nginx.org) (self-signed certificate).
- **One command to install, one to remove**, with `status` (and the address of each component), `add` and `remove` for the models, and `service` to stop, start and disable the components in between.
- **Install scripts for your VMs**: a generator writes a post-install script to run on each new VM.
- **Made for AI agents too**: `easy-cs-ai guide` and `--json` outputs let an agent with a shell drive it.

## Getting started

You need an Ubuntu 24.04 machine (a VM is ideal), root access, internet access, and about 10 GB of disk and 6 GB of RAM for the default model.

```bash
VERSION=0.2.0
curl -fsSLO "https://github.com/Dimsi-BS/easy-cs-ai/releases/download/v$VERSION/easy-cs-ai_${VERSION}_all.deb"
curl -fsSLO "https://github.com/Dimsi-BS/easy-cs-ai/releases/download/v$VERSION/easy-cs-ai_${VERSION}_all.deb.sha256"
sha256sum -c "easy-cs-ai_${VERSION}_all.deb.sha256"
sudo apt install "./easy-cs-ai_${VERSION}_all.deb"

sudo easy-cs-ai install --defaults   # llmfit, nginx, Ollama, LibreChat, then qwen2.5:1.5b-instruct-q8_0 (about 1.6 GB)
easy-cs-ai status
```

Open `https://<hostname>:8443` (the certificate is self-signed, so the browser warns once). **Registration is open: the first account becomes the administrator.** Close it afterwards by running the install of the chat interface again with registration off:

```bash
sudo easy-cs-ai install chat-interface libre-chat --keep-options --allow-registration false
```

`install` can be run again at any time, and `--keep-options` keeps the other options you set.

The API is under `https://<hostname>/ollama-qwen2.5-1.5b-instruct-q8-0/v1`, with the key of the proxy:

```bash
KEY="$(sudo easy-cs-ai component proxy nginx show-key)"
curl -k -H "Authorization: Bearer $KEY" "https://$(hostname)/ollama-qwen2.5-1.5b-instruct-q8-0/v1/models"
```

`sudo easy-cs-ai add <model>` serves another model, `sudo easy-cs-ai remove <model>` takes it away, and `sudo easy-cs-ai uninstall --all` removes everything (add `--purge` to delete the data too). The `.rpm` and the `.tar.gz` are published next to the `.deb`, and `ecsai` is installed as a short name for `easy-cs-ai`.

More: [getting started in detail](docs/getting-started.md), [all the commands](docs/cli-commands.md), [maintenance](docs/maintenance.md).

## Several VMs

The usual case is one **engine VM** (the models, often with a GPU) and one **web VM** (the chat interface) that shows the models of the engine. Nothing is typed on the VMs but generated scripts. On your own machine, with the CLI installed:

```bash
easy-cs-ai config new                              # which VMs, which components, which model is shown where
mkdir -p scripts
easy-cs-ai script my-stack.json --output-in ./scripts  # one folder: an install script per VM, a link script for the web VM
```

Then run `easy-cs-ai-1-install-<engine-vm>.sh` and `easy-cs-ai-1-install-<web-vm>.sh` as root on each VM, copy the **link file** of the engine VM (`/var/lib/easy-cs-ai/link-<vm>.json`, it holds the API key) to the web VM, and run `sudo ./easy-cs-ai-2-link-<web-vm>.sh ./link-<engine-vm>.json` there. [Install on several VMs](docs/several-vms.md) gives each step, and [maintenance](docs/maintenance.md) what to type afterwards (add a model, rotate the key, update, replace the engine VM).

## Known limits

What this release does not do, or has not been run on. Nothing here is a surprise: the [status](docs/status.md) and the [supported distributions](docs/supported-distributions.md) say the same.

- **Platforms.** Ubuntu 24.04 on CPU only has been run. vLLM and any GPU are written, never run on one. AnythingLLM is not integrated.
- **Several VMs.** One engine VM linked from one web VM has been run; three VMs or more are not a target of this release. Moving a model to another engine VM has no command. Easy-cs-ai moves no file between VMs: you copy the link file with your own means, and it is a secret (mode `0600`).
- **Certificates.** The default certificate is self-signed (browsers warn, `curl` needs `-k`). `provided` ran on a VM, Let's Encrypt only against a test server, never against the real service.
- **Upgrade from `v0.1.0-rc4` or older.** `librechat` is now `libre-chat`, with no migration: uninstall the chat interface with the old package before upgrading, and its accounts and conversations are not carried over ([release notes](docs/release-notes-0.2.0.md#upgrade-from-v010-rc4-or-older)).
- **Accounts.** Registration in LibreChat stays open after the install: the first account becomes the administrator, so create it right away, then close the registration.
- **Maintenance.** Rotating the API key or changing the address of an engine VM does not repoint other VMs by itself: the chat interface of another VM stops answering until `relink`. A new port of Ollama is a warning, not a repoint. An update restarts the services it changes (no zero downtime) and has no global rollback. The page of [maintenance](docs/maintenance.md) says, task by task, what ran on a VM and what did not.
- **Tests.** The unit tests use fake components; the scenarios run on libvirt VMs and check a conversation through the chat route of LibreChat, not in a browser.

## Requirements

Ubuntu 24.04, systemd, `x86_64` or `aarch64`, root, internet. This release has run on Ubuntu 24.04, CPU only. A GPU and a real Let's Encrypt certificate are untested: see the [supported distributions](docs/supported-distributions.md) and the [status](docs/status.md).

## Architecture

Three layers, each usable on its own: [install scripts](install_scripts/README.md) (one per component), the [package and CLI](package/README.md) (`easy-cs-ai`), and the [VM post-install script generator](vm_script/README.md). The [architecture page](docs/architecture.md) draws them.

## Project layout

[install_scripts](install_scripts/README.md) · [package](package/README.md) · [vm_script](vm_script/README.md) · [search](search/README.md) · [docs](docs/README.md) · [tests](tests/README.md) · [.github/workflows](.github/workflows/README.md)

## Credits

This project only wraps existing open-source tools, each installed from its own source and kept under its own licence: [Ollama](https://ollama.com), [LibreChat](https://www.librechat.ai), [llmfit](https://github.com/AlexsJones/llmfit), [nginx](https://nginx.org), [FerretDB](https://www.ferretdb.com) on [PostgreSQL](https://www.postgresql.org), run by [Docker](https://www.docker.com). The CLI uses [jq](https://jqlang.org); it is packaged with [nfpm](https://nfpm.goreleaser.com) and tested with [bats](https://github.com/bats-core/bats-core) and [ShellCheck](https://www.shellcheck.net).
