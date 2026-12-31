# KVM: to verify when `default` is created

**KVM: to verify when `default` is created** ([decision 1](../docs/spec-kvm.md#decisions)): that a user of the group `libvirt` can define, start and autostart a network on `qemu:///system`, and what the command does when `192.168.122.0/24` is already used on the hypervisor (exit 4 naming the clash is the likely answer).
