# Tests directory

[← Back to project root](../README.md)

This directory contains the tests validating the install scripts, the package/CLI and the VM post-install scripts against fresh environments (VMs or containers).

See also: [.github/workflows](../.github/workflows/README.md), which runs these tests in CI.

## Unit tests

`bats --recursive tests/unit`, in `EASY_CS_AI_ROOT` mode (no root, no package, service or Docker change). Run by CI with `shellcheck`. `package.bats` covers `package/build.sh` and `package/build-native.sh` (the latter with a fake `nfpm`, so no download). `parity.bats` plays scenarios in the interactive session and checks them against the same decisions written as a configuration file (same configuration, plan and script), see [parity scenarios](unit/parity/README.md) and [docs/spec-journey](../docs/spec-journey.md#parity). `cli_ai.bats` covers the machine interface of the CLI (`catalog`, `host`, `config schema` / `validate`, `guide`, the `--json` result documents, see [docs/spec-capabilities](../docs/spec-capabilities.md) `config_format.bats` covers the format of version 2: the VMs, the models held by their engine, the links, the slices and what a model needs (docs/spec-config.md); `generator_vm.bats` the question of one VM or two, the pass per VM, one script per VM, the next steps and the warnings between the VMs (docs/spec-multi-vm.md); `vllm.bats` covers the vLLM script without a GPU (a fake `nvidia-smi` and `python3` through `EASY_CS_AI_NVIDIA_SMI` and `EASY_CS_AI_PYTHON`): the template unit, the instance per model, the ports, the GPU memory share and the refusals; `llmfit.bats` includes the declared resources and the stack with no model of `plan` (docs/spec-model-fit.md). and [docs/spec-rendering](../docs/spec-rendering.md)). `integration.bats` covers the common library of the integrations (`vm_script/lib/integration.sh`: target file, plan, apply with the marks and the resume, status, destroy, `--json`, exit codes) against a fake integration and a fake `easy-cs-ai` (`script`, `config validate`, `deliver`) in `tests/unit/integration/`. `status_document.bats` covers the generation of the status document of a VM (fields, use of the models counted from a sample access log, certificate, no secret, atomic output; docs/spec-cloudstack.md).

## Packaging tests

[tests/packaging](packaging/README.md): `packages.sh` builds the tarball, the `.deb` and the `.rpm` as the release workflow does, inspects them, installs the deb on Ubuntu and the rpm on Fedora in containers, runs the CLI and the generator from the installed package, and checks that the removal leaves nothing. By hand, after a change to the packaging (needs Docker; `nfpm` is downloaded and cached).

## Integration tests on a VM

[tests/integration](integration/README.md): `vm.sh` creates and drives a throw-away **Ubuntu 24.04** VM under libvirt/KVM, and `lifecycle.sh` runs the life of the default stack on it, as root, from the script produced by `easy-cs-ai script`, with assertions:

1. install on an empty machine: llmfit, nginx (self-signed), Ollama, LibreChat (Docker installed by the script from its apt repository) and a model, in one run; health, API protection (401 without the key), site, endpoint, login, a chat through the API;
2. the same script again: nothing changes;
3. a reboot: the stack comes back by itself, the account is still there;
4. closing the registration recreates only the `api` container;
5. LibreChat uninstalled and installed again: database, password and account survive, `add` links the model again;
6. an install that fails its health check is reported (`status`) and cleaned (`uninstall`), and a normal install resumes;
7. `uninstall --all --purge` leaves nothing of the project, only what is shared (Docker, the nginx package).
8. `install --defaults` on the emptied machine installs the default stack and the default model, linked and served through the API; the same command again changes nothing; a last purge leaves nothing.

Not run by CI (hardware virtualisation, several GB of downloads): by hand before a release and after a change to an install script. Found and fixed by these runs: the API key made `nginx -t` fail (hash bucket too small), `llmfit` refused `--purge`, a re-run of the Ollama script forgot its binary, FerretDB's state volume was never purged.

**Debian: written, not run.** `ECSAI_VM_DISTRO=debian-12` (or `debian-13`) makes `vm.sh` build the VM from the Debian cloud image, and `tests/integration/debian.sh [12|13] [--keep]` runs the same eight steps on it, plus two checks (the VM is that Debian, Docker's apt source is the Debian repository). No VM was available when it was written: nothing of it has been executed, and the image URLs are unverified. The unit tests cover the Debian detection and the Docker repository for bookworm and trixie. Until `debian.sh` has passed, the support matrix of the [README](../docs/supported-distributions.md) keeps Debian as "not run".

Not covered yet: Debian on a real VM, the `provided` and `letsencrypt` certificates, a GPU, vLLM, and an install killed by a signal in the middle of a phase. Measured on the VM, the LibreChat health check answers 25 to 30 s after the start with the images present, well under its 300 s timeout.
