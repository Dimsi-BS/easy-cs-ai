# Release candidate 4 (0.1.0-rc4)

[← Back to docs](README.md)

**Status:** proposed, decisions of the review below taken. rc4 is the first version meant to be **stabilized**: no new feature, only what is needed to set up a local AI spread over several VMs, installed the first time with scripts and maintained afterwards with manual commands.

**Base.** rc4 is cut from `main` **after** the two open pull requests are merged: [#17](https://github.com/Dimsi-BS/easy-cs-ai/pull/17) (a folder per generation, with an install script per VM and a link script for the VMs that show a model of another VM; `proxy nginx export-link`, `run-phase`) and [#22](https://github.com/Dimsi-BS/easy-cs-ai/pull/22) (the generator of the status document of a VM). The order does not matter: #22 may come first. From then on, `main` takes only fixes until the tag.

## Goal

An administrator can:

1. **Install the first time with scripts only**: describe the VMs (`config new`, `config edit`), generate the folder of scripts (`script`), run the install script of each VM as root on a fresh VM, then the link script of the web VM with the link file of its engine VM. No `easy-cs-ai` command is typed by hand on a VM for this path ([spec: several VMs](spec-multi-vm.md#follow-up-scripts)).
2. **Maintain afterwards with commands**, by hand on each VM, with no script generated again: `status`, `add` and `remove` a model, change an option by installing again, link or unlink a chat interface (`add-endpoint`, `remove-endpoint`), `component … <action>`, `exec`, `uninstall` and `uninstall --purge`. When something changes (a new package, another address for the engine VM, a replaced VM), the **commands of easy-cs-ai make the change**: no procedure made of files edited by hand.
3. **Trust it**: every claim of the documentation about this path has been run on real VMs, and running a script twice changes nothing.

Two reference topologies: **one engine VM and one web VM**, and **the whole stack on one VM** (the easier case). Ubuntu 24.04, CPU only. The scenario of three VMs of `tests/integration/multi-vm.sh` is reduced to the first one: it runs on one engine VM and one web VM, and the commands typed by hand that the third VM covered (`add-endpoint`, `relink --endpoint`) go to a second endpoint of the same web VM (written, not run on a VM).

## In scope

| Area | What rc4 guarantees |
| ---- | ------------------- |
| First install | The install script of each VM installs its slice from a pinned package, is idempotent, and survives a reboot |
| Several VMs | One engine VM linked from one web VM, with the `next_steps` of `script` and the `engine_address_unknown` warning |
| Link between VMs | The link file of the engine VM (`proxy nginx export-link`), the link script (`run-phase link`) with the address given by the administrator (`--host`), the certificate of the engine VM, `chat-interface libre-chat add-endpoint` and `remove-endpoint` |
| Update | A new package, then the scripts or `apply` run again: the models, the accounts and the data are kept |
| Maintenance | The commands of goal 2, each documented and run |
| Documentation | One path from the README to a running several-VM stack, and one page of maintenance tasks |

## Out of scope

Kept for later, and stated as such in the README:

- vLLM (written, never run on a GPU) and a GPU in general; rc4 is CPU only, on Ubuntu 24.04.
- AnythingLLM: not started, and not necessarily relevant, so it is not a planned item of rc4 or of what follows.
- Debian 12 and 13: **out of rc4, decided on 2026-12-12**. The scenario ([`debian.sh`](../tests/integration/debian.sh)) never completed: a first attempt on a Debian 12 VM found three defects, two fixed on `main` (the VM got no address, #82; `apt-get install jq` found no package list on a cloud image, #84), and a third reported but not yet checked on the host (`llmfit` 1.1.16 needing a newer C library than Debian 12 has). Debian stays "targeted", not run (see [supported distributions](supported-distributions.md#debian-12-and-13-out-of-rc4)). Let's Encrypt against the real service stays untested, not blocking.
- The Apache CloudStack integration, through its API or as a page of its UI ([page spec](spec-cloudstack.md), long term), and every constraint of a platform, such as the size of the user-data: the scripts are minimal thanks to the phase commands, and the platforms are another subject. The publication of the status document by the proxy (the timer, `/easy-cs-ai/status.json`, the monitoring key) is out too: #22 only brings the generator of the document.
- A command that finishes the link between VMs from one VM to the other, and **any transfer of files between VMs**: the administrator moves the link file with the means of their choice, and the documentation only says that it is a secret to protect while it travels.
- Three VMs or more.

## Decisions of the review

| Subject | Decision |
| ------- | -------- |
| Update of a package | The package install touches nothing (as today). The administrator then runs the scripts or `apply` again. rc4 guarantees that the models, the accounts and the data are kept, and that a run with no change changes nothing. |
| Replacing an engine VM | The commands of easy-cs-ai make the change (the link of the web VM redone with the new address); the sequence is documented and run once. |
| Moving a model to another engine VM | **Out of rc4** (decided 2026-12-05): no command, no documented sequence, no scenario step. The warning of `remove` when a link file names the model stays. |
| Address of the engine VM | The administrator passes the address to use at the moment of the link (`--host` of the link script): they control their network. Tested on a network where no DNS knows the engine VM. |
| List of the models of a link | The scripts always pass `--model`. `add-endpoint` typed by hand without `--model` stays as it is (LibreChat asks the engine at its start); it is documented as a known behaviour. |
| Link file | Written on the engine VM at `/var/lib/easy-cs-ai/link-<vm>.json`, root, `0600`, last (its presence says that phase 1 is finished), rewritten at each run, removed by `uninstall`. The copy on the web VM **is removed by the link script when it ends**, unless the administrator asks to keep it; the key lives on in its own secret file (`/etc/easy-cs-ai/secrets/`, `0600`). |
| Conversation through LibreChat | Checked in the scenario, through the API (an account of test, the chat route of LibreChat, a reply from the engine), no browser. **Run on VMs on 2026-12-11**: `multi-vm.sh` and `lifecycle.sh` (one shared helper) follow the routes of LibreChat 0.8.7 (`POST /api/agents/chat/<endpoint>`, the SSE stream of the generation, the conversation read back), see [the tests](../tests/integration/README.md#the-conversation-through-librechat). |
| Merge order | Any, #22 may come first. |

## Specifications to write first

Two decisions of the review change or add behaviour, so each needs a specification, approved, before any code ([AGENTS.md](../AGENTS.md)):

- [x] **The copy of the link file removed by the link script.** The copy on the web VM is removed when the link script ends, unless the administrator asks to keep it. This changes the behaviour of #17, which keeps the copy and removes it only with `--remove-link-files` ([spec: several VMs](spec-multi-vm.md#the-link-script)): the option to keep it, the case of a failed run (the copy stays, so that the run can be repeated), the message, and the tests.
- [x] **The update of a package on a running stack**, written in [spec: update](spec-update.md) (accepted): what the administrator runs, what is kept, what changes, a run with no change, the failures and the tests.
- [x] **The commands of maintenance that are missing** (replace an engine VM, rotate the key, print the certificate), in [spec: maintenance commands](spec-maintenance-commands.md) (accepted), and the choice of the options of an install again, in [decision: reinstall](decision-reinstall-options.md) (accepted).

## Work

### 1. Run what is only written

Written and unit-tested, then run on libvirt VMs (Ubuntu 24.04, CPU only): `multi-vm.sh` on three VMs on 2026-12-04, then on two VMs, with the update, the conversation through LibreChat, `rotate` and `replace`, and `lifecycle.sh` on one VM, on 2026-12-11. What those runs do not cover is in [TODO](../TODO/README.md). The runs of 2026-12-18 and 2026-12-19 on the `.deb` are in the [exit criteria](#exit-criteria).

- [x] `tests/integration/multi-vm.sh` after #17, on one engine VM and one web VM (run on 2026-12-11): the install scripts of one generation, the link script with the link file, the conversation through LibreChat, a second run changing nothing, then `uninstall --all --purge` leaving nothing. The new options of `vm.sh` (`--reuse`, `link`, `--update`, `--previous`) were exercised by these runs.
- [x] `tests/integration/certificates.sh` (`provided`, and `letsencrypt` against Pebble) on `origin/main` after #81 to #84, on an Ubuntu 24.04 VM (run on 2026-12-12): 65 passed, 0 failed. Let's Encrypt itself (staging or production) is not covered.
- [x] `tests/integration/lifecycle.sh` (the whole stack on one VM) on a package, not on a checkout: the `.deb` built as the release workflow builds it (`ECSAI_VM_PACKAGE_FORMAT=deb`), twice in a row from a clean VM on 2026-12-18, **131 passed, 0 failed** each time (26 minutes each), the update moving Ollama from 0.35.1 to 0.40.24 and a message written before the update read back after it. The package carried `CLI_VERSION` `0.1.0-rc3`; `CLI_VERSION` is now `0.1.0-rc4` ([exit criterion 6](#exit-criteria)), and the package of the tag differs by its version string only.
- [x] The packages built as the release workflow builds them, installed on a clean Ubuntu 24.04: `tests/packaging/packages.sh` in containers (33 passed, 0 failed, 2026-12-18), and the `.deb` on VMs by `lifecycle.sh` and `multi-vm.sh`. Not run: the release workflow with `package/get-nfpm.sh` (the released binary replaced `go install` of `nfpm`), the publication on a tag, the `.rpm` on a VM.
- [x] `multi-vm.sh` on the `.deb`, one engine VM and one web VM, run on 2026-12-18 (see [exit criterion 2](#exit-criteria)); the commands the scenario had not run were added and run: `relink --dry-run`, `relink --as`, `add-endpoint --dry-run` and `--replaces`, an Ollama that really moves in the update, a message read back after it, and `vm.sh run --reuse` after the network was made again (it stops with its message).

### 2. The link between VMs

- [x] The address given by the administrator is tested without DNS (`--host`), and the `engine_address_unknown` warning points to it.
- [x] The copy of the link file is removed at the end of the link script (a new behaviour of #17, to specify and test), with an option to keep it; the modes and the removal by `uninstall` are tested.
- [x] The behaviour of `add-endpoint` without `--model` is documented.
- [x] The specification of #17 is updated: its questions on how the file travels and on the size of the user-data are closed as out of scope (the administrator moves the file; the platforms are not rc4).

### 3. First install, made easy

- [x] One page of the README for the several-VM case ([docs/several-vms.md](several-vms.md)), in the order the administrator does it: `config new`, `script`, the install scripts, the link scripts. Today the README shows the one-machine path and one sentence on a fleet.
- [x] The `next_steps` printed by `script` are objects naming the scripts and the link file, are copy-pastable, and only name what exists. `guide.txt` follows the implementation, with `tests/unit/cli_ai.bats`.
- [x] A script that fails says what to do (which log, how to run it again): the scripts are idempotent, so the answer is to run again once the cause is fixed.

### 4. Update and maintenance by hand

- [x] A page `docs/maintenance.md`, task by task, each with the command and the state it leaves: see what runs, add and remove a model, change the options of a component, rotate the API key, link and unlink a chat interface, close the registration of LibreChat, update to a newer package, remove the stack of a VM, wipe the data.
- [x] **Replacing the engine VM**: the commands that make the change exist (`show-certificate`, `rotate-key`, `export-link --refresh`, `relink`: [spec: maintenance commands](spec-maintenance-commands.md), accepted, implemented and unit-tested with fake components), and the sequence is documented in [maintenance](maintenance.md#replace-the-engine-vm): the install script of the VM it replaces on the new VM, its link file copied to each web VM, `relink` there, the old VM deleted. The step `replace` of `multi-vm.sh` was run on VMs on 2026-12-11. `relink --dry-run`, `relink --as` and the `--replaces` and `--dry-run` of `add-endpoint` were run on a VM on 2026-12-18 (step 7b of `multi-vm.sh`). The reset of the options of an install again is [decided](decision-reinstall-options.md) (option C).
- [x] **Update** is specified ([spec: update](spec-update.md), approved), implemented and unit-tested with fake components: install the new package, run the scripts or `apply` again (`--upgrade` moves the components); models, accounts and data are kept. The `update` step of `multi-vm.sh` and `lifecycle.sh` was run on VMs on 2026-12-11 ([exit criterion 3](#exit-criteria)); run again on 2026-12-18 with Ollama really moving (0.35.1 to 0.40.24) and a message written before the update read back after it.
- [x] Each task of the page is tested (a bats test with fake components, or a step of an integration scenario) and has been run on a VM. A command that is documented and not tested is removed from the page. **Decided 2026-12-19:** `apply` typed by hand, `run-phase link --prune` and the deletion of a Let's Encrypt certificate by `--purge` have a bats test (the last one none) and no run on a VM; they stay as limits, stated on [the page](maintenance.md#where-each-task-is-covered).

### 5. Keep the documents true

- [x] The [status page](status.md) (status paragraph and roadmap) and the table of [supported distributions](supported-distributions.md) say exactly what was run and what was not, after the runs above (brought up to date on 2026-12-19).
- [x] [TODO](../TODO/README.md) is updated in the same changes ([AGENTS.md](../AGENTS.md)): the lines on the several-VM scenario and on the follow-up scripts are removed once run, and what stays is stated as a limit.

## Exit criteria

rc4 is tagged when all of these hold:

1. #17 and #22 are merged, `shellcheck` and `bats --recursive tests/unit` pass in CI on `main`.
2. `multi-vm.sh` (one engine VM, one web VM, a conversation through LibreChat included) and `lifecycle.sh` pass on the package built by the release workflow, twice in a row, from a clean state.
3. The update of a package on a running stack keeps the models, the accounts and the data, and was run on a VM.
4. Every command of `docs/maintenance.md` has been run on a VM, and the page says so, except three that stay as limits (`apply` typed by hand, `run-phase link --prune`, the deletion of a Let's Encrypt certificate by `--purge`).
5. The README leads from nothing to a running several-VM stack without leaving the page and the pages it links to.
6. `CLI_VERSION` is `0.1.0-rc4`, the version in the README and in `docs/spec-capabilities.md` follows, and no entry of [TODO](../TODO/README.md) concerns the in-scope path.

**Final runs on 2026-12-19** (`CLI_VERSION` `0.1.0-rc4`, `.deb` built from the tree of the pull request #120 with `ECSAI_VM_PACKAGE_FORMAT=deb`, libvirt VMs, Ubuntu 24.04, CPU only, `main` at #119): `lifecycle.sh` twice in a row, **131 passed, 0 failed** each, then `multi-vm.sh` twice, **211 passed, 0 failed** each. The scenarios were then extended with the commands of [maintenance](maintenance.md) that no step had run on a VM (`lifecycle.sh` steps 5d, 6 and 8, `multi-vm.sh` step 7c), and run again: `lifecycle.sh` twice in a row, **173 passed, 0 failed** each (13:47-14:11 and 14:11-14:32), `multi-vm.sh` three times, **225 passed, 1 failed** (a check of the endpoint added by hand, see [TODO](../TODO/vm-intermittent-failures.md)), then **226 passed, 0 failed** twice in a row (15:02-15:30 and 15:30-16:09). A control run of the new steps before that had one failed check of the new `lifecycle.sh` step (a test that was wrong, fixed) and one in `multi-vm.sh` step 7 (the health of the new engine VM right after its install, not reproduced). This closes the run part of [exit criterion 2](#exit-criteria).

**Where the criteria stood on 2026-12-18** (the runs below are on the `.deb` built as the release workflow builds it, `CLI_VERSION` `0.1.0-rc3`, libvirt VMs, Ubuntu 24.04, CPU only):

- Criterion 2: `lifecycle.sh` ran twice in a row from a clean VM, **131 passed, 0 failed** each (11:17-11:44 and 11:47-12:13). `multi-vm.sh` (one engine VM, one web VM) ran four times with its new steps: one run failed in its link step (the link script did not recreate the api container, seen once), then **211 passed, 0 failed**, then a run with 9 failed checks (LibreChat did not answer within 300 s after the api container of a 3 GB web VM was recreated by `relink`, and the checks after it followed), then **211 passed, 0 failed twice in a row** (14:19-15:05 and 15:08-15:48). Both intermittent failures are in [TODO](../TODO/vm-intermittent-failures.md) as limits, not explained.
- Criterion 3: the update moved Ollama from 0.35.1 to 0.40.24 with `--upgrade`, kept the models, the accounts and the secrets, and a message written before it was read back after it, on both scenarios.
- Criterion 4: the commands of [maintenance](maintenance.md) are covered by the same scenarios; that page is audited in [#90](https://github.com/Dimsi-BS/easy-cs-ai/pull/90), which holds the table of what ran, brought up to date on 2026-12-19 after the scenarios were extended. **Not run on a VM, stated on the page:** `apply` typed by hand (the install scripts run it), `run-phase link --prune`, and the deletion of a Let's Encrypt certificate by `--purge`.
- Defects found and fixed on the way: `apt-get` failing on the dpkg lock held by `unattended-upgrades` on a new image (exit 5 at the install of Docker); the engine left stopped when the download of a new Ollama failed.

Anything found while running these is fixed, or recorded in the README as a known limit. It is never left as a surprise.

## After rc4

In this order, each decided with its own specification: the integrations that create VMs (`deliver`, `kvm`, then `cloudstack` through its API, with the platforms and the size of the user-data), vLLM on a GPU, Debian, then the command that finishes the link between VMs. The publication of the status document and the CloudStack page, much later, come after the integration through the API has run on a real CloudStack. `0.1.0` follows the first candidate that needs no change after its runs.
