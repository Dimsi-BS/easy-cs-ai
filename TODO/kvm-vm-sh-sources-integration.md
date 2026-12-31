# `vm.sh` sources `integration-kvm.sh`

KVM integration: specification only, nothing written ([spec: KVM](../docs/spec-kvm.md)).

**`vm.sh` sources `integration-kvm.sh`** and calls `kvm_create` ([decision 4](../docs/spec-kvm.md#decisions)), in a step after the first one; `vm.sh` keeps its network and its `ECSAI_VM_*` variables.
