# The scenario `tests/integration/kvm.sh`

`easy-cs-ai integration kvm` ([spec: KVM](../docs/spec-kvm.md)) is written and unit-tested, never run on a real hypervisor.

**The scenario `tests/integration/kvm.sh`** ([decision 9](../docs/spec-kvm.md#decisions)): `kvm apply` end to end on a small topology (creation, `deliver`, marks, `destroy`), by hand like the other scenarios; `multi-vm.sh` keeps creating its VMs through `vm.sh` and driving the phases one at a time.
