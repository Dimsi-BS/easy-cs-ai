# All-in-one zero-conf local AI

Run AI models on your own server, chat with them in a web interface, and call them through an HTTPS API protected by a key. Two commands on a fresh Ubuntu machine, no cloud account, and your prompts stay on your own machine.

**Latest release: [v0.1.0-rc3](https://github.com/Dimsi-BS/easy-cs-ai/releases/tag/v0.1.0-rc3)** (a pre-release). This page describes that release; the [docs](docs/README.md) follow the development branch, see the [status](docs/status.md).

## What you get

- **Models served locally** by [Ollama](https://ollama.com), picked to fit the machine by [llmfit](https://github.com/AlexsJones/llmfit).
- **A chat interface**: [LibreChat](https://www.librechat.ai), already wired to your models.
- **An HTTPS API with an API key** in front of the models, through [nginx](https://nginx.org) (self-signed certificate).
- **One command to install, one to remove**, with `status`, `add` and `remove` for the models in between.
- **Install scripts for your VMs**: a generator writes a post-install script to run on each new VM.
- **Made for AI agents too**: `easy-cs-ai guide` and `--json` outputs let an agent with a shell drive it.

## Getting started

You need an Ubuntu 24.04 machine (a VM is ideal), root access, internet access, and about 10 GB of disk and 6 GB of RAM for the default model.

```bash
VERSION=0.1.0-rc3
curl -fsSLO "https://github.com/Dimsi-BS/easy-cs-ai/releases/download/v$VERSION/easy-cs-ai_${VERSION}_all.deb"
curl -fsSLO "https://github.com/Dimsi-BS/easy-cs-ai/releases/download/v$VERSION/easy-cs-ai_${VERSION}_all.deb.sha256"
sha256sum -c "easy-cs-ai_${VERSION}_all.deb.sha256"
sudo apt install "./easy-cs-ai_${VERSION}_all.deb"

sudo easy-cs-ai install --defaults   # llmfit, nginx, Ollama, LibreChat, then llama3.2:3b (about 2 GB)
easy-cs-ai status
```

Open `https://<hostname>:8443` (the certificate is self-signed, so the browser warns once). **Registration is open: the first account becomes the administrator.** Close it afterwards with `sudo easy-cs-ai install chat-interface librechat --allow-registration false`.

The API is under `https://<hostname>/ollama-llama3.2-3b/v1`, with the key of the proxy:

```bash
KEY="$(sudo easy-cs-ai component proxy nginx show-key)"
curl -k -H "Authorization: Bearer $KEY" "https://$(hostname)/ollama-llama3.2-3b/v1/models"
```

`sudo easy-cs-ai add <model>` serves another model, `sudo easy-cs-ai remove <model>` takes it away, and `sudo easy-cs-ai uninstall --all` removes everything (add `--purge` to delete the data too). The `.rpm` and the `.tar.gz` are published next to the `.deb`, and `ecsai` is installed as a short name for `easy-cs-ai`.

More: [getting started in detail](docs/getting-started.md), [all the commands](docs/cli-commands.md), [maintenance](docs/maintenance.md).

## Requirements

Ubuntu 24.04, systemd, `x86_64` or `aarch64`, root, internet. This release has run on Ubuntu 24.04, CPU only. Debian 12 and 13 are targeted but not run, and a GPU and a real Let's Encrypt certificate are untested: see the [supported distributions](docs/supported-distributions.md) and the [status](docs/status.md).

## Architecture

Three layers, each usable on its own: [install scripts](install_scripts/README.md) (one per component), the [package and CLI](package/README.md) (`easy-cs-ai`), and the [VM post-install script generator](vm_script/README.md). The [architecture page](docs/architecture.md) draws them.

## Project layout

[install_scripts](install_scripts/README.md) · [package](package/README.md) · [vm_script](vm_script/README.md) · [search](search/README.md) · [docs](docs/README.md) · [tests](tests/README.md) · [.github/workflows](.github/workflows/README.md)

## Credits

This project only wraps existing open-source tools, each installed from its own source and kept under its own licence: [Ollama](https://ollama.com), [LibreChat](https://www.librechat.ai), [llmfit](https://github.com/AlexsJones/llmfit), [nginx](https://nginx.org), [FerretDB](https://www.ferretdb.com) on [PostgreSQL](https://www.postgresql.org), run by [Docker](https://www.docker.com). The CLI uses [jq](https://jqlang.org); it is packaged with [nfpm](https://nfpm.goreleaser.com) and tested with [bats](https://github.com/bats-core/bats-core) and [ShellCheck](https://www.shellcheck.net).
