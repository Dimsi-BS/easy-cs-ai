# `.deb` and `.rpm` release workflow

**`.deb` and `.rpm` release workflow**: the steps of `release.yml` were run by hand on 2026-12-18 (shellcheck, `package/build.sh`, `package/build-native.sh` with `nfpm` 2.47.0, `tests/packaging/packages.sh`: 33 passed), and the `.deb` was installed on clean Ubuntu 24.04 VMs by `lifecycle.sh` and `multi-vm.sh`; not run: the release workflow itself with `package/get-nfpm.sh` (it replaced `setup-go` and `go install`) and `gh release create` on a tag, the `.rpm` on a VM ([decision: packaging](../docs/decision-packaging.md), `.github/workflows/release.yml`).
