# Open questions of the follow-up scripts

Scripts for what follows the installation ([spec: several VMs](../docs/spec-multi-vm.md#follow-up-scripts), [decision](../docs/decision-vm-generator.md)): unit-tested, and run by `tests/integration/multi-vm.sh` on three VMs (2026-12-04) and on two (2026-12-11).

**Open questions** to settle with the first real use: which address the URL uses after the install (the re-run that renews the certificate, an address that changes), the stale link file ([spec: several VMs](../docs/spec-multi-vm.md#open-questions)). How the file travels and the size of the user-data are closed as out of scope of rc4.
