# The scenario `tests/integration/kvm.sh`

KVM integration: specification only, nothing written ([spec: KVM](../docs/spec-kvm.md)).

**The scenario `tests/integration/kvm.sh`** ([decision 9](../docs/spec-kvm.md#decisions)): `kvm apply` end to end on a small topology (creation, `deliver`, marks, `destroy`), by hand like the other scenarios; `multi-vm.sh` keeps creating its VMs through `vm.sh` and driving the phases one at a time.
