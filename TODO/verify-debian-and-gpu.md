# Debian and a GPU

**Debian and a GPU**: the integration runs were on Ubuntu 24.04, CPU only; `vllm-gpu.sh` is the GPU scenario, written, not run. **Debian is out of rc4** (decided 2026-12-12, [details](../docs/supported-distributions.md#debian-12-and-13-out-of-rc4)): `debian.sh` has not run to its end. Still to do: decide the `llmfit` version or the Debian 12 support (the C library finding is reported, not yet checked on the host), then run `debian.sh` on 12 and on 13.
