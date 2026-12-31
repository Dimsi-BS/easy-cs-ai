# Spec: a KVM integration (`easy-cs-ai integration kvm`)

[← Back to docs](README.md)

**Status:** accepted (developer, 2026-12-30, with the [decisions of the approval](#decisions-of-the-approval)). `plan`, `apply`, `status` and `destroy` are written in `vm_script/lib/integration-kvm.sh` and unit-tested with a fake hypervisor, and [run on a real one](#run-of-2026-12-31-on-wsl2) (WSL2, Ubuntu 24.04); the image library is [`vm_script/lib/image.sh`](../vm_script/lib/image.sh). It is the sibling of the [first CloudStack integration](spec-cloudstack-api.md) : the same model, with a Linux machine running KVM and libvirt in place of the ACS API. **Decision (developer, 2026-12-05):** `easy-cs-ai integration kvm …` is run **on the hypervisor**; it creates the VMs of a configuration there, then runs the phase 1 and phase 2 scripts in them. The integration is named `kvm` (a value of the command [`integration`](decision-integration-command.md)), follows [the commands of an integration](spec-integration-commands.md) and **delivers the scripts through [`easy-cs-ai deliver`](spec-deliver.md)**; both are shared with the CloudStack integration, **accepted** (2026-12-11) and specified in their own documents. The other decisions are in [decisions](#decisions); what is not settled is in [open questions](#open-questions). The work is done on the branch `kvm-cloudstack-integration`, so that rc4 is not disturbed.

## Decisions

Settled with the developer on 2026-12-05 (the specification as a whole still waits for approval before any code):

1. **Network: an existing libvirt network, except `default`** (amended 2026-12-18). The command creates no network, with one exception: when the target names `default` (the network libvirt's own packages create, and the default of the target) and it does not exist, `apply` defines it (`forward` NAT, bridge `virbr0`, `192.168.122.1/24`, DHCP from `.2` to `.254`: libvirt's usual definition), starts it and sets it to autostart, and the plan says so. Any other missing network is exit 4. A network the command created is **never removed** by `destroy`: it is shared and not marked as a topology resource. Creating other networks stays a [later step](#later-steps).
2. **`destroy` keeps the disks and seeds** of the marked domains by default (amended 2026-12-18): it stops and undefines them after a listing and a confirmation, and `--delete-disks` deletes the disks and seeds too. The root disk is where the models and the accounts are, so a loss of data is never the default.
3. **`autostart` is on by default**, `autostart: false` in the target turns it off.
4. **One copy of the code, in the package, in layer 3** (settled with the developer, 2026-12-11, correcting the first wording that put it in `install_scripts/lib/`, which holds the scripts that run **in** the VMs, not the tool that creates them). The creation of VMs is `vm_script/lib/integration-kvm.sh`, the KVM half of [the library of the integrations](spec-integration-commands.md#decisions) (`vm_script/lib/integration.sh` is the common half): the functions `kvm_check`, `kvm_find`, `kvm_create`, `kvm_address`, `kvm_mark_write`, `kvm_mark_read` and `kvm_destroy`. `easy-cs-ai integration kvm` needs nothing in the dispatcher (`package/bin/easy-cs-ai`), which finds the integrations from their files and sources the library, as `script` hands over to layer 3, and `package/build.sh` already ships `vm_script/` whole. **`tests/integration/vm.sh` sources the same file** and calls `kvm_create` (it already runs `vm_script/script.sh` from the working tree); it keeps what only the tests need (the network of its own per VM, the `ECSAI_VM_*` variables), since the command creates no network ([decision 1](#decisions)). The move happens in a step after the first one (the first change does not touch `vm.sh`).
5. **Sizes: `vms.<name>` of the target, then the `resources` of the configuration, then `vm_defaults`** (amended 2026-12-18) (developer, 2026-12-18, replacing the option `--size-from-plan`): the recommended VM of [model fit](spec-model-fit.md#recommended-vm) is written in the configuration as the [`resources`](spec-config.md#resources) of each VM, and `kvm` reads it. A size written in `vms.<name>` wins over it; `vm_defaults` is the fallback, **always complete** (`vcpus`, `memory_mb` and `disk_gb`), so that nothing is implicit ([below](#the-target-file)).
6. **Addresses only** in the first version: the VMs reach one another by the addresses libvirt reports, no DNS names.
7. **The sizes are those of the recommendation, margin included** (settled 2026-12-05, moved into the configuration on 2026-12-18): memory and disk when the VM has `resources`; the vCPU count only when the `h` order gave one, otherwise the value of the target's `vm_defaults`. **There is no value built into the command**: a `vm_defaults` that lacks one of `vcpus`, `memory_mb` or `disk_gb` is exit 2 at `plan`, naming the missing field, even when every VM has `resources`, since a target that leaves a size implicit is a target to complete.
8. **Domains are named `<name_prefix>-<topology>-<vm>`, default prefix `ecsai`** (developer, 2026-12-11): the optional common field [`name_prefix`](spec-integration-commands.md#the-target-file), the same as in the CloudStack integration. The prefix is not a mark: a domain is ours only through its metadata ([marks](spec-integration-commands.md#marks)).
9. **`multi-vm.sh` keeps creating its VMs through `vm.sh` and driving the phases one at a time, and a new scenario `tests/integration/kvm.sh` calls `kvm apply`** (developer, 2026-12-11): `multi-vm.sh` does not move to `kvm apply`, which would chain creation, `deliver` and the marks without a stop; its scenarios (`update`, `rotate`, `replace`) need to check between two phases. It holds no creation code of its own: it calls `vm.sh`, which will call `kvm_create` ([decision 4](#decisions)), so the code that creates VMs stays in one copy. `kvm.sh` runs the command end to end (creation, `deliver`, marks, `destroy`) on a small topology, so that `kvm apply` and `deliver` are exercised by a test of their own.
10. **DNS names stay open until the first real run** (developer, 2026-12-11): addresses only in this version ([decision 6](#decisions)), nothing to write for the names before that run.

## Decisions of the approval

Settled with the developer on 2026-12-30, when the specification was reviewed against the code:

1. **`destroy` notes the disks it keeps**, so that a later `destroy --delete-disks` deletes them. Once a domain is undefined its mark is gone and a volume carries none: the record (a file of the user's state folder, `~/.local/state/easy-cs-ai/kvm-<topology>.volumes`, one line per volume, with its pool) is what says the volume is ours. **A volume is never deleted on the sole ground of its name.** A volume of a kept name that is not in the record (the file was removed, or another user destroyed) is deleted by hand.
2. **The common library takes optional hooks** for what an integration must do beyond the loop ([the contract](spec-integration-commands.md#the-contract-as-written-in-the-library)): checks once the VMs to create are known, a preparation before the creation, the start of a stopped VM, and remains that outlive a `destroy`.
3. **`/dev/kvm` only has to exist.** The command talks to `qemu:///system`, where libvirt, not the user, opens it.
4. Details: a relative `image.path` is relative to the target file (as `ssh.identity_file`); a missing `<identity_file>.pub`, or a `disk_gb` smaller than the virtual size of the image, is exit 4; `memory_mb` and `disk_gb` are binary (MiB, GiB), as `virt-install` and `qemu-img` read them; the capacity check counts the VMs to create and the stopped ones `apply` will start.

## Purpose

Today the administrator generates the scripts (`config new`, `script`, [several VMs](several-vms.md)), creates each VM by hand on the hypervisor, copies each phase 1 script to its VM and runs it, carries the link files between VMs and runs the phase 2 scripts. This spec removes the creation of the VMs and, through `deliver`, the rest:

```text
configuration (cloud-agnostic) ──script──► phase 1 and phase 2 scripts      (exists)
                                                  │
KVM target file (network, storage, image, size of each VM) ─┤
                                                  ▼
 easy-cs-ai integration kvm apply ──► libvirt : create the disks and the VMs, mark them
                      ──► deliver : phase 1 on every VM, carry the link files, phase 2
```

The size of each VM is not typed again: it is the recommended VM of the [sizing](spec-model-fit.md#recommended-vm), written in the configuration ([`resources`](spec-config.md#resources)). It reuses what the project already does for its own tests: [`tests/integration/vm.sh`](../tests/integration/README.md#the-vm-vmsh) creates a libvirt VM from an Ubuntu cloud image, a cloud-init seed and `virt-install`, and [`multi-vm.sh`](../tests/integration/README.md#the-scenario-of-several-vms-multi-vmsh) runs three of them as one topology. This spec turns that test tool into a command of the package, driven by the configuration instead of by environment variables. It also gives the project a way to run a local AI on **one Linux server with no cloud**, which the CloudStack integration does not.

## Principles

The principles of every integration (cloud-agnostic configuration, one way to deliver a script, plan then apply, a read before any write, idempotent and resumable, only what it created and marks, no secret) are in [spec: the commands of an integration](spec-integration-commands.md#principles). Here, what is specific to KVM:

1. **Run on the hypervisor, locally.** The command talks to the libvirt of the machine it runs on (`qemu:///system`). It does not reach a remote libvirt (see [not in this version](#not-in-this-version)). The VMs are reached over the virtual network, which the hypervisor sees.
2. **The seed of cloud-init** is the [common rule](spec-integration-commands.md#principles) (name, user, public key): no user-data script, therefore no size limit.
3. **The metadata of the domain holds the marks** ([below](#marks)).
4. **The hypervisor is checked first**: KVM available, network, pool, free memory and disk, image. A missing or ambiguous reference is refused before anything is created.

## Commands

```text
easy-cs-ai integration kvm plan    <config> --target <target-file>
easy-cs-ai integration kvm apply   <config> --target <target-file> [--yes] [--create-only]
easy-cs-ai integration kvm status  <config> --target <target-file>
easy-cs-ai integration kvm destroy <config> --target <target-file> [--delete-disks] [--yes]
```

The behaviour of the four verbs, the [generation](spec-integration-commands.md#the-generation) (found from the marks, no option), `--json`, `--dry-run`, `--create-only`, the exit codes, the target file and the marks is that of [spec: the commands of an integration](spec-integration-commands.md#commands); the delivery is [`deliver`](spec-deliver.md). What KVM adds:

- **`plan`** prints the checks of the hypervisor, the image (cached or to download; **a cached image is kept and not compared with a newer one**, the administrator deletes it to download again, and the system of the VM is updated by `apt` inside it, decided 2026-12-18), and per VM the domain name, vCPU, memory, disk and network. It also **refuses** (exit 4, in `plan` as in `apply`, before anything is created) when the VMs together ask for more memory or disk than the hypervisor has free, naming the figure that does not fit (decided 2026-12-18): no `--force`, a smaller size or a bigger hypervisor is the way out.
- **`apply`**: its **prepare** step downloads the base image if it is not cached and verifies it ([the image](#the-image)); its **create** step makes, per missing VM and in the order of the configuration, the disk, the seed, the domain, the [marks](#marks), and starts it (**if the creation of a VM fails before its mark is written, `apply` removes what it made for that VM in this run, its volumes and its domain, and nothing made before** (decided 2026-12-18); the exit code is the one of a failed step and the same command resumes; once the mark is written the VM is ours and the re-run takes it as it is; **a marked domain that is shut off is started** by `apply` (`virsh start`, announced as *start* in the plan, decided 2026-12-18), then waited for like a new one; a domain in another state, *paused* or *crashed*, makes its VM *blocked*, exit 4); its **deliver** step is the common one, with the addresses libvirt reports ([below](#reaching-the-vms)).
- **`status`** says what libvirt knows (state, address, size). It also lists apart, as *not ours, same name* (decided 2026-12-18), the domains of the hypervisor **without the topology mark** whose name begins with `<name_prefix>-<topology>-`, made by hand or by another topology of the same name: they are never touched, and `plan` lists them too, so that the exit 2 of `apply` for a domain of the same name is no surprise.
- **`destroy`** (the listing and the `known_hosts` lines are the [common ones](spec-integration-commands.md#commands)) stops the marked domains, undefines them (with their NVRAM, when the domain has one: the firmware is the one `virt-install` chooses for the image, as in `vm.sh`, and is not fixed by the command, decided 2026-12-18) and **keeps their disks and seeds** in the pool ([decision 2](#decisions)): the root disk is where the models and the accounts are. The listing names what remains, so that the administrator knows; `--delete-disks` deletes them with the domain, and says so in the listing before the confirmation; after a `destroy` without it, it deletes the volumes that `destroy` noted ([decision 1 of the approval](#decisions-of-the-approval)). Disks that remain make a later `apply` of the same names exit 4 (*a stale volume*, naming it) until they are deleted: the command never adopts or overwrites a volume.
- **Exit codes** are the common ones; in KVM, 4 is also no KVM, a network or pool that does not exist (but `default`, [decision 1](#decisions)), not enough room (memory or disk of the VMs together), a stale volume, and 5 libvirt unreachable or refusing the connection (not in the `libvirt` group).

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
  "vm_defaults": { "vcpus": 4, "memory_mb": 16384, "disk_gb": 100 },
  "vms": {
    "engine": { "vcpus": 8, "disk_gb": 300 },
    "web":    {}
  }
}
```

- `topology`, `ssh`, `vm_defaults` and `vms` (with `address`, `ssh_port` and `host_key_fingerprint` of a VM) are the [common fields of the target file](spec-integration-commands.md#the-target-file), with the optional `name_prefix`; a domain is named `<name_prefix>-<topology>-<vm>` ([decision 8](#decisions)). The names of a credential the file refuses are the common ones, KVM adds none.
- `network`: the name of an **existing** libvirt network that the VMs join, or `default`, created when absent ([decision 1](#decisions)) (**a network whose DHCP is libvirt's own**, as the administrator made it: the address of a VM is its lease, the only source measured). A bridged or macvtap network, which gives no lease, is **not supported in this version** (decided 2026-12-18, a first version that works): the command checks that `net-dumpxml` has a `<dhcp>` section and otherwise exits 4 naming the network and saying so. A network **without a `forward`** (isolated) is accepted and the plan **warns** that the VMs will have no way out, while the install scripts download packages, Docker and models (decided 2026-12-18; the `default` of the WSL2 of the run has none). All the VMs of a topology are on it, so that they reach one another (the web VM reaches the engine VM on the HTTPS port of its proxy, [next step 3](spec-multi-vm.md#next-steps)). The command creates **no network** other than `default` ([decision 1](#decisions)); `network` is `default` when the field is absent.
- `pool`: the libvirt storage pool for the disks and the seeds (a directory pool, `default` by default).
- `image`: `name`, or `url`, or `path`, with `sha256` ([the image](#the-image)). `ssh.user` is the user the image's cloud-init creates; the `.pub` of `ssh.identity_file` goes in the seed.
- **Sizes** ([decision 5](#decisions)). A VM is made with the [`resources`](spec-config.md#resources) of the configuration (`vcpus`, `memory_mb`, `disk_gb`: the virtual size of the root disk, which holds the system, the components and the models), except that a size written in `vms.<name>` **wins**, field by field, over the one of the configuration; `vm_defaults` fills a field the configuration does not give (typically the vCPU count) and is required to be complete (`vcpus`, `memory_mb`, `disk_gb`, otherwise exit 2 naming the missing one). The order is `vms.<name>`, then `resources`, then `vm_defaults`. The plan prints each size with where it comes from (*target*, *configuration*, *default*), and says they are estimates, never measurements. llmfit is **not needed** by the command: the sizing was done when the configuration was written. A VM that needs more than the hypervisor has is exit 4 at `plan`, never worked around.
- `host_reserve_memory_mb` (default 1024, decided 2026-12-18): the memory the VMs **leave to the hypervisor**: the memory check refuses (exit 4) when the VMs together need more than what is free **minus this reserve**, and the plan prints the figure used.
- `autostart` (default `true`, one field for the whole topology, not per VM): whether the domain starts again when the hypervisor does. A local AI is a service, and a stack that stays down after a reboot is the first thing an administrator would hit.
- **No credential in this file**: there is none to give, libvirt is reached as the user running the command.

## What `apply` calls on the hypervisor

The same tools as `vm.sh`, so that what runs in the tests is what runs for the administrator:

| Step | Command | Notes |
| --- | --- | --- |
| Check | `virsh` (`list`, `net-info`, `pool-info`, `nodeinfo`, `pool-dumpxml`), the presence of `/dev/kvm` | Network and pool exist and are active, KVM is usable (`/dev/kvm` exists, [decision 3 of the approval](#decisions-of-the-approval)), memory and disk of the pool (**the disk counted is the virtual size** of each VM, `disk_gb`, so that a pool that could not hold the disks if they filled up is refused, decided 2026-12-18). **Every `virsh` runs with `LC_ALL=C`**, and existence is tested by listing (`list --all --name`, `net-list --all --name`, `pool-list --all --name`), because `virsh` answers exit code 1 to every failure and only its message tells them apart ([run of 2026-12-18](#run-of-2026-12-18-on-wsl2)). Memory: the total is `nodeinfo`, what is left is the total minus the `Max memory` of the running domains, **minus `host_reserve_memory_mb`** (the `free` of `nodememstats` counts the cache as used, 142 MB free of 11.8 GB in the run) |
| Find existing | `virsh list --all --name`, then `virsh metadata` on each | A domain of the name that has no topology mark is exit 2 |
| Disk | A resized copy of the cached image made with `qemu-img` (`resize`), then `virsh vol-create-as` and `vol-upload` | In the pool, named `<domain>.qcow2`; the cached base image is never modified. **A full copy, not a backing file**: libvirt deletes a volume that other disks depend on without a word, so a base volume in the pool would break them |
| Seed | `xorriso` (a `cidata` ISO of `user-data`, `meta-data` and `network-config`), `vol-upload` | `<domain>-seed.iso`: hostname, user, public key, and the `network-config` (DHCP on any ethernet card) that `vm.sh` on `main` added because the Debian cloud images bring no network up from the seed alone ([#82](https://github.com/Dimsi-BS/easy-cs-ai/pull/82)); nothing else, no script. Ubuntu did not need it in the run below; Debian not tried here |
| Create | `virt-install --import` | `--cpu host-passthrough`, `--osinfo` of the image **when the host's osinfo-db knows it, otherwise `detect=off,require=off`** (as `vm.sh` does), the network, the two disks, `--noautoconsole` |
| Mark | `virsh metadata --config` | [Below](#marks) |
| Autostart | `virsh autostart` | When `autostart` is on |
| Address | `virsh domifaddr --source lease` (`agent` as a fallback if the guest agent is there; `arp` is not relied on) | The address on the network, read again after the VM runs |
| Destroy | `virsh shutdown` then `destroy`, `undefine --nvram`, `vol-delete` | Only marked domains and their own volumes |

The tools (`virsh`, `virt-install`, `qemu-img`, `xorriso`, `gpgv`, `ssh`, `curl`, `jq`) are **needed only by `kvm`**: the command checks them first and exits 4 naming what is missing **and the line to install it on Ubuntu and Debian** (the only hosts tested): `sudo apt install libvirt-clients virtinst qemu-utils xorriso gpgv openssh-client curl jq` limited to the packages of the missing tools (`virsh`: `libvirt-clients`, `virt-install`: `virtinst`, `qemu-img`: `qemu-utils`, `gpgv`: `gpgv`). It does not install them. The user must be able to use libvirt (group `libvirt`); the command does not need `root`. The command talks to **`qemu:///system` only** (amended 2026-12-18): no `--connect` option and no `uri` field in the target. `qemu:///session` has no libvirt-managed network, so its VMs are not reached by `deliver`; it is not a mode of this version.

## What a VM is made of

Written here and not left to `vm.sh` (decided 2026-12-18): `vm.sh` takes it from `kvm_create` ([decision 4](#decisions)) and not the other way round.

- **The seed** is an ISO `cidata` of three files and **nothing else, no script and no secret**: `user-data` (`#cloud-config`: `hostname` the name of the VM in the configuration; one user, `ssh.user` of the target, with `sudo: ALL=(ALL) NOPASSWD:ALL`, `shell: /bin/bash`, `lock_passwd: true` and the `.pub` of `ssh.identity_file` in `ssh_authorized_keys`; `ssh_pwauth: false`), `meta-data` (`instance-id` made of the domain name and the time, `local-hostname`) and `network-config` (version 2, DHCP on any ethernet card).
- **`virt-install --import`** is called with: `--name` the domain, `--memory` (MB) and `--vcpus` of the sizes, `--cpu host-passthrough`, the root disk (`--disk vol=<pool>/<domain>.qcow2,bus=virtio`), the seed (`--disk vol=<pool>/<domain>-seed.iso,device=cdrom`), `--network network=<network>`, `--osinfo` of the image when the host's osinfo-db knows it and otherwise `detect=off,require=off`, `--graphics none` and `--noautoconsole`. **The firmware is not set**: it is the one `virt-install` chooses.

## The image

The base image is a **cloud image**, downloaded once, **verified**, and cached in `~/.cache/easy-cs-ai/images` (as `vm.sh` does for Ubuntu), **never in the pool's directory**: a run on WSL2 showed that `/var/lib/libvirt/images` is not readable by a user of the `libvirt` group, so the command only reaches the pool through `virsh vol-*` ([run of 2026-12-18](#run-of-2026-12-18-on-wsl2)). The image must run cloud-init (it reads the seed).

**The four ways to name an image** (decided 2026-12-18, so that the administrator is never stuck on an image with a known vulnerability). `image.sha256` is the SHA-256 the administrator gives:

| In the target | What is downloaded | What is checked |
| --- | --- | --- |
| `name` | The latest build of the known image ([table](#the-known-image)) | The **signature** of the list of sums, then the sum of the image |
| `name` and `sha256` | The same, **pinning a build** | The signature, then the sum of the list **equal to** `sha256`: if the published build has moved, exit 4 showing both sums (the administrator updates `sha256` or drops it) |
| `url` and `sha256` | The file at `url` (another release, a dated build) | The sum `sha256` **only**: the administrator is the source of trust, there is no signature to check |
| `path` and `sha256` | Nothing (a file already there, an air-gapped hypervisor) | The sum `sha256` only |

A sum that does not match is exit 4 and nothing is created. An image that is not the known one is **not tested** by the project and the plan says so; `sha256` is a SHA-256 (a Debian image, which publishes SHA-512, is given by `url` with the SHA-256 the administrator computed).

**The cache is verified against the sum noted when the image was downloaded**, kept next to it (`<file>.sha256`), **never against the list of the day**: the directory `release` moves with each build, so the list of today no longer describes the image of yesterday. A cached image is kept and used while its own noted sum matches (no network), and the administrator deletes it to download again. A cache entry has no noted sum for an image given by `path`.

### The known image

`image.name` selects a known one: **`ubuntu-24.04` only in this version**, the only image run by `kvm` and `vm.sh`; Debian is out of rc4 and waits for its own work ([run of 2026-12-18](#run-of-2026-12-18-on-wsl2)).

| Field | `ubuntu-24.04` |
| --- | --- |
| Base | `https://cloud-images.ubuntu.com/releases/noble/release/` |
| Image | `ubuntu-24.04-server-cloudimg-amd64.img` |
| List of sums, signature | `SHA256SUMS`, `SHA256SUMS.gpg` (detached) |
| Key | *UEC Image Automatic Signing Key*, fingerprint `D2EB 4462 6FDD C30B 513D 5BB7 1A5D 6C4C 7DB8 7C81` |

The signature was **checked on 2026-12-18** (`gpgv`, with the `ubuntu-cloudimage-keyring.gpg` of the `ubuntu-keyring` package of Ubuntu: *Good signature*). **The keyring file is shipped in the package** (the binary keyring with that one key, its fingerprint pinned in the code) and the signature is checked with `gpgv` against it only, never against the user's keyring and never with a key fetched from a network; renewing the key is a new version of the package. A bad signature is exit 4. `gpgv` is one of the tools of `kvm` below. **Implemented** in [`vm_script/lib/image.sh`](../vm_script/lib/image.sh) (`image_ensure`, `image_status`, `image_untested`), a library `kvm` calls and `vm.sh` can: it takes the four fields of `image` and prints the path of the verified file; exit 2 when the fields do not describe one image, 4 for a bad signature, a sum that differs, a pinned build that moved, a missing `gpgv` or keyring, 5 when a download fails. The keyring is `package/ubuntu-cloudimage-keyring.gpg` (extracted from the `ubuntu-keyring` package, **only** the key `D2EB…7C81`: the 2012 *Cloud Image Builder* key that the original file also holds is not in it), and the library also requires the *primary* key reported by `gpgv` (`VALIDSIG`) to be that fingerprint. `vm.sh` still has its own download and sum check, with no signature (it also runs Debian, which publishes SHA-512): moving it onto the library is not done. **The refusal of `resources.gpu_memory_gb` (exit 2) is not in this layer**, which sees only the image: it stays with `kvm`, with the sizes. Other distributions are outside the targets of the project ([spec: script contract](spec-script-contract.md)).

## Marks

The keys and the rules are those of the [marks of every integration](spec-integration-commands.md#marks). libvirt has no tags: a domain carries them in its **`<metadata>`** (a namespace of the project, written with `virsh metadata --config`), which libvirt keeps with the definition of the domain and which `virsh dumpxml` shows. **Format** (decided 2026-12-18): **one element** in the namespace `urn:easy-cs-ai:marks:1`, key `ecsai`, with **one attribute per key** of the common marks (`topology`, `vm`, `version`, `phase1`, `phase2`; a key with no value has no attribute), for instance `<marks topology="local-ai" vm="engine" version="1.4.0" phase1="g-20261218-1"/>`. It is read with `virsh metadata <domain> urn:easy-cs-ai:marks:1 --config` (the error *metadata not found* is a domain with no mark, [run of 2026-12-18](#run-of-2026-12-18-on-wsl2)) and written with `virsh metadata <domain> urn:easy-cs-ai:marks:1 --key ecsai --set '<xml>' --config`, which **replaces the whole element**: a mark changes by reading the element, changing the attribute and writing it all again, under the [lock of the topology](spec-integration-commands.md#decisions).

## Reaching the VMs

`deliver` runs on the hypervisor and reaches the VMs **directly** on the virtual network, so none of the problems of the CloudStack integration (a public address, a rule for port 22, a bastion) exist here, as long as the network is one the hypervisor routes to. The hosts document is the common one ([spec: deliver](spec-deliver.md#the-hosts-document)); what KVM gives it is the address of each VM.

- **Addresses.** libvirt's NAT networks hand out leases by MAC address and the lease of a domain is stable in practice, but nothing guarantees it. `apply` reads the address again each time and hands it to `deliver`; the **link file of an engine VM names the addresses its certificate covers**, which are the machine's own at install, so an engine VM whose address changes later is the case [`relink`](spec-maintenance-commands.md#4-easy-cs-ai-relink) is for. A fixed address (a DHCP reservation) is [later](#later-steps).
- **The administrator's machine is the hypervisor**, so the key transit of phase 2 stays on it.
- **Host keys and `host_key_fingerprint`.** `kvm` **does not fill `host_key_fingerprint`**: it copies into the hosts document the one the target gives for a VM, if any, and otherwise leaves the VM on trust on first use ([rules of the connection](spec-deliver.md#rules-of-the-connection)). Neither libvirt nor cloud-init gives the host key of a new VM out of band, and the seed holds nothing but the name, the user and the public key. So the fingerprint serves a VM that already exists (a re-run, a VM of the administrator) or an image whose host keys are known. Reading it from the console log of the VM at its first boot (`virsh console` or the log of the domain) is a possible later step, to verify (the first boot prints the keys only if the image's cloud-init is set to).

## Tests

- **Unit tests (`bats`)**, with **fake `virsh`, `virt-install`, `qemu-img`, `xorriso` and `gpgv`** (stubs on the `PATH` that record their arguments and keep a small state of domains, pools and networks in files; a local HTTP server or a `file://` folder gives the list of sums, its signature and the image), for the [tests common to every integration](spec-integration-commands.md#tests) and: a domain without the mark is exit 2 and never touched, nor destroyed; the seed holds the key and no script and no secret; a missing network, pool, image or tool is exit 4 before any write; the sizes (the `resources` of the configuration, the override of `vms.<name>` field by field, the fallback to `vm_defaults`, a `vm_defaults` that is incomplete is exit 2) against the hypervisor; `destroy` with and without `--delete-disks`, the creation of the network `default` (and the refusal of any other missing one), and the warning of a size that differs from an existing domain (vCPU, memory and disk read as the spec says). Also, one test for each decision of 2026-12-18 that has a behaviour:
  - **Sizes and capacity**: the order `vms.<name>`, `resources`, `vm_defaults` and the origin printed per size; not enough memory (with `host_reserve_memory_mb`) or disk (virtual sizes) is exit 4 in `plan` and in `apply`, before any write; a VM with `gpu_memory_gb` is exit 2.
  - **Image**: the four forms (`name`; `name` and `sha256` equal and different, exit 4 showing both sums; `url` and `sha256`; `path` and `sha256`), a bad signature and a bad sum are exit 4 with nothing created, the cache is checked against its noted sum and never against the list of the day (a moved list does not invalidate it), a tampered cache is downloaded again, and an image other than the known one is said *not tested* in the plan.
  - **Marks**: the element is written and read in the namespace `urn:easy-cs-ai:marks:1` with one attribute per key; a change of a mark keeps the other attributes (the `--set` replaces the whole element); a domain with no mark (*metadata not found*) is told from a failure of libvirt.
  - **Existing domains**: a marked domain that is shut off is started and the plan says *start*; a *paused* or *crashed* one is blocked (exit 4); `status` and `plan` list apart a domain of the same prefix without the mark.
  - **Failure and runs**: a creation that fails before its mark removes the volumes and the domain of this run and nothing made before; a second `apply` at the same time on the same topology is exit 4 (the lock); `ssh.wait_s` ends the wait for an address and a VM with none is blocked; the address is read again at each run.
  - **Network**: a network with no `<dhcp>` is exit 4; one with no `forward` is accepted with a warning.
  - **Tools**: a missing tool is exit 4 with the `apt` line limited to the missing packages (`gpgv` included).
- **Integration** on a real hypervisor, by hand like the other scenarios ([tests/integration](../tests/integration/README.md)): `multi-vm.sh` is the model. `vm.sh` creates its VMs with `kvm_create` from the package ([decision 4](#decisions)), so the creation the scenarios run is the code of the command; `multi-vm.sh` does not call the command: a new scenario, **`tests/integration/kvm.sh`**, runs `kvm apply` end to end ([decision 9](#decisions)) and **only the situations of a normal use** (decided 2026-12-18): `plan`, `apply`, `apply` again (nothing to do), a domain of the same name without the mark (exit 2 at `plan`), `status`, `destroy` (the disks stay), `apply` again (exit 4, a stale volume), `destroy --delete-disks`, `apply` again, `destroy` at the end. A forced failure of the creation (its clean-up) and a reboot of the hypervisor (the autostart and its order, [open question](#open-questions)) are left to the unit tests and to a run by hand. Until it is run, the command is *implemented, not verified*; the part already verified is the one `vm.sh` shares (the image, the seed, `virt-install`).

## What it relies on

- The [configuration of version 2](spec-config.md) and `script` (one script per VM, the folder per generation): implemented.
- **The common specifications**, accepted and implemented: [the commands of an integration](spec-integration-commands.md) (the library `vm_script/lib/integration.sh`, which `integration-kvm.sh` completes) and **`easy-cs-ai deliver`** ([spec](spec-deliver.md)). `kvm apply` cannot deliver anything until `deliver` exists, so the order of the work is the library and `deliver` first, **and `deliver` is run on real VMs before `kvm` is written** (the VMs of `multi-vm.sh`, which already exist, decided 2026-12-18, so that its defects are found without creating VMs), then `kvm` ([to run for real](../TODO/verify-kvm-integration.md)); `kvm apply --create-only` and `plan` need nothing of `deliver` and can be written once the library is.
- The generation's [link script](spec-multi-vm.md#the-link-script) and `run-phase`: implemented.
- No change to the install scripts, to `nginx.sh` or to the status document.

## Not in this version

- **A remote hypervisor** (`qemu+ssh://`): the command is run on the machine that hosts the VMs. A remote libvirt would mean the VMs' network is not the administrator's, which is the bastion problem again.
- **Bridged and macvtap networks** (no lease to read, [decision 1](#decisions) and [the target](#the-target-file)), **creating a network other than `default`** ([decision 1](#decisions)), DHCP reservations, firewall rules on the hypervisor: the network is the administrator's, named in the target.
- **GPU passthrough.** `vm.sh` can hand PCI devices to a VM (`ECSAI_VM_GPU`) for the vLLM scenario, but the project has not run a GPU stack in a VM of a topology; `plan` and `apply` **refuse** (exit 2, naming the VM, decided 2026-12-18) a configuration in which a VM has a `gpu_memory_gb` in its `resources`: a GPU VM cannot be made yet and a VM without the GPU would be a silent change. The target has no `gpu` field yet. A later step.
- **Changing a VM that exists** other than by a new generation of scripts run again: `apply` never resizes or recreates a VM. `plan` **warns** when the size asked (target, configuration or `vm_defaults`) differs from the one of the existing domain (vCPU and memory from `virsh dominfo`, `CPU(s)` and `Max memory` in KiB converted to MB; the disk from `virsh vol-info --bytes` of the volume `<domain>.qcow2`, its virtual `Capacity`; a domain whose volume cannot be found is said in the plan), saying it is ignored and that destroying the VM (`destroy --delete-disks`) then applying again is how to change it.
- **Several hypervisors in one topology**, and clusters (oVirt, Proxmox, OpenStack): one hypervisor, one libvirt.
- **Reading inside the VMs** (status of the stack, models served, use): the [status document](spec-cloudstack.md#the-status-document).
- **Other guest distributions** than the targets of the project.

## Later steps

In this order, each a change of its own, after the first real run: (0) `vm.sh` sourcing `vm_script/lib/integration-kvm.sh` ([decision 4](#decisions)); (1) fixed addresses (a DHCP reservation in the network of the target); (2) GPU passthrough, from the work of `vm.sh`; (3) a network other than `default` created by the command when the target asks for one; (4) a remote hypervisor, through a bastion in `deliver`; (5) the lifecycle scenarios run through `kvm apply`, if `kvm.sh` shows it is worth it.

## To verify on a real hypervisor

In this order, each can change the design. The [run of 2026-12-18 on WSL2](#run-of-2026-12-18-on-wsl2) did part of points 1 to 4 and 6; what it left is named in each point.

1. **`virsh metadata --config`** keeps the marks across a restart of `libvirtd` and of the domain, and `virsh metadata` is readable by a user of the `libvirt` group on `qemu:///system`.
2. **`virsh domifaddr --source lease`** gives the address on the networks the target may name (NAT yes, bridged and macvtap no: `agent` or `arp`, which needs the guest agent or traffic); what to do on a network with no lease.
3. **A disk of the pool made from the cached base image** (backing file or full copy, and the `vol-upload` of a resized image) on the pool types users have, and the permissions the pool's directory needs for `qemu`.
4. **`virt-install --osinfo`** names for Ubuntu 24.04 and for the Debian versions of the targets, on the versions of `virt-install` of the supported distributions.
5. **A user without root** can do all of the above, including `/dev/kvm`, on Ubuntu and Debian with the packages named in the [integration tests](../tests/integration/README.md#what-you-need).
6. **Autostart** brings the stack back after a reboot of the hypervisor. **Measured: the order is not controlled** (run above), so the web VM may start before the engine VM. What to do about it is open: the web VM's endpoint needs the engine up (the link file does not), so either `deliver` and the install scripts already wait for it, or the stack needs a wait on the web side. To check on the first real reboot.
7. **Nested KVM** (the hypervisor is itself a VM, WSL2 included): which of the above holds, since the integration tests already run there.

## Run of 2026-12-18 on WSL2

A first check by hand of points 1 to 4 and 6 above, on Ubuntu 24.04 under WSL2 (nested KVM, libvirt 10.0.0, `virt-install` 4.1.0, osinfo-db of May 2024), as a user of the groups `libvirt` and `kvm` without root, with throwaway objects named `spike-kvm-*` (all deleted afterwards; the existing domains were only read). A second run downloaded the Ubuntu 24.04 cloud image (607 MB, checked against the published SHA256SUMS) and booted one throwaway VM from volumes of the pool, as [the table above](#what-apply-calls-on-the-hypervisor) describes, then deleted it.

| Point | Result |
| --- | --- |
| 1. Marks | **Holds**, including a restart of `libvirtd` (`systemctl restart libvirtd`: the mark is read back unchanged and the running domain stays up). `virsh metadata --config` is read back as a non-root user, kept after a start and a stop of the domain, shown by `dumpxml --inactive`; a mark set with `--live` is **not** kept, so `--config` is required. A domain with no mark answers `metadata not found`, an error the command can tell from a failure of libvirt. |
| 2. Address | `domifaddr --source lease` works on a libvirt network (a custom NAT one, and `default`: a booted VM had its lease after about 45 s and answered on SSH 15 s later, so `apply` must wait for the lease, not read it once). `--source agent` fails without the guest agent, `--source arp` fails on WSL2 (`wrong nlmsg len`): **only `lease` is relied on**. Bridged and macvtap networks: not tried. |
| 3. Disks | `vol-create-as` and `vol-upload` work for a user without root: a plain volume, a resized image (virtual size read with `qemu-img info`, volume made at that size), the `cidata` ISO built with `xorriso`. **Findings:** the pool's directory is not readable by the user (the image cache lives outside it, [the image](#the-image)); libvirt deletes a base volume while another volume has it as backing file, so the disks are **full copies**. **A VM booted from them**: `virt-install --import` with the paths from `virsh vol-path`, the seed as a `cdrom`, `--osinfo ubuntu24.04`. The volumes made by a user without root are `root:root 0600` until the domain starts, then libvirt gives them to `libvirt-qemu`: no permission to set. cloud-init read the seed, created the user with the key, and grew the root filesystem to the 10 GB of the resized disk. The mark and the autostart were set on the running domain. |
| 4. `--osinfo` | `ubuntu24.04`, `ubuntu22.04`, `debian11` and `debian12` are known; **`debian13` is not** on this osinfo-db, hence the fallback `detect=off,require=off`. |
| 6. Autostart | The flag is set and cleared by `virsh autostart`. libvirt starts the autostart domains **once per boot of the host** (a restart of `libvirtd` starts none while `/run/libvirt/qemu/autostarted` exists; with it removed, as after a boot, all started). **The order is not the one the administrator expects**: three domains defined as `zeta`, `alpha`, `mid` started as `mid`, `alpha`, `zeta`, neither the order of definition nor the alphabetical one, about 0.4 s apart. So "engine VM first" cannot be asked of libvirt. |
| 5 and 7 | A user without root did all of the above; nested KVM (WSL2) works. |
| Check and find existing | `virsh` exits **1 for every failure**: missing network, missing pool, missing domain, no mark, libvirt unreachable (`failed to connect to the hypervisor`, also for a bad URI), a volume that exists (`storage volume … exists already`). Only the message differs, so the command runs `virsh` with `LC_ALL=C`, tests existence by listing, and tests the connection first with one `virsh list` (exit 5 when it fails). `nodeinfo` gives the total memory only; `nodememstats` `free` is not what is left (see [what `apply` calls](#what-apply-calls-on-the-hypervisor)). `net-info` and `pool-info` give `Active` / `State`, `Available` in a form that parses. Finding the marked domains is one `virsh metadata` per domain: 7 domains in 0.8 s. |
| Not tried | A VM of Debian 12 or 13 (the seed's `network-config`, above): Debian is out of rc4 and "targeted, not run" ([supported distributions](supported-distributions.md)), so it waits for its own work, not for this specification; a bridged or macvtap network, a real reboot of the hypervisor (the order of the autostart was measured by removing the flag file, not by rebooting). |

## Run of 2026-12-31 on WSL2

The scenario [`tests/integration/kvm.sh`](../tests/integration/kvm.sh), **43 checks passed**, on the same machine as the run above, as a user without root, on a NAT network of its own: `plan`; `apply` of an engine VM and a web VM from the cached image, with phase 1, phase 2, the marks and the autostart (healthy components, the model linked in LibreChat); a second `apply` (the same domains); a domain of the same name with no mark (exit 2); `status`; `destroy` (volumes kept); `apply` on them (exit 4); `destroy --delete-disks`; `apply` again.

It found one defect, which the fake had not reproduced: `virsh pool-list --name` pads the names with spaces, so an active pool was reported missing (fixed).

Not covered: the download of the image by `apply` (it was cached), the creation of the network `default`, a reboot of the hypervisor, Debian, a hypervisor that is not WSL2.

## Open questions

- **The order of the VMs after a reboot of the hypervisor.** libvirt starts the autostart domains in an order nobody controls ([run of 2026-12-18](#run-of-2026-12-18-on-wsl2), point 6), so the web VM can be up before the engine VM. Does the stack cope (the web VM's endpoint waits for the engine), or must the web side wait for it, or must `kvm` do something? To settle on the first real reboot.
- **DNS names** of the VMs (libvirt's dnsmasq resolves them on a NAT network) as an alternative to addresses, with the certificate's names, to look at after the first real run ([decision 10](#decisions)).
