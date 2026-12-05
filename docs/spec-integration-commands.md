# Spec: the commands of an integration (`plan`, `apply`, `status`, `destroy`)

[← Back to docs](README.md)

**Status:** proposed, specification only, **to approve before any code** ([AGENTS.md](../AGENTS.md)). Nothing of this is written. It holds what the **CloudStack integration through its API** (`easy-cs-ai cloudstack`) and the **KVM integration** (`easy-cs-ai kvm`) have in common, taken from their two specifications, where it was written twice. Each of them keeps what only it does and points here for the rest. The delivery of the scripts is [spec: deliver](spec-deliver.md). The work of this subject is done on the branch `kvm-cloudstack-common`.

## Purpose

An integration **creates the VMs of a configuration where they must live, then hands them to `deliver`**. It is a command with four verbs, driven by the configuration (cloud-agnostic) and by a **target file** (everything about the place):

```text
configuration (cloud-agnostic) ──script──► phase 1 and phase 2 scripts      (exists)
                                                  │
target file (the place: zone, network, pool, image, sizes, SSH) ─┤
                                                  ▼
 easy-cs-ai <integration> apply ──► the cloud or hypervisor : create the VMs, mark them
                                ──► deliver : phase 1 on every VM, carry the link files, phase 2
```

A new integration (another cloud, another hypervisor) is the part of this table that is left to it, and nothing else.

## Principles

1. **The configuration stays cloud-agnostic.** Nothing about the place enters the file of [spec: config](spec-config.md). The target file holds it. The same configuration can be given to any integration.
2. **One way to deliver a script**: [`deliver`](spec-deliver.md). The integration never runs a script in a VM by its own means (no user-data, no cloud-init script); where it uses cloud-init, it only gives the VM its name, its user and the administrator's public key.
3. **Plan, then apply.** `plan` reads the place and changes nothing, in the place or on a VM. `apply` shows the same plan and asks for confirmation (`--yes` to skip it for a program).
4. **A read of the state before any write.** The command lists what exists and what the target names, and refuses a missing or ambiguous reference before creating anything.
5. **Idempotent and resumable.** `apply` creates only the VMs that are missing and runs only the phases that are not done for the generation (found by the [marks](#marks)). A re-run after a failure at any step doubles nothing. The scripts themselves converge when re-run ([contract](spec-script-contract.md)).
6. **Only what it created, and it marks it.** `status` and `destroy` list and touch **only** resources that carry the topology mark. A resource made by hand is never changed, even with the same name: that is an error (exit 2), not an adoption.
7. **No secret in what it writes.** The target file, the plan, the logs, the marks and the seed hold none. The credentials of the place (an API key, a user of the `libvirt` group) are read where they are and never copied. The only secret in motion is the API key of an engine VM in phase 2, which `deliver` carries ([decision 5 of spec: deliver](spec-deliver.md#decisions)).

## Commands

```text
easy-cs-ai <integration> plan    <config> --target <target-file> [--output <dir>]
easy-cs-ai <integration> apply   <config> --target <target-file> [--output <dir>] [--yes] [--create-only] [--only <vm>]...
easy-cs-ai <integration> status  <config> --target <target-file>
easy-cs-ai <integration> destroy <config> --target <target-file> [--yes]
```

All accept `--json` and `--dry-run` like the other commands ([rule](decision-json-output-rule.md)); `plan` is the dry run of `apply`. An integration may add options of its own (`--expunge`, `--keep-disks`, `--size-from-plan`, ...), listed in its specification.

- **`plan`** validates the configuration (the validation of `script`, exit 2 on an error), generates the scripts in a temporary folder (or reads the generation named by `--output`, so that what is run is what the administrator reviewed), reads the place and prints: the checks of the place, and per VM what it would be made of and the steps (create, phase 1, phase 2) as *done*, *to do* or *blocked*. It lists what it does not create and the administrator must (the ports to open, a network). It warns when a VM is smaller than the `plan` of [model fit](spec-model-fit.md) for its models, and never blocks on a size.
- **`apply`** does `plan`, asks for confirmation, then:
  1. **Prepare** what the creation needs (nothing in CloudStack; the base image in KVM).
  2. **Create** the VMs that are missing, in the order of the configuration, and **mark** them.
  3. **Deliver**: builds the [hosts document](spec-deliver.md#the-hosts-document) from the `ssh` section of the target and the addresses the place reports (read again once the VM runs), and runs `deliver` for the phases not yet done according to the marks.
  4. **Mark** each VM with the phase that `deliver` reports successful for it (its `--json`).
  5. Prints the [next steps](spec-multi-vm.md#next-steps) that remain (none when everything succeeded), as `script` does.

  `--create-only` stops after step 2 (the VMs exist, nothing runs on them); `--only <vm>` restricts every step to the named VMs, and a phase 2 whose phase 1 is not done is *blocked*, not run (`deliver` says so).
- **`status`** lists the VMs of the topology (name, state as the place reports it, address, size), what is missing, and the progress marks. It says what the place knows and **does not look inside a VM** (`easy-cs-ai status` on the VM, or `ssh`, stays the way).
- **`destroy`** lists the marked VMs, asks, then removes them and the `known_hosts` line of each ([host keys](spec-deliver.md#rules-of-the-connection)). **What happens to the disks is the integration's decision**, stated in the listing so that the administrator knows what remains: models and accounts live on them. It touches **only marked resources**.

### Exit codes

From the [contract](spec-script-contract.md#exit-codes), the same for every integration:

| Code | Meaning |
| --- | --- |
| 0 | Done, or nothing to do |
| 1 | An operation of the place or a script on a VM failed. The error, or the exit code and the log of the script, are printed as given; **nothing is removed on its own**; the other VMs go on and the failure is reported at the end, with every failed VM and its exit code in `--json` |
| 2 | Usage, invalid configuration or target, an ambiguous reference, a resource of that name that is not ours |
| 4 | A precondition not met: a name of the target not found, no room, a VM unreachable by SSH, a phase 2 whose phase 1 failed, a tool missing |
| 5 | The place is unreachable or refuses the credentials |

## The target file

JSON, `schema_version` 1, written by hand and kept next to the configuration. It names things; the command checks them against the place. What every integration reads:

| Field | Meaning |
| --- | --- |
| `topology` | The name of the topology (the shape of a [VM name](spec-config.md#vms)). A VM is named `<topology>-<vm>`; the name is in the mark |
| `ssh` | `user` (the user the image creates: `ubuntu`, `debian`, `root`; `sudo` without a password when it is not `root`), `identity_file` (**a path** to a private key, never its content; the command does not generate keys), `port` (optional). It is the `ssh` section of the [hosts document](spec-deliver.md#the-hosts-document) |
| `defaults` | The values of a VM that does not give its own |
| `vms.<name>` | One entry per VM of the configuration (**a missing entry is an error, an unknown one a warning**); its fields override `defaults`, and an `address` there tells `deliver` the address to use when it is not the one the place reports |

The rest (zone, offering, template, network and endpoint for CloudStack; network, pool, image and sizes for KVM) is in the specification of the integration. **No credential in this file**: it is refused (exit 2), not ignored.

## Marks

The place keeps, on each VM it made, the marks below: **tags** in CloudStack (`easy-cs-ai.<key>`, those of the [page spec](spec-cloudstack.md#tags) plus the progress ones), **domain metadata** in KVM.

| Key | Value |
| --- | --- |
| `topology` | The name of the topology |
| `vm` | The name of the VM in the configuration |
| `version` | The version of the package the scripts pin |
| `phase1` | The identifier of the [generation](spec-multi-vm.md#names) whose phase 1 script ran successfully on the VM |
| `phase2` | The same for the link script, on a chat-interface VM |

A mark holds no secret. A new generation (the scripts were regenerated) has another identifier, so `apply` runs the new scripts: that is the update path of a topology ([spec: update](spec-update.md)) and it is **strict on purpose**, as the link script already is. `--only` and the marks make a re-run cheap; **removing a mark by hand** makes the command run the phase again, which the scripts allow (they converge). **A resource without the topology mark is not part of the topology.** The configuration is not stored in the place: the file stays with the administrator.

## What an integration provides

| The part of an integration | CloudStack | KVM |
| --- | --- | --- |
| Credentials, connection | An API key pair, requests signed by the tool | The libvirt of the machine it runs on (`qemu:///system`) |
| Check and resolve | Zone, offering, template, network, key pair, by name | KVM, network, pool, free room, image |
| Find existing | The group and the tag | The domain and its metadata |
| Create a VM | `deployVirtualMachine`, then the tags | Disk, seed, `virt-install`, metadata |
| Address | The NIC as the API reports it | `virsh domifaddr` |
| Reaching the VMs | A public address and a rule for port 22 are the administrator's | Direct, on the virtual network |
| Disks on `destroy` | Kept unless `--delete-data-disks` | Deleted unless `--keep-disks` |

## Tests

Common to every integration, with a **fake of the place** (a local HTTP server answering from files for CloudStack, stubs of `virsh`, `virt-install`, `qemu-img` and `xorriso` for KVM) and the fake `ssh` and `scp` of [`deliver`](spec-deliver.md#tests): the plan lists exactly what is created and run and nothing that exists; nothing changes before confirmation; a re-run after a failure at each step does only what is missing; a failed step removes nothing and the other VMs go on; a resource without the mark is never touched, nor destroyed; the marks are written from the result of `deliver` and read again; `--only`, `--create-only`; a missing reference or tool is refused before any write; no secret in the requests, the plan, the logs or the marks; `--json` documents; exit codes. **Parity**: the scripts delivered to a VM are byte for byte the ones `script` wrote for it.

## Decisions

Settled with the developer on 2026-12-05 (the specification as a whole still waits for approval before any code):

1. **One library for the common part.** The package has one library for the target file (the table above) and the plan, apply and marks loop; each integration brings only its own functions for the place (check and resolve, find, create, address, destroy). The two commands do not copy each other's code.
2. **The four verbs are the interface of an integration**: `cloudstack` and `kvm` are the first two, and a later one follows the same verbs.
