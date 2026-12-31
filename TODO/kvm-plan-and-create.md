# `kvm plan` and `kvm apply --create-only`

KVM integration: specification only, nothing written ([spec: KVM](../docs/spec-kvm.md)).

**`kvm plan` and `kvm apply --create-only`** (`vm_script/lib/integration-kvm.sh`, on the common library): checks of the hypervisor, image, disk, seed, `virt-install`, marks; unit tests with fake `virsh`, `virt-install`, `qemu-img`, `xorriso`.
