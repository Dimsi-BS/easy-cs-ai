# Spec: a first CloudStack integration through its API (`easy-cs-ai cloudstack`)

[← Back to docs](README.md)

**Status:** proposed, specification only, **to approve before any code** ([AGENTS.md](../AGENTS.md)). Nothing of this is written. **Decision (developer, 2026-12-05):** before the [page of the CloudStack UI](spec-cloudstack.md) (a Rust core built for WebAssembly, contributed upstream), the first integration is **a command of the CLI that calls the Apache CloudStack (ACS) API** from the administrator's machine to create the VMs of a configuration, then **delivers the generated scripts to them by SSH**, phase 1 and phase 2 alike. **The delivery is a command of its own, `easy-cs-ai deliver`** (decided with the developer on 2026-12-05, see [decisions](#decisions)), shared with the future KVM integration. **No user-data, no cloud-init to run a script**: a phase 2 script has to be delivered by hand-like means anyway, so phase 1 uses the same way instead of a second one. No server, no UI, no Rust, no change to the install scripts. The facts about ACS come from its documentation read on 2026-12-05 (see [research](#research-and-feasibility)); **no CloudStack instance was run**, so every premise is listed in [to verify](#to-verify-on-a-real-instance).

## Decisions

Settled with the developer on 2026-12-05:

1. **Host keys: trust on first use.** The key seen the first time is remembered in a `known_hosts` of the tool, a changed key is refused ([below](#the-deliver-command)).
2. **Phase 2 is automated**, the engine VM's API key transiting through a private temporary folder of the administrator's machine.
3. **The SSH delivery is a separate command, `easy-cs-ai deliver`**, because the future **KVM integration** uses it too; `cloudstack apply` calls it.
4. **ACS calls are signed by the tool** (`curl`, `openssl`, `jq`); CloudMonkey as a second backend only if a real use asks for it.
5. **Names**: `easy-cs-ai cloudstack ...` for ACS and `easy-cs-ai deliver` for the delivery; KVM will have its own command (`kvm`), calling `deliver` as well.
6. **`destroy` keeps the data disks** unless `--delete-data-disks` is given, after a listing and a confirmation; the target file has no `destroy` section.

## Purpose

Today the administrator generates the scripts (`config new`, `script`, [several VMs](several-vms.md)), creates each VM in CloudStack by hand, copies each phase 1 script to its VM and runs it, copies the link files between VMs and runs the phase 2 scripts. This spec removes all of that manual work and nothing else:

```text
configuration (cloud-agnostic) ──script──► phase 1 and phase 2 scripts      (exists)
                                                  │
CloudStack target file (zone, offering, template, network, SSH) ─┤
                                                  ▼
 easy-cs-ai cloudstack apply ──► ACS API : create the VMs, tag them
                            ──► SSH      : run phase 1 on every VM, carry the link files, run phase 2
```

It is the **simple first step** of the [CloudStack integration](spec-cloudstack.md): it needs only the ACS API and SSH, reuses the generator as it is, and gives the real feedback the page needs before being designed for good. Everything created carries the [tags of the page spec](spec-cloudstack.md#tags), so that the page can adopt, later, what this command made.

## Principles

1. **One way to deliver a script.** The scripts of a generation, phase 1 and phase 2, are copied by `scp` and run as root through `ssh`. ACS is used to **create and find the VMs**, never to run anything in them (no `userdata`).
2. **The configuration stays cloud-agnostic.** Nothing about CloudStack (zone, offering, template, network) enters the file of [spec: config](spec-config.md), as the page spec already says. A second file, the **target file**, holds it, and the SSH access to the VMs.
3. **Plan, then apply.** `cloudstack plan` shows what would be created and run and changes nothing in ACS (it only lists) and nothing on a VM. `apply` shows the same plan and asks for confirmation (`--yes` to skip it for a program), like the page's [creation screen](spec-cloudstack.md#screen-2-creation).
4. **Idempotent and resumable.** Running `apply` again creates only the VMs that are missing and runs only the phases that are not done for the generation (found by [tag](#tags-and-progress)). The scripts themselves converge when re-run ([contract](spec-script-contract.md)).
5. **Secrets stay where they are.** The ACS secret key signs and is never written. No secret in the target file, the plan, the logs or the tags. The **link files** hold an engine VM's API key: they transit through a private temporary folder of the administrator's machine, removed at the end in every case ([phase 2](#phase-2)).
6. **Only the VMs, at first.** The command creates VMs, their instance group and their tags. It creates **no network, no firewall or security-group rule, no key pair, no template**: the plan lists them as *to do by hand* (22 for the command itself, 443 of each proxy, 8443 of the chat interface) and the target file names those that exist. The rules are a [later step](#later-steps).
7. **A read of the state before any write.** The command lists what exists (zone, offering, template, network, key pair, VMs of the group) and refuses an ambiguous or missing reference (two templates of that name, an offering that does not exist) with exit 2, before creating anything.

## Commands

```text
easy-cs-ai cloudstack plan    <config> --target <target-file> [--output <dir>]
easy-cs-ai cloudstack apply   <config> --target <target-file> [--output <dir>] [--yes] [--create-only] [--only <vm>]...
easy-cs-ai cloudstack status  <config> --target <target-file>
easy-cs-ai cloudstack destroy <config> --target <target-file> [--expunge] [--yes]
```

```text
easy-cs-ai deliver <config> --hosts <hosts-file> [--output <dir>] [--phase 1|2] [--only <vm>]... [--timeout <s>] [--yes]
```

All accept `--json` and `--dry-run` like the other commands ([rule](decision-json-output-rule.md)); `plan` is the dry run of `apply`. `deliver` is [described below](#the-deliver-command): `apply` is the creation of the VMs followed by one call to it.

- **`plan`** validates the configuration (the validation of `script`, exit 2 on an error), generates the scripts in a temporary folder (or reads the generation named by `--output`, so that what is run is what the administrator reviewed), reads ACS, and prints per VM: the offering, the template, the zone, the network, the key pair, the name, and the steps (create, phase 1, phase 2) with what is *done*, *to do* or *blocked*. It lists the resources it does not create (the ports to open) and, for a VM that exists, whether SSH answers.
- **`apply`** does `plan`, asks for confirmation, then:
  1. **Create** the VMs missing: `deployVirtualMachine` (no `userdata`, the key pair given), waits for the jobs, tags.
  2. **Deliver**: builds the hosts document from the target file and the addresses ACS reports (what `deliver --hosts` reads) and runs [`deliver`](#the-deliver-command) for the phases not yet done according to the [progress tags](#tags-and-progress): wait for SSH, phase 1 on every VM in parallel, then phase 2.
  3. **Tags** each VM with the phase that `deliver` reports successful for it (its `--json` gives the result per VM and phase).
  4. Prints the [next steps](spec-multi-vm.md#next-steps) that remain (there are none when everything succeeded), as `script` does.

  `--create-only` stops after step 1 (the VMs exist, nothing runs on them); `--only <vm>` restricts every step to the named VMs, and a phase 2 whose phase 1 is not done is reported as *blocked*, not run (`deliver` says so).
- **`status`** lists the VMs of the topology (name, ACS state, address as ACS reports it, offering), what is missing, and the progress tags ([phase 1 and 2 done for which generation](#tags-and-progress)). It says what ACS knows; **it does not look inside a VM** (the [status document](spec-cloudstack.md#the-status-document) of the page spec, not needed here; `easy-cs-ai status` on the VM, or `ssh`, stays the way).
- **`destroy`** lists the VMs carrying the topology tag, asks, then `destroyVirtualMachine` (`--expunge` also expunges). **The data disks are kept** (listed in the message, so that the administrator knows what remains); `--delete-data-disks` removes them after listing them and a second confirmation, since models and accounts are lost with them. It touches **only tagged resources**, never one created by hand.
- **Exit codes** from the [contract](spec-script-contract.md#exit-codes): 0 done or nothing to do; 1 an ACS job or a script on a VM failed (the error or the exit code and the log of the script are printed as given, **nothing is removed on its own**; the other VMs go on and the failure is reported at the end, with every failed VM and its exit code in `--json`); 2 usage, invalid configuration or target, ambiguous reference; 4 a precondition not met (a name of the target not found in ACS, no credentials, a VM that stays unreachable by SSH, a phase 2 whose phase 1 failed); 5 ACS unreachable or refusing the credentials (HTTP 401, TLS failure).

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
  "defaults": { "template": "Ubuntu 24.04", "service_offering": "medium" },
  "vms": {
    "engine": { "service_offering": "gpu-large", "root_disk_gb": 200 },
    "web":    { "address": "203.0.113.20" }
  }
}
```

- `endpoint`: the URL of `/client/api` (the management server, or a reverse proxy in front of it). `https` only unless `--insecure-http` is given for a lab.
- `topology`: the name of the topology (the shape of a [VM name](spec-config.md#vms)); it names the **instance group** and the tag `easy-cs-ai.topology`.
- `vms.<name>`: one entry per VM of the configuration (**a missing entry is an error, an unknown one is a warning**); its fields override `defaults`. `template` and `service_offering` are **names** (resolved by `listTemplates` with `templatefilter=executable` and `listServiceOfferings`; an id is accepted when written `id:<uuid>`). `root_disk_gb` maps to `rootdisksize`.
- The `ssh` section and the `address` of each VM are what `apply` passes to [`deliver`](#the-deliver-command) as its hosts document (same shape, see below).
- `keypair`: an existing ACS key pair, given to `deployVirtualMachine` (`keypairs`); it is how the template puts the public key in the VM. `ssh.identity_file` is the matching private key, **a path**, never its content.
- `ssh.user` is the user the template creates (it varies by template: `ubuntu`, `debian`, `root`); when it is not `root` the command uses `sudo` without a password, which a cloud image gives it, and checks it in the plan.
- `vms.<name>.address`: the address the administrator's machine uses for that VM, **when it is not the one ACS reports** (a public IP in front of an isolated network, a port forwarding with `ssh_port`). Without it the command uses the address of the VM's default NIC as ACS gives it.
- **No credential in this file**, none accepted: a key named `apikey`, `secretkey` or `password` is exit 2.
- The ACS compute offering is the administrator's choice. The command can **warn** when it sees that an offering is smaller than the `plan` of [model fit](spec-model-fit.md) for that VM, never block on it; sizing in ACS terms (custom offerings, GPU) is the page's job ([not in this version](#not-in-this-version)).

## Credentials

The administrator's own ACS **API key and secret key** (the pair of the account that will own the VMs), read in this order, the first found:

1. the environment (`ECSAI_CLOUDSTACK_API_KEY`, `ECSAI_CLOUDSTACK_SECRET_KEY`, or file variants `…_FILE`);
2. the profile of [CloudMonkey](https://github.com/apache/cloudstack-cloudmonkey) (`~/.cmk/config`, the profile named by `--profile`), so that an administrator who already uses `cmk` has nothing to enter; read only, never copied.

The command never asks for, nor stores, a password; it does not use the session login (`login`) and **never the unauthenticated integration port** (`integration.api.port`, 8096), which has no authentication. The key pair is generated by the ACS administrator or in the ACS UI; the command does not create keys. The secret key is used only to sign.

## Talking to the API

All from what the [developer guide](https://docs.cloudstack.apache.org/en/4.22.1.0/developersguide/dev.html) states:

- **Request**: `POST <endpoint>` with `command`, `response=json`, `apiKey` and the parameters as a form body (the key never appears in a URL).
- **Signature**: the parameters (signature excluded) are sorted by name, each value URL-encoded (spaces as `%20`), the whole string lowercased, signed with HMAC-SHA1 under the secret key, base64-encoded, URL-encoded, and sent as `signature`. The guide contradicts itself (values "case-sensitive" yet lowercased in the signed string): the real server is the judge, see [to verify](#to-verify-on-a-real-instance). The implementation is `curl` and `openssl dgst -sha1 -hmac` in bash, with `jq` for the answers, as [the scripting decision](decision-scripting-language.md) asks, and a fake server for the unit tests. The secret key is therefore visible in the process list of the administrator's own machine during a call (an argument of `openssl`): stated as a limit, and the reason why a `cmk` backend is an [open question](#open-questions).
- **Asynchronous commands** (`deployVirtualMachine`, `destroyVirtualMachine`) return a `jobid`; the command polls `queryAsyncJobResult` (`jobstatus` 0 in progress, 1 done, 2 failed with `jobresultcode` and `jobresult`) every few seconds up to `--timeout` (default 30 minutes), and prints the error as ACS gives it. The guide gives no polling interval or timeout: the values are ours.
- **Throttling**: ACS can limit the calls (`api.throttling.*`, off by default, not shared between management servers). A refused call is retried with a growing delay, three times, then exit 5.
- **Pagination**: every `list*` call is read whole (`page`, `pagesize`).
- **Errors**: HTTP 401 (bad signature, missing key, missing right) is exit 5 with the message of ACS; any other error text is printed as given.

## What `apply` calls on ACS

| Step | ACS command | Notes |
| --- | --- | --- |
| Resolve | `listZones`, `listServiceOfferings`, `listTemplates` (`templatefilter` is required), `listNetworks`, `listSSHKeyPairs` | By name; ambiguous or absent is exit 2/4 before any write |
| Find existing | `listVirtualMachines` (`name`, `listall`) filtered on the group, then the tag | Identity of a VM: the hostname `<topology>-<vm>` (letters, digits and hyphens, at most 63, validated) and its instance group |
| Create | `deployVirtualMachine` | `zoneid`, `serviceofferingid`, `templateid`, `networkids`, `keypairs`, `name`, `displayname`, `group` (the topology), `rootdisksize` when given; **no `userdata`**; `startvm` default |
| Wait | `queryAsyncJobResult` | |
| Tag | `createTags` (`resourcetype=UserVm`, `resourceids`, `tags`) | The [tags](#tags-and-progress) below. `deployVirtualMachine` has no tag parameter, so a failure between the two calls leaves an untagged VM, found again by its name and group and tagged by the next `apply` |
| Address | `listVirtualMachines` (the NIC addresses) | Read again after the VM runs |

The group is the parameter `group` of the deploy: ACS creates the *instance group* if it does not exist ([to verify](#to-verify-on-a-real-instance)). The **configuration is not stored in ACS** at this step (the page spec's [annotation on the group](spec-cloudstack.md#where-a-topology-lives) stays an option): the file stays on the administrator's machine, and `apply` takes it again as input.

### Tags and progress

The [tags of the page spec](spec-cloudstack.md#tags) (`easy-cs-ai.topology`, `easy-cs-ai.vm`, `easy-cs-ai.version`), plus two short progress tags, set by the command after a phase succeeded and read by `status` and by a re-run:

| Key | Value |
| --- | --- |
| `easy-cs-ai.phase1` | The identifier of the [generation](spec-multi-vm.md#names) whose phase 1 script ran successfully on the VM |
| `easy-cs-ai.phase2` | The same for the link script, on a chat-interface VM |

A tag holds no secret. A new generation (the scripts were regenerated) has another identifier, so `apply` runs the new scripts: that is the update path of a topology ([spec: update](spec-update.md)) and it is **strict on purpose**, as the link script already is. `--only` and the tags make a re-run cheap; **removing a tag by hand** makes the command run the phase again, which the scripts allow (they converge).

## The `deliver` command

```text
easy-cs-ai deliver <config> --hosts <hosts-file> [--output <dir>] [--phase 1|2] [--only <vm>]... [--timeout <s>] [--yes]
```

It runs **the scripts of a generation on machines it reaches by SSH**, and knows nothing about any cloud: `cloudstack apply` calls it, and so will the KVM integration. It takes the configuration (and generates the scripts, or reads the generation of `--output`), and a **hosts document** that says where each VM of the configuration is:

```json
{
  "schema_version": 1,
  "ssh": { "user": "ubuntu", "identity_file": "~/.ssh/ops-key", "port": 22 },
  "vms": {
    "engine": { "address": "10.0.0.11" },
    "web":    { "address": "203.0.113.20", "ssh_port": 2222 }
  }
}
```

(`apply` builds the same shape from the target file; a missing VM is exit 2, an unknown one a warning.) `--phase` restricts it to one phase, `--only` to some VMs; without them it does phase 1 everywhere, then phase 2. `--dry-run` prints what it would copy and run. Its `--json` document gives, per VM and phase, `done`, `failed` (with the exit code and the log) or `blocked` (with what it waits for), which is what `cloudstack apply` turns into tags. **It keeps no state of its own**: the scripts converge when re-run ([contract](spec-script-contract.md)), so running it again is safe, and the callers decide what not to pass. Exit codes as those of `apply` above (0, 1 a script failed, 2 usage, 4 unreachable or blocked, 5 network).

For each VM and each phase, it does what a person does today, and nothing more:

1. **Wait for SSH**: `ssh` with a short connect timeout, retried until the VM answers or `--timeout` (exit 4, naming the VM, its address and the rule to open).
2. **Copy** the script (`scp`) into a private folder of the VM, mode `0700`, created by the command.
3. **Run it as root** (`sudo bash <script>` for a user other than root), with the output streamed to the log of the VM (`<generation folder>/logs/<phase>-<vm>.log`, mode `0600`) and the exit code of the script kept. The scripts are re-runnable and print the `[LEVEL]` logs and the failure block described in [spec: several VMs](spec-multi-vm.md#when-a-script-fails), which the command shows as they are.
4. **Remove** the copied script (it holds no secret, but a stale script is noise).

- **Host keys** (decision 1). A new VM's host key is not known in advance. The command uses its own `known_hosts` file (`~/.config/easy-cs-ai/known_hosts`), accepts a key the **first** time it sees an address (`StrictHostKeyChecking=accept-new`) and refuses a **changed** key (exit 4, the line to remove). This is trust on first use, said in the plan.
- **No password, no agent forwarding.** Authentication is the identity file only, `BatchMode=yes`; nothing is typed.
- **The system `ssh` and `scp`** are used (no library); their options are fixed by the command, and a `ssh_extra_options` list in the target file is refused in the first version.
- **Running on a VM does not need the command to stay**: the script is the same, and a lost connection leaves a phase that can be run again. (A script run in the foreground over SSH dies with the connection; the command runs it under `systemd-run --wait` when available, so that the install continues and the command re-attaches, otherwise accepts that a lost connection is a failed phase to re-run. To confirm in the first real run: the installs download models and are long.)

### Phase 2

For each chat-interface VM that has a link script ([the link script](spec-multi-vm.md#the-link-script)), once its phase 1 and that of the engine VMs it reads from have succeeded:

1. **Fetch** the link file of each engine VM (`/var/lib/easy-cs-ai/link-<vm>.json`, root, `0600`) through `ssh` into a **private temporary folder of the administrator's machine** (mode `0700`, in the runtime directory when there is one), the file itself `0600`.
2. **Copy** them to the chat-interface VM (`scp`, then `chmod 600` there, which the link script requires) and run the link script with `--host <engine-vm>=<address>` when the link file's server name is not enough: the address is the one **the web VM** must use, i.e. the engine VM's address **in the network the two share** as ACS reports it (the NIC), which must be one of the `certificate_names` of the link file (the proxy was installed with the addresses of the machine, [spec: several VMs](spec-multi-vm.md#the-link-script)); if it is not, the command stops for that link and says which name to add, as the link script does.
3. The link script removes its copies on success (its default); **the temporary folder of the administrator's machine is removed by the command at the end in every case** (success, failure, interruption by a trap), and the plan says that the key transits there. Nothing prints a key.

A **phase 2 that cannot be done is reported, not hidden** (`blocked`, exit 4), with what the administrator can still do by hand: it is the [same path as today](several-vms.md).

## Tests

- **Unit tests (`bats`)**, against a **fake ACS** (a small local HTTP server answering the commands above from files) and a **fake `ssh`/`scp`** (a stub on the `PATH` that records its arguments and runs the script in a sandbox, in the style of `EASY_CS_AI_ROOT`): the signature against the guide's example (`Lxx1DM40AjcXU%2FcaiK8RAP0O1hU%3D`); the plan lists exactly what is created and run and nothing that exists; nothing changes before confirmation; a rerun after a failure at each step does only what is missing; a failed job or script removes nothing and the other VMs continue; an untagged VM is never destroyed; phase 2 only after the phase 1 of its VM and its engine VMs; the link files are `0600`, in a private folder, removed on success, failure and interruption; no secret in the requests, the plan, the logs or the tags; a changed host key is refused; `--json` documents; exit codes.
- **Parity**: the scripts delivered to a VM are byte for byte the ones `script` wrote for it.
- **Integration**: the SSH delivery and the phase 2 transfer do not need ACS at all, so [`tests/integration/multi-vm.sh`](../tests/integration/README.md#the-scenario-of-several-vms-multi-vmsh) (three libvirt VMs) can run them through a target that gives the addresses (`deliver --hosts` with the addresses of the VMs), which tests the part that matters most before any ACS is available. The ACS part (create, tag, group, destroy) is tested on a real ACS, **not available today**: until then it is *implemented, not verified*.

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

In this order, each a change of its own, after the first real run: (1) the rules for the ports of the stack on the kinds of network the cloud uses; (2) a bastion (`--jump`) in `deliver`, and the **KVM integration**, which creates its VMs through libvirt and calls `deliver` like `apply`; (3) the configuration saved as an annotation of the group; (4) a `cmk` backend if a real use asks for it; (5) the status read from the proxy ([status document](spec-cloudstack.md#status-document-what-is-written-and-what-is-not)), joining the page spec.

## To verify on a real instance

In this order, each can change the design:

1. **The key pair reaches the VM** on the template used (`keypairs` of the deploy), with which SSH user, and that user has `sudo` with no password.
2. **The administrator's machine reaches port 22** on the network kinds of the target cloud (isolated with a public IP, shared, VPC), and which address ACS reports for each.
3. **The signature**: lowercased values accepted, `%20` and `+`, and the form body of a POST signed as the guide's GET.
4. **`createTags` wire syntax** and the key and value limits; `group` creating the instance group; filtering `listVirtualMachines` by group and by tag.
5. **What a plain user (not admin) of the account may call**: `listTemplates`, `listServiceOfferings`, `listNetworks`, `listSSHKeyPairs`.
6. **A long install over SSH** (models are downloaded): the connection holding, and `systemd-run --wait` re-attaching.
7. **The address that the web VM must use** for the engine VM, against the `certificate_names` of its link file.
8. The behaviour of an `apply` run again after a job or a script failed at each step.

## Open questions

- **The `cmk` backend**, decided as later ([decision 4](#decisions)): signing by `openssl` shows the secret key in the process list of the administrator's machine for the duration of a call, a limit that stays stated.
- **Fingerprint option**: should the hosts document accept an optional host key fingerprint per VM for whoever wants to lock the first connection (trust on first use stays the default)?
- **The KVM integration** will define what a hosts document is for machines it creates itself (addresses from libvirt): to align with `deliver` when that spec is written.
- **The hostname rule** (`<topology>-<vm>`): ACS limits and uniqueness of an instance name inside a domain, to verify.
