# Release candidate 4 (0.1.0-rc4)

[← Back to docs](README.md)

**Status:** proposed. rc4 is the first version meant to be **stabilized**: no new feature, only what is needed to set up a local AI spread over several VMs, installed the first time with scripts and maintained afterwards with manual commands.

**Base.** rc4 is cut from `main` **after** the two open pull requests are merged: [#17](https://github.com/Dimsi-BS/easy-cs-ai/pull/17) (a folder per generation, with an install script per VM and a link script for the VMs that show a model of another VM; `proxy nginx export-link`, `run-phase`) and [#22](https://github.com/Dimsi-BS/easy-cs-ai/pull/22) (the generator of the status document of a VM). Merge #17 first: #22 says that the publication work that follows it edits the files #17 changes. From then on, `main` takes no feature until the tag.

## Goal

An administrator can:

1. **Install the first time with scripts only**: describe the VMs (`config new`, `config edit`), generate the folder of scripts (`script`), run the install script of each VM as root on a fresh VM, then the link script of each web VM with the link file of its engine VM. No `easy-cs-ai` command is typed by hand on a VM for this path ([spec: several VMs](spec-multi-vm.md#follow-up-scripts)).
2. **Maintain afterwards with commands**, by hand on each VM, with no script generated again: `status`, `add` and `remove` a model, change an option by installing again, link or unlink a chat interface (`add-endpoint`, `remove-endpoint`), `component … <action>`, `exec`, `uninstall` and `uninstall --purge`.
3. **Trust it**: every claim of the documentation about this path has been run on real VMs, and running a script twice changes nothing.

The reference topology is the one of `tests/integration/multi-vm.sh`: one engine VM (llmfit, nginx, Ollama, models) and two web VMs (nginx, LibreChat), Ubuntu 24.04, CPU only.

## In scope

| Area | What rc4 guarantees |
| ---- | ------------------- |
| First install | The install script of each VM installs its slice from a pinned package, is idempotent, and survives a reboot |
| Several VMs | One engine VM linked from one or more web VMs, with the `next_steps` of `script` and the `engine_address_unknown` warning |
| Link between VMs | The link file of the engine VM (`proxy nginx export-link`), the link script (`run-phase link`), the certificate of the engine VM, `chat-interface librechat add-endpoint` and `remove-endpoint` |
| Maintenance | The commands of goal 2, each documented and run |
| Documentation | One path from the README to a running several-VM stack, and one page of maintenance tasks |

## Out of scope

Kept for later, and stated as such in the README:

- vLLM (written, never run on a GPU) and a GPU in general; rc4 is CPU only, on Ubuntu 24.04.
- AnythingLLM: not started, and not necessarily relevant, so it is not a planned item of rc4 or of what follows.
- Debian 12 and 13 (scenario written, never run) and Let's Encrypt against the real service: they are stated as untested, not blocking.
- The Apache CloudStack integration ([spec](spec-cloudstack.md)) and the publication of the status document by the proxy (the timer, `/easy-cs-ai/status.json`, the monitoring key): #22 only brings the generator of the document.
- A command that finishes the link between VMs from one VM to the other (an [open question](spec-multi-vm.md#open-questions)), and any transfer of files between VMs: the administrator moves the link file.

## Work

### 1. Run what is only written

Written and unit-tested, never run on real VMs (see [TODO.md](../TODO.md)). Nothing else in rc4 is worth doing before this passes, and #17 says it has never run on VMs either.

- [ ] `tests/integration/multi-vm.sh` on three VMs, after #17: the install scripts of one generation, the link script with the link file, the second web VM, a second run changing nothing, then `uninstall --all --purge` leaving nothing. The new options of `vm.sh` (`--reuse`, `link`) are as untested as the scenario.
- [ ] `tests/integration/lifecycle.sh` again on the package that will be tagged, not on a checkout.
- [ ] The packages built by the release workflow for the tag, installed on a clean Ubuntu 24.04 (`tests/packaging/packages.sh` does it in containers; once on a VM too).
- [ ] A generated install script given as the user-data of a new VM (cloud-init), not only run by hand: it also settles the size of the user-data, an open question of #17.

### 2. Settle the open questions of the link

The first real run decides them, and the specs are updated with the answer ([spec: several VMs](spec-multi-vm.md#open-questions)):

- [ ] The link file holds the API key, so its mode and lifetime are settled and tested: `0600`, removed by `uninstall` and by `--remove-link-files`. **Transferring it from the engine VM to a web VM is not the job of easy-cs-ai**: the administrator does it with the means of their choice, and the documentation only says that the file is a secret to protect while it travels (the scenario uses the means of the test).
- [ ] Which address the URL uses when no DNS knows the engine VM (the `engine_address_unknown` warning), tested on the network of the scenario.
- [ ] The list of models fetched by an endpoint without `--model` (a network dependency at start), settled and documented.

### 3. First install, made easy

- [ ] One page of the README for the several-VM case, in the order the administrator does it: `config new`, `script`, the install scripts, the link scripts. Today the README shows the one-machine path and one sentence on a fleet.
- [ ] The `next_steps` printed by `script` are objects naming the scripts and the link file, are copy-pastable, and only name what exists. `guide.txt` follows the implementation, with `tests/unit/cli_ai.bats`.
- [ ] A script that fails says what to do (which log, how to run it again): the scripts are idempotent, so the answer is to run again once the cause is fixed.

### 4. Maintenance by hand

- [ ] A page `docs/maintenance.md`, task by task, each with the command and the state it leaves: see what runs, add and remove a model, change the options of a component, rotate the API key, link and unlink a chat interface, close the registration of LibreChat, update to a newer package, remove the stack of a VM, wipe the data.
- [ ] Each task of that page is tested (a bats test with fake components, or a step of an integration scenario) and has been run on a VM. A command that is documented and not tested is removed from the page.
- [ ] **Update** is specified and tested: install the new package and run the scripts or `apply` again; models and data are kept. Nothing says today what a package upgrade does to a running stack.
- [ ] **Replace the engine VM** (its address or its certificate changes, so the link of every web VM is redone) and **move a model** between engines: the procedure is written, manual, and run once.

### 5. Keep the documents true

- [ ] The README status paragraph, the table of distributions and the roadmap say exactly what was run and what was not, after the runs above.
- [ ] [TODO.md](../TODO.md) is updated in the same changes ([AGENTS.md](../AGENTS.md)): the lines on the several-VM scenario and on the follow-up scripts are removed once run, and what stays is stated as a limit.
- [ ] The several-VM scenario sends no conversation through LibreChat itself (only the call of its API container to the engine is checked): add it, or keep it under "What it does not cover".

## Exit criteria

rc4 is tagged when all of these hold:

1. #17 and #22 are merged, `shellcheck` and `bats --recursive tests/unit` pass in CI on `main`.
2. `multi-vm.sh` and `lifecycle.sh` pass on the package built by the release workflow, twice in a row, from a clean state.
3. The install script of every VM of the scenario runs from cloud-init user-data.
4. Every command of `docs/maintenance.md` has been run on a VM, and the page says so.
5. The README leads from nothing to a running several-VM stack without leaving the page and the pages it links to.
6. `CLI_VERSION` is `0.1.0-rc4`, the version in the README and in `docs/spec-capabilities.md` follows, and no line of [TODO.md](../TODO.md) concerns the in-scope path.

Anything found while running these is fixed, or recorded in the README as a known limit. It is never left as a surprise.

## After rc4

In this order, each decided with its own specification: the publication of the status document and the CloudStack page, vLLM on a GPU, Debian, then the command that finishes the link between VMs. `0.1.0` follows the first candidate that needs no change after its runs.
