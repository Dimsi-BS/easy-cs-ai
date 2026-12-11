# Architecture

[← Back to docs](README.md)

**Status:** proposed. Describes `main` on 2026-12-11 and, drawn with dashed lines, what is specified and not implemented: the integrations that create VMs (`deliver`, `kvm`, `cloudstack`, whose specifications are still on the branches `kvm-cloudstack-common`, `kvm-v1` and `cloudstack-v1`) and the page of the CloudStack UI. What is built and what is not is in the [roadmap](../README.md#roadmap) and [TODO.md](../TODO.md); this page says how the parts fit. A change that adds a layer, a component, a file passed between parts or a flow between machines updates this page in the same change.

## The layers

Each layer calls the layers below it and is never called by them: a layer can be used without the ones above.

```mermaid
graph TD
    subgraph L5["CloudStack page (specified)"]
        Page["Section of the CloudStack UI\n(define, create, monitor)"]
        Core["Core in Rust, built for WebAssembly\n(validation, sizing, generation)"]
    end
    subgraph L4["Layer 4: integrations (specified)"]
        KVM["easy-cs-ai kvm\n(libvirt, on the hypervisor)"]
        CS["easy-cs-ai cloudstack\n(CloudStack API)"]
        Deliver["easy-cs-ai deliver\n(SSH, machines that exist)"]
    end
    subgraph L3["Layer 3: generator"]
        Gen["config new / config edit / script\n(vm_script/)"]
        Folder["Generation folder\nphase 1: install script of each VM\nphase 2: link script of each web VM"]
    end
    subgraph L2["Layer 2: package and CLI"]
        CLI["easy-cs-ai\n(status, install, add, remove, apply,\nrun-phase, relink, component, exec...)"]
    end
    subgraph L1["Layer 1: install scripts"]
        IS["engine/ proxy/ chat-interface/ provisioning/\n+ lib/ (common, state, status document)"]
    end
    subgraph C["Components (third party, each under its own licence)"]
        Ollama["Ollama / vLLM"]
        Nginx["nginx"]
        Libre["LibreChat\n(Docker: FerretDB + PostgreSQL)"]
        Llmfit["llmfit"]
    end

    KVM --> Deliver
    CS --> Deliver
    KVM -->|"needs"| Folder
    CS -->|"needs"| Folder
    Deliver -->|"copies and runs over SSH"| Folder
    Gen --> Folder
    Folder -->|"downloads the package, then run-phase"| CLI
    CLI -->|"config new / edit / script"| Gen
    CLI --> IS
    IS --> Ollama
    IS --> Nginx
    IS --> Libre
    IS --> Llmfit
    Page --- Core
    Core -.->|"the same scripts, as user-data"| Folder
    Page -.->|"reads the status document"| IS

    classDef specified stroke-dasharray: 5 5
    class Page,Core,KVM,CS,Deliver specified
```

| Layer | Directory | Job | Talks to |
| --- | --- | --- | --- |
| 1. Install scripts | [install_scripts](../install_scripts/README.md) | Install, configure, run and remove **one component on the machine it runs on**, following the [script contract](spec-script-contract.md) (actions, options, secrets, exit codes, idempotence); record what is installed in the [state](spec-state-format.md) | The component's own source (`apt`, Docker, a release), `systemd` |
| 2. Package and CLI | [package](../package/README.md), `install_scripts/lib/cli-*.sh` | One program, `easy-cs-ai`, packaged as tarball, `.deb` and `.rpm`: chains the scripts (`install`, `add` with rollback, `apply` of a [configuration](spec-config.md)), reads the state (`status`), mirrors the actions of a component (`component`, `exec`), runs a phase of a generated script (`run-phase`) | Layer 1, on the same machine |
| 3. Generator | [vm_script](../vm_script/README.md) | Asks the [journey](spec-journey.md) (`config new`, `config edit`) and turns a configuration into a [folder of scripts](spec-multi-vm.md#follow-up-scripts), one per VM and per phase (`script`), each small and self-contained: it downloads the pinned package and hands its slice to `run-phase` | Nothing at run time: it writes files |
| 4. Integrations (specified) | not written | Create the VMs of a configuration where they live (`kvm`, `cloudstack`), then run the scripts of layer 3 in them by SSH (`deliver`) | The hypervisor or the cloud, then the VMs by SSH |
| CloudStack page (specified) | not written, in `apache/cloudstack` | The same journey, in the CloudStack UI, over a core shared with the CLI | The CloudStack API from the browser, the status document of the VMs |

Two rules hold the layers apart:

1. **A lower layer knows nothing of an upper one.** The install scripts do not know the CLI, the CLI does not know the generator's questions, and nothing below layer 4 knows a cloud or a hypervisor.
2. **The configuration is cloud-agnostic.** The [configuration file](spec-config.md) says what runs on which VM and which model is shown where; nothing about the place (zone, network, pool, image, sizes, SSH). That goes in the target file of an integration ([below](#layer-4-the-integrations-specified)).

## One machine

What the default stack (`easy-cs-ai install --defaults`) puts on one machine:

```mermaid
graph LR
    Client["API client"] -->|"HTTPS :443\nAPI key"| Proxy
    Browser["Browser"] -->|"HTTPS :8443"| Site
    subgraph VM["Machine"]
        subgraph Nginx["nginx (proxy)"]
            Proxy["API server\none path per model\n/ollama-llama3.2-3b/v1"]
            Site["Web site server"]
        end
        Ollama["Ollama\n127.0.0.1:11434"]
        Libre["LibreChat\n(Docker Compose)"]
        Llmfit["llmfit\n(sizing, at add time)"]
        State["/var/lib/easy-cs-ai (state)\n/etc/easy-cs-ai (configuration, secrets)"]
    end
    Proxy --> Ollama
    Site --> Libre
    Libre -->|"loopback"| Ollama
```

- The **engine** listens on the loopback only; the **proxy** adds HTTPS and the API key ([decision: certificates](decision-nginx-certificates.md)).
- The **chat interface** is served by a second `server` of the same nginx, and reaches the models of its own machine on the loopback ([decision: LibreChat](decision-librechat-install.md)).
- **llmfit** checks that a model fits the machine before `add` and sizes a VM in the generator ([spec: model fit](spec-model-fit.md)); it runs no service.
- The **state** is the source of `status` and of the defaults of `add`; the secrets (API key, database passwords) are generated on the machine, mode `0600`, and never printed.

## Several VMs

The same components spread over VMs, for instance an engine VM and a web VM ([spec: several VMs](spec-multi-vm.md), [the administrator's path](several-vms.md)). The address and the API key of an engine VM do not exist when the scripts are generated, so the link between VMs is finished in a second phase:

```mermaid
sequenceDiagram
    actor Admin as Administrator
    participant Gen as script (layer 3)
    participant E as Engine VM
    participant W as Web VM
    Admin->>Gen: configuration (version 2)
    Gen-->>Admin: generation folder: 1-install-engine, 1-install-web, 2-link-web
    Admin->>E: phase 1: run 1-install-engine.sh as root
    E->>E: package, apply, then export-link
    Note over E: /var/lib/easy-cs-ai/link-engine.json<br/>(URL, API key, certificate, mode 0600)
    Admin->>W: phase 1: run 1-install-web.sh as root
    Admin->>W: copy the link file (a secret while it travels)
    Admin->>W: phase 2: run 2-link-web.sh with the file
    W->>W: run-phase link, then add-endpoint per model
    W->>E: LibreChat reaches the models over HTTPS :443, with the key and the certificate of the file
```

Today every arrow from the administrator is done by hand: create the VM, copy the script, run it, carry the link file. Layer 4 is specified to do them.

## Layer 4: the integrations (specified)

An integration is **the creation of the VMs, followed by one call to `deliver`**. It uses layers 1 to 3 as they are and changes none of them: no change to the install scripts, to `nginx.sh` or to the generator ([spec: the commands of an integration](https://github.com/Dimsi-BS/easy-cs-ai/blob/kvm-cloudstack-common/docs/spec-integration-commands.md), branch `kvm-cloudstack-common`).

```mermaid
graph LR
    Config["Configuration\n(cloud-agnostic)"] --> Script["script\n(layer 3)"]
    Script --> Folder["Generation folder"]
    Target["Target file\n(the place: network, pool, image,\nzone, offering, sizes, SSH)"] --> Int
    Config --> Int["kvm / cloudstack\nplan, apply, status, destroy"]
    Folder --> Int
    Int -->|"1. create and mark the VMs"| Place["libvirt on the hypervisor\nor the CloudStack API"]
    Int -->|"2. hosts document\n(addresses, SSH user and key)"| Deliver["deliver"]
    Deliver -->|"3. phase 1 on every VM,\nlink files carried, phase 2"| VMs["VMs"]
    Deliver -->|"4. --json result"| Int
    Int -->|"5. progress marks\n(tags, domain metadata)"| Place

    classDef specified stroke-dasharray: 5 5
    class Int,Deliver,Target specified
```

| Part | Job | Specification |
| --- | --- | --- |
| `deliver` | Runs the scripts of a generation on machines that already exist, by SSH (`scp`, `ssh`, as root, trust on first use of the host keys), phase 1 in parallel, then the link files carried and phase 2. Knows no cloud. Usable alone, for VMs made by hand | [spec: deliver](https://github.com/Dimsi-BS/easy-cs-ai/blob/kvm-cloudstack-common/docs/spec-deliver.md) |
| Common library | The target file, the `plan` / `apply` / marks loop, the four verbs and their exit codes, written once | [spec: the commands of an integration](https://github.com/Dimsi-BS/easy-cs-ai/blob/kvm-cloudstack-common/docs/spec-integration-commands.md) |
| `kvm` | Run on the hypervisor: a disk from a cached cloud image, a cloud-init seed (name, user, public key, nothing else), `virt-install`, the marks in the domain metadata | [spec: KVM](https://github.com/Dimsi-BS/easy-cs-ai/blob/kvm-v1/docs/spec-kvm.md) (branch `kvm-v1`) |
| `cloudstack` | Run from the administrator's machine: `deployVirtualMachine` with no user-data, calls signed by the tool, the marks in tags; creates no network rule | [spec: CloudStack API](https://github.com/Dimsi-BS/easy-cs-ai/blob/cloudstack-v1/docs/spec-cloudstack-api.md) (branch `cloudstack-v1`) |

What every integration keeps: only what it created and marked is listed or destroyed; `plan` changes nothing; `apply` is resumable from the marks; no secret in the target file, the plan, the logs, the marks or the seed. The only secret in motion is the API key of an engine VM, in the link file that `deliver` carries in phase 2.

## The CloudStack page (specified)

A section of the CloudStack UI, contributed to `apache/cloudstack` ([spec: CloudStack](spec-cloudstack.md#architecture), which has its own diagram). It is **not only a layer on top** of the others, and that is where it differs from layer 4:

- **The core in Rust** does the computations of layers 2 and 3 (catalog, validation, sizing, generation) as pure functions, built for Linux and for WebAssembly; the CLI would call it where it uses `jq` programs today. It reopens the [scripting language decision](decision-scripting-language.md) for that part.
- **The status document** of each VM (components, models and their use, certificate) is generated by layer 1 (`install_scripts/lib/status-document.sh`, written); publishing it needs changes to the proxy of layer 1 (an access log, a timer, a path, a monitoring key), specified and not written.
- **It delivers phase 1 through the user-data** of the VM and leaves phase 2 to a checklist, where layer 4 decided on SSH and no user-data: a browser cannot reach the VMs by SSH. Which model the page keeps is to settle when it is designed again after the first real run of `cloudstack`.

## Files passed between the parts

Each arrow above carries a document with a specification of its own. These are the contracts to keep stable:

| Document | From | To | Specification |
| --- | --- | --- | --- |
| Actions, options, exit codes of a script | Layer 1 | Layer 2 | [spec: script contract](spec-script-contract.md) |
| State (`/var/lib/easy-cs-ai/`) | Layer 1 | Layer 2 (`status`, `add`) | [spec: state format](spec-state-format.md) |
| Configuration file (version 2) | The person, layer 3, an AI agent | Layers 2 (`apply`), 3 (`script`) and 4 | [spec: config](spec-config.md) |
| `catalog`, `host`, `config validate` and the other `--json` documents | Layer 2 | Programs, AI agents, the page | [spec: capabilities](spec-capabilities.md), [spec: renderings](spec-rendering.md) |
| Generation folder (scripts of phase 1 and 2) | Layer 3 | A person, `deliver` | [spec: VM generator](spec-vm-generator.md), [spec: several VMs](spec-multi-vm.md#follow-up-scripts) |
| Link file (`link-<vm>.json`, a secret) | An engine VM | A web VM | [spec: several VMs](spec-multi-vm.md#the-link-file) |
| Target file (specified) | The administrator | An integration | [spec: the commands of an integration](https://github.com/Dimsi-BS/easy-cs-ai/blob/kvm-cloudstack-common/docs/spec-integration-commands.md#the-target-file) |
| Hosts document (specified) | An integration | `deliver` | [spec: deliver](https://github.com/Dimsi-BS/easy-cs-ai/blob/kvm-cloudstack-common/docs/spec-deliver.md#the-hosts-document) |
| Status document (generated, not published) | A VM | The page | [spec: CloudStack](spec-cloudstack.md#the-status-document) |

## Tests by layer

| Layer | Tests |
| --- | --- |
| 1, 2, 3 | `bats` in [tests/unit](../tests/README.md), in `EASY_CS_AI_ROOT` mode, with fake components where a real install is needed; `shellcheck` |
| Package | [tests/packaging](../tests/README.md): the `.deb` and `.rpm` installed in clean containers |
| Real machines | [tests/integration](../tests/integration/README.md): `vm.sh` creates throw-away libvirt VMs, `lifecycle.sh` and `multi-vm.sh` run the scripts in them. The `kvm` integration is specified to take over the creation of these VMs from `vm.sh` |
| 4 (specified) | `bats` with a fake of the place (stubs of `virsh`, `virt-install`, `qemu-img`, `xorriso`; a local HTTP server for the CloudStack API) and fake `ssh` and `scp` |
