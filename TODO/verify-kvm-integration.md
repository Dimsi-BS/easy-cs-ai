# Run `integration kvm` on a real hypervisor

`easy-cs-ai integration kvm plan|apply|status|destroy` ([spec: KVM](../docs/spec-kvm.md)) is written in `vm_script/lib/integration-kvm.sh` and unit-tested with a fake `virsh`, `virt-install`, `qemu-img` and `xorriso` (`tests/unit/integration_kvm.bats`). **None of it has run on a real hypervisor.**

To run there: `plan`, `apply` with its delivery, `status`, `destroy`, then `destroy --delete-disks`, and the [points to verify](../docs/spec-kvm.md#to-verify-on-a-real-hypervisor). The scenario that would do it is [`kvm.sh`](kvm-integration-scenario.md).
