# Phases of `deliver` for real, through the library

Connecting the shared library of the integrations (`vm_script/lib/integration.sh`, [spec](../docs/spec-integration-commands.md)): written and unit-tested against a fake integration and a fake `easy-cs-ai deliver`/`script` (`tests/unit/integration.bats`); `kvm` and `cloudstack` build on it. Checked against the real `script` and `deliver --dry-run` (no VM), not against real phases. The command `easy-cs-ai integration` calls `integration_main` (the dispatcher is done; `kvm` is shipped).

**Phases of `deliver` for real, through the library**: `done` was read by the library on real VMs (`integration kvm`, 2026-12-31, [result](../docs/spec-kvm.md#run-of-2026-12-31-on-wsl2)); **`failed` and `blocked`** (with their `exit_code`, `message`, `waits_for`) were [seen on VMs](../docs/spec-deliver.md#first-run-on-vms-2026-12-30) by `deliver` alone, never read by the library.
