# Supported distributions

[← Back to docs](README.md)

**Status:** describes `main` on 2026-12-19.

Targeting Ubuntu/Debian, primarily for provisioning fleets of VMs sized with just the necessary resources. Other Linux distributions (`.rpm`, or the tarball with `bash` and `curl`) may work but are not a design target yet. Scripts are written in bash, see [decision-scripting-language](decision-scripting-language.md).

| Distribution | Unit tests (bats, `EASY_CS_AI_ROOT` mode) | Run on a real VM |
| --- | --- | --- |
| Ubuntu 24.04 | yes | **yes**: the whole life of the default stack, CPU only. On 2026-12-19, with the `.deb` of the release workflow at `0.1.0-rc4`: `lifecycle.sh` twice (131 passed each) and `multi-vm.sh` twice (211 passed each), both in a row from a clean state. On 2026-12-18, with the `.deb` of the release workflow: `lifecycle.sh` (one VM) twice, 131 passed each time, and `multi-vm.sh` (an engine VM and a web VM), see [rc4](rc4.md#exit-criteria) |
| Debian 12 (bookworm) | yes: detection, Docker's `debian` repository and codename | **no**: scenario written ([tests/integration/debian.sh](../tests/integration/debian.sh)), started once, never completed (see [below](#debian-12-and-13-out-of-rc4)) |
| Debian 13 (trixie) | yes, as Debian 12 | **no**: same scenario, never run |
| Other releases (Ubuntu 22.04, Debian 11, testing/unstable) and derivatives (Mint, Raspberry Pi OS…) | detection only | no: the script logs a warning and goes on; Docker's repository needs a release codename, so testing and unstable are refused |

Required on any of them: systemd as init, `x86_64` or `aarch64`, root, internet. "Targeted" means the scripts have nothing specific to Ubuntu left (Docker's repository, the codename and the signing key follow `/etc/os-release`; packages have the same names), not that a Debian has been seen working. One difference to know about: Debian 12 ships `jq` 1.6 where Ubuntu 24.04 has 1.7; the scripts use no 1.7-only construct that was found by reading them, but they have not been run against 1.6. Other distributions (the `.rpm`, the tarball) are not supported by the install scripts. The vLLM script needs a Python that its wheel supports (3.9 to 3.12): Debian 13 ships 3.13, which it refuses (see [decision](decision-vllm-install.md#implementation-notes)).

## Debian 12 and 13: out of rc4

Decided on 2026-12-12: Debian is not part of rc4, and its tag does not wait for it. A first attempt of [`debian.sh`](../tests/integration/debian.sh) on a Debian 12 cloud image (2026-12-12) found:

- the VM got no network address from the cloud-init seed alone, and the default network card was an `e1000`: fixed in the test harness (a `network-config` and a virtio card, #82);
- `apt-get install jq` failed on the image, which has no package lists: the VM script now refreshes them first (#84);
- **reported, not checked on the host:** `llmfit` 1.1.16 would need `GLIBC_2.39` where Debian 12 has 2.36, so the install of `llmfit` would stop. The fix is either another pinned version of `llmfit` or Debian 12 leaving the list of targeted releases; it is not decided.

The scenario has not run to its end since these fixes, on Debian 12 or 13, so no claim of support is made.
