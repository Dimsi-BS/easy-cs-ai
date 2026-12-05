# Spec: the commands of maintenance that are missing

[← Back to docs](README.md)

**Status:** accepted (approved by the developer, 2026-12-05). **Implemented and unit-tested with fake components: [`show-certificate`](#1-component-proxy-nginx-show-certificate) and [`rotate-key`](#2-component-proxy-nginx-rotate-key)** (`nginx.bats`; the `multi-vm.sh` steps are not written and nothing is run on a VM). **Implemented and unit-tested: the guard of `remove`** (the warning when a link file names the model; the moving sequence is documented in [maintenance](maintenance.md#move-a-model-to-another-engine-vm), `--prune` of the link script already existed; not run on VMs). **Implemented and unit-tested with fake components: [`export-link --refresh`](#3-component-proxy-nginx-export-link---refresh) (the `install` warning of the stale link file is not written yet) and [`relink`](#4-easy-cs-ai-relink)** (`cli_relink.bats`, `nginx.bats`; not run on a VM). **Not implemented:** nothing else of this spec. Written for [rc4](rc4.md#4-update-and-maintenance-by-hand): the gaps of [TODO.md](../TODO.md#maintenance-by-hand-gaps) that [maintenance by hand](maintenance.md) cannot close with today's commands. The fifth gap (installing again resets the options it does not repeat) is a choice, not a command: [decision](decision-reinstall-options.md) (accepted). The update of a package is [its own spec](spec-update.md).

## Purpose

[rc4](rc4.md#decisions-of-the-review) asks that, when something changes on a running stack (an engine VM replaced, another address, another key), **the commands of easy-cs-ai make the change**, with no procedure made of edited files. Four things are missing:

| Need | Today | Proposed |
| ---- | ----- | -------- |
| See the certificate of an engine VM | `show-key` prints the key; the certificate is in the link file only | [`proxy nginx show-certificate`](#1-component-proxy-nginx-show-certificate) |
| Rotate the API key | the administrator invents a key and installs the proxy again (and loses the options they do not repeat) | [`proxy nginx rotate-key`](#2-component-proxy-nginx-rotate-key) |
| Have the link file say what the engine VM is now | only the install script writes it, for the generation it was generated with | [`proxy nginx export-link --refresh`](#3-component-proxy-nginx-export-link---refresh) |
| Give a web VM the new address, key or certificate of an engine VM | the link script of the **same generation**, with its bundle; or `add-endpoint` by hand with two files | [`easy-cs-ai relink`](#4-easy-cs-ai-relink) |
| Move a model from one engine VM to another | `add`, `remove`, `add-endpoint` by hand | [no new command](#5-moving-a-model): the supported sequence, and a warning in `remove` |

**Principles.**

- **A command changes one thing.** `rotate-key` touches the key only (not the port, the server name, the certificate): that removes the need for `install` again, whose [reset of the options](decision-reinstall-options.md) is the trap of the current way to rotate. `relink` touches endpoints of the chat interface only.
- **The configuration stays the source of truth.** A command here **repairs a link that exists** (new address, key, certificate). Anything that changes **which model is on which engine, or shown where**, is a change of the configuration, therefore of a generation ([moving a model](#5-moving-a-model)). A second way to change it would let a VM and its file disagree, and the next run of an old install script would undo the change.
- **No secret on a command line, in a log or in `--json`**, as everywhere ([contract](spec-script-contract.md#secrets)). `show-key` stays the only command that prints a key; `show-certificate` prints a public certificate.
- **Idempotent and resumable**, like the other changing commands: the same command run again changes nothing, or finishes what a failure left.
- **Every command is a plain command, typed as root on the VM it concerns**, documented in [maintenance](maintenance.md). None is for the generated scripts ([`run-phase`](spec-cli.md#run-phase) stays the only one).

## What exists, and what the gap really is

Said precisely, since the first reading of the [TODO line](../TODO.md#maintenance-by-hand-gaps) is broader than the gap.

- The **link file** of an engine VM (`/var/lib/easy-cs-ai/link-<vm>.json`, [spec: several VMs](spec-multi-vm.md#the-link-file)) holds the key, the certificate, the names it covers, the URL of each model, the `generation` of the scripts that wrote it and the `links` that leave the VM. It is written by `export-link`, which only the install script calls, with `--vm`, `--generation` and `--links` from its bundle.
- The **link script** (`run-phase link`) turns such a file into endpoints, **if the generation of the file is the one of the script**. After `install` again on the engine VM with the same script, the generation is the same: a replaced engine VM (same name, same script) or a key given with `--api-key-file` already works with the link script, **provided the administrator still has the folder of that generation**.
- What does **not** work without a new generation:
  1. a change made **by hand** on the engine VM (a new `--server-name`, a rotated key): the link file is not rewritten, and `export-link` cannot be run by hand without knowing the `vm`, the `generation` and the `links` of the bundle;
  2. a web VM whose **link script is no longer at hand** (the folder of the generation lives on the administrator's machine, perhaps gone), or of **another generation** than the file;
  3. a **new key or certificate** that `add-endpoint` can take, but only with the key and the certificate as two files, **which no command extracts** from the engine VM (the link file holds them, the commands print only the key).

So the proposal is small on the engine side (two actions of the proxy and one option) and one command on the web side, that needs neither bundle nor generation.

## 1. `component proxy nginx show-certificate`

```text
easy-cs-ai component proxy nginx show-certificate [--names]
```

- **Prints** on stdout the certificate nginx serves (PEM, the file of `tls_cert_file`), and nothing else. With `--names` it prints instead the names and addresses it covers (`certificate_names`, the DNS names and the addresses, one per line), what `--host` of [`relink`](#4-easy-cs-ai-relink) and of the link script needs. `--json` prints `{ "certificate": "<PEM>", "certificate_names": [...], "fingerprint_sha256": "<hex>", "tls": "self-signed|provided|letsencrypt" }`.
- **Reads only**: no state, no lock, no journal entry; a certificate is public, so there is no confirmation and `--dry-run` has nothing to say. It needs root like every action of the proxy (the files of `/etc/easy-cs-ai` are root's), the exit code 4 saying so when it is not.
- **Which certificate.** The one served: the self-signed one, the one given with `--tls provided` (the leaf, as stored), or the one of Let's Encrypt. For `letsencrypt` it adds on stderr `INFO: a public CA signs this certificate; a chat interface needs no --ca-file for it`. The command never says whether other VMs should trust it.
- **Errors.** Exit 4: the proxy is not installed, or its certificate file is missing or unreadable (the message names the file and the `install proxy nginx` that makes it). Exit 2: an unknown option or an argument. Exit 0 otherwise. A second run prints the same.
- **Test.** bats (`nginx.bats`): the PEM equals the file of the fake root, `--names` equals `status`'s `certificate_names`, `--json`, not installed (4), no certificate (4), a `provided` certificate, `letsencrypt` (the stderr line), no secret in the output (the key of the certificate and the API key never appear). Scenario: `multi-vm.sh` compares it with the certificate in the link file.
- **Docs.** `describe` of the script lists it; [spec: script contract](spec-script-contract.md#type-specific-actions) (the line of `proxy`), [maintenance](maintenance.md) (the page of the link).

## 2. `component proxy nginx rotate-key`

```text
easy-cs-ai component proxy nginx rotate-key [--api-key-file <path|->] [--dry-run] [--json]
```

- **Without `--api-key-file`: generates** a new key, the same generator as the install (`openssl rand`, 64 hexadecimal characters, the shape of `valid_key`). With it, the key is read as `install` reads it (a file of mode 0600 or stricter, or `-` for stdin, 16 to 128 characters among `A-Z a-z 0-9 . _ ~ -`); it is the same as installing again with `--api-key-file`, **without touching any other option**.
- **State before.** The proxy is installed; its key is `K1` in `/etc/easy-cs-ai/secrets/nginx.api-key` (0600) and in the key map of nginx (0600). **After.** The key is `K2` in both; nginx has reloaded its configuration (a reload, not a restart: the connections in progress finish); **a request with `K1` is answered `401` from the reload on**, one with `K2` is accepted. Port, bind, server name, certificate, upstreams, sites: unchanged. The state of the proxy keeps its list of `secrets` and `files`.
- **The link file.** When `/var/lib/easy-cs-ai/link-<vm>.json` exists on this VM, the command **rewrites its `api_key` and `written`** (atomic, 0600, everything else kept: `generation` included), because a link file that holds the old key would give a web VM a key that gets a 401. When there is none, nothing is written (a stack on one VM has no link file), and the command does not create one: `export-link` does.
- **What it prints.** Never the key: `key rotated; the old key is refused from now on` and, when a link file was rewritten, `link file updated: copy it to the VMs that show the models of this one, then run the link script (or relink) there`. Read the new key with `show-key` if you need it. `--json`: `{ "rotated": true, "link_file_updated": true|false }`, the [result document](spec-capabilities.md#result-of-the-changing-commands) of the changing commands, with no value of a key.
- **What it does not do: the web VMs.** Every chat interface of another VM keeps `K1` in its endpoints and **its models stop answering** (the chat shows an error) until [`relink`](#4-easy-cs-ai-relink) (or the link script of the generation) is run there with the new file. The outage lasts as long as it takes to copy the file and run the command; it is the administrator's choice to rotate when that is acceptable. A window where both keys work is [an open question](#open-questions). On the VM of the engine itself nothing needs the key (the chat interface reaches the engine on the loopback).
- **Idempotence.** A rotation **without** `--api-key-file` is not idempotent by nature: each run is a new key, and says so. With `--api-key-file` giving the key already installed: `the key is already this one`, exit 0, nothing rewritten, nothing reloaded, the link file untouched.
- **Failure and rollback.** The order is: validate (before any change), write the new key file and the new key map aside, test the nginx configuration (`nginx -t`), put them in place, reload. A failure before the reload restores the old files (`K1` still the key, exit code of the failing step); a failed reload restores `K1` and reloads again; if that rollback fails too, exit **7** with what is left (as `add`), and running `rotate-key` again converges. The link file is rewritten **last**, once the reload succeeded, so a failed rotation leaves it untouched.
- **Exit codes.** 0 done (or unchanged); 2 usage: an invalid key, a key file readable by others, a key that is not given twice, an unknown option; 4 the proxy is not installed, not root; 1 an unexpected error; 7 an incomplete rollback.
- **`--dry-run`** prints `would rotate the key (generated)` or `(given)`, whether a link file would be rewritten, and changes nothing.
- **Test.** bats (`nginx.bats`): generated key valid and different, given key from a file and from stdin, the same key unchanged (nothing reloaded), invalid key and too open file (2), the old key gone from the map and the new one served (what the current `--api-key-file` test already checks), **the other options and the certificate untouched**, the link file rewritten with the same `generation` and a new `written`, no link file and none created, a failed `nginx -t` and a failed reload (rollback, exit 7 when it also fails), `--dry-run`, the output holds neither key. Scenario (`multi-vm.sh`, new step `rotate`): `curl` with the old key gets 401 and with the new one 200 on the engine VM, **and the web VM's model answers again after [`relink`](#4-easy-cs-ai-relink)** (the 401 of [TODO](../TODO.md#maintenance-by-hand-gaps) "not tested").

## 3. `component proxy nginx export-link --refresh`

```text
easy-cs-ai component proxy nginx export-link --refresh [<path>]
```

**What it is for.** The link file holds what the engine VM is **now**; a change made by hand (a rotated key, a new `--server-name`, a new certificate) makes it stale, and `export-link` as the install script calls it needs the bundle's `--vm`, `--generation` and `--links`. `--refresh` rewrites the file from **itself**.

- Reads the existing file (`<path>`, default the one of this VM: `link-<vm>.json`, or `link.json`; when several `link-*.json` exist and no path is given, exit 2 listing them), checks it is a link file (`schema_version` 1), and writes it again, atomically, 0600, with **`vm`, `generation` and `links` kept from the old file** and everything else recomputed as `export-link` computes it: `written`, `api_key`, `proxy` (`port`, `server_name`, `certificate`, `certificate_names`) and `models` (the URL of each model named by the kept `links`, from `list-upstreams`). It takes no `--vm`, `--generation` or `--links` (exit 2: they would contradict the file).
- **No file** is exit 4 with `no link file at <path>: it is written by the install script of this VM (easy-cs-ai-1-install-<vm>.sh); export-link --vm … --generation … --links … writes one by hand`. A link file that does **not name this VM's models any more** (a model of `links` no longer fronted) is exit 4 as `export-link` today (`the proxy fronts no upstream for …`), nothing written.
- **Idempotent**: the file is written again with a new `written`; its other fields are the same when nothing changed, and the output says `link file unchanged except its date`. The key stays in the state `secrets` and `files` as for `export-link`.
- **Why the generation is kept.** The link scripts of that generation accept the file, so **a change by hand on the engine VM followed by `--refresh` is reconciled with the web VM by the link script too**, for an administrator who has the folder; [`relink`](#4-easy-cs-ai-relink) is for the one who has not, or whose generation is another.
- **`install proxy nginx` does not refresh it** (no hidden side effect on a secret file), but **warns**: when a link file exists and the install changed the `server-name`, the certificate or the key, a `WARN` says `the link file of this VM is stale: run component proxy nginx export-link --refresh`. Proposed; see [open questions](#open-questions) for making it automatic.
- **Test.** bats (`nginx.bats`): `vm`, `generation`, `links` kept and the rest recomputed after a rotated key, a new `--server-name` (the certificate is renewed, `certificate_names` and the URLs follow) and a new certificate, no file (4), several files without a path (2), `--refresh` with `--links` (2), a model no longer fronted (4, file untouched), the mode and the state `files`, the warning of `install`.

## 4. `easy-cs-ai relink`

```text
easy-cs-ai relink <link-file>... [--chat-interface <name>] [--host <engine-vm>=<host>]... [--endpoint <name>=<model> [--as <new-name>]]...
                 [--keep-link-files] [--dry-run] [--json]
```

**What it is for.** Make the endpoints that **already exist** on this web VM point to what an engine VM is now (its address, its key, its certificate), from its link file, **with no bundle, no generation and no configuration**. It is [`run-phase link`](spec-cli.md#run-phase) for the repair, a general command (documented for a person), not one of the generated scripts. It runs on the web VM as root.

### What it does

For each link file (copied to this VM by any means, mode 0600 or stricter: a file readable by others is exit 2 with the `chmod 600`, as the link script):

1. **Which endpoints.** Each entry of the file's `links` names an `endpoint` (`<vm>-<engine>-<model>`, written by the generator) and a `model`; the endpoint of that name **must already exist** in the chat interface of this VM (`list-endpoints`). The file's `models` give the model's upstream name and URL path. With `--endpoint <name>=<model>` (repeatable) the command refreshes **those** endpoints instead, matching the model by the file's `models` (for an endpoint added by hand, or whose name the file does not know); a model that two engines of the file both give is exit 2 asking for the engine.
2. **The host.** The link script's rule, unchanged ([spec: several VMs](spec-multi-vm.md#the-link-script)): `--host <engine-vm>=<host>` (it must be a name the certificate of the file covers, checked first), else the `server_name` of the file, else the first of `certificate_names` that answers on the HTTPS port within 5 seconds, verified against the certificate of the file. `<engine-vm>` is the `vm` of the file. For an endpoint selected with `--endpoint` whose file has no `vm` (a lone VM), `--host _=<host>`.
3. **The update.** `add-endpoint <name> <new-url> --model <model> --api-key-file <tmp> --ca-file <tmp>` with the endpoint's current `created_by` kept (`link-script` or none). `<new-url>` is `https://<host>[:<port>]/<upstream>/v1`. The key goes through a temporary file (0600, removed at once), never on a command line.
4. **`--as <new-name>`** (only with exactly one `--endpoint`) renames while it repoints: the new endpoint is declared, then the old one removed, so the chat interface sees **one change** (one recreation of its API container, the move of a model uses it, [below](#5-moving-a-model)). Without it the name stays, even if it names the old VM.
5. **Never creates, never removes.** A link of the file whose endpoint does not exist here is **reported, not created**: creating the first link of a model is the work of the link script of a generation, which knows the configuration. No `--prune` either.
6. **The copy of the link file** is removed when the whole run succeeded, kept with `--keep-link-files`, kept on any failure: the rules, the messages and the failing-removal warning of the [link script](spec-multi-vm.md#the-link-script) hold word for word.

### States

- **Before.** Endpoints `E1…En` on this VM point to the engine VM at `URL1`, with `K1` and the certificate `C1` (secrets in `/etc/easy-cs-ai/secrets/`, the certificate in the bundle of LibreChat). **After.** Each endpoint selected points to `URL2` with `K2` and `C2`; the API container of LibreChat is recreated (once for the run when the implementation can group the calls, else once per endpoint); the other endpoints, the accounts and the web interface are untouched.
- **Idempotent.** The same file again: each endpoint says `unchanged`, the container is not recreated, exit 0.
- **A partial run** updates what it can and lists the rest (endpoint not present here; model absent from the file; no reachable host), exit 4, **every file kept**: same shape as the link script.

### Exit codes and errors

| Code | When |
| ---- | ---- |
| 0 | every selected endpoint is updated or unchanged |
| 1 | an `add-endpoint` failed (the endpoints already done stay done; run again) |
| 2 | no file, not readable, not a link file, `schema_version` unknown, mode too open, `--host` not covered by the certificate (the message lists what it covers), `--as` without exactly one `--endpoint`, unknown option |
| 4 | not root; no chat interface installed or healthy (or `--chat-interface` needed because there are several); **no link of the file has an endpoint here** (the message lists the endpoints this VM has and the names the file gives); a model absent from the file; no host answers (names `--host`) |

- No check of the **generation**: it belongs to the scripts, an endpoint is identified by its name. It is **not** a way to apply another generation: a link file that names an engine VM under another name (the configuration changed) finds no endpoint here and exits 4, whose message points to the link script of the new generation.
- **`--json`**: the [result document](spec-capabilities.md#result-of-the-changing-commands), steps `add-endpoint <name>` with `unchanged` or `updated`, no key.
- **`--dry-run`** prints the plan (`relink <endpoint>: <old url> -> <new url>`, key and certificate `changed|same`) and changes nothing; it reads the files, never connects.

### The tasks it closes

| Task | Sequence |
| ---- | -------- |
| **Replace an engine VM** (same name, same address or another) | Install the new VM from the **same** install script (or `apply`), which writes its link file and its models; copy the file to the web VM; `easy-cs-ai relink <file> [--host <engine-vm>=<address>]`. The old VM is then deleted. |
| **Rotate the key** | On the engine VM: `rotate-key` (rewrites the link file); copy the file; on each web VM: `relink <file>`. |
| **New `--server-name`** of an engine VM | `install proxy nginx` with all its options and the new name (the certificate is renewed), `export-link --refresh`, copy, `relink`. |
| **New certificate** (renewed, provided) | `export-link --refresh`, copy, `relink`. |

An **engine VM with another name** (or a model on another engine) is a change of configuration: new generation, [link script with `--prune`](spec-multi-vm.md#the-link-script).

- **Test.** bats (`cli_phase.bats` or a new `cli_relink.bats`, fake components): an endpoint repointed (url, key, certificate), unchanged on a second run (no container recreation), the host rule (server name, covered names, `--host` accepted and refused), `--endpoint` for an endpoint added by hand, `--as` (one change), a link whose endpoint does not exist (reported, not created, exit 4), the model absent from the file, a mode too open, a file of another generation **accepted**, several VMs' files, a partial run and the files kept, the copy removed or kept, no key in the output or on a command line (the fake `add-endpoint` records its arguments). Scenario (`multi-vm.sh`, steps `replace` and `rotate`): a replaced engine VM and a rotated key are relinked with no new generation and the web VM answers through LibreChat.
- **Docs.** [`spec-cli.md`](spec-cli.md#command-line) (the command table), [`cli-commands.md`](cli-commands.md), the help tree and `guide.txt` (a program never runs it unprompted: it moves a secret), [maintenance](maintenance.md).

## 5. Moving a model

**Decision proposed: no command moves a model.** The supported sequence is a change of configuration, using commands that exist, plus one guard.

Why not a command (`move <model> --from <vm> --to <vm>`, or `relink` creating endpoints): moving a model changes **which engine holds it**, and `models` and `links` of the configuration say it. A command that moves it on the VMs would make them disagree with the file, and the next run of the **old** install script (idempotent, it re-adds what its slice names) would put the model back on the old VM. The editor already does the work on the file (`m <vm>` moves a model, `l` shows it elsewhere).

### The sequence, to document and to run once

Move `llama3.2:3b` from the engine VM `a` to the engine VM `b`, shown in the web VM `w`:

| # | Where | What | State after |
| - | ----- | ---- | ----------- |
| 1 | the administrator's machine | `easy-cs-ai config edit <file>`: take the model out of `a` (`m a`), add it to `b` (`m b`), say it is shown in `w` (`l`); then `easy-cs-ai script <file>` | a new folder (generation); nothing touched on the VMs |
| 2 | VM `b` | its `easy-cs-ai-1-install-b.sh` (or `apply`): downloads and adds the model, fronts it, writes `link-b.json` | the model on `a` **and** `b` |
| 3 | VM `w` | copy `link-b.json`, then `easy-cs-ai-2-link-w.sh --prune link-b.json` (and the file of every other engine VM the link script reads from) | endpoint `b-ollama-llama3.2-3b` created, the endpoint `a-ollama-llama3.2-3b` created by a link script removed; the chat shows the model from `b` |
| 4 | VM `a` | `easy-cs-ai remove llama3.2:3b` | the model is gone from `a` |
| 5 | VM `a` | run `easy-cs-ai-1-install-a.sh` of the new generation (idempotent), which rewrites its link file without the model; it removes nothing | the link file of `a` is true |

- **The order matters and is the point of the sequence**: the model is **added where it goes (2) and shown there (3) before it is removed (4)**, so the chat is never without it. Step 4 last is also the only step that destroys data, and it is the one the administrator types.
- **`apply --prune` is not the way to do step 4**: the install script runs `apply` without `--prune` (it never removes), and `apply --prune` also uninstalls the components the file does not name. `remove` removes exactly one model.
- **Step 3 without a link script** (the folder is gone): [`relink --endpoint a-ollama-llama3.2-3b=llama3.2:3b --as b-ollama-llama3.2-3b link-b.json`](#4-easy-cs-ai-relink) repoints and renames the endpoint in one change. **The configuration must still be edited** (step 1), or the next generation will bring the model back to `a`; the command does not check it, and the page says so.

### The guard in `remove`

Today `remove` unlinks the chat interface and the proxy **of this VM** and says that other VMs' endpoints stay ([maintenance](maintenance.md#remove-a-model)). **Proposed:** when a link file of this VM names the model (`/var/lib/easy-cs-ai/link-<vm>.json`, `links` and `models`), `remove` prints, **before** removing, a warning that names the endpoints to take care of on other VMs:

```text
[WARN] llama3.2:3b is shown by other VMs: the endpoint a-ollama-llama3.2-3b of the VM w stops answering once it is removed.
       Link the model elsewhere first (see the move of a model), or unlink it there: easy-cs-ai component chat-interface librechat remove-endpoint a-ollama-llama3.2-3b
```

It does not stop and does not prompt (the CLI never prompts, [exit codes](spec-cli.md#exit-codes) unchanged), and is absent from `--json` except as a `warnings` entry (`model_linked_elsewhere`, with the `endpoints`). A model absent from the link file gets no warning. The file may be stale (written before the link was configured): the warning says what the file knows. Tests: bats (`cli_models.bats`): the warning with a link file naming the model, none without a file or for another model, the exit code and the removal unchanged.

- **Test of the sequence.** Scenario `multi-vm.sh`, new step `move`: it needs **two engine VMs** and a web VM, so it runs on the three-VM form of the scenario that [rc4](rc4.md#decisions-of-the-review) reduced for the exit criteria; the step is marked as such. Steps 2 to 4 above, then the conversation through LibreChat is answered by `b`, `a` no longer lists the model, and a second run changes nothing.

## Open questions

**Settled by the developer on 2026-12-05: every recommendation below is accepted** (1 keep both `relink` and `--refresh`, 2 no grace period, 3 warn only, 4 root, 5 group the container recreation if cheap, 6 keep `--endpoint` and `--as`, 7 out of scope). The spec is approved as a whole.

1. **Is `relink` worth it, or is `export-link --refresh` enough?** With `--refresh` keeping the generation, the link script of the same generation already reconciles a web VM, for an administrator who still has the folder. `relink` serves the one who has not, and the repair of a hand-added endpoint. **Recommended: keep both**, `relink` being a thin command over code the link script already has (the host, the update), but accept `--refresh` alone if the scope of rc4 must shrink.
2. **Grace period for the old key.** `rotate-key` refuses the old key at once. A `--keep-old <duration>` (two keys in the key map until the time passes) would remove the outage between the rotation and the relink, at the price of a second secret, a timer to clean it and a rule for what a restart does. **Recommended: not in rc4**; the outage is documented, the administrator rotates when it is acceptable.
3. **Should `install proxy nginx` refresh the link file by itself** when its key, certificate or server name changes? **Recommended: no, warn** ([§3](#3-component-proxy-nginx-export-link---refresh)): the install does not write secret files it did not write before. If wanted, it is a flag (`--refresh-link`), not the default.
4. **`show-certificate` without root?** A certificate is public, and `status` shows its names; reading it as a user would need the files readable by users. **Recommended: root**, like the other actions of the proxy; revisit when a non-root use appears.
5. **One recreation of the API container for several endpoints.** `add-endpoint` recreates the container for each call; `relink` of N models would recreate it N times. The commands could take the endpoints together. **Recommended: do it if cheap in `librechat.sh`, else accept N recreations** (the link script has the same cost today).
6. **`--endpoint` for hand-added endpoints**: is it worth its two forms (`=<model>`, `--as`)? Only the move without a link script needs `--as`. **Recommended: keep `--endpoint`, keep `--as` for the move**; both are removable without touching the rest.
7. **Rotation of the key of the other components** (the database password of LibreChat, the secrets of another engine): out of scope here, which is the API key of the proxy only.

## Definition of done

- Every command of this spec has its `describe` entry (`show-certificate`, `rotate-key`, `--refresh`), its `--help`, its row in the command table or the contract, and its bats tests as listed in each section, `shellcheck` clean.
- The scenario `multi-vm.sh` has the steps `rotate` (401 of the old key, 200 of the new, the web VM answering after `relink`), `replace` (an engine VM replaced, `relink` with no new generation) and `move`, **run on VMs** before the rc4 tag ([exit criteria](rc4.md#exit-criteria), 4); until then [maintenance](maintenance.md) says **not run on a VM** for each.
- [maintenance](maintenance.md) replaces the paragraph "Replace the engine VM, move a model" by the sequences above, and the three gap rows of the page by the commands; [TODO.md](../TODO.md) loses the matching lines; the `Status` of this spec and the [roadmap](../README.md#roadmap) follow.
