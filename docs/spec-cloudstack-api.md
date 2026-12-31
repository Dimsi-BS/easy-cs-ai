# Spec: a first CloudStack integration through its API (`easy-cs-ai integration cloudstack`)

[← Back to docs](README.md)

**Status:** proposed, specification only, **to approve before any code** ([AGENTS.md](../AGENTS.md)). Nothing of this is written. **Decision (developer, 2026-12-05):** before the [page of the CloudStack UI](spec-cloudstack.md) (a Rust core built for WebAssembly, contributed upstream), the first integration is **a command of the CLI that calls the Apache CloudStack (ACS) API** from the administrator's machine to create the VMs of a configuration, then hands them to the SSH delivery. What every integration shares is in two specifications **accepted on 2026-12-11**, which this one builds on and does not repeat: [the commands of an integration](spec-integration-commands.md) (target file, generation, plan/apply/marks loop, verbs, exit codes, library) and [`deliver`](spec-deliver.md) (the SSH delivery: hosts document, host keys, phase 1 and phase 2). What stays here is what only CloudStack does. **No user-data, no cloud-init to run a script**, no server, no UI, no Rust, no change to the install scripts. The facts about ACS come from its documentation read on 2026-12-05 (see [research](#research-and-feasibility)); **no CloudStack instance was run**, so every premise is listed in [to verify](#to-verify-on-a-real-instance).

## Decisions

Settled with the developer on 2026-12-05. The host keys, the automated phase 2 and the separate `deliver` command moved to [spec: deliver](spec-deliver.md#decisions), which both integrations share. Specific to CloudStack:

1. **ACS calls are signed by the tool** (`curl`, `openssl`, `jq`); CloudMonkey as a second backend only if a real use asks for it.
2. **Names**: `easy-cs-ai integration cloudstack ...` for ACS; the delivery is `easy-cs-ai deliver`, and KVM is the other integration (`easy-cs-ai integration kvm`). Both are values of the command `integration` ([decision](decision-integration-command.md)).
3. **`destroy` keeps the data disks** unless `--delete-data-disks` is given, after a listing and a confirmation; the target file has no `destroy` section.
4. **A VM left untagged is reported, never adopted** (developer, 2026-12-11). `deployVirtualMachine` has no tag parameter, so a `createTags` that keeps failing (three tries) leaves a VM that nothing tells from one made by hand. `apply` reports it (exit 1) with the `createTags` command to run by hand; as long as it has no tag, the next `apply` refuses it (exit 2), by the [common rule](spec-integration-commands.md#principles) that a resource without the mark is not ours. A marker written by the deploy itself (`details`, `displayname`) was considered and left aside: it cannot be verified without a real ACS.
5. **VMs are named `<name_prefix>-<topology>-<vm>`, default prefix `ecsai`** (developer, 2026-12-11): the optional common field [`name_prefix`](spec-integration-commands.md#the-target-file), the same as in `kvm`. The prefix makes the VMs of the tool easy to tell in the ACS UI and a clash with a VM made by hand less likely; **it is not a mark**, so a VM whose name starts with it is never adopted for that reason (decision 4 stands). The name is also the hostname the VM gets.

## Purpose

Today the administrator generates the scripts (`config new`, `script`, [several VMs](several-vms.md)), creates each VM in CloudStack by hand, copies each phase 1 script to its VM and runs it, copies the link files between VMs and runs the phase 2 scripts. This spec removes all of that manual work and nothing else:

```text
configuration (cloud-agnostic) ──script──► phase 1 and phase 2 scripts      (exists)
                                                  │
CloudStack target file (zone, offering, template, network, SSH) ─┤
                                                  ▼
 easy-cs-ai integration cloudstack apply ──► ACS API : create the VMs, tag them
                            ──► SSH      : run phase 1 on every VM, carry the link files, run phase 2
```

It is the **simple first step** of the [CloudStack integration](spec-cloudstack.md): it needs only the ACS API and SSH, reuses the generator as it is, and gives the real feedback the page needs before being designed for good. Everything created carries the [tags of the page spec](spec-cloudstack.md#tags), so that the page can adopt, later, what this command made.

## Principles

The principles of every integration are in [spec: the commands of an integration](spec-integration-commands.md#principles). What is specific to CloudStack:

1. **ACS is used to create and find the VMs**, never to run anything in them (no `userdata`): the scripts are delivered by [`deliver`](spec-deliver.md).
2. **The ACS secret key signs and is never written.** The credentials are those of the [next section](#credentials).
3. **Only the VMs, at first.** The command creates VMs, their instance group and their tags. It creates **no network, no firewall or security-group rule, no key pair, no template**: the plan lists them as *to do by hand* (22 for the command itself, 443 of each proxy, 8443 of the chat interface) and the target file names those that exist. The rules are a [later step](#later-steps).
4. **The references are resolved by listing**: zone, offering, template, network, key pair and the VMs of the group. Two templates of that name, or an offering that does not exist, is exit 2 before anything is created.

## Commands

```text
easy-cs-ai integration cloudstack plan    <config> --target <target-file>
easy-cs-ai integration cloudstack apply   <config> --target <target-file> [--yes] [--create-only]
easy-cs-ai integration cloudstack status  <config> --target <target-file>
easy-cs-ai integration cloudstack destroy <config> --target <target-file> [--expunge] [--delete-data-disks] [--yes]
```

Options of CloudStack, on every verb: `--profile <name>` (the [CloudMonkey profile](#credentials)), `--insecure-http` (a lab) and `--job-timeout-s <s>` (the ACS jobs, default 1800 seconds; `job_timeout_s` in the target file).

The behaviour of the four verbs, the [generation](spec-integration-commands.md#the-generation) (found from the marks, no option), `--json`, `--dry-run`, `--create-only`, the marks and the exit codes is that of [spec: the commands of an integration](spec-integration-commands.md#commands); the delivery is [`deliver`](spec-deliver.md). What CloudStack adds:

- **`plan`** prints per VM the offering, the template, the zone, the network, the key pair and the name, and for a VM that exists whether SSH answers. It lists the resources it does not create (the ports to open).
- **`apply`**: its **create** step is `deployVirtualMachine` (no `userdata`, the key pair given), waits for the jobs, then tags; the addresses it reads and the marks it writes are those of [what `apply` calls on ACS](#what-apply-calls-on-acs), and its hosts document is [built as below](#the-hosts-document).
- **`status`** says what ACS knows (state, address as ACS reports it, offering, the progress tags); the [status document](spec-cloudstack.md#the-status-document) of the page spec is not needed here.
- **`destroy`** runs `destroyVirtualMachine` on the VMs carrying the topology tag (`--expunge` also expunges). **The data disks are kept** (listed in the message, so that the administrator knows what remains); `--delete-data-disks` removes them after listing them and a second confirmation, since models and accounts are lost with them.
- **Exit codes** are [the common ones](spec-integration-commands.md#exit-codes). In CloudStack: 1 an ACS job that failed; 2 a name that matches several resources; 4 a name of the target not found in ACS, or no credentials; 5 ACS unreachable or refusing the credentials (HTTP 401, TLS failure).

## The target file

JSON, `schema_version` 1, a human-written file kept next to the configuration. It names things; the command resolves the names to ids by listing.

```json
{
  "schema_version": 1,
  "endpoint": "https://acs.example.org/client/api",
  "topology": "local-ai",
  "zone": "Zone-1",
  "network": "guest-net",
  "keypair": "ops-key",
  "ssh": { "user": "ubuntu", "identity_file": "~/.ssh/ops-key", "port": 22 },
  "vm_defaults": { "template": "Ubuntu 24.04", "service_offering": "medium" },
  "vms": {
    "engine": { "service_offering": "gpu-large", "root_disk_gb": 200 },
    "web":    { "address": "203.0.113.20" }
  }
}
```

- `endpoint`: the URL of `/client/api` (the management server, or a reverse proxy in front of it). `https` only unless `--insecure-http` is given for a lab.
- `topology`, `ssh`, `vm_defaults` and `vms` are the [common fields of the target file](spec-integration-commands.md#the-target-file) (with the optional `name_prefix`, [decision 5](#decisions)), with the `address`, `ssh_port` and `host_key_fingerprint` of a VM (the last is optional and [not filled by `cloudstack`](#the-hosts-document)); here `topology` also names the **instance group** and the tag `easy-cs-ai.topology`.
- In `vms.<name>`, `template` and `service_offering` are **names** (resolved by `listTemplates` with `templatefilter=executable` and `listServiceOfferings`; an id is accepted when written `id:<uuid>`). `root_disk_gb` maps to `rootdisksize`; without it, the `disk_gb` of the [`resources`](spec-config.md#resources) of the VM in the configuration is used, when it has one.
- `keypair`: an existing ACS key pair, given to `deployVirtualMachine` (`keypairs`); it is how the template puts the public key in the VM. `ssh.identity_file` is the matching private key. `ssh.user` is the user the template creates (it varies by template); the plan checks that it has `sudo` without a password.
- `vms.<name>.address` and `ssh_port` are what the [common file](spec-integration-commands.md#the-target-file) says; in CloudStack the typical case is a public IP in front of an isolated network with a port forwarding. Without `address` the command uses the address of the VM's default NIC as ACS gives it.
- **No credential in this file**: the [common refusal](spec-integration-commands.md#the-target-file) already covers `apikey` and `secretkey`.
- The ACS compute offering is the administrator's choice. The command **warns** when it sees that an offering is smaller than the [`resources`](spec-config.md#resources) of that VM in the configuration (the recommended VM of [model fit](spec-model-fit.md)), never blocks on it; the comparison is the [library's](spec-integration-commands.md#commands), the integration only gives the size of the offering through its `_size` hook (an offering with no fixed figure, custom or GPU, gives none and the library says so); sizing in ACS terms (custom offerings, GPU) is the page's job ([not in this version](#not-in-this-version)).

## Credentials

The administrator's own ACS **API key and secret key** (the pair of the account that will own the VMs), read in this order, the first found:

1. the environment (`ECSAI_CLOUDSTACK_API_KEY`, `ECSAI_CLOUDSTACK_SECRET_KEY`, or file variants `…_FILE`);
2. the profile of [CloudMonkey](https://github.com/apache/cloudstack-cloudmonkey) (`~/.cmk/config`, the profile named by `--profile`), so that an administrator who already uses `cmk` has nothing to enter; read only, never copied.

The command never asks for, nor stores, a password; it does not use the session login (`login`) and **never the unauthenticated integration port** (`integration.api.port`, 8096), which has no authentication. The key pair is generated by the ACS administrator or in the ACS UI; the command does not create keys. The secret key is used only to sign.

## Talking to the API

All from what the [developer guide](https://docs.cloudstack.apache.org/en/4.22.1.0/developersguide/dev.html) states:

- **Request**: `POST <endpoint>` with `command`, `response=json`, `apiKey` and the parameters as a form body (the key never appears in a URL).
- **Signature**: the parameters (signature excluded) are sorted by name, each value URL-encoded (spaces as `%20`), the whole string lowercased, signed with HMAC-SHA1 under the secret key, base64-encoded, URL-encoded, and sent as `signature`. The guide contradicts itself (values "case-sensitive" yet lowercased in the signed string): the real server is the judge, see [to verify](#to-verify-on-a-real-instance). The implementation is `curl` and `openssl dgst -sha1 -hmac` in bash, with `jq` for the answers, as [the scripting decision](decision-scripting-language.md) asks, and a fake server for the unit tests. The secret key is therefore visible in the process list of the administrator's own machine during a call (an argument of `openssl`): stated as a limit, and the reason why a `cmk` backend is an [open question](#open-questions).
- **Asynchronous commands** (`deployVirtualMachine`, `destroyVirtualMachine`) return a `jobid`; the command polls `queryAsyncJobResult` (`jobstatus` 0 in progress, 1 done, 2 failed with `jobresultcode` and `jobresult`) every few seconds up to `--job-timeout-s` (default 1800 seconds), and prints the error as ACS gives it. The guide gives no polling interval or timeout: the values are ours.
- **Throttling**: ACS can limit the calls (`api.throttling.*`, off by default, not shared between management servers). A refused call is retried with a growing delay, three times, then exit 5.
- **Pagination**: every `list*` call is read whole (`page`, `pagesize`).
- **Errors**: HTTP 401 (bad signature, missing key, missing right) is exit 5 with the message of ACS; any other error text is printed as given.

## What `apply` calls on ACS

| Step | ACS command | Notes |
| --- | --- | --- |
| Resolve | `listZones`, `listServiceOfferings`, `listTemplates` (`templatefilter` is required), `listNetworks`, `listSSHKeyPairs` | By name; ambiguous or absent is exit 2/4 before any write |
| Find existing | `listVirtualMachines` (`name`, `listall`) filtered on the group, then the tag | Identity of a VM: the hostname `<name_prefix>-<topology>-<vm>` (letters, digits and hyphens, at most 63, validated) and its instance group; the tag decides whether it is ours |
| Create | `deployVirtualMachine` | `zoneid`, `serviceofferingid`, `templateid`, `networkids`, `keypairs`, `name`, `displayname`, `group` (the topology), `rootdisksize` when given; **no `userdata`**; `startvm` default |
| Wait | `queryAsyncJobResult` | |
| Tag | `createTags` (`resourcetype=UserVm`, `resourceids`, `tags`) | The [tags](#tags-and-progress) below. `deployVirtualMachine` has no tag parameter, so `createTags` is retried (three times, growing delay) and a VM left untagged is [reported, not adopted](#decisions) (decision 4) |
| Address | `listVirtualMachines` (the NIC addresses) | Read again after the VM runs |

The group is the parameter `group` of the deploy: ACS creates the *instance group* if it does not exist ([to verify](#to-verify-on-a-real-instance)). The **configuration is not stored in ACS** at this step (the page spec's [annotation on the group](spec-cloudstack.md#where-a-topology-lives) stays an option): the file stays on the administrator's machine, and `apply` takes it again as input.

### Tags and progress

The [marks of every integration](spec-integration-commands.md#marks) written as tags: the [tags of the page spec](spec-cloudstack.md#tags) (`easy-cs-ai.topology`, `easy-cs-ai.vm`, `easy-cs-ai.version`) plus `easy-cs-ai.phase1` and `easy-cs-ai.phase2`, which `apply` sets from the result of `deliver` (the generation of a phase reported `done`, nothing for `failed` or `blocked`).

## The hosts document

`apply` runs [`deliver`](spec-deliver.md) as [the common loop](spec-integration-commands.md#what-apply-asks-of-deliver) says; what only CloudStack does is **build the [hosts document](spec-deliver.md#the-hosts-document)**:

- `ssh` comes from the target file; the address of a VM is its `address` in the target if given, else the NIC of the network named in the target, as ACS reports it once the VM runs.
- **`host_key_fingerprint` is copied from the target file and nothing else**: ACS gives no host key (no console output in the API), so `cloudstack` never fills it, and a new VM is reached by trust on first use unless the administrator wrote the fingerprint of an image whose key is known. The plan says per VM which mode applies. Reading the key from the console of a new VM is a later step, [to verify](#to-verify-on-a-real-instance). A VM destroyed and made again gets a new key: its old fingerprint in the target is refused by `deliver`, with the message that says so.
- **Reaching the VMs** is the main prerequisite of this integration (a public address and a rule for port 22 on an isolated network, [research](#research-and-feasibility)); `deliver` only reports the VM it cannot reach, and the plan says which rule to open.

## Where it lives

The code is that of [decision 1 of the common specification](spec-integration-commands.md#decisions): the shared library `vm_script/lib/integration.sh`, and for CloudStack one file, `vm_script/lib/integration-cloudstack.sh`, with the functions `cloudstack_check`, `cloudstack_find`, `cloudstack_create`, `cloudstack_address`, `cloudstack_mark_write`, `cloudstack_mark_read` and `cloudstack_destroy` (the ACS calls of [the table](#what-apply-calls-on-acs)), plus its credentials and its target fields. Nothing goes in `install_scripts/`, which holds the scripts that run in the VMs. The `cloudstack` subcommand belongs to the CLI and runs `easy-cs-ai deliver` as a command, never sourcing it.

## Tests

- **Unit tests (`bats`)** against a **fake ACS** (a small local HTTP server answering the commands above from files), for the [tests common to every integration](spec-integration-commands.md#tests) and the signature against the guide's example (`Lxx1DM40AjcXU%2FcaiK8RAP0O1hU%3D`).
- **What `deliver` tests itself** is in its [specification](spec-deliver.md#tests); the ACS part (create, tag, group, destroy) is tested on a real ACS, **not available today**: until then it is *implemented, not verified*.

## Research and feasibility

Done on 2026-12-05 from the ACS 4.22 documentation (the earlier reading of 2026-11-06 is in [search/cloudstack](../search/cloudstack/README.md)); not tried on an instance.

| Question | Found | Consequence |
| --- | --- | --- |
| Is there a stable, documented remote API? | Yes: `/client/api`, HTTP GET or POST, `response=json`, every command in the [4.22 reference](https://cloudstack.apache.org/api/apidocs-4.22/) | Feasible with no new component |
| Authentication | API key and secret key; HMAC-SHA1 signature of the sorted, lowercased query string ([developer guide](https://docs.cloudstack.apache.org/en/4.22.1.0/developersguide/dev.html)); HTTP 401 on a bad signature | Implementable in bash with `openssl`; `cmk` implements it too |
| Is a ready CLI available? | CloudMonkey (`cmk`), a Go binary for Linux, macOS and Windows, profiles in `~/.cmk/config`, flags and environment variables `CMK_*` ([repository](https://github.com/apache/cloudstack-cloudmonkey)) | An optional backend and a source of credentials; its non-interactive syntax was not confirmed |
| Creating a VM | `deployVirtualMachine`: required `zoneid` and `serviceofferingid`; `templateid`, `networkids`, `keypairs`, `name`, `group`, `rootdisksize` ([reference](https://cloudstack.apache.org/api/apidocs-4.22/apis/deployVirtualMachine.html)) | Matches the need; no tag parameter, so `createTags` after |
| Long operations | Asynchronous: `jobid`, then `queryAsyncJobResult` (`jobstatus` 0, 1, 2) | A polling loop |
| Naming things | Lists by name with `listZones`, `listServiceOfferings`, `listTemplates` (`templatefilter` required) | The target file can use names |
| Tagging | `createTags` (`resourceids`, `resourcetype`, `tags`); the reference does not show the wire syntax of `tags` nor the accepted types | `tags[0].key` / `tags[0].value` is the syntax the UI and `cmk` use, to verify |
| Limits | Optional throttling (`api.throttling.*`, off by default) | Retry with delay |
| Running the script in the VM | **Not asked of ACS any more**: SSH, as for phase 2. What is still asked of the template is that the `keypairs` public key reaches the VM (cloud-init or the template's own mechanism, a far more common feature than the execution of a user-data script, which the admin guide calls "not supported by the community") | The cloud-init, user-data format and 24 KB size risks of the first draft **disappear** |
| Reaching the VMs | Isolated networks need a public IP and a rule; shared networks may be reachable directly ([API note](../search/cloudstack/api-resources.md#networks-and-reaching-443)) | The main prerequisite: the administrator's machine reaches port 22 of the VMs |
| An unauthenticated way? | The integration API port exists in ACS but has no authentication | **Excluded** |

**Conclusion: feasible, and simpler than the first draft**, with `curl`, `openssl`, `jq`, `ssh` and `scp` and a few hundred lines of bash around about ten ACS commands. The risk moves from the guest (cloud-init) to the network (SSH reach) and to the template (the key pair and the SSH user), both visible at once in the plan.

## What it relies on

- The [configuration of version 2](spec-config.md) and `script` (the scripts of a generation, per VM, with the folder per generation): implemented.
- `run-phase`, the link file and the link script ([spec: several VMs](spec-multi-vm.md#follow-up-scripts)): implemented; they are delivered as they are. The link script's `--host` and its checks are what the transfer relies on.
- [The commands of an integration](spec-integration-commands.md) (to write first, [TODO](../TODO/README.md)) and [`deliver`](spec-deliver.md).
- The [tags](spec-cloudstack.md#tags) and the idea of a topology of the page spec.
- No change to the install scripts, to `nginx.sh` or to the status document.

## Not in this version

- **Networks, firewall, security-group and port-forwarding rules, key pairs, templates**: listed in the plan, done by hand. In particular the **port 22 rule** the command itself needs.
- **A bastion** (`ssh -J`): a [later step](#later-steps); until then the administrator's machine reaches the VMs, or the command is run from a machine that does.
- **A user-data mode** (the script run by cloud-init at first boot, for a cloud where SSH is not reachable): not specified; it would be a second delivery of the same scripts and is only worth it if such a cloud is a real case.
- **Sizing in ACS terms** (picking the offering from the sizing, GPU offerings, custom offerings): the choice is the administrator's.
- **Reading inside the VMs** (status of the stack, models served, use): the [status document](spec-cloudstack.md#the-status-document).
- **Changing a VM that exists** other than by a new generation of scripts (a regenerated script run again): `apply` never recreates a VM.
- **Storing the configuration in ACS**, **the UI page**, the Rust core: the [page spec](spec-cloudstack.md).
- **Several accounts, domains, projects or zones** in one topology: one account, one zone, as in the page spec.

## Later steps

In this order, each a change of its own, after the first real run: (1) the rules for the ports of the stack on the kinds of network the cloud uses; (2) a bastion (`--jump`) in [`deliver`](spec-deliver.md#later-steps); (3) the configuration saved as an annotation of the group; (4) a `cmk` backend if a real use asks for it; (5) the status read from the proxy ([status document](spec-cloudstack.md#status-document-what-is-written-and-what-is-not)), joining the page spec.

## To verify on a real instance

In this order, each can change the design:

1. **The key pair reaches the VM** on the template used (`keypairs` of the deploy), with which SSH user, and that user has `sudo` with no password.
2. **The administrator's machine reaches port 22** on the network kinds of the target cloud (isolated with a public IP, shared, VPC), and which address ACS reports for each.
3. **The signature**: lowercased values accepted, `%20` and `+`, and the form body of a POST signed as the guide's GET.
4. **`createTags` wire syntax** and the key and value limits; `group` creating the instance group; filtering `listVirtualMachines` by group and by tag.
5. **What a plain user (not admin) of the account may call**: `listTemplates`, `listServiceOfferings`, `listNetworks`, `listSSHKeyPairs`.
6. The behaviour of an `apply` run again after a job or a script failed at each step.
7. **The host key of a new VM** read without a connection (the console of the VM, what the template prints), for a later fingerprint filled by `cloudstack`.

## Open questions

- **The hostname rule** (`<name_prefix>-<topology>-<vm>`, [decision 5](#decisions)): ACS limits and uniqueness of an instance name inside a domain, and what ACS does with a name that already exists (a refused deploy, or two VMs of one name), to verify. A clash with a VM outside the group is exit 2 or an ACS job that failed, whichever the real server does.
