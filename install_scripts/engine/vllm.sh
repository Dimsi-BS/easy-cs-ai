#!/usr/bin/env bash
# vLLM install script, see docs/spec-script-contract.md, docs/decision-vllm-install.md
# and search/vllm.md.
#
#   vllm.sh <action> [options]
#   actions: install uninstall status describe add-model remove-model list-models
#
# vLLM serves one model per process: `install` puts the software on the machine
# (a Python virtual environment) and a systemd template unit, and starts nothing;
# `add-model` creates and starts one instance (vllm@<slug>.service) per model.
set -euo pipefail

readonly NAME=vllm
readonly TYPE=engine
readonly SCRIPT_VERSION=0.1.0
readonly TEMPLATE_UNIT=vllm@.service
readonly DEFAULT_VERSION=0.11.0
readonly HEALTH_TIMEOUT=600
readonly DEFAULT_BASE_PORT=8001
readonly DEFAULT_GPU_PERCENT=90
# The share of the GPU memory that all the instances together may ask for.
readonly GPU_PERCENT_BUDGET=95
# Python versions the pinned wheel supports (to check again when DEFAULT_VERSION changes).
readonly PYTHON_MIN_MINOR=9
readonly PYTHON_MAX_MINOR=12
readonly VENV=/opt/vllm
readonly DATA_DIR=/var/lib/vllm
readonly ACTIONS="install uninstall status describe add-model remove-model list-models"

LIB_DIR="${EASY_CS_AI_LIB:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd)}"
readonly LIB_DIR
readonly TEMPLATE_DIR="$LIB_DIR/../templates/vllm"
# shellcheck source=../lib/common.sh
source "$LIB_DIR/common.sh"

# The directory of the environment files of the instances, next to the other
# easy-cs-ai configuration. Logical path: root_path applies EASY_CS_AI_ROOT.
ENV_DIR="${EASY_CS_AI_CONFIG_DIR:-/etc/easy-cs-ai}/vllm"
readonly ENV_DIR

ACTION="" FORCE=0 PURGE=0 MAKE_DEFAULT=0
POSITIONAL=()
GPU_PERCENT="" MAX_MODEL_LEN=""

usage() {
    cat <<EOF
Usage: vllm.sh <action> [options]

Actions: $ACTIONS

Options:
  --method <venv|docker>  how vLLM is installed (default venv; docker is not implemented yet)
  --bind <address>        listening address of the instances (default 127.0.0.1, EASY_CS_AI_VLLM_BIND)
  --base-port <n>         first port of the instances (default $DEFAULT_BASE_PORT, EASY_CS_AI_VLLM_BASE_PORT)
  --version <x.y.z>       vLLM version (default $DEFAULT_VERSION, EASY_CS_AI_VLLM_VERSION)
  --health-timeout <s>    add-model: seconds to wait for an instance (default $HEALTH_TIMEOUT)
  --lock-timeout <s>      wait for a busy component lock instead of failing
  --gpu-memory-percent <n>  add-model: share of the GPU memory of the instance (default $DEFAULT_GPU_PERCENT)
  --max-model-len <n>     add-model: context length of the instance (default: the model's own)
  --default               install: make vLLM the default engine
  --force                 uninstall: even if another component requires it
  --purge                 uninstall: also remove the model files and the vllm user
  --keep-options          install: an option not given keeps its recorded value instead of its default
  --help --version --verbose --dry-run --json
EOF
}

# --- Options ------------------------------------------------------------------

# See ollama.sh: --version followed by a value is the component version.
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
    install) allowed="--dry-run --default --keep-options --lock-timeout --health-timeout --component-version --method --bind --base-port" ;;
    uninstall) allowed="--dry-run --purge --force --lock-timeout" ;;
    add-model) allowed="--dry-run --lock-timeout --health-timeout --gpu-memory-percent --max-model-len" ;;
    remove-model) allowed="--dry-run --lock-timeout" ;;
    esac
    case "$ACTION" in
    add-model) max=1 ;;
    remove-model) max=1 ;;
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
        --method | --bind | --base-port | --health-timeout | --lock-timeout | --component-version)
            [[ $# -gt 0 ]] || die "$EXIT_USAGE" "$opt needs a value"
            value="$1"
            shift
            opt="${opt#--}"
            set_option "$NAME" "${opt#component-}" "$value"
            ;;
        --method=* | --bind=* | --base-port=* | --health-timeout=* | --lock-timeout=*)
            value="${opt#*=}"
            opt="${opt%%=*}"
            set_option "$NAME" "${opt#--}" "$value"
            ;;
        --gpu-memory-percent | --max-model-len)
            [[ $# -gt 0 ]] || die "$EXIT_USAGE" "$opt needs a value"
            set_instance_option "$opt" "$1"
            shift
            ;;
        --gpu-memory-percent=* | --max-model-len=*)
            set_instance_option "${opt%%=*}" "${opt#*=}"
            ;;
        --default) MAKE_DEFAULT=1 ;;
        --force) FORCE=1 ;;
        --purge) PURGE=1 ;;
        -*) die "$EXIT_USAGE" "unknown option: $opt" ;;
        *) POSITIONAL+=("$opt") ;;
        esac
    done
}

# set_instance_option <option> <value>: the options of one instance (add-model).
set_instance_option() {
    local opt="$1" value="$2"
    case "$opt" in
    --gpu-memory-percent)
        if [[ ! "$value" =~ ^[0-9]+$ ]] || ((value < 5 || value > 95)); then
            die "$EXIT_USAGE" "invalid --gpu-memory-percent '$value' (5 to 95 expected)"
        fi
        GPU_PERCENT="$value"
        ;;
    --max-model-len)
        if [[ ! "$value" =~ ^[0-9]+$ ]] || ((value < 128)); then
            die "$EXIT_USAGE" "invalid --max-model-len '$value' (at least 128 expected)"
        fi
        MAX_MODEL_LEN="$value"
        ;;
    esac
}

resolve_options() {
    set_option_default "$NAME" method venv
    set_option_default "$NAME" bind 127.0.0.1
    set_option_default "$NAME" base-port "$DEFAULT_BASE_PORT"
    set_option_default "$NAME" version "$DEFAULT_VERSION"
    set_option_default "$NAME" health-timeout "$HEALTH_TIMEOUT"
    METHOD="$(get_option "$NAME" method)"
    BIND="$(get_option "$NAME" bind)"
    BASE_PORT="$(get_option "$NAME" base-port)"
    VERSION="$(get_option "$NAME" version)"
    HEALTH="$(get_option "$NAME" health-timeout)"
    case "$METHOD" in
    venv) ;;
    docker) die "$EXIT_USAGE" "method 'docker' is not implemented yet, use 'venv'" ;;
    *) die "$EXIT_USAGE" "invalid method '$METHOD' (venv or docker)" ;;
    esac
    if [[ ! "$BASE_PORT" =~ ^[0-9]+$ ]] || ((BASE_PORT < 1 || BASE_PORT > 65535)); then
        die "$EXIT_USAGE" "invalid base port '$BASE_PORT'"
    fi
    if [[ ! "$BIND" =~ ^[A-Za-z0-9.:-]+$ ]]; then
        die "$EXIT_USAGE" "invalid bind address '$BIND'"
    fi
    if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-.][0-9A-Za-z]+)*$ ]]; then
        die "$EXIT_USAGE" "invalid version '$VERSION'"
    fi
    if [[ ! "$HEALTH" =~ ^[0-9]+$ ]]; then
        die "$EXIT_USAGE" "invalid health timeout '$HEALTH'"
    fi
}

# client_host: address to reach an instance (a wildcard bind is reached locally).
client_host() {
    case "$1" in
    0.0.0.0 | "::" | "[::]") printf '127.0.0.1\n' ;;
    *) printf '%s\n' "$1" ;;
    esac
}

# models_urls: from a JSON array of { name, port } on stdin, the `urls` of the state: one local address
# per model, since each instance has a port of its own (an engine with no model has none).
models_urls() {
    local name port
    while IFS=$'\t' read -r name port; do
        url_entry "http://$(client_host "$BIND"):$port" "$name"
    done < <(jq -r '.[] | [.name, .port] | @tsv') | jq -sc .
}

# adopt_recorded_params: for actions on an installed engine, use the parameters
# recorded at install unless the caller gave others.
adopt_recorded_params() {
    local json
    if json="$(state_read "$NAME")"; then
        set_option_default "$NAME" method "$(jq -r '.params.method // empty' <<<"$json")"
        set_option_default "$NAME" bind "$(jq -r '.params.bind // empty' <<<"$json")"
        set_option_default "$NAME" base-port "$(jq -r '.params."base-port" // empty' <<<"$json")"
    fi
}

# --- describe -------------------------------------------------------------------

describe() {
    _require_jq
    jq -n --arg sv "$SCRIPT_VERSION" --arg cv "$DEFAULT_VERSION" --argjson ht "$HEALTH_TIMEOUT" \
        --argjson bp "$DEFAULT_BASE_PORT" --argjson gp "$DEFAULT_GPU_PERCENT" \
        --arg actions "$ACTIONS" '{
        schema_version: 1, name: "vllm", type: "engine", script_version: $sv,
        component_version: $cv, requires: [], provides: ["openai-api"],
        platforms: ["debian", "ubuntu"], health_timeout: $ht,
        service: { units: [], per_model: true, stop_on_disable: false },
        resources: { ram_gb: 4, disk_gb: 15, per_model: true, gpu: { utilization: 0.9, fixed_gb: 2 }, source: "guess", basis: "One process per model that holds the model in the GPU and some host memory; the disk is the Python environment with PyTorch and CUDA, several GB, to measure" },
        options: [
          { name: "method", env: "EASY_CS_AI_VLLM_METHOD", default: "venv", secret: false, type: "enum", values: ["venv", "docker"], description: "How vLLM is installed (docker is not implemented yet)" },
          { name: "bind", env: "EASY_CS_AI_VLLM_BIND", default: "127.0.0.1", secret: false, description: "Listening address of the instances" },
          { name: "base-port", env: "EASY_CS_AI_VLLM_BASE_PORT", default: ($bp | tostring), secret: false, type: "integer", min: 1, max: 65535, description: "First port of the instances, the next free one is given to each model" },
          { name: "version", env: "EASY_CS_AI_VLLM_VERSION", default: $cv, secret: false, description: "vLLM version to install" },
          { name: "health-timeout", env: "EASY_CS_AI_VLLM_HEALTH_TIMEOUT", default: ($ht | tostring), secret: false, type: "integer", min: 0, description: "Seconds to wait for an instance after its start (model download and load included)" },
          { name: "lock-timeout", env: "EASY_CS_AI_VLLM_LOCK_TIMEOUT", default: "0", secret: false, type: "integer", min: 0, description: "Seconds to wait for a busy component lock" }
        ],
        action_options: {
          "add-model": [
            { name: "gpu-memory-percent", type: "integer", min: 5, max: 95, default: ($gp | tostring), description: "Share of the GPU memory of this instance, in percent; the instances of the engine together may not ask for more than 95" },
            { name: "max-model-len", type: "integer", min: 128, description: "Context length of the instance, to fit a long-context model in less GPU memory (default: the model own)" }
          ]
        },
        actions: ($actions | split(" "))
      }'
}

# --- Helpers ----------------------------------------------------------------------

# run_logged <action> <command…>: journal start and end around a changing action.
run_logged() {
    local action="$1" start=$SECONDS rc=0
    shift
    log_event "$NAME $action start version=$VERSION params=method=$METHOD,bind=$BIND,base-port=$BASE_PORT"
    ("$@") || rc=$?
    log_event "$NAME $action end exit=$rc duration=$((SECONDS - start))s"
    return "$rc"
}

unit_active() {
    ! is_test_root && systemctl is-active --quiet "$1"
}

# check_free <path> <megabytes>
check_free() {
    local free
    free="$(df -Pm "$1" | awk 'NR==2 {print $4}')"
    if ((free < $2)); then
        die "$EXIT_PRECONDITION" "not enough disk space on $1: ${free} MB free, $2 MB needed"
    fi
}

recorded_version() { state_read "$NAME" 2>/dev/null | jq -r '.version // empty' || true; }

# nvidia_smi / python: the programs checked by the preflight. In test mode they are
# checked only when the tests point these variables at a fake one.
nvidia_smi_bin() { printf '%s\n' "${EASY_CS_AI_NVIDIA_SMI:-nvidia-smi}"; }
python_bin() { printf '%s\n' "${EASY_CS_AI_PYTHON:-python3}"; }

check_gpu() {
    if is_test_root && [[ -z "${EASY_CS_AI_NVIDIA_SMI:-}" ]]; then
        return 0
    fi
    if ! "$(nvidia_smi_bin)" -L >/dev/null 2>&1; then
        die "$EXIT_UNSUPPORTED" "no NVIDIA GPU answers to nvidia-smi: vLLM needs a GPU and its driver, which this project does not install"
    fi
}

check_python() {
    if is_test_root && [[ -z "${EASY_CS_AI_PYTHON:-}" ]]; then
        return 0
    fi
    local version minor
    if ! version="$("$(python_bin)" -c 'import sys; print("%d.%d" % sys.version_info[:2])' 2>/dev/null)"; then
        die "$EXIT_UNSUPPORTED" "python3 is not available: vLLM needs Python 3.$PYTHON_MIN_MINOR to 3.$PYTHON_MAX_MINOR"
    fi
    minor="${version#3.}"
    if [[ "$version" != 3.* || ! "$minor" =~ ^[0-9]+$ ]] || ((minor < PYTHON_MIN_MINOR || minor > PYTHON_MAX_MINOR)); then
        die "$EXIT_UNSUPPORTED" "Python $version is not supported by vLLM $VERSION: 3.$PYTHON_MIN_MINOR to 3.$PYTHON_MAX_MINOR expected"
    fi
}

# port_in_use <port>
port_in_use() {
    command -v ss >/dev/null 2>&1 && [[ -n "$(ss -H -ltn "sport = :$1" 2>/dev/null)" ]]
}

# instance_of <model>: the name of the instance (the systemd instance of vllm@).
instance_of() {
    local s
    s="$(tr '[:upper:]' '[:lower:]' <<<"$1" | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')"
    [[ -n "$s" ]] || die "$EXIT_USAGE" "no usable instance name for model '$1'"
    printf '%s\n' "$s"
}

unit_of() { printf 'vllm@%s.service\n' "$(instance_of "$1")"; }

remove_path() {
    local path="$1"
    if [[ "$path" != /?* || "$path" == *..* ]]; then
        log_warn "ignoring suspicious path in state: $path"
        return 0
    fi
    rm -rf "$(root_path "$path")"
}

# --- install ----------------------------------------------------------------------

preflight() {
    require_root
    require_platform
    _require_jq
    check_gpu
    check_python
    if is_test_root; then
        return 0
    fi
    check_free /opt 12288
    check_free /var/tmp 2048
}

# lock_file: the requirements with hashes shipped for this version, when there is one.
lock_file() { printf '%s/requirements-%s.txt\n' "$TEMPLATE_DIR" "$VERSION"; }

install_software() {
    if is_test_root; then
        log_info "(test mode) would create $VENV and install vLLM $VERSION in it"
        return 0
    fi
    apt_install python3-venv python3-pip ca-certificates
    track_file "$VENV"
    [[ -x "$VENV/bin/python" ]] || "$(python_bin)" -m venv "$VENV" >&2 || die "$EXIT_ERROR" "could not create the Python environment $VENV"
    if [[ -r "$(lock_file)" ]]; then
        log_info "installing vLLM $VERSION from its lock file"
        "$VENV/bin/pip" install --no-cache-dir --require-hashes -r "$(lock_file)" >&2 ||
            die "$EXIT_NETWORK" "pip install of vLLM $VERSION failed"
    else
        log_warn "no lock file for vLLM $VERSION: its dependencies are resolved now, two installs may differ"
        "$VENV/bin/pip" install --no-cache-dir "vllm==$VERSION" >&2 ||
            die "$EXIT_NETWORK" "pip install of vLLM $VERSION failed"
    fi
}

ensure_user() {
    if is_test_root; then
        log_info "(test mode) would create the vllm user"
        return 0
    fi
    track_data_dir "$DATA_DIR"
    if ! id vllm >/dev/null 2>&1; then
        useradd -r -s /usr/sbin/nologin -U -m -d "$DATA_DIR" vllm >&2
    fi
    local group
    for group in video render; do
        if getent group "$group" >/dev/null 2>&1; then
            usermod -aG "$group" vllm >&2
        fi
    done
    mkdir -p "$DATA_DIR/huggingface"
    chown -R vllm:vllm "$DATA_DIR"
}

record_state() {
    local json files dirs
    files="$( (pending_read "$NAME"; state_read "$NAME" 2>/dev/null || true) |
        jq -sc '[.[] | (.files // [])[]] + ["/etc/systemd/system/'"$TEMPLATE_UNIT"'", "'"$ENV_DIR"'"] | unique')"
    dirs="$( (pending_read "$NAME"; state_read "$NAME" 2>/dev/null || true) |
        jq -sc '[.[] | (.data_dirs // [])[]] + ["'"$DATA_DIR"'"] | unique')"
    json="$(jq -n --arg v "$VERSION" --arg sv "$SCRIPT_VERSION" --arg method "$METHOD" --arg bind "$BIND" \
        --arg bp "$BASE_PORT" --argjson files "$files" --argjson dirs "$dirs" --argjson default "$MAKE_DEFAULT" '{
        name: "vllm", type: "engine", version: $v, script_version: $sv,
        params: { method: $method, bind: $bind, "base-port": $bp },
        requires: [], files: $files, data_dirs: $dirs, secrets: []
      } + (if $default == 1 then { default: true } else {} end)')"
    if ! state_read "$NAME" >/dev/null 2>&1; then
        json="$(jq '. + { models: [] }' <<<"$json")"
    fi
    state_write "$NAME" "$json"
}

do_install() {
    local changed=0 rc=0 unit
    pending_begin "$TYPE" "$NAME"
    if [[ "$(recorded_version)" != "$VERSION" ]] || { ! is_test_root && [[ ! -x "$VENV/bin/vllm" ]]; }; then
        changed=1
        install_software
    fi
    ensure_user
    VLLM_VENV="$VENV" VLLM_DATA_DIR="$DATA_DIR" VLLM_ENV_DIR="$ENV_DIR" DOLLAR='$' \
        render_template "$TEMPLATE_DIR/$TEMPLATE_UNIT" "/etc/systemd/system/$TEMPLATE_UNIT" 0644 root:root || rc=$?
    if ((rc == 0)); then
        changed=1
    elif ((rc != 10)); then
        exit "$rc"
    fi
    mkdir -p "$(root_path "$ENV_DIR")"
    track_file "$ENV_DIR"
    _systemctl daemon-reload
    if ((changed)); then
        # the instances run the new software or the new unit only after a restart
        while IFS= read -r unit; do
            [[ -n "$unit" ]] && unit_active "$unit" && systemd_restart "$unit"
        done < <(state_read "$NAME" 2>/dev/null | jq -r '(.models // [])[].unit // empty' || true)
    else
        log_info "already installed, nothing to change"
    fi
    # no start and no health check: vLLM cannot run without a model (add-model)
    record_state
    if ((MAKE_DEFAULT)); then
        defaults_set "$TYPE" "$NAME"
    fi
    pending_remove "$NAME"
    log_info "vLLM $VERSION is installed, ready to receive a model (add-model)"
}

cmd_install() {
    preflight
    if is_dry_run; then
        log_info "dry run: would install vLLM $VERSION in $VENV (Python environment), create the vllm user," \
            "write /etc/systemd/system/$TEMPLATE_UNIT and record the state; no instance is started"
        return 0
    fi
    with_component_lock "$TYPE" "$NAME" install run_logged install do_install
}

# --- uninstall --------------------------------------------------------------------

do_uninstall() {
    local state="" pending="" other path unit
    state="$(state_read "$NAME" 2>/dev/null || true)"
    pending="$(pending_read "$NAME" 2>/dev/null || true)"
    if [[ -z "$state" && -z "$pending" ]]; then
        die "$EXIT_PRECONDITION" "$NAME is not installed"
    fi
    if ((!FORCE)); then
        # shellcheck disable=SC2119
        while read -r other; do
            [[ "$other" == "$NAME" || -z "$other" ]] && continue
            if state_read "$other" | jq -e --arg n "$NAME" '(.requires // []) | index($n)' >/dev/null; then
                die "$EXIT_PRECONDITION" "$other requires $NAME, uninstall it first or use --force"
            fi
        done < <(state_list)
    fi
    while IFS= read -r unit; do
        [[ -n "$unit" ]] && systemd_disable_now "$unit"
    done < <(jq -rs '[.[] | ((.models // [])[].unit // empty), ((.units // [])[])] | unique[]' <<<"$state $pending")
    while IFS= read -r path; do
        [[ -n "$path" ]] && remove_path "$path"
    done < <(jq -rs '[.[] | (.files // [])[]] | unique[]' <<<"$state $pending")
    remove_path "/etc/systemd/system/$TEMPLATE_UNIT"
    remove_path "$ENV_DIR"
    if ((PURGE)); then
        while IFS= read -r path; do
            [[ -n "$path" ]] && remove_path "$path"
        done < <(jq -rs '[.[] | (.data_dirs // [])[]] | unique[]' <<<"$state $pending")
        if ! is_test_root && id vllm >/dev/null 2>&1; then
            userdel vllm >&2 || log_warn "could not remove the vllm user"
        fi
    fi
    state_remove "$NAME"
    pending_remove "$NAME"
    _systemctl daemon-reload
    log_info "vLLM is uninstalled$( ((PURGE)) || printf ' (model files kept, use --purge to remove them)')"
}

cmd_uninstall() {
    require_root
    _require_jq
    if is_dry_run; then
        log_info "dry run: would stop every instance, remove the recorded files and the state"
        return 0
    fi
    with_component_lock "$TYPE" "$NAME" uninstall run_logged uninstall do_uninstall
}

# --- status -----------------------------------------------------------------------

# instance_healthy <port>
instance_healthy() {
    ! is_test_root && curl -fsS -o /dev/null --max-time 5 "http://$(client_host "$BIND"):$1/health" 2>/dev/null
}

cmd_status() {
    _require_jq
    local json installed=false running=false healthy=false version=null rc=0 models='[]' name unit port r h
    if json="$(state_read "$NAME")"; then
        installed=true
        version="$(jq '.version' <<<"$json")"
        running=true
        healthy=true
        while IFS=$'\t' read -r name unit port; do
            [[ -n "$name" ]] || continue
            r=false h=false
            unit_active "$unit" && r=true
            instance_healthy "$port" && h=true
            [[ "$r" == true ]] || running=false
            [[ "$h" == true ]] || healthy=false
            models="$(jq -c --arg n "$name" --argjson r "$r" --argjson h "$h" '. + [{ name: $n, running: $r, healthy: $h }]' <<<"$models")"
        done < <(jq -r '(.models // [])[] | [.name, .unit, .port] | @tsv' <<<"$json")
        [[ "$healthy" == true ]] || rc=$EXIT_VERIFY
    else
        rc=$EXIT_PRECONDITION
    fi
    jq -n --argjson i "$installed" --argjson r "$running" --argjson h "$healthy" --argjson v "$version" \
        --argjson m "$models" \
        '{ schema_version: 1, name: "vllm", installed: $i, running: $r, healthy: $h, version: $v, models: $m }'
    return "$rc"
}

# --- models -----------------------------------------------------------------------

require_installed() {
    state_read "$NAME" >/dev/null 2>&1 || die "$EXIT_PRECONDITION" "$NAME is not installed"
}

# HF names: <organisation>/<model>, or a bare name.
check_model_name() {
    if [[ -z "${1:-}" || ! "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ || "$1" == *..* ]]; then
        die "$EXIT_USAGE" "invalid or missing model name '${1:-}'"
    fi
}

cmd_list_models() {
    require_installed
    state_read "$NAME" | jq '[(.models // [])[] | { name, unit, port, added_at }]'
}

# next_port: the first port from the base that no recorded instance holds and nothing listens on.
next_port() {
    local port="$BASE_PORT" used
    used="$(state_read "$NAME" | jq -r '(.models // [])[].port // empty')"
    while :; do
        if ((port > 65535)); then
            die "$EXIT_PRECONDITION" "no free port from $BASE_PORT"
        fi
        if ! grep -qx "$port" <<<"$used" && ! port_in_use "$port"; then
            printf '%s\n' "$port"
            return 0
        fi
        port=$((port + 1))
    done
}

# write_env_file <instance> <model> <port> <gpu-percent> <max-model-len or empty>
write_env_file() {
    local dest tmp util extra=""
    dest="$(root_path "$ENV_DIR/$1.env")"
    util="$(printf '0.%02d' "$4")"
    [[ -n "$5" ]] && extra="--max-model-len $5"
    mkdir -p "${dest%/*}"
    tmp="$(mktemp "${dest%/*}/.${dest##*/}.XXXXXX")"
    {
        printf 'VLLM_MODEL=%s\n' "$2"
        printf 'VLLM_HOST=%s\n' "$BIND"
        printf 'VLLM_PORT=%s\n' "$3"
        printf 'VLLM_GPU_UTILIZATION=%s\n' "$util"
        printf 'VLLM_EXTRA_ARGS="%s"\n' "$extra"
    } >"$tmp"
    chmod 0644 "$tmp"
    mv -f "$tmp" "$dest"
}

do_add_model() {
    local model="$1" instance unit port percent asked other json urls
    instance="$(instance_of "$model")"
    unit="vllm@$instance.service"
    json="$(state_read "$NAME")"
    if jq -e --arg m "$model" '(.models // []) | any(.name == $m)' <<<"$json" >/dev/null; then
        log_info "model $model is already served, nothing to change"
        return 0
    fi
    other="$(jq -r --arg u "$unit" --arg m "$model" '(.models // [])[] | select(.unit == $u and .name != $m) | .name' <<<"$json" | head -n1)"
    if [[ -n "$other" ]]; then
        die "$EXIT_PRECONDITION" "model $model and $other give the same instance name '$instance'"
    fi
    percent="${GPU_PERCENT:-$DEFAULT_GPU_PERCENT}"
    asked="$(jq -r '[(.models // [])[] | (.options["gpu-memory-percent"] // 90)] | add // 0' <<<"$json")"
    if ((asked + percent > GPU_PERCENT_BUDGET)); then
        die "$EXIT_PRECONDITION" "the GPU memory of the instances would be ${asked}% + ${percent}%, more than ${GPU_PERCENT_BUDGET}%: give each model a smaller --gpu-memory-percent (remove the others first to change theirs)"
    fi
    port="$(next_port)"
    write_env_file "$instance" "$model" "$port" "$percent" "$MAX_MODEL_LEN"
    systemd_enable_now "$unit"
    if is_test_root; then
        log_info "(test mode) health check skipped"
    elif ! wait_for_http "http://$(client_host "$BIND"):$port/health" "$HEALTH" "$unit"; then
        journalctl -u "$unit" -n 20 --no-pager >&2 || true
        systemd_disable_now "$unit"
        rm -f "$(root_path "$ENV_DIR/$instance.env")"
        exit "$EXIT_VERIFY"
    fi
    urls="$(jq -c --arg m "$model" --argjson p "$port" '[(.models // [])[] | { name, port }] + [{ name: $m, port: $p }]' <<<"$json" | models_urls)"
    state_write "$NAME" "$(jq --arg m "$model" --arg d "$(_state_now)" --arg u "$unit" --argjson p "$port" \
        --argjson g "$percent" --arg l "$MAX_MODEL_LEN" --argjson urls "$urls" '{
        name: .name, type: .type, urls: $urls,
        models: ((.models // []) + [{
            name: $m, added_at: $d, exposed_via: null, linked_to: [], unit: $u, port: $p,
            options: ({ "gpu-memory-percent": $g } + (if $l == "" then {} else { "max-model-len": ($l | tonumber) } end))
        }])
      }' <<<"$json")"
    log_info "model $model is served on port $port (instance $unit)"
}

cmd_add_model() {
    check_model_name "${POSITIONAL[0]:-}"
    require_root
    require_installed
    if is_dry_run; then
        log_info "dry run: would start $(unit_of "${POSITIONAL[0]}") for ${POSITIONAL[0]} and wait up to ${HEALTH}s for it"
        return 0
    fi
    with_component_lock "$TYPE" "$NAME" add-model run_logged add-model do_add_model "${POSITIONAL[0]}"
}

do_remove_model() {
    local model="$1" json unit urls
    json="$(state_read "$NAME")"
    unit="$(jq -r --arg m "$model" '(.models // [])[] | select(.name == $m) | .unit' <<<"$json")"
    [[ -n "$unit" ]] || die "$EXIT_PRECONDITION" "model $model is not served by $NAME"
    systemd_disable_now "$unit"
    rm -f "$(root_path "$ENV_DIR/$(instance_of "$model").env")"
    urls="$(jq -c --arg m "$model" '[(.models // [])[] | select(.name != $m) | { name, port }]' <<<"$json" | models_urls)"
    state_write "$NAME" "$(jq --arg m "$model" --argjson urls "$urls" '{ name: .name, type: .type, urls: $urls, models: ((.models // []) | map(select(.name != $m))) }' <<<"$json")"
    log_info "model $model is removed (its files stay in $DATA_DIR until uninstall --purge)"
}

cmd_remove_model() {
    check_model_name "${POSITIONAL[0]:-}"
    require_root
    require_installed
    if is_dry_run; then
        log_info "dry run: would stop and remove the instance of ${POSITIONAL[0]}"
        return 0
    fi
    with_component_lock "$TYPE" "$NAME" remove-model run_logged remove-model do_remove_model "${POSITIONAL[0]}"
}

# --- main -------------------------------------------------------------------------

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
    if [[ "$ACTION" == install ]]; then
        options_reset_begin "$NAME" method bind base-port
    else
        reject_keep_options
        adopt_recorded_params
    fi
    resolve_options
    if [[ "$ACTION" == install ]]; then
        options_reset_end
    fi
    case "$ACTION" in
    install) cmd_install ;;
    uninstall) cmd_uninstall ;;
    status) cmd_status ;;
    list-models) cmd_list_models ;;
    add-model) cmd_add_model ;;
    remove-model) cmd_remove_model ;;
    esac
}

main "$@"
