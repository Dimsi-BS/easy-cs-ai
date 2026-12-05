# Maintenance by hand

[← Back to docs](README.md)

**Status:** proposed, part of [release candidate 4](rc4.md#4-update-and-maintenance-by-hand). Every task below is a command typed **as root on the VM it concerns**, after the first install by scripts. Nothing is generated again.

**Read this first.**

- **Run on a VM:** none of the commands of this page has been run on a VM yet. rc4 is tagged only when each one has been ([exit criteria](rc4.md#exit-criteria)), and the page will then say so. Until then the column *Test* of each task says what covers it today.
- **Test.** *bats* is a unit test with fake components (`tests/unit`), *scenario* is a step of `tests/integration` (written, see [the tests](../tests/integration/README.md)). **Not tested** means that no test covers the command: it is documented, and is removed from this page or tested before the tag.
- **What is not here.** A task that needs a behaviour that does not exist yet is described by what the commands do today and points to its line in [TODO.md](../TODO.md#maintenance-by-hand-gaps). Nothing on this page is a procedure made of files edited by hand.

Two things to know before any task:

- **Installing again is the way to change an option, and an option you do not repeat goes back to its default** (whether it should is [proposed for decision](decision-reinstall-options.md)) (a component installed with `--port 4000`, then installed again with `--allow-registration false` alone, listens on its default port again). Repeat every option you want to keep. What is kept by an install again: the models, the endpoints, the sites and the secrets (API key, database password).
- **The commands are the same on every VM**; which ones make sense depends on what the VM holds (`status` lists it).

## See what runs

```powershell
easy-cs-ai status
easy-cs-ai status --json
easy-cs-ai component engine ollama list-models
easy-cs-ai component proxy nginx list-upstreams
easy-cs-ai component chat-interface librechat list-endpoints
```

- **State left:** none, these commands only read. `status` exits 0 when every component is healthy, 6 when one is installed and not healthy, 1 when a state file is unreadable; a failed install left behind is a `WARN` line that names the `uninstall` command to clean it.
- `list-models` gives the models of the engine, `list-upstreams` the models the proxy fronts with the URL a client of another VM uses, `list-endpoints` the models the chat interface shows (the ones created by a link script are marked `link-script`). None prints a secret.
- **Test:** `status`: bats (`cli.bats`), scenario (`lifecycle.sh`). `list-models`, `list-upstreams`, `list-endpoints`: bats (`ollama.bats`, `nginx.bats`, `librechat.bats`).

## Add a model

```powershell
easy-cs-ai add llama3.2:3b
easy-cs-ai add llama3.2:3b --engine ollama --chat-interface librechat
```

- **State left:** the model is downloaded by the engine, fronted by the proxy when the engine is not protected, shown in the chat interface **of the same VM** (an endpoint, with no API key since both are on the VM), and recorded in the state of the engine. Run again, it exits 0 with `already added`. A model that does not fit the VM is refused (exit 4) unless `--force`. A step that fails undoes the steps of this run, and the exit code is the step's.
- `--dry-run` prints the plan and changes nothing.
- **A model of an engine VM shown by the chat interface of another VM** is not made by `add`: see [the link between VMs](#link-and-unlink-a-chat-interface).
- **Test:** bats (`cli_models.bats`), scenario (`lifecycle.sh`, step 8, the default model).

## Remove a model

```powershell
easy-cs-ai remove llama3.2:3b
easy-cs-ai remove --all
```

- **State left:** the model is unlinked from the chat interface and the proxy **of this VM**, then deleted from the engine with its files. The proxy, the chat interface and the engine stay. There is no rollback (the model would have to be downloaded again): a failure stops at its step and running `remove` again resumes.
- An endpoint of **another VM** that shows this model is not reachable from here and stays: see [the link between VMs](#link-and-unlink-a-chat-interface).
- **Test:** bats (`cli_models.bats`).

## Change the options of a component

Install the component again with **all** the options you want, not only the one that changes:

```powershell
easy-cs-ai install engine ollama --port 11500 --bind 0.0.0.0
easy-cs-ai install proxy nginx --server-name ai.example.org
```

- **State left:** the configuration and the unit are rendered again, the service restarts when something changed, and the state records the new options. The models, the endpoints and the secrets are kept; a run with nothing changed changes nothing. The options of each component are the ones of `easy-cs-ai component <type> <name> --help`.
- A new `--server-name` makes the proxy issue a certificate again: the VMs that link to it must link again (see below).
- **Test:** bats (`ollama.bats`, `librechat.bats`, `nginx.bats`: a new option is applied, the others go back to their default, the models and endpoints are kept), scenario (`lifecycle.sh`, step 4, for LibreChat). **Not tested:** the restart of the services on a VM after a change of the port or the bind of Ollama.

## Rotate the API key

The API key is the one of the proxy (`proxy nginx`) of an engine VM. One command changes it and nothing else (not the port, the server name, the certificate, the upstreams):

```powershell
easy-cs-ai component proxy nginx rotate-key
easy-cs-ai component proxy nginx rotate-key --api-key-file /root/new.key
easy-cs-ai component proxy nginx show-key
```

- **State left:** a new key, generated (or the one of `--api-key-file`: a file of mode 0600 or stricter, or `-` for the standard input, 16 to 128 characters among `A-Z a-z 0-9 . _ ~ -`), is the only one the proxy accepts. It is stored at `/etc/easy-cs-ai/secrets/nginx.api-key` (0600) and in the key map of nginx (0600), and nginx **reloads** (the connections in progress finish): **a request with the old key gets a 401 from then on.** When the VM has a link file (`/var/lib/easy-cs-ai/link-<vm>.json`), its `api_key` and `written` are rewritten (atomic, 0600, the rest kept, the generation too), because a link file that holds the old key would give a web VM a key that gets a 401. With no link file, none is written. The key is never printed; `show-key` is the only command that prints a secret.
- **The same key again** (`--api-key-file` with the key already installed): `the key is already this one`, exit 0, nothing rewritten or reloaded. Without `--api-key-file` every run is a new key.
- **A failure** before the end puts the old files back and reloads nginx again (the old key stays the key, exit 6); if that rollback fails too, exit 7, and running `rotate-key` again converges. The link file is rewritten last, so a failed rotation leaves it untouched. `--dry-run` says what it would do and changes nothing.
- **What it does not do:** a chat interface on another VM keeps the **old** key in its endpoint, so its models stop answering until the link is made again with the new file: copy the link file to that VM and run the link script there. **Proposed** ([spec: maintenance commands](spec-maintenance-commands.md#4-easy-cs-ai-relink), not implemented): `relink` does it with no bundle; this section says so when it exists. On the VM of the engine itself nothing needs the key (the chat interface reaches the engine on the loopback). There is no period where both keys work (accepted: the outage is the time of the copy, rotate when it is acceptable).
- **Test:** bats (`nginx.bats`: a generated and a given key, from a file and from the standard input, the same key unchanged, an invalid key, the other options untouched, the link file rewritten, a failed reload and a failed rollback, `--dry-run`, the output holds neither key). Run once on Ubuntu 24.04 (WSL) with the real nginx: the old key got a 401, the new one a 200. **Not tested:** a real VM of the scenario, and the web VM answering again after the link is made again (step `rotate` of `multi-vm.sh`, to write).

## Link and unlink a chat interface

**Of the same VM.** `add` links a model, `remove` unlinks it (the two tasks above). Nothing else to type.

**To a model of another VM** (the web VM shows a model of the engine VM). The first link is made by the link script, with the link file of the engine VM ([several VMs](spec-multi-vm.md#the-link-script)). By hand, on the web VM, with the key and the certificate of the engine VM in two files (mode 0600 for the key):

```powershell
easy-cs-ai component chat-interface librechat add-endpoint engine1-llama3.2-3b https://engine1.example.org/ollama-llama3.2-3b/v1 --model llama3.2:3b --api-key-file /root/engine1.key --ca-file /root/engine1.crt
easy-cs-ai component chat-interface librechat remove-endpoint engine1-llama3.2-3b
```

- **State left:** `add-endpoint` declares the endpoint (a name, a URL, the model), keeps the key as a secret of its own (`/etc/easy-cs-ai/secrets/`, 0600) and the certificate in the certificate bundle of LibreChat, and recreates only the API container of LibreChat. Run again with the same arguments it changes nothing; with another URL it updates the endpoint. `remove-endpoint` removes the entry, its key, its certificate and its share of the bundle, and is idempotent. Without `--model`, LibreChat asks the engine for its list of models when it starts (a known behaviour, the scripts always give `--model`).
- `list-endpoints` shows the endpoints. `run-phase link … --prune` (what the link script calls) removes the endpoints a link script created and that the bundle no longer lists, never those added by hand.
- **Test:** bats (`librechat.bats`: add, update, idempotence, validation, removal, the key and the certificate; `cli_phase.bats`: the link script, `--prune`), scenario (`multi-vm.sh`: the link script on one web VM, `add-endpoint` by hand on the other).
- **What the commands do not give you**, written as gaps in [TODO.md](../TODO.md#maintenance-by-hand-gaps): the key and the certificate to put in the two files above come from the engine VM (`show-key`, `show-certificate`), and [`show-certificate`](spec-maintenance-commands.md#1-component-proxy-nginx-show-certificate) prints the certificate (`--names` the names it covers; bats: `nginx.bats`; not run on a VM). **Proposed**, not implemented: [`relink`](spec-maintenance-commands.md#4-easy-cs-ai-relink) that updates an endpoint from the link file with no generation.

## Close the registration of LibreChat

```powershell
easy-cs-ai install chat-interface librechat --allow-registration false
```

- **State left:** nobody can create an account any more; the accounts that exist are kept. Only the API container is recreated, not the database nor the web interface. Add every other option you changed at install (`--port`…), see above. `--allow-registration true` opens it again.
- Registration is open after a first install: the first account created becomes the administrator. It does not close by itself yet ([TODO](../TODO.md#components)).
- **Test:** bats (`librechat.bats`), scenario (`lifecycle.sh`, step 4).

## Update to a newer package

Installing the package touches nothing on a running stack; the update is running the scripts or `apply` again. The whole specification is [spec: update](spec-update.md). One VM at a time, in any order.

**With the scripts** (the path of a first install). Install the new package on each VM (`apt install ./easy-cs-ai_<version>_all.deb`, `dnf install`, or unpack the tarball), then on the machine that holds the configuration:

```powershell
easy-cs-ai script stack.json --package-version 0.1.0 --output .
easy-cs-ai script stack.json --package-version 0.1.0 --upgrade --output .
```

Run the `easy-cs-ai-1-install-<vm>.sh` of the **new folder** as root on each VM, then the `easy-cs-ai-2-link-<vm>.sh` of the same folder again with the new link file of each engine VM (the link script refuses a link file of another generation). The first command updates the CLI and moves **no component**; with `--upgrade` the install scripts run `apply --upgrade`.

**With `apply`** (the configuration is on the VM):

```powershell
easy-cs-ai apply stack.json --dry-run
sudo easy-cs-ai apply stack.json
sudo easy-cs-ai apply stack.json --upgrade
```

`--dry-run` says, for each installed component, `engine ollama: 0.5.7 installed, 0.6.0 available` without `--upgrade` and `engine ollama: 0.5.7 -> 0.6.0` with it. `apply` does not write a link file: use the scripts when a link changes.

- **What is kept, always:** the models and the data directories, the accounts and conversations (the volume of LibreChat), the registration state, the secrets, the certificate while it covers the server name, the state (`installed_at`), the endpoints of the chat interface. An update never runs `uninstall`, `remove` or `--prune` by itself.
- **What moves, and only when asked:** without `--upgrade`, an installed component keeps the version of its state (it is passed as `--version`) and the run says `<new> available`; with `--upgrade`, a component whose entry has **no** `version` follows the default of the new package, and one that pins a `version` stays at it. Only the services whose files, version or image changed are restarted: the engine or the web interface is unavailable during its restart (no zero downtime).
- **What the run says:** each component is `unchanged`, `reconfigured` or `upgraded <old> -> <new>` (a first install is `installed`), in the log and in the `components` of the result of `--json` (`apply` and `run-phase install`). A run with the same package and the same file changes nothing: every component `unchanged`, the state files byte for byte the same.
- **An old script cannot downgrade:** an install script of an older generation, run on a VM whose package is newer, stops with exit 1 before downloading or running anything, and says to generate the scripts again with `--package-version <installed>`. An unreadable installed version stops it the same way.
- **When something fails:** the failing component stops the run with the exit code of its script, the components already upgraded stay upgraded (no global rollback), read the log, fix, run again. A state this package cannot read (a `schema_version` higher than it knows) stops `apply` before any change.
- **Test:** bats (`cli_apply.bats`, `cli_phase.bats`, `generator_vm.bats`, `common_state.bats`: unchanged, available, `--upgrade`, pin, dry run, `--json`, failure and resume, unreadable state, the no-downgrade rule of the script), scenarios written and **not run** (`multi-vm.sh` step 4, `lifecycle.sh` step 1b). **Not run on a VM.**

## Remove the stack of a VM

```powershell
easy-cs-ai uninstall --all
easy-cs-ai uninstall chat-interface librechat
easy-cs-ai uninstall --all --dry-run
```

- **State left:** the services, the units, the configuration and the state of the components removed are gone; the **data is kept**: the models of the engine, the database of LibreChat, the secrets (the API key, the database password). Installing again finds them. A component another one needs is refused (exit 4, the list of dependents is printed) unless you remove the dependents first, which `--all` does in the right order. The wiring left in other components is cleaned (the models of a removed engine are unlinked). A failure stops the run, and running it again resumes with what is left. On an engine VM the link file is removed with the key it holds.
- A failed install leaves a manifest that `status` reports, and `uninstall <type> <name>` cleans.
- **Test:** bats (`cli.bats`, `ollama.bats`, `librechat.bats`, `nginx.bats`), scenario (`lifecycle.sh` steps 5 to 7, `multi-vm.sh` at its end).

## Wipe the data

```powershell
easy-cs-ai uninstall --all --purge
```

- **State left:** as the task above, and the data too: the models of the engine, the database volume, the images of LibreChat, the secrets and the link file. The VM is as before the first install, apart from the packages the install added (nginx, Docker). **It cannot be undone.** The accounts of LibreChat and the models are lost; a model is downloaded again by `add`.
- `--purge` also applies to one component: `easy-cs-ai uninstall chat-interface librechat --purge`.
- **Test:** bats (`ollama.bats`, `librechat.bats`, `nginx.bats`), scenario (`lifecycle.sh` step 7, `multi-vm.sh` at its end: nothing left).

## Replace the engine VM, move a model

**Not a documented sequence yet.** What the commands give today:

| Step | Command | Exists |
| ---- | ------- | ------ |
| Install the new engine VM | its install script, or `apply` | yes |
| Get its key and its certificate | `component proxy nginx show-key` and `show-certificate`; the link file written by its install script holds both | `show-certificate` prints the certificate; the link file is the one of a **generation** |
| Link a web VM to it again | the link script (`run-phase link`) refuses a link file of another generation; `add-endpoint` by hand needs the key and the certificate as two files | **gap** |
| Move a model: `add` on the new engine VM, `remove` on the old one | `add`, `remove` | yes, for the VM they run on |
| Show it in the web VM, and forget the old endpoint | `add-endpoint`, `remove-endpoint` by hand, or the link script with `--prune` | by hand only: **gap** |

The gaps are listed, each with what blocks it, in [TODO.md](../TODO.md#maintenance-by-hand-gaps), and **specified** (proposed, awaiting approval) in [spec: maintenance commands](spec-maintenance-commands.md), which gives the sequences of [replacing an engine VM](spec-maintenance-commands.md#the-tasks-it-closes) and of [moving a model](spec-maintenance-commands.md#5-moving-a-model). No sequence is given here before the commands exist and have been run: rc4 asks that the commands make the change, not a procedure made of edited files ([decisions](rc4.md#decisions-of-the-review)). **Not tested.**

## Where each task is covered

| Task | bats | Scenario | Run on a VM |
| ---- | ---- | -------- | ----------- |
| See what runs | yes | `lifecycle.sh` | no |
| Add a model | yes | `lifecycle.sh` (default model) | no |
| Remove a model | yes | no | no |
| Change the options | yes | `lifecycle.sh` (LibreChat) | no |
| Rotate the API key | yes | no | no |
| Link, unlink | yes | `multi-vm.sh` | no |
| Close the registration | yes | `lifecycle.sh` | no |
| Update | yes | `lifecycle.sh` step 1b and `multi-vm.sh` step 4 (written, not run) | no |
| Remove the stack | yes | `lifecycle.sh`, `multi-vm.sh` | no |
| Wipe the data | yes | `lifecycle.sh`, `multi-vm.sh` | no |
| Replace the engine VM, move a model | no, gaps | no | no |
