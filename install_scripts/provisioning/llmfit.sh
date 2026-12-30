#!/usr/bin/env bash
# llmfit install script, see docs/spec-script-contract.md and search/llmfit.md.
#
#   llmfit.sh <action> [options]
#   actions: install uninstall status describe suggest check size plan
set -euo pipefail

readonly NAME=llmfit
readonly TYPE=provisioning
readonly SCRIPT_VERSION=0.1.0
readonly DEFAULT_VERSION=1.1.16
readonly HEALTH_TIMEOUT=60
readonly BINARY=/usr/local/bin/llmfit
# sha256 of llmfit-v<version>-<arch>-unknown-linux-gnu.tar.gz for DEFAULT_VERSION.
# Another --version is checked against the .sha256 published next to its archive.
declare -A PINNED_SHA256=(
    [x86_64]=27fad93d5e579156e4d87609e1bdef51675342cef3da111ef0f58e1ec10be7f1
    [aarch64]=87d1fd489cd90d4e28e4421bd9a9411d89d4f1ee2526216db0207df4ba7152ff
)
readonly ACTIONS="install uninstall status describe suggest check size plan"
readonly SUGGEST_COUNT=10

LIB_DIR="${EASY_CS_AI_LIB:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd)}"
readonly LIB_DIR
# shellcheck source=../lib/common.sh
source "$LIB_DIR/common.sh"

ACTION="" FORCE=0 MAKE_DEFAULT=0
POSITIONAL=()
# Hardware to size for instead of this machine (suggest and check), as llmfit's own
# global options, which go before its subcommand.
TARGET_ARGS=()
COUNT=$SUGGEST_COUNT    # suggest: how many models to list
PLAN_CORES=""           # plan: the vCPU of the VM, reported as given
CHAT_INTERFACE=0        # plan: a chat interface is in the stack (shorthand of --component chat-interface/libre-chat)
PLAN_COMPONENTS=()      # plan: the components of the VM, as <type>/<name>
PLAN_JSON_FILE=""       # plan: a file that also receives the JSON document

usage() {
    cat <<EOF
Usage: llmfit.sh <action> [options]

Actions: $ACTIONS
  suggest [-n <count>]    the models that fit: Ollama tags, none that is Too Tight,
                          best score first, $SUGGEST_COUNT by default (text, or JSON with --json)
  check <model>           {"fits": true|false, "reason": "…"} for a model
  size <model>            what a model needs, whatever this machine is (JSON): memory and
                          disk for the best and the default quantisation
  plan [<model>[@<engine>]…]
                          the VM the models need: the figures of size plus an estimated
                          margin, for the best and the default quantisation (text, or
                          JSON with --json). With components and no model, the VM of a
                          stack that holds none

Options of suggest and check, to size for another machine:
  --target-ram <GB>       RAM of the machine to size for (llmfit --ram)
  --target-vram <GB>      GPU memory of the machine to size for (llmfit --memory)
  --target-cpu-cores <n>  CPU cores of the machine to size for (llmfit --cpu-cores)

Options of plan:
  --target-cpu-cores <n>  vCPU of the VM, reported as given (llmfit does not size them)
  --component <type>/<name>
                          a component of the VM (repeatable): its declared resources join
                          the margin
  --chat-interface        shorthand of --component chat-interface/libre-chat
  --json-file <file>      also write the JSON document of --json to <file> (temporary file,
                          then renamed; none written on failure); the text stays on stdout

Options:
  --version <x.y.z>       llmfit version (default $DEFAULT_VERSION, EASY_CS_AI_LLMFIT_VERSION)
  --health-timeout <s>    seconds allowed to the verification (default $HEALTH_TIMEOUT)
  --lock-timeout <s>      wait for a busy component lock instead of failing
  --default               install: make llmfit the default of its type
  --force                 uninstall: even if another component requires it
  --purge                 uninstall: accepted and ignored, llmfit keeps no data
  --keep-options          install: an option not given keeps its recorded value instead of its default
  --help --version --verbose --dry-run --json
EOF
}

# --- Options ------------------------------------------------------------------

# --version has two meanings (script version alone, llmfit version with a value),
# see the contract: a value after it is renamed so the common parser leaves it.
rename_version_option() {
    RENAMED=()
    local arg
    while [[ $# -gt 0 ]]; do
        arg="$1"
        shift
        if [[ "$arg" == --version && $# -gt 0 && "$1" != -* ]]; then
            RENAMED+=(--component-version "$1")
            shift
        elif [[ "$arg" == --version=* ]]; then
            RENAMED+=(--component-version "${arg#*=}")
        else
            RENAMED+=("$arg")
        fi
    done
}

# check_command_line <args…>: what the action accepts (docs/spec-cli-options.md).
check_command_line() {
    local allowed="" max=0
    case "$ACTION" in
    install) allowed="--dry-run --default --keep-options --lock-timeout --health-timeout --component-version " ;;
    uninstall) allowed="--dry-run --purge --force --lock-timeout" ;;
    suggest) allowed="-n --target-ram --target-vram --target-cpu-cores" ;;
    check) allowed="--target-ram --target-vram --target-cpu-cores" ;;
    plan) allowed="--target-cpu-cores --component --chat-interface --json-file" ;;
    esac
    case "$ACTION" in
    check | size) max=1 ;;
    plan) max=1000 ;;
    esac
    check_action_options "$allowed" "$@"
    [[ -z "$ACTION" ]] || check_positionals "$max" "${POSITIONAL[@]}"
}

parse_args() {
    CHECK_ONLY=0
    if [[ "${1:-}" == check-options ]]; then
        CHECK_ONLY=1
        shift
    fi
    rename_version_option "$@"
    parse_common_options "${RENAMED[@]}"
    set -- "${COMMON_REST[@]}"
    if [[ $# -eq 0 ]]; then
        if wants_help || wants_version; then
            return 0
        fi
        usage >&2
        exit "$EXIT_USAGE"
    fi
    ACTION="$1"
    shift
    local opt value
    while [[ $# -gt 0 ]]; do
        opt="$1"
        shift
        case "$opt" in
        --health-timeout | --lock-timeout | --component-version)
            [[ $# -gt 0 ]] || die "$EXIT_USAGE" "$opt needs a value"
            value="$1"
            shift
            opt="${opt#--}"
            set_option "$NAME" "${opt#component-}" "$value"
            ;;
        --health-timeout=* | --lock-timeout=*)
            value="${opt#*=}"
            opt="${opt%%=*}"
            set_option "$NAME" "${opt#--}" "$value"
            ;;
        --target-ram | --target-vram | --target-cpu-cores | --target-ram=* | --target-vram=* | --target-cpu-cores=*)
            once_only "${opt%%=*}"
            if [[ "$opt" == *=* ]]; then
                value="${opt#*=}"
                opt="${opt%%=*}"
            else
                [[ $# -gt 0 ]] || die "$EXIT_USAGE" "$opt needs a value"
                value="$1"
                shift
            fi
            if [[ "$ACTION" == plan && "$opt" == --target-cpu-cores ]]; then
                :
            else
                [[ "$ACTION" == suggest || "$ACTION" == check ]] || die "$EXIT_USAGE" "$opt only applies to suggest and check"
            fi
            [[ "$value" =~ ^[1-9][0-9]*$ ]] || die "$EXIT_USAGE" "$opt needs a positive whole number, got '$value'"
            case "$opt" in
            --target-ram) TARGET_ARGS+=(--ram "$value") ;;
            --target-vram) TARGET_ARGS+=(--memory "$value") ;;
            --target-cpu-cores)
                if [[ "$ACTION" == plan ]]; then PLAN_CORES="$value"; else TARGET_ARGS+=(--cpu-cores "$value"); fi
                ;;
            esac
            ;;
        -n)
            once_only -n
            [[ "$ACTION" == suggest ]] || die "$EXIT_USAGE" "-n only applies to suggest"
            [[ $# -gt 0 ]] || die "$EXIT_USAGE" "-n needs a value"
            COUNT="$1"
            shift
            [[ "$COUNT" =~ ^[1-9][0-9]*$ ]] || die "$EXIT_USAGE" "-n needs a positive whole number, got '$COUNT'"
            ;;
        --chat-interface)
            once_only --chat-interface
            [[ "$ACTION" == plan ]] || die "$EXIT_USAGE" "--chat-interface only applies to plan"
            CHAT_INTERFACE=1
            ;;
        --json-file | --json-file=*)
            once_only --json-file
            [[ "$ACTION" == plan ]] || die "$EXIT_USAGE" "--json-file only applies to plan"
            if [[ "$opt" == *=* ]]; then
                value="${opt#*=}"
            else
                [[ $# -gt 0 ]] || die "$EXIT_USAGE" "--json-file needs a file name"
                value="$1"
                shift
            fi
            [[ -n "$value" ]] || die "$EXIT_USAGE" "--json-file needs a file name"
            PLAN_JSON_FILE="$value"
            ;;
        --component | --component=*)
            [[ "$ACTION" == plan ]] || die "$EXIT_USAGE" "--component only applies to plan"
            if [[ "$opt" == *=* ]]; then
                value="${opt#*=}"
            else
                [[ $# -gt 0 ]] || die "$EXIT_USAGE" "--component needs a value (<type>/<name>)"
                value="$1"
                shift
            fi
            [[ "$value" =~ ^[a-z][a-z-]*/[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "$EXIT_USAGE" "--component needs <type>/<name>, got '$value'"
            PLAN_COMPONENTS+=("$value")
            ;;
        --default) MAKE_DEFAULT=1 ;;
        --force) FORCE=1 ;;
        # `uninstall --all --purge` forwards --purge to every component: llmfit keeps no data, nothing to purge
        --purge) ;;
        -*) die "$EXIT_USAGE" "unknown option: $opt" ;;
        *) POSITIONAL+=("$opt") ;;
        esac
    done
}

resolve_options() {
    set_option_default "$NAME" version "$DEFAULT_VERSION"
    set_option_default "$NAME" health-timeout "$HEALTH_TIMEOUT"
    VERSION="$(get_option "$NAME" version)"
    HEALTH="$(get_option "$NAME" health-timeout)"
    if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-.][0-9A-Za-z]+)*$ ]]; then
        die "$EXIT_USAGE" "invalid version '$VERSION'"
    fi
    if [[ ! "$HEALTH" =~ ^[0-9]+$ ]]; then
        die "$EXIT_USAGE" "invalid health timeout '$HEALTH'"
    fi
}

describe() {
    _require_jq
    jq -n --arg sv "$SCRIPT_VERSION" --arg cv "$DEFAULT_VERSION" --argjson ht "$HEALTH_TIMEOUT" \
        --arg actions "$ACTIONS" '{
        schema_version: 1, name: "llmfit", type: "provisioning", script_version: $sv,
        component_version: $cv, requires: [], provides: ["model-fit"],
        platforms: ["debian", "ubuntu"], health_timeout: $ht,
        service: { units: [], per_model: false, stop_on_disable: false },
        native: { command: "llmfit" },
        resources: { ram_gb: 0, disk_gb: 0, source: "guess", basis: "A binary and a catalogue, no service" },
        options: [
          { name: "version", env: "EASY_CS_AI_LLMFIT_VERSION", default: $cv, secret: false, description: "llmfit version to install" },
          { name: "health-timeout", env: "EASY_CS_AI_LLMFIT_HEALTH_TIMEOUT", default: ($ht | tostring), secret: false, type: "integer", min: 0, description: "Seconds allowed to the verification (llmfit recommend --json)" },
          { name: "lock-timeout", env: "EASY_CS_AI_LLMFIT_LOCK_TIMEOUT", default: "0", secret: false, type: "integer", min: 0, description: "Seconds to wait for a busy component lock" }
        ],
        actions: ($actions | split(" ")),
        action_options: {
          suggest: [
            { name: "target-ram", type: "integer", min: 1, description: "RAM in GB of the machine to size for, instead of this one" },
            { name: "target-vram", type: "integer", min: 1, description: "GPU memory in GB of the machine to size for, instead of this one" },
            { name: "target-cpu-cores", type: "integer", min: 1, description: "CPU cores of the machine to size for, instead of this one" },
            { name: "n", type: "integer", min: 1, description: "Number of models to list (default 10)" }
          ],
          plan: [
            { name: "target-cpu-cores", type: "integer", min: 1, description: "vCPU of the VM, reported as given: llmfit does not size them" },
            { name: "component", type: "string", repeatable: true, description: "A component of the VM, as <type>/<name>: its declared resources join the estimated margin" },
            { name: "chat-interface", type: "boolean", description: "Shorthand of --component chat-interface/libre-chat" },
            { name: "json-file", type: "string", description: "Also write the JSON document of --json to this file (temporary file, then renamed): the text stays on stdout" }
          ],
          check: [
            { name: "target-ram", type: "integer", min: 1, description: "RAM in GB of the machine to size for, instead of this one" },
            { name: "target-vram", type: "integer", min: 1, description: "GPU memory in GB of the machine to size for, instead of this one" },
            { name: "target-cpu-cores", type: "integer", min: 1, description: "CPU cores of the machine to size for, instead of this one" }
          ]
        }
      }'
}

# --- Helpers --------------------------------------------------------------------

run_logged() {
    local action="$1" start=$SECONDS rc=0
    shift
    log_event "$NAME $action start version=$VERSION"
    ("$@") || rc=$?
    log_event "$NAME $action end exit=$rc duration=$((SECONDS - start))s"
    return "$rc"
}

# llmfit_bin: the installed binary, else the one on the PATH (test mode, or a
# machine where llmfit was installed some other way).
llmfit_bin() {
    local installed
    installed="$(root_path "$BINARY")"
    if [[ -x "$installed" ]]; then
        printf '%s\n' "$installed"
    elif command -v llmfit >/dev/null 2>&1; then
        command -v llmfit
    else
        return 1
    fi
}

# verify_llmfit: the binary runs and its own recommendation is valid JSON.
verify_llmfit() {
    local bin out
    bin="$(llmfit_bin)" || return 1
    "$bin" --version >/dev/null 2>&1 || return 1
    out="$(timeout "$HEALTH" "$bin" recommend --json --no-dashboard 2>/dev/null)" || return 1
    jq -e '.models | type == "array"' >/dev/null 2>&1 <<<"$out"
}

check_free() {
    local free
    free="$(df -Pm "$1" | awk 'NR==2 {print $4}')"
    if ((free < $2)); then
        die "$EXIT_PRECONDITION" "not enough disk space on $1: ${free} MB free, $2 MB needed"
    fi
}

# --- install ----------------------------------------------------------------------

expected_sha256() {
    local arch="$1" archive="$2" sum
    if [[ "$VERSION" == "$DEFAULT_VERSION" ]]; then
        printf '%s\n' "${PINNED_SHA256[$arch]}"
        return 0
    fi
    sum="$(curl -fsSL "https://github.com/AlexsJones/llmfit/releases/download/v$VERSION/$archive.sha256")" ||
        die "$EXIT_NETWORK" "could not fetch the checksum of llmfit $VERSION"
    awk 'NR == 1 {print $1}' <<<"$sum"
}

install_binary() {
    local arch archive url expected tmp dir
    if is_test_root; then
        log_info "(test mode) would download and install llmfit $VERSION"
        return 0
    fi
    arch="$(uname -m)"
    [[ "$arch" == x86_64 || "$arch" == aarch64 ]] || die "$EXIT_UNSUPPORTED" "unsupported architecture '$arch'"
    archive="llmfit-v$VERSION-$arch-unknown-linux-gnu.tar.gz"
    url="https://github.com/AlexsJones/llmfit/releases/download/v$VERSION/$archive"
    expected="$(expected_sha256 "$arch" "$archive")"
    [[ "$expected" =~ ^[0-9a-f]{64}$ ]] || die "$EXIT_NETWORK" "no valid checksum for $archive"
    apt_install curl ca-certificates
    dir="$(mktemp -d -p /var/tmp easy-cs-ai-llmfit.XXXXXX)"
    # shellcheck disable=SC2064
    trap "rm -rf '$dir'" EXIT
    tmp="$dir/$archive"
    log_info "downloading $url"
    curl -fL --retry 3 --retry-delay 5 -sS -o "$tmp" "$url" || die "$EXIT_NETWORK" "download failed: $url"
    [[ "$(sha256sum "$tmp" | awk '{print $1}')" == "$expected" ]] || die "$EXIT_NETWORK" "checksum mismatch for $archive"
    tar -xzf "$tmp" -C "$dir" --strip-components=1 || die "$EXIT_ERROR" "cannot unpack $archive"
    [[ -f "$dir/llmfit" ]] || die "$EXIT_ERROR" "$archive does not contain the llmfit binary"
    track_file "$BINARY"
    install -m 0755 -o root -g root "$dir/llmfit" "$BINARY"
    rm -rf "$dir"
    trap - EXIT
}

record_state() {
    local files json
    files="$(pending_read "$NAME" | jq -c '.files + ["'"$BINARY"'"] | unique')"
    json="$(jq -n --arg v "$VERSION" --arg sv "$SCRIPT_VERSION" --argjson files "$files" \
        --argjson default "$MAKE_DEFAULT" '{
        name: "llmfit", type: "provisioning", version: $v, script_version: $sv,
        params: {}, requires: [], files: $files, data_dirs: [], secrets: []
      } + (if $default == 1 then { default: true } else {} end)')"
    state_write "$NAME" "$json"
}

do_install() {
    local changed=0
    pending_begin "$TYPE" "$NAME"
    if [[ "$(state_read "$NAME" 2>/dev/null | jq -r '.version // empty' || true)" != "$VERSION" ]] ||
        { ! is_test_root && [[ ! -x "$BINARY" ]]; }; then
        changed=1
        install_binary
    fi
    if is_test_root; then
        log_info "(test mode) verification skipped"
    elif ! verify_llmfit; then
        die "$EXIT_VERIFY" "llmfit does not run, or llmfit recommend --json is not valid JSON"
    fi
    ((changed)) || log_info "already installed, nothing to change"
    record_state
    ((MAKE_DEFAULT == 0)) || defaults_set "$TYPE" "$NAME"
    pending_remove "$NAME"
    log_info "llmfit $VERSION is installed"
}

cmd_install() {
    require_root
    require_platform
    _require_jq
    if is_test_root; then :; else check_free /usr/local 200; fi
    if is_dry_run; then
        log_info "dry run: would install llmfit $VERSION to $BINARY and record the state"
        return 0
    fi
    with_component_lock "$TYPE" "$NAME" install run_logged install do_install
}

# --- uninstall ----------------------------------------------------------------------

remove_path() {
    local path="$1"
    if [[ "$path" != /?* || "$path" == *..* ]]; then
        log_warn "ignoring suspicious path in state: $path"
        return 0
    fi
    rm -rf "$(root_path "$path")"
}

do_uninstall() {
    local state pending other path
    state="$(state_read "$NAME" 2>/dev/null || true)"
    pending="$(pending_read "$NAME" 2>/dev/null || true)"
    if [[ -z "$state" && -z "$pending" ]]; then
        die "$EXIT_PRECONDITION" "$NAME is not installed"
    fi
    if ((!FORCE)); then
        # shellcheck disable=SC2119
        while read -r other; do
            [[ -z "$other" || "$other" == "$NAME" ]] && continue
            if state_read "$other" | jq -e --arg n "$NAME" --arg t "$TYPE" '(.requires // []) | any(. == $n or . == $t)' >/dev/null; then
                die "$EXIT_PRECONDITION" "$other requires $NAME, uninstall it first or use --force"
            fi
        done < <(state_list)
    fi
    while IFS= read -r path; do
        [[ -z "$path" ]] || remove_path "$path"
    done < <(jq -rs '[.[] | (.files // [])[]] | unique[]' <<<"$state $pending")
    remove_path "$BINARY"
    state_remove "$NAME"
    pending_remove "$NAME"
    log_info "llmfit is uninstalled"
}

cmd_uninstall() {
    require_root
    _require_jq
    if is_dry_run; then
        log_info "dry run: would remove $BINARY and the state"
        return 0
    fi
    with_component_lock "$TYPE" "$NAME" uninstall run_logged uninstall do_uninstall
}

# --- status ---------------------------------------------------------------------------

# There is no service: "running" means the command is there, "healthy" that
# llmfit recommend --json answers with valid JSON.
cmd_status() {
    _require_jq
    local json installed=false running=false healthy=false version=null rc=0
    if json="$(state_read "$NAME")"; then
        installed=true
        version="$(jq '.version' <<<"$json")"
        if llmfit_bin >/dev/null; then
            running=true
            verify_llmfit && healthy=true
        fi
        [[ "$healthy" == true ]] || rc=$EXIT_VERIFY
    else
        rc=$EXIT_PRECONDITION
    fi
    jq -n --argjson i "$installed" --argjson r "$running" --argjson h "$healthy" --argjson v "$version" \
        '{ schema_version: 1, name: "llmfit", installed: $i, running: $r, healthy: $h, version: $v }'
    return "$rc"
}

# --- suggest, check, size and plan ------------------------------------------------------

require_installed() {
    state_read "$NAME" >/dev/null 2>&1 || die "$EXIT_PRECONDITION" "$NAME is not installed, run: easy-cs-ai install provisioning llmfit"
    llmfit_bin >/dev/null || die "$EXIT_PRECONDITION" "the llmfit binary is missing, run: easy-cs-ai install provisioning llmfit"
}

# suggest: the models that fit, for the generator and the agents (docs/spec-model-fit.md#choosing-models-in-a-session).
# Only the Ollama tags (llmfit's `ollama_name`) are listed, the only names an engine can pull today,
# and none that llmfit judges Too Tight; the best score comes first.
cmd_suggest() {
    local bin out doc name level need n=0
    require_installed
    bin="$(llmfit_bin)"
    out="$("$bin" "${TARGET_ARGS[@]}" recommend --json --no-dashboard -n 100000 2>/dev/null)" ||
        die "$EXIT_ERROR" "llmfit recommend failed"
    doc="$(jq --argjson n "$COUNT" '{models: (
        [.models[]? | select(.ollama_name != null and .fit_level != "Too Tight")]
        | sort_by(-(.score // 0)) | .[:$n]
        | map({name: .ollama_name, llmfit_name: .name, fit_level: (.fit_level // "?"),
               memory_required_gb: (.memory_required_gb // null), score: (.score // 0)}))}' <<<"$out")" ||
        die "$EXIT_ERROR" "llmfit recommend did not answer with JSON"
    if wants_json; then
        printf '%s\n' "$doc"
        return 0
    fi
    # The text for a person. The start of each line, "<n>) <name>", is relied on by the generator.
    while IFS=$'\t' read -r name level need; do
        n=$((n + 1))
        printf '  %2d) %-28s %s, needs %s GB\n' "$n" "$name" "$level" "$need"
    done < <(jq -r '.models[] | [.name, .fit_level, (.memory_required_gb // "?" | tostring)] | @tsv' <<<"$doc")
    ((n > 0)) || printf 'llmfit finds no model to suggest for these specs\n'
}

# fit_entry <model>: print the llmfit model entry for a name, or fail.
# llmfit knows models by Hugging Face name ("meta-llama/Llama-3.2-3B-Instruct"),
# found by `llmfit info`, which also takes partial names. Ollama tags
# ("llama3.2:3b") are known only through the `ollama_name` field of `llmfit fit`,
# which lists the models that fit this machine.
fit_entry() {
    local bin="$1" model="$2" out entry
    if out="$("$bin" "${TARGET_ARGS[@]}" info "$model" --json --no-dashboard 2>/dev/null)" && entry="$(jq -ce '.models[0] // empty' <<<"$out")" && [[ -n "$entry" ]]; then
        printf '%s\n' "$entry"
        return 0
    fi
    if out="$("$bin" "${TARGET_ARGS[@]}" fit --json -n 100000 --no-dashboard 2>/dev/null)" &&
        entry="$(jq -ce --arg m "$model" '[.models[] | select(.ollama_name == $m)] | max_by(.score) // empty' <<<"$out")" &&
        [[ -n "$entry" ]]; then
        printf '%s\n' "$entry"
        return 0
    fi
    return 1
}

cmd_check() {
    local model="${POSITIONAL[0]:-}" bin entry
    [[ -n "$model" ]] || die "$EXIT_USAGE" "check needs a model name"
    require_installed
    bin="$(llmfit_bin)"
    if ! entry="$(fit_entry "$bin" "$model")"; then
        # Not knowing a model is not a verdict: fits is null and the caller decides (add warns and
        # goes on, it does not refuse on an absence of information).
        jq -n --arg m "$model" '{fits: null, reason: "llmfit does not know \($m) (it knows Hugging Face names and the Ollama tags of the models that fit this machine), so the fit is not checked"}'
        return 0
    fi
    # Too Tight is the only level that does not fit; Perfect, Good and Marginal do.
    jq '{
        fits: ((.fit_level // "") != "Too Tight" and (.fit_level // "") != ""),
        reason: "\(.name): fit \(.fit_level), \(.run_mode // "?") mode, needs \(.memory_required_gb // "?") GB of \(.memory_available_gb // "?") GB available"
      }' <<<"$entry"
}

# size <model>: what a model needs, whatever this machine is, for the VM recommendation of the
# generator (docs/spec-model-fit.md#recommended-vm). llmfit sizes for the machine it is told
# about: for a very large one it reports its best quantisation, for a tiny one it falls back to the
# default quantisation of the model (observed with v1.1.17), so each answer is read for both, with
# and without GPU memory. The context is the one llmfit assumes.
readonly SIZE_BIG=1024 SIZE_TINY=1

# size_info <bin> <name> <ram> [<vram>]: the llmfit entry of a model sized for a machine, with
# GPU memory when given.
size_info() {
    local bin="$1" name="$2" args=(--ram "$3") out
    [[ -z "${4:-}" ]] || args+=(--memory "$4")
    out="$("$bin" "${args[@]}" info "$name" --json --no-dashboard 2>/dev/null)" || return 1
    jq -ce '.models[0] // empty' <<<"$out"
}

# size_model <bin> <model> [quiet]: the sizing document of a model on stdout, or return 1 with the
# reason as an error (not with `quiet`, for plan, which reports the model as not estimated).
size_model() {
    local bin="$1" model="$2" quiet="${3:-}" entry name best_cpu best_gpu def_cpu def_gpu tmp
    # An Ollama tag is known only on a machine large enough to list it.
    TARGET_ARGS=(--ram "$SIZE_BIG" --memory "$SIZE_BIG")
    entry="$(fit_entry "$bin" "$model")" || {
        [[ -n "$quiet" ]] || log_error "llmfit does not know '$model'. It knows Hugging Face names and the Ollama tags of the models that fit a large machine"
        return 1
    }
    name="$(jq -r '.name' <<<"$entry")"
    # The four calls are independent and read-only, and each takes a few seconds (llmfit loads its
    # catalogue every time): they run together.
    tmp="$(mktemp -d)"
    size_info "$bin" "$name" "$SIZE_BIG" >"$tmp/best_cpu" &
    size_info "$bin" "$name" "$SIZE_BIG" "$SIZE_BIG" >"$tmp/best_gpu" &
    size_info "$bin" "$name" "$SIZE_TINY" >"$tmp/def_cpu" &
    size_info "$bin" "$name" "$SIZE_TINY" "$SIZE_TINY" >"$tmp/def_gpu" &
    wait
    # A failed call leaves its file empty.
    best_cpu="$(<"$tmp/best_cpu")" best_gpu="$(<"$tmp/best_gpu")"
    def_cpu="$(<"$tmp/def_cpu")" def_gpu="$(<"$tmp/def_gpu")"
    rm -rf "$tmp"
    [[ -n "$best_cpu" && -n "$best_gpu" && -n "$def_cpu" && -n "$def_gpu" ]] || {
        [[ -n "$quiet" ]] || log_error "llmfit could not size '$name'"
        return 1
    }
    jq -n --argjson bc "$best_cpu" --argjson bg "$best_gpu" --argjson dc "$def_cpu" --argjson dg "$def_gpu" '
        def q($c; $g): {quant: $c.best_quant, disk_gb: $c.disk_size_gb, cpu_gb: $c.memory_required_gb, gpu_gb: $g.memory_required_gb};
        {name: $bc.name, ollama_name: $bc.ollama_name, moe: ($bc.is_moe // false),
         context: ($bc.estimate_basis.assumed_context // null),
         best: q($bc; $bg), default: q($dc; $dg)}'
}

cmd_size() {
    local model="${POSITIONAL[0]:-}" bin
    [[ -n "$model" ]] || die "$EXIT_USAGE" "size needs a model name"
    require_installed
    bin="$(llmfit_bin)"
    size_model "$bin" "$model" || exit "$EXIT_ERROR"
}

# --- plan: the VM a stack needs ---------------------------------------------------------
#
# plan [<model>[@<engine>]…] [--component <type>/<name>]… (docs/spec-model-fit.md#declared-resources).
# The figures of the models are llmfit's, through `size`; what runs around them is estimated, from
# the `resources` each component declares in its `describe` and from two constants of this action
# (the system), and defined here and nowhere else, so that the generator and an agent show the
# same numbers. A model llmfit cannot size is listed in `unsized`, a component that declares no
# resources in `undeclared`: a figure is never invented.

readonly PLAN_SYSTEM_RAM_GB=1 PLAN_SYSTEM_DISK_GB=10

# plan_component <type>/<name>: the entry of a component of the VM, on stdout. Its resources come
# from the `describe` of the sibling script, found next to the lib/ directory (the script stays
# standalone: an absent script, a describe that fails or has no resources leaves it undeclared).
plan_component() {
    local ref="$1" type name script desc res
    type="${ref%%/*}"
    name="${ref#*/}"
    script="${LIB_DIR%/}"
    script="${script%/*}/$type/$name.sh"
    if [[ -f "$script" ]]; then
        if ! desc="$(bash "$script" describe 2>/dev/null)" || ! jq -e . >/dev/null 2>&1 <<<"$desc"; then
            log_warn "describe of $ref failed or is not JSON: its resources are not covered"
            desc='{}'
        fi
    else
        desc='{}'
    fi
    res="$(jq -c --arg t "$type" --arg n "$name" '
        .resources as $r
        | if $r == null then {type: $t, name: $n, declared: false}
          elif ($r | type) == "object"
               and ([$r.ram_gb, $r.disk_gb] | all(type == "number" and . >= 0))
               and (($r.source // "") | IN("measured", "vendor", "guess"))
               and (($r.basis // null) | type) == "string"
          then {type: $t, name: $n, declared: true, ram_gb: $r.ram_gb, disk_gb: $r.disk_gb, source: $r.source, basis: $r.basis}
               + (if $t == "engine" then {per_model: ($r.per_model == true),
                    gpu: (if ($r.gpu | type) == "object" and (($r.gpu.utilization // null) | type) == "number" and (($r.gpu.fixed_gb // null) | type) == "number"
                          then {utilization: $r.gpu.utilization, fixed_gb: $r.gpu.fixed_gb} else null end)} else {} end)
          else {type: $t, name: $n, declared: false, invalid: true} end' <<<"$desc")"
    if [[ "$(jq -r '.invalid // false' <<<"$res")" == true ]]; then
        log_warn "the resources declared by $ref are malformed: not covered"
        res="$(jq -c 'del(.invalid)' <<<"$res")"
    fi
    printf '%s\n' "$res"
}

# The arithmetic, one jq program. Arguments: $sized (the models llmfit sized, each with the engine
# it was asked for, null when none), $unsized (the names it could not size), $comps (the entries of
# plan_component), $cores (the vCPU as given, or ""), $modelsnamed (a model was named) and the two
# constants of the system. See docs/spec-model-fit.md#declared-resources for each rule.
# shellcheck disable=SC2016
readonly PLAN_JQ='
def r2: . * 100 | round / 100;
def tkey: gsub("-"; "_");
def sum: add // 0;
def max0: max // 0;
def engs: [$comps[] | select(.type == "engine")];
# the engine a model is sized on: the one it names, else the only engine named, else none (generic)
def eff($m): $m.engine // (if (engs | length) == 1 then engs[0].name else null end);
def groups:
  if (engs | length) > 0 then
    [engs[] | . as $e | {name: .name, generic: false, per_model: (.per_model // false), gpu: (.gpu // null),
       ram: (if .declared then .ram_gb else 0 end), disk: (if .declared then .disk_gb else 0 end),
       models: [$sized[] | select(eff(.) == $e.name)]}]
  elif ($sized | length) > 0 then
    [{name: null, generic: true, per_model: false, gpu: null, ram: 1, disk: 0, models: $sized}]
  else [] end;
def ram_of($g): if $g.generic then 1 elif $g.per_model then $g.ram * ($g.models | length) else $g.ram end;
def mem($g; $q; $f): [$g.models[] | .[$q][$f]] | if $g.per_model then sum else max0 end;
def rule($g): $g.gpu // {utilization: 0.9, fixed_gb: 1};
def gpu_fig($g; $q): rule($g) as $r
  | if ($g.models | length) == 0 then 0
    elif $g.per_model then [$g.models[] | .[$q].gpu_gb / $r.utilization + $r.fixed_gb] | sum
    else (([$g.models[] | .[$q].gpu_gb] | max) / $r.utilization + $r.fixed_gb) end;
def basis($g): rule($g) as $r
  | "model / \($r.utilization), \($r.fixed_gb) for the CUDA context"
    + (if $g.per_model then ", each model, summed" else "" end)
    + (if $g.generic then " (generic engine, none declared)" elif $g.gpu == null then " (generic GPU rule, \($g.name) declares none)" else "" end);
def typesum($f; $t): [$comps[] | select(.type == $t and .declared) | .[$f]] | sum;
def other_types: [$comps[] | .type | select(. != "engine" and . != "chat-interface")] | unique;
def parts($sys; $eng; $f):
  ({system: $sys, engine: $eng, chat_interface: typesum($f; "chat-interface")}
   + ([other_types[] as $t | {key: ($t | tkey), value: typesum($f; $t)}] | from_entries))
  | map_values(r2);
def total($mp; $model): (($mp | to_entries | map(.value) | sum) + $model) | ceil;
def part($model; $total): {model_gb: ($model | r2), margin_gb: (($total - $model) | r2), total_gb: $total};
def quant($q):
  groups as $gs
  | ($gs | map(mem(.; $q; "cpu_gb")) | max0) as $cpu
  | ($gs | map(mem(.; $q; "gpu_gb")) | max0) as $gpum
  | ($gs | map({g: ., fig: gpu_fig(.; $q)}) | max_by(.fig)) as $top
  | ($sized | map(.[$q].disk_gb) | sum) as $disk
  | parts($sys_ram; ($gs | map(ram_of(.)) | sum); "ram_gb") as $rp
  | parts($sys_disk; ($gs | map(.disk) | sum); "disk_gb") as $dp
  | total($rp; $cpu) as $ram
  | total($rp; 0) as $gpuram
  | (($top.fig // 0) | ceil) as $vram
  | total($dp; $disk) as $dtotal
  | {quants: ($sized | map(.[$q].quant) | unique),
     ram_no_gpu: (part($cpu; $ram) + {total_mb: ($ram * 1024), margin_parts: $rp}),
     gpu_memory: (part($gpum; $vram) + {margin_basis: basis($top.g)}),
     gpu_ram: (part(0; $gpuram) + {total_mb: ($gpuram * 1024), margin_parts: $rp}),
     disk: (part($disk; $dtotal) + {margin_parts: $dp})};
def stack:
  groups as $gs
  | parts($sys_ram; ($gs | map(ram_of(.)) | sum); "ram_gb") as $rp
  | parts($sys_disk; ($gs | map(.disk) | sum); "disk_gb") as $dp
  | total($rp; 0) as $ram
  | total($dp; 0) as $disk
  | {ram_no_gpu: (part(0; $ram) + {total_mb: ($ram * 1024), margin_parts: $rp}),
     disk: (part(0; $disk) + {margin_parts: $dp}),
     models_included: (if (engs | length) > 0 then false else null end)};
{context: ($sized | map(.context) | map(select(. != null)) | first // null),
 vcpu: (if $cores == "" then null else ($cores | tonumber) end),
 chat_interface: ([$comps[] | select(.type == "chat-interface")] | length > 0),
 components: ($comps | map({type, name, declared} + (if .declared then {ram_gb, disk_gb, source} else {} end))),
 undeclared: ([$comps[] | select(.declared | not) | "\(.type)/\(.name)"]
              + (if (engs | length) == 0 and ($sized | length) > 0 then ["engine (generic)"] else [] end)),
 models: $sized,
 unsized: $unsized,
 quantisations: (if ($sized | length) == 0 then null else {best: quant("best"), default: quant("default")} end),
 stack: (if $modelsnamed then null else stack end)}'

cmd_plan() {
    local bin m n=0 total=0 out doc sized='[]' unsized='[]' comps='[]' ref typed engine entry
    local -a refs=() engines=() names=() meng=()
    local -A seen=()
    # The components of the VM; --chat-interface is the shorthand of one of them.
    for ref in "${PLAN_COMPONENTS[@]}" $( ((CHAT_INTERFACE)) && printf '%s' chat-interface/libre-chat); do
        [[ -z "${seen[$ref]:-}" ]] || continue
        seen[$ref]=1
        refs+=("$ref")
        [[ "${ref%%/*}" != engine ]] || engines+=("${ref#*/}")
    done
    ((${#POSITIONAL[@]} + ${#refs[@]})) || die "$EXIT_USAGE" "plan needs at least one model name or one --component"
    # A model is <model> or <model>@<engine>, the engine being one of the components named.
    for m in "${POSITIONAL[@]}"; do
        if [[ "$m" == *@* ]]; then
            typed="${m%%@*}"
            engine="${m#*@}"
            [[ -n "$typed" && -n "$engine" ]] || die "$EXIT_USAGE" "'$m': a model and an engine are expected around the @"
            [[ " ${engines[*]:-} " == *" $engine "* ]] || die "$EXIT_USAGE" "model $typed names the engine '$engine', which is not an engine/<name> of --component (declared: ${engines[*]:-none})"
        else
            typed="$m"
            engine=""
            ((${#engines[@]} <= 1)) || die "$EXIT_USAGE" "model $m needs @<engine>: several engines are named (${engines[*]})"
        fi
        names+=("$typed")
        meng+=("$engine")
    done
    for ref in "${refs[@]}"; do
        entry="$(plan_component "$ref")"
        comps="$(jq -c --argjson e "$entry" '. + [$e]' <<<"$comps")"
    done
    if ((${#names[@]})); then
        require_installed
        bin="$(llmfit_bin)"
        total=${#names[@]}
        for i in "${!names[@]}"; do
            m="${names[$i]}"
            n=$((n + 1))
            # llmfit takes several seconds per model: say what is going on.
            log_info "sizing $m with llmfit ($n/$total), a few seconds..."
            if out="$(size_model "$bin" "$m" quiet)" &&
                jq -e '[.best.cpu_gb, .best.gpu_gb, .best.disk_gb, .default.cpu_gb, .default.gpu_gb, .default.disk_gb] | all(. != null)' <<<"$out" >/dev/null 2>&1; then
                sized="$(jq -c --arg t "$m" --arg e "${meng[$i]}" --argjson o "$out" '. + [$o + {typed: $t, engine: (if $e == "" then null else $e end)}]' <<<"$sized")"
            else
                unsized="$(jq -c --arg t "$m" '. + [$t]' <<<"$unsized")"
            fi
        done
    fi
    doc="$(jq -n --argjson sized "$sized" --argjson unsized "$unsized" --argjson comps "$comps" --arg cores "$PLAN_CORES" \
        --argjson modelsnamed "$( ((${#names[@]})) && printf true || printf false)" \
        --argjson sys_ram "$PLAN_SYSTEM_RAM_GB" --argjson sys_disk "$PLAN_SYSTEM_DISK_GB" "$PLAN_JQ")"
    # The file comes before the print: a write that fails is reported before anything is shown,
    # and it is written aside then renamed, so that no reader sees half a document.
    if [[ -n "$PLAN_JSON_FILE" ]]; then
        local tmp="$PLAN_JSON_FILE.tmp.$$"
        if ! { printf '%s\n' "$doc" >"$tmp" && mv -f "$tmp" "$PLAN_JSON_FILE"; } 2>/dev/null; then
            rm -f "$tmp"
            die "$EXIT_ERROR" "cannot write $PLAN_JSON_FILE"
        fi
    fi
    if wants_json; then
        printf '%s\n' "$doc"
    else
        render_plan "$doc"
    fi
}

# render_plan <document>: the text of plan, for a person. The margin is always shown as estimated,
# with what it is made of and how reliable each part is, never as a total that looks measured.
# shellcheck disable=SC2016
readonly PLAN_TEXT_JQ='
def n: . * 100 | round / 100;
def rank: {guess: 0, vendor: 1, measured: 2};
def least($s): $s | min_by(rank[.]);
def source_of($k): ([.components[] | select((.type | gsub("-"; "_")) == $k and .declared) | .source]) as $s
  | if $k == "system" then "constant" elif ($s | length) > 0 then least($s) elif $k == "engine" then "generic" else "guess" end;
def parts($mp): . as $d | $mp | to_entries | map(select(.value > 0) | .key as $k | "\(.value) \($k | gsub("_"; " ")) (\($d | source_of($k)))") | join(", ");
def sources: [.components[] | select(.declared) | .source];
def reliability: if (sources | length) > 0 then "  the margin is as reliable as its least reliable part: \(least(sources))" else empty end;
def uncovered: if (.undeclared | length) > 0 then "  not covered: \(.undeclared | join(", ")), the margin is incomplete" else empty end;
. as $d
| if .stack != null then
    "\nVM with no model: RAM \(.stack.ram_no_gpu.total_gb) GB, disk \(.stack.disk.total_gb) GB, estimated from the components",
    "  RAM: \(.stack.ram_no_gpu.total_gb) GB (\(.stack.ram_no_gpu.total_mb) MB) = \(.stack.ram_no_gpu.margin_gb) estimated margin (\($d | parts($d.stack.ram_no_gpu.margin_parts)))",
    "  disk: \(.stack.disk.total_gb) GB = \(.stack.disk.margin_gb) estimated (\($d | parts($d.stack.disk.margin_parts)))",
    (if .stack.models_included == false then "  GPU memory: not sized, no model" else empty end),
    "  vCPU: \(if .vcpu != null then .vcpu else "not sized" end)",
    reliability, uncovered,
    (if .stack.models_included == false then "  models not included: add the memory, GPU memory and disk of each model you will install on this VM" else empty end)
  elif .quantisations == null then "\nRecommended VM:"
  else "\nRecommended VM, from llmfit (context of \(.context // "?") tokens) plus an ESTIMATED margin, an early opinion:",
    (.models[] | "  \(.typed): best \(.best.quant) \(.best.cpu_gb | n) GB, default \(.default.quant) \(.default.cpu_gb | n) GB, disk \(.best.disk_gb | n) or \(.default.disk_gb | n) GB\(if .moe then " (mixture of experts, figure less reliable)" else "" end)"),
    "  vCPU: \(if .vcpu != null then .vcpu else "not sized by llmfit" end)",
    (["best", "default"][] as $q | .quantisations[$q] as $x
      | "  with the \($q) quantisation (\($x.quants | join(", "))):",
        "    VM without GPU: RAM \($x.ram_no_gpu.total_gb) GB (\($x.ram_no_gpu.total_mb) MB) = \($x.ram_no_gpu.model_gb) model + \($x.ram_no_gpu.margin_gb) estimated margin (\($d | parts($x.ram_no_gpu.margin_parts)))",
        "    VM with a GPU:  GPU memory \($x.gpu_memory.total_gb) GB = \($x.gpu_memory.model_gb) model + \($x.gpu_memory.margin_gb) estimated margin (\($x.gpu_memory.margin_basis)); RAM \($x.gpu_ram.total_gb) GB (\($x.gpu_ram.total_mb) MB), estimated (\($d | parts($x.gpu_ram.margin_parts)))",
        "    disk: \($x.disk.total_gb) GB = \($x.disk.model_gb) models + \($x.disk.margin_gb) estimated (\($d | parts($x.disk.margin_parts)))"),
    reliability, uncovered
  end,
  (.unsized[] | "  \(.): not estimated (llmfit does not know it), the recommendation does not cover it")'

render_plan() {
    jq -r "$PLAN_TEXT_JQ" <<<"$1"
}

# --- main -------------------------------------------------------------------------------

main() {
    parse_args "$@"
    local -a given=("$@")
    [[ "${given[0]:-}" != check-options ]] || given=("${given[@]:1}")
    rename_version_option "${given[@]}"
    check_command_line "${RENAMED[@]}"
    if wants_help; then
        usage
        return 0
    fi
    if wants_version; then
        printf '%s\n' "$SCRIPT_VERSION"
        return 0
    fi
    case " $ACTIONS " in
    *" $ACTION "*) ;;
    *) die "$EXIT_USAGE" "unknown action '$ACTION' (expected: $ACTIONS)" ;;
    esac
    ((!CHECK_ONLY)) || return 0
    if [[ "$ACTION" == describe ]]; then
        describe
        return 0
    fi
    # llmfit records no option: --keep-options is accepted by install and changes nothing
    [[ "$ACTION" == install ]] || reject_keep_options
    resolve_options
    case "$ACTION" in
    install) cmd_install ;;
    uninstall) cmd_uninstall ;;
    status) cmd_status ;;
    suggest) cmd_suggest ;;
    check) cmd_check ;;
    size) cmd_size ;;
    plan) cmd_plan ;;
    esac
}

main "$@"
