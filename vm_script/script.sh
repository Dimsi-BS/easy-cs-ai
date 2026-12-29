#!/usr/bin/env bash
# Generator of the VM post-install scripts from a configuration, see docs/spec-vm-generator.md.
# Reached through `easy-cs-ai script <file>`. Never prompts.
set -euo pipefail

# shellcheck source=lib/generator.sh
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/lib/generator.sh"

usage() {
    cat <<'EOF'
Usage: script <file> [options]

Writes the scripts of a configuration, with no prompt at all, in a NEW folder
easy-cs-ai-<date-time> (the generation): easy-cs-ai-1-install-<vm>.sh for every VM
(phase 1), and easy-cs-ai-2-link-<vm>.sh for each VM that shows a model of another
VM (phase 2). The file must be complete: create or fix it with
`easy-cs-ai config edit <file>`. Then it prints what is left to do once the VMs
are up.

  --output-in <dir>        the existing PARENT folder where a new generation easy-cs-ai-<date-time>
                           is written (default .)
  --output-as <folder>     the folder of the generation itself, a new one: its name is the identifier
                           of the generation (its parent must exist); exclusive with --output-in
  --package-url <url>      where the VM downloads the package (a mirror, for instance)
  --package-version <v>    pinned version (default: the version of the installed CLI)
  --package-format <f>     deb (default), rpm or tarball
  --package-sha256 <hex>   checksum the script verifies
  --package-file <path>    compute the checksum from a local copy of the package
  --upgrade                the install scripts run `apply --upgrade`: a component of the VM that
                           the file does not pin to a version moves to the default of the package
                           (without it a new generation updates the CLI only, see docs/spec-update.md)
  --dry-run                run everything, print the result on stderr, write nothing
  --json                   print one JSON document on stdout (validation, warnings, plan,
                           the generation, its folder, the scripts and the next steps)
                           instead of the human output
  --help --version --verbose

Without --package-sha256 or --package-file, the checksum is read from <url>.sha256.
EOF
}

parse_args() {
    local arg
    check_repeated "" "$@"
    while [[ $# -gt 0 ]]; do
        arg="$1"
        shift
        case "$arg" in
        --help) usage; exit 0 ;;
        --version) printf '%s\n' "$GENERATOR_VERSION"; exit 0 ;;
        --verbose) export EASY_CS_AI_VERBOSE=1 ;;
        --dry-run) DRY=1 ;;
        --upgrade) UPGRADE=1 ;;
        --json) _OPT_JSON=1 ;;
        --output-in | --output-as | --package-url | --package-version | --package-format | --package-sha256 | --package-file)
            [[ $# -gt 0 ]] || die "$EXIT_USAGE" "$arg needs a value"
            case "$arg" in
            --output-in) OUTPUT_IN="$1" ;;
            --output-as) OUTPUT_AS="$1" ;;
            --package-url) PACKAGE_URL="$1" ;;
            --package-version) PACKAGE_VERSION="$1" ;;
            --package-format) PACKAGE_FORMAT="$1" ;;
            --package-sha256) PACKAGE_SHA256="$1" ;;
            --package-file) PACKAGE_FILE="$1" ;;
            esac
            shift
            ;;
        -*) die "$EXIT_USAGE" "unknown argument: $arg" ;;
        *)
            [[ -z "$CONFIG_FILE" ]] || die "$EXIT_USAGE" "one configuration file at a time"
            CONFIG_FILE="$arg"
            ;;
        esac
    done
    [[ -n "$CONFIG_FILE" ]] ||
        die "$EXIT_USAGE" "script needs a configuration file (easy-cs-ai script <file>; to create one: easy-cs-ai config new)"
    [[ -z "$OUTPUT_IN" || -z "$OUTPUT_AS" ]] || die "$EXIT_USAGE" "--output-in and --output-as are exclusive"
    case "$PACKAGE_FORMAT" in deb | rpm | tarball) ;; *) die "$EXIT_USAGE" "unknown package format '$PACKAGE_FORMAT' (deb, rpm or tarball)" ;; esac
}

main() {
    parse_args "$@"
    _require_jq
    load_config
    resolve_package_source
    emit_generation "$SESSION_CONFIG"
    if ((_OPT_JSON)); then
        json_result "$REPORT_DOC" null "$SCRIPTS_JSON"
    else
        print_scripts_report "$SESSION_CONFIG"
    fi
}

main "$@"
