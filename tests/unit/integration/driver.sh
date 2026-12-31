#!/usr/bin/env bash
# The subcommand of the fake integration of the tests: sources the library and the fake place.
set -euo pipefail
ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../../.." && pwd)"
# shellcheck source=../../../install_scripts/lib/common.sh
source "$ROOT/install_scripts/lib/common.sh"
# shellcheck source=../../../vm_script/lib/integration.sh
source "$ROOT/vm_script/lib/integration.sh"
# shellcheck source=fake-place.sh
source "$ROOT/tests/unit/integration/fake-place.sh"
# shellcheck disable=SC2034  # read by the library
# DRIVER_SCRIPT_ARGS: more package options, for the tests that run the real `script`
# shellcheck disable=SC2206
INT_SCRIPT_ARGS=(--package-version 0.1.0 ${DRIVER_SCRIPT_ARGS:-})
integration_main fake "$@"
