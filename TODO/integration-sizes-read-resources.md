# The sizes of the integrations read `resources`

Sizes in the configuration and the generation of the integrations, specified on 2026-12-18 ([`resources`](../docs/spec-config.md#resources), [the generation](../docs/spec-integration-commands.md#the-generation)); `plan` and `apply` find their generation from the marks (done). It replaces the option `--size-from-plan` of `kvm`.

**The sizes of the integrations read `resources`**: the library gives the `create` hook an entry that holds the `resources` of the VM (`vcpus`, `memory_mb`, `disk_gb`, `gpu_memory_gb`), with the `vm_defaults` of the target under them and the entry of the VM over them (`vm_script/lib/integration.sh`, `_int_entry`; unit-tested; the library reads `vm_defaults`). Done in `kvm`. What is left is the warning of `cloudstack` (an offering smaller than `resources`, through `_int_vm_resources`); the library has no comparison with the `plan` of model fit to replace.
