# Decision: build and install the package from the sources

[← Back to docs](README.md)

**Status:** accepted (approved by the developer), **implemented**: `package/install-from-source.sh` and `package/get-nfpm.sh`, covered by [tests/unit/install_from_source.bats](../tests/unit/install_from_source.bats). Run on Ubuntu 24.04 (a container, as root), not yet on a machine with `sudo`: see [TODO](../TODO.md#implemented-not-verified-in-the-real-environment).

## Question

To test a branch on an Ubuntu machine through the `.deb` (so that `apt` resolves the dependencies), the developer chains by hand: install Go, `go install github.com/goreleaser/nfpm/v2/cmd/nfpm@v2.47.0`, `package/build.sh --output dist`, `package/build-native.sh --nfpm <path> --output dist`, then install the `.deb`. How do we make it one command, without copying the release workflow's steps into a second place? Context: [decision: packaging](decision-packaging.md) (the scripts and the `.deb` already exist; only the tool installation and the chaining are missing).

## Recommendation, in short

One command from a checkout: `package/install-from-source.sh`. It builds the `.deb` with the unchanged `package/build.sh` and `package/build-native.sh`, then installs it with `sudo apt-get`. **No Go is installed**: `nfpm` is downloaded as the prebuilt binary of its release, by a small script shared with the release workflow and the packaging tests.

## Points to settle

### 1. Name and place

`package/install-from-source.sh`, next to `build.sh` and `build-native.sh`, run as `bash package/install-from-source.sh` (no `chmod +x`, like the other scripts). It only chains: it adds no packaging logic, and does not touch `build.sh` nor `build-native.sh`. The nfpm part is a second script, `package/get-nfpm.sh` (point 2).

### 2. Go: not needed, and why this is the recommendation

The question "apt, snap or go.dev archive?" disappears. The `go.mod` of nfpm v2.47.0 says `go 1.26.4`: the `golang-go` of Ubuntu 24.04 (1.22) is too old (it could only work by downloading a newer toolchain by itself, `GOTOOLCHAIN=auto`, from the Go proxy: a hidden download we would not verify), snap would add `snapd` for a build tool, and the go.dev archive would be a second pinned download (per architecture, with its sum) just to compile a program that is already published compiled.

The nfpm release ships `nfpm_<v>_Linux_x86_64.tar.gz` and `nfpm_<v>_Linux_arm64.tar.gz` with a `checksums.txt`. `tests/packaging/packages.sh` already downloads and checks exactly that (about 6.6 MB). We move that code into **`package/get-nfpm.sh`**, which prints the path of an `nfpm` binary:

- the version is pinned in one place, a `NFPM_VERSION=2.47.0` line of that script (overridable by `ECSAI_NFPM_VERSION`, as `packages.sh` allows today);
- order of lookup unchanged: `$ECSAI_NFPM`, `nfpm` in the `PATH`, the cache, then the download checked against `checksums.txt` of the same release (`sha256sum -c`; the sigstore signature is not verified, as today);
- called by the three users: `install-from-source.sh`, `tests/packaging/packages.sh` (replacing its own `find_nfpm`), and `release.yml`.

**Consequence for the release workflow**: `setup-go` and `go install …@v2.47.0` become `package/get-nfpm.sh`. The released binary is used **in every case** (release, packaging tests, build from the sources): one tool, one version, checked against the `checksums.txt` of its release, instead of a release that compiles nfpm while the tests use the binary. It is also simpler and faster, and it removes the "`go install` of `nfpm`, not run" item of [TODO](../TODO.md#implemented-not-verified-in-the-real-environment). Compiling nfpm ourselves would add no guarantee: `go install` depends on the same GitHub repository and checks nothing more.

### 3. Where things go, and root

Everything lives in the user's cache, never in the system: `${XDG_CACHE_HOME:-$HOME/.cache}/easy-cs-ai-pkg/nfpm-<version>/nfpm` (the directory `packages.sh` already uses). The build output defaults to `<repository>/dist` (added to `.gitignore`), overridable. **Root is needed only for the last command**, `sudo apt-get install`, called with `sudo` when the user is not root. Running as root is allowed (a throwaway VM); the cache is then `/root/.cache`.

### 4. What apt must provide

The script installs no build prerequisite itself; it checks that the commands are there and, if not, prints the one `apt-get install` line to run. The build needs `bash`, `sed`, `tar`, `gzip`, `sha256sum` (all in the base system), `curl` (to fetch nfpm; in the Ubuntu images) and `git` (the checkout itself; `build.sh` only uses it to stamp the commit and the date). The runtime dependencies (`jq`, `util-linux`, `gettext-base`) are the package's, resolved by `apt-get install ./file.deb`.

### 5. Idempotence

A second run downloads nothing already there (the cache is keyed by the version, the download is checked once, when it is stored). `package/build.sh` already rebuilds `stage/` from scratch, so the build is the same whatever was in `dist/`. Nothing is edited in the repository.

### 6. Installing a package of the same version

`apt install ./x.deb` does nothing when that version is already installed, and a branch test keeps the same version (`0.2.0`) between builds; the commit stamped in the CLI (`easy-cs-ai --version`) is the only difference. Recommendation: **`sudo apt-get install -y --reinstall --allow-downgrades ./<file>.deb`, always**: it installs when absent, replaces the files when the version is the same, and accepts an older version (a branch back to a tag). It is `apt-get`, not `dpkg -i`, so the dependencies are resolved. What it implies: the files under `/usr` are replaced; the package has no maintainer script, so nothing is restarted or migrated and `/var/lib/easy-cs-ai` (the state), `/etc` and the data of the components are untouched; a running stack keeps running the old units until the update of [spec: update](spec-update.md) is applied (`easy-cs-ai apply`), which the script says in its last lines but does not run. Not recommended: `dpkg -i` (no dependencies), removing then installing (`remove` is harmless here but it is a second step for nothing).

### 7. Options

```text
package/install-from-source.sh [--dry-run] [--no-install] [--output <dir>] [--nfpm <binary>]
```

- `--dry-run`: prints each step it would run (the download, `build.sh`, `build-native.sh`, the `apt-get` line, with the real arguments) and runs none; exit 0. The checks of point 9 still run.
- `--no-install`: builds the package and stops, no `sudo`; prints the install command.
- `--output <dir>`: where `stage/` and the files go (default `<repository>/dist`).
- `--nfpm <binary>`: use that binary, no download (the same flag as `build-native.sh`).
- No `--yes`: `apt-get install -y` is called as is, since running the script is the request.

### 8. What it prints at the end

Each step on a line of its own on stderr (as `build-native.sh` does), then on stdout: the path of the `.deb` and its `sha256`, the package version as `dpkg-deb -f` reads it, and after the installation `easy-cs-ai --version` (which carries the commit). With `--no-install`: the path and the `sudo apt-get install -y --reinstall --allow-downgrades <path>` line.

### 9. Checks before doing anything

Linux only (`uname -s`), `x86_64` or `aarch64` (the architecture is only for the `nfpm` binary: the package itself is `all`); `apt-get` present unless `--no-install`; the commands of point 4; the script runs from a checkout (`git rev-parse`, and `package/bin/easy-cs-ai` there). Anything else stops with one line saying what is missing, exit 2 like the other package scripts.

### 10. Tests

- **`tests/unit/install_from_source.bats`**, with fakes in the `PATH` (`curl`, `uname`, `sudo`, `apt-get`, `dpkg-query`, and a fake `nfpm` as `package.bats` already does for `build-native.sh`): the order and arguments of the steps, `--dry-run` runs nothing, `--no-install` never calls `apt-get`, a cache hit downloads nothing, a wrong `checksums.txt` entry stops the run and leaves nothing in the cache, an unsupported system or architecture is refused, the `--reinstall` line is the one called.
- **`get-nfpm.sh`**: the same file covers it (a fake `curl` serving a tarball and its `checksums.txt`); `packages.sh` and `release.yml` use it, so those two are the proof that it still gives a working binary.
- `tests/packaging/packages.sh` keeps its role (installs the `.deb` in a container); it does not call `install-from-source.sh`, whose last step needs a real `apt` and `sudo`.
- Not covered by an automatic test, to run by hand before the item leaves TODO: one real run on Ubuntu 24.04 (WSL counts, the distribution is named in the report), and a second run to see the reinstall of the same version.

## Alternatives considered

| Option | Why not |
| --- | --- |
| Install Go and `go install` nfpm | Go 1.26.4 is needed, not in Ubuntu 24.04's apt; an archive from go.dev to pin per architecture to build what is published compiled |
| `golang-go` from apt, relying on `GOTOOLCHAIN=auto` | Hidden download of a toolchain, unverified |
| snap `go` | Needs `snapd`, not on all machines, for a build tool |
| A Docker build | Needs Docker on the machine to test; our target here is the plain Ubuntu |
| Put the logic in `build-native.sh` (download of nfpm when missing) | Changes a script that must stay as it is; two jobs in one file |
| `dpkg -i` | No dependency resolution |

## What is not decided here

A signature check of the nfpm download (sigstore); an apt repository that would make all this unnecessary ([packaging](decision-packaging.md#consequences)).
