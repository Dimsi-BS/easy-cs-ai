# Supported distributions

[← Back to docs](README.md)

**Status:** describes `main` on 2026-12-11.

Targeting Ubuntu/Debian, primarily for provisioning fleets of VMs sized with just the necessary resources. Other Linux distributions (`.rpm`, or the tarball with `bash` and `curl`) may work but are not a design target yet. Scripts are written in bash, see [decision-scripting-language](decision-scripting-language.md).

| Distribution | Unit tests (bats, `EASY_CS_AI_ROOT` mode) | Run on a real VM |
| --- | --- | --- |
| Ubuntu 24.04 | yes | **yes**: the whole life of the default stack, CPU only |
| Debian 12 (bookworm) | yes: detection, Docker's `debian` repository and codename | **no**: scenario written ([tests/integration/debian.sh](../tests/integration/debian.sh)), never run |
| Debian 13 (trixie) | yes, as Debian 12 | **no**: same scenario, never run |
| Other releases (Ubuntu 22.04, Debian 11, testing/unstable) and derivatives (Mint, Raspberry Pi OS…) | detection only | no: the script logs a warning and goes on; Docker's repository needs a release codename, so testing and unstable are refused |

Required on any of them: systemd as init, `x86_64` or `aarch64`, root, internet. "Targeted" means the scripts have nothing specific to Ubuntu left (Docker's repository, the codename and the signing key follow `/etc/os-release`; packages have the same names), not that a Debian has been seen working. One difference to know about: Debian 12 ships `jq` 1.6 where Ubuntu 24.04 has 1.7; the scripts use no 1.7-only construct that was found by reading them, but they have not been run against 1.6. Other distributions (the `.rpm`, the tarball) are not supported by the install scripts. The vLLM script needs a Python that its wheel supports (3.9 to 3.12): Debian 13 ships 3.13, which it refuses (see [decision](decision-vllm-install.md#implementation-notes)).
