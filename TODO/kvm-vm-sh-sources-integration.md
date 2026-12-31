# `vm.sh` sources `integration-kvm.sh`

`easy-cs-ai integration kvm` ([spec: KVM](../docs/spec-kvm.md)) is written and unit-tested, run on a real hypervisor by `tests/integration/kvm.sh`.

**`vm.sh` sources `integration-kvm.sh`** and calls `kvm_create` ([decision 4](../docs/spec-kvm.md#decisions)), in a step after the first one; `vm.sh` keeps its network and its `ECSAI_VM_*` variables.
