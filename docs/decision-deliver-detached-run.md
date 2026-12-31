# Decision: a script run by `deliver` survives a lost connection

[← Back to docs](README.md)

**Status:** accepted (developer, 2026-12-18: option C and the five other answers, [below](#questions-for-the-developer)), **implemented 2026-12-18** (`vm_script/lib/deliver.sh`, unit-tested with a fake `ssh`/`systemd-run`/`systemctl`, its success path [run on VMs](spec-deliver.md#first-run-on-vms-2026-12-30) on 2026-12-30, which added `-p User=root` ([point 4](#to-verify-on-a-real-vm)): [as implemented](spec-deliver.md#the-detached-run-as-implemented), with what the decision left open). It was specified before the first real run, because the choice changes what has to be checked in it; the points below are still to verify on a real VM.

## Problem

`deliver` runs each script as one foreground command of an SSH session (`vm_script/lib/deliver.sh`, `deliver_remote_run`): `ssh <vm> "cd <dir> && sudo bash <script>" | tee <log>`. When the connection breaks (laptop asleep, VPN reset, Wi-Fi, the administrator's `Ctrl-C` or closed terminal, a NAT that forgets an idle flow), `sshd` hangs the session up and the script is killed in the middle of an install, which downloads models and pulls images and lasts tens of minutes. What follows today:

- `ssh` returns **255**, which `deliver` reports as `failed script` with `exit_code` 255 (it cannot tell a dead connection from a script that exited 255), exit 1 of the command.
- What the script was running may **outlive it** (an `apt-get`, a `docker pull`, a model download are children that may not die with the shell). The next run then meets the dpkg lock or, for the same component, the **component lock** of the [contract](spec-script-contract.md#locking) (exit 4, `another action is running`), which `deliver` reports as a failed script although an install is in fact going on.
- The scripts converge when re-run, so nothing is lost but time (a download restarted, a partial state completed from the pending manifest). The cost is real on a slow link, and the diagnosis is confusing.

A direct consequence for the choice: **whatever is done, `deliver` must be able to find again a run it did not finish watching**, otherwise a second `deliver` starts a second run beside the first.

## Options

All the options keep the rest as it is: `scp` of the script, `sudo` as root, the same script, the same exit codes of the [contract](spec-script-contract.md#exit-codes), the log of the VM appended to `<generation>/logs/<phase>-<vm>.log`.

### A. Do nothing

The script stays in the foreground. A lost connection is a failed phase to run again; the diagnosis is improved at most (a 255 is reported as `unreachable`, with the hint that something may still run on the VM).

- Exit code: 255 (`ssh`) mapped to `failed unreachable`, exit 4 instead of 1.
- Logs, resume: as today. A re-run may hit the component lock of the orphan (exit 4 of the script).
- Rights, distributions: nothing to add.
- No code beyond the mapping. Everything the problem describes stays.

### B. `systemd-run --wait --pipe --collect` (what the spec says)

```text
sudo systemd-run --wait --pipe --collect --quiet --unit=easy-cs-ai-phase1 -- bash <dir>/<script>
```

One SSH command as today; the install runs in a **transient service** (its own cgroup, not tied to the SSH session), so `sshd` hanging up does not kill it. `--wait` makes `systemd-run` wait for the end and give back the result; `--pipe` connects the standard streams to the SSH session, so the output streams as it does now; `--collect` unloads the unit even if it failed (a re-run with the same unit name is possible).

- **Exit code.** `systemd-run --wait` prints the result (`Finished with result: exit-code`, `Main processes terminated with: code=exited/status=N`) and, from systemd 235, **ends with the exit status of the service** (to verify on a VM, [point 1](#to-verify-on-a-real-vm)). `deliver` would take it as it takes the script's today.
- **Logs.** With `--pipe` the service's output is the pipe to the client: when the client is gone, **a write fails with `EPIPE`** (`systemd` services ignore `SIGPIPE`), and a script under `set -e` that logs with `printf … >&2` **may stop on its first log line after the disconnection**. This would turn the benefit into a trap that is hard to see (the unit "dies a few seconds after the connection"). To verify first ([point 2](#to-verify-on-a-real-vm)); not to be assumed either way. The output of the part that nobody read is, besides, **lost** (it is not in the journal either, with `--pipe`).
- **Resume.** None by itself: after a loss the client is gone and nothing says how to re-attach. With `--collect` the exit status of a unit that ended while nobody watched is **gone**. A second `deliver` starts a second unit (a different name) or fails on the name (`Unit … already exists`); neither re-attaches. The spec says "the command re-attaches": B alone does not.
- Without `--collect` the failed units stay loaded (`systemctl reset-failed` needed) and the success ones disappear: not better.
- Without `--pipe` (just `--wait`): the output goes to the journal and the client sees nothing but the final result, which loses the streaming that `deliver` shows and logs.

### C. `systemd-run` detached, a fixed name, a log and a result on the VM, `deliver` follows and re-attaches (**recommended**)

The run is **started and followed separately**, which is what makes it survive and be found again:

```text
1. start   sudo systemd-run --unit=easy-cs-ai-phase1 --remain-after-exit \
              -p StandardInput=null -p StandardOutput=append:<dir>/run.log -p StandardError=inherit \
              -- bash -c 'bash <script> …; echo $? >"<dir>/rc"'          (returns at once)
2. follow  ssh <vm> "sudo tail -n +<offset> -F --pid=<pid of the unit> <dir>/run.log"   (streams; re-run from the saved offset when the connection drops)
3. result  ssh <vm> "cat <dir>/rc"  (and  systemctl show -p Result,ExecMainStatus easy-cs-ai-phase1 )
4. clean   remove the unit and <dir> once the result is read
```

The connection holds **nothing but the reading**: if it drops, `deliver` reconnects (the same wait and `--timeout-s` as at the start, [what it does](spec-deliver.md#what-it-does)) and goes on from the byte it had reached; if it cannot, the phase is `failed unreachable` and the install **goes on on the VM**.

- **Names.** One unit and one folder per phase and VM, **fixed** (`easy-cs-ai-phase<N>` and `/tmp/easy-cs-ai-deliver/phase<N>`, 0700 root, instead of the `mktemp` of today): that is what lets a later `deliver` find the run. The folder holds the script, its copied files (the link files of phase 2, 0600), `run.log`, `rc` and the sha-256 of the script.
- **Exit code.** The script's own, read from `rc` (written by the wrapper, which also covers a script killed: `128+n`), with `ExecMainStatus` as the second source and `Result` (`oom-kill`, `timeout`, `signal`) in the message. Mapping to `deliver`'s codes unchanged: 0 done; the script's code `failed script` (exit 1 of the command). **New**: a connection that cannot be re-established is `failed unreachable` (exit 4), no longer a 255 taken for the script's code.
- **Logs.** The log on the VM (`run.log`, 0600, root) is the **complete** output whoever watched. `deliver` appends it to the local log as it does now, with a header line when it re-attaches (`=== …: phase 1 on web, re-attached, output replayed from the start ===`). Nothing in the output is a secret (the scripts hold none, phase 2 prints no key), the same rule as now. The journal also receives the stderr (`StandardError=inherit` follows `StandardOutput`; to verify what the journal keeps).
- **Resume (`blocked`/`failed`).** A new `deliver` of a phase looks first at `easy-cs-ai-phase<N>` on the VM:
  - **active**: it **re-attaches** (header line, replay, follow). No second run, so no lock conflict. The phase is `done`/`failed` as the run ends.
  - **ended, with a result nobody read** (the connection was lost, then the unit finished): if the stored sha-256 is the one of the script about to be delivered, the result is **reported as the result of this phase** (`done`, or `failed` with the log) and consumed; otherwise (another generation) the old record is discarded and the script runs. A record is consumed when read, so a stale result of yesterday is never reported twice.
  - **none**: it starts.
  - A phase 2 stays `blocked` as today when its phase 1 did not end `done` in the run; a phase 1 that is **still running** because the connection was lost is `failed unreachable` here, and phase 2 of the VMs that wait for it is `blocked` (`waits_for: the phase 1 of <vm>, which is still running there`). The administrator runs `deliver` again, which re-attaches and then goes on to phase 2. No new state in the `--json`; the integrations (marks) keep treating anything but `done` as not done.
- **Ctrl-C of `deliver`.** Today it takes the remote script down with the connection. With C it **detaches**: the run goes on, the message says how to re-attach (run `deliver` again) and how to stop it (`ssh <vm> sudo systemctl stop easy-cs-ai-phase<N>`). This is a change of what an interruption means ([question 2](#questions-for-the-developer)).
- **Reboot of the VM** (a script that reboots, a crash, a host restart): the transient unit does not survive; `rc` is missing and the unit is gone: the phase is `failed script` (message: the run was interrupted on the VM), to run again, as today.
- More code than B (start, follow with an offset, reconnection, record on the VM), but each piece is a few ssh commands and testable with the fake `ssh` of `deliver.bats`, which already runs a script in a sandbox; the fake needs stubs for `systemd-run`, `systemctl` and `tail`.

### D. `nohup` / `setsid` and a state file

The same as C without `systemd-run`: `setsid nohup bash -c '…; echo $? >rc' >run.log 2>&1 &`, followed and re-attached the same way. It works where `systemd-run` is missing, but the scripts **already require systemd as init** ([distributions](supported-distributions.md): preflight, exit 3 otherwise), so the benefit is nil on every supported VM, and it loses what C has: a cgroup (`systemctl stop` stops the whole tree, an orphan `apt` or `docker` is not left behind), a unit status and the immunity to an `sshd` or `needrestart` restart. Rejected, except as the fallback of [question 3](#questions-for-the-developer) if the developer wants one.

### E. `tmux` / `screen`

Not installed on the minimal images the fleets use (installing it is a **side effect on a VM** that the delivery says it does not have: [what it does](spec-deliver.md#what-it-does) "and nothing more"); the output has to be recovered by screen capture, the exit code by a file as in D, and a session per phase to name and find again. D without its simplicity. Rejected.

### Comparison

| | A nothing | B `--wait --pipe --collect` | **C detached + follow** | D `nohup` + file | E `tmux` |
| --- | --- | --- | --- | --- | --- |
| The install survives a lost connection | no | yes, if a write to the lost pipe does not stop it (to verify) | **yes** | yes | yes |
| Output unread during the loss | lost | lost | **kept** (`run.log`) | kept | by capture |
| Re-attach by a second `deliver` | no | no | **yes** | yes | possible |
| Exit code of the script | `ssh`'s (255 ambiguous) | `systemd-run`'s (to verify) | **`rc`, then `ExecMainStatus`** | `rc` | `rc` |
| Stops cleanly the whole install | no | `systemctl stop` | **`systemctl stop`** | `kill` of a group | `kill-session` |
| Installed on the VMs | yes | systemd | **systemd** | yes | no |
| Code to write | the mapping | little | **moderate** | moderate | high |

## Recommendation

**Option C**, and **no fallback to a foreground run when `systemd-run` is missing is wanted unless the developer asks for one** (question 3): the scripts need systemd anyway. B is the cheap middle that **does not hold its promise** (no re-attach, output lost, a possible stop on `EPIPE`); A is acceptable only if the lost connection is judged rare, which the long installs make doubtful.

Why C and not B: the problem is not only that the install dies, it is also that **a second `deliver` must find the first run** (the component lock turns a harmless reconnection into a "failed script"); that needs a fixed name and a record on the VM, which B has not.

## Distributions and rights

- **Distributions.** `systemd-run`, `--wait` (systemd 232), `--pipe` (235), `--collect` (236), `StandardOutput=append:` (240) and `--remain-after-exit` are all present in the [supported ones](supported-distributions.md): Ubuntu 24.04 (systemd 255), Debian 12 (252), Debian 13 (257). Also in the "other releases" listed there (Ubuntu 22.04: 249, Debian 11: 247). C needs the systemd of the system, not of the user: a VM without systemd as init (a container, WSL without systemd) is refused by the scripts (exit 3), and `deliver` would detect it before (`[ -d /run/systemd/system ] && command -v systemd-run`) and fall back or stop according to question 3. Other distributions (the `.rpm`, the tarball) are not a design target.
- **Rights.** `systemd-run` and `systemctl` in the **system** manager need root: they are run through `sudo` like the script (`sudo` with no password, [to verify on a real run](spec-deliver.md#to-verify-on-a-real-run) point 1, already required). **No `--user`**: the user manager stops at logout (no lingering), which is the opposite of the goal. If an administrator restricts `sudoers` to some commands, it must allow `systemd-run`, `systemctl` (the unit), `tail`, `cat`, `rm` on the folder, besides `bash`; this is documented, not detected. No polkit rule, no new package, no change to the VM beyond a unit and a folder removed at the end.
- **The environment of the script changes**: a unit has a minimal environment (no `SUDO_*`, a short `PATH`, no terminal, `HOME` to check, no stdin). A foreground `sudo bash` under SSH has none of a terminal either; the difference to check is [point 4](#to-verify-on-a-real-vm). `-p User=root` makes `HOME`, `USER` and `LOGNAME` set.

## To verify on a real VM

Without any of these, C is a design, not a fact. In this order; no VM is started for this decision, and the points are added to those of [that section](spec-deliver.md#to-verify-on-a-real-run).

1. **Exit status.** Each `exit N` of a script (0, 1, 3, 4, 5, 6), a `kill -9` of the script, an OOM kill: what `rc`, `ExecMainStatus`, `Result` and (for B) `systemd-run --wait` give. That `rc` and `ExecMainStatus` agree. **Answer (developer, 2026-12-18): option C.**
2. **A broken connection mid-run.** Drop the SSH connection **in each way** (kill the `ssh` client; drop the packets so that only `ClientAliveInterval`/`ServerAliveInterval` notice; close the terminal) during a download and during an `apt-get`: the unit goes on; no orphan holds a lock; for B, whether a write to the closed pipe stops the script (`EPIPE` under `set -e`). **Answer (developer, 2026-12-18): detach: `Ctrl-C` leaves the install running, the message says how to re-attach (run `deliver` again) and how to stop it.**
3. **Re-attach.** A second `deliver` while the unit runs follows it, starts no second one and meets no component lock; a second one after it ended reports its result and consumes it; after a different script it discards it; after a reboot of the VM it reports the interrupted run. **Answer (developer, 2026-12-18): stop before copying, exit 4 naming the cause.**
4. **The environment of the unit**: `PATH`, `HOME`, locale, `DEBIAN_FRONTEND`, `needrestart`, no terminal, `docker` and the NVIDIA tools reached, versus the foreground `sudo bash`. The same full install (the default stack, CPU only, [the one that runs on Ubuntu 24.04](supported-distributions.md)) with both, and the same final state. **Answer (developer, 2026-12-18): report the result and consume it when the script is the same.**
5. **`tail -F --pid` and the offset**: no line lost or doubled on a reconnection; a huge output; the end of the stream when the unit ends (and not before the last line is read). **Answer (developer, 2026-12-18): `/tmp/easy-cs-ai-deliver/phase<N>`.**
6. **Debian 12 and 13**: the same, since neither has been run ([distributions](supported-distributions.md)). **Answer (developer, 2026-12-18): none, a single mode.**
7. **The journal**: what it keeps of the output (the persistence is [open](spec-script-contract.md#open-questions) on some images); `run.log` is the reference, the journal an extra.

## Questions for the developer

1. **Option C (detached unit, fixed name, log and `rc` on the VM, follow and re-attach), or B, or A?** Recommended: C. (If B: re-attach and the loss of the unread output are given up, and point 2 above decides whether it works at all.) **Answer (developer, 2026-12-18): option C.**
2. **`Ctrl-C` of `deliver`**: detach and leave the install running (recommended, with the message on how to re-attach or stop), or stop the unit as a foreground run does today? **Answer (developer, 2026-12-18): detach: `Ctrl-C` leaves the install running, the message says how to re-attach (run `deliver` again) and how to stop it.**
3. **A VM with no `systemd-run` or no systemd as init**: stop before copying (exit 4 naming the cause, recommended since the scripts refuse such a VM anyway, exit 3), or run in the foreground with a warning (what the spec says now)? **Answer (developer, 2026-12-18): stop before copying, exit 4 naming the cause.**
4. **An unread result found on the VM** (the unit ended while nobody watched): report it and consume it when the script is the same (recommended: the administrator does not wait for a repeated install), or always discard and run again (simpler, converges, but a finished install is redone)? **Answer (developer, 2026-12-18): report the result and consume it when the script is the same.**
5. **The fixed folder**: `/tmp/easy-cs-ai-deliver/phase<N>` (as today, cleaned at reboot) is proposed; the alternative `/var/tmp` survives a reboot, which is not wanted here since the unit does not. **Answer (developer, 2026-12-18): `/tmp/easy-cs-ai-deliver/phase<N>`.**
6. **A `--no-detach` option** to keep the foreground run for debugging (a script one wants to see die with the connection), or none (fewer modes to test)? Recommended: none. **Answer (developer, 2026-12-18): none, a single mode.**

The spec of [deliver](spec-deliver.md) holds these answers (the rules of the connection, the result, the tests, the points to verify) and the [TODO entry](../TODO/deliver-first-run-gaps.md) says what is left to write. The implementation is in the same file as the spec; the choices it had to make where this document is silent are listed in [as implemented](spec-deliver.md#the-detached-run-as-implemented).
