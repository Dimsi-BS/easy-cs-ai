# Spec: delivering the scripts of a generation (`easy-cs-ai deliver`)

[← Back to docs](README.md)

**Status:** accepted (developer, 2026-12-11), **implemented and unit-tested with a fake `ssh`, `scp`, `ssh-keyscan`, `ssh-keygen`, `systemd-run` and `systemctl`** (`vm_script/lib/deliver.sh`, `tests/unit/deliver.bats`), **run on two libvirt VMs on 2026-12-30** ([first real run](#first-run-on-vms-2026-12-30)); what is left is listed in [TODO](../TODO.md#delivery-shared-by-the-cloudstack-and-kvm-integrations) (the points to verify on a real VM, among them those of the detached run; the scenario `multi-vm.sh` through a hosts document). The decisions below were settled with the developer on 2026-12-05, in the specification of the first CloudStack integration, and are moved here unchanged so that the **two integrations that use `deliver` (CloudStack through its API, KVM through libvirt) point to one place**. The work of this subject is done on the branch `kvm-cloudstack-integration`, so that rc4 is not disturbed.

## Purpose

Today the administrator copies each phase 1 script to its VM and runs it, carries the link files from the engine VMs to the chat-interface VMs and runs the phase 2 scripts ([several VMs](several-vms.md)). `deliver` does exactly that, **by SSH, to machines that already exist**, and knows nothing about any cloud or hypervisor:

```text
integration (cloudstack, kvm)            deliver
 creates the VMs, finds their addresses ─► hosts document ─► phase 1 on every VM (parallel)
                                                          ─► carry the link files, phase 2
 marks each VM with what deliver reports ◄─ its --json
```

An integration is **the creation of the VMs, followed by one call to `deliver`**; what is specific to a cloud (API, libvirt, tags, marks) stays in the integration, what is common is written once, here.

## Decisions

1. **Host keys: trust on first use, or a fingerprint when the administrator has one.** Without a fingerprint, the key seen the first time is remembered in a `known_hosts` of the tool and a changed key is refused. With an optional `host_key_fingerprint` for a VM in the hosts document, the first key is accepted only if it matches ([below](#rules-of-the-connection), decision 7).
2. **Phase 2 is automated**, the API key of an engine VM transiting through a private temporary folder of the administrator's machine ([phase 2](#phase-2)).
3. **The SSH delivery is a command of its own**, `easy-cs-ai deliver`, because more than one integration uses it.
4. **One way to deliver a script**: `scp` and `ssh`, as root, for phase 1 and phase 2 alike. **No user-data, no cloud-init to run a script**: a phase 2 script has to be delivered by SSH anyway, so phase 1 uses the same way instead of a second one. Cloud-init, where an integration uses it, only gives the VM its name, its user and the administrator's public key.
5. **No secret in what is written.** The scripts hold none; the only secret in motion is the API key of an engine VM in phase 2, which never leaves the private temporary folder and is never printed.
6. **Who builds the hosts document: only the format is shared** (settled with the developer, 2026-12-05). `cloudstack` and `kvm` each build their own document, since the sources of the addresses have nothing in common; `deliver` provides a function that validates the format.
7. **An optional host key fingerprint per VM is part of the first version** (settled with the developer, 2026-12-11; it was first left to a later step, 2026-12-05). It is optional: without it, trust on first use (decision 1) is unchanged. It closes the window of the first connection for an administrator who can read the fingerprint out of band ([rules of the connection](#rules-of-the-connection)).

## The command

```text
easy-cs-ai deliver <config> --hosts <hosts-file> [--generation <folder>] [--phase 1|2] [--only <vm>]... [--timeout-s <s>] [--yes]
```

It runs **the scripts of a generation on machines it reaches by SSH**. It takes the configuration (and reads the existing generation named by `--generation`, so that what is run is what the administrator reviewed, or without it generates a new one in the current folder), and a **hosts document** that says where each VM of the configuration is.

### The hosts document

```json
{
  "schema_version": 1,
  "ssh": { "user": "ubuntu", "identity_file": "~/.ssh/ops-key", "port": 22 },
  "vms": {
    "engine": { "address": "10.0.0.11", "host_key_fingerprint": "SHA256:Zk3mQ0o1l5q8n2X7r9tVbYd4cHjUeWfA6sLpGxN1iR0" },
    "web":    { "address": "203.0.113.20", "ssh_port": 2222 }
  }
}
```

An integration builds this document from its own target file and from the addresses its cloud or hypervisor reports; `deliver` reads it and nothing else about the target. A VM of the configuration missing from it is exit 2, an unknown one a warning. `ssh_port` of a VM overrides the one of `ssh`. `host_key_fingerprint` is optional, per VM: the SHA-256 fingerprint of the host key in the form `ssh-keygen -lf` prints (`SHA256:` followed by the base64 hash); any other form is exit 2. It holds no secret. Where it comes from, and whether an integration fills it, is up to the integration and its target file; `deliver` only reads it.

### What it does

`--phase` restricts it to one phase, `--only` to some VMs; without them it does phase 1 everywhere, then phase 2. `--dry-run` prints what it would copy and run. Like the other commands it accepts `--json` ([rule](decision-json-output-rule.md)).

For each VM and each phase, it does what a person does today, and nothing more:

1. **Wait for SSH**: `ssh` with a short connect timeout, retried until the VM answers or `--timeout-s` (exit 4, naming the VM, its address and the port to open).
2. **Copy** the script (`scp`) into the fixed private folder of the phase, `/tmp/easy-cs-ai-deliver/phase<N>` (`0700`, created by the command), unless the VM already holds a run of it ([below](#rules-of-the-connection)).
3. **Run it as root** (`sudo`, for a user other than root) **in a transient systemd unit**, followed over SSH ([rules of the connection](#rules-of-the-connection)), with the output streamed to the log of the VM (`<generation folder>/logs/<phase>-<vm>.log`, mode `0600`) and the exit code of the script kept. The scripts are re-runnable and print the `[LEVEL]` logs and the failure block described in [spec: several VMs](spec-multi-vm.md#when-a-script-fails), which the command shows as they are.
4. **Remove** the folder of the run, with the copied script and the unit (it holds no secret, but a stale script is noise).

The VMs of a phase run **in parallel**; the phase 2 of a VM starts once its own phase 1 and those of the engine VMs it reads from have succeeded. A VM that fails does not stop the others: the failure is reported at the end.

### The result

Its `--json` document gives, per VM and phase, `done`, `failed` (with the exit code and the log) or `blocked` (with what it waits for). It is what an integration turns into its progress marks (tags in CloudStack, domain metadata in KVM). **`deliver` keeps no state of its own**: the scripts converge when re-run ([contract](spec-script-contract.md)), so running it again is safe, and the caller decides what not to pass (`--phase`, `--only`). With `--phase 2` it **trusts the caller** that phase 1 is done (it cannot know); inside one run, a phase 2 is `blocked` when the phase 1 it waits for failed in that run.

**Exit codes** from the [contract](spec-script-contract.md#exit-codes): 0 done or nothing to do; 1 a script failed on a VM (its exit code and log are printed as given, **nothing is removed on its own**, the other VMs go on); 2 usage, invalid configuration or hosts document; 4 a VM unreachable, a changed host key, a phase 2 blocked; 5 network error.

### Rules of the connection

- **Host keys** (decision 1). A new VM's host key is not known in advance. The command uses its own `known_hosts` file (`~/.config/easy-cs-ai/known_hosts`), accepts a key the **first** time it sees an address (`StrictHostKeyChecking=accept-new`) and refuses a **changed** key (exit 4, the line to remove). This is trust on first use, said in the plan. An integration that destroys a VM removes its line, so that a VM made again under the same address is not refused.
- **With a fingerprint** (decision 7), for the VMs whose entry has a `host_key_fingerprint`: before the first connection the command reads the keys the VM offers (`ssh-keyscan`, on the VM's port), computes their SHA-256 fingerprints (`ssh-keygen -lf`) and accepts the VM only if **one of them equals** the fingerprint given. It then writes **that key alone** to the `known_hosts` of the tool and connects with `StrictHostKeyChecking=yes`, so no other key is accepted afterwards. If none matches, or if the `known_hosts` already holds another key for that address, the VM is refused (exit 4) and the message gives the fingerprint it saw, the one expected and the line to remove if the VM was really replaced; **nothing is written**, and the other VMs go on. A VM without a fingerprint keeps trust on first use, and the plan says, per VM, which mode applies. The fingerprint is public, so it may appear in the plan, the logs and the `--json`.
- **No password, no agent forwarding.** Authentication is the identity file only, `BatchMode=yes`; nothing is typed.
- **The system `ssh` and `scp`** are used (no library); their options are fixed by the command, and a `ssh_extra_options` list in the hosts document is refused in the first version.
- **Running on a VM does not need the command to stay** (accepted, developer, 2026-12-18, [decision](decision-deliver-detached-run.md); implemented, [as implemented](#the-detached-run-as-implemented), its success path [run on VMs](#first-run-on-vms-2026-12-30)). Each script runs in a **transient systemd unit** (`easy-cs-ai-phase<N>`, started by `sudo systemd-run`, detached) in a fixed folder `/tmp/easy-cs-ai-deliver/phase<N>` (0700, root) that holds the script, `run.log` and `rc`; `deliver` **follows** the log over SSH from an offset and, when the connection drops, reconnects (same wait and `--timeout` as at the start) and goes on. If it cannot, the phase is `failed unreachable` (exit 4) and the install goes on on the VM; the next `deliver` **re-attaches** to the active unit (no second run, so no component lock conflict). The exit code is the script's, read from `rc`. A finished run whose result nobody read is reported and consumed when its script is the same as the one about to be delivered, otherwise discarded. `Ctrl-C` of `deliver` **detaches** (the install goes on; the message says how to re-attach and `systemctl stop easy-cs-ai-phase<N>`). A VM without `systemd-run` or systemd as init is refused before anything is copied (exit 4, with the cause). A single mode: no foreground option. A reboot of the VM ends the unit: the phase is `failed script` (interrupted), to run again.

### Phase 2

For each chat-interface VM that has a link script ([the link script](spec-multi-vm.md#the-link-script)), once its phase 1 and that of the engine VMs it reads from have succeeded:

1. **Fetch** the link file of each engine VM (`/var/lib/easy-cs-ai/link-<vm>.json`, root, `0600`) through `ssh` into a **private temporary folder of the administrator's machine** (mode `0700`, in the runtime directory when there is one), the file itself `0600`.
2. **Copy** them to the chat-interface VM (`scp`, then `chmod 600` there, which the link script requires) and run the link script with `--host <engine-vm>=<address>` when the link file's server name is not enough: the address is the one **the web VM** must use, i.e. the engine VM's address **in the network the two share** as the hosts document gives it, which must be one of the `certificate_names` of the link file (the proxy was installed with the addresses of the machine, [spec: several VMs](spec-multi-vm.md#the-link-script)); if it is not, the command stops for that link and says which name to add, as the link script does.
3. The link script removes its copies on success (its default); **the temporary folder of the administrator's machine is removed by the command at the end in every case** (success, failure, interruption by a trap), and the plan says that the key transits there. Nothing prints a key.

A **phase 2 that cannot be done is reported, not hidden** (`blocked`, exit 4), with what the administrator can still do by hand: it is the [same path as today](several-vms.md).

## What an integration does, and what it does not

| `deliver` | The integration (`cloudstack`, `kvm`) |
| --- | --- |
| Reads the hosts document, nothing about the cloud | Creates the VMs, finds their addresses, builds the hosts document |
| Waits for SSH, copies, runs, fetches and carries the link files | Gives the VM its name, its user and the public key (never a script) |
| Reports `done`, `failed` or `blocked` per VM and phase | Marks each VM with the phase reported successful, and passes only the phases not yet done |
| Removes nothing | Destroys only what it created and marked |
| Keeps the `known_hosts` of the tool | Removes the line of a VM it destroys |

## Tests

- **Unit tests (`bats`)** with a **fake `ssh` and `scp`** (a stub on the `PATH` that records its arguments and runs the script in a sandbox, in the style of `EASY_CS_AI_ROOT`): the hosts document is validated (a missing VM is exit 2); the copied script is the one of the generation, in a `0700` folder, removed after the run; the log is `0600`; a failed script leaves the others going and is reported at the end; phase 2 only after the phase 1 of its VM and of its engine VMs; the link files are `0600`, in a private folder, removed on success, failure and interruption; no key in the output, the logs or the `--json`; a changed host key is refused (exit 4); a fingerprint that matches one key of the VM is accepted and only that key is pinned; a fingerprint that matches none, or a `known_hosts` line with another key, is refused (exit 4) with nothing written and the other VMs going on; a malformed fingerprint is exit 2; a VM without a fingerprint stays on trust on first use; `--phase`, `--only`, `--dry-run`; `--json` documents; exit codes.
- **The detached run** (written; the fake `ssh` has stubs for `systemd-run`, `systemctl` and `chown`, and the real `tail` follows the log of the stub unit): tested: the exit code read from `rc`, a connection lost and re-established with no line lost or doubled, a re-attach to an active unit and no second start, an unread result reported once and consumed, a result of another script discarded, `Ctrl-C` leaving the unit, a VM without systemd refused before any copy, an interrupted run after a reboot.
- **Parity**: the scripts delivered to a VM are byte for byte the ones `script` wrote for it.
- **Integration**: `deliver` needs no cloud at all, so [`tests/integration/multi-vm.sh`](../tests/integration/README.md#the-scenario-of-several-vms-multi-vmsh) (two libvirt VMs) runs its first install and link through it, with a hosts document that gives the addresses of the VMs, which tests the part that matters most before any integration exists ([run on 2026-12-30](#first-run-on-vms-2026-12-30)).

## As implemented

- The code is `vm_script/lib/deliver.sh`, handed over to by the CLI as `script` is. It is run by the command and never sourced by an integration; the one function meant to be reused is `deliver_validate_hosts <file> [<vm>...]` (the validation of the hosts document: exit 2 on any error, the VMs of the document that were not named are printed on stdout, for the warning).
- **The generation.** With `--generation <folder>` the folder must hold `easy-cs-ai-1-install-<vm>.sh` for every VM of the configuration and `easy-cs-ai-2-link-<vm>.sh` for each VM that shows a model of another VM (else exit 2). Without it the command runs `easy-cs-ai script <config> --json --output-in .` and delivers what it wrote; `--package-url`, `--package-version`, `--package-format`, `--package-sha256`, `--package-file` and `--upgrade` are passed to `script` for that case only. Every VM of the configuration must have a name (the hosts document designates the VMs by name).
- **Confirmation.** The plan (per VM: address, port, the mode of the host key, what is copied and run, that the key transits in a private temporary folder) is printed on stderr; `--yes` skips the question, and without a terminal `--yes` is required (exit 2). `--dry-run` connects to nothing and writes nothing.
- **Phases.** The phase 1 of every selected VM starts together; the phase 2 of a VM waits for the result of its own phase 1 and of those of its engine VMs when this run does them (with `--phase 2`, or an engine VM left out by `--only`, the phase 1 is trusted). The address given to the link script as `--host <engine-vm>=<address>` is the `address` of the engine VM in the hosts document, **checked against the `certificate_names` of its link file**: not covered is `blocked`, with the name to add. A link file that cannot be read on the engine VM (phase 1 not done there) is `blocked` too.
- **The result** (`--json`, `schema_version` 1): `{schema_version, command, ok, exit, dry_run, generation, directory, vms, warnings}`; `vms.<vm>` holds `address`, `port`, `host_key` (`fingerprint` or `first-use`), `host_key_fingerprint` when given, and `phases."1"` and `phases."2"`, each `{state}` with `state` one of `done` (`exit_code` 0, `log`), `failed` (`error`: `script` with the `exit_code` of the script and the `log`; `unreachable` or `host_key` with the `message`, `exit_code` 4; `transfer` with the `message`, `exit_code` 5), `blocked` (`waits_for`), `skipped` (`reason`) or `planned` (`--dry-run`). The exit code of the command is 1 when a script failed, else 4 for a VM unreachable, a refused host key or a blocked phase, else 5. An error before any run is `{schema_version, command, ok: false, exit, message}`.
- **Logs** are appended (a header line per run) to `<generation>/logs/<phase>-<vm>.log`, mode 0600, in a folder 0700; the output of each VM is also shown on stderr prefixed with `[<vm>]`.

### The detached run, as implemented

Written 2026-12-18 from [the decision](decision-deliver-detached-run.md), option C, with its six answers (detach on `Ctrl-C`, no `systemd-run` is refused before copying, an unread result of the same script is reported and consumed, `/tmp/easy-cs-ai-deliver/phase<N>`, a single mode). Everything below is **unit-tested with a fake `ssh`, `systemd-run`, `systemctl` and `chown`**; on VMs, only what [the first real run](#first-run-on-vms-2026-12-30) lists has run ([to verify](#to-verify-on-a-real-run), 2).

- **On the VM**, per phase: the folder `/tmp/easy-cs-ai-deliver/phase<N>` (parent folder `0700`, owned by the SSH user, checked with `stat` before use; the phase folder `0700`, `root` once the unit starts) holds the script, the link files (`0600`), `run.sh` (a wrapper written by `deliver`: it runs the script with its arguments and writes the exit code to `rc`, atomically), `sha` (sha-256 of the script) and `run.log` (`0600`, root); the unit is `easy-cs-ai-phase<N>`, started by `sudo systemd-run --quiet --unit=… --remain-after-exit -p User=root -p StandardInput=null -p StandardOutput=append:<folder>/run.log -p StandardError=inherit -p WorkingDirectory=<folder> -- bash <folder>/run.sh`, which returns at once.
- **Before anything is copied**, one command reads what the VM holds (systemd as init and `systemd-run`, the unit's `ActiveState`, `SubState`, `MainPID`, `Result`, `ExecMainStatus`, `sha`, `rc`): no systemd is `failed` with `error: unreachable` (exit 4, the message names the cause; the error name is kept so that an integration that reads `unreachable | host_key | transfer | script` maps it to 4); a unit **running** with the same `sha` is re-attached to; a unit running another script is `blocked` (exit 4, `waits_for` gives the `systemctl stop` command); an ended run (`rc` present, or a folder with no running unit) of the same script is reported and consumed (`rc` absent and no `ExecMainStatus`: `failed script`, exit code 1, `message` "interrupted on the VM"), of another script it is discarded.
- **Following**: `sudo tail -c +<offset+1> -F --pid=<MainPID> run.log`, the offset being the number of bytes already received (kept in a file of the private folder of this machine, so no line is lost or doubled on a reconnection). When `tail` returns, `deliver` looks again at the unit: running, it follows again; ended, it reads the rest of the log (`tail` without `-F`), then the result. When the connection drops, it waits for SSH again (the same `--timeout` as at the start); if it cannot, the phase is `failed unreachable` (exit 4, the message says the install goes on and that `deliver` re-attaches), and a phase 2 that waits for it is `blocked` ("still running there"). Result source: `rc`, then `ExecMainStatus`; the unit's `Result` is added to the `message` when it is not `success`.
- **Logs**: the local log gets a header per run; `re-attached, output replayed from the start` and `result of an earlier run, output replayed from the start` replay the whole `run.log`, so they repeat what an earlier run of `deliver` had already appended.
- **`Ctrl-C` / `TERM`** stop only the following: a message per running phase gives `deliver` again (to re-attach) and `ssh … sudo systemctl stop easy-cs-ai-phase<N>`; the private folder of this machine is removed as before.
- **Not decided, to settle on a real run** (the decision does not say; the code takes the cautious side): a result is matched to the script by the sha-256 of the script **only** (not of the link files of phase 2); a running unit of another script is `blocked` rather than re-attached; a run killed by a signal has no `rc` and its `ExecMainStatus` may not be the signal number; the `--json` `message` is new on a `failed script` (interrupted run, unit result).

## What it relies on

- The [configuration of version 2](spec-config.md) and `script` (the scripts of a generation, per VM, with the folder per generation): implemented.
- `run-phase`, the link file and the link script ([spec: several VMs](spec-multi-vm.md#follow-up-scripts)): implemented; they are delivered as they are. The link script's `--host` and its checks are what the transfer relies on.
- No change to the install scripts.

## Not in this version

- **A bastion** (`ssh -J`, `--jump`): a [later step](#later-steps); until then the administrator's machine reaches the VMs, or the command is run from a machine that does.
- **A user-data mode** (the script run by cloud-init at first boot, for a cloud where SSH is not reachable): not specified; it would be a second delivery of the same scripts and is only worth it if such a cloud is a real case.
- **Creating or finding a VM**, networks, rules, keys: the integrations.
- **A state of its own**: the callers decide what not to pass.

## Later steps

Each a change of its own, after the first real run: a bastion (`--jump`), which a remote hypervisor or a cloud with no public address needs. (The optional host key fingerprint, first listed here, is now in the first version: [decision 7](#decisions).)

## To verify on a real run

In this order, each can change the design:

1. **The SSH user** of the images has `sudo` with no password, and the public key reaches it, on a template of CloudStack and on a cloud image under KVM.
2. **A long install over SSH** (models are downloaded): the detached unit and the re-attachment, the seven points of [the decision](decision-deliver-detached-run.md#to-verify-on-a-real-vm) (exit status, a broken connection in each way, re-attach, the environment of the unit, offsets, Debian 12 and 13, the journal).
3. **The address that the web VM must use** for the engine VM, against the `certificate_names` of its link file, on a shared network and on a NAT network.

## First run on VMs (2026-12-30)

`tests/integration/multi-vm.sh` on two libvirt VMs (Ubuntu 24.04, WSL2), package in the tarball format: **238 passed, 0 failed**.

- **Found and fixed**: a transient unit started without `User=` has **no `HOME`**, and `ollama pull` panics, so the phase 1 of the engine VM failed (exit 5). The unit is now started with `-p User=root`, which sets `HOME`, `USER` and `LOGNAME`.
- **Seen on the VMs**: the phase 1 of two VMs together, then the phase 2 with the link file carried and `--host` given; the run folder and the unit of phase 1 gone afterwards; no key in the logs or the `--json`; a second phase 2 recreates nothing; a passwordless `sudo` on the KVM cloud image; an address of the engine VM covered by its certificate, on a NAT network. In the run that found the defect: a script that fails gives `failed` (exit 5) while the other VM goes on, and the phase 2 that needs its link file is `blocked` (exit 4).
- **Not seen**: a dropped connection, a re-attach, `Ctrl-C`, a reboot during a run, a script killed by a signal, the exit statuses other than 0 and 5, a shared network, a CloudStack template, Debian.

## Open questions

None for now: what stays to learn comes from a real run ([to verify](#to-verify-on-a-real-run)).

## As checked by the integration library

The [common library of the integrations](spec-integration-commands.md) was run against the real `script` and `deliver --dry-run` on 2026-12-18 (no VM, nothing connected; the tests "real script and deliver" of `tests/unit/integration.bats`). What it showed:

- **`deliver --dry-run --json` is a validator.** With a configuration, a hosts document and no `--generation` it validates both (the configuration as `config validate --target fresh`, when the command is run through `easy-cs-ai`), needs no `--yes`, writes nothing and answers `planned` for the phases it would run and `skipped` (with a `reason`) for the others. A refusal is exit 2, the problems one per line on **stderr** (`[ERROR] hosts document: vms.web.ssh_port must be a port number (1-65535)`) and `{ok: false, exit: 2, message}` on stdout: the message is generic (`the hosts document is not valid (see above)`), the detail is on stderr. With `--generation` the folder must also hold the scripts (exit 2 otherwise).
- **Every VM of the configuration must be in the hosts document, even with `--only`** (exit 2, `the VM 'web' of the configuration is missing from the hosts document`). A caller that has no address for a VM yet gives a placeholder for it; `--only` keeps `deliver` from connecting to it.
- **A port is a JSON number**: `"22"` is refused (`ssh.port`, `ssh_port`). A fingerprint is `SHA256:` and 43 base64 characters, the same test as the library's. The library's `plan` and `apply` use this validator for the `ssh` and `vms` fields of the target (a hosts document with a placeholder address for every VM, no `--generation`, before the place is read); only `status` and `destroy`, which build no hosts document, keep a light test of their own.
- **The configuration is checked by `deliver`** (`config validate --target fresh`: exit 2, `<file> is not a valid configuration` in the `message`, the hint on stderr) and by `script`; an integration never needs to call `config validate` itself.
- **The shape of `--json`** read by the library matches: `.vms.<vm>.phases."1"|"2"` with `state` (`planned`; `skipped` + `reason`; `done` + `exit_code` + `log`; `failed` + `error` `script|unreachable|host_key|transfer` + `exit_code` + `log` or `message`; `blocked` + `error: "blocked"` + `exit_code: 4` + `waits_for`). Read from the code and a fake `ssh`, not yet seen from a real run on VMs ([to verify](#to-verify-on-a-real-run)).

