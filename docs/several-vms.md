# Install on several VMs

[← Back to the README](../README.md)

This page takes an administrator from nothing to a stack spread over several VMs, in the order they do it: describe the VMs, generate the scripts, run the install scripts, run the link scripts. The usual case is one **engine VM** (often with a GPU) and one **web VM** that shows its models in a chat interface. Nothing is typed on a VM but the scripts: the commands of the CLI stay available (see [CLI commands](cli-commands.md)), the scripts are made of them.

What was run: a scenario of one engine VM and one web VM, a conversation through LibreChat included, on three libvirt VMs with Ubuntu 24.04, CPU only ([tests](../tests/integration/README.md#the-scenario-of-several-vms-multi-vmsh)). Other distributions and GPUs are not run, see [supported distributions](../README.md#supported-distributions).

## 1. Describe the VMs: `config new`

Install the CLI on **your own machine** (step 1 of [Getting started](../README.md#getting-started)), then:

```bash
easy-cs-ai config new
```

The session asks, for each VM, its **role** (`engine`, `web`, or `custom`) and its **name**, then the components and options, and for an engine the models (checked and sized with llmfit when it is installed). After each VM it asks whether there is another. It ends on the question of **which chat interface shows which model**: that is the link between two VMs. It writes a [configuration file](spec-config.md) and nothing else: no VM is touched. Validate or change it later with `easy-cs-ai config validate <file>` and `easy-cs-ai config edit <file>`.

## 2. Generate the scripts: `script`

```bash
easy-cs-ai script my-stack.json --output ./scripts
```

It never prompts. It writes **one new folder** `easy-cs-ai-<date-time>` in `./scripts` (all or nothing, an older folder is never touched) and prints the scripts and the steps left to do. For the engine VM `gpu` and the web VM `web`:

```text
easy-cs-ai-20261204-103000/
  easy-cs-ai-1-install-gpu.sh     phase 1, VM gpu
  easy-cs-ai-1-install-web.sh     phase 1, VM web
  easy-cs-ai-2-link-web.sh        phase 2, VM web
```

The steps are printed with the name of each script, and only name what exists: a link script exists only for a VM that shows a model of another VM. `easy-cs-ai script my-stack.json --json` gives the same steps as objects (`next_steps`) for a program, with the files in `scripts`. A script is bound to its folder: scripts of different folders do not mix.

## 3. Run the install scripts (phase 1)

Copy the install script of each VM to it (or give it to the cloud as user-data) and run it as root:

```bash
sudo ./easy-cs-ai-1-install-gpu.sh
```

The VMs are independent at this phase: any order, in parallel. Each script installs the package, then the slice of its VM. The install script of an engine VM whose models are shown elsewhere ends by writing its **link file**, `/var/lib/easy-cs-ai/link-<vm>.json`; **the file exists only once that VM is installed**.

## 4. Link the VMs (phase 2)

Once phase 1 has finished on the engine VM and on the web VM:

1. **Let the web VM reach the engine VM** on the HTTPS port of its proxy (443 unless the configuration says otherwise): firewall, security group.
2. **Copy the link file** of the engine VM to the web VM (`scp`, the console of the cloud, a shared volume). It holds the API key of the proxy and must be of mode `0600`: move it without reading it.
3. **Run the link script** on the web VM, as root, with the link file of each engine VM it shows models from:

```bash
sudo ./easy-cs-ai-2-link-web.sh ./link-gpu.json
```

It checks that the link file is of the same folder, picks the address of the engine VM (the name the certificate covers and that answers; `--host gpu=<name-or-address>` forces one the certificate covers), and adds the models to the chat interface. Once everything is linked it removes the copy of the link file (`--keep-link-files` keeps it; a failed run keeps it, so the script can be run again). The copy on the engine VM stays. Until the script has run, the model list of the chat interface stays empty. The link file belongs to one folder: after a new `script`, run the install script of the engine VM again so that its link file follows.

## Move a model to another engine VM

Moving a model is a **change of the configuration**, never a command typed on the VMs: edit the file (`easy-cs-ai config edit`, `m <vm>` moves a model, `l` shows it in a chat interface), generate a new folder with `script`, then run, in this order so that the chat is never without the model:

1. the install script of the **new** engine VM (it adds the model and writes its link file);
2. on the web VM, copy that link file and run the link script of the new folder **with `--prune`**: it creates the endpoint of the new engine VM and removes the endpoint **a link script created** for the old one (an endpoint added by hand is never touched);
3. on the **old** engine VM, `easy-cs-ai remove <model>` (it prints a warning if its link file still names the model for another VM), then its install script of the new folder so that its link file follows.

The full table, with the state after each step, is in [maintenance](maintenance.md#move-a-model-to-another-engine-vm). This sequence has not been run on VMs yet.

## When a script fails

A script that fails prints what to do. In short:

- What failed is in the messages it printed (run as cloud-init user-data, they are in `/var/log/cloud-init-output.log`) and the actions that changed the VM are in the journal: `journalctl -t easy-cs-ai`.
- Fix the cause, then **run the same script again** as root. The scripts are idempotent: what is done is kept, only what is missing is done, and nothing has to be removed first. A link script is run again with its link files.

## And then

Use the stack and look after it: see the [README](../README.md#getting-started) for the chat and the API, and [`status`](cli-commands.md) on each VM. Updating and maintaining a running stack is not covered by a page yet ([rc4](rc4.md)).
