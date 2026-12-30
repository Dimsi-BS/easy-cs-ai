#!/usr/bin/env bash
# Prints the path of an nfpm binary, see docs/decision-build-from-source.md. The one place that
# pins the version of nfpm, shared by package/install-from-source.sh, the release workflow and
# tests/packaging/packages.sh.
#
#   package/get-nfpm.sh [--dry-run]
#
# Looked up in this order: $ECSAI_NFPM, `nfpm` in the PATH, the cache, then downloaded: the
# released binary (Linux, x86_64 or arm64), checked against the checksums.txt of the same release.
# --dry-run downloads nothing: it prints the path that would be used and, on stderr, what it
# would download. Messages go to stderr, the path alone to stdout.
#
# Settings, by environment variable: ECSAI_NFPM (a binary), ECSAI_NFPM_VERSION, ECSAI_PKG_CACHE
# (default ${XDG_CACHE_HOME:-~/.cache}/easy-cs-ai-pkg).
set -euo pipefail

NFPM_VERSION="${ECSAI_NFPM_VERSION:-2.47.0}"
cache="${ECSAI_PKG_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/easy-cs-ai-pkg}"
dry=0

while [[ $# -gt 0 ]]; do
    case "$1" in
    --dry-run) dry=1; shift ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
    esac
done

if [[ -n "${ECSAI_NFPM:-}" ]]; then
    printf '%s\n' "$ECSAI_NFPM"
    exit 0
fi
if command -v nfpm >/dev/null 2>&1; then
    command -v nfpm
    exit 0
fi

dir="$cache/nfpm-$NFPM_VERSION"
if [[ -x "$dir/nfpm" ]]; then
    printf '%s\n' "$dir/nfpm"
    exit 0
fi

[[ "$(uname -s)" == Linux ]] || { printf 'nfpm is downloaded for Linux only (this is %s): set ECSAI_NFPM to a binary\n' "$(uname -s)" >&2; exit 2; }
case "$(uname -m)" in
x86_64 | amd64) arch=x86_64 ;;
aarch64 | arm64) arch=arm64 ;;
*) printf 'no nfpm binary for the architecture %s (x86_64 and arm64 only): set ECSAI_NFPM to a binary\n' "$(uname -m)" >&2; exit 2 ;;
esac
archive="nfpm_${NFPM_VERSION}_Linux_${arch}.tar.gz"
base="https://github.com/goreleaser/nfpm/releases/download/v$NFPM_VERSION"

if [[ $dry -eq 1 ]]; then
    printf 'would download %s/%s and checksums.txt into %s\n' "$base" "$archive" "$dir" >&2
    printf '%s\n' "$dir/nfpm"
    exit 0
fi

mkdir -p "$cache"
# Built aside, moved in place only when checked: a failed download leaves nothing in the cache.
tmp="$(mktemp -d "$cache/.download.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
printf 'downloading nfpm %s (%s)\n' "$NFPM_VERSION" "$arch" >&2
curl -fsSL -o "$tmp/$archive" "$base/$archive"
curl -fsSL -o "$tmp/checksums.txt" "$base/checksums.txt"
(cd "$tmp" && grep " $archive\$" checksums.txt | sha256sum -c - >&2) || { printf 'checksum of %s does not match: not used\n' "$archive" >&2; exit 1; }
tar xzf "$tmp/$archive" -C "$tmp" nfpm
rm -rf "$dir"
mv "$tmp" "$dir"
trap - EXIT
printf '%s\n' "$dir/nfpm"
