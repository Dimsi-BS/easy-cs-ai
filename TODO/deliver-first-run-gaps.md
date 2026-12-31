# `deliver`: what its first run on VMs did not cover

Delivery shared by the CloudStack and KVM integrations: `deliver` and `script --output-in` are written, the integrations are not ([spec: deliver](../docs/spec-deliver.md)).

**`easy-cs-ai deliver`: what its first run on VMs did not cover** (`multi-vm.sh`, 2026-12-30, [result](../docs/spec-deliver.md#first-run-on-vms-2026-12-30)): a connection cut on purpose and the re-attach, `Ctrl-C`, a reboot during a run, a script killed by a signal and the exit statuses other than 0 and 5 ([seven points](../docs/decision-deliver-detached-run.md#to-verify-on-a-real-vm)), Debian; the update and replace steps of the scenario still run the scripts through `vm.sh`. What the decision left open and the code settled cautiously stays ([list](../docs/spec-deliver.md#the-detached-run-as-implemented)). A lone VM with no name is refused (the hosts document designates VMs by name).
