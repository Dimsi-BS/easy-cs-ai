# Spec: `service start|stop|enable|disable|status`

[← Back to docs](README.md)

**Status:** approved by the developer (the pull request of this spec was merged), **implemented and unit-tested** (`install_scripts/lib/cli-service.sh`, `tests/unit/cli_service.bats`); run on a VM on 2026-12-30 by step 3b of `lifecycle.sh` ([test plan](#test-plan)), except the vLLM instances. Not part of rc4. All the open questions are settled (see the end of the page). It closes the two lines of [TODO.md](../TODO.md#maintenance-by-hand-gaps) about stopping, starting and the automatic start. The points that are the developer's to settle are in [Open questions](#open-questions), each with a recommendation; the rest is written as decided so that approving the page approves them.

## Purpose

Today [maintenance by hand](maintenance.md#stop-start-and-the-automatic-start) tells the administrator to type `systemctl` on the units of the components, in the right order, and to know a trap: `systemctl disable easy-cs-ai-libre-chat.service` alone does not keep LibreChat from coming back at boot (its containers have `restart: unless-stopped`). Nothing tests it. The command set below replaces those lines:

```text
easy-cs-ai service status  [<type> <name>] [--json]
easy-cs-ai service start   (<type> <name> | [<type>] --all) [--health-timeout <s>] [--no-wait] [--dry-run] [--json]
easy-cs-ai service stop    (<type> <name> | [<type>] --all) [--force] [--dry-run] [--json]
easy-cs-ai service enable  (<type> <name> | [<type>] --all) [--now] [--health-timeout <s>] [--no-wait] [--dry-run] [--json]
easy-cs-ai service disable (<type> <name> | [<type>] --all) [--now] [--force] [--dry-run] [--json]
```

`service` is a branch of the [tree of commands](spec-cli.md#the-tree-of-commands), next to `status`. Nothing here is an action of the [script contract](spec-script-contract.md): the CLI acts on units, the scripts do not change (see [Where the units come from](#where-the-units-come-from)).

## Decisions

### Where the units come from

**The component declares its units; the CLI never holds a unit name.** A new component needs no CLI change, as for [dispatch](spec-cli.md#dispatch) and `requires`.

- `describe` gains an optional `service` object (additive, no bump of `schema_version`): `{ "units": ["ollama.service"], "per_model": false, "stop_on_disable": false }`. `units` are the fixed units; `per_model: true` says that the component also has one unit per model (vLLM: `"units": []`, `"per_model": true`); `stop_on_disable` is explained [below](#enable-and-disable-act-on-the-boot-only).
- What the CLI acts on is read from the **state**, which says what this machine really has: the units of `service` (the state gains `service.units`, an array; the existing `service.unit` is read as a one-element array, so no state file needs a migration) and, for an engine with a unit per model, the `unit` of each entry of `models` ([state format](spec-state-format.md#type-specific-fields)). `describe` is read only for the flags and for `--dry-run` and `catalog`, which need the declaration before an install. A component with no unit (llmfit is a command, not a service) is **skipped** by `--all` with an `INFO`, and named explicitly it is exit 4 (`nothing to act on`).
- Units shipped today: `ollama.service`, `nginx.service`, `easy-cs-ai-libre-chat.service`, `vllm@<instance>.service` (`stop_on_disable: true` for LibreChat only). `docker.service` is never touched: other containers of the machine may need it.
- A component that is not installed is exit 4, as for `exec`. A component in the state whose unit does not exist any more (removed by hand) is reported by `service status` and an error (exit 6) for the other commands.

### Scope

- **`<type> <name>`** acts on one component, **`[<type>] --all`** on every installed component with units (of the type, if given), as `uninstall`: a bare `service stop` is a usage error (exit 2) that suggests `--all`, so that nobody stops the VM by forgetting an argument. `service status` is read-only and needs no argument: it means all.
- **Order.** The order is that of `requires` read from the state files, as `uninstall --all`: **`start` and `enable --now` go dependencies first** (provisioning, proxy, engine, chat interface), **`stop` and `disable --now` go dependents first** (chat interface, engine, proxy). Among components with no relation, the [install order](spec-cli.md#uninstall) or its reverse applies. The units of one component follow the order of the state; for vLLM the instances are independent.
- **A component another one needs is refused, not cascaded.** `service stop engine ollama` while LibreChat (or the proxy fronting it) is running is exit 4 and names them, with the command to run first (`easy-cs-ai service stop chat-interface libre-chat`), as the [refusal of `uninstall`](spec-cli.md#uninstall). `--force` stops it anyway (the dependents then answer errors, which is the point of the option). The same rule the other way: `start` of a component whose requirement is not running is exit 4 naming it. `--all` never needs `--force`, its order satisfies both.
- **What needs an engine** is not a `requires` (an engine serves alone): it is what the models of its state are wired to, the proxy that fronts them (`exposed_via`) and the chat interfaces that show them (`linked_to`). An engine with no model stops without `--force`. `start` follows `requires` only. An `--all` command never refuses because of a component it acts on itself.
- Only dependencies that are **installed here** count: a web VM whose engine is on another VM has the engine only as an endpoint, so stopping the web stack never asks about it, and the other VM is not known ([several VMs](spec-multi-vm.md): the units are those of the VM you type on).

### `enable` and `disable` act on the boot only

- `enable` / `disable` act on the **start at boot** (`systemctl enable|disable <unit>`), with no effect on what runs now. **`--now`** adds the start (`enable --now` = enable then `start`, health wait included) or the stop (`disable --now` = `stop` then disable). Without `--now`, a running component keeps running after `disable`, and a stopped one stays stopped after `enable`.
- **The trap of LibreChat.** The containers are `restart: unless-stopped`: Docker brings back, at its own start, those that were running when it stopped. `disable` of a **running** LibreChat without stopping it is therefore not a "no automatic start": the stack comes back at the next boot. **Decided (approved by the developer): `disable` implies `--now` for a component whose `describe` says `stop_on_disable: true`**, announced (`WARN easy-cs-ai-libre-chat.service: its containers restart with Docker, stopping it too`, and `implied_now: true` in `--json`). The option is declared by the component, not special-cased in the CLI, so another Docker-based component gets it by saying so. A stopped LibreChat is only disabled (nothing to bring back). Rejected (by the developer's choice): *warn only* (the trap stays, the warning is read after), and *refuse* (the administrator who wants it off has to type the longer command to be told what the CLI already knows). The price is that "keep it running until the next reboot, but not after" is not expressible on LibreChat: that is a rare wish, and `systemctl disable` stays available for it.
- `disable` does not uninstall: state, configuration, data and secrets stay, as in [maintenance](maintenance.md#stop-start-and-the-automatic-start). Docker (`docker.service`) stays enabled.

### `start` waits for the health

- `start` (and `enable --now`) runs `systemctl start`, then polls the component's own `status` action every 2 s until it is healthy: the one probe of the [contract](spec-script-contract.md#health-check), not a second implementation. The timeout is the `health_timeout` of `describe`, overridable with `--health-timeout <seconds>`; `--no-wait` returns right after `systemctl start` returns. An unhealthy answer at the end is **exit 6** with the last lines of `journalctl -u <unit>` on stderr; a unit entering `failed` while waiting fails at once, as [`wait_for_http`](spec-script-contract.md#health-check). `systemctl start` failing is exit 6 as well.
- For vLLM, `start` of the engine waits for every instance, one after the other in the order of the state, each with the timeout of the engine (a model load can take minutes: see the 600 s of `add-model`). A whole VM `start --all` can take the sum of the components; this is announced (`INFO waiting for <component> (up to <n> s)`).
- `stop` waits for `systemctl stop` to return and checks that the units are inactive: no health notion. An already-stopped component is `unchanged`, exit 0, as `start` of a running one: the commands converge and are safe to re-run, as everywhere.

### Root, `--dry-run`, state, journal

- `start`, `stop`, `enable`, `disable` need **root** (exit 4 and a hint for `sudo`, never a re-execution): they are added to the changing actions of the CLI ([privileges](spec-cli.md#privileges)). `service status` runs unprivileged, like `status` (`systemctl is-active` and `is-enabled` need no root). `--dry-run` needs no root, changes nothing, and prints the `systemctl` command lines in order, with the implied `--now` and the refusals it would hit.
- **The state files are not touched.** Whether a unit runs or starts at boot is systemd's, and a copy in the state would drift at the first manual `systemctl`. The state keeps meaning "installed". Each change writes one line to the journal ([`log_event`](spec-script-contract.md#action-journal), `service stop engine ollama units=ollama.service exit=0`); no lock beyond one of the component (a `service` command and an `install` of the same component do not run together, busy is exit 4).
- `--json` prints one document, an array sorted in the order the commands ran: `component`, `type`, `unit`, `action`, `result` (`started`, `stopped`, `enabled`, `disabled`, `unchanged`, `failed`), `implied_now`, `healthy` (for the commands that wait). No secret appears (there is none in a unit name).

### `install` and `apply` bring a component back

An `install` of a component (and `apply`, which runs the same step for each component of a file) leaves it **enabled and started**, whatever `service` did before: it is what [maintenance](maintenance.md#stop-start-and-the-automatic-start) already says, and what "make the machine match a file" means. It is not a surprise but it must not be silent: the script says `INFO <unit> was disabled, enabled again` or `was stopped, started again`, and an `apply` of a stopped component reports it as `started` in its [result](spec-update.md#what-changes) rather than `unchanged`. A component that `service disable` turned off therefore stays off only until the next `apply`. **To verify at implementation:** what `apply` does today for an `unchanged` component whose unit is stopped (the scripts call `systemd_enable_now` on a path that may be skipped when nothing changed); the rule above is **decided (approved by the developer)**, and if it needs a change in the scripts it is a line of this spec's implementation, not of [TODO.md](../TODO.md).

### The state of the units: `service status`, not new columns of `status`

**Decided (approved by the developer): a command `service status`, and `status` untouched.**

```text
COMPONENT  UNIT                           ACTIVE    ENABLED
ollama     ollama.service                 active    enabled
nginx      nginx.service                  inactive  disabled
libre-chat  easy-cs-ai-libre-chat.service   active    enabled
```

- `ACTIVE` is the `systemctl is-active` word, `ENABLED` the `is-enabled` one (`enabled`, `disabled`, `static`, `not-found`). One row per unit (vLLM has a row per model). `--json` is an array of the same fields. **Exit 0 whenever it could read**, since it reports and does not judge (`status` is the one that exits 6 on an unhealthy component): a stopped component is not a failure of this command.
- Why not the columns of `status`: `status` already carries `RUNNING` (the unit is active) and `HEALTHY`, and only `enabled` is new; the table is already wide, one row per component cannot show a vLLM with a unit per model, and `status` is the command whose exit code means "something is unhealthy", which a deliberately disabled unit must not change.
- **Point of contact with the specification of `status`** (the `URL` column, [TODO.md](../TODO.md#components), specified in parallel): this spec adds **nothing** to the table or to the `status --json` objects, so the two specs do not collide. The developer chose not to add an `ENABLED` column to `status`; a later change of that choice would be decided together with the width and the order of columns settled for `URL`, and the rule for a component with several units (an `enabled` that is `partial`?) would go there.

## Contract and CLI additions

- **Script contract:** the optional `service` object of `describe` (units, `per_model`, `stop_on_disable`); the state's `service.units`. No new action, so a script run on its own is unchanged. `catalog` carries the `service` entry verbatim.
- **CLI:** the `service` command (five forms above) in the tree of commands, `--help` and the dispatch, root check for the four changing forms, [exit codes](spec-cli.md#exit-codes) as in the table: 2 usage (no scope, unknown subcommand, `--now` on `start`), 4 not root / not installed / no unit / a dependency is running or not running / busy, 6 not healthy or unit failed, 130 and 143 interrupted (units already changed stay as they are, no rollback: the commands converge, run again).
- **Documentation:** [maintenance](maintenance.md#stop-start-and-the-automatic-start) loses its `systemctl` block and its "not tested" line when this is implemented, keeping the explanation of the containers and of `docker.service`; [spec: CLI](spec-cli.md), [spec: state format](spec-state-format.md), [status](status.md), [TODO.md](../TODO.md) and the [roadmap](status.md#roadmap) follow in the same change.

## Test plan

Unit tests (bats, `tests/unit/cli_service.bats`), with the fake components of the other CLI tests and a **fake `systemctl`** that records its calls and answers from a state directory. The scripts skip `systemctl` in `EASY_CS_AI_ROOT` mode (`is_test_root`); the CLI follows the same convention and takes the program from `EASY_CS_AI_SYSTEMCTL` (default `systemctl`, honoured only in that mode, like the other test variables), so a test fails if the real one would be called:

- the units come from the state (`service.units`, the old `service.unit`, the `unit` of each model of a fake engine with `per_model`), a component with no unit skipped by `--all` and exit 4 when named, a component not installed (4);
- order: `start --all` dependencies first, `stop --all` dependents first, read off the recorded calls, with an engine, a proxy and a chat interface;
- refusals: `stop` of a required component (4, the dependents named, the command suggested), `--force` accepted, `start` with a stopped requirement (4), no scope (2), `--now` on `start` (2), not root (4) and `--dry-run` without root;
- `enable` / `disable` alone call only `enable` / `disable`; with `--now` the start (and the wait) or the stop come in the right order; `disable` of a fake with `stop_on_disable` stops it, with the `WARN` and `implied_now`, while stopped it only disables; a fake without the flag does not stop;
- `start` waits: a fake whose `status` turns healthy after a few polls (exit 0, polled), one that never does (6 after `--health-timeout`, the journal lines on stderr), `--no-wait`, a unit that fails at once (6, no waiting), the default timeout read from `describe`;
- convergence: `start` of a running and `stop` of a stopped component are `unchanged`, exit 0, a second run changes nothing;
- the state files are byte for byte the same after each command; one journal line per change; `--json` has the fields above and no secret;
- `service status`: the table and `--json`, a vLLM-like fake with a row per instance, a stopped and a disabled unit (exit 0), a unit that does not exist (`not-found`), no root needed;
- `install` of a component that `service` stopped and disabled says it enabled and started it again (fake script), and `apply` reports `started`;
- the tree of commands and `--help` list `service`; `catalog` carries the `service` entry; `shellcheck` clean.

Scenario on a VM: a step **3b** of [`tests/integration/lifecycle.sh`](../tests/integration/lifecycle.sh), after the reboot step, which replays the sequence that [maintenance](maintenance.md#stop-start-and-the-automatic-start) says to run by hand and that no test has run:

1. `service stop --all` then `status`: exit 6 for the four components, nothing answers on 443; `service stop engine ollama` alone while LibreChat runs is refused (exit 4) with the stack still up;
2. `service start --all`: exit 0 with each component healthy, the model answers through LibreChat again;
3. `service disable --all` (LibreChat stopped by its `stop_on_disable`), `sudo systemctl reboot`, wait for ssh: `service status` shows every unit `inactive` / `disabled`, **no LibreChat container exists** (`docker ps -a`), `status` exit 6 — the case the TODO line asks to run;
4. `service enable --all --now`, then the same checks as step 3 of the scenario (healthy, account kept, model answers), and a last reboot to prove the automatic start is back;
5. `install` of one disabled component says it enabled it again, and `service disable chat-interface libre-chat` on a stopped stack only disables.

The vLLM instances are run in the `vllm-gpu.sh` scenario, not here (they need a GPU): one added step there stops and starts the engine and checks that each instance comes back healthy.

## Open questions

1. ~~`disable` of LibreChat without `--now`~~ **Settled:** implied stop with a `WARN` (see [above](#enable-and-disable-act-on-the-boot-only)).
2. ~~A `restart`~~ **Settled (developer): not added for now.** `service stop` then `service start`, or `install --keep-options` ([update](spec-update.md)), do the job; a `restart` can be added later as a `stop` then a `start` with the rules above, without changing anything else.
3. ~~`apply` of a stopped component~~ **Settled (developer): `apply` starts it again** and reports `started` ([above](#install-and-apply-bring-a-component-back)); a file is stronger than a `service disable`.
4. ~~`status` and the `enabled` column~~ **Settled:** `service status` is kept, `status` is left as it is ([above](#the-state-of-the-units-service-status-not-new-columns-of-status)).
