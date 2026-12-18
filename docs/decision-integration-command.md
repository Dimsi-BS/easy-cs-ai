# Decision: an `integration` command for the integrations

[← Back to docs](README.md)

**Status:** proposed (developer, 2026-12-18: the principle), the dispatcher is written and unit-tested with a fake integration (`cmd_integration` of `package/bin/easy-cs-ai`); no integration is shipped yet. The library of the integrations takes the name of the integration as an argument and does not depend on it. It is not about [the integration order](decision-integration-order.md), which ranks alternative components.

## Context

An integration (`cloudstack`, `kvm`, and later another cloud or hypervisor) is **not a component**. It is a layer above the configuration: it creates the VMs of a configuration where they must live, then hands them to [`deliver`](spec-deliver.md) ([spec: the commands of an integration](spec-integration-commands.md)). It installs nothing in a VM, has no `describe`, no state in a VM and no place in the contract of the scripts, so neither `component`, `install` nor `exec` fits it.

The specifications made each integration a **word of the root**: `easy-cs-ai cloudstack plan|apply|status|destroy`, `easy-cs-ai kvm …`. That is what [the `component` decision](decision-component-command.md) took away from the types: the root depends on the list of integrations, a new one (Proxmox, VMware, OpenStack…) takes a new reserved word, and that word can clash with a general command or with a type.

## Decision

- **The commands of an integration go through `integration`**: `easy-cs-ai integration <name> <verb> […]`, with the four verbs of the [spec](spec-integration-commands.md) (`plan`, `apply`, `status`, `destroy`). `integration` alone lists the integrations shipped.
- **The root holds one word for all of them.** An integration is a value of a command, never a command: `integration kvm apply`, not `kvm apply`.
- **The integrations are found in the files shipped** (one file per integration, `vm_script/lib/integration-<name>.sh`), never in a list of the CLI, so a new integration needs no change of the dispatcher, of the help or of the reserved words, as for a component.
- **No alias and no old form.** `easy-cs-ai kvm …` and `easy-cs-ai cloudstack …` are not commands (exit 2, the hint says `integration`). Nothing of them is released: only the specifications used these words.
- **`deliver` stays at the root.** It also runs on VMs that exist without any integration (a hosts document written by hand), and an integration only calls it. The same for `script`, which writes the generation that an integration reads.
- **The grammar is the one of `component`**: a first word that is a general command, then the group, then the target, then the action. The first word is always a verb or a group noun (`install`, `component`, `integration`), the kind of target is never a word of the root.

## Why

- **A new integration takes no word of the root**, and a new general command cannot be shadowed by one.
- **The root says what the CLI does.** The integrations are one entry of the help, next to `component`, instead of one entry each.
- **An integration is not a component, and the command line says so.** `component` is for the actions of the contract of a script that installs a program; `integration` is for the verbs of a place where VMs are created. Neither command is stretched to hold the other.
- **Same rule as `component`**, so there is one thing to learn and one decision to read for both.

## Consequences

- **The commands change in the specifications only.** The common library (`integration_main <integration> <verb> <args>`) keeps its interface: the dispatcher of `integration` is the one that calls it.
- **The dispatcher and the help are written** (done): the `integration` node in [the tree of commands](spec-cli.md#the-tree-of-commands), the list of integrations read from the files shipped, and the refusals below. They are in [TODO](../TODO.md#delivery-shared-by-the-cloudstack-and-kvm-integrations).
- **A longer command** than `kvm apply`. The commands people type every day are not affected.
- **Two words for what a person may call the same thing**: `integration` here, and "integration" for the tests that run on a VM (`tests/integration/`), which are not commands of the CLI.

## Behaviour

- `integration` lists the integrations shipped and nothing else (no call of the place, no root, no target). It is a human rendering with **no JSON form**, like `component`: `--json` on `integration` alone is a usage error (exit 2), whose message points to `catalog --json` once the catalog lists the integrations ([spec: capabilities](spec-capabilities.md)).
- `integration <name>` with no verb prints the help of that integration (its options and its target file), exit 0.
- `integration <name> <verb>` is valid for `plan`, `apply`, `status` and `destroy`. Any other word is a usage error (exit 2) that lists the four verbs.
- An unknown integration is a usage error (exit 2) that lists the valid ones, as `install` does for a component.
- `--json`, `--dry-run` and `--verbose` go before `integration` like the other global options, and `--json` and `--dry-run` are also accepted after the verb ([rule](decision-json-output-rule.md)).
- **Privileges** are those of the integration, not of the command: `kvm` runs on the hypervisor as a user of the `libvirt` group and `cloudstack` as any user with an API key, neither needs root.

## Alternatives considered

| Alternative | Why not |
| --- | --- |
| One command per integration at the root (`kvm`, `cloudstack`), as specified before | The root depends on the integrations, and a new one takes a reserved word: what the `component` decision removed. |
| `component integration <name> <verb>` | An integration is not a component: it has no `describe`, no contract of actions and installs nothing in a VM. It would make `component` hold two different things. |
| `integration` as an optional prefix of the two commands | Two ways to write the same command, and the names stay reserved. |
| An alias of the old form | The names would stay reserved words, so nothing is gained. |
| `deliver` under `integration` | `deliver` works without an integration, on any VMs that exist. |
