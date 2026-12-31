# `kvm` and `cloudstack` read `vm_defaults`

Connecting the shared library of the integrations (`vm_script/lib/integration.sh`, [spec](../docs/spec-integration-commands.md)): written and unit-tested against a fake integration and a fake `easy-cs-ai deliver`/`script` (`tests/unit/integration.bats`); `kvm` and `cloudstack` build on it. Checked against the real `script` and `deliver --dry-run` (no VM), not against real phases. The command `easy-cs-ai integration` calls `integration_main` (the dispatcher is done, no real integration is shipped yet).

**`kvm` and `cloudstack`, when written, read `vm_defaults` from the start**: the examples and the field lists of [spec: KVM](../docs/spec-kvm.md#the-target-file) and [spec: CloudStack API](../docs/spec-cloudstack-api.md) already say `vm_defaults`; nothing to rename in them, only not to write `defaults` in their code, tests and sample targets.
