# Spec: the commands of an integration (`plan`, `apply`, `status`, `destroy`)

[← Back to docs](README.md)

**Status:** accepted (developer, 2026-12-11), the code can be written ([AGENTS.md](../AGENTS.md)). **The common library is written and unit-tested** (with the size warning, the two waits of `--timeout-s` and the next steps after an `apply`, accepted 2026-12-18 and implemented in the library) (`vm_script/lib/integration.sh`, `tests/unit/integration.bats`, against a fake integration and a fake `easy-cs-ai`); **`plan` and `apply` find their generation from the marks** (the most recent incomplete one, resumed when the scripts are the same, exit 4 when its folder is gone: `--generation` is refused, `deliver --generation` stays); no integration uses it yet, and the hosts-document validator and the `--json` of `deliver` it relies on are those of `deliver`, still to be merged ([TODO](../TODO.md#delivery-shared-by-the-cloudstack-and-kvm-integrations)). It holds what the **CloudStack integration through its API** (`easy-cs-ai integration cloudstack`) and the **KVM integration** (`easy-cs-ai integration kvm`) have in common, taken from their two specifications, where it was written twice. Each of them keeps what only it does and points here for the rest. The delivery of the scripts is [spec: deliver](spec-deliver.md). The work of this subject is done on the branch `kvm-cloudstack-integration`.

## Purpose

An integration **creates the VMs of a configuration where they must live, then hands them to `deliver`**. It is a command with four verbs, driven by the configuration (cloud-agnostic) and by a **target file** (everything about the place):

```text
configuration (cloud-agnostic) ──script──► phase 1 and phase 2 scripts      (exists)
                                                  │
target file (the place: zone, network, pool, image, sizes, SSH) ─┤
                                                  ▼
 easy-cs-ai integration <name> apply ──► the cloud or hypervisor : create the VMs, mark them
                                ──► deliver : phase 1 on every VM, carry the link files, phase 2
```

A new integration (another cloud, another hypervisor) is the part of this table that is left to it, and nothing else.

## Principles

1. **The configuration stays cloud-agnostic.** Nothing about the place enters the file of [spec: config](spec-config.md). The target file holds it. The same configuration can be given to any integration.
2. **One way to deliver a script**: [`deliver`](spec-deliver.md). The integration never runs a script in a VM by its own means (no user-data, no cloud-init script); where it uses cloud-init, it only gives the VM its name, its user and the administrator's public key.
3. **Plan, then apply.** `plan` reads the place and changes nothing, in the place or on a VM. `apply` shows the same plan and asks for confirmation (`--yes` to skip it for a program).
4. **A read of the state before any write.** The command lists what exists and what the target names, and refuses a missing or ambiguous reference before creating anything.
5. **Idempotent and resumable.** `apply` creates only the VMs that are missing and runs only the phases that are not done for the generation (found by the [marks](#marks)). A re-run after a failure at any step doubles nothing, **provided it runs the same generation**, which `apply` finds by itself from the marks ([below](#the-generation)). The scripts themselves converge when re-run ([contract](spec-script-contract.md)).
6. **Only what it created, and it marks it.** `status` and `destroy` list and touch **only** resources that carry the topology mark. A resource made by hand is never changed, even with the same name: that is an error (exit 2), not an adoption.
7. **No secret in what it writes.** The target file, the plan, the logs, the marks and the seed hold none. The credentials of the place (an API key, a user of the `libvirt` group) are read where they are and never copied. The only secret in motion is the API key of an engine VM in phase 2, which `deliver` carries ([decision 5 of spec: deliver](spec-deliver.md#decisions)).

## Commands

An integration is a value of the command `integration`, never a command of the root ([decision](decision-integration-command.md)). `<name>` is `cloudstack`, `kvm`, or a later one:

```text
easy-cs-ai integration <name> plan    <config> --target <target-file>
easy-cs-ai integration <name> apply   <config> --target <target-file> [--yes] [--create-only]
easy-cs-ai integration <name> status  <config> --target <target-file>
easy-cs-ai integration <name> destroy <config> --target <target-file> [--yes]
```

All accept `--json` and `--dry-run` like the other commands ([rule](decision-json-output-rule.md)); `plan` is the dry run of `apply`. An integration may add options of its own (`--expunge`, `--delete-disks`, ...), listed in its specification.

- **`plan`** validates the configuration (the validation of `script`, exit 2 on an error), finds [the generation](#the-generation) it would run (or generates the scripts in a temporary folder), reads the place and prints: the checks of the place, and per VM what it would be made of and the steps (create, phase 1, phase 2) as *done*, *to do* or *blocked*. It lists what it does not create and the administrator must (the ports to open, a network). It warns when a VM is smaller than the [`resources`](spec-config.md#resources) of the configuration (the recommended VM of [model fit](spec-model-fit.md)), and never blocks on a size. **The library compares** (decided 2026-12-18, [decision](decision-integration-open-points.md#1-the-warning-when-a-vm-is-smaller-than-its-resources)): the integration only says what size the place will give, through the optional hook `<int>_size <vm> <entry-json>`, which prints `{ "vcpus", "memory_mb", "disk_gb" }` (a field left out when unknown). A field is compared only when `resources` and the hook both give it, and **strictly smaller** warns, with no tolerance; an unknown figure gives one line `size of <vm> not checked: <field> unknown`, never silence; `gpu_memory_gb` is not compared (one line says the administrator checks it). The warnings are in the text of `plan`, again before the confirmation of `apply`, and as a `warnings` array of the `--json` document (`{ vm, field, have, wanted }`); they change no exit code.
- **`apply`** does `plan`, asks for confirmation, then:
  1. **Prepare** what the creation needs (nothing in CloudStack; the base image in KVM).
  2. **Create** the VMs that are missing, in the order of the configuration, and **mark** them.
  3. **Deliver**: builds the [hosts document](spec-deliver.md#the-hosts-document) from the `ssh` section and the `vms` entries of the target and the addresses the place reports (read again once the VM runs, waiting up to `--timeout-s`, in seconds, for the address and again for SSH), and runs `deliver` for the phases not yet done according to the marks ([below](#what-apply-asks-of-deliver)).
  4. **Mark** each VM with the phase that `deliver` reports successful for it (its `--json`).
  5. Prints the [next steps](spec-multi-vm.md#next-steps) that remain (none when everything succeeded), as `script` does, and, after a failure, says that the same command resumes. **The remaining steps are those not done, read from the marks** (decided 2026-12-18, [decision](decision-integration-open-points.md#3-the-next-steps-after-an-apply)): `run-install` is done when phase 1 of its VM is marked, `copy-link-file` and `run-link` when phase 2 of the chat-interface VM is marked; `allow-network` stays **until phase 2 of the chat-interface VM of its pair has succeeded** (it could not succeed with the port closed). They are the objects of `next_steps` (same `id`, `vm_ref`, `link`, `text`, the shared title and numbering), taken from the generation, and are the `next_steps` key of the `--json` document of `apply`. `plan` keeps listing what the administrator must do before.

  `--create-only` stops after step 2 (the VMs exist, nothing runs on them); `apply` has no `--only` (removed 2026-12-18: the marks already make a re-run do only what is left, and a subset of a topology leaves it half linked; `deliver --only` stays, on VMs that exist, and is what `apply` itself uses). `apply` itself decides what is *blocked* ([below](#what-apply-asks-of-deliver)).
- **`status`** lists the VMs of the topology (name, state as the place reports it, address, size), what is missing, and the progress marks. It says what the place knows and **does not look inside a VM** (`easy-cs-ai status` on the VM, or `ssh`, stays the way).
- **`destroy`** lists the marked VMs, asks, then removes them and the `known_hosts` line of each ([host keys](spec-deliver.md#rules-of-the-connection)): the line of the address and port the place still reports; for a VM it no longer gives one (stopped, lease gone), the command prints the line to remove by hand (a warning, not an error). `status` and `destroy` take **every resource carrying the topology mark** of the target, **including a VM that the configuration no longer names**, listed apart (*not in the configuration*): it is ours by its mark. **What happens to the disks is the integration's decision**, stated in the listing so that the administrator knows what remains: models and accounts live on them. It touches **only marked resources**.

### The generation

Each `script` run writes a **new generation** (a folder named by date and time, [the names](spec-multi-vm.md#names)), and the generation is what the marks record. `plan` and `apply` have **no option to name one** (developer, 2026-12-18: `--generation` was superfluous there): they find it from the marks, so that a re-run neither becomes an update by accident nor needs the administrator to remember a folder.

- **Two subjects, two sets of options** (settled with the developer, 2026-12-11). **Writing the scripts** is `script` alone: `--output-in <parent>` is the **parent** folder where a new generation is written (default `.`), `--output-as <folder>` is the **folder of the generation itself** (its name is the identifier of the generation); they are exclusive (exit 2) and replace `--output` ([TODO](../TODO.md)). **Running scripts that were reviewed** is [`deliver --generation <folder>`](spec-deliver.md#the-command), which stays: it takes the folder, nothing is generated.
- **Which generation `apply` runs.** It reads the marks of the topology and takes the **most recent generation that is not complete**, one named by a `phase1` or `phase2` mark of some VM while another VM of the configuration lacks the mark of the same generation for a phase it has (a VM with no link script has no `phase2`). The folder is looked for **by its identifier in the current folder**. It is **resumed** only if the scripts that `script` would write now from the configuration are **the same** as the ones in the folder (the identifier and the date apart), so that a configuration edited after a failure is not run with the old scripts. Otherwise, and when no generation is incomplete (nothing was run, or everything is), `apply` does what `easy-cs-ai script <config> --output-in .` does (a new folder `easy-cs-ai-<date-time>` in the current folder, named by the clock, never an existing one), and runs it: that is the [update path](#marks), strict on purpose.
- **A generation whose folder is gone** (an incomplete one named by the marks, not found) is exit 4 with the identifier and the folder it looked in: `apply` does not guess a replacement, since the VMs already run its scripts. Removing its marks by hand ([marks](#marks)) makes the next run a new generation.
- **`plan` says which of the two it would do**: *resume `<identifier>`* or *new generation*, and prints the identifier in both cases (a new one is a temporary folder for the plan, which `apply` will write again). `apply` prints the identifier of its generation in the plan and its logs, those of `deliver`, are in its folder.
- **The administrator who wants to run exactly what was reviewed** writes the scripts with `script`, reads them, and runs them with [`deliver --generation`](spec-deliver.md#the-command) (on VMs that exist, or on the ones `apply --create-only` created). `apply` itself reviews the plan, not the scripts, and runs the generation it prints.

### What `apply` asks of `deliver`

`deliver` keeps no state ([spec: deliver](spec-deliver.md#the-result)): **`apply` decides from the marks and from the result of its own run** what is to do and what is blocked. It calls `deliver --yes --generation <folder>` once per phase: phase 1 with `--only` the VMs that exist and have no `phase1` mark for the generation, then phase 2 with `--only` the VMs with no `phase2` mark whose own phase 1 and those of the engine VMs they read from are marked or just succeeded; a VM whose prerequisites are not met is *blocked* (never passed to `deliver`), and so is a VM that failed to be created or has no address. `apply` has asked for the confirmation, so `deliver` is not asked again.

- **A VM that cannot be created** does not stop the others; `deliver` runs on the VMs that exist, and the phases of the failed one are *blocked* (exit 1).
- **A VM with no address** after the wait is *blocked* (exit 4), left out of `--only`; the others go on. It stays in the hosts document, with a placeholder address (`192.0.2.1`): `deliver` exits 2 for a configuration whose VM is missing from the document, even with `--only`, so leaving it out would deliver nothing to the others. The placeholder is never contacted. A phase 2 whose engine VM has no address at that time is *blocked* (exit 4) for the same reason: `deliver` would wait on the placeholder.
- **A mark that cannot be written** after a success is reported and does not fail the VM: the phase is run again next time, which the scripts allow.

### Exit codes

From the [contract](spec-script-contract.md#exit-codes), the same for every integration:

| Code | Meaning |
| --- | --- |
| 0 | Done, or nothing to do |
| 1 | An operation of the place or a script on a VM failed. The error, or the exit code and the log of the script, are printed as given; **nothing is removed on its own**; the other VMs go on and the failure is reported at the end, with every failed VM and its exit code in `--json` |
| 2 | Usage, invalid configuration or target (a malformed fingerprint, a credential in the file), an ambiguous reference, a resource of that name that is not ours |
| 4 | A precondition not met: a name of the target not found, no room, a VM with no address or unreachable by SSH, a host key refused (changed, or not the fingerprint given), a phase 2 whose phase 1 failed, a tool missing |
| 5 | The place is unreachable or refuses the credentials |

When several kinds happen in one run, the code is that of the **most serious problem**; the rule is kept loose on purpose, since programs read the exit code and people read the report: `--json` lists every failed or blocked VM with its own cause. The exit codes of `deliver` are mapped as they are (its 1 is 1, its 4 is 4).

## The target file

JSON, `schema_version` 1, written by hand and kept next to the configuration. It names things; the command checks them against the place. What every integration reads:

| Field | Meaning |
| --- | --- |
| `topology` | The name of the topology (the shape of a [VM name](spec-config.md#vms)). The name is in the mark |
| `name_prefix` | Optional: the prefix of the name the place gives to every VM it creates (letters, digits and hyphens). **Default `ecsai`**; an empty string turns it off. A VM is named `<name_prefix>-<topology>-<vm>` (`ecsai-chat-prod-engine`), the whole name being at most 63 characters, validated before anything is created (exit 2). The prefix tells a VM of the tool from one made by hand and makes a clash less likely; **it is not a mark**: no resource is ever recognised, adopted or touched because its name starts with the prefix, only because it carries [the marks](#marks) (decision of 2026-12-11, [principle 6](#principles)). The `topology` and `vm` marks hold the names of the configuration, without the prefix |
| `ssh` | `user` (the user the image creates: `ubuntu`, `debian`, `root`; `sudo` without a password when it is not `root`), `identity_file` (**a path** to a private key, never its content; `~` is expanded, a relative path is relative to the target file; the command does not generate keys), `port` (optional), `wait_s` (optional, default 300: how long the command waits **for each of two steps**, the address of a new VM then its SSH (so a new VM may wait up to twice the value), overridden by `--timeout-s`; decided 2026-12-18, the unit is in every name and message: seconds; decided 2026-12-18, the lease of a libvirt network was measured at about 60 s). It is the `ssh` section of the [hosts document](spec-deliver.md#the-hosts-document) |
| `vm_defaults` | The values of a VM that does not give its own (never `address` nor `host_key_fingerprint`, which belong to one machine: exit 2). A target that still has the former key `defaults` is refused (exit 2, the message names `vm_defaults`) rather than ignored |
| `vms.<name>` | One entry per VM of the configuration (**a missing entry is an error, an unknown one a warning**); its fields override `vm_defaults`. **The size of a VM is not asked of the target by default**: it comes from the [`resources`](spec-config.md#resources) of the VM in the configuration (the recommended VM), and a size written in `vms.<name>` (`vcpus`, `memory_mb`, `disk_gb` for KVM, the offering for CloudStack) **wins** over it, for a place that cannot give that size or an administrator who wants another; `vm_defaults` is only the fallback for what the configuration does not give (for KVM it must be complete, see [spec: KVM](spec-kvm.md#the-target-file)). Common fields, passed as they are to the hosts document: `address` (the address to use when it is not the one the place reports), `ssh_port` (overrides `ssh.port`) and `host_key_fingerprint` (optional, the SHA-256 fingerprint of the VM's host key, [format and rules](spec-deliver.md#the-hosts-document)) |

`plan` and `apply` validate the `ssh` section and the `vms` fields (every fingerprint, `ssh.port`, `ssh_port`, which are JSON numbers) by asking `deliver` to validate a hosts document built from the target, with a placeholder address for every VM and no `--generation` (exit 2, before the place is read and before anything is created; the message names the target file). `status` and `destroy` build no hosts document: they keep a light test of the same fields (same rules, a port written as a string is refused) and need no `deliver`. The target file is the only source of a fingerprint in this version: **neither integration fills it by itself**, since neither the ACS API nor libvirt gives a host key out of band, so it serves a VM that already exists (a re-run, a VM of the administrator's) or an image whose host key is known. Reading it from the console of a new VM at its first boot is a possible later step of each integration, to verify. A value written in the target always wins.

The rest (zone, offering, template, network and endpoint for CloudStack; network, pool, image and sizes for KVM) is in the specification of the integration. **No credential in this file**: a key named `apikey`, `secretkey`, `password`, `token` or `secret`, or an `identity_file` that holds a private key instead of a path, is refused (exit 2), not ignored; an integration adds the names of its own.

## Marks

The place keeps, on each VM it made, the marks below: **tags** in CloudStack (`easy-cs-ai.<key>`, those of the [page spec](spec-cloudstack.md#tags) plus the progress ones), **domain metadata** in KVM.

| Key | Value |
| --- | --- |
| `topology` | The name of the topology |
| `vm` | The name of the VM in the configuration |
| `version` | The version of the package the scripts pin |
| `phase1` | The identifier of the [generation](spec-multi-vm.md#names) whose phase 1 script ran successfully on the VM |
| `phase2` | The same for the link script, on a chat-interface VM |

A mark holds no secret. A new generation (the scripts were regenerated) has another identifier, so `apply` runs the new scripts: that is the update path of a topology ([spec: update](spec-update.md)) and it is **strict on purpose**, as the link script already is. The marks make a re-run cheap; **removing a mark by hand** makes the command run the phase again, which the scripts allow (they converge). **A resource without the topology mark is not part of the topology.** The configuration is not stored in the place: the file stays with the administrator.

## What an integration provides

| The part of an integration | CloudStack | KVM |
| --- | --- | --- |
| Credentials, connection | An API key pair, requests signed by the tool | The libvirt of the machine it runs on (`qemu:///system`) |
| Check and resolve | Zone, offering, template, network, key pair, by name | KVM, network, pool, free room, image |
| Find existing | The group and the tag | The domain and its metadata |
| Create a VM | `deployVirtualMachine`, then the tags | Disk, seed, `virt-install`, metadata |
| Address | The NIC as the API reports it | `virsh domifaddr` |
| Reaching the VMs | A public address and a rule for port 22 are the administrator's | Direct, on the virtual network |
| Disks on `destroy` | Kept unless `--delete-data-disks` | Kept unless `--delete-disks` |

## Tests

Common to every integration, with a **fake of the place** (a local HTTP server answering from files for CloudStack, stubs of `virsh`, `virt-install`, `qemu-img` and `xorriso` for KVM) and the fake `ssh` and `scp` of [`deliver`](spec-deliver.md#tests): the plan lists exactly what is created and run and nothing that exists; nothing changes before confirmation; a re-run after a failure at each step does only what is missing; a failed step removes nothing and the other VMs go on; a resource without the mark is never touched, nor destroyed; the marks are written from the result of `deliver` and read again; `--create-only`; a missing reference or tool is refused before any write; no secret in the requests, the plan, the logs or the marks; `--json` documents; exit codes. **Parity**: the scripts delivered to a VM are byte for byte the ones `script` wrote for it.

### The contract as written in the library

Details the specification left to the code, written in the header of `vm_script/lib/integration.sh` and tested with a fake integration: an integration is given to `integration_main <integration> <verb> <args>` and provides `<int>_check <target>` (prints `ok <text>` / `fail <text>`, exits with the code to use), `<int>_find <topology> [<name>...]` (prints `ours<TAB>vm<TAB>state<TAB>id`, and `foreign<TAB>name` for a given name that exists without the mark), `<int>_create <topology> <vm> <name> <entry-json>` (prints the id), `<int>_address <id>`, `<int>_mark_write <id> <key> <value>`, `<int>_mark_read <id>` (`key=value` lines), `<int>_destroy <id> <vm>`, and optionally `_secret_keys`, `_notes`, `_size <vm> <entry-json>` (the size the place gives, as JSON, for the [size warning](#commands)), `_destroy_note`, `_parse_option`. The `warnings` of the `--json` documents are objects `{ kind, text }` (`warning`), with `vm`, `field`, `have` and `wanted` for those about a size (`size_smaller`, `size_unknown`, `size_not_checked`, `gpu_memory_not_checked`); an `apply` document also has `next_steps` (the objects of `script --json` that remain, `[]` when none). In the `--json` documents `steps` holds `create`, `phase1` and `phase2` as strings (`done`, `to do`, `blocked`, `failed`; `phase2` is `null` for a VM with no link script) and the causes are in a sibling `causes` object; `failures` lists the failed steps with their exit code. A phase 2 blocked because a phase 1 failed is exit 4 (the table above); blocked because a creation failed stays exit 1. The precedence of the exit codes, from the most to the least serious, is 5, 2, 4, 1. `status` has no generation, so any `phase1` or `phase2` mark counts as progress there. A declined confirmation is exit 1, and `--json` needs `--yes` (it cannot ask).

**Optional hooks added with `kvm`** (accepted, developer, 2026-12-30), for what an integration must do beyond the loop: `<int>_usage` (its options in `--help`), `<int>_precheck` (the checks that need to know which VMs exist and which are to create, before any write; it can refuse the run, warn, block a VM, or say that a VM is to be started or that its address may still come), `<int>_prepare` (what the creation needs, after the confirmation), `<int>_start` (a stopped VM, shown as a `start` step), `<int>_remains` and `<int>_destroy_remains` (what outlived a `destroy`). `<int>_find` may list resources that are not ours (`other`), shown as *not ours, same name* (`not_ours` in `--json`); `foreign` stays exit 2; `kvm` prints it for `plan` and `apply` only, so that `status` and `destroy`, which create nothing, list it instead.

## Decisions

Settled with the developer on 2026-12-05, and the specification as a whole accepted on 2026-12-11, after a review of it with `spec-deliver.md`: the [generation](#the-generation) (`--output-in` and `--output-as` on `script` only; found from the marks by `plan` and `apply`, which have no `--generation`, changed on 2026-12-18), [what `apply` asks of `deliver`](#what-apply-asks-of-deliver), the fingerprint and `ssh_port` in the target, the exit codes, `destroy` and the VMs outside the configuration, the library and `deliver` as a layer under the integrations:

1. **One library for the common part, and `deliver` as a small layer under the integrations.** The package has one library for the target file (the table above) and the plan, apply and marks loop; each integration brings only its own functions for the place (check and resolve, find, create, address, destroy). The two commands do not copy each other's code. Its shape, in bash like the rest ([scripting decision](decision-scripting-language.md)). **It belongs to layer 3, not to layer 1**: the integrations create VMs and deliver the scripts of the VM script layer, they install no component, and "install script" stays the word of layer 1 (`install_scripts/`).
   - **The library** (sourced by the subcommands, which belong to the layer 2 CLI and hand over to layer 3, as `script` does): `vm_script/lib/integration.sh` (common) and one file per integration (`integration-kvm.sh`, `integration-cloudstack.sh`).
   - **`deliver` is a small layer of its own** (`vm_script/lib/deliver.sh`, behind the command [`deliver`](spec-deliver.md)), not part of the library: **an integration runs the command `easy-cs-ai deliver` and reads its `--json`, it never sources `deliver.sh`**. The hosts document and the result are the only link, so a fake `deliver` on the `PATH` serves the tests, and the command serves a delivery by hand or by another tool, on VMs the administrator made. `deliver` knows nothing of any integration.
   - `spec-kvm.md` ([decision 4](spec-kvm.md#decisions)) puts the creation of VMs of `kvm` in `vm_script/lib/integration-kvm.sh`, and `tests/integration/vm.sh` sources it.
   - **The common part provides**: reading and validating the target (the fields above, the refusals), the [generation](#the-generation), the plan and its rendering, the loop of `apply`, the call to `deliver` and the hosts document (checked by the validator of `deliver`), the marks diff, `--json`, the exit codes and their precedence.
   - **An integration provides** the rows of [the table below](#what-an-integration-provides) as functions with the prefix of its name (`kvm_check`, `kvm_find`, `kvm_create`, `kvm_address`, `kvm_mark_write`, `kvm_mark_read`, `kvm_destroy`), and declares its own target fields, options and credential names. It reads no other part of the library's state.
   - **The `--json` documents** of `plan`, `apply` and `status` share a minimal shape: per VM, `name`, `state`, `address`, `marks`, `created` (`apply` only: `true` when the VM was created by this run, `false` when it already existed; decided 2026-12-18) and `steps` (`create`, `phase1`, `phase2`, each `done`, `to do`, `blocked` or `failed` with its cause), and the generation; an integration may add fields.
   - **A lock per topology** (decided 2026-12-18, replacing "no lock"): `apply` and `destroy` take an exclusive lock (`flock`) on a file named after the integration and the topology in the user's state directory (`~/.local/state/easy-cs-ai/`), and a second one on the same topology exits 4 at once, saying which command holds it. `plan`, `status` and the `--dry-run` of both take none. The file is `<integration>-<topology>.lock` (under `$XDG_STATE_HOME/easy-cs-ai/` when that variable is set), the holder writes its command and pid in it, and the library is the one that reads it back to say who holds the lock; a missing `flock` is exit 4 with the apt line. The lock protects runs from the same machine and the same user, which is the whole case of `kvm` (the command runs on the hypervisor); for `cloudstack` it does not protect against another machine.
2. **The four verbs are the interface of an integration**: `cloudstack` and `kvm` are the first two, and a later one follows the same verbs.
3. **The integrations are reached through `easy-cs-ai integration <name> <verb>`** (developer, 2026-12-18), not through a word of the root each: an integration is a layer above the configuration, not a component, and the root keeps no word that depends on the list of integrations. `deliver` and `script` stay at the root. [Decision](decision-integration-command.md), [spec: CLI](spec-cli.md#integrations).

## Open questions

None for now. The points of the review of 2026-12-11 (the options of the generation, the target file, `apply` and `deliver`, the exit codes, `destroy` and `status`, the library) were all settled with the developer and are written above.
