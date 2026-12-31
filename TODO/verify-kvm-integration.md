# What the run of `integration kvm` did not cover

`tests/integration/kvm.sh` passed on a real hypervisor (WSL2, Ubuntu 24.04, 2026-12-31, [result](../docs/spec-kvm.md#run-of-2026-12-31-on-wsl2)). **Not run**: the download of the image by `apply` (it was cached); a reboot of the hypervisor (autostart, [the order of the VMs](../docs/spec-kvm.md#open-questions)); Debian; a hypervisor that is not WSL2; a restart of a stopped VM by `apply`. The creation of the network `default` has [its own entry](kvm-verify-default-network.md).
