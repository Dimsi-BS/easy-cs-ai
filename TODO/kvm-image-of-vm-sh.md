# The image of `vm.sh`

`tests/integration/vm.sh` keeps its own download and sum check of the cloud image (no signature; Debian publishes SHA-512). `kvm` uses the library [`vm_script/lib/image.sh`](../docs/spec-kvm.md#the-image), which checks the signature of the list of sums; moving `vm.sh` onto it is open. The real `gpgv` against the real `SHA256SUMS` was checked by hand on 2026-12-18, not by a test.
