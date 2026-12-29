# Package directory

[← Back to project root](../README.md)

This directory contains the files specific to the packaging layer: the `easy-cs-ai` CLI dispatcher and the tarball/`.deb`/`.rpm` packaging definitions (see [docs/decision-packaging](../docs/decision-packaging.md)).

- `bin/easy-cs-ai` — the dispatcher: `status`, `install`, `uninstall`, `add`, `remove`, `apply`, `config new`, `config edit` and `script` (hand over to [vm_script](../vm_script/README.md)), component actions and `exec` (the component's own program, aimed at the instance easy-cs-ai installed). From a checkout it runs the scripts of [install_scripts](../install_scripts/README.md) directly.
- `bin/ecsai` — the short name, a link to `easy-cs-ai` created by `build.sh` (tarball) and by `nfpm.yaml` (`.deb`/`.rpm`). The program is the same; the documentation uses the full name.
- `build.sh` — stages the tree and builds the tarball (`package/build.sh --output dist`)
- `build-native.sh` — builds the `.deb` and the `.rpm` from that tree (`package/build-native.sh --output dist`, after `build.sh`), named `easy-cs-ai_<v>_all.deb` and `easy-cs-ai-<v>-1.noarch.rpm`, each with its `.sha256`. It needs [nfpm](https://nfpm.goreleaser.com/) in `PATH`, or `--nfpm <binary>` (a name or a path, relative or absolute)
- `nfpm.yaml` — their definition, for nfpm
- `get-nfpm.sh` — prints the path of an `nfpm` binary: `$ECSAI_NFPM`, the `PATH`, the cache (`~/.cache/easy-cs-ai-pkg`), else the released binary downloaded and checked against the checksums of its release. The only place that pins the version (2.47.0), used by `install-from-source.sh`, `release.yml` and `tests/packaging/packages.sh`
- `install-from-source.sh` — from a checkout, builds the `.deb` and installs it with `sudo apt-get install -y --reinstall --allow-downgrades`: `bash package/install-from-source.sh [--dry-run] [--no-install] [--output <dir>] [--nfpm <binary>]` ([decision](../docs/decision-build-from-source.md)). Root is needed for the last step only

The scripts are covered by [tests/unit/package.bats](../tests/unit/package.bats) (`build-native.sh` with a fake `nfpm`) and, with the real packages installed in containers, by [tests/packaging](../tests/packaging/README.md).

See also: [install_scripts](../install_scripts/README.md), the layer this package wraps, and [docs/cli-commands](../docs/cli-commands.md) for the command reference.
