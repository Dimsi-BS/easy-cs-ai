#!/usr/bin/env bash
# Builds the .deb from this checkout and installs it, in one command, see
# docs/decision-build-from-source.md.
#
#   package/install-from-source.sh [--dry-run] [--no-install] [--output <dir>] [--nfpm <binary>]
#
# It chains package/get-nfpm.sh, package/build.sh and package/build-native.sh (unchanged), then
# `sudo apt-get install -y --reinstall --allow-downgrades <deb>`: it installs, replaces a package
# of the same version (a branch keeps its version between builds) or accepts an older one, and
# apt resolves the dependencies. Root is needed for that last command only.
#   --dry-run     print each step with its arguments, run none of them
#   --no-install  build the package and stop
#   --output      where stage/ and the packages go (default <repository>/dist)
#   --nfpm        use that nfpm binary, download nothing
# Steps go to stderr; the result (package, checksum, version) to stdout.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
output="$root/dist"
nfpm=""
dry=0
install=1

die() { printf '%s\n' "$*" >&2; exit 2; }

while [[ $# -gt 0 ]]; do
    case "$1" in
    --dry-run) dry=1; shift ;;
    --no-install) install=0; shift ;;
    --output) output="${2:?--output needs a value}"; shift 2 ;;
    --nfpm) nfpm="${2:?--nfpm needs a value}"; shift 2 ;;
    *) die "unknown argument: $1" ;;
    esac
done

# --- checks, before anything is done ---------------------------------------------------------
[[ "$(uname -s)" == Linux ]] || die "Linux only (this is $(uname -s))"
case "$(uname -m)" in
x86_64 | amd64 | aarch64 | arm64) ;;
*) die "unsupported architecture $(uname -m): x86_64 and arm64 only" ;;
esac
[[ -f "$root/package/bin/easy-cs-ai" ]] || die "not a checkout of easy-cs-ai: no package/bin/easy-cs-ai"
tools=(sed tar gzip sha256sum)
[[ -n "$nfpm" ]] || tools+=(curl)
[[ $install -eq 0 ]] || tools+=(apt-get)
missing=()
for tool in "${tools[@]}"; do
    command -v "$tool" >/dev/null 2>&1 || missing+=("$tool")
done
if [[ ${#missing[@]} -gt 0 ]]; then
    die "missing: ${missing[*]}; on Ubuntu: sudo apt-get install -y ${missing[*]/sha256sum/coreutils}"
fi
sudo=()
if [[ $install -eq 1 && $EUID -ne 0 ]]; then
    command -v sudo >/dev/null 2>&1 || die "not root and no sudo: run as root, or use --no-install"
    sudo=(sudo)
fi

version="$(sed -n 's/^readonly CLI_VERSION=//p' "$root/package/bin/easy-cs-ai")"
[[ "$output" == /* ]] || output="$PWD/$output"
[[ $dry -eq 1 ]] || mkdir -p "$output"
deb="$output/easy-cs-ai_${version}_all.deb"

# Prints the step, runs it unless --dry-run.
run() {
    printf '+ %s\n' "$*" >&2
    [[ $dry -eq 1 ]] || "$@"
}

# --- build -----------------------------------------------------------------------------------
if [[ -z "$nfpm" ]]; then
    if [[ $dry -eq 1 ]]; then
        nfpm="$(bash "$root/package/get-nfpm.sh" --dry-run)"
    else
        nfpm="$(bash "$root/package/get-nfpm.sh")"
    fi
fi
run bash "$root/package/build.sh" --output "$output" >/dev/null
run bash "$root/package/build-native.sh" --nfpm "$nfpm" --output "$output" >/dev/null

# --- install ---------------------------------------------------------------------------------
if [[ $install -eq 1 ]]; then
    run "${sudo[@]}" apt-get install -y --reinstall --allow-downgrades "$deb"
fi

# --- what was done ---------------------------------------------------------------------------
if [[ $dry -eq 1 ]]; then
    printf 'dry run: nothing was run\n' >&2
    exit 0
fi
printf 'package:  %s\n' "$deb"
printf 'sha256:   %s\n' "$(sha256sum "$deb" | cut -d' ' -f1)"
printf 'version:  %s\n' "$(dpkg-deb -f "$deb" Version 2>/dev/null || printf '%s' "$version")"
if [[ $install -eq 1 ]]; then
    printf 'installed: %s\n' "$(easy-cs-ai --version 2>&1 || printf 'easy-cs-ai not found in PATH')"
    printf 'The files under /usr are replaced; the state in /var/lib/easy-cs-ai and the running components are untouched: see docs/spec-update.md to apply the new scripts.\n'
else
    printf 'install it with: sudo apt-get install -y --reinstall --allow-downgrades %s\n' "$deb"
fi
