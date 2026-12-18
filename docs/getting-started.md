# Getting started

[← Back to docs](README.md)

**Status:** describes `main` on 2026-12-11. The [README](../README.md) has the short path of the latest release (`v0.1.0-rc3`); this page goes further. Two commands below, `config new` and `script`, are on `main` and **not in `v0.1.0-rc3`**, whose generator is `easy-cs-ai generate`: until the next release, install the package built from `main` to use them.

What works today (tested on a throw-away Ubuntu 24.04 VM, CPU only): installing an inference engine (Ollama), the HTTPS and API key reverse proxy (nginx, self-signed certificate), a chat interface (LibreChat) and a first model, then using them. vLLM (needs an NVIDIA GPU) is written but untested on one, and AnythingLLM is not integrated yet (see the [status](status.md)).

You need an Ubuntu 24.04 machine (a VM is ideal; Debian 12 or 13 is targeted too, but not run yet, see [supported distributions](supported-distributions.md)), root access, internet access, and about 10 GB of disk and 6 GB of RAM for the default model.

## 1. Install the CLI

From the [releases](https://github.com/Dimsi-BS/easy-cs-ai/releases) (a version marked *Pre-release* is a test version; check the exact version there):

```bash
VERSION=0.1.0-rc3
curl -fsSLO "https://github.com/Dimsi-BS/easy-cs-ai/releases/download/v$VERSION/easy-cs-ai_${VERSION}_all.deb"
curl -fsSLO "https://github.com/Dimsi-BS/easy-cs-ai/releases/download/v$VERSION/easy-cs-ai_${VERSION}_all.deb.sha256"
sha256sum -c "easy-cs-ai_${VERSION}_all.deb.sha256"
sudo apt install "./easy-cs-ai_${VERSION}_all.deb"
```

The `.rpm` and the `.tar.gz` are published next to it (see [decision-packaging](decision-packaging.md)); the scripts target Ubuntu/Debian. Installing the package only drops files: nothing is started.

The command is `easy-cs-ai`, and `ecsai` (**e**asy-**cs**-**ai**) is installed next to it as a short name: both run the same program, so `ecsai status` is `easy-cs-ai status`. The documentation uses the full name.

## 2. Install the default stack and a first model

llmfit, nginx, Ollama, LibreChat, then `llama3.2:3b` (about 2 GB to download):

```bash
sudo easy-cs-ai install --defaults
easy-cs-ai status
```

## 3. Use it

- Chat: open `https://<hostname>:8443` (the site is on port 8443 and the certificate is self-signed, so the browser warns once). **Registration is open: the first account becomes the administrator.** Close it afterwards by running the install of the chat interface again with registration off: `sudo easy-cs-ai install chat-interface librechat --keep-options --allow-registration false` (`install` can be run again at any time, and `--keep-options` keeps the other options you set).
- API: the models are served under `https://<hostname>/ollama-llama3.2-3b/v1` with the key of the proxy, which is created at install:

```bash
KEY="$(sudo easy-cs-ai component proxy nginx show-key)"
curl -k -H "Authorization: Bearer $KEY" "https://$(hostname)/ollama-llama3.2-3b/v1/models"
```

- Another model: `sudo easy-cs-ai add <model>` (llmfit checks that it fits the machine, then the model is served and offered in the chat). `sudo easy-cs-ai remove <model>` takes it away.

## 4. Remove everything

`sudo easy-cs-ai uninstall --all` (add `--purge` to delete the data too: models, databases, accounts).

## A fleet of VMs

`easy-cs-ai config new` asks a few questions and writes the [configuration file](spec-config.md), and `easy-cs-ai script <file>` turns it into a post-install script that installs the package and the chosen stack on a new VM. For a stack spread over several VMs (an engine VM and a web VM, say), [several-vms](several-vms.md) goes from `config new` to the install scripts and the link scripts, in the order the administrator does it. All commands are in [cli-commands](cli-commands.md).

## Let an AI agent drive it

An AI agent with a shell can drive all of this for you: `easy-cs-ai guide` tells it how, `easy-cs-ai catalog --json`, `host --json` and `config validate <file> --json` give it what it needs, and `--json` always means one JSON document on stdout for programs, the human output otherwise (see [the journey](spec-journey.md) and [renderings](spec-rendering.md)).
