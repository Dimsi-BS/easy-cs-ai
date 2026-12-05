# Spec: a first CloudStack integration through its API (`easy-cs-ai cloudstack`)

[← Back to docs](README.md)

**Status:** proposed, specification only, **to approve before any code** ([AGENTS.md](../AGENTS.md)). Nothing of this is written. **Decision proposed:** before the [page of the CloudStack UI](spec-cloudstack.md) (a Rust core built for WebAssembly, contributed upstream), the first integration is **a command of the CLI that calls the Apache CloudStack API** (ACS) from the administrator's machine to create the VMs of a configuration, each with its generated install script as user-data. No server, no UI, no Rust, no change to the install scripts. The facts about ACS come from the official documentation read on 2026-12-05 (see [research](#research-and-feasibility)); **no CloudStack instance was run**, so every premise is listed in [to verify](#to-verify-on-a-real-instance).

## Purpose

Today the administrator generates the scripts (`config new`, `script`, [several VMs](several-vms.md)) and then, **by hand**, creates each VM in CloudStack and pastes its script in the user-data field. This spec removes that manual step and nothing else:

```text
configuration (cloud-agnostic)  ──script──►  one install script per VM   (exists)
                                                     │
CloudStack target file (zone, offering, template…) ──┤
                                                     ▼
                              easy-cs-ai cloudstack apply  ──►  ACS API: deployVirtualMachine (user-data = script)
```

It is the **simple first step** of the [CloudStack integration](spec-cloudstack.md): it needs only the API, reuses the generator as it is, and gives the real feedback (user-data size, cloud-init behaviour, networks) that the page needs before being designed for good. Everything created carries the [tags of the page spec](spec-cloudstack.md#tags), so that the page can adopt, later, what this command made.

## Principles

1. **The configuration stays cloud-agnostic.** Nothing about CloudStack (zone, offering, template, network) enters the file of [spec: config](spec-config.md), as the page spec already says. A second file, the **target file**, holds it.
2. **Plan, then apply.** `cloudstack plan` shows exactly what would be called and created and calls nothing that changes ACS (it only reads: lists). `apply` shows the same plan and asks for confirmation (`--yes` to skip it for a program), like the page's [creation screen](spec-cloudstack.md#screen-2-creation).
3. **Idempotent and resumable.** Running `apply` again creates only what is missing (found by name and group, then confirmed by tag). It never creates a second VM for a name that exists in the topology.
4. **No secret travels.** The user-data is the generated script, which holds no secret ([contract](spec-script-contract.md#secrets); ACS lets anyone who can read a VM read its user-data back). The ACS credentials are the administrator's and never written by the command in the target file, the plan, the logs or the user-data.
5. **Only the VMs, at first.** The command creates VMs, their instance group and their tags. It creates **no network, no firewall or security-group rule, no key pair, no template**: it lists them in the plan as *to do by hand* (the ports: 443 of each proxy, 8443 of the chat interface, 22) and takes the ones that exist from the target file. Rules are a [later step](#later-steps).
6. **The links stay by hand.** The phase 2 [link scripts](spec-multi-vm.md#follow-up-scripts) wait for the other VMs and need the link file copied from an engine VM: they are not user-data and ACS gives no way inside a VM. `apply` prints the [next steps](spec-multi-vm.md#next-steps) with the real VM names, as `script` does.
7. **A read of the state before any write.** The command lists what exists (zone, offering, template, network, VMs of the group) and refuses an ambiguous or missing reference (two templates of that name, an offering that does not exist) with exit 2, before creating anything.

## Commands

```text
easy-cs-ai cloudstack plan    <config> --target <target-file> [--output <dir>]
easy-cs-ai cloudstack apply   <config> --target <target-file> [--output <dir>] [--yes] [--no-wait]
easy-cs-ai cloudstack status  <config> --target <target-file>
easy-cs-ai cloudstack destroy <config> --target <target-file> [--expunge] [--yes]
```

All accept `--json` and `--dry-run` like the other commands ([rule](decision-json-output-rule.md)); `plan` is the dry run of `apply`.

- **`plan`** validates the configuration (the validation of `script`, exit 2 on an error), generates the scripts in a temporary folder (or reads the generation named by `--output`, so that what is sent is what the administrator reviewed), reads ACS, and prints per VM: the compute offering, the template, the zone, the network, the key pair, the name, the size of the user-data against the limit, and the resources it does not create (the ports to open). It shows what exists already (*nothing to do*, *to create*).
- **`apply`** does `plan`, asks for confirmation, then for each VM, **engine VMs first** (those whose models are linked to a chat interface of another VM, as in the [mapping](spec-cloudstack.md#mapping-to-cloudstack-resources)): `deployVirtualMachine`, waits for the job, then `createTags`. At the end it prints the next steps. `--no-wait` returns once the jobs are started (the ids are printed).
- **`status`** lists the VMs of the topology (name, ACS state, address as ACS reports it, offering) and what is missing. It says what ACS knows; **it does not look inside a VM** (that is the [status document](spec-cloudstack.md#the-status-document) of the page spec, not needed here; `easy-cs-ai status` on the VM, or `ssh`, stays the way).
- **`destroy`** lists the VMs carrying the topology tag, asks, then `destroyVirtualMachine` (with `--expunge` it also expunges; the data disks are not deleted unless asked in the target file's `destroy` section, listed first). It touches **only tagged resources**, never one created by hand.
- **Exit codes** from the [contract](spec-script-contract.md#exit-codes): 0 done or nothing to do; 1 an ACS job failed (the error is printed as given; nothing is removed on its own); 2 usage, invalid configuration or target, ambiguous reference, user-data over the limit; 4 a precondition not met (a name of the target not found in ACS, no credentials); 5 ACS unreachable or refusing the credentials (HTTP 401, TLS failure).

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
  "defaults": { "template": "Ubuntu 24.04", "service_offering": "medium" },
  "vms": {
    "engine": { "service_offering": "gpu-large", "root_disk_gb": 200 },
    "web":    {}
  }
}
```

- `endpoint`: the URL of `/client/api` (the management server, or a reverse proxy in front of it). `https` only unless `--insecure-http` is given for a lab.
- `topology`: the name of the topology (the shape of a [VM name](spec-config.md#vms)); it names the **instance group** and the tag `easy-cs-ai.topology`.
- `vms.<name>`: one entry per VM of the configuration (**a missing entry is an error, an unknown one is a warning**); its fields override `defaults`. `template` and `service_offering` are **names** (resolved by `listTemplates` with `templatefilter=executable` and `listServiceOfferings`; an id is accepted when written `id:<uuid>`). `root_disk_gb` maps to `rootdisksize`.
- **No credential in this file**, none accepted: a key named `apikey` or `secretkey` is exit 2.
- The ACS compute offering is the administrator's choice. The command can **warn** when it can see that an offering is smaller than the `plan` of [model fit](spec-model-fit.md) for that VM (memory in the offering's fields), never block on it: sizing in ACS terms (custom offerings, GPU) is the page's job ([not in this version](#not-in-this-version)).

## Credentials

The administrator's own ACS **API key and secret key** (the pair of the account that will own the VMs), read in this order, the first found:

1. the environment (`ECSAI_CLOUDSTACK_API_KEY`, `ECSAI_CLOUDSTACK_SECRET_KEY`, or file variants `…_FILE`);
2. the profile of [CloudMonkey](https://github.com/apache/cloudstack-cloudmonkey) (`~/.cmk/config`, the profile named by `--profile`), so that an administrator who already uses `cmk` has nothing to enter; read only, never copied.

The command never asks for, nor stores, a password; it does not use the session login (`login`) and **never the unauthenticated integration port** (`integration.api.port`, 8096), which has no authentication. The key pair is generated by the ACS administrator or in the ACS UI for the user; the command does not create keys. The secret key is used only to sign.

## Talking to the API

All from what the [developer guide](https://docs.cloudstack.apache.org/en/4.22.1.0/developersguide/dev.html) states:

- **Request**: `POST <endpoint>` with `command`, `response=json`, `apiKey` and the parameters as a form body (a script as user-data is far above what a GET carries, and the key never appears in an URL).
- **Signature**: the parameters (signature excluded) are sorted by name, each value URL-encoded (spaces as `%20`), the whole string lowercased, signed with HMAC-SHA1 under the secret key, base64-encoded, URL-encoded, and sent as `signature`. Note the guide's own contradiction (values "case-sensitive" yet lowercased in the signed string): the real server is the judge, see [to verify](#to-verify-on-a-real-instance). The implementation is `curl` and `openssl dgst -sha1 -hmac` in bash, with `jq` for the answers, as [the scripting decision](decision-scripting-language.md) asks, and a fake server for the unit tests. The secret key is therefore visible in the process list of the administrator's own machine during a call (as an argument of `openssl`): stated as a limit, and the reason why an alternative backend (CloudMonkey, `cmk api …`) is an [open question](#open-questions).
- **Asynchronous commands** (`deployVirtualMachine`, `destroyVirtualMachine`) return a `jobid`; the command polls `queryAsyncJobResult` (`jobstatus` 0 in progress, 1 done, 2 failed with `jobresultcode` and `jobresult`) every few seconds up to a limit (`--timeout`, default 30 minutes), and prints the error as ACS gives it. The guide gives no polling interval or timeout of its own: the values are ours.
- **Throttling**: ACS can limit the calls (`api.throttling.*`, off by default). A refused call is retried with a growing delay, three times, then exit 5.
- **Pagination**: every `list*` call is read whole (`page`, `pagesize`; the default page size is a global setting of ACS).
- **Errors**: HTTP 401 (bad signature, missing key, missing right) is exit 5 with the message of ACS; any other error text is printed as given.

## What `apply` calls

| Step | ACS command | Notes |
| --- | --- | --- |
| Resolve | `listZones`, `listServiceOfferings`, `listTemplates` (`templatefilter` is required), `listNetworks`, `listSSHKeyPairs` | By name; ambiguous or absent is exit 2/4 before any write |
| Find existing | `listVirtualMachines` (`name`, `listall`) filtered on the group and then the tag | Identity of a VM: the hostname `<topology>-<vm>` (letters, digits and hyphens, at most 63, validated) and its instance group |
| Create | `deployVirtualMachine` | `zoneid`, `serviceofferingid`, `templateid`, `networkids`, `keypairs`, `name`, `displayname`, `group` (the topology), `userdata` (base64 of the script), `rootdisksize` when given; `startvm` default |
| Wait | `queryAsyncJobResult` | |
| Tag | `createTags` (`resourcetype=UserVm`, `resourceids`, `tags`) | `easy-cs-ai.topology`, `easy-cs-ai.vm`, `easy-cs-ai.version`: exactly the [tags of the page spec](spec-cloudstack.md#tags). `deployVirtualMachine` has no tag parameter, so a failure between the two calls leaves an untagged VM, found again by its name and group and tagged by the next `apply` |

The group is the parameter `group` of the deploy: ACS creates the *instance group* if it does not exist ([to verify](#to-verify-on-a-real-instance)). The **configuration is not stored in ACS** at this step (the page spec's [annotation on the group](spec-cloudstack.md#where-a-topology-lives) stays an option): the file stays on the administrator's machine, and `apply` takes it again as input.

## The user-data

- It is the **phase 1 install script of the VM** (`easy-cs-ai-1-install-<vm>.sh`), as generated by `script`, base64-encoded. The phase 2 scripts are never sent.
- **Limit**: the setting `vm.userdata.max.length` counts **after base64** and defaults to 32 768 bytes, so about **24 KB of script**; the generator's warning at 32 KB is too high for it ([research](../search/cloudstack/api-resources.md#user-data)). The command takes the limit from `--userdata-limit` or the target file's `userdata_limit` (default 32 768) and refuses (exit 2, before any call) a VM whose encoded script is above it, saying the size and the setting to raise. It reads the setting itself only if `listConfigurations` is allowed to the account (admin: to verify).
- The ACS reference says the encoded text goes in a **POST body** up to 1 MB once the setting is raised, and 4 KB by GET.
- **Bare script or MIME**: cloud-init runs a script starting with `#!` as it is, but the admin guide speaks of a "multi-part MIME message". The first version sends the **bare script** (as the UI does, per its guide) and `plan` says so; if a real instance refuses or mangles it, the wrapping in MIME is a change of the command only, the script being the same.

## Alternative: no cloud-init, the script delivered by SSH

The phase 2 [link scripts](spec-multi-vm.md#follow-up-scripts) are already **not** user-data: a person runs them on a VM. The same can hold for phase 1, which removes the main risk of this spec (the cloud-init datasource of the template, the user-data format and size limit):

| | **A. User-data** (above) | **B. Delivery by SSH** |
| --- | --- | --- |
| The VM is created with | the script as `userdata` | no `userdata`, a key pair (`keypairs`) |
| The script runs | at first boot, by cloud-init | when the command (or the administrator) copies it with `scp` and runs it with `ssh`, once the VM answers on port 22 |
| Needs from the template | cloud-init with the CloudStack datasource | an SSH server and the key pair injected (still cloud-init or the template's own mechanism, but **no script parsing, no size limit**) |
| Needs from the network | nothing at deploy time | the administrator's machine reaches port 22 of each VM (the address ACS reports, a public IP or port forwarding): a rule that the cloud may not have yet |
| Failure shown | hidden in the VM until looked at | an exit code and the output in the command, as for the other scripts |
| Phase 1 and 2 | phase 1 at boot, phase 2 by hand | the same command could run both, copying the link files between VMs: it removes the last manual step |

B is the better fit for the rest of the project (a script is run as root by a person or a program, the [journey](spec-journey.md#rules) rule), at the price of an **SSH reach** from the machine that runs the command. It would add to the target file the SSH user and key and to the plan the reachability check. **Proposed:** keep A as the default for the first real run (nothing to reach) and specify B as the `--deliver ssh` mode right after, **or** reverse the order if the first test shows cloud-init unusable; both create the same VMs, so the choice is not irreversible. To be decided with the developer ([open questions](#open-questions)).

## Tests

- **Unit tests (`bats`)**, against a **fake ACS** (a small local HTTP server answering the commands above from files; `EASY_CS_AI_ROOT` style): the signature against the example of the guide (`Lxx1DM40AjcXU%2FcaiK8RAP0O1hU%3D`), the plan lists exactly what is created and nothing that exists, nothing changes before confirmation, engine VMs first, a rerun after a failure at each step creates only what is missing, a failed job removes nothing, an untagged VM is never destroyed, a user-data above the limit is refused before any call, no secret in the requests logged or in the plan, `--json` documents, exit codes.
- **Parity**: the user-data sent for a VM is byte for byte (after base64 decoding) the script `script` writes for that VM.
- **Integration on a real ACS** (not available today, to find): a topology of an engine VM and a web VM created by `apply`, scripts run at first boot, the links done by hand following the next steps. Without it the status is *implemented, not verified*.

## Research and feasibility

Done on 2026-12-05 from the ACS 4.22 documentation (the earlier reading of 2026-11-06 is in [search/cloudstack](../search/cloudstack/README.md)); not tried on an instance.

| Question | Found | Consequence |
| --- | --- | --- |
| Is there a stable, documented remote API? | Yes: `/client/api`, HTTP GET or POST, `response=json`, every command in the [4.22 reference](https://cloudstack.apache.org/api/apidocs-4.22/) | Feasible with no new component |
| Authentication | API key and secret key; HMAC-SHA1 signature of the sorted, lowercased query string ([developer guide](https://docs.cloudstack.apache.org/en/4.22.1.0/developersguide/dev.html)); HTTP 401 on a bad signature | Implementable in bash with `openssl`; `cmk` implements it too |
| Is a ready CLI available? | CloudMonkey (`cmk`), a Go binary for Linux, macOS and Windows, profiles in `~/.cmk/config`, flags and environment variables `CMK_*` for profile, output, key and secret ([repository](https://github.com/apache/cloudstack-cloudmonkey)) | An optional backend and a source of credentials; its non-interactive syntax was not confirmed |
| Creating a VM with a script | `deployVirtualMachine`: required `zoneid` and `serviceofferingid`; `templateid`, `networkids`, `keypairs`, `name`, `group`, `userdata` (base64; 4 KB by GET, 1 MB by POST once `vm.userdata.max.length` is raised), `rootdisksize` ([reference](https://cloudstack.apache.org/api/apidocs-4.22/apis/deployVirtualMachine.html)) | Matches the need; no tag parameter, so `createTags` after |
| Long operations | Asynchronous: `jobid`, then `queryAsyncJobResult` (`jobstatus` 0, 1, 2) | A polling loop |
| Naming things | Lists by name with `listZones`, `listServiceOfferings`, `listTemplates` (`templatefilter` required) | The target file can use names |
| Tagging | `createTags` (`resourceids`, `resourcetype`, `tags`); the reference does not show the wire syntax of `tags` nor the accepted types | `tags[0].key` / `tags[0].value` is the syntax the UI and `cmk` use, to verify |
| Limits | Optional throttling (`api.throttling.*`, off by default, not shared between management servers) | Retry with delay |
| Does it run on the VM's script? | Depends on the template's cloud-init and its CloudStack datasource ([guest note](../search/cloudstack/guest-and-templates.md)); not supported by the community in the admin guide's own words | The main risk, shared with every CloudStack approach; first thing to try |
| An unauthenticated way? | The integration API port exists in ACS but has no authentication | **Excluded** |

**Conclusion: feasible, with no dependency on anything but `curl`, `openssl` and `jq`, and small** (a few hundred lines of bash around about ten ACS commands). The risks are all in the first real run: the cloud-init datasource of the templates, the exact user-data format, the user-data size limit and the signature details; none changes the design.

## What it relies on

- The [configuration of version 2](spec-config.md) and `script` (the scripts of a generation, per VM): implemented.
- The [tags](spec-cloudstack.md#tags) and the idea of a topology of that spec.
- No change to the install scripts, to `nginx.sh` or to the status document.

## Not in this version

- **Networks, firewall, security-group and port-forwarding rules, key pairs, templates**: listed in the plan, done by hand.
- **Sizing in ACS terms** (picking the offering from the sizing, GPU offerings, custom offerings): the choice is the administrator's.
- **Reading inside the VMs** (status of the stack, models served, use): the [status document](spec-cloudstack.md#the-status-document).
- **Finishing the links** (phase 2): by hand.
- **Editing an existing VM** (`apply` never changes a VM that exists; a changed configuration on a running VM is [an update](spec-update.md) typed on it or a regenerated script run on it): at most it reports that the user-data differs (`updateVirtualMachine` of the user-data does not re-run cloud-init).
- **Storing the configuration in ACS**, **the UI page**, the Rust core: the [page spec](spec-cloudstack.md).
- **Several accounts, domains, projects or zones** in one topology: one account, one zone, as in the page spec (the `account`, `domainid` and `projectid` parameters of ACS are not used).

## Later steps

In this order, each a change of its own, after the first real run: (1) the rules for the ports of the stack on the kinds of network the cloud uses; (2) the configuration saved as an annotation of the group; (3) optional wrapping in MIME and `cmk` backend if the first run asks for them; (4) the status read from the proxy ([status document](spec-cloudstack.md#status-document-what-is-written-and-what-is-not)), joining the page spec.

## To verify on a real instance

In this order, each can change the design:

1. A bare `#!/bin/bash` script, base64-encoded, sent by POST as `userdata` on an Ubuntu 24.04 template: does it run at first boot, and is the script delivered intact?
2. The signature: lowercased values accepted, `%20` and `+`, and the form body of a POST signed as the guide's GET.
3. `createTags` wire syntax and the key and value limits; `group` creating the instance group; filtering `listVirtualMachines` by group and by tag.
4. What a plain user (not admin) of the account may call: `listConfigurations` (to read the user-data limit), `listTemplates`, `listServiceOfferings`, `listNetworks`.
5. Which networks the VMs are reachable on after the deploy (the address reported by ACS), and the rules to make by hand.
6. The behaviour of an `apply` run again after a job failed at each step.

## Open questions

- **Cloud-init or SSH delivery** ([alternative](#alternative-no-cloud-init-the-script-delivered-by-ssh)): which is the first mode, and whether the SSH mode also runs phase 2 (copying the link files between VMs through the administrator's machine, where the key of an engine VM then transits).
- **A backend on `cmk`.** Signing by `openssl` shows the secret key in the process list of the administrator's machine for the duration of a call; `cmk` reads its profile itself and would remove our signing code, at the price of a dependency whose non-interactive syntax is unconfirmed. Recommended: the direct implementation first, `cmk` as a second backend if a real use asks for it.
- **The name of the command.** `cloudstack` is a new command of the root, next to `component` and `exec` ([decision](decision-component-command.md)); another cloud would need its own. Alternative: `provision <cloud> …`.
- **Where the target file lives and whether `config new` should write it.** Proposed: written by hand, validated by `plan`; a question of the session would couple the generator to one cloud.
- **Destroying data disks** and what the target file's `destroy` section holds.
- **The hostname rule** (`<topology>-<vm>`): ACS limits and uniqueness of an instance name inside a domain, to verify.
