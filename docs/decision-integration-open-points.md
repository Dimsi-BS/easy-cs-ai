# Decision: three open points of the shared integration library

[← Back to docs](README.md)

**Status:** the three points **accepted** (developer, 2026-12-18) and written in the specs. **Implemented in the library** (`vm_script/lib/integration.sh`: the size comparison and the optional hook `_size`, the `warnings` objects, `--timeout-s`, the `next_steps` of `apply`) **and in `deliver`** (`--timeout-s`), unit-tested with the fake integration. **Left**: the hook `_size` of `kvm` and `cloudstack`, and `--job-timeout-s` / `job_timeout_s` of `cloudstack`, which are not written ([TODO](../TODO/integration-size-hooks-and-timeouts.md)).

## Context

The shared library of the integrations (`vm_script/lib/integration.sh`, [spec](spec-integration-commands.md)) is written and unit-tested against a fake integration. The [TODO](../TODO/README.md) left three points to decide before `kvm` and `cloudstack` are written on it: the warning when a VM is smaller than the recommended size, the `--timeout`, and what `apply` prints at its end. For each: the problem, the options, what each costs, and a recommendation.

## 1. The warning when a VM is smaller than its `resources`

**The problem.** [`plan`](spec-integration-commands.md#commands) must warn when a VM is smaller than the [`resources`](spec-config.md#resources) of the configuration (the recommended VM of [model fit](spec-model-fit.md)), and never block on a size. Today the library compares nothing: an optional hook `<int>_notes <target-file>` prints free lines under `Note:`. [spec: KVM](spec-kvm.md) and [spec: CloudStack API](spec-cloudstack-api.md#the-target-file) each say "warns", and the sizes come from two different places: for `kvm` the entry of the VM (`vms.<name>`, then `resources`, then `vm_defaults`, so the size **is** `resources` unless the target overrides it smaller); for `cloudstack` a **service offering** that the place describes (`listServiceOfferings`: vCPU, memory; the disk comes from `root_disk_gb` or the template, and a custom or GPU offering has no fixed figure).

| Option | What it does | Consequences |
| --- | --- | --- |
| **A. Keep `_notes`** | Each integration compares and writes its own text. | Nothing to build. The rule (which fields, strictly smaller or not, what an unknown size does) is written twice and will drift; the warning is a free line, so `--json` carries it only as text and a program cannot tell which VM and which field. |
| **B. The library compares** (recommended) | A new optional hook `<int>_size <vm> <entry-json>` prints the size the place will give the VM as JSON (`{ "vcpus", "memory_mb", "disk_gb" }`, a field left out when unknown). The library compares it with `_int_vm_resources` and produces the warnings, in the text of `plan` and as a `warnings` array of its `--json` (`{ vm, field, have, wanted }`). | One rule, one wording, tested once with the fake integration. `kvm` implements the hook trivially (its entry), `cloudstack` reads the offering it already resolves. `_notes` stays for what is not a size (the ports to open). |
| **C. Recompute the plan** | Call `provisioning llmfit plan` again for each VM and compare with that. | Rejected: `resources` already **is** the recommendation, written by the session; recomputing makes `plan` depend on `llmfit` and on the models being installed, and two figures can disagree. |

**Recommendation: B**, with these rules:

- A field is compared **only when `resources` gives it and the hook gives it**; a missing figure is not a warning but one line "size of `<vm>` not checked: `<field>` unknown" (a custom ACS offering, a disk taken from the template), so silence never means "checked".
- **Strictly smaller** warns, with no tolerance: model fit already rounds up and carries its margin.
- `gpu_memory_gb` is not compared (`kvm` refuses it, exit 2; for `cloudstack` the offering holds no GPU memory figure): one line says it is for the administrator to check.
- The warning is printed in `plan` and again before the confirmation of `apply`, changes no exit code, and never blocks.

**Accepted: B, with these rules** (developer, 2026-12-18). Specs updated: [spec: integration commands](spec-integration-commands.md#commands), [spec: CloudStack API](spec-cloudstack-api.md#the-target-file). Still to write with the implementation, in [spec: KVM](spec-kvm.md) and [spec: CloudStack API](spec-cloudstack-api.md) (the source of the size).

## 2. The `--timeout`

**The problem.** One value, `--timeout` (default 300) or `ssh.wait_s` of the target (decided, #102; `--timeout` wins), serves two waits of the library: the wait for the **address** of a new VM (`_int_wait_address`) and the `--timeout` it passes to `deliver`, whose meaning is the wait for **SSH** ([spec: deliver](spec-deliver.md#the-command)). The two follow each other for a new VM, so a VM can wait up to twice the value, and the message of neither says which wait ended. A third wait exists in `cloudstack`: [spec: CloudStack API](spec-cloudstack-api.md#commands) gives `--timeout <s>` (default 30 minutes) to **the ACS jobs**, the same name for another duration, on the same command.

| Option | What it does | Consequences |
| --- | --- | --- |
| **A. One value, said plainly** (recommended) | `--timeout` / `ssh.wait_s` is **the wait for each of the two steps** (the address, then SSH), documented as such: a new VM may wait up to twice. Each message names the wait that ended and the value. The ACS job timeout is **renamed** `--job-timeout` (target: `job_timeout_s`). | Smallest change, nothing for `deliver`. The user raises one number for a slow GPU boot. The worst case is twice the figure, written in the spec. |
| **B. One budget per VM** | The address wait is subtracted from the value and the rest goes to `deliver`. | The number means what it says (total). But `deliver` takes one `--timeout` for all the VMs of a phase run in parallel, so the library passes the smallest remainder or the largest, and either one is a surprise for another VM; more code to test for a small gain. |
| **C. Two values** | `--timeout` for SSH (as `deliver`), a second option and a second key (`address_wait_s`) for the address. | Each wait is tunable and honest. Two knobs for what the administrator sees as one ("how long until the VM is reachable"); the lease of a libvirt network was measured at about 60 s, so the address rarely needs its own value. |

**Recommendation: A**, and **the rename of the ACS job timeout in every case** (the clash exists whatever is chosen for the two other waits). C stays available later without breaking A: it only adds an option.

**Accepted: A, and the rename** (developer, 2026-12-18), with one addition: **the unit is in the name**. `--timeout` becomes `--timeout-s` everywhere (`deliver`, the integrations), the ACS job option is `--job-timeout-s` (target key `job_timeout_s`, next to `wait_s`), and messages and help say seconds. Specs updated: [spec: deliver](spec-deliver.md#the-command), [spec: integration commands](spec-integration-commands.md#the-target-file), [spec: CloudStack API](spec-cloudstack-api.md#commands), [CLI commands](cli-commands.md).

## 3. The next steps after an `apply`

**The problem.** [spec: several VMs](spec-multi-vm.md#next-steps) defines `next_steps` as objects (`run-install`, `allow-network`, `copy-link-file`, `run-link`). After an `apply`, most of them are **done by `deliver`** (phase 1 runs `run-install`; phase 2 carries the link file and runs the link script). `apply` prints only "Done" after a success, and after a failure only the command that resumes, so the administrator does not learn what is left: a phase 2 blocked or failed usually means the network between two VMs is not open (`allow-network`), which no script can do.

| Option | What it does | Consequences |
| --- | --- | --- |
| **A. Resume command only** (today) | Prints "same command resumes". | Nothing to build. A blocked phase 2 says *what* is blocked and its cause, but not what the administrator must open; the plan told it earlier, before the apply, and it may be far up the screen. |
| **B. The remaining steps, from the marks** (recommended) | After `apply`, print the steps of `next_steps` that are **not done**, then the resume command. A step is done when its mark says so (`run-install`: phase 1 of its VM; `run-link`: phase 2 of its VM; `copy-link-file`: phase 2 of its VM, which carries the file); `allow-network` is **kept while phase 2 of the chat-interface VM of its pair is not done**, dropped after it succeeded (it could only have succeeded with the port open). A fully successful `apply` prints none, as the spec already says. | The administrator is told the one thing a script cannot do, at the moment it matters, with the text and the VMs of the configuration (no invented command: the same objects as `script`). Needs the objects to be available on a resume: the library keeps the `next_steps` of `script --json` with the generation, or runs `config validate --json` (offline, no place read). |
| **C. B, and in `--json`** | B, plus the same objects as `next_steps` in the `apply` document. | A program (the CloudStack page) shows the same list. Adds one key to the document; costs nothing once B exists. |

**Recommendation: C** (B for a person, the same objects in `--json`). `plan` keeps listing what the administrator must do **before** (the ports, a network), as today.

**Accepted: C** (developer, 2026-12-18). Specs updated: [spec: integration commands](spec-integration-commands.md#commands) (step 5 of `apply`), [spec: several VMs](spec-multi-vm.md#next-steps).

## Questions for the developer

1. ~~Warning~~: **B accepted.**
2. ~~Timeout~~: **A accepted, options renamed with the unit** (`--timeout-s`, `--job-timeout-s`).
3. ~~Next steps~~: **C accepted** (the rule keeping `allow-network` included).
