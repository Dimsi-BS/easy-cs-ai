# shellcheck shell=bash
# shellcheck disable=SC2034  # variables shared with the integrations
# shellcheck disable=SC2016  # the jq programs are in single quotes on purpose
# Common library of the integrations (`kvm`, `cloudstack`, ...), see docs/spec-integration-commands.md.
# Sourced by the subcommand of an integration (layer 3: it creates VMs and hands the scripts of the
# generation to `easy-cs-ai deliver`, which it runs as a command and never sources). Not run on its own.
#
# The subcommand sources this file and its own, then calls:
#
#     integration_main <integration> <plan|apply|status|destroy> "$@"
#
# The common part reads and validates the target file, finds the generation, plans, applies (create,
# mark, deliver, mark), reports (human or --json) and maps the exit codes. The integration provides
# these functions, named after it (the only link: the library reads no other state of it):
#
#   <int>_check <target-file>          Read the place and print one line per check, "ok <text>" or
#                                      "fail <text>"; the exit code is the one to use when a check
#                                      failed (2 ambiguous reference, 4 name not found or tool missing,
#                                      5 place unreachable). Nothing is written.
#   <int>_find <topology> [<name>...]  Print "ours<TAB><vm><TAB><state><TAB><id>" for every resource
#                                      carrying the mark of the topology (vm = the `vm` mark), and
#                                      "foreign<TAB><name>" for each given full name that exists in
#                                      the place WITHOUT the mark.
#   <int>_create <topology> <vm> <full-name> <entry-json>
#                                      Create the VM (the entry is `vm_defaults` + `vms.<vm>` of the
#                                      target), print its id on stdout. Non-zero on failure (1, 4, 5).
#   <int>_address <id>                 Print the address the place reports, nothing when it has none.
#   <int>_mark_write <id> <key> <value>
#   <int>_mark_read <id>               Print "key=value" lines.
#   <int>_destroy <id> <vm>            Remove the VM; non-zero on failure.
# Optional:
#   <int>_secret_keys                  Extra key names refused in the target (one per line).
#   <int>_notes <target-file>          Lines for the plan: what the administrator must do (not a size).
#   <int>_size <vm> <entry-json>       Print, as JSON, the size the place will give the VM:
#                                      {"vcpus", "memory_mb", "disk_gb"}, a field left out when unknown
#                                      (a custom offering, a disk taken from the template). The library
#                                      compares it with the `resources` of the configuration (warnings).
#   <int>_destroy_note                 One line: what happens to the disks.
#   <int>_parse_option <args...>       Own option: set INT_CONSUMED to the number of arguments used
#                                      (0 when it is not its own).
#   <int>_usage                        Lines added to --help: its own options.
#   <int>_precheck <plan-json>         plan, apply: the checks that need to know which VMs exist and which are
#                                      to create, before anything is written. The argument is an array of
#                                      {name, full_name, id|null, state, entry, resources, target_entry}. One
#                                      verdict per line, fields separated by a tab: "ok <text>", "fail <text>"
#                                      (the run stops; the exit code of the hook is the one to use),
#                                      "note <text>", "warn <kind> <vm> <text>", "block <vm> <cause>" (its
#                                      phases are blocked, exit 4), "start <vm>" (it exists and is stopped:
#                                      apply starts it), "wait <vm>" (it runs: an address may still come).
#   <int>_prepare <plan-json>          apply: what the creation needs, once confirmed; non-zero stops the run.
#   <int>_start <id>                   Start a stopped VM (the "start" verdict).
#   <int>_remains <topology>           destroy: one line per thing of the topology that outlived its VM and that
#                                      this run would delete; nothing when there is none.
#   <int>_destroy_remains <topology>   Delete them.
# `<int>_find` may also print "other<TAB><name>": a resource that looks like one of the topology and is not
# ours; it is listed and never touched.
#
# The integration may read, never write: INT_VERB, INT_CONFIG, INT_TARGET (path), INT_TARGET_JSON,
# INT_TARGET_DIR, INT_TOPOLOGY, INT_PREFIX, INT_IDENTITY.
#
# The functions that touch the outside world are isolated: _int_generate (script),
# _int_validate_hosts and _int_deliver (the command deliver),
# _int_deliver_result (the shape of its --json) and _int_forget_host.
#
# Shape of the --json documents of plan, apply and status:
#   { command, topology, name_prefix, generation: {id, directory, action: "new"|"resume"} | null, checks: [{ok, text}],
#     vms: [{ name, full_name, state, address, marks: {..},
#             steps: {create, phase1, phase2}, causes: {<step>: text}, failures: [..] }],
#     not_in_configuration: [..], not_ours: [names], warnings: [{kind, text, vm?, field?, have?, wanted?}],
#     next_steps (apply only): [{id, vm_ref, script, link, text}], exit_code }
# steps are "done", "to do", "blocked" or "failed"; phase2 is null for a VM with no link script.

if [[ -z "${EASY_CS_AI_COMMON_LOADED:-}" ]]; then
    _int_here="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
    for _int_cand in "${EASY_CS_AI_LIB:-}" "$_int_here/../../install_scripts/lib" "$_int_here/../../lib"; do
        if [[ -n "$_int_cand" && -r "$_int_cand/common.sh" ]]; then
            # shellcheck source=../../install_scripts/lib/common.sh
            source "$_int_cand/common.sh"
            break
        fi
    done
    unset _int_here _int_cand
fi

readonly INT_SCHEMA_VERSION=1
readonly INT_DEFAULT_PREFIX=ecsai
readonly INT_NAME_LIMIT=63
readonly INT_FINGERPRINT_RE='^SHA256:[A-Za-z0-9+/]{43}$'
readonly INT_PLACEHOLDER_ADDRESS=192.0.2.1
readonly INT_SECRET_KEYS='apikey secretkey password token secret'

INT_NAME="" INT_VERB="" INT_CONFIG="" INT_TARGET=""
INT_YES=0 INT_CREATE_ONLY=0 INT_JSON=0 INT_DRY=0 INT_TIMEOUT=300 INT_TIMEOUT_GIVEN=0 INT_LOCK=0 INT_LOCK_FD=""
INT_SCRIPT_ARGS=()   # package options handed to `script` when it generates (--package-version, ...)
INT_CONSUMED=0
INT_TMP=""
INT_TARGET_JSON="" INT_CONFIG_JSON="" INT_TARGET_DIR=""
INT_PREFIX="" INT_TOPOLOGY="" INT_VM_NAMES=() INT_LINKS='[]'
INT_GEN_ID="" INT_GEN_DIR="" INT_GEN_NEW=0 INT_GEN_WHY="" INT_VERSION=""
INT_VMS='[]' INT_CHECKS='[]' INT_WARNINGS='[]' INT_NOT_IN_CONFIG='[]' INT_NOT_OURS='[]'
INT_PRECHECK="" INT_NOTES=()
INT_CODE=0
INT_NEXT_STEPS=""
INT_DELIVER_JSON="" INT_DELIVER_RC=0 INT_DELIVER_MESSAGE=""
INT_IDENTITY=""

# --- Small helpers -------------------------------------------------------------------------

_int_bin() { printf '%s' "${EASY_CS_AI_BIN:-easy-cs-ai}"; }

# _int_fail <code> <message>: the error, as an object in --json, then exit.
_int_fail() {
    local code="$1"
    shift
    log_error "$*"
    if ((INT_JSON)); then
        jq -nc --arg e "$*" --argjson c "$code" '{error: $e, exit_code: $c}'
    fi
    exit "$code"
}

_int_cleanup() { [[ -z "$INT_TMP" ]] || rm -rf "$INT_TMP"; }

_int_say() { ((INT_JSON)) || printf '%s\n' "$*"; }

_int_warn() {
    log_warn "$1"
    INT_WARNINGS="$(jq -c --arg w "$1" '. + [{kind: "warning", text: $w}]' <<<"$INT_WARNINGS")"
}

# _int_size_warn <kind> <vm> <field> <have|null> <wanted|null> <text>: a warning about a size, an object a
# program can read (not logged: the plan prints it, see _int_render_sizes).
_int_size_warn() {
    INT_WARNINGS="$(jq -c --arg k "$1" --arg v "$2" --arg f "$3" --argjson h "$4" --argjson w "$5" --arg t "$6" '. + [{kind: $k, text: $t, vm: $v, field: $f, have: $h, wanted: $w}]' <<<"$INT_WARNINGS")"
}

# _int_worse <a> <b>: the more serious of two exit codes (5 place unreachable, 2 invalid, 4
# precondition, 1 failed, 0): the rule is loose on purpose, --json lists every cause.
_int_worse() {
    local rank_a rank_b
    rank_a="$(_int_rank "$1")"
    rank_b="$(_int_rank "$2")"
    if ((rank_a >= rank_b)); then printf '%s' "$1"; else printf '%s' "$2"; fi
}
_int_rank() {
    case "$1" in
    0) printf 0 ;;
    1) printf 1 ;;
    4) printf 2 ;;
    2) printf 3 ;;
    5) printf 4 ;;
    *) printf 1 ;;
    esac
}
_int_raise() { INT_CODE="$(_int_worse "$INT_CODE" "$1")"; }

_int_fn() { declare -F "${INT_NAME}_$1" >/dev/null; }
_int_call() {
    local f="$1"
    shift
    "${INT_NAME}_$f" "$@"
}

# --- Arguments -----------------------------------------------------------------------------

_int_usage() {
    cat <<EOF
Usage: $INT_NAME <plan|apply|status|destroy> <config> --target <target-file> [options]

  --target <file>        the target file (the place: names, SSH), required
  --yes                  apply, destroy: do not ask for confirmation
  --create-only          apply: create and mark the VMs, run nothing on them
  --timeout-s <s>        seconds to wait for each of two steps: the address of a new VM, then its SSH
                         (default 300, ssh.wait_s of the target; a new VM may wait up to twice)
  --dry-run --json --verbose --help
EOF
    if _int_fn usage; then _int_call usage; fi
}

_int_parse_args() {
    local arg
    INT_CONSUMED=0
    while [[ $# -gt 0 ]]; do
        arg="$1"
        shift
        case "$arg" in
        --help) _int_usage; exit 0 ;;
        --verbose) export EASY_CS_AI_VERBOSE=1 ;;
        --dry-run) INT_DRY=1 ;;
        --json) INT_JSON=1 ;;
        --yes) INT_YES=1 ;;
        --create-only) INT_CREATE_ONLY=1 ;;
        --generation)
            _int_fail "$EXIT_USAGE" "--generation is not an option of $INT_VERB: it finds its generation from the marks (the scripts of a reviewed generation are run with: easy-cs-ai deliver <config> --hosts <file> --generation <folder>)"
            ;;
        --timeout)
            _int_fail "$EXIT_USAGE" "--timeout was renamed --timeout-s (the unit is in the name)"
            ;;
        --target | --timeout-s)
            [[ $# -gt 0 ]] || _int_fail "$EXIT_USAGE" "$arg needs a value"
            case "$arg" in
            --target) INT_TARGET="$1" ;;
            --timeout-s)
                [[ "$1" =~ ^[0-9]+$ ]] || _int_fail "$EXIT_USAGE" "--timeout-s needs a number of seconds"
                INT_TIMEOUT="$1" INT_TIMEOUT_GIVEN=1
                ;;
            esac
            shift
            ;;
        -*)
            INT_CONSUMED=0
            if _int_fn parse_option; then _int_call parse_option "$arg" "$@"; fi
            if ((INT_CONSUMED > 0)); then
                shift "$((INT_CONSUMED - 1))"
            else
                _int_fail "$EXIT_USAGE" "unknown argument: $arg"
            fi
            ;;
        *)
            [[ -z "$INT_CONFIG" ]] || _int_fail "$EXIT_USAGE" "one configuration file at a time"
            INT_CONFIG="$arg"
            ;;
        esac
    done
    [[ -n "$INT_CONFIG" ]] || _int_fail "$EXIT_USAGE" "$INT_VERB needs a configuration file"
    [[ -n "$INT_TARGET" ]] || _int_fail "$EXIT_USAGE" "$INT_VERB needs --target <target-file>"
    [[ -r "$INT_CONFIG" ]] || _int_fail "$EXIT_USAGE" "cannot read the configuration $INT_CONFIG"
    [[ -r "$INT_TARGET" ]] || _int_fail "$EXIT_USAGE" "cannot read the target file $INT_TARGET"
    if [[ "$INT_VERB" != apply ]]; then
        if ((INT_CREATE_ONLY)); then _int_fail "$EXIT_USAGE" "--create-only is an option of apply"; fi
    fi
    if [[ "$INT_VERB" == plan ]]; then
        ((!INT_YES)) || _int_fail "$EXIT_USAGE" "--yes is an option of apply and destroy"
    fi
    if [[ "$INT_VERB" == apply || "$INT_VERB" == destroy ]] && ((INT_JSON && !INT_YES && !INT_DRY)); then
        _int_fail "$EXIT_USAGE" "--json cannot ask for a confirmation: add --yes"
    fi
}

# --- The target file -----------------------------------------------------------------------

# _int_config_vms: the VM names and the links between VMs of the configuration.
_int_read_config() {
    INT_CONFIG_JSON="$(jq -c . "$INT_CONFIG" 2>/dev/null)" || _int_fail "$EXIT_USAGE" "$INT_CONFIG is not valid JSON"
    mapfile -t INT_VM_NAMES < <(jq -r '.vms[]? | .name // empty' <<<"$INT_CONFIG_JSON")
    local count
    count="$(jq '[.vms[]?] | length' <<<"$INT_CONFIG_JSON")"
    ((count > 0 && count == ${#INT_VM_NAMES[@]})) ||
        _int_fail "$EXIT_USAGE" "an integration needs a configuration whose VMs all have a name"
    # a link whose two ends are on different VMs makes a phase 2 for the chat-interface VM, which
    # reads from the VM of the model
    INT_LINKS="$(jq -c '[(.links // [])[] | select(.model.vm_ref != .chat_interface.vm_ref)
        | {from: .model.vm_ref, to: .chat_interface.vm_ref}]' <<<"$INT_CONFIG_JSON")"
}

_int_fingerprint_ok() { [[ "$1" =~ $INT_FINGERPRINT_RE ]]; }

# _int_expand_path <path> <base-folder>
_int_expand_path() {
    local p="$1"
    case "$p" in
    \~) p="$HOME" ;;
    \~/*) p="$HOME/${p#\~/}" ;;
    esac
    [[ "$p" == /* || "$p" =~ ^[A-Za-z]:[/\\] ]] || p="$2/$p"
    printf '%s' "$p"
}

# _int_load_target <strict>: read and validate the target (exit 2 on anything wrong). Strict (plan,
# apply): every VM of the configuration needs an entry, and the fingerprints and ports are not tested
# here: `deliver` tests them on the hosts document (_int_validate_target_hosts), which owns the format.
# status and destroy only need the topology; they build no hosts document, so the light tests of the
# fingerprints and ports stay for them (same rule as deliver: a port is a JSON number).
_int_load_target() {
    local strict="$1" bad vm key fp port name len
    INT_TARGET_JSON="$(jq -c . "$INT_TARGET" 2>/dev/null)" || _int_fail "$EXIT_USAGE" "$INT_TARGET is not valid JSON"
    jq -e 'type == "object"' >/dev/null <<<"$INT_TARGET_JSON" || _int_fail "$EXIT_USAGE" "$INT_TARGET: a JSON object expected"
    [[ "$(jq -r '.schema_version // empty' <<<"$INT_TARGET_JSON")" == "$INT_SCHEMA_VERSION" ]] ||
        _int_fail "$EXIT_USAGE" "$INT_TARGET: schema_version $INT_SCHEMA_VERSION expected"
    INT_TARGET_DIR="$(cd "$(dirname "$INT_TARGET")" && pwd)"

    # no credential in the file, wherever it is
    local keys="$INT_SECRET_KEYS"
    if _int_fn secret_keys; then keys+=" $(_int_call secret_keys | tr '\n' ' ')"; fi
    bad="$(jq -r --arg keys "$keys" '($keys | split(" ") | map(select(. != "") | ascii_downcase)) as $k
        | [.. | objects | keys[] | select(ascii_downcase as $n | $k | index($n))] | unique | join(", ")' <<<"$INT_TARGET_JSON")"
    [[ -z "$bad" ]] || _int_fail "$EXIT_USAGE" "$INT_TARGET holds a credential (key: $bad): a credential is read where it is and never copied into the target file"

    INT_TOPOLOGY="$(jq -r '.topology // empty' <<<"$INT_TARGET_JSON")"
    [[ "$INT_TOPOLOGY" =~ ^[A-Za-z0-9][A-Za-z0-9-]*$ ]] ||
        _int_fail "$EXIT_USAGE" "$INT_TARGET: topology is the name of the topology (letters, digits and hyphens)"
    if jq -e 'has("name_prefix")' >/dev/null <<<"$INT_TARGET_JSON"; then
        jq -e '.name_prefix | type == "string"' >/dev/null <<<"$INT_TARGET_JSON" || _int_fail "$EXIT_USAGE" "$INT_TARGET: name_prefix is a string"
        INT_PREFIX="$(jq -r '.name_prefix' <<<"$INT_TARGET_JSON")"
    else
        INT_PREFIX="$INT_DEFAULT_PREFIX"
    fi
    [[ "$INT_PREFIX" =~ ^[A-Za-z0-9-]*$ ]] || _int_fail "$EXIT_USAGE" "$INT_TARGET: name_prefix takes letters, digits and hyphens only"

    # ssh
    jq -e '.ssh | type == "object"' >/dev/null <<<"$INT_TARGET_JSON" || _int_fail "$EXIT_USAGE" "$INT_TARGET: the ssh section (user, identity_file) is required"
    [[ -n "$(jq -r '.ssh.user // empty' <<<"$INT_TARGET_JSON")" ]] || _int_fail "$EXIT_USAGE" "$INT_TARGET: ssh.user is required"
    local ident
    ident="$(jq -r '.ssh.identity_file // empty' <<<"$INT_TARGET_JSON")"
    [[ -n "$ident" ]] || _int_fail "$EXIT_USAGE" "$INT_TARGET: ssh.identity_file (the path to a private key) is required"
    if [[ "$ident" == *"PRIVATE KEY"* || "$ident" == *$'\n'* ]]; then
        _int_fail "$EXIT_USAGE" "$INT_TARGET: ssh.identity_file holds a private key: give the path to the key file, never its content"
    fi
    INT_IDENTITY="$(_int_expand_path "$ident" "$INT_TARGET_DIR")"
    if ((!strict)) && jq -e '.ssh | has("port")' >/dev/null <<<"$INT_TARGET_JSON"; then
        _int_port_ok "$(jq -c '.ssh.port' <<<"$INT_TARGET_JSON")" || _int_fail "$EXIT_USAGE" "$INT_TARGET: ssh.port must be a port number"
    fi

    # ssh.wait_s: how long to wait for each of the two steps (the address, then SSH); --timeout-s wins
    if jq -e '.ssh | has("wait_s")' >/dev/null <<<"$INT_TARGET_JSON"; then
        local wait_s
        wait_s="$(jq -r '.ssh.wait_s | if type == "number" and . >= 0 and . == floor then tostring else "bad" end' <<<"$INT_TARGET_JSON")"
        [[ "$wait_s" != bad ]] || _int_fail "$EXIT_USAGE" "$INT_TARGET: ssh.wait_s must be a number of seconds (a whole number, 0 or more)"
        ((INT_TIMEOUT_GIVEN)) || INT_TIMEOUT="$wait_s"
    fi

    # the old key is refused, not ignored: a stale file would otherwise lose its values in silence
    if jq -e 'has("defaults")' >/dev/null <<<"$INT_TARGET_JSON"; then
        _int_fail "$EXIT_USAGE" "$INT_TARGET: defaults is not read any more, rename it vm_defaults"
    fi

    # vm_defaults: nothing that belongs to one machine
    for key in address host_key_fingerprint; do
        if jq -e --arg k "$key" '(.vm_defaults // {}) | has($k)' >/dev/null <<<"$INT_TARGET_JSON"; then
            _int_fail "$EXIT_USAGE" "$INT_TARGET: vm_defaults cannot give $key, which belongs to one machine"
        fi
    done

    # vms: the configuration and the target agree
    if jq -e '(.vms // {}) | type != "object"' >/dev/null <<<"$INT_TARGET_JSON"; then
        _int_fail "$EXIT_USAGE" "$INT_TARGET: vms is an object, one entry per VM"
    fi
    for vm in "${INT_VM_NAMES[@]}"; do
        if ! jq -e --arg v "$vm" '(.vms // {}) | has($v)' >/dev/null <<<"$INT_TARGET_JSON"; then
            ((!strict)) || _int_fail "$EXIT_USAGE" "$INT_TARGET: no entry in vms for the VM '$vm' of the configuration"
            continue
        fi
        ((!strict)) || continue
        fp="$(jq -r --arg v "$vm" '.vms[$v].host_key_fingerprint // empty' <<<"$INT_TARGET_JSON")"
        if [[ -n "$fp" ]] && ! _int_fingerprint_ok "$fp"; then
            _int_fail "$EXIT_USAGE" "$INT_TARGET: vms.$vm.host_key_fingerprint is not a SHA256 fingerprint as ssh-keygen -lf prints it (SHA256:...)"
        fi
        if jq -e --arg v "$vm" '.vms[$v] | has("ssh_port")' >/dev/null <<<"$INT_TARGET_JSON"; then
            _int_port_ok "$(jq -c --arg v "$vm" '.vms[$v].ssh_port' <<<"$INT_TARGET_JSON")" || _int_fail "$EXIT_USAGE" "$INT_TARGET: vms.$vm.ssh_port must be a port number"
        fi
    done
    while IFS= read -r name; do
        [[ -n "$name" ]] || continue
        printf '%s\n' "${INT_VM_NAMES[@]}" | grep -qxF -- "$name" || _int_warn "$INT_TARGET: vms.$name is not a VM of the configuration, ignored"
    done < <(jq -r '(.vms // {}) | keys[]' <<<"$INT_TARGET_JSON")

    # the name the place gives to every VM
    for vm in "${INT_VM_NAMES[@]}"; do
        name="$(_int_full_name "$vm")"
        len=${#name}
        ((len <= INT_NAME_LIMIT)) || _int_fail "$EXIT_USAGE" "the name of the VM '$name' has $len characters, $INT_NAME_LIMIT at most: shorten name_prefix, the topology or the VM name"
        [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9-]*$ ]] || _int_fail "$EXIT_USAGE" "the name of the VM '$name' takes letters, digits and hyphens only"
    done
}

# _int_port_ok <json>: a port is a JSON number, whole, 1 to 65535 ("22" is refused, as deliver does).
_int_port_ok() { jq -e 'type == "number" and . == floor and . >= 1 and . <= 65535' >/dev/null 2>&1 <<<"$1"; }

# _int_full_name <vm>: <name_prefix>-<topology>-<vm>, no leading hyphen for an empty prefix.
_int_full_name() {
    if [[ -n "$INT_PREFIX" ]]; then printf '%s-%s-%s' "$INT_PREFIX" "$INT_TOPOLOGY" "$1"; else printf '%s-%s' "$INT_TOPOLOGY" "$1"; fi
}

# _int_vm_resources <vm>: the `resources` of a VM in the configuration, {} when it has none
# (docs/spec-config.md#resources: only vcpus, memory_mb, disk_gb and gpu_memory_gb are kept).
_int_vm_resources() {
    jq -c --arg v "$1" '[(.vms // [])[] | select((.name // "") == $v)][0].resources // {}
        | with_entries(select(.key | IN("vcpus", "memory_mb", "disk_gb", "gpu_memory_gb")))' "$INT_CONFIG" 2>/dev/null || printf '{}\n'
}

# _int_entry <vm>: the entry of a VM, field by field: the `vm_defaults` of the target, overridden by the
# `resources` of the configuration (the size, not specific to a place), overridden by the entry of the
# VM, which wins (docs/spec-integration-commands.md#the-target-file, docs/spec-kvm.md decision 5).
_int_entry() {
    jq -c --arg v "$1" --argjson r "$(_int_vm_resources "$1")" '(.vm_defaults // {}) + $r + ((.vms // {})[$v] // {})' <<<"$INT_TARGET_JSON"
}

# --- The size: the library compares ----------------------------------------------------------

# _int_check_sizes: compare, for each VM, the size the place will give (hook <int>_size) with the
# `resources` of the configuration (docs/spec-integration-commands.md#commands). A field is compared only
# when both give it; strictly smaller warns; an unknown figure says so; gpu_memory_gb is never compared.
# Warnings only: no exit code, nothing blocks.
_int_check_sizes() {
    local vm res have field wanted got
    for vm in "${INT_VM_NAMES[@]}"; do
        res="$(_int_vm_resources "$vm")"
        [[ "$res" != '{}' ]] || continue
        if ! _int_fn size; then
            _int_size_warn size_not_checked "$vm" "" null null "size of $vm not checked: the integration $INT_NAME does not say what size the place gives"
            continue
        fi
        have="$(_int_call size "$vm" "$(_int_entry "$vm")" 2>/dev/null)" || have=""
        if ! jq -e 'type == "object"' >/dev/null 2>&1 <<<"$have"; then
            _int_size_warn size_not_checked "$vm" "" null null "size of $vm not checked: the integration $INT_NAME could not tell the size the place gives"
            continue
        fi
        for field in vcpus memory_mb disk_gb; do
            wanted="$(jq -c --arg f "$field" '.[$f] // empty | select(type == "number")' <<<"$res")"
            [[ -n "$wanted" ]] || continue
            got="$(jq -c --arg f "$field" '.[$f] // empty | select(type == "number")' <<<"$have")"
            if [[ -z "$got" ]]; then
                _int_size_warn size_unknown "$vm" "$field" null "$wanted" "size of $vm not checked: $field unknown"
            elif jq -e -n --argjson h "$got" --argjson w "$wanted" '$h < $w' >/dev/null; then
                _int_size_warn size_smaller "$vm" "$field" "$got" "$wanted" "$vm: $field is $got, smaller than the $wanted of the configuration (resources, the recommended size)"
            fi
        done
        wanted="$(jq -c '.gpu_memory_gb // empty' <<<"$res")"
        if [[ -n "$wanted" ]]; then
            _int_size_warn gpu_memory_not_checked "$vm" gpu_memory_gb null "$wanted" "$vm: gpu_memory_gb ($wanted) is not compared: the administrator checks the GPU memory"
        fi
    done
}

# _int_render_sizes: the warnings about a size, in the text of plan and of apply (before its confirmation)
_int_render_sizes() {
    local row
    while IFS= read -r row; do
        [[ -z "$row" ]] || _int_say "Warning: $row"
    done < <(jq -r '.[] | select(.kind | startswith("size_") or . == "gpu_memory_not_checked") | .text' <<<"$INT_WARNINGS")
}

# --- Outside world, isolated ---------------------------------------------------------------

# _int_generate <parent>: what `easy-cs-ai script <config> --output-in <parent>` does; prints the folder
# written. The option is named by EASY_CS_AI_SCRIPT_OUTPUT_OPT (default --output-in).
_int_generate() {
    local parent="$1" out rc=0 dir
    out="$("$(_int_bin)" script "$INT_CONFIG" --json "${EASY_CS_AI_SCRIPT_OUTPUT_OPT:---output-in}" "$parent" "${INT_SCRIPT_ARGS[@]}")" || rc=$?
    if ((rc != 0)); then
        _int_fail "$rc" "script could not write the scripts of $INT_CONFIG (exit $rc)"
    fi
    dir="$(jq -r '.directory // empty' <<<"$out" 2>/dev/null)"
    # the steps of the configuration, kept for the end of apply (the same for every generation of it); this
    # function runs in a subshell, so a file, not a variable
    jq -c '.next_steps // []' <<<"$out" >"$INT_TMP/next-steps.json" 2>/dev/null || true
    [[ -n "$dir" && -d "$dir" ]] || _int_fail "$EXIT_ERROR" "script did not report the folder of the generation"
    (cd "$dir" && pwd)
}

# _int_validate_hosts <hosts-file>: the validator is the one of deliver, which owns the format.
# `deliver --dry-run` connects to nothing and writes nothing; it validates the configuration (as
# `config validate --target fresh` does), the hosts document (every VM of the configuration in it, the
# fingerprints, the ports) and the folder of the generation. It refuses with exit 2 and, with --json, a
# document {ok: false, exit, message} on its stdout and the problems, one per line, on its stderr; any
# other failure is also reported as exit 2 here, since nothing was run. Without a second argument no
# folder of a generation is given: only the configuration and the hosts document are validated; with
# "generation" the folder must also hold the scripts.
_int_validate_hosts() {
    local out err rc=0 msg gen_args=()
    err="${INT_TMP:-/tmp}/hosts-check.err"
    [[ "${2:-}" != generation ]] || gen_args=(--generation "$INT_GEN_DIR")
    out="$("$(_int_bin)" deliver "$INT_CONFIG" --hosts "$1" "${gen_args[@]}" --dry-run --json 2>"$err")" || rc=$?
    if ((rc != 0)); then
        msg="$(jq -r '.message // empty' <<<"$out" 2>/dev/null || true)"
        grep -v '^\[ERROR\] .*(exit [0-9]*)$' "$err" >&2 || true
        _int_fail "$EXIT_USAGE" "deliver refuses the hosts document (built from $INT_TARGET) or the configuration: ${msg:-no reason given} (exit $rc)"
    fi
}

# _int_deliver <phase> <hosts-file> <vm>...: run deliver for a phase on some VMs, its --json in
# INT_DELIVER_JSON, its exit code in INT_DELIVER_RC and, when it refuses before running anything (its
# document is then {ok: false, exit, message} with no .vms), its reason in INT_DELIVER_MESSAGE.
_int_deliver() {
    local phase="$1" hosts="$2" vm
    shift 2
    local args=(deliver "$INT_CONFIG" --hosts "$hosts" --generation "$INT_GEN_DIR" --phase "$phase" --timeout-s "$INT_TIMEOUT" --yes --json)
    for vm in "$@"; do args+=(--only "$vm"); done
    INT_DELIVER_RC=0
    INT_DELIVER_JSON="$("$(_int_bin)" "${args[@]}" 2>>"${INT_TMP:-/dev/null}/deliver.err")" || INT_DELIVER_RC=$?
    INT_DELIVER_MESSAGE="$(jq -r 'select(.ok == false) | .message // empty' <<<"$INT_DELIVER_JSON" 2>/dev/null || true)"
}

# _int_deliver_result <vm> <phase>: "<state> <exit-code> <error> <cause>" (tab separated, "-" for an
# empty error) of a VM for the phase of the last call, as the --json of deliver gives it
# (.vms.<vm>.phases."<n>": state done|failed|blocked|skipped|planned, error script|unreachable|
# host_key|transfer|blocked, exit_code, message, waits_for or reason); empty when deliver did not report
# the VM. This is the only place that knows the shape of that document (docs/spec-deliver.md).
_int_deliver_result() {
    jq -r --arg v "$1" --arg p "$2" '(.vms[$v].phases[$p] // empty)
        | [(.state // ""), ((.exit_code // 0) | tostring), (.error // "-"), (.waits_for // .message // .reason // "")] | join("\t")' <<<"$INT_DELIVER_JSON" 2>/dev/null || true
}

# _int_forget_host <address> <port>: remove the line of the known_hosts of the tool.
_int_forget_host() {
    local file="${EASY_CS_AI_KNOWN_HOSTS:-${XDG_CONFIG_HOME:-$HOME/.config}/easy-cs-ai/known_hosts}" spec="$1"
    [[ "$2" == 22 ]] || spec="[$1]:$2"
    [[ -f "$file" ]] || return 0
    ssh-keygen -R "$spec" -f "$file" >/dev/null 2>&1 || true
    rm -f "$file.old"
}

# _int_generation_version <folder>: the version of the package the scripts pin.
_int_generation_version() {
    local f
    for f in "$1"/easy-cs-ai-1-install*.sh; do
        [[ -f "$f" ]] || continue
        sed -n "s/^PACKAGE_VERSION='\\(.*\\)'\$/\\1/p" "$f" | head -1
        return 0
    done
}

# --- The generation ------------------------------------------------------------------------

# _int_incomplete_generation: the identifier of the most recent generation that is not complete, read
# from the marks in INT_VMS (empty when there is none): one that a `phase1` or `phase2` mark of some VM
# names while a VM of the configuration lacks the mark of that generation for a phase it has (a VM with
# no link script has no phase 2). The identifiers are named by date and time, so the greatest is the
# most recent.
_int_incomplete_generation() {
    jq -r '. as $vms
        | [.[] | .marks.phase1, .marks.phase2 | select(. != null and . != "")] | unique
        | [.[] | select(. as $g | any($vms[]; (.marks.phase1 != $g) or (.link and .marks.phase2 != $g)))]
        | max // empty' <<<"$INT_VMS"
}

# _int_normalized <folder> <identifier>: the scripts of a generation with what is theirs alone taken
# out (its identifier, the date line of the header), to tell whether two generations are the same scripts.
_int_normalized() {
    local f
    for f in "$1"/easy-cs-ai-*.sh; do
        [[ -f "$f" ]] || continue
        printf '== %s\n' "$(basename "$f")"
        sed -e "s/$2/<generation>/g" -e '/^# easy-cs-ai VM post-install script, generated by easy-cs-ai script /d' "$f"
    done
}

# _int_prepare_generation: which generation runs, found from the marks (docs/spec-integration-commands.md#the-generation).
# The most recent incomplete one is resumed, from its folder in the current folder, if the scripts that
# `script` writes now are the same; otherwise (and when none is incomplete) a new one is written (apply:
# in the current folder, plan: in a temporary one). INT_GEN_NEW tells a new generation, INT_GEN_WHY why.
_int_prepare_generation() {
    local inc parent="." fresh
    [[ "$INT_VERB" != plan ]] || parent="$INT_TMP/generation"
    mkdir -p "$parent"
    inc="$(_int_incomplete_generation)"
    INT_GEN_NEW=1 INT_GEN_WHY=""
    if [[ -n "$inc" ]]; then
        [[ -d "$PWD/$inc" ]] ||
            _int_fail "$EXIT_PRECONDITION" "the generation $inc is not complete (the marks of the VMs name it) and its folder is not in $PWD: run from the folder that holds it; the scripts already run on the VMs, so no other generation is guessed (to start a new one, remove its marks, see docs/spec-integration-commands.md#marks)"
        mkdir -p "$INT_TMP/compare"
        fresh="$(_int_generate "$INT_TMP/compare")"
        if [[ "$(_int_normalized "$PWD/$inc" "$inc")" == "$(_int_normalized "$fresh" "$(basename "$fresh")")" ]]; then
            INT_GEN_DIR="$PWD/$inc"
            INT_GEN_NEW=0
        else
            INT_GEN_WHY="the scripts that the configuration gives now differ from those of the incomplete generation $inc, which is left as it is"
            if [[ "$INT_VERB" == plan ]]; then INT_GEN_DIR="$fresh"; else INT_GEN_DIR="$(_int_generate "$parent")"; fi
        fi
    else
        INT_GEN_DIR="$(_int_generate "$parent")"
    fi
    INT_GEN_ID="$(basename "$INT_GEN_DIR")"
    INT_VERSION="$(_int_generation_version "$INT_GEN_DIR")"
}

# --- The place -----------------------------------------------------------------------------

_int_run_checks() {
    local out rc=0 line bad=0
    INT_CHECKS='[]'
    if [[ ! -f "$INT_IDENTITY" ]]; then
        INT_CHECKS="$(jq -c --arg t "the identity file $INT_IDENTITY exists" '. + [{ok: false, text: $t}]' <<<"$INT_CHECKS")"
        bad=1
    else
        INT_CHECKS="$(jq -c --arg t "the identity file $INT_IDENTITY exists" '. + [{ok: true, text: $t}]' <<<"$INT_CHECKS")"
    fi
    local tool
    tool="$(_int_bin)"
    if command -v "$tool" >/dev/null 2>&1; then
        INT_CHECKS="$(jq -c --arg t "the command $tool is available" '. + [{ok: true, text: $t}]' <<<"$INT_CHECKS")"
    else
        INT_CHECKS="$(jq -c --arg t "the command $tool is available" '. + [{ok: false, text: $t}]' <<<"$INT_CHECKS")"
        bad=1
    fi
    out="$(_int_call check "$INT_TARGET")" || rc=$?
    while IFS= read -r line; do
        case "$line" in
        "ok "*) INT_CHECKS="$(jq -c --arg t "${line#ok }" '. + [{ok: true, text: $t}]' <<<"$INT_CHECKS")" ;;
        "fail "*) INT_CHECKS="$(jq -c --arg t "${line#fail }" '. + [{ok: false, text: $t}]' <<<"$INT_CHECKS")"; bad=1 ;;
        esac
    done <<<"$out"
    ((rc == 0)) || { bad=1; _int_raise "$rc"; }
    if ((bad)); then
        ((INT_CODE != 0)) || _int_raise "$EXIT_PRECONDITION"
        return 1
    fi
    return 0
}

# _int_read_place: fill INT_VMS from the place and the marks. Dies (exit 2) on a resource of the
# name of a VM that does not carry the mark.
_int_read_place() {
    local names=() vm out kind a b c d id marks key value in_cfg foreign=()
    for vm in "${INT_VM_NAMES[@]}"; do names+=("$(_int_full_name "$vm")"); done
    INT_VMS='[]'
    for vm in "${INT_VM_NAMES[@]}"; do
        INT_VMS="$(jq -c --arg n "$vm" --arg f "$(_int_full_name "$vm")" --argjson links "$INT_LINKS" '. + [{
            name: $n, full_name: $f, id: null, state: "missing", address: null, marks: {},
            link: ([$links[] | select(.to == $n)] | length > 0),
            reads_from: ([$links[] | select(.to == $n) | .from] | unique),
            steps: {create: "to do", phase1: "to do", phase2: null}, causes: {}, failures: []}]' <<<"$INT_VMS")"
    done
    INT_VMS="$(jq -c '[.[] | if .link then .steps.phase2 = "to do" else . end]' <<<"$INT_VMS")"
    INT_NOT_IN_CONFIG='[]'
    out="$(_int_call find "$INT_TOPOLOGY" "${names[@]}")" || _int_fail "$?" "reading the place failed"
    while IFS=$'\t' read -r kind a b c d; do
        case "$kind" in
        foreign) foreign+=("$a") ;;
        other) INT_NOT_OURS="$(jq -c --arg n "$a" '. + [$n]' <<<"$INT_NOT_OURS")" ;;
        ours)
            vm="$a" id="$c"
            marks='{}'
            while IFS='=' read -r key value; do
                [[ -n "$key" ]] || continue
                marks="$(jq -c --arg k "$key" --arg v "$value" '. + {($k): $v}' <<<"$marks")"
            done < <(_int_call mark_read "$id")
            # only a resource that carries the mark of THIS topology is ours
            [[ "$(jq -r '.topology // empty' <<<"$marks")" == "$INT_TOPOLOGY" ]] || continue
            in_cfg=0
            printf '%s\n' "${INT_VM_NAMES[@]}" | grep -qxF -- "$vm" && in_cfg=1
            if ((in_cfg)); then
                INT_VMS="$(jq -c --arg n "$vm" --arg s "$b" --arg id "$id" --argjson m "$marks" \
                    '[.[] | if .name == $n then .state = $s | .id = $id | .marks = $m | .steps.create = "done" else . end]' <<<"$INT_VMS")"
            else
                INT_NOT_IN_CONFIG="$(jq -c --arg n "$vm" --arg s "$b" --arg id "$id" --argjson m "$marks" '. + [{name: $n, state: $s, id: $id, marks: $m}]' <<<"$INT_NOT_IN_CONFIG")"
            fi
            ;;
        esac
    done <<<"$out"
    # a resource of that name that is not ours: an error before anything is created
    if ((${#foreign[@]} > 0)); then
        _int_fail "$EXIT_USAGE" "the place already has a resource named ${foreign[*]} that does not carry the mark of the topology '$INT_TOPOLOGY': it is not ours and is never adopted; rename the topology or the prefix, or remove it by hand"
    fi
}

# _int_vm_get <vm> <jq-path>
_int_vm_get() { jq -r --arg v "$1" ".[] | select(.name == \$v) | $2 // empty" <<<"$INT_VMS"; }

# _int_vm_set <vm> <jq-update> [jq args…]: update one VM of INT_VMS.
_int_vm_set() {
    local vm="$1" upd="$2"
    shift 2
    INT_VMS="$(jq -c --arg n "$vm" "$@" "[.[] | if .name == \$n then $upd else . end]" <<<"$INT_VMS")"
}

_int_step() { _int_vm_set "$1" '.steps[$s] = $st' --arg s "$2" --arg st "$3"; }
_int_cause() { _int_vm_set "$1" '.causes[$s] = $c' --arg s "$2" --arg c "$3"; }
_int_block() { _int_step "$1" "$2" blocked; _int_cause "$1" "$2" "$3"; }
_int_fail_step() {
    # <vm> <step> <exit-code> <cause>
    _int_step "$1" "$2" failed
    _int_cause "$1" "$2" "$4"
    _int_vm_set "$1" '.failures += [{step: $s, exit_code: ($c | tonumber), cause: $t}]' --arg s "$2" --arg c "$3" --arg t "$4"
    _int_raise "$3"
}

# _int_set_addresses: the address of every existing VM (the target's wins), without waiting.
_int_resolve_address() {
    local vm="$1" id addr
    addr="$(jq -r --arg v "$vm" '((.vm_defaults // {}) + ((.vms // {})[$v] // {})).address // empty' <<<"$INT_TARGET_JSON")"
    if [[ -z "$addr" ]]; then
        id="$(_int_vm_get "$vm" .id)"
        [[ -z "$id" ]] || addr="$(_int_call address "$id" 2>/dev/null || true)"
    fi
    if [[ -n "$addr" ]]; then _int_vm_set "$vm" '.address = $a' --arg a "$addr"; fi
}

# --- The hooks of an integration -------------------------------------------------------------

# _int_plan_json: what precheck and prepare are given: every VM of the configuration.
_int_plan_json() {
    local vm doc='[]'
    for vm in "${INT_VM_NAMES[@]}"; do
        doc="$(jq -c --arg n "$vm" --argjson v "$INT_VMS" --argjson e "$(_int_entry "$vm")" \
            --argjson r "$(_int_vm_resources "$vm")" --argjson t "$INT_TARGET_JSON" \
            '. + [($v[] | select(.name == $n) | {name, full_name, id, state})
                  + {entry: $e, resources: $r, target_entry: (($t.vms // {})[$n] // {})}]' <<<"$doc")"
    done
    printf '%s' "$doc"
}

# _int_run_precheck: fails (1) when the hook refuses the run; its other verdicts are applied to the
# steps once they are computed (_int_apply_precheck).
_int_run_precheck() {
    local rc=0 kind a b c bad=0
    INT_PRECHECK="" INT_NOTES=()
    _int_fn precheck || return 0
    INT_PRECHECK="$(_int_call precheck "$(_int_plan_json)")" || rc=$?
    while IFS=$'\t' read -r kind a b c; do
        case "$kind" in
        ok) INT_CHECKS="$(jq -c --arg t "$a" '. + [{ok: true, text: $t}]' <<<"$INT_CHECKS")" ;;
        fail) INT_CHECKS="$(jq -c --arg t "$a" '. + [{ok: false, text: $t}]' <<<"$INT_CHECKS")"; bad=1 ;;
        note) INT_NOTES+=("$a") ;;
        warn) INT_WARNINGS="$(jq -c --arg k "$a" --arg v "$b" --arg t "$c" '. + [{kind: $k, text: $t, vm: $v}]' <<<"$INT_WARNINGS")" ;;
        esac
    done <<<"$INT_PRECHECK"
    ((rc == 0)) || { bad=1; _int_raise "$rc"; }
    if ((bad)); then
        ((INT_CODE != 0)) || _int_raise "$EXIT_PRECONDITION"
        return 1
    fi
}

_int_apply_precheck() {
    local kind vm cause
    while IFS=$'\t' read -r kind vm cause; do
        case "$kind" in
        start) _int_vm_set "$vm" '.steps.start = "to do" | .may_wait = true' ;;
        wait) _int_vm_set "$vm" '.may_wait = true' ;;
        block)
            _int_block "$vm" phase1 "$cause"
            if [[ "$(_int_vm_get "$vm" .link)" == true ]]; then _int_block "$vm" phase2 "$cause"; fi
            _int_raise "$EXIT_PRECONDITION"
            ;;
        esac
    done <<<"$INT_PRECHECK"
}

_int_start_vms() {
    local vm rc
    for vm in "${INT_VM_NAMES[@]}"; do
        [[ "$(_int_vm_get "$vm" .steps.start)" == "to do" ]] || continue
        log_info "starting $(_int_full_name "$vm")"
        rc=0
        _int_call start "$(_int_vm_get "$vm" .id)" >&2 || rc=$?
        if ((rc != 0)); then
            _int_fail_step "$vm" start "$rc" "the VM could not be started (exit $rc)"
            continue
        fi
        _int_step "$vm" start "done"
        _int_vm_set "$vm" '.state = "started" | .address = null'
        # a VM that others read from must have its address even when its own phases are done
        ((INT_CREATE_ONLY)) || _int_wait_address "$vm" || true
    done
}

# --- The plan --------------------------------------------------------------------------------

# _int_compute_steps: from the marks and the generation, what is done, to do or blocked.
_int_compute_steps() {
    local vm exists p1 p2 gen="$INT_GEN_ID" dep
    for vm in "${INT_VM_NAMES[@]}"; do
        exists="$(_int_vm_get "$vm" .id)"
        p1="$(_int_vm_get "$vm" '.marks.phase1')"
        p2="$(_int_vm_get "$vm" '.marks.phase2')"
        [[ -z "$exists" ]] || _int_resolve_address "$vm"
        [[ "$p1" == "$gen" && -n "$gen" ]] && _int_step "$vm" phase1 "done"
        if [[ "$(_int_vm_get "$vm" .link)" == true ]]; then
            [[ "$p2" == "$gen" && -n "$gen" ]] && _int_step "$vm" phase2 "done"
        fi
        # an existing VM that reports no address cannot be reached
        # (unless the integration says an address may still come: the VM is to be started, or has just booted)
        if [[ -n "$exists" && -z "$(_int_vm_get "$vm" .address)" && "$(_int_vm_get "$vm" .steps.phase1)" != "done" &&
            "$(_int_vm_get "$vm" .may_wait)" != true ]]; then
            _int_block "$vm" phase1 "no address: the place reports none and the target gives none"
        fi
    done
    for vm in "${INT_VM_NAMES[@]}"; do
        [[ "$(_int_vm_get "$vm" .link)" == true && "$(_int_vm_get "$vm" .steps.phase2)" == "to do" ]] || continue
        while IFS= read -r dep; do
            [[ -n "$dep" ]] || continue
            if [[ "$(_int_vm_get "$dep" .steps.phase1)" == blocked ]]; then
                _int_block "$vm" phase2 "the phase 1 of '$dep' is blocked"
            fi
        done < <(_int_vm_get "$vm" '.reads_from[]')
        if [[ "$(_int_vm_get "$vm" .steps.phase1)" == blocked ]]; then _int_block "$vm" phase2 "its own phase 1 is blocked"; fi
    done
}

_int_render() {
    local vm n fp row
    _int_say ""
    _int_say "$INT_VERB of the topology '$INT_TOPOLOGY' (VM names $(_int_full_name '<vm>'))"
    if [[ -n "$INT_GEN_ID" ]]; then
        if ((!INT_GEN_NEW)); then
            _int_say "Generation: resume $INT_GEN_ID (incomplete, its scripts are those of $INT_GEN_DIR)"
        elif [[ "$INT_VERB" != plan ]]; then
            _int_say "Generation: new generation $INT_GEN_ID (written in $INT_GEN_DIR)"
        else
            _int_say "Generation: new generation (a temporary $INT_GEN_ID: apply writes another one)"
        fi
        [[ -z "$INT_GEN_WHY" ]] || _int_say "  $INT_GEN_WHY"
    fi
    if [[ "$(jq 'length' <<<"$INT_CHECKS")" != 0 ]]; then
        _int_say "Checks of the place:"
        while IFS=$'\t' read -r ok text; do _int_say "  $([[ "$ok" == true ]] && echo 'ok  ' || echo 'FAIL') $text"; done < <(jq -r '.[] | [.ok, .text] | @tsv' <<<"$INT_CHECKS")
    fi
    _int_say "VMs:"
    while IFS= read -r row; do
        _int_say "  $row"
    done < <(jq -r '.[] | "\(.name) (\(.full_name)): \(.state), address \(.address // "-"); create: \(.steps.create)\(if .steps.start then ", start: " + .steps.start else "" end), phase 1: \(.steps.phase1), phase 2: \(.steps.phase2 // "-")"
        + ([.causes | to_entries[] | "\n      \(.key): \(.value)"] | join(""))' <<<"$INT_VMS")
    n="$(jq 'length' <<<"$INT_NOT_IN_CONFIG")"
    if ((n > 0)); then
        _int_say "Not in the configuration (ours, by their mark):"
        while IFS= read -r row; do _int_say "  $row"; done < <(jq -r '.[] | "\(.name): \(.state)"' <<<"$INT_NOT_IN_CONFIG")
    fi
    n="$(jq 'length' <<<"$INT_NOT_OURS")"
    if ((n > 0)); then
        _int_say "Not ours, same name (never touched):"
        while IFS= read -r row; do _int_say "  $row"; done < <(jq -r '.[]' <<<"$INT_NOT_OURS")
    fi
    for row in "${INT_NOTES[@]}"; do _int_say "Note: $row"; done
    if _int_fn notes; then
        while IFS= read -r row; do [[ -z "$row" ]] || _int_say "Note: $row"; done < <(_int_call notes "$INT_TARGET")
    fi
}

_int_json_doc() {
    jq -nc --arg cmd "$INT_VERB" --arg topo "$INT_TOPOLOGY" --arg prefix "$INT_PREFIX" --arg gid "$INT_GEN_ID" --arg gdir "$INT_GEN_DIR" --argjson new "$INT_GEN_NEW" \
        --argjson checks "$INT_CHECKS" --argjson vms "$INT_VMS" --argjson nic "$INT_NOT_IN_CONFIG" --argjson nours "$INT_NOT_OURS" \
        --argjson warnings "$INT_WARNINGS" --argjson code "$INT_CODE" --argjson ns "${INT_NEXT_STEPS:-null}" '{
        command: $cmd, topology: $topo, name_prefix: $prefix,
        generation: (if $gid == "" then null else {id: $gid, directory: $gdir, action: (if $new == 1 then "new" else "resume" end)} end),
        checks: $checks,
        vms: [$vms[] | {name, full_name, state, address, marks, steps, causes, failures}],
        not_in_configuration: [$nic[] | {name, state, marks}],
        not_ours: $nours,
        warnings: $warnings, exit_code: $code} + (if $ns == null then {} else {next_steps: $ns} end)'
}

_int_finish() {
    if ((INT_JSON)); then _int_json_doc; fi
    exit "$INT_CODE"
}

_int_to_do() {
    # whether the plan holds anything to create or run
    jq -e '[.[] | select(.steps.start == "to do" or .steps.create == "to do" or .steps.phase1 == "to do" or .steps.phase2 == "to do")] | length > 0' >/dev/null <<<"$INT_VMS"
}

_int_confirm() {
    local answer=""
    ((INT_YES)) && return 0
    printf '%s [y/N] ' "$1" >&2
    read -r answer || true
    [[ "$answer" == y || "$answer" == Y || "$answer" == yes ]]
}

# --- The lock per topology -------------------------------------------------------------------

# _int_lock: an exclusive flock on a file of the state directory of the user, named after the
# integration and the topology (apply and destroy; plan and status take none). A second run exits 4 at
# once and says who holds it: the holder writes its command and pid in the file once it has the lock.
_int_lock() {
    local dir="${XDG_STATE_HOME:-$HOME/.local/state}/easy-cs-ai" file holder
    command -v flock >/dev/null 2>&1 || _int_fail "$EXIT_PRECONDITION" "flock is needed to run $INT_VERB (util-linux): apt install util-linux"
    mkdir -p "$dir" 2>/dev/null || _int_fail "$EXIT_ERROR" "cannot create the state directory $dir"
    file="$dir/$INT_NAME-$INT_TOPOLOGY.lock"
    exec {INT_LOCK_FD}>>"$file" || _int_fail "$EXIT_ERROR" "cannot open the lock file $file"
    if ! flock -n "$INT_LOCK_FD"; then
        holder="$(head -n1 "$file" 2>/dev/null || true)"
        _int_fail "$EXIT_PRECONDITION" "another run holds the lock of the topology '$INT_TOPOLOGY' (${holder:-holder unknown}): wait for it to end ($file)"
    fi
    : >"$file"
    printf '%s %s (pid %s)\n' "$INT_NAME" "$INT_VERB" "$$" >"$file"
}

# --- plan ------------------------------------------------------------------------------------

_int_prepare_plan() {
    # everything up to the plan, with no write in the place
    _int_load_target 1
    ((!INT_LOCK)) || _int_lock
    _int_run_checks || { _int_render; _int_finish; }
    _int_validate_target_hosts
    _int_read_place
    _int_run_precheck || { _int_render; _int_render_sizes; _int_finish; }
    _int_prepare_generation
    _int_apply_precheck
    _int_compute_steps
    _int_check_sizes
    _int_validate_hosts_early
}

# the ssh and vm fields of the target, tested by deliver on a hosts document with the placeholder as
# the address of every VM, before the place is read (the format does not depend on the addresses).
_int_validate_target_hosts() {
    local f="$INT_TMP/hosts-target.json"
    _int_build_hosts "$f" placeholder
    _int_validate_hosts "$f"
}

# _int_known_address <vm>: the address of a VM, asked to the place when it has not been yet (a VM whose
# phase is already done is not asked by the phase loop); empty when there is none.
_int_known_address() {
    local vm="$1"
    [[ -n "$(_int_vm_get "$vm" .address)" ]] || _int_resolve_address "$vm"
    _int_vm_get "$vm" .address
}

# the format of the hosts document is checked by deliver before anything is created: a placeholder
# stands for an address the place will report.
_int_validate_hosts_early() {
    local f="$INT_TMP/hosts-check.json"
    _int_build_hosts "$f"
    _int_validate_hosts "$f" generation
}

# _int_build_hosts <file>: the hosts document, from the ssh section and the entries of the target and the
# addresses the place reports. deliver wants EVERY VM of the configuration in it, even those a run is not
# restricted to (`--only`): a VM with no address yet (not created, or the place reports none) is given
# a placeholder from the documentation range (RFC 5737), which is never contacted since that VM is
# neither selected nor the engine of a selected VM (a phase 2 is not run when an engine has no address).
# With "placeholder" as second argument no VM is asked its address: all get the placeholder.
_int_build_hosts() {
    local file="$1" vm addr entry doc
    doc="$(jq -nc --argjson t "$INT_TARGET_JSON" --arg id "$INT_IDENTITY" \
        '{schema_version: 1, ssh: ({user: $t.ssh.user, identity_file: $id} + (if $t.ssh | has("port") then {port: $t.ssh.port} else {} end)), vms: {}}')"
    for vm in "${INT_VM_NAMES[@]}"; do
        addr=""
        [[ "${2:-}" == placeholder ]] || addr="$(_int_known_address "$vm")"
        [[ -n "$addr" ]] || addr="$INT_PLACEHOLDER_ADDRESS"
        entry="$(_int_entry "$vm")"
        doc="$(jq -c --arg v "$vm" --arg a "$addr" --argjson e "$entry" \
            '.vms[$v] = ({address: $a} + ($e | with_entries(select(.key == "ssh_port" or .key == "host_key_fingerprint"))))' <<<"$doc")"
    done
    (umask 077 && printf '%s\n' "$doc" >"$file")
}

cmd_plan() {
    _int_prepare_plan
    _int_render
    _int_render_sizes
    _int_finish
}

# --- apply -----------------------------------------------------------------------------------

_int_wait_address() {
    # <vm>: wait up to the timeout for the address of a VM that runs
    local vm="$1" waited=0 interval="${EASY_CS_AI_WAIT_INTERVAL:-5}"
    while :; do
        _int_resolve_address "$vm"
        [[ -z "$(_int_vm_get "$vm" .address)" ]] || return 0
        ((waited < INT_TIMEOUT)) || return 1
        sleep "$interval"
        waited=$((waited + interval))
    done
}

# _int_mark <vm> <key> <value>: write a mark; a failure is a warning, not a failure of the VM.
_int_mark() {
    local id
    id="$(_int_vm_get "$1" .id)"
    if _int_call mark_write "$id" "$2" "$3" >/dev/null 2>&1; then
        _int_vm_set "$1" '.marks[$k] = $v' --arg k "$2" --arg v "$3"
    else
        _int_warn "the mark $2 of '$1' could not be written: the phase will run again next time, which the scripts allow"
    fi
}

_int_create_vms() {
    local vm id rc full entry
    for vm in "${INT_VM_NAMES[@]}"; do
        [[ "$(_int_vm_get "$vm" .steps.create)" == "to do" ]] || continue
        full="$(_int_full_name "$vm")"
        entry="$(_int_entry "$vm")"
        log_info "creating $full"
        rc=0
        id="$(_int_call create "$INT_TOPOLOGY" "$vm" "$full" "$entry")" || rc=$?
        if ((rc != 0)) || [[ -z "$id" ]]; then
            ((rc != 0)) || rc=1
            _int_fail_step "$vm" create "$rc" "the creation failed (exit $rc), nothing was removed"
            continue
        fi
        _int_vm_set "$vm" '.id = $id | .state = "created"' --arg id "$id"
        if _int_call mark_write "$id" topology "$INT_TOPOLOGY" >/dev/null 2>&1 &&
            _int_call mark_write "$id" vm "$vm" >/dev/null 2>&1 &&
            { [[ -z "$INT_VERSION" ]] || _int_call mark_write "$id" version "$INT_VERSION" >/dev/null 2>&1; }; then
            _int_vm_set "$vm" '.marks = {topology: $t, vm: $n}' --arg t "$INT_TOPOLOGY" --arg n "$vm"
            [[ -z "$INT_VERSION" ]] || _int_vm_set "$vm" '.marks.version = $v' --arg v "$INT_VERSION"
            _int_step "$vm" create "done"
        else
            _int_fail_step "$vm" create "$EXIT_ERROR" "created but the marks could not be written: it is reported, never adopted (remove it by hand)"
            _int_vm_set "$vm" '.id = null'
        fi
    done
}

# _int_run_phase <1|2>: deliver the phase to the VMs that need it; marks from its result.
_int_run_phase() {
    local phase="$1" vm set=() hosts dep res state code err cause marked ok soft rc
    for vm in "${INT_VM_NAMES[@]}"; do
        [[ "$(_int_vm_get "$vm" .steps.create)" == "done" ]] || {
            # blocked, not failed again: the failure of the creation is already counted (exit 1)
            if [[ "$(_int_vm_get "$vm" .steps.phase"$phase")" == "to do" ]]; then _int_block "$vm" "phase$phase" "the VM does not exist (its creation failed or was not asked)"; fi
            continue
        }
        [[ "$(_int_vm_get "$vm" .steps.phase"$phase")" == "to do" ]] || continue
        if [[ "$(_int_vm_get "$vm" .steps.start)" == failed ]]; then
            _int_block "$vm" "phase$phase" "the VM could not be started"
            continue
        fi
        if [[ -z "$(_int_vm_get "$vm" .address)" ]]; then
            log_info "waiting for the address of $vm (up to ${INT_TIMEOUT}s, --timeout-s)"
            if ! _int_wait_address "$vm"; then
                _int_block "$vm" "phase$phase" "no address: the wait for the address ended after ${INT_TIMEOUT}s (--timeout-s, ssh.wait_s), the place reports none and the target gives none"
                _int_raise "$EXIT_PRECONDITION"
                continue
            fi
        fi
        if ((phase == 2)); then
            ok=1 soft=0
            [[ "$(_int_vm_get "$vm" .steps.phase1)" == "done" ]] || { ok=0; _int_block "$vm" phase2 "its own phase 1 is not done"; }
            while IFS= read -r dep; do
                [[ -n "$dep" ]] || continue
                if [[ "$(_int_vm_get "$dep" .steps.phase1)" == "done" && -z "$(_int_known_address "$dep")" ]]; then
                    # deliver fetches its link file from it
                    ok=0
                    _int_block "$vm" phase2 "'$dep', which it reads from, has no address now (the place reports none and the target gives none)"
                elif [[ "$(_int_vm_get "$dep" .steps.phase1)" != "done" ]]; then
                    ok=0
                    [[ "$(_int_vm_get "$dep" .steps.create)" != failed ]] || soft=1
                    _int_block "$vm" phase2 "the phase 1 of '$dep', which it reads from, is not done"
                fi
            done < <(_int_vm_get "$vm" '.reads_from[]')
            ((ok)) || { ((soft)) || _int_raise "$EXIT_PRECONDITION"; continue; }
        fi
        set+=("$vm")
    done
    ((${#set[@]} > 0)) || return 0
    hosts="$INT_TMP/hosts-$phase.json"
    _int_build_hosts "$hosts"
    log_info "phase $phase on: ${set[*]}"
    _int_deliver "$phase" "$hosts" "${set[@]}"
    for vm in "${set[@]}"; do
        res="$(_int_deliver_result "$vm" "$phase")" || res=""
        IFS=$'\t' read -r state code err cause <<<"$res"
        marked=0
        case "$state" in
        done)
            _int_step "$vm" "phase$phase" "done"
            _int_mark "$vm" "phase$phase" "$INT_GEN_ID"
            marked=1
            ;;
        failed)
            # a script that fails is 1 (its own exit code is in the cause); an unreachable VM or a
            # refused host key is 4 and a failed transfer 5, as deliver reports them
            case "$err" in
            unreachable | host_key) rc="$EXIT_PRECONDITION" ;;
            transfer) rc="$EXIT_NETWORK" ;;
            *) rc="$EXIT_ERROR" ;;
            esac
            if [[ "$err" == script || "$err" == "-" ]]; then
                cause="the script failed (exit ${code:-?})"
            else
                cause="$err: ${cause:-failed}"
            fi
            _int_fail_step "$vm" "phase$phase" "$rc" "$cause"
            ;;
        blocked)
            _int_block "$vm" "phase$phase" "${cause:-blocked by deliver}"
            _int_raise "$EXIT_PRECONDITION"
            ;;
        *)
            # deliver did not report the VM: its own exit code says what happened
            rc="$INT_DELIVER_RC"
            ((rc != 0)) || rc=1
            if [[ -n "$INT_DELIVER_MESSAGE" ]]; then
                cause="deliver refused to run: $INT_DELIVER_MESSAGE (exit $INT_DELIVER_RC)"
            elif [[ -n "$cause" ]]; then
                cause="deliver did not run it ($state: $cause)"
            else
                cause="deliver reported nothing for this VM (exit $INT_DELIVER_RC)"
            fi
            _int_fail_step "$vm" "phase$phase" "$rc" "$cause"
            ;;
        esac
        : "$marked"
    done
    # deliver's own exit code is mapped as it is (its 1 is 1, its 4 is 4)
    _int_raise "$INT_DELIVER_RC"
}

cmd_apply() {
    if ((INT_DRY)); then
        cmd_plan
        return
    fi
    INT_LOCK=1
    _int_prepare_plan
    _int_render
    _int_render_sizes
    if ! _int_to_do; then
        log_info "nothing to do"
        INT_NEXT_STEPS="$(_int_remaining_steps)"
        _int_finish
    fi
    if ! _int_confirm "Apply this plan?"; then
        log_info "not confirmed, nothing changed"
        INT_CODE=1
        _int_finish
    fi
    if _int_fn prepare; then
        local rc=0
        _int_call prepare "$(_int_plan_json)" >&2 || rc=$?
        ((rc == 0)) || _int_fail "$rc" "the preparation failed (exit $rc), no VM was created or started"
    fi
    _int_create_vms
    _int_start_vms
    if ((!INT_CREATE_ONLY)); then
        _int_run_phase 1
        _int_run_phase 2
    fi
    _int_after_apply
    _int_finish
}

# --- The next steps ------------------------------------------------------------------------

# _int_remaining_steps: the `next_steps` of the generation (those of `script --json`, objects) that are
# not done, from the marks (docs/spec-multi-vm.md#next-steps): `run-install` when the phase 1 of some VM is
# not done; `copy-link-file`, `run-link` and `allow-network` until the phase 2 of the chat-interface VM of
# their link is done (allow-network could not have succeeded with the port closed). Prints a JSON array.
_int_remaining_steps() {
    local steps='[]'
    [[ ! -f "$INT_TMP/next-steps.json" ]] || steps="$(cat "$INT_TMP/next-steps.json")"
    jq -c --argjson vms "$INT_VMS" '
        def p2done($vm): any($vms[]; .name == $vm and .steps.phase2 == "done");
        [.[] | select(
            if .id == "run-install" then any($vms[]; .steps.phase1 != "done")
            elif .id == "run-link" then (p2done(.vm_ref) | not)
            elif .link != null then (p2done(.link.to) | not)
            else true end)]' <<<"$steps" 2>/dev/null || printf '[]'
}

# _int_render_next_steps <steps-json>: the title and the numbering are renumbered over what remains
_int_render_next_steps() {
    local n i line first
    n="$(jq 'length' <<<"$1")"
    ((n > 0)) || return 0
    _int_say ""
    _int_say "What is left to do:"
    for ((i = 0; i < n; i++)); do
        first=1
        while IFS= read -r line; do
            if ((first)); then _int_say "  $((i + 1)). $line"; first=0; else _int_say "     $line"; fi
        done < <(jq -r --argjson i "$i" '.[$i].text' <<<"$1")
    done
}

_int_after_apply() {
    local failed rest
    rest="$(_int_remaining_steps)"
    INT_NEXT_STEPS="$rest"
    _int_say ""
    _int_render
    failed="$(jq -r '[.[] | select(.steps.start == "failed" or .steps.create == "failed" or .steps.phase1 == "failed" or .steps.phase2 == "failed"
        or .steps.phase1 == "blocked" or .steps.phase2 == "blocked")] | length' <<<"$INT_VMS")"
    _int_render_next_steps "$rest"
    if ((INT_CODE != 0 || failed > 0)); then
        log_error "not everything succeeded; resume with: $INT_NAME apply $INT_CONFIG --target $INT_TARGET (from $PWD, the folder of the generation $INT_GEN_ID)"
        ((INT_CODE != 0)) || INT_CODE=1
    elif ((INT_CREATE_ONLY)); then
        log_info "the VMs exist; nothing was run on them (--create-only)"
    else
        _int_say "Done: every VM of the topology is created and delivered."
    fi
}

# --- status ----------------------------------------------------------------------------------

cmd_status() {
    local vm
    _int_load_target 0
    _int_run_checks || { _int_render; _int_finish; }
    _int_read_place
    for vm in "${INT_VM_NAMES[@]}"; do
        [[ -z "$(_int_vm_get "$vm" .id)" ]] || _int_resolve_address "$vm"
        # no generation here: a mark, whichever generation, is progress
        [[ -z "$(_int_vm_get "$vm" .marks.phase1)" ]] || _int_step "$vm" phase1 "done"
        [[ -z "$(_int_vm_get "$vm" .marks.phase2)" ]] || _int_step "$vm" phase2 "done"
    done
    _int_render
    _int_finish
}

# --- destroy ---------------------------------------------------------------------------------

cmd_destroy() {
    local row id vm addr port count=0 rc entry ids=() vms=() i remains=""
    _int_load_target 0
    ((INT_DRY)) || _int_lock
    _int_run_checks || { _int_render; _int_finish; }
    _int_read_place
    while IFS=$'\t' read -r vm id; do
        [[ -n "$id" ]] || continue
        ids+=("$id") vms+=("$vm")
    done < <(jq -r '.[] | select(.id != null) | [.name, .id] | @tsv' <<<"$INT_VMS")
    # then what the configuration no longer names: ours by its mark
    while IFS=$'\t' read -r vm id; do
        [[ -n "$id" ]] || continue
        ids+=("$id") vms+=("$vm")
    done < <(jq -r '.[] | [.name, .id] | @tsv' <<<"$INT_NOT_IN_CONFIG")
    _int_render
    if _int_fn remains; then remains="$(_int_call remains "$INT_TOPOLOGY")"; fi
    if [[ -n "$remains" ]]; then
        _int_say "Left by VMs that no longer exist, to delete:"
        while IFS= read -r row; do _int_say "  $row"; done <<<"$remains"
    fi
    if ((${#ids[@]} == 0)) && [[ -z "$remains" ]]; then
        log_info "nothing of the topology '$INT_TOPOLOGY' exists: nothing to destroy"
        _int_finish
    fi
    if ((${#ids[@]} > 0)) && _int_fn destroy_note; then _int_say "Disks: $(_int_call destroy_note)"; fi
    if ((INT_DRY)); then _int_finish; fi
    local question="Destroy the ${#ids[@]} VM(s) above?"
    [[ -z "$remains" ]] || question="Destroy the ${#ids[@]} VM(s) and delete what is listed above?"
    if ! _int_confirm "$question"; then
        log_info "not confirmed, nothing changed"
        INT_CODE=1
        _int_finish
    fi
    for i in "${!ids[@]}"; do
        id="${ids[$i]}" vm="${vms[$i]}"
        entry="$(_int_entry "$vm")"
        port="$(jq -r '.ssh_port // empty' <<<"$entry")"
        [[ -n "$port" ]] || port="$(jq -r '.ssh.port // 22' <<<"$INT_TARGET_JSON")"
        addr="$(jq -r '.address // empty' <<<"$entry")"
        [[ -n "$addr" ]] || addr="$(_int_call address "$id" 2>/dev/null || true)"
        rc=0
        _int_call destroy "$id" "$vm" || rc=$?
        if ((rc != 0)); then
            log_error "destroying '$vm' failed (exit $rc)"
            _int_raise "$rc"
            continue
        fi
        count=$((count + 1))
        if [[ -n "$addr" ]]; then
            _int_forget_host "$addr" "$port"
        else
            _int_warn "'$vm' reports no address: remove its line from the known_hosts of the tool by hand (ssh-keygen -R <address> -f ~/.config/easy-cs-ai/known_hosts)"
        fi
    done
    if [[ -n "$remains" ]]; then
        rc=0
        _int_call destroy_remains "$INT_TOPOLOGY" >&2 || rc=$?
        ((rc == 0)) || { log_error "deleting what was left failed (exit $rc)"; _int_raise "$rc"; }
    fi
    log_info "$count VM(s) destroyed"
    _int_finish
}

# --- Entry point -----------------------------------------------------------------------------

# integration_main <integration> <verb> <args…>
integration_main() {
    INT_NAME="${1:?integration_main: the name of the integration}"
    INT_VERB="${2:?integration_main: the verb}"
    shift 2
    case "$INT_VERB" in plan | apply | status | destroy) ;; *)
        printf 'Usage: %s <plan|apply|status|destroy> ...\n' "$INT_NAME" >&2
        exit "$EXIT_USAGE"
        ;;
    esac
    _require_jq
    _int_parse_args "$@"
    local fn
    for fn in check find create address mark_write mark_read destroy; do
        _int_fn "$fn" || _int_fail "$EXIT_ERROR" "the integration '$INT_NAME' does not provide ${INT_NAME}_$fn"
    done
    INT_TMP="$(mktemp -d)"
    trap _int_cleanup EXIT
    _int_read_config
    case "$INT_VERB" in
    plan) cmd_plan ;;
    apply) cmd_apply ;;
    status) cmd_status ;;
    destroy) cmd_destroy ;;
    esac
}
