# Spec: the update of a package on a running stack

[← Back to docs](README.md)

**Status:** accepted (approved by the developer, 2026-12-05), **implemented and unit-tested** with fake components: the no-downgrade rule of the install script, `apply --upgrade`, `script --upgrade`, the `unchanged` / `reconfigured` / `upgraded` statuses (a first install is reported `installed`), a component that fails to upgrade and its pending manifest. The `update` step of the integration scenarios (`lifecycle.sh` step 1b, `multi-vm.sh` step 4) was run on VMs on 2026-12-11; what it does not cover is in [TODO](../TODO.md#release-candidate-4). Written for [rc4](rc4.md#specifications-to-write-first) (decision "Update of a package").

Implementation notes: `script_version` of the state moves with `version` (a newer script that keeps the component at its version rewrites nothing, so an update without `--upgrade` leaves the state byte for byte the same); `easy-cs-ai --version` prints the commit after the version in a release, so the install script reads the first word only; `apply` checks that every installed component of the file has a readable state before any step; `apply --dry-run --json` still prints the document of `config validate` (the versions are in the human plan).

## Purpose

A stack is running (components installed by [`apply`](spec-config.md#apply) or by the [generated scripts](spec-vm-generator.md#generated-script)) and a newer package of `easy-cs-ai` exists. This spec says **what the administrator runs**, **what is kept**, **what changes**, what a run with **no change** does, and what happens on **failure**.

Principles:

- **Installing the package touches nothing.** The `.deb`, the `.rpm` and the tarball only drop files ([packaging](decision-packaging.md#implementation): no maintainer script). No service is restarted, no state is written. The stack keeps running with the components it has, driven by a newer CLI.
- **The administrator then runs the scripts or `apply` again.** That is the update. There is no `update` or `upgrade` command: [`apply`](spec-config.md#semantics-converge) already converges, and the [idempotence of the contract](spec-script-contract.md#idempotence) already says that a different version is an upgrade in place with the user data kept. This spec adds no capability; it fixes the guarantees, closes one trap (the downgrade below) and lists the tests.
- **Models, accounts and data are kept**, always. What cannot be guaranteed is stated as a failure case, never left as a surprise.

## What the administrator runs

Two ways, the same result. One VM at a time, in any order, since [the VMs are independent in phase 1](spec-multi-vm.md#follow-up-scripts).

### With the scripts (the path of a first install)

1. Install the new package on the VM (`apt install ./easy-cs-ai_<version>_all.deb`, `dnf install`, or unpack the tarball).
2. On the machine that holds the configuration: `easy-cs-ai script <file> --package-version <version> [--upgrade]` (a new package version needs a new generation, since a generated script is [a snapshot](spec-vm-generator.md#generated-script) that pins one version). It writes a **new folder** of scripts; the old one is left alone.
3. Run the `easy-cs-ai-1-install-<vm>.sh` of the new folder as root on each VM. The script installs the pinned package when the VM does not have it yet, then runs `run-phase install` (so `apply`, then the new link file when a link leaves the VM).
4. For a link between VMs: run the `easy-cs-ai-2-link-<vm>.sh` of the **same new folder** again, with the new link file of each engine VM. The link script refuses a link file of another generation ([spec: several VMs](spec-multi-vm.md#the-link-script)); that refusal is what tells the administrator to redo it.

### With `apply` (when the configuration is on the VM)

1. Install the new package.
2. `sudo easy-cs-ai apply <file> [--vm <name>] [--upgrade]` on each VM, with the configuration the stack was installed from. `apply --dry-run` first prints the plan: for every component for which the new package has another default version, `engine ollama: 0.5.7 installed, 0.6.0 available` without `--upgrade`, `engine ollama: 0.5.7 -> 0.6.0` with it (see [what changes](#what-changes)).

`apply` does not write a link file or run the link phase: after an update that changes nothing about a link, **nothing to do** for the link (the endpoint is already in the chat interface); after one that does (a rotated key, a new certificate), use the scripts path, step 3 and 4.

### The trap to close: an old script must not downgrade

Today the install script skips the download only when the installed version **equals** the pinned one ([`installed_version`](../vm_script/templates/vm-script.sh.tpl)). A script of an old generation, run after the new package was installed by hand, would therefore **download the old package and install it over the new one**, with a CLI older than the state it meets.

Rule (to implement in the template): the install script compares the installed version with the pinned one, **pre-releases ordered** (`0.1.0-rc3` < `0.1.0-rc4` < `0.1.0`, the order `dpkg --compare-versions` gives with the tilde):

| Installed | Pinned | The script |
| --- | --- | --- |
| none | any | downloads, verifies the checksum, installs |
| equal | same | `already installed`, no download (as today) |
| older | newer | downloads and installs the pinned one: this is the upgrade by script |
| **newer** | older | **stops, exit 1**, nothing downloaded or installed, nothing run: `[ERROR]` naming both versions and saying to generate the scripts again with `easy-cs-ai script … --package-version <installed>`, or to install the pinned version by hand (a downgrade done knowingly) |

An unreadable installed version stops the script the same way (exit 1, nothing changed).

## What is kept

Nothing in this list is touched by an update, whatever changes in the package:

| What | Where | Rule that keeps it |
| --- | --- | --- |
| **Models** | the data directory of the engine (`/usr/share/ollama/.ollama`) and `models` in the state | `data_dirs` are kept; the model list of the state is [the single source](spec-state-format.md#type-specific-fields), and `apply` brings back **no** model that was removed with `remove`, as [for a re-run](spec-cli.md#idempotence-and-resume) |
| **Accounts and conversations** | the Docker volume of LibreChat (`docker-volume:<name>` in `data_dirs`) | a new image recreates the containers, never the volume |
| **Registration state** | `registration_state` and `closed_by` of the LibreChat state | a re-run [never reopens a closed registration](decision-libre-chat-install.md) |
| **Secrets** | `/etc/easy-cs-ai/secrets/` (API key of the proxy, JWT and database secrets, keys of the endpoints), `0600` | a secret is generated once and reused ([contract](spec-script-contract.md#secrets)) |
| **Certificate** | the one nginx serves | [regenerated only when it no longer covers the server name](spec-multi-vm.md#the-certificate-of-the-engine-vm) |
| **State** | `components/*.json`, the defaults, `installed_at` | writers [preserve unknown fields](spec-state-format.md#writing-rules); `installed_at` is kept from the first write |
| **Links** | the `endpoints` of the chat interface, `exposed_via`, `linked_to` | an endpoint already declared is the same arguments again, so no change |

An update never runs `uninstall`, `remove` or `--prune` by itself. `--prune` stays an explicit option of the administrator.

## What changes

1. **The CLI and the layer 1 scripts**: the files of the package (`/usr/lib/easy-cs-ai`, `/usr/bin/easy-cs-ai`). This is all that the package install changes.
2. **The package version pinned in a script already generated**: it does **not** change. A generated script is a snapshot ([spec](spec-vm-generator.md#generated-script)): the new version comes from a new generation (`script … --package-version`), and the old folder keeps pinning the old version, with the no-downgrade rule above.
3. **The components move only when the administrator asks** (decided 2026-12-05): a version of a component other than the one the package was tested with may change its configuration or its data, so `apply` never upgrades a component by itself. Without `--upgrade`, `apply` gives each installed component the version **it already has** (the `version` of its state, passed as `--version`), so the component is `unchanged` even when the new package ships another default, and the run says `0.6.0 available`. With `--upgrade`, a component whose entry has **no `version`** follows the default of the new package (a new Ollama, LibreChat image digest or nginx): the contract says "different `--version`: upgrade in place", data kept. A component whose entry **pins a `version`** is always left at it. On the scripts path, `script <file> --upgrade` writes `"upgrade": true` in the bundle (an optional field, `schema_version` stays 1) and `run-phase install` passes `--upgrade` to `apply`; without it the new generation updates the CLI only. `--dry-run` shows what would move.
4. **The state**: `version` and `script_version` of an upgraded component, `updated_at` when the content changed. A migration of the state format happens only for a [`schema_version` bump](spec-state-format.md#versioning-and-evolution), done by the CLI under the state lock with the `.bak-v<old>` backup; rc4 makes none, and a test checks that a state of the previous release is read as it is.
5. **Services restarted**: only those of a component whose rendered files, version or image changed ([the rule of the contract](spec-script-contract.md#idempotence)); the others are not touched. A component restarted for an upgrade is down for the time of its restart (the engine and the web interface are unavailable then): the spec promises no zero downtime.

The result of `apply` (and of `run-phase`, with `--json`) says for each component whether it was `unchanged`, `reconfigured` or `upgraded` (with both versions), so that the administrator reads what the update did, and a program can check it.

## A run with no change

Running the scripts or `apply` again **with the same package, the same file** changes nothing, and this is what the tests assert:

- exit 0, each component reported `unchanged` (`already installed` in the log), no download, no restart;
- the state files are **byte for byte** the same (`updated_at` included) and no service has a new start time (`ActiveEnterTimestamp`);
- no model is pulled again, no container is recreated, the certificate and the secrets are the same files;
- the one thing rewritten is the **link file** of an engine VM, at each run ([decision of the review](rc4.md#decisions-of-the-review)): with the same content, except the generation when the folder changed, and written atomically.

The same holds for an update whose new package changes no component: `apply` reports `unchanged` everywhere.

## Failure cases

| Case | What happens | What the administrator does |
| --- | --- | --- |
| Checksum of the package does not match | exit 5, nothing installed ([today](spec-vm-generator.md#generated-script)) | fix the source or the `--package-sha256`, run again |
| Installed package newer than the pinned one | the install script stops, exit 1, nothing changed (see [the trap](#the-trap-to-close-an-old-script-must-not-downgrade)) | generate the scripts again for the installed version |
| A component fails to upgrade | `apply` stops at that step with the exit code of the script, naming it; the old component file stays, with a [pending manifest](spec-state-format.md#pending-manifest) of what the upgrade added; **no global rollback**, components already upgraded stay upgraded ([as for `apply`](spec-config.md#failure-and-resume)) | read the log of the step, fix the cause, run again: every step checks before acting |
| The new package cannot read the state (`schema_version` higher than it knows, or a damaged file) | exit 1 before any change, naming the file | install the package that wrote it, or repair the file |
| The configuration no longer validates with the new package (an option removed or renamed) | `apply` and `script` stop at the validation (exit 2, JSON path), **before any side effect** | edit the file (`config edit`), run again |
| The upgrade of LibreChat fails after its containers were recreated | the volume is untouched, so accounts and conversations are kept; the unit may be down | run again; if the image cannot start, install the previous package and run `apply` with it (a downgrade done knowingly, data kept) |
| LibreChat was installed by `v0.1.0-rc4` or older, under the name `librechat` | the install script stops, exit 4, nothing changed; accounts and conversations are **not** carried over ([rename](decision-readable-names.md)) | uninstall it with the previous package, then update |
| A VM is interrupted halfway (reboot, loss of the shell) | the next run resumes; the lock is released with the process | run again |
| A link file of another generation on the link phase | refused, exit 1, naming the two generations | run the install script of the engine VM of the same folder, copy its link file |
| Machine stopped between packages (the engine VM updated, the web VM not) | each VM works with its own package; the link keeps working, since the API of the proxy does not change with a package | update the other VM when convenient |

A **rollback to the previous package** is not an operation of its own: it is installing the previous package and running its scripts or `apply`, after installing that package by hand (the script of the old generation then finds the installed version equal to its pin). The data kept is the same, but a state written by a newer CLI may be refused by an older one (row above): rc4 does not promise it.

## Not covered

- **Zero downtime**, canary or rolling updates across VMs: the administrator orders the VMs.
- **Automatic updates** (`apt`/`dnf` repository, timer): [packages are downloaded directly](decision-packaging.md#consequences) until a repository exists.
- **Moving an engine VM or a model**: [rc4 work 4](rc4.md#4-update-and-maintenance-by-hand), another task.
- **Updating the operating system** or Docker, which the administrator does with their own tools.

## Open questions

1. **Decided (2026-12-05): components do not move with the package unless `--upgrade` is given** (point 3 of [what changes](#what-changes)), because a newer component may not be supported by this version of easy-cs-ai.
2. **Decided (2026-12-05): an installed package newer than the pinned one stops the script** (exit 1), instead of continuing: a script is a snapshot made for one version and does not run on another.

## Tests

- **`bats` with fake components** (`EASY_CS_AI_ROOT` mode, in `tests/unit`; the install-script template tests extend `generator_vm.bats`, the rest `cli_apply.bats`, `common_state.bats` and `cli_phase.bats`):
  - `apply` again on the same file: exit 0, every component `unchanged`, state files byte for byte identical, no call to the install of a script that logs `already installed`, no fake `systemctl restart`.
  - A fake component whose script version and default `version` changed: without `--upgrade`, `apply` reports `unchanged` and `<new> available`, passes the installed version, state untouched; with `--upgrade`, `upgraded` with both versions, the state `version` and `script_version` follow, `data_dirs`, `models`, `secrets`, `installed_at` and the default flag are unchanged, `updated_at` changes. Same with the `upgrade` field of the bundle on `run-phase install`.
  - Same component with the `version` pinned in the file: left at it, `unchanged`.
  - `apply --dry-run` prints `installed, available` without `--upgrade` and `old -> new` with it, and changes nothing.
  - A component that fails to upgrade: exit code of the step, step named, old component file untouched, a pending manifest (the fake components keep one through the functions of `common.sh`, as the real scripts do) listing what the run tracked before it failed, the components already upgraded kept; `status` and its `--json` show the old version, with no advice to uninstall; a second run completes, removes the manifest and records what it listed in the `files` of the component.
  - A state with a `schema_version` higher than known: exit 1 before any change; a state of the previous release (fixture of rc3) read and kept as it is.
  - A model removed with `remove` is not brought back by `apply`; a configuration whose option became invalid fails at the validation with no side effect.
  - The install-script template with a fake package source and a fake `installed_version`: none, equal, older and **newer** (exit 1, no download, nothing run, an `ERROR` naming both versions), pre-release order (`rc3` < `rc4` < `0.1.0`), an unreadable installed version (exit 1), checksum mismatch (exit 5).
  - `run-phase install` on a second run: the link file rewritten with the same content, atomically, the generation of the bundle used.
  - `--json` of `apply` and `run-phase`: the `unchanged`, `reconfigured` and `upgraded` statuses, with versions.
- **A step of an integration scenario** (`tests/integration`, on real VMs, [as for the other scenarios](../tests/integration/README.md)): a new `update` step in `multi-vm.sh` and in `lifecycle.sh`, after the conversation through LibreChat and before the second run:
  1. build a second package (the working tree with its `CLI_VERSION` raised, or a package of the previous release for the other direction), install it by hand on each VM;
  2. record before: the models of the engine, an account created through the API of LibreChat, a marker written in a conversation, the state files, the secrets, the start times of the services;
  3. generate a new generation of the scripts with the new `--package-version` (first without `--upgrade`: components unchanged, then with it: components upgraded), run the install scripts and the link script (and, on the one-VM lifecycle, `apply`);
  4. assert after: the same models, the same account (login through the API) and the conversation, the secrets and the certificate unchanged, a reply through LibreChat, the components at the versions of the new package after the run with `--upgrade`, where the file does not pin them, the old script of the old generation run once more **stops with exit 1 and changes nothing**;
  5. run the new scripts a second time: nothing changes (state files and start times identical).

  The step is the proof asked by [exit criterion 3 of rc4](rc4.md#exit-criteria): it must be run on a VM before the tag.
