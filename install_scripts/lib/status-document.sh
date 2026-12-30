#!/usr/bin/env bash
# Status document of a VM, see docs/spec-cloudstack.md#the-status-document.
#
#   status-document.sh generate [options]
#
# Prints (or writes, with --output) one JSON document with what is not secret about the VM: its
# components, its models with their use, the endpoints of its chat interfaces, its certificate and
# its system. The use of a model is counted from the access log of the proxy, per model location,
# so that no engine is modified. The document is refreshed by a timer (no daemon) and served by the
# proxy at /easy-cs-ai/status.json; that wiring is not in this script (see docs/spec-cloudstack.md,
# "Status document, what is written").
#
# This script does no input or output of its own beyond what it is given: the clock (--now), the
# access log, the state and the status of the components. It never reads the content of a request:
# the access log has no such content (see ACCESS LOG).
#
# ACCESS LOG
#   One line per request, fields separated by one space:
#       <epoch seconds with milliseconds> <HTTP status> <request time in seconds> <location>
#   for instance  `1760000000.123 200 1.250 ollama-llama3.2-3b`, the location being the first
#   segment of the path (the upstream of the model, `<engine>-<slug of the model>`), or `-`.
#   The nginx format that writes it is easy_cs_ai_status in docs/spec-cloudstack.md. A line that does
#   not have this shape is ignored, and so is a location that is not a model.
set -euo pipefail

readonly SCRIPT_VERSION=0.1.0
readonly SCHEMA_VERSION=1
readonly DEFAULT_ACCESS_LOG=/var/log/nginx/easy-cs-ai-status.log

LIB_DIR="${EASY_CS_AI_LIB:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
readonly LIB_DIR
# shellcheck source=common.sh
source "$LIB_DIR/common.sh"

ACTION="" ACCESS_LOG="" STATUS_FILE="" OUTPUT="" VM_NAME="" NOW="" PACKAGE_VERSION=""

usage() {
    cat <<EOF
Usage: status-document.sh generate [options]

Prints the status document of this VM (JSON, schema_version $SCHEMA_VERSION).

Options:
  --access-log <path>       access log of the proxy (default $DEFAULT_ACCESS_LOG;
                            EASY_CS_AI_STATUS_ACCESS_LOG); a missing log means no request
  --status-file <path>      output of 'easy-cs-ai status --json' (- for stdin); by default the command
                            named by EASY_CS_AI_BIN (default easy-cs-ai) is run
  --vm <name>               name of the VM (default: the host name)
  --package-version <v>     version of the package (default: EASY_CS_AI_CLI_VERSION, else 'unknown')
  --now <epoch>             the clock, in seconds (default: the system's); for tests and replays
  --output <path>           write the document there, atomically, instead of on stdout
  --help --version
EOF
}

parse_args() {
    check_repeated "" "$@"
    [[ $# -gt 0 ]] || {
        usage >&2
        exit "$EXIT_USAGE"
    }
    local opt
    while [[ $# -gt 0 ]]; do
        opt="$1"
        shift
        case "$opt" in
        --help)
            usage
            exit 0
            ;;
        --version)
            printf '%s\n' "$SCRIPT_VERSION"
            exit 0
            ;;
        --access-log | --status-file | --vm | --package-version | --now | --output)
            [[ $# -gt 0 ]] || die "$EXIT_USAGE" "$opt needs a value"
            set_arg "$opt" "$1"
            shift
            ;;
        --access-log=* | --status-file=* | --vm=* | --package-version=* | --now=* | --output=*)
            set_arg "${opt%%=*}" "${opt#*=}"
            ;;
        -*) die "$EXIT_USAGE" "unknown option: $opt" ;;
        *)
            [[ -z "$ACTION" ]] || die "$EXIT_USAGE" "unexpected argument: $opt"
            ACTION="$opt"
            ;;
        esac
    done
    [[ "$ACTION" == generate ]] || die "$EXIT_USAGE" "unknown action '${ACTION:-}' (expected: generate)"
}

set_arg() {
    case "$1" in
    --access-log) ACCESS_LOG="$2" ;;
    --status-file) STATUS_FILE="$2" ;;
    --vm) VM_NAME="$2" ;;
    --package-version) PACKAGE_VERSION="$2" ;;
    --now) NOW="$2" ;;
    --output) OUTPUT="$2" ;;
    esac
}

# --- Sources ---------------------------------------------------------------------

# component_status: the array of 'easy-cs-ai status --json', or [] when it cannot be had (the
# components are then listed from the state, with running and healthy unknown).
component_status() {
    local out=""
    if [[ -n "$STATUS_FILE" ]]; then
        out="$(read_text "$STATUS_FILE")"
    else
        out="$(timeout 60 "${EASY_CS_AI_BIN:-easy-cs-ai}" status --json 2>/dev/null)" || true
    fi
    if jq -e 'type == "array"' >/dev/null 2>&1 <<<"$out"; then
        printf '%s\n' "$out"
    else
        printf '[]\n'
    fi
}

read_text() {
    if [[ "$1" == - ]]; then cat; else cat "$1"; fi
}

# state_documents: every component file of the state as one JSON array (unreadable ones skipped).
state_documents() {
    local name json docs=()
    # shellcheck disable=SC2119
    for name in $(state_list); do
        json="$(state_read "$name" 2>/dev/null)" || continue
        docs+=("$json")
    done
    if ((${#docs[@]})); then printf '%s\n' "${docs[@]}" | jq -sc '.'; else printf '[]\n'; fi
}

# usage_counts: the use of each location of the access log, as an object keyed by location.
# Windows are 5 minutes, 1 hour and 24 hours before --now; an error is a status of 400 or more.
# Latency (median and 95th percentile, in ms, nearest rank) is over the last hour.
usage_counts() {
    local log="$1" now="$2"
    if [[ ! -r "$log" ]]; then
        printf '{}\n'
        return 0
    fi
    jq -nR --argjson now "$now" '
      def pct($p): sort as $s | if ($s | length) == 0 then null
        else $s[((($p * ($s | length)) | ceil) - 1) | if . < 0 then 0 else . end] end;
      def window($sec): map(select(.t > ($now - $sec) and .t <= $now));
      def stats($sec): window($sec) | {
        requests: length,
        errors: (map(select(.s >= 400)) | length)
      };
      [inputs
        | split(" ")
        | select(length == 4 and (.[0] | test("^[0-9]+(\\.[0-9]+)?$")) and (.[1] | test("^[0-9]{3}$"))
                 and (.[2] | test("^[0-9]+(\\.[0-9]+)?$")) and .[3] != "-")
        | {t: (.[0] | tonumber), s: (.[1] | tonumber), d: (.[2] | tonumber * 1000), l: .[3]}]
      | group_by(.l)
      | map({key: .[0].l, value: (. as $rows | {
          requests: {
            "5m": ($rows | stats(300) | .requests),
            "1h": ($rows | stats(3600) | .requests),
            "24h": ($rows | stats(86400) | .requests)
          },
          errors: {
            "5m": ($rows | stats(300) | .errors),
            "1h": ($rows | stats(3600) | .errors),
            "24h": ($rows | stats(86400) | .errors)
          },
          last_request_at: ($rows | map(.t) | max | floor | todate),
          latency_ms: (($rows | window(3600) | map(.d)) as $d
            | if ($d | length) == 0 then {median: null, p95: null}
              else {median: ($d | pct(0.5) | round), p95: ($d | pct(0.95) | round)} end)
        })})
      | from_entries' <"$log"
}

# certificate_info: names and expiry of the certificate the proxy serves, or null.
certificate_info() {
    local path="$1" cert names end
    [[ -n "$path" ]] || {
        printf 'null\n'
        return 0
    }
    cert="$(root_path "$path")"
    if [[ ! -r "$cert" ]] || ! command -v openssl >/dev/null 2>&1; then
        printf 'null\n'
        return 0
    fi
    end="$(openssl x509 -in "$cert" -noout -enddate 2>/dev/null | sed 's/^notAfter=//')" || end=""
    if [[ -z "$end" ]]; then
        printf 'null\n'
        return 0
    fi
    names="$(openssl x509 -in "$cert" -noout -ext subjectAltName 2>/dev/null |
        tr ',' '\n' | sed -n 's/^ *\(DNS\|IP Address\):\(.*\)$/\2/p' | jq -R . | jq -sc '.')" || names='[]'
    jq -nc --argjson names "${names:-[]}" --arg end "$end" --argjson now "$NOW" '
      ($end | strptime("%b %e %H:%M:%S %Y %Z") | mktime) as $exp
      | {names: $names, expires_at: ($exp | todate), expires_in_days: ((($exp - $now) / 86400) | floor)}'
}

# system_info <store-path>: free disk of the model store and the memory the VM sees.
system_info() {
    local store="$1" free_kb="" mem_total="" mem_avail="" meminfo
    meminfo="${EASY_CS_AI_MEMINFO:-/proc/meminfo}"
    [[ -d "$store" ]] || store="$(dirname "$store")"
    [[ -d "$store" ]] || store="$(root_path /)"
    free_kb="$(df -Pk "$store" 2>/dev/null | awk 'NR == 2 { print $4 }')" || free_kb=""
    if [[ -r "$meminfo" ]]; then
        mem_total="$(awk '/^MemTotal:/ { print $2 }' "$meminfo")"
        mem_avail="$(awk '/^MemAvailable:/ { print $2 }' "$meminfo")"
    fi
    jq -nc --arg f "$free_kb" --arg t "$mem_total" --arg a "$mem_avail" '
      def gb: if . == "" then null else ((tonumber / 1048576) * 100 | round / 100) end;
      {model_store_free_gb: ($f | gb), memory_total_gb: ($t | gb), memory_available_gb: ($a | gb)}'
}

# --- Document ---------------------------------------------------------------------

generate() {
    _require_jq
    local now usage status docs certificate system store vm
    now="${NOW:-$(date +%s)}"
    [[ "$now" =~ ^[0-9]+$ ]] || die "$EXIT_USAGE" "invalid --now '$now': a number of seconds is expected"
    NOW="$now"
    vm="${VM_NAME:-$(hostname 2>/dev/null || printf unknown)}"
    ACCESS_LOG="${ACCESS_LOG:-${EASY_CS_AI_STATUS_ACCESS_LOG:-$DEFAULT_ACCESS_LOG}}"
    # a log is read where the proxy writes it, so it follows EASY_CS_AI_ROOT like every other path
    local log="$ACCESS_LOG"
    [[ "$log" != /* ]] || log="$(root_path "$log")"
    PACKAGE_VERSION="${PACKAGE_VERSION:-${EASY_CS_AI_CLI_VERSION:-unknown}}"

    status="$(component_status)"
    docs="$(state_documents)"
    usage="$(usage_counts "$log" "$now")"
    certificate="$(certificate_info "$(jq -r '[.[] | select(.type == "proxy") | .listen.certificate // empty][0] // empty' <<<"$docs")")"
    store="$(jq -r '[.[] | select(.type == "engine") | (.data_dirs // [])[] | select(startswith("/"))][0] // "/"' <<<"$docs")"
    system="$(system_info "$(root_path "$store")")"

    jq -n --argjson now "$now" --arg vm "$vm" --arg pv "$PACKAGE_VERSION" --argjson sv "$SCHEMA_VERSION" \
        --argjson status "$status" --argjson docs "$docs" --argjson usage "$usage" \
        --argjson certificate "$certificate" --argjson system "$system" '
      def slug: ascii_downcase | gsub("[^a-z0-9.-]"; "-");
      def live($n): ([$status[] | select(.name == $n)][0]) // null;
      def none: {requests: {"5m": 0, "1h": 0, "24h": 0}, errors: {"5m": 0, "1h": 0, "24h": 0},
                 last_request_at: null, latency_ms: {median: null, p95: null}};
      {
        schema_version: $sv,
        vm: $vm,
        generated_at: ($now | todate),
        package_version: $pv,
        components: [$docs[] | . as $c | live($c.name) as $l | {
          name: $c.name, type: $c.type, version: ($c.version // null),
          running: $l.running, healthy: $l.healthy
        }] | sort_by(.type, .name),
        models: [$docs[] | select(.type == "engine") | . as $e | live($e.name) as $l
          | ($e.models // [])[] | . as $m | ($e.name + "-" + ($m.name | slug)) as $loc | {
            name: $m.name, engine: $e.name, served: $l.running,
            exposed_via: ($m.exposed_via // null), location: $loc
          } + (if $m.exposed_via == null then none else ($usage[$loc] // none) end)
        ] | sort_by(.engine, .name),
        endpoints: [$docs[] | select(.type == "chat-interface") | . as $c
          | ($c.endpoints // [])[] | {chat_interface: $c.name, name: .name, model: (.model // null), url: .url}]
          | sort_by(.chat_interface, .name),
        certificate: $certificate,
        system: $system
      }'
}

emit() {
    local doc dest tmp
    doc="$(generate)"
    if [[ -z "$OUTPUT" ]]; then
        printf '%s\n' "$doc"
        return 0
    fi
    dest="$OUTPUT"
    [[ "$dest" != /* ]] || dest="$(root_path "$dest")"
    mkdir -p "$(dirname "$dest")"
    tmp="$(mktemp "$(dirname "$dest")/.status.XXXXXX")"
    printf '%s\n' "$doc" >"$tmp"
    chmod 0644 "$tmp"
    mv -f "$tmp" "$dest"
}

parse_args "$@"
emit
