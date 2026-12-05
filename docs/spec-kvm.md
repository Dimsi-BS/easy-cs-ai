# Spec: a KVM integration (`easy-cs-ai kvm`)

[← Back to docs](README.md)

**Status:** proposed, specification only, **to approve before any code** ([AGENTS.md](../AGENTS.md)). Nothing of this is written. It is the sibling of the [first CloudStack integration](spec-cloudstack-api.md) (on the branch `cloudstack-v1`): the same model, with a Linux machine running KVM and libvirt in place of the ACS API. **Decision (developer, 2026-12-05):** `easy-cs-ai kvm …` is run **on the hypervisor**; it creates the VMs of a configuration there, then runs the phase 1 and phase 2 scripts in them. The command is named `kvm` and **delivers the scripts through [`easy-cs-ai deliver`](spec-deliver.md)**, the command shared with the CloudStack integration, specified in its own document. The other decisions are in [decisions](#decisions); what is not settled is in [open questions](#open-questions). The work is done on the branch `kvm-v1`, the target of the pull requests of this subject, so that rc4 is not disturbed.

## Decisions

Settled with the developer on 2026-12-05 (the specification as a whole still waits for approval before any code):

1. **Network: an existing libvirt network only.** The command creates none in this version.
2. **`destroy` deletes the disks and seeds** of the marked domains after a listing and a confirmation; `--keep-disks` leaves them.
3. **`autostart` is on by default**, `autostart: false` in the target turns it off.
4. **One copy of the code, in the package.** The creation of VMs lives in `install_scripts/lib/` and `tests/integration/vm.sh` calls it, in a step after the first one (the first change does not touch `vm.sh`).
5. **Sizes: `defaults` and overrides, plus `--size-from-plan`**, an option that fills the VMs the target gives no size for from the sizing of `plan` ([below](#the-target-file)).
6. **Addresses only** in the first version: the VMs reach one another by the addresses libvirt reports, no DNS names.

## Purpose

Today the administrator generates the scripts (`config new`, `script`, [several VMs](several-vms.md)), creates each VM by hand on the hypervisor, copies each phase 1 script to its VM and runs it, carries the link files between VMs and runs the phase 2 scripts. This spec removes the creation of the VMs and, through `deliver`, the rest:

```text
configuration (cloud-agnostic) ──script──► phase 1 and phase 2 scripts      (exists)
                                                  │
KVM target file (network, storage, image, size of each VM) ─┤
                                                  ▼
 easy-cs-ai kvm apply ──► libvirt : create the disks and the VMs, mark them
                      ──► deliver : phase 1 on every VM, carry the link files, phase 2
```

It reuses what the project already does for its own tests: [`tests/integration/vm.sh`](../tests/integration/README.md#the-vm-vmsh) creates a libvirt VM from an Ubuntu cloud image, a cloud-init seed and `virt-install`, and [`multi-vm.sh`](../tests/integration/README.md#the-scenario-of-several-vms-multi-vmsh) runs three of them as one topology. This spec turns that test tool into a command of the package, driven by the configuration instead of by environment variables. It also gives the project a way to run a local AI on **one Linux server with no cloud**, which the CloudStack integration does not.

## Principles

1. **Same shape as the CloudStack integration.** `plan`, `apply`, `status`, `destroy`; a **target file** that holds everything the configuration must not hold; progress marks that make `apply` resumable; creation by the hypervisor's own interface, delivery by [`deliver`](spec-deliver.md). What is common is written once, in [spec: deliver](spec-deliver.md).
2. **The configuration stays cloud-agnostic.** Nothing about libvirt (network, pool, image, size) enters the file of [spec: config](spec-config.md). The target file holds it. The same configuration can be given to `kvm apply` and to `cloudstack apply`.
3. **Run on the hypervisor, locally.** The command talks to the libvirt of the machine it runs on (`qemu:///system`). It does not reach a remote libvirt (see [not in this version](#not-in-this-version)). The VMs are reached over the virtual network, which the hypervisor sees.
4. **No script runs through cloud-init.** The seed of cloud-init gives the VM its **name, its user and the public key** of the administrator, and nothing else (same rule as the CloudStack integration: one way to deliver a script, `deliver`). No user-data script, therefore no size limit and no secret in the seed.
5. **Plan, then apply.** `plan` reads the hypervisor and changes nothing; `apply` shows the same plan and asks for confirmation (`--yes` to skip it for a program).
6. **Idempotent and resumable.** `apply` creates only what is missing and runs only the phases that are not done for the generation (found by the [marks](#marks-and-progress)). A re-run after a failure at any step doubles nothing.
7. **Only what it created, and it marks it.** `status` and `destroy` list and touch **only** domains that carry the topology mark. A domain made by hand is never changed, even with the same name: that is an error (exit 2), not an adoption.
8. **No secret in what it writes.** The seed, the libvirt metadata, the plan and the logs hold none. The only secret in motion is the API key of an engine VM in phase 2, which `deliver` carries through a private temporary folder ([decision 2 of spec: deliver](spec-deliver.md#decisions)).
9. **A read of the state before any write.** The command checks the hypervisor (KVM available, network, pool, free memory and disk, image) and refuses a missing or ambiguous reference before creating anything.

## Commands

```text
easy-cs-ai kvm plan    <config> --target <target-file> [--output <dir>] [--size-from-plan]
easy-cs-ai kvm apply   <config> --target <target-file> [--output <dir>] [--yes] [--create-only] [--only <vm>]... [--size-from-plan]
easy-cs-ai kvm status  <config> --target <target-file>
easy-cs-ai kvm destroy <config> --target <target-file> [--keep-disks] [--yes]
```

All accept `--json` and `--dry-run` like the other commands ([rule](decision-json-output-rule.md)); `plan` is the dry run of `apply`.

- **`plan`** validates the configuration (the validation of `script`, exit 2 on an error), generates the scripts in a temporary folder (or reads the generation of `--output`, so that what is run is what was reviewed), reads libvirt and prints: the checks of the hypervisor, the image (cached or to download), and per VM the domain name, vCPU, memory, disk, network and the steps (create, phase 1, phase 2) as *done*, *to do* or *blocked*. It warns when a VM is smaller than the `plan` of [model fit](spec-model-fit.md) for its models, and when the VMs together ask for more memory or disk than the hypervisor has free; it never blocks on a size.
- **`apply`** does `plan`, asks for confirmation, then:
  1. **Image**: downloads the base image if it is not cached and verifies it ([the image](#the-image)).
  2. **Create** the VMs missing, in the order of the configuration: disk, seed, domain, [marks](#marks-and-progress), start.
  3. **Deliver**: builds the hosts document from the target file and the addresses libvirt reports, and runs `deliver` for the phases not yet done according to the marks (wait for SSH, phase 1 on every VM in parallel, then phase 2).
  4. **Marks** each VM with the phase that `deliver` reports successful for it (its `--json`).
  5. Prints the [next steps](spec-multi-vm.md#next-steps) that remain (none when everything succeeded), as `script` does.

  `--create-only` stops after step 2; `--only <vm>` restricts every step to the named VMs, and a phase 2 whose phase 1 is not done is *blocked*, not run.
- **`status`** lists the VMs of the topology (name, libvirt state, address, size), what is missing, and the progress marks. It says what libvirt knows and **does not look inside a VM** (`easy-cs-ai status` on the VM stays the way).
- **`destroy`** lists the domains carrying the topology mark with their disks, asks, then stops the domains, undefines them (with their NVRAM) and **deletes their disks and seeds**: unlike a cloud, the root disk is where the models and the accounts are, and a domain without it is useless; `--keep-disks` leaves them in the pool (listed, so that the administrator knows what remains). It touches **only marked domains**.
- **Exit codes** from the [contract](spec-script-contract.md#exit-codes): 0 done or nothing to do; 1 a libvirt operation or a script on a VM failed (the error or the exit code and the log are printed as given, **nothing is removed on its own**, the other VMs go on and the failure is reported at the end); 2 usage, invalid configuration or target, a domain of that name that is not ours; 4 a precondition not met (no KVM, a network or pool that does not exist, not enough room, a stale volume, a VM unreachable by SSH, a phase 2 whose phase 1 failed); 5 libvirt unreachable or refusing the connection (not in the `libvirt` group).

## The target file

JSON, `schema_version` 1, written by hand and kept next to the configuration. It names things; the command checks them against libvirt.

```json
{
  "schema_version": 1,
  "topology": "local-ai",
  "network": "default",
  "pool": "default",
  "image": { "name": "ubuntu-24.04" },
  "ssh": { "user": "ubuntu", "identity_file": "~/.ssh/ops-key" },
  "defaults": { "vcpus": 4, "memory_mb": 16384, "disk_gb": 100 },
  "vms": {
    "engine": { "vcpus": 8, "memory_mb": 32768, "disk_gb": 300 },
    "web":    { "memory_mb": 4096, "disk_gb": 40 }
  }
}
```

- `topology`: the name of the topology (the shape of a [VM name](spec-config.md#vms)); it is in the domain names and in the mark. A domain is named `<topology>-<vm>`.
- `network`: the name of an **existing** libvirt network that the VMs join (NAT, bridged or isolated, as the administrator made it). All the VMs of a topology are on it, so that they reach one another (the web VM reaches the engine VM on the HTTPS port of its proxy, [next step 3](spec-multi-vm.md#next-steps)). The command creates **no network** in this version.
- `pool`: the libvirt storage pool for the disks and the seeds (a directory pool, `default` by default).
- `image`: see [the image](#the-image). `ssh.user` is the user the image's cloud-init creates (`ubuntu`, `debian`); `ssh.identity_file` is **a path** to a private key whose `.pub` goes in the seed, never its content. The command does not generate keys.
- `vms.<name>`: one entry per VM of the configuration (**a missing entry is an error, an unknown one a warning**), its fields override `defaults`. **`--size-from-plan`** (on `plan` and `apply`, [decision 5](#decisions)) gives a VM that has no size of its own, in its entry or in `defaults`, the sizing of [`plan`](spec-model-fit.md) for its models; it needs llmfit and says so (exit 4) when it is absent, and the sizes it picks are printed in the plan as estimates, never as measurements. A size written in the target always wins. Sizes are `vcpus`, `memory_mb`, `disk_gb` (the virtual size of the root disk, which holds the system, the components and the models). A VM that needs more than the hypervisor has is said in the plan, never worked around.
- `autostart` (default `true`): whether the domain starts again when the hypervisor does. A local AI is a service, and a stack that stays down after a reboot is the first thing an administrator would hit.
- **No credential in this file.** There is none to give: libvirt is reached as the user running the command.

## What `apply` calls on the hypervisor

The same tools as `vm.sh`, so that what runs in the tests is what runs for the administrator:

| Step | Command | Notes |
| --- | --- | --- |
| Check | `virsh` (`list`, `net-info`, `pool-info`, `nodeinfo`, `pool-dumpxml`), the presence of `/dev/kvm` | Network and pool exist and are active, KVM is usable, free memory and disk of the pool |
| Find existing | `virsh dominfo`, `virsh metadata` | A domain of the name that has no topology mark is exit 2 |
| Disk | `qemu-img create -b <image> -F qcow2` or a resized copy, `virsh vol-create-as`, `vol-upload` | In the pool, named `<domain>.qcow2`; the cached base image is never modified |
| Seed | `xorriso` (a `cidata` ISO of `user-data` and `meta-data`), `vol-upload` | `<domain>-seed.iso`: hostname, user, public key, nothing else |
| Create | `virt-install --import` | `--cpu host-passthrough`, `--osinfo` of the image, the network, the two disks, `--noautoconsole` |
| Mark | `virsh metadata --config` | [Below](#marks-and-progress) |
| Autostart | `virsh autostart` | When `autostart` is on |
| Address | `virsh domifaddr --source lease` (`agent` or `arp` as fallbacks) | The address on the network, read again after the VM runs |
| Destroy | `virsh shutdown` then `destroy`, `undefine --nvram`, `vol-delete` | Only marked domains and their own volumes |

The tools (`virsh`, `virt-install`, `qemu-img`, `xorriso`, `ssh`, `curl`, `jq`) are **needed only by `kvm`**: the command checks them first and exits 4 naming what is missing. The user must be able to use libvirt (group `libvirt`); the command does not need `root`. `qemu:///system` is the default; `--connect <uri>` and the target's `uri` field give another **local** one (for instance `qemu:///session`, with the limits of its networking).

## The image

The base image is a **cloud image of the targets of the project** (Ubuntu 24.04, Debian), downloaded once, **verified against the published checksums**, and cached in the pool's directory or `~/.cache/easy-cs-ai/images`, as `vm.sh` does for Ubuntu. `image.name` selects a known one; `image.path` plus `image.sha256` gives one the administrator already has (an air-gapped hypervisor). The image must run cloud-init (it reads the seed). A download that fails its checksum is exit 4 and nothing is created. Other distributions are outside the targets of the project ([spec: script contract](spec-script-contract.md)).

## Marks and progress

libvirt has no tags. A domain carries its marks in its **`<metadata>`** (a namespace of the project, written with `virsh metadata --config`), which libvirt keeps with the definition of the domain and which `virsh dumpxml` shows:

| Key | Value |
| --- | --- |
| `topology` | The name of the topology |
| `vm` | The name of the VM in the configuration |
| `version` | The version of the package the scripts pin |
| `phase1` | The identifier of the [generation](spec-multi-vm.md#names) whose phase 1 script ran successfully on the VM |
| `phase2` | The same for the link script, on a chat-interface VM |

The same rules as the CloudStack tags: no secret, a new generation has another identifier so `apply` runs the new scripts (the strict [update path](spec-update.md)), and removing a mark by hand makes the command run the phase again (the scripts converge). **A domain without the topology mark is not part of the topology.** The configuration is **not** stored on the hypervisor: the file stays with the administrator, as in the CloudStack spec.

## Reaching the VMs

`deliver` runs on the hypervisor and reaches the VMs **directly** on the virtual network, so none of the problems of the CloudStack integration (a public address, a rule for port 22, a bastion) exist here, as long as the network is one the hypervisor routes to. Its hosts document is built from `ssh` of the target and the addresses libvirt gives.

- **Addresses.** libvirt's NAT networks hand out leases by MAC address and the lease of a domain is stable in practice, but nothing guarantees it. `apply` reads the address again each time and hands it to `deliver`; the **link file of an engine VM names the addresses its certificate covers**, which are the machine's own at install, so an engine VM whose address changes later is the case [`relink`](spec-maintenance-commands.md#4-easy-cs-ai-relink) is for. A fixed address (a DHCP reservation) is [later](#later-steps).
- **The administrator's machine is the hypervisor**, so the key transit of phase 2 stays on it.
- **Host keys**: trust on first use, as `deliver` does ([host keys](spec-deliver.md#rules-of-the-connection)). A VM that is destroyed and made again gets a new key: `destroy` removes its line from the tool's `known_hosts`.

## Tests

- **Unit tests (`bats`)**, with **fake `virsh`, `virt-install`, `qemu-img` and `xorriso`** (stubs on the `PATH` that record their arguments and keep a small state of domains, pools and networks in files) and the fake `ssh` and `scp` of `deliver`: the plan lists exactly what is created and run and nothing that exists; nothing changes before confirmation; a re-run after a failure at each step does only what is missing; a failed step removes nothing and the other VMs go on; a domain without the mark is exit 2 and never touched, nor destroyed; the seed holds the key and no script and no secret; the marks are written and read; `--only`, `--create-only`; a missing network, pool, image or tool is exit 4 before any write; the sizes against the hypervisor and against `plan`; `destroy` with and without `--keep-disks`; `--json` documents; exit codes.
- **Parity**: the scripts delivered to a VM are byte for byte the ones `script` wrote for it (already the rule of `deliver`).
- **Integration** on a real hypervisor, by hand like the other scenarios ([tests/integration](../tests/integration/README.md)): `multi-vm.sh` is the model, with `kvm apply` creating the three VMs where `vm.sh` does today. Whether `multi-vm.sh` then **calls the command** (and `vm.sh` shrinks to what only the tests need), or stays as the independent check of the same flow, is [open](#open-questions). Until it is run, the command is *implemented, not verified*; the part already verified is the one `vm.sh` shares (the image, the seed, `virt-install`).

## What it relies on

- The [configuration of version 2](spec-config.md) and `script` (one script per VM, the folder per generation): implemented.
- **`easy-cs-ai deliver`** ([spec](spec-deliver.md)): **specified, not implemented**. `kvm apply` cannot deliver anything until it exists, so the order of the work is `deliver` first, then `kvm`. `kvm-v1` takes it from `kvm-cloudstack-common` (the branch of the common part) or from `main` when it is merged there; `kvm apply --create-only` and `plan` need nothing of it and can be written first.
- The generation's [link script](spec-multi-vm.md#the-link-script) and `run-phase`: implemented.
- No change to the install scripts, to `nginx.sh` or to the status document.

## Not in this version

- **A remote hypervisor** (`qemu+ssh://`): the command is run on the machine that hosts the VMs. A remote libvirt would mean the VMs' network is not the administrator's, which is the bastion problem again.
- **Creating the network** ([decision 1](#decisions)), DHCP reservations, firewall rules on the hypervisor: the network is the administrator's, named in the target.
- **GPU passthrough.** `vm.sh` can hand PCI devices to a VM (`ECSAI_VM_GPU`) for the vLLM scenario, but the project has not run a GPU stack in a VM of a topology; the target has no `gpu` field yet. A later step.
- **Changing a VM that exists** other than by a new generation of scripts run again: `apply` never resizes or recreates a VM.
- **Several hypervisors in one topology**, and clusters (oVirt, Proxmox, OpenStack): one hypervisor, one libvirt.
- **Reading inside the VMs** (status of the stack, models served, use): the [status document](spec-cloudstack.md#the-status-document).
- **Other guest distributions** than the targets of the project.

## Later steps

In this order, each a change of its own, after the first real run: (0) `vm.sh` calling the library of the package ([decision 4](#decisions)); (1) fixed addresses (a DHCP reservation in the network of the target); (2) GPU passthrough, from the work of `vm.sh`; (3) a network created by the command when the target asks for one; (4) a remote hypervisor, through a bastion in `deliver`; (5) `multi-vm.sh` and the lifecycle scenarios run through `kvm apply`.

## To verify on a real hypervisor

In this order, each can change the design:

1. **`virsh metadata --config`** keeps the marks across a restart of `libvirtd` and of the domain, and `virsh metadata` is readable by a user of the `libvirt` group on `qemu:///system`.
2. **`virsh domifaddr --source lease`** gives the address on the networks the target may name (NAT yes, bridged and macvtap no: `agent` or `arp`, which needs the guest agent or traffic); what to do on a network with no lease.
3. **A disk of the pool made from the cached base image** (backing file or full copy, and the `vol-upload` of a resized image) on the pool types users have, and the permissions the pool's directory needs for `qemu`.
4. **`virt-install --osinfo`** names for Ubuntu 24.04 and for the Debian versions of the targets, on the versions of `virt-install` of the supported distributions.
5. **A user without root** can do all of the above, including `/dev/kvm`, on Ubuntu and Debian with the packages named in the [integration tests](../tests/integration/README.md#what-you-need).
6. **Autostart** brings the stack back after a reboot of the hypervisor, in the order engine VM first (the link file does not need the engine up at boot, but the web VM's endpoint does).
7. **Nested KVM** (the hypervisor is itself a VM, WSL2 included): which of the above holds, since the integration tests already run there.

## Open questions

- **`--size-from-plan` details**: which quantisation and margin of `plan` it takes (the recommended one, with its estimated margin), and the vCPU count, which `plan` gives only when the `h` order of the generator does.
- **DNS names** of the VMs (libvirt's dnsmasq resolves them on a NAT network) as an alternative to addresses, with the certificate's names, to look at after the first real run.
- **The hosts document of `kvm`** is built from `ssh` of the target and the addresses libvirt gives, in the [shape `deliver` reads](spec-deliver.md#the-hosts-document); whether `kvm` and `cloudstack` share the code that builds it or only that format is an [open question of `deliver`](spec-deliver.md#open-questions).
