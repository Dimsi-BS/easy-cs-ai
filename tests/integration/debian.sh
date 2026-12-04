#!/usr/bin/env bash
# The lifecycle scenario (lifecycle.sh) on a Debian VM, see tests/integration/README.md.
#
#   debian.sh [12|13] [--keep]
#
# Creates the VM from the Debian cloud image of the release (default 12, named ecsai-debian-12) if
# absent, then runs the same assertions as on Ubuntu, plus the check that the VM is that Debian and
# that Docker's apt source is the Debian repository. Exit 0 when every check passes.
#
# STATUS: written, NOT RUN. It has never been executed (no VM was available when it was written):
# the image URLs and everything the scenario finds on Debian are unverified. Run it, then correct
# this header, the README and the support matrix of the project.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
release=12
args=()
for a in "$@"; do
    case "$a" in
    12 | 13) release="$a" ;;
    *) args+=("$a") ;;
    esac
done

export ECSAI_VM_DISTRO="debian-$release"
export ECSAI_VM_NAME="${ECSAI_VM_NAME:-ecsai-debian-$release}"
exec "$HERE/lifecycle.sh" ${args[@]+"${args[@]}"}
