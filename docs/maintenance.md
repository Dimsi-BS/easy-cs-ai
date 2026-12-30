# Maintenance by hand

[← Back to docs](README.md)

**Status:** proposed, part of [release candidate 4](rc4.md#4-update-and-maintenance-by-hand). Every task below is a command typed **as root on the VM it concerns**, after the first install by scripts. Nothing is generated again.

**Read this first.**

- **Run on a VM:** the tasks below were run on libvirt VMs (Ubuntu 24.04, CPU only, under WSL2) on 2026-12-11 by `lifecycle.sh` (one VM) and `multi-vm.sh` (an engine VM and a web VM): the last column of [the table](#where-each-task-is-covered) says which task by which step. What the scenarios do not exercise is named in the *Test* line of the task and in [TODO.md](../TODO.md). rc4 is tagged only when [its exit criteria](rc4.md#exit-criteria) hold.
- **Test.** *bats* is a unit test with fake components (`tests/unit`), *scenario* is a step of `tests/integration` (run on VMs, see [the tests](../tests/integration/README.md)). **Not tested** means that no test covers the command: it is documented, and is removed from this page or tested before the tag.
- **What is not here.** A task that needs a behaviour that does not exist yet is described by what the commands do today and points to its line in [TODO.md](../TODO.md#maintenance-by-hand-gaps). Nothing on this page is a procedure made of files edited by hand.

Two things to know before any task:

- **Installing again is the way to change an option, and an option you do not repeat goes back to its default** (`install` and `apply` are declarations, [decision](decision-reinstall-options.md)): a component installed with `--port 4000`, then installed again with `--allow-registration false` alone, listens on its default port again, **and a `WARN` names each option that goes back** (`port was 4000 and goes back to its default 3080`) before anything changes. Either repeat every option you want to keep, or add **`--keep-options`**: an option you do not give then keeps its recorded value (an option you give, or set in the environment, wins). What is kept by an install again, with or without the flag: the models, the endpoints, the sites and the secrets (API key, database password).
- **The commands are the same on every VM**; which ones make sense depends on what the VM holds (`status` lists it).

## See what runs

```powershell
easy-cs-ai status
easy-cs-ai status --json
easy-cs-ai component engine ollama list-models
easy-cs-ai component proxy nginx list-upstreams
easy-cs-ai component chat-interface libre-chat list-endpoints
```

- **State left:** none, these commands only read. `status` exits 0 when every component is healthy, 6 when one is installed and not healthy, 1 when a state file is unreadable; a failed install left behind is a `WARN` line that names the `uninstall` command to clean it.
- `list-models` gives the models of the engine, `list-upstreams` the models the proxy fronts with the URL a client of another VM uses, `list-endpoints` the models the chat interface shows (the ones created by a link script are marked `link-script`). None prints a secret.
- **Test:** `status`: bats (`cli.bats`: the list, exit 6, `--json`, a failed install), scenario (`lifecycle.sh`: the health of the four components after each step, and `status` reporting the failed install of step 6; run on a VM on 2026-12-11). `list-models`, `list-upstreams`, `list-endpoints`: bats (`ollama.bats`, `nginx.bats`, `libre-chat.bats`) and read by `lifecycle.sh` and `multi-vm.sh` (the endpoint seen by LibreChat, marked `link-script` or not; run on VMs on 2026-12-11). `status --json` typed as such was run on a VM on 2026-12-19 (`lifecycle.sh` step 5d).

## Add a model

```powershell
easy-cs-ai add llama3.2:3b
easy-cs-ai add llama3.2:3b --engine ollama --chat-interface libre-chat
```

- **State left:** the model is downloaded by the engine, fronted by the proxy when the engine is not protected, shown in the chat interface **of the same VM** (an endpoint, with no API key since both are on the VM), and recorded in the state of the engine. Run again, it exits 0 with `already added`. A model that does not fit the VM is refused (exit 4) unless `--force`; a model that llmfit does not know is added with a `WARN` (the fit is not checked). A step that fails undoes the steps of this run, and the exit code is the step's.
- `--dry-run` prints the plan and changes nothing.
- **A model of an engine VM shown by the chat interface of another VM** is not made by `add`: see [the link between VMs](#link-and-unlink-a-chat-interface).
- **Test:** bats (`cli_models.bats`: the plan of `--dry-run`, `already added`, a model that does not fit and `--force`, `--engine` and `--chat-interface`, the rollback of a failed step). Scenario: `lifecycle.sh` step 8 (`install --defaults` serves and links the default model, which is an `add`; run on a VM on 2026-12-11) and step 5 (`add` links the model again after LibreChat is installed again). `--dry-run`, `--dry-run --force`, `--engine` and `--chat-interface` were run on a VM on 2026-12-19 (`lifecycle.sh` step 5d). **Not run on a VM:** the refusal of a model that does not fit (exit 4, a real `add`: bats only) and the rollback.

## Remove a model

```powershell
easy-cs-ai remove llama3.2:3b
easy-cs-ai remove --all
```

- **State left:** the model is unlinked from the chat interface and the proxy **of this VM**, then deleted from the engine with its files. The proxy, the chat interface and the engine stay. There is no rollback (the model would have to be downloaded again): a failure stops at its step and running `remove` again resumes.
- An endpoint of **another VM** that shows this model is not reachable from here and stays: see [the link between VMs](#link-and-unlink-a-chat-interface). When the **link file of this VM** (`/var/lib/easy-cs-ai/link-<vm>.json`) names the model, `remove` prints before it removes a `WARN` that names each endpoint to take care of on the other VMs (it does not stop and does not ask: the exit code is unchanged; with `--json` it is a `warnings` entry `model_linked_elsewhere` of the result document). The file may be stale (written before a link was configured): the warning says what the file knows.
- **Test:** bats (`cli_models.bats`, the warning included, and `remove --all`, alone or limited to an engine), scenario (`lifecycle.sh` step 5c: the model gone from LibreChat, the proxy and the engine, the rest still answering; run on a VM on 2026-12-11). `remove --all` (`lifecycle.sh` step 5d) and the warning of a link file that names the model (`multi-vm.sh` step 7c, with `--dry-run`) were run on a VM on 2026-12-19.

## Change the options of a component

Install the component again with the option that changes and **`--keep-options`**, so that the others keep their recorded value; or with **all** the options you want, which is what `apply` and the generated scripts do:

```powershell
easy-cs-ai install chat-interface libre-chat --keep-options --allow-registration false
easy-cs-ai install engine ollama --port 11500 --bind 0.0.0.0
easy-cs-ai install proxy nginx --server-name ai.example.org --keep-options
```

`--dry-run` of the script prints the same warnings as the run, so you see what would go back to its default before running it: `easy-cs-ai component proxy nginx install --dry-run --server-name ai.example.org` (`easy-cs-ai install … --dry-run` shows them too, for a component that is installed: it asks the script for its warnings and nothing else). With `--json` each one is an `option_reset` entry of the `warnings` of the result document. `--keep-options` is an option of `install` only: `apply` (whose file is the declaration) and the other actions refuse it.

- **State left:** the configuration and the unit are rendered again, the service restarts when something changed, and the state records the new options. The models, the endpoints and the secrets are kept; a run with nothing changed changes nothing. The options of each component are the ones of `easy-cs-ai component <type> <name> --help`.
- A new `--server-name` makes the proxy issue a certificate again: the VMs that link to it must link again (see below).
- **A new port or bind of Ollama is a warning, not a repoint.** Each component only knows itself: `add` wrote the URL the engine had then in the upstream of the proxy and in the endpoint of the chat interface, and installing the engine again changes neither. When a model is exposed or linked and the address changes, the install prints `[WARN] ollama: the address changes from <old> to <new>, and <models> is wired to the old one`, with `--dry-run` too and as an `engine_address_changed` entry of the `warnings` of `--json` (the old and the new address, each model with its `exposed_via` and `linked_to`). The install goes on. To follow the new address, `easy-cs-ai remove <model>` then `easy-cs-ai add <model>` (the model is downloaded again), or keep the address: repeat the old `--port` and `--bind`, or use `--keep-options`. An address that does not change for a client (`0.0.0.0` instead of `127.0.0.1`) warns of nothing. vLLM, whose port is per model, is not covered.
- **Test:** bats (`ollama.bats`, `libre-chat.bats`, `nginx.bats`, `vllm.bats`, `llmfit.bats`: a new option is applied, the others go back to their default with a warning, `--keep-options` keeps them, an option given or in the environment wins, the models, endpoints and secrets are kept), scenario (`lifecycle.sh` step 4: LibreChat moved off its default ports, the warning of `--dry-run` without the flag, then `--keep-options` keeps the ports; step 5b: a new port and bind of Ollama, the service restarted, the warning of the install and of `--dry-run`, the proxy and LibreChat still on the old address; both run on a VM on 2026-12-11). The warning of the wired models is covered by `ollama.bats` (the address that changes, the `--json` entry, the cases with no warning, `--dry-run`).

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
- **What it does not do:** a chat interface on another VM keeps the **old** key in its endpoint, so its models stop answering until the link is made again with the new file: copy the link file to that VM and run the link script there, or, with no bundle at hand, [`relink`](#link-again-after-a-change-of-the-engine-vm). On the VM of the engine itself nothing needs the key (the chat interface reaches the engine on the loopback). There is no period where both keys work (accepted: the outage is the time of the copy, rotate when it is acceptable).
- **Test:** bats (`nginx.bats`: a generated and a given key, from a file and from the standard input, the same key unchanged, an invalid key, the other options untouched, the link file rewritten, a failed reload and a failed rollback, `--dry-run`, the output holds neither key). Run once on Ubuntu 24.04 (WSL) with the real nginx: the old key got a 401, the new one a 200. Run on the VMs of `multi-vm.sh` (step `rotate`, 2026-12-11): the old key gets a 401 and the new one a 200, the link file holds the new key, both endpoints of the web VM stop answering and answer again through LibreChat after `relink`. `rotate-key --api-key-file -` (a given key, an invalid key refused with exit 2 and the key unchanged) was run on a VM on 2026-12-19 (`lifecycle.sh` step 5d, `multi-vm.sh` step 7c). **Not run on a VM:** a key from a file (not the standard input) and the rotation that fails and rolls back (bats only).

## Link and unlink a chat interface

**Of the same VM.** `add` links a model, `remove` unlinks it (the two tasks above). Nothing else to type.

**To a model of another VM** (the web VM shows a model of the engine VM). The first link is made by the link script, with the link file of the engine VM ([several VMs](spec-multi-vm.md#the-link-script)). By hand, on the web VM, with the key and the certificate of the engine VM in two files (mode 0600 for the key):

```powershell
easy-cs-ai component chat-interface libre-chat add-endpoint engine1-llama3.2-3b https://engine1.example.org/ollama-llama3.2-3b/v1 --model llama3.2:3b --api-key-file /root/engine1.key --ca-file /root/engine1.crt
easy-cs-ai component chat-interface libre-chat remove-endpoint engine1-llama3.2-3b
```

- **State left:** `add-endpoint` declares the endpoint (a name, a URL, the model), keeps the key as a secret of its own (`/etc/easy-cs-ai/secrets/`, 0600) and the certificate in the certificate bundle of LibreChat, and recreates only the API container of LibreChat. Run again with the same arguments it changes nothing; with another URL it updates the endpoint. `remove-endpoint` removes the entry, its key, its certificate and its share of the bundle, and is idempotent. Without `--model`, LibreChat asks the engine for its list of models when it starts (a known behaviour, the scripts always give `--model`).
- `list-endpoints` shows the endpoints. `run-phase link … --prune` (what the link script calls) removes the endpoints a link script created and that the bundle no longer lists, never those added by hand.
- **Test:** bats (`libre-chat.bats`: add, update, idempotence, validation, removal, the key and the certificate; `cli_phase.bats`: the link script, `--prune`), scenario (`multi-vm.sh`: on its web VM, the link script makes one endpoint and `add-endpoint` by hand a second one to the same model, and the model answers a conversation through LibreChat on each; run on VMs on 2026-12-11).
- **What the commands give you:** the key and the certificate for the two files above come from the engine VM (`show-key`, and [`show-certificate`](spec-maintenance-commands.md#1-component-proxy-nginx-show-certificate), which prints the certificate or, with `--names`, the names it covers). To repoint an endpoint that **already exists**, you need neither file: [`relink`](#link-again-after-a-change-of-the-engine-vm) reads the link file.

### Link again after a change of the engine VM

The endpoints of a web VM point to an engine VM at an address, with a key and a certificate. When one of them changes (the engine VM replaced by another one with the same name, a new `--server-name`, a rotated key, a renewed certificate), the endpoints must follow. `relink` does it from the link file of the engine VM, **with no new generation, no bundle and no script** (it is [`run-phase link`](spec-cli.md#run-phase) for the repair, a command to type):

```powershell
# on the engine VM, when the link file is stale (a change made by hand)
easy-cs-ai component proxy nginx export-link --refresh
# copy /var/lib/easy-cs-ai/link-<vm>.json to the web VM (your own means: it holds the API key), then, as root on the web VM:
easy-cs-ai relink /root/link-engine1.json
easy-cs-ai relink /root/link-engine1.json --host engine1=10.0.0.5      # an address the certificate covers, when no name answers
```

- **State left:** each endpoint named by a link of the file, **and already present** on the web VM, points to the address of the file, with its key and its certificate; the API container of LibreChat is recreated only when something changed (once per endpoint that changed). Run again with the same file, every endpoint says `unchanged` and nothing is recreated. The other endpoints, the accounts and the web interface are untouched. The copy of the file is removed when everything succeeded (kept with `--keep-link-files`, kept on any failure), its key living on as a secret of the chat interface.
- **`export-link --refresh`** rewrites the link file of the engine VM from what the proxy is now (key, server name, certificate, URLs), keeping its `vm`, `generation` and `links`. `install proxy nginx` does not refresh it by itself, but warns when a link file of this VM no longer matches the server name, the certificate or the key it just made (and says to run `export-link --refresh`).
- **The host** is the one of the link script: the `server_name` of the file, else the first name the certificate covers that answers on the HTTPS port; `--host <engine-vm>=<host>` gives it (a name the certificate covers).
- **It never creates and never removes an endpoint.** A link of the file for this VM with no endpoint on it is reported and the exit code is 4 (nothing is created: the first link of a model is the link script's). A link of the same file for **another** web VM (the file serves several) is only reported as skipped, and does not change the exit code. A file that names an engine VM under another name is a change of configuration: the link script of the new generation, with `--prune`. `--endpoint <name>=<model>` repoints an endpoint added by hand (its model is found in the file); `--as <new-name>` renames it in the same run (one recreation of the API container: the new endpoint replaces the old one in one call). `--dry-run` prints `relink <endpoint>: <old url> -> <new url> (key: changed|same, certificate: changed|same)` and connects to nothing (the comparison needs root, else it says `not compared`).
- **Which tasks it closes:** replace an engine VM, after a key rotation, after a new `--server-name`, after a new certificate ([spec: maintenance commands](spec-maintenance-commands.md#the-tasks-it-closes)).
- **Test:** bats (`cli_relink.bats`: an endpoint repointed, `unchanged` on a second run, the host rule and `--host`, `--endpoint`, `--as`, an endpoint missing here, a model absent from the file, a file readable by others, a file of another generation, a link for another web VM, the dry-run comparison, several files, a partial run, the copy kept or removed, no key in the output or on a command line; `nginx.bats`: `export-link --refresh`, the `install` warning; `libre-chat.bats`: `changed`, `--replaces` and `--dry-run` of `add-endpoint`). Run on VMs on 2026-12-11 by the steps `rotate` and `replace` of `multi-vm.sh` (`export-link --refresh`, `relink` and `relink --endpoint`, a second `relink` with the same file that says `unchanged` and recreates nothing, an engine VM replaced and the web VM answering again through LibreChat, no script generated again). `relink --dry-run`, `relink --as` and the `--replaces` and `--dry-run` of `add-endpoint` were run on a VM on 2026-12-18 (`multi-vm.sh` step 7b).

## Close the registration of LibreChat

```powershell
easy-cs-ai install chat-interface libre-chat --keep-options --allow-registration false
```

- **State left:** nobody can create an account any more; the accounts that exist are kept. Only the API container is recreated, not the database nor the web interface. `--keep-options` keeps the other options you set at install (`--port`…); without it they go back to their default, see above. `--allow-registration true` opens it again.
- Registration is open after a first install: the first account created becomes the administrator. It does not close by itself yet ([TODO](../TODO.md#components)).
- **Test:** bats (`libre-chat.bats`), scenario (`lifecycle.sh`, step 4).

## Stop, start, and the automatic start

The `service` command stops, starts and enables the **systemd units** of the components, in the right order ([spec](spec-service-commands.md)). Every component is enabled at install (`enable --now`), so the whole stack starts again at boot. The units are the ones the components declare (`service.units` of `describe`, the units of the state, and for vLLM the `vllm@<instance>.service` of each model).

| Component | Unit | What `stop` does |
| --------- | ---- | ---------------- |
| LibreChat | `easy-cs-ai-libre-chat.service` | `docker compose down`: the three containers are removed, the database volume and the images are kept |
| nginx (proxy) | `nginx.service` | the proxy no longer answers; the configuration and the key are untouched |
| Ollama | `ollama.service` | the engine no longer answers; the models stay on disk |
| vLLM | `vllm@<instance>.service`, one per model | the model is unloaded from memory |

```powershell
# what runs, what starts at boot
easy-cs-ai service status
# stop the stack of the VM (chat interface first, engine last), until the next boot
sudo easy-cs-ai service stop --all
# start it again (engine first), each component waits to be healthy
sudo easy-cs-ai service start --all
# one component
sudo easy-cs-ai service stop engine ollama --force
# do not start at boot any more, and stop now
sudo easy-cs-ai service disable --all --now
# start at boot again, and start now
sudo easy-cs-ai service enable --all --now
```

- **A component another one needs is not stopped** (exit 4, the dependents are named): stop the chat interface first, or add `--force`. `--all` goes in the right order by itself.
- **LibreChat and `disable`.** The containers have `restart: unless-stopped`: Docker brings back, at its own start, every container that was running when it stopped, so disabling the unit of a **running** LibreChat would not keep it from starting at boot. `service disable` therefore **stops it too** (the component declares `stop_on_disable`) and says so; a stopped LibreChat is only disabled. Do not stop its containers one by one. Docker itself (`docker.service`) stays enabled: other containers of the machine may need it.
- **`status` reports a stopped component as not healthy** (exit 6): it asks systemd whether the unit is active. This is expected while you stopped it on purpose.
- **`disable` does not uninstall:** the state, the configuration, the data and the secrets stay, and `install` or `apply` on a component enables and starts its unit again (`apply` reports it as `started`). To remove a component for good, see [below](#remove-the-stack-of-a-vm).
- **Several VMs:** the units are those of the VM you type on. A web VM whose engine VM is stopped keeps its endpoints, and its models answer an error until the engine VM is back.
- **Test:** bats (`cli_service.bats`: the units of the state and of the models, the order, the refusals, `--now`, the implied stop of LibreChat, the health wait and exit 6, `--dry-run`, the state untouched, `--json`, `service status`) with a fake `systemctl`. Scenario: `lifecycle.sh` step 3b, run on a VM on 2026-12-30 (stop, start, disable then a reboot with no LibreChat container coming back, `enable --now` then a reboot, `install` and the generated script bringing stopped components back). **Not run on a VM:** the units of vLLM (they need a GPU). The stop of the engine alone while LibreChat runs is **not** refused ([TODO.md](../TODO.md#command-line)).

## Update to a newer package

Installing the package touches nothing on a running stack; the update is running the scripts or `apply` again. The whole specification is [spec: update](spec-update.md). One VM at a time, in any order.

**With the scripts** (the path of a first install). Install the new package on each VM (`apt install ./easy-cs-ai_<version>_all.deb`, `dnf install`, or unpack the tarball), then on the machine that holds the configuration:

```powershell
easy-cs-ai script stack.json --package-version 0.1.0 --output-in .
easy-cs-ai script stack.json --package-version 0.1.0 --upgrade --output-in .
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
- **Test:** bats (`cli_apply.bats`, `cli_phase.bats`, `generator_vm.bats`, `common_state.bats`: unchanged, available, `--upgrade`, pin, dry run, `--json`, failure and resume, unreadable state, the no-downgrade rule of the script), scenarios run on VMs on 2026-12-11 (`multi-vm.sh` step 4, `lifecycle.sh` step 1b: without and with `--upgrade`, the models, the accounts and the secrets kept, the script of the old generation stops with exit 1, the new scripts a second time change nothing). A component that really moves (Ollama 0.35.1 to 0.40.24) and a message written before the update, read back after it, were run on VMs on 2026-12-18.

## Remove the stack of a VM

```powershell
easy-cs-ai uninstall --all
easy-cs-ai uninstall chat-interface libre-chat
easy-cs-ai uninstall --all --dry-run
```

- **State left:** the services, the units, the configuration and the state of the components removed are gone; the **data is kept**: the models of the engine, the database of LibreChat and its secrets (the database password). Installing again finds them. **The proxy is the exception:** `uninstall` removes its configuration, its certificate **and its API key** (and, on an engine VM, the link file that holds the key), so installing it again makes a new key (and a new link file to copy to the web VMs). A component another one needs is refused (exit 4, the list of dependents is printed) unless you remove the dependents first, which `--all` does in the right order. The wiring left in other components is cleaned (the models of a removed engine are unlinked). A failure stops the run, and running it again resumes with what is left. On an engine VM the link file is removed with the key it holds.
- A failed install leaves a manifest that `status` reports, and `uninstall <type> <name>` cleans.
- **Test:** bats (`cli.bats`: `--all`, the order, the dependents refused, `--dry-run`, a failed install cleaned; `ollama.bats`, `libre-chat.bats`, `nginx.bats`: what each component removes and keeps, the link file of the proxy removed). Scenario, run on a VM on 2026-12-11: `lifecycle.sh` step 5 (`uninstall chat-interface libre-chat`, the data found again) and, at its end and at the end of `multi-vm.sh`, `uninstall --all --purge`. `uninstall --all` without `--purge` (the data kept, found again by `install --defaults`) and `--dry-run` were run on a VM on 2026-12-19 (`lifecycle.sh` step 8).

## Wipe the data

```powershell
easy-cs-ai uninstall --all --purge
```

- **State left:** as the task above, and the data too: the models of the engine, the database volume, the images of LibreChat and its secrets (the database password and the keys of the endpoints). The VM is as before the first install, apart from the packages the install added (nginx, Docker). **It cannot be undone.** The accounts of LibreChat and the models are lost; a model is downloaded again by `add`.
- `--purge` also applies to one component: `easy-cs-ai uninstall chat-interface libre-chat --purge`. For the proxy it only adds the deletion of a Let's Encrypt certificate (a self-signed one and the API key are removed by `uninstall` itself).
- **Test:** bats (`ollama.bats`, `libre-chat.bats`: the data kept without `--purge`, removed with it; `llmfit.bats`: accepted, nothing more to remove). Scenario, run on a VM on 2026-12-11: `lifecycle.sh` step 7 and the end of `multi-vm.sh` (no state, file, unit, nginx configuration, container, volume, image, binary, user or listening port left). `--purge` of a single component was run on a VM on 2026-12-19 (`lifecycle.sh` step 6). **Not run, not even in bats:** the deletion of a Let's Encrypt certificate by `--purge` (it needs `certbot`).

## Replace the engine VM

The new engine VM takes the place of the old one **under the same name** (the name of the VM in the configuration, so the same install script). The web VMs are pointed to it by [`relink`](#link-again-after-a-change-of-the-engine-vm), **with no new generation, no bundle and no script** ([spec: maintenance commands](spec-maintenance-commands.md#the-tasks-it-closes)):

```powershell
# 1. on the new engine VM: the install script of the VM it replaces, from the folder of the last generation
sudo ./easy-cs-ai-1-install-engine1.sh
# 2. copy /var/lib/easy-cs-ai/link-engine1.json of the new engine VM to each web VM (your own means: it holds the API key), then:
# 3. as root on each web VM
easy-cs-ai relink /root/link-engine1.json
easy-cs-ai relink /root/link-engine1.json --host engine1=10.0.0.6      # the address of the new VM, when none of its names answers
# 4. delete the old engine VM (your hypervisor or your cloud: easy-cs-ai deletes no VM)
```

- **State left:** the new engine VM runs the components and the models of the configuration, with a key and a certificate of its own, in a new link file `/var/lib/easy-cs-ai/link-<vm>.json` (0600) that keeps the `generation` of the folder. On each web VM, every endpoint named by a link of the file **and already present** points to the new VM with its key and its certificate (`endpoint <name>: updated (<url>)`), the API container of LibreChat is recreated (once per endpoint that changed), and the copy of the link file is removed. The accounts, the conversations and the other endpoints are untouched; no script is generated again.
- **The order.** Until `relink`, a web VM holds the key and the certificate of the old VM, which the new one refuses: while the old VM still answers at its address, the web VMs keep using it, so it is deleted last. When the new VM takes the address of the old one (or the name the web VMs resolve), the old one goes first, and the models of the web VMs do not answer from its deletion until `relink`.
- **Step 1 is the install script, not `apply` alone.** The install script runs `apply` on the slice of the VM, then writes the link file (`export-link` with the VM, the generation and the links of its bundle). `apply` writes no link file, and `export-link --refresh` rewrites one that exists but creates none (exit 4, `no link file at <path>: it is written by the install script of this VM (easy-cs-ai-1-install-<vm>.sh); …`): after `apply` alone, `relink` has no file to read.
- **The copy** must be of mode 0600 on the web VM (`relink` refuses a file readable by others: exit 2 and the `chmod 600`).
- **The host** is the rule of `relink`: the `server_name` of the file, else the first name or address its certificate covers that answers on the HTTPS port; `--host <engine-vm>=<address>` gives it (`<engine-vm>` is the `vm` of the file, the address one that the certificate covers: a self-signed certificate covers the addresses of the machine). The web VMs must reach the new VM on the HTTPS port of its proxy, as they reached the old one (firewall, security group: the `allow-network` step that `script` prints).
- **Everything else is the one of [`relink`](#link-again-after-a-change-of-the-engine-vm):** an endpoint added by hand under a name the file does not know is named with `--endpoint <name>=<model>`; an endpoint of the file that is not on the web VM is reported, not created (exit 4, the file kept); `--dry-run` prints the plan. An engine VM under **another** name is a change of configuration: a new generation, and its link script with `--prune`.
- **Test:** bats (`cli_phase.bats`: the install script writes the link file with the VM, the generation and the links; `cli_relink.bats`: an endpoint repointed with its URL, key and certificate, the host rule and `--host`, `--endpoint`, the copy removed). Scenario: `multi-vm.sh` step 7, `replace` (the engine VM destroyed and installed again from the same script, a new key and a new certificate in a link file of the same generation, the old key and certificate refused, `relink` of the endpoint of the link script and `relink --endpoint` of the one added by hand, the account still logging in, a message answered by the new engine VM from the API container of LibreChat and through LibreChat, no script generated again): run on VMs on 2026-12-11.

## Where each task is covered

Audit of 2026-12-18: each command of this page was checked against the code (the options exist) and against the tests (a bats test of `tests/unit` that names it, a step of `tests/integration`). *VM* is a run on libvirt VMs (Ubuntu 24.04, CPU only) on 2026-12-11, 2026-12-18 and 2026-12-19, by `lifecycle.sh` (one VM) or `multi-vm.sh` (an engine VM and a web VM). The last runs, on the `.deb` at `0.1.0-rc4`, are `lifecycle.sh` twice (131 passed each) and `multi-vm.sh` twice (211 passed each) on 2026-12-19.

| Task | Command | bats | Scenario step | VM |
| ---- | ------- | ---- | ------------- | -- |
| See what runs | `status` | yes | `lifecycle.sh` (health after each step, step 6 for a failed install) | yes |
| | `status --json` | yes | `lifecycle.sh` step 5d | yes |
| | `list-models`, `list-upstreams`, `list-endpoints` | yes | `lifecycle.sh`, `multi-vm.sh` | yes |
| Add a model | `add <model>` | yes | `lifecycle.sh` steps 5 and 8 | yes |
| | `add --dry-run`, `--dry-run --force`, `--engine`, `--chat-interface` | yes | `lifecycle.sh` step 5d | yes (the refusal of a model that does not fit, exit 4, is bats only) |
| Remove a model | `remove <model>` | yes | `lifecycle.sh` step 5c | yes |
| | `remove --all`, alone and with nothing to remove | yes | `lifecycle.sh` step 5d | yes |
| | the warning of a link file that names the model | yes | `multi-vm.sh` step 7c (`--dry-run`) | yes |
| Change the options | `install … --keep-options`, the warning of the options that go back | yes | `lifecycle.sh` step 4 | yes |
| | a new port or bind of Ollama, the warning | yes | `lifecycle.sh` step 5b | yes |
| | `component … install --dry-run` | yes | `lifecycle.sh` step 4 | yes |
| Rotate the API key | `rotate-key` (generated key), `show-key` | yes | `multi-vm.sh` step 6 | yes |
| | `rotate-key --api-key-file`, an invalid key | yes | `lifecycle.sh` step 5d, `multi-vm.sh` step 7c | yes |
| Link, unlink | the link script, `list-endpoints` | yes | `multi-vm.sh` step 3 | yes |
| | `add-endpoint` | yes | `multi-vm.sh` step 3 (the second endpoint) | yes |
| | `show-certificate` | yes | `multi-vm.sh` | yes |
| | `remove-endpoint` | yes | `lifecycle.sh` step 5d, `multi-vm.sh` step 7c | yes |
| | `run-phase link --prune` | yes | none | no |
| | `relink`, `relink --endpoint`, `export-link --refresh` | yes | `multi-vm.sh` steps 6 and 7 | yes |
| | `relink --dry-run`, `relink --as`, `add-endpoint --replaces` and `--dry-run` | yes | `multi-vm.sh` step 7b | yes |
| Close the registration | `install chat-interface libre-chat --allow-registration false` | yes | `lifecycle.sh` step 4 | yes |
| Stop, start | `systemctl stop`, `start`, `disable --now`, `enable --now` of the units | no | none | no (not tested) |
| Update | the scripts of a new generation, with and without `--upgrade`; the old script that stops | yes | `lifecycle.sh` step 1b, `multi-vm.sh` step 4 | yes |
| | `apply`, `apply --upgrade`, `apply --dry-run` typed by hand | yes | none (the install scripts run `apply`) | by the scripts only |
| | a component that really moves to a newer version | yes | `lifecycle.sh` step 1b, `multi-vm.sh` step 4 (Ollama 0.35.1 to 0.40.24, a message written before the update read back after it) | yes |
| Remove the stack | `uninstall <type> <name>` | yes | `lifecycle.sh` step 5 | yes |
| | `uninstall --all --purge` | yes | `lifecycle.sh` step 7, `multi-vm.sh` step 8 | yes |
| | `uninstall --all` (data kept, then found again), `--dry-run` | yes | `lifecycle.sh` step 8 | yes |
| Wipe the data | `uninstall --all --purge` | yes (`ollama.bats`, `libre-chat.bats`) | `lifecycle.sh` step 7, `multi-vm.sh` step 8 | yes |
| | `--purge` of one component | yes | `lifecycle.sh` step 6 | yes |
| | `--purge` of a Let's Encrypt certificate | no | none | no |
| Replace the engine VM | the install script again, `relink`, `relink --endpoint` | yes | `multi-vm.sh` step 7 | yes |

Every command of the page has a bats test, except the deletion of a Let's Encrypt certificate by `--purge`, which needs `certbot` and is documented as untested above. The rows with *no* in the last column are what the page keeps saying is not run: `apply` typed by hand, `run-phase link --prune` and the Let's Encrypt certificate.
