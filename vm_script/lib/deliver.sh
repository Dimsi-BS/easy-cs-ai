#!/usr/bin/env bash
# easy-cs-ai deliver: runs the scripts of a generation on machines that already exist, by SSH
# (docs/spec-deliver.md). Reached through `easy-cs-ai deliver <config> --hosts <file> ...`.
#
# A layer of its own, small: it knows no cloud and no hypervisor, it reads a hosts document. An
# integration (cloudstack, kvm) never sources this file: it calls the command and reads its --json.
# The one function meant to be reused is deliver_validate_hosts (the validation of the hosts
# document), which an integration may source to check the document it builds.
#
# Nothing here prints an API key: the link files of the engine VMs go through a private temporary
# folder of this machine and are read by `jq` for their certificate names only.

DELIVER_HERE="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
readonly DELIVER_HERE

readonly DELIVER_RESULT_VERSION=1
readonly DELIVER_FINGERPRINT_RE='^SHA256:[A-Za-z0-9+/]{43}$'
readonly DELIVER_REMOTE_TMP=/tmp/easy-cs-ai-deliver
readonly DELIVER_REMOTE_LINK_DIR=/var/lib/easy-cs-ai

# --- The hosts document --------------------------------------------------------------------------

# deliver_validate_hosts <file> [<vm>...]: validate the hosts document (docs/spec-deliver.md#the-hosts-document).
# Succeeds (0) when it is valid and holds every VM named; otherwise prints each problem on stderr and
# returns 2. The VMs of the document that are not named are listed on stdout, one per line, so the
# caller can warn about them (an unknown VM is a warning, not an error). Needs `jq` only.
deliver_validate_hosts() {
    local file="$1" errors unknown
    shift
    [[ -r "$file" ]] || {
        printf '[ERROR] cannot read the hosts document %s\n' "$file" >&2
        return 2
    }
    jq -e 'type == "object"' "$file" >/dev/null 2>&1 || {
        printf '[ERROR] the hosts document %s is not a JSON object\n' "$file" >&2
        return 2
    }
    # shellcheck disable=SC2016  # a jq program
    errors="$(jq -r --arg fp "$DELIVER_FINGERPRINT_RE" '
      def isport: type == "number" and . == floor and . >= 1 and . <= 65535;
      def isaddr: type == "string" and test("^[A-Za-z0-9][A-Za-z0-9._:-]*$");
      [
        (if .schema_version != 1 then "schema_version must be 1" else empty end),
        (if (.ssh | type) != "object" then "ssh must be an object (user, identity_file, port)"
         else
           (if (.ssh.user | type) != "string" or (.ssh.user | test("^[A-Za-z_][A-Za-z0-9._-]*$") | not) then "ssh.user must be a user name" else empty end),
           (if .ssh | has("identity_file") then (if (.ssh.identity_file | type) != "string" or (.ssh.identity_file | length == 0) or (.ssh.identity_file | startswith("-")) then "ssh.identity_file must be a path" else empty end) else empty end),
           (if .ssh | has("port") then (if (.ssh.port | isport) then empty else "ssh.port must be a port number (1-65535)" end) else empty end),
           (if .ssh | has("ssh_extra_options") then "ssh.ssh_extra_options is not accepted in this version: the options of ssh are fixed by the command" else empty end)
         end),
        (if has("ssh_extra_options") then "ssh_extra_options is not accepted in this version: the options of ssh are fixed by the command" else empty end),
        (if (.vms | type) != "object" or (.vms | length) == 0 then "vms must be an object with one entry per VM"
         else
           (.vms | to_entries[] | .key as $k | .value as $v
             | if ($v | type) != "object" then "vms.\($k) must be an object"
               else
                 (if ($v.address | isaddr) then empty else "vms.\($k).address must be a host name or an address" end),
                 (if $v | has("ssh_port") then (if ($v.ssh_port | isport) then empty else "vms.\($k).ssh_port must be a port number (1-65535)" end) else empty end),
                 (if $v | has("host_key_fingerprint") then
                    (if ($v.host_key_fingerprint | type) == "string" and ($v.host_key_fingerprint | test($fp)) then empty
                     else "vms.\($k).host_key_fingerprint must be SHA256: followed by the base64 hash, as ssh-keygen -lf prints it" end)
                  else empty end),
                 (if $v | has("ssh_extra_options") then "vms.\($k).ssh_extra_options is not accepted in this version" else empty end)
               end)
         end)
      ] | .[]' "$file" 2>/dev/null)" || errors="the hosts document cannot be read"
    # the VMs asked for, missing from the document
    local vm
    if [[ -z "$errors" ]]; then
        for vm in "$@"; do
            [[ -n "$vm" ]] || continue
            jq -e --arg v "$vm" '.vms | has($v)' "$file" >/dev/null 2>&1 ||
                errors+="${errors:+$'\n'}the VM '$vm' of the configuration is missing from the hosts document"
        done
    fi
    if [[ -n "$errors" ]]; then
        while IFS= read -r vm; do printf '[ERROR] hosts document: %s\n' "$vm" >&2; done <<<"$errors"
        return 2
    fi
    unknown="$(jq -r --argjson want "$(printf '%s\n' "$@" | jq -R . | jq -sc 'map(select(. != ""))')" '.vms | keys[] | select(. as $k | $want | index($k) | not)' "$file")"
    [[ -z "$unknown" ]] || { [[ $# -eq 0 ]] || printf '%s\n' "$unknown"; }
    return 0
}

# --- State of a run -----------------------------------------------------------------------------

DELIVER_CONFIG="" DELIVER_HOSTS_FILE="" DELIVER_GEN_ARG="" DELIVER_PHASE="" DELIVER_TIMEOUT=300
DELIVER_YES=0 DELIVER_DRY=0 DELIVER_JSON=0
DELIVER_ONLY=()
DELIVER_SCRIPT_ARGS=()   # --package-* and --upgrade, only used when a generation is made
DELIVER_HOSTS="" DELIVER_GEN_DIR="" DELIVER_GEN_ID=""
DELIVER_VMS=()           # the VMs of the configuration, in file order
DELIVER_LINKS='[]'       # [{from_vm, to_vm}] of the configuration
DELIVER_WARNINGS='[]'
DELIVER_RUN="" DELIVER_KH=""
DELIVER_PIDS=()          # the background runs, one per VM and phase

deliver_usage() {
    cat <<'EOF'
Usage: deliver <config> --hosts <hosts-file> [options]

Runs the scripts of a generation on machines that already exist, by SSH: the phase 1
script on every VM (in parallel), then, for each chat-interface VM that has one, the link
files of the engine VMs it reads from are carried to it and its phase 2 script is run.
The VMs and their addresses come from the hosts document; nothing else is known about
where they are. The scripts are re-runnable: running deliver again is safe.

  --hosts <file>        the hosts document (schema_version 1: ssh, vms), required
  --generation <dir>    the existing folder of a generation to deliver (what you reviewed);
                        without it, a new one is generated in the current folder
  --phase 1|2           only that phase (with 2, phase 1 is trusted to be done)
  --only <vm>           only this VM (repeatable)
  --timeout-s <s>       seconds to wait for a VM to answer on SSH (default 300; exit 4)
  --yes                 do not ask for confirmation
  --dry-run             print what would be copied and run; connect to nothing, write nothing
  --json                print one JSON document on stdout: per VM and phase, done, failed
                        (exit code and log) or blocked (what it waits for)
  --package-url, --package-version, --package-format, --package-sha256, --package-file, --upgrade
                        passed to `script` when a generation is made (not with --generation)
  --help --version --verbose

Host keys: trust on first use in ~/.config/easy-cs-ai/known_hosts (a changed key is
refused), or the key pinned by the host_key_fingerprint of a VM. No password, no agent
forwarding. Logs: <generation>/logs/<phase>-<vm>.log (mode 0600).
Exit codes: 0 done, 1 a script failed, 2 usage or invalid file, 4 a VM unreachable, a host
key refused or a phase 2 blocked, 5 network error.
EOF
}

deliver_fail() {
    # deliver_fail <code> <message> [<hint>]: the error, as JSON with --json, then exit.
    local code="$1" msg="$2" hint="${3:-}"
    if ((DELIVER_JSON)); then
        jq -nc --argjson sv "$DELIVER_RESULT_VERSION" --argjson exit "$code" --arg m "$msg" \
            '{schema_version: $sv, command: "deliver", ok: false, exit: $exit, message: $m}'
    fi
    log_error "$msg (exit $code)"
    [[ -z "$hint" ]] || printf 'hint: %s\n' "$hint" >&2
    exit "$code"
}

deliver_parse_args() {
    local arg
    while [[ $# -gt 0 ]]; do
        arg="$1"
        shift
        case "$arg" in
        --help) deliver_usage; exit 0 ;;
        --version) printf '%s\n' "${GENERATOR_VERSION:-0.1.0}"; exit 0 ;;
        --verbose) export EASY_CS_AI_VERBOSE=1 ;;
        --dry-run) DELIVER_DRY=1 ;;
        --json) DELIVER_JSON=1 ;;
        --yes | -y) DELIVER_YES=1 ;;
        --upgrade) DELIVER_SCRIPT_ARGS+=(--upgrade) ;;
        --hosts | --generation | --phase | --only | --timeout-s | --package-url | --package-version | --package-format | --package-sha256 | --package-file)
            [[ $# -gt 0 ]] || deliver_fail "$EXIT_USAGE" "$arg needs a value"
            case "$arg" in
            --hosts) DELIVER_HOSTS_FILE="$1" ;;
            --generation) DELIVER_GEN_ARG="$1" ;;
            --phase) DELIVER_PHASE="$1" ;;
            --only) DELIVER_ONLY+=("$1") ;;
            --timeout-s) DELIVER_TIMEOUT="$1" ;;
            *) DELIVER_SCRIPT_ARGS+=("$arg" "$1") ;;
            esac
            shift
            ;;
        --timeout) deliver_fail "$EXIT_USAGE" "--timeout was renamed --timeout-s (the unit is in the name)" ;;
        -*) deliver_fail "$EXIT_USAGE" "unknown argument: $arg" ;;
        *)
            [[ -z "$DELIVER_CONFIG" ]] || deliver_fail "$EXIT_USAGE" "one configuration file at a time"
            DELIVER_CONFIG="$arg"
            ;;
        esac
    done
    [[ -n "$DELIVER_CONFIG" ]] ||
        deliver_fail "$EXIT_USAGE" "deliver needs a configuration file" "easy-cs-ai deliver <config> --hosts <hosts-file>"
    [[ -n "$DELIVER_HOSTS_FILE" ]] ||
        deliver_fail "$EXIT_USAGE" "deliver needs --hosts <hosts-file>" "the hosts document says where each VM of the configuration is"
    case "$DELIVER_PHASE" in "" | 1 | 2) ;; *) deliver_fail "$EXIT_USAGE" "--phase must be 1 or 2" ;; esac
    [[ "$DELIVER_TIMEOUT" =~ ^[0-9]+$ ]] || deliver_fail "$EXIT_USAGE" "--timeout-s needs a number of seconds"
    if [[ -n "$DELIVER_GEN_ARG" && ${#DELIVER_SCRIPT_ARGS[@]} -gt 0 ]]; then
        deliver_fail "$EXIT_USAGE" "the package options go to the generation, which --generation does not make"
    fi
}

# --- The configuration and the generation --------------------------------------------------------

# deliver_load_config: the VMs and the links between them. The configuration itself is validated by
# `easy-cs-ai config validate` when the CLI is known (EASY_CS_AI_CLI), with the checks of the generator.
deliver_load_config() {
    [[ -r "$DELIVER_CONFIG" ]] || deliver_fail "$EXIT_USAGE" "cannot read $DELIVER_CONFIG"
    jq -e 'type == "object" and (.vms | type) == "array" and (.vms | length) > 0' "$DELIVER_CONFIG" >/dev/null 2>&1 ||
        deliver_fail "$EXIT_USAGE" "$DELIVER_CONFIG is not a configuration (a JSON object with a list of VMs)"
    if [[ -n "${EASY_CS_AI_CLI:-}" ]]; then
        bash "$EASY_CS_AI_CLI" config validate "$DELIVER_CONFIG" --target fresh --json >/dev/null 2>&1 ||
            deliver_fail "$EXIT_USAGE" "$DELIVER_CONFIG is not a valid configuration" "check it: easy-cs-ai config validate $DELIVER_CONFIG --target fresh"
    fi
    mapfile -t DELIVER_VMS < <(jq -r '.vms[] | .name // ""' "$DELIVER_CONFIG")
    local vm
    for vm in "${DELIVER_VMS[@]}"; do
        [[ -n "$vm" ]] || deliver_fail "$EXIT_USAGE" "a VM of the configuration has no name: the hosts document designates the VMs by name" "name it: easy-cs-ai config edit $DELIVER_CONFIG"
        [[ "$vm" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || deliver_fail "$EXIT_USAGE" "the name of the VM '$vm' is not usable as a file name"
    done
    # the links whose two ends are on different VMs: the chat-interface VM reads the engine VM's link file
    DELIVER_LINKS="$(jq -c '[(.links // [])[] | select(.model.vm_ref != .chat_interface.vm_ref) | {from_vm: .model.vm_ref, to_vm: .chat_interface.vm_ref}] | unique' "$DELIVER_CONFIG")"
}

# deliver_script_path <phase> <vm>: where the script of a phase of a VM is in the generation.
deliver_script_path() {
    if [[ "$1" == 1 ]]; then printf '%s/easy-cs-ai-1-install-%s.sh' "$DELIVER_GEN_DIR" "$2"
    else printf '%s/easy-cs-ai-2-link-%s.sh' "$DELIVER_GEN_DIR" "$2"; fi
}

# deliver_has_phase2 <vm>: the VM reads from at least one engine VM, so it has a link script.
deliver_has_phase2() { jq -e --arg v "$1" 'map(select(.to_vm == $v)) | length > 0' <<<"$DELIVER_LINKS" >/dev/null; }

# deliver_engines_of <vm>: the engine VMs the VM reads from, one per line.
deliver_engines_of() { jq -r --arg v "$1" '.[] | select(.to_vm == $v) | .from_vm' <<<"$DELIVER_LINKS" | sort -u; }

# deliver_generation: the folder of the generation, given or made by `script`.
deliver_generation() {
    local out rc=0 vm
    if [[ -n "$DELIVER_GEN_ARG" ]]; then
        [[ -d "$DELIVER_GEN_ARG" ]] || deliver_fail "$EXIT_USAGE" "--generation must be an existing folder: $DELIVER_GEN_ARG"
        DELIVER_GEN_DIR="$(cd "$DELIVER_GEN_ARG" && pwd)"
        DELIVER_GEN_ID="${DELIVER_GEN_DIR##*/}"
    else
        if ((DELIVER_DRY)); then
            DELIVER_GEN_DIR="" DELIVER_GEN_ID=""
            return 0
        fi
        [[ -n "${EASY_CS_AI_CLI:-}" ]] || deliver_fail "$EXIT_ERROR" "cannot generate: the CLI is unknown (give --generation <folder>)"
        out="$(bash "$EASY_CS_AI_CLI" script "$DELIVER_CONFIG" --json --output-in . "${DELIVER_SCRIPT_ARGS[@]}")" || rc=$?
        ((rc == 0)) || deliver_fail "$rc" "the scripts could not be generated (see above)"
        DELIVER_GEN_DIR="$(jq -r '.directory // empty' <<<"$out")"
        DELIVER_GEN_ID="$(jq -r '.generation // empty' <<<"$out")"
        [[ -d "$DELIVER_GEN_DIR" ]] || deliver_fail "$EXIT_ERROR" "the generation folder is not where script says it is"
        DELIVER_GEN_DIR="$(cd "$DELIVER_GEN_DIR" && pwd)"
        log_info "generated $DELIVER_GEN_DIR"
    fi
    for vm in "${DELIVER_VMS[@]}"; do
        [[ -f "$(deliver_script_path 1 "$vm")" ]] || deliver_fail "$EXIT_USAGE" "no install script for $vm in $DELIVER_GEN_DIR (is it the generation of this configuration?)"
        if deliver_has_phase2 "$vm"; then
            [[ -f "$(deliver_script_path 2 "$vm")" ]] || deliver_fail "$EXIT_USAGE" "no link script for $vm in $DELIVER_GEN_DIR (is it the generation of this configuration?)"
        fi
    done
}

# --- The connection ------------------------------------------------------------------------------

# The hosts document is read once into these tables (a jq per call would be slow where a process costs):
# per VM the address, the port and the fingerprint; for ssh the user and the identity file.
declare -A DELIVER_ADDR=() DELIVER_VMPORT=() DELIVER_FP=()
DELIVER_USER="" DELIVER_IDENTITY=""

deliver_index_hosts() {
    local vm addr port fp
    DELIVER_USER="$(jq -r '.ssh.user' <<<"$DELIVER_HOSTS")"
    DELIVER_IDENTITY="$(jq -r '.ssh.identity_file // ""' <<<"$DELIVER_HOSTS")"
    while IFS=$'\t' read -r vm addr port fp; do
        DELIVER_ADDR[$vm]="$addr" DELIVER_VMPORT[$vm]="$port" DELIVER_FP[$vm]="$fp"
    done < <(jq -r '.ssh.port as $p | .vms | to_entries[] | [.key, .value.address, (.value.ssh_port // $p // 22), (.value.host_key_fingerprint // "")] | @tsv' <<<"$DELIVER_HOSTS")
}

# deliver_vm_field <vm> address|host_key_fingerprint
deliver_vm_field() {
    case "$2" in
    address) printf '%s' "${DELIVER_ADDR[$1]}" ;;
    host_key_fingerprint) printf '%s' "${DELIVER_FP[$1]}" ;;
    esac
}

# deliver_ssh_field user|identity_file [<default>]
deliver_ssh_field() {
    case "$1" in
    user) printf '%s' "$DELIVER_USER" ;;
    identity_file) printf '%s' "${DELIVER_IDENTITY:-${2:-}}" ;;
    esac
}

deliver_port() { printf '%s' "${DELIVER_VMPORT[$1]}"; }

# deliver_hostspec <vm>: the name known_hosts uses for the VM.
deliver_hostspec() {
    local addr port
    addr="$(deliver_vm_field "$1" address)"
    port="$(deliver_port "$1")"
    if [[ "$port" == 22 ]]; then printf '%s' "$addr"; else printf '[%s]:%s' "$addr" "$port"; fi
}

deliver_is_root() { [[ "$(deliver_ssh_field user)" == root ]]; }

# deliver_ssh_opts <vm> <tool>: the options of ssh or scp, in DELIVER_OPTS. They are fixed by the command.
DELIVER_OPTS=()
deliver_ssh_opts() {
    local vm="$1" tool="$2" mode identity port
    mode=accept-new
    [[ -z "$(deliver_vm_field "$vm" host_key_fingerprint)" ]] || mode=yes
    port="$(deliver_port "$vm")"
    identity="$(deliver_ssh_field identity_file)"
    DELIVER_OPTS=(-o BatchMode=yes -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no
        -o ForwardAgent=no -o ForwardX11=no -o IdentitiesOnly=yes
        -o "UserKnownHostsFile=$DELIVER_KH" -o GlobalKnownHostsFile=/dev/null
        -o "StrictHostKeyChecking=$mode" -o ConnectTimeout=5 -o ServerAliveInterval=15 -o LogLevel=ERROR)
    if [[ "$tool" == scp ]]; then DELIVER_OPTS+=(-P "$port"); else DELIVER_OPTS+=(-p "$port"); fi
    if [[ -n "$identity" ]]; then
        identity="${identity/#\~/$HOME}"
        DELIVER_OPTS+=(-i "$identity")
    fi
}

# deliver_target <vm>: user@address for ssh, user@[address] for scp when it is an IPv6 address.
deliver_target() {
    local addr
    addr="$(deliver_vm_field "$1" address)"
    if [[ "$2" == scp && "$addr" == *:* ]]; then addr="[$addr]"; fi
    printf '%s@%s' "$(deliver_ssh_field user)" "$addr"
}

# deliver_ssh <vm> <remote command>: one command on the VM.
deliver_ssh() {
    local vm="$1"
    shift
    deliver_ssh_opts "$vm" ssh
    # shellcheck disable=SC2029  # the command is meant to expand on the VM
    ssh "${DELIVER_OPTS[@]}" "$(deliver_target "$vm" ssh)" "$@"
}

# deliver_scp <vm> <local file> <remote path>
deliver_scp() {
    local vm="$1" src="$2" dest="$3"
    deliver_ssh_opts "$vm" scp
    scp "${DELIVER_OPTS[@]}" "$src" "$(deliver_target "$vm" scp):$dest"
}

# deliver_pin <vm>: with a host_key_fingerprint, read the keys the VM offers, accept it only when one of
# them matches, and write that key alone to the known_hosts of the tool. Prints the reason on stdout and
# returns 1 when the VM is refused (nothing written), 2 when the VM did not answer yet (retry).
deliver_pin() {
    local vm="$1" fp spec port addr scan line seen="" f found="" held held_fp bad="" tmp
    fp="$(deliver_vm_field "$vm" host_key_fingerprint)"
    [[ -n "$fp" ]] || return 0
    addr="$(deliver_vm_field "$vm" address)"
    port="$(deliver_port "$vm")"
    spec="$(deliver_hostspec "$vm")"
    scan="$(ssh-keyscan -T 5 -p "$port" "$addr" 2>/dev/null | grep -v '^#')" || true
    [[ -n "$scan" ]] || return 2
    tmp="$(mktemp "$DELIVER_RUN/keyscan.XXXXXX")"
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        printf '%s\n' "$line" >"$tmp"
        f="$(ssh-keygen -lf "$tmp" 2>/dev/null | awk '{print $2}')" || true
        [[ -n "$f" ]] || continue
        seen+="${seen:+, }$f"
        if [[ "$f" == "$fp" && -z "$found" ]]; then
            read -r _ type key _ <<<"$line"
            found="$spec $type $key"
        fi
    done <<<"$scan"
    rm -f "$tmp"
    if [[ -z "$found" ]]; then
        printf 'the host key of %s (%s) is not the one expected: it offers %s, the hosts document expects %s; if the VM was really replaced, fix the fingerprint and remove its line from %s: ssh-keygen -R %s -f %s' \
            "$vm" "$spec" "${seen:-no key I can read}" "$fp" "$DELIVER_KH" "$spec" "$DELIVER_KH"
        return 1
    fi
    held="$(ssh-keygen -F "$spec" -f "$DELIVER_KH" 2>/dev/null | grep -v '^#')" || held=""
    if [[ -n "$held" ]]; then
        tmp="$(mktemp "$DELIVER_RUN/held.XXXXXX")"
        while IFS= read -r line; do
            [[ -n "$line" ]] || continue
            printf '%s\n' "$line" >"$tmp"
            held_fp="$(ssh-keygen -lf "$tmp" 2>/dev/null | awk '{print $2}')" || true
            [[ "$held_fp" == "$fp" ]] || bad="$held_fp"
        done <<<"$held"
        rm -f "$tmp"
        if [[ -n "$bad" || -z "$held_fp" ]]; then
            printf 'the known_hosts of the tool (%s) holds another key for %s (%s), the hosts document expects %s; if the VM was really replaced, remove its line: ssh-keygen -R %s -f %s' \
                "$DELIVER_KH" "$spec" "${bad:-unreadable}" "$fp" "$spec" "$DELIVER_KH"
            return 1
        fi
        return 0
    fi
    printf '%s\n' "$found" >>"$DELIVER_KH"
    return 0
}

# deliver_ready <vm>: wait for SSH on a VM (pinning its key first when a fingerprint is given), until it
# answers or --timeout-s. Succeeds, or returns 4 with the reason in DELIVER_REASON and the kind of the
# failure in DELIVER_KIND (unreachable, host_key).
DELIVER_REASON="" DELIVER_KIND=""
deliver_ready() {
    local vm="$1" end err rc addr port out last="" pinout
    addr="$(deliver_vm_field "$vm" address)"
    port="$(deliver_port "$vm")"
    end=$((SECONDS + DELIVER_TIMEOUT))
    while :; do
        pinout="$(deliver_pin "$vm")" && rc=0 || rc=$?
        if ((rc == 1)); then
            DELIVER_KIND=host_key DELIVER_REASON="$pinout"
            return 4
        elif ((rc == 0)); then
            err="$(deliver_ssh "$vm" true 2>&1 >/dev/null)" && return 0
            if [[ "$err" == *"REMOTE HOST IDENTIFICATION HAS CHANGED"* || "$err" == *"Host key verification failed"* ||
                "$err" == *"host key for"*"has changed"* ]]; then
                DELIVER_KIND=host_key
                DELIVER_REASON="the host key of $vm ($(deliver_hostspec "$vm")) changed: it is refused. If the VM was really replaced, remove its line from $DELIVER_KH: ssh-keygen -R $(deliver_hostspec "$vm") -f $DELIVER_KH"
                return 4
            fi
            last="${err##*$'\n'}"
        fi
        if ((SECONDS >= end)); then
            DELIVER_KIND=unreachable
            DELIVER_REASON="$vm ($addr) does not answer on SSH after ${DELIVER_TIMEOUT}s: open the port $port to this machine${last:+ (last error: $last)}"
            return 4
        fi
        sleep "${EASY_CS_AI_DELIVER_RETRY_DELAY:-3}"
    done
}

# --- Results -------------------------------------------------------------------------------------

# deliver_result <phase> <vm> <json>: record the outcome of a phase of a VM.
deliver_result() { printf '%s\n' "$3" >"$DELIVER_RUN/res-$1-$2.json"; }

# deliver_outcome <phase> <vm>: the recorded outcome, or null.
deliver_outcome() { if [[ -f "$DELIVER_RUN/res-$1-$2.json" ]]; then cat "$DELIVER_RUN/res-$1-$2.json"; else printf 'null'; fi; }

deliver_state_of() { jq -r '.state // "none"' <<<"$(deliver_outcome "$1" "$2")"; }

# deliver_error_result <phase> <vm>: the failure of the connection, from DELIVER_KIND and DELIVER_REASON.
deliver_error_result() {
    deliver_result "$1" "$2" "$(jq -nc --arg k "$DELIVER_KIND" --arg r "$DELIVER_REASON" '{state: "failed", error: $k, exit_code: 4, message: $r}')"
    log_error "$2: $DELIVER_REASON"
}

# --- Running a script: the detached run ----------------------------------------------------------
# (docs/decision-deliver-detached-run.md, option C). A script is not run in the SSH session: it is
# started as a transient systemd unit (easy-cs-ai-phase<N>) in a fixed folder of the VM and `deliver`
# only follows its log. A lost connection stops the following, never the install; a later `deliver`
# finds the unit again.

# the unit and the folder of a phase, fixed so that a later deliver can find a run
deliver_unit() { printf 'easy-cs-ai-phase%s' "$1"; }
deliver_remote_dir() { printf '%s/phase%s' "$DELIVER_REMOTE_TMP" "$1"; }
# deliver_sudo: the prefix of a command that needs root on the VM
deliver_sudo() { deliver_is_root || printf 'sudo '; }

# deliver_sha256 <file>
deliver_sha256() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

# deliver_log_file <phase> <vm>: the log of the phase.
deliver_log_file() {
    local f="$DELIVER_GEN_DIR/logs/$1-$2.log"
    printf '%s' "$f"
}

# deliver_probe <vm> <phase>: what the VM holds for the phase, in DELIVER_P: systemd (yes|no: systemd as
# init and systemd-run), the unit's ActiveState, SubState, MainPID, Result and ExecMainStatus, and from the
# folder sha (of the script), rc (the exit code written by the wrapper) and dir (yes|no). Returns 1 when
# the connection failed.
declare -A DELIVER_P=()
deliver_probe() {
    local vm="$1" phase="$2" d u snippet out k v
    d="$(deliver_remote_dir "$phase")"
    u="$(deliver_unit "$phase")"
    DELIVER_P=([systemd]=no [ActiveState]=inactive [SubState]=dead [MainPID]=0 [Result]="" [ExecMainStatus]="" [sha]="" [rc]="" [dir]=no)
    snippet="u=$u; d=$d; if [ -d /run/systemd/system ] && command -v systemd-run >/dev/null 2>&1; then echo systemd=yes; else echo systemd=no; fi"
    snippet+="; systemctl show -p ActiveState -p SubState -p MainPID -p Result -p ExecMainStatus \"\$u\" 2>/dev/null"
    snippet+="; [ -f \"\$d/sha\" ] && echo \"sha=\$(cat \"\$d/sha\")\"; [ -f \"\$d/rc\" ] && echo \"rc=\$(cat \"\$d/rc\")\"; [ -d \"\$d\" ] && echo dir=yes; true"
    out="$(deliver_ssh "$vm" "$(deliver_sudo)bash -c '$snippet'" 2>/dev/null)" || return 1
    while IFS='=' read -r k v; do
        case "$k" in
        systemd | ActiveState | SubState | MainPID | Result | ExecMainStatus | sha | rc | dir) DELIVER_P[$k]="$v" ;;
        esac
    done <<<"$out"
    return 0
}

# deliver_is_running: the last probe shows a unit that has not ended (no rc, and the unit alive)
deliver_is_running() {
    [[ -z "${DELIVER_P[rc]}" ]] || return 1
    case "${DELIVER_P[ActiveState]}" in active | activating | reloading) return 0 ;; esac
    return 1
}

# deliver_remote_clean <vm> <phase>: stop and forget the unit, remove the folder (script, link files, log).
deliver_remote_clean() {
    local vm="$1" phase="$2" u d
    u="$(deliver_unit "$phase")"
    d="$(deliver_remote_dir "$phase")"
    deliver_ssh "$vm" "$(deliver_sudo)bash -c 'systemctl stop $u >/dev/null 2>&1; systemctl reset-failed $u >/dev/null 2>&1; rm -rf $d'" >/dev/null 2>&1
}

# deliver_stream <vm> <phase> <tail options>: the log of the VM from the byte already received, appended to
# the log of the phase and, prefixed, shown. Returns the status of ssh.
deliver_stream() {
    local vm="$1" phase="$2" opts="$3" log recv off rc
    log="$(deliver_log_file "$phase" "$vm")"
    recv="$DELIVER_RUN/recv-$phase-$vm"
    off="$(($(wc -c <"$recv")))"
    deliver_ssh "$vm" "$(deliver_sudo)tail -c +$((off + 1)) $opts $(deliver_remote_dir "$phase")/run.log" 2>/dev/null |
        tee -a "$log" "$recv" | awk -v p="[$vm] " '{ print p $0; fflush() }' >&2
    rc="${PIPESTATUS[0]}"
    return "$rc"
}

# deliver_follow <vm> <phase>: follow the unit of the phase to its end, reconnecting when the connection
# drops. Returns 0 when it ended (DELIVER_RC the exit code of the script, DELIVER_NOTE what else is known),
# 4 when the connection could not be re-established (DELIVER_KIND and DELIVER_REASON; the install goes on
# on the VM).
DELIVER_NOTE=""
deliver_follow() {
    local vm="$1" phase="$2" pid result status
    : >"$DELIVER_RUN/recv-$phase-$vm"
    printf '%s %s\n' "$vm" "$phase" >"$DELIVER_RUN/running-$phase-$vm"
    while :; do
        if ! deliver_probe "$vm" "$phase"; then
            if ! deliver_ready "$vm"; then
                DELIVER_REASON="the connection to $vm was lost and could not be re-established: $DELIVER_REASON. The phase $phase goes on on the VM: run deliver again to re-attach to it"
                DELIVER_KIND=unreachable
                : >"$DELIVER_RUN/still-$phase-$vm"
                rm -f "$DELIVER_RUN/running-$phase-$vm"
                return 4
            fi
            continue
        fi
        if ! deliver_is_running; then
            # ended: what was not read yet (a failure of the connection here is a loop again)
            deliver_stream "$vm" "$phase" "" || continue
            break
        fi
        pid="${DELIVER_P[MainPID]}"
        if [[ "$pid" =~ ^[0-9]+$ ]] && ((pid > 0)); then
            deliver_stream "$vm" "$phase" "-F --pid=$pid" || sleep "${EASY_CS_AI_DELIVER_RETRY_DELAY:-3}"
        else
            sleep "${EASY_CS_AI_DELIVER_RETRY_DELAY:-3}"
        fi
    done
    rm -f "$DELIVER_RUN/running-$phase-$vm"
    deliver_read_result
}

# deliver_read_result: the exit code of the last probe's run: rc (written by the wrapper), then the
# ExecMainStatus of the unit; neither means the run was interrupted. Sets DELIVER_RC and DELIVER_NOTE.
deliver_read_result() {
    local result="${DELIVER_P[Result]}" status="${DELIVER_P[ExecMainStatus]}"
    DELIVER_NOTE=""
    if [[ "${DELIVER_P[rc]}" =~ ^[0-9]+$ ]]; then
        DELIVER_RC="${DELIVER_P[rc]}"
    elif [[ "$status" =~ ^[0-9]+$ && "$status" != 0 ]]; then
        DELIVER_RC="$status"
    else
        DELIVER_RC=1
        DELIVER_NOTE="the run was interrupted on the VM (the unit ended without writing a result: it was stopped, or the VM restarted); run it again"
    fi
    if ((DELIVER_RC != 0)) && [[ -n "$result" && "$result" != success ]]; then
        DELIVER_NOTE="${DELIVER_NOTE:+$DELIVER_NOTE; }the unit's result is $result"
    fi
    return 0
}

# deliver_log_header <phase> <vm> [<what>]
deliver_log_header() {
    local log
    log="$(deliver_log_file "$1" "$2")"
    (
        umask 077
        mkdir -p "$DELIVER_GEN_DIR/logs"
        printf '=== %s: phase %s on %s%s ===\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$2" "${3:+, $3}" >>"$log"
    )
    chmod 600 "$log"
}

# deliver_remote_run <phase> <vm> <script> [<files to copy>...] -- [<script args>...]: run the script on the
# VM in its transient unit and follow it to the end (docs/spec-deliver.md#rules-of-the-connection).
# What the VM already holds for the phase decides: a unit still running (the same script) is re-attached to,
# an ended one nobody read (the same script) is reported and consumed, anything else is discarded and the
# script is copied and started. Returns
#   0 the run ended: DELIVER_RC is the exit code of the script, DELIVER_NOTE what else is known;
#   4 DELIVER_KIND (unreachable) and DELIVER_REASON: the VM cannot be used (the connection lost, no systemd);
#   5 something could not be copied or started (DELIVER_REASON);
#   6 blocked: another script is still running there (DELIVER_REASON).
DELIVER_RC=0
deliver_remote_run() {
    local phase="$1" vm="$2" script="$3" d u name sha out file runner cmd
    local -a files=() sargs=()
    shift 3
    while [[ $# -gt 0 && "$1" != -- ]]; do files+=("$1"); shift; done
    [[ "${1:-}" != -- ]] || shift
    sargs=("$@")
    d="$(deliver_remote_dir "$phase")"
    u="$(deliver_unit "$phase")"
    name="${script##*/}"
    sha="$(deliver_sha256 "$script")"
    if ! deliver_probe "$vm" "$phase"; then
        DELIVER_KIND=unreachable DELIVER_REASON="the connection to $vm failed before anything was copied"
        return 4
    fi
    if [[ "${DELIVER_P[systemd]}" != yes ]]; then
        DELIVER_KIND=unreachable
        DELIVER_REASON="$vm has no systemd as init or no systemd-run: deliver runs each script in a transient systemd unit, and the scripts need systemd anyway. Nothing was copied"
        return 4
    fi
    if deliver_is_running; then
        if [[ "${DELIVER_P[sha]}" != "$sha" ]]; then
            DELIVER_REASON="a run of another script is still active on $vm (unit $u): wait for it, or stop it with: ssh $(deliver_target "$vm" ssh) $(deliver_sudo)systemctl stop $u"
            return 6
        fi
        log_info "$vm: phase $phase is still running there: re-attaching"
        deliver_log_header "$phase" "$vm" "re-attached, output replayed from the start"
        deliver_follow "$vm" "$phase" || return $?
        deliver_remote_clean "$vm" "$phase" || log_warn "$vm: could not remove $d (the copy of the script and the log of the run)"
        return 0
    fi
    if [[ "${DELIVER_P[dir]}" == yes || -n "${DELIVER_P[rc]}" ]]; then
        if [[ "${DELIVER_P[sha]}" == "$sha" ]]; then
            log_info "$vm: phase $phase already ran there and nobody read its result: reported, not run again"
            deliver_log_header "$phase" "$vm" "result of an earlier run, output replayed from the start"
            : >"$DELIVER_RUN/recv-$phase-$vm"
            deliver_stream "$vm" "$phase" "" || {
                DELIVER_KIND=unreachable DELIVER_REASON="the connection to $vm was lost while reading the result of the earlier run (it is kept there: run deliver again)"
                return 4
            }
            deliver_read_result
            deliver_remote_clean "$vm" "$phase" || log_warn "$vm: could not remove $d"
            return 0
        fi
        log_info "$vm: discarding what an earlier run of another script left in $d"
    fi
    # a fresh run: the private folder (0700, ours until the unit starts), the script, the files, the wrapper
    out="$(deliver_ssh "$vm" "umask 077 && mkdir -p $DELIVER_REMOTE_TMP && [ \"\$(stat -c %u:%a $DELIVER_REMOTE_TMP)\" = \"\$(id -u):700\" ] && $(deliver_sudo)bash -c 'systemctl stop $u >/dev/null 2>&1; systemctl reset-failed $u >/dev/null 2>&1; rm -rf $d' && mkdir -m 700 $d" 2>&1)" || {
        DELIVER_REASON="cannot create $d on $vm (it must be in a folder $DELIVER_REMOTE_TMP that this user owns, 0700)${out:+: ${out##*$'\n'}}"
        return 5
    }
    runner="$DELIVER_RUN/run-$phase-$vm.sh"
    # shellcheck disable=SC2016  # the wrapper expands its own variables on the VM
    {
        printf '#!/usr/bin/env bash\n'
        printf 'dir="$(cd "$(dirname "$0")" && pwd)"\ncd "$dir" || exit 1\n'
        printf 'bash "$dir"/%q' "$name"
        for file in "${sargs[@]}"; do printf ' %q' "$file"; done
        for file in "${files[@]}"; do printf ' "$dir"/%q' "${file##*/}"; done
        printf '\nrc=$?\n'
        printf 'printf "%%s\\n" "$rc" >"$dir/rc.tmp" && mv "$dir/rc.tmp" "$dir/rc"\nexit "$rc"\n'
    } >"$runner"
    if ! deliver_scp "$vm" "$script" "$d/$name" 2>/dev/null; then
        deliver_remote_clean "$vm" "$phase" >/dev/null 2>&1 || true
        DELIVER_REASON="cannot copy $name to $vm"
        return 5
    fi
    for file in "${files[@]}"; do
        if ! deliver_scp "$vm" "$file" "$d/${file##*/}" 2>/dev/null; then
            deliver_remote_clean "$vm" "$phase" >/dev/null 2>&1 || true
            DELIVER_REASON="cannot copy a file to $vm"
            return 5
        fi
    done
    if ! deliver_scp "$vm" "$runner" "$d/run.sh" 2>/dev/null; then
        deliver_remote_clean "$vm" "$phase" >/dev/null 2>&1 || true
        DELIVER_REASON="cannot copy the wrapper of $name to $vm"
        return 5
    fi
    cmd="chmod 600"
    for file in "${files[@]}"; do cmd+=" $d/${file##*/}"; done
    [[ ${#files[@]} -gt 0 ]] || cmd=true
    # the folder becomes root's, the log is created 0600, then the unit starts (it returns at once)
    # User=root: without it a unit has no HOME, and `ollama pull` panics (seen on a VM)
    out="$(deliver_ssh "$vm" "$cmd && printf '%s\n' $sha >$d/sha && $(deliver_sudo)bash -c 'chown -R root:root $d && umask 077 && : >$d/run.log && systemd-run --quiet --unit=$u --remain-after-exit -p User=root -p StandardInput=null -p StandardOutput=append:$d/run.log -p StandardError=inherit -p WorkingDirectory=$d -- bash $d/run.sh'" 2>&1)" || {
        deliver_remote_clean "$vm" "$phase" >/dev/null 2>&1 || true
        DELIVER_REASON="cannot start the unit $u on $vm${out:+: ${out##*$'\n'}}"
        return 5
    }
    deliver_log_header "$phase" "$vm"
    deliver_follow "$vm" "$phase" || return $?
    deliver_remote_clean "$vm" "$phase" || log_warn "$vm: could not remove $d (the copy of the script and the log of the run, no secret)"
    return 0
}

# deliver_record_run <phase> <vm> <rc>: the outcome of deliver_remote_run in the result of the phase.
deliver_record_run() {
    local phase="$1" vm="$2" rc="$3" log
    log="$(deliver_log_file "$phase" "$vm")"
    case "$rc" in
    4) deliver_error_result "$phase" "$vm" ;;
    5)
        deliver_result "$phase" "$vm" "$(jq -nc --arg m "$DELIVER_REASON" '{state: "failed", error: "transfer", exit_code: 5, message: $m}')"
        log_error "$vm: $DELIVER_REASON"
        ;;
    6) deliver_blocked "$phase" "$vm" "$DELIVER_REASON" ;;
    *)
        if ((DELIVER_RC == 0)); then
            deliver_result "$phase" "$vm" "$(jq -nc --arg l "$log" '{state: "done", exit_code: 0, log: $l}')"
            log_info "$vm: phase $phase done"
        else
            deliver_result "$phase" "$vm" "$(jq -nc --argjson c "$DELIVER_RC" --arg l "$log" --arg n "$DELIVER_NOTE" '{state: "failed", error: "script", exit_code: $c, log: $l} + (if $n == "" then {} else {message: $n} end)')"
            log_error "$vm: phase $phase failed (exit $DELIVER_RC${DELIVER_NOTE:+, $DELIVER_NOTE}), the log is $log; run it again after fixing the cause"
        fi
        ;;
    esac
}

# deliver_phase1 <vm>: the install script of a VM.
deliver_phase1() {
    local vm="$1" rc=0
    log_info "$vm: waiting for SSH on $(deliver_vm_field "$vm" address)"
    if ! deliver_ready "$vm"; then
        deliver_error_result 1 "$vm"
        return 0
    fi
    log_info "$vm: phase 1, running $(basename "$(deliver_script_path 1 "$vm")")"
    deliver_remote_run 1 "$vm" "$(deliver_script_path 1 "$vm")" -- || rc=$?
    deliver_record_run 1 "$vm" "$rc"
}

# deliver_blocked <phase> <vm> <message>: record a phase that cannot be done, and what it waits for.
deliver_blocked() {
    deliver_result "$1" "$2" "$(jq -nc --arg m "$3" '{state: "blocked", error: "blocked", exit_code: 4, waits_for: $m}')"
    log_warn "$2: phase $1 blocked: $3"
}

# deliver_phase2 <vm>: carry the link files of the engine VMs to the VM and run its link script.
deliver_phase2() {
    local vm="$1" engines engine need state tmp=() f addr names hostargs=() rc=0 file
    mapfile -t engines < <(deliver_engines_of "$vm")
    # wait for the phase 1 of the VM and of its engine VMs, when this run does them
    for need in "$vm" "${engines[@]}"; do
        [[ "$DELIVER_PHASE" != 2 ]] || break
        deliver_selected "$need" || continue
        while [[ ! -f "$DELIVER_RUN/res-1-$need.json" ]]; do sleep 0.1; done
        state="$(deliver_state_of 1 "$need")"
        if [[ "$state" != "done" ]]; then
            if [[ -f "$DELIVER_RUN/still-1-$need" ]]; then
                deliver_blocked 2 "$vm" "the phase 1 of $need, which is still running there: run deliver again to re-attach to it"
            else
                deliver_blocked 2 "$vm" "the phase 1 of $need, which did not succeed in this run"
            fi
            return 0
        fi
    done
    for engine in "${engines[@]}"; do
        if ! deliver_ready "$engine"; then
            DELIVER_REASON="the engine VM $engine cannot be reached to fetch its link file: $DELIVER_REASON"
            deliver_blocked 2 "$vm" "$DELIVER_REASON"
            return 0
        fi
    done
    if ! deliver_ready "$vm"; then
        deliver_error_result 2 "$vm"
        return 0
    fi
    # the link files go through a private folder of this machine, 0700, the files 0600
    mkdir -m 0700 "$DELIVER_RUN/link-$vm"
    for engine in "${engines[@]}"; do
        file="$DELIVER_RUN/link-$vm/link-$engine.json"
        if ! (umask 077; deliver_ssh "$engine" "$(deliver_is_root || printf 'sudo ')cat $DELIVER_REMOTE_LINK_DIR/link-$engine.json" >"$file" 2>/dev/null) ||
            ! jq -e 'type == "object"' "$file" >/dev/null 2>&1; then
            rm -f "$file"
            deliver_blocked 2 "$vm" "the link file of $engine ($DELIVER_REMOTE_LINK_DIR/link-$engine.json on that VM): run the phase 1 of $engine, which writes it"
            return 0
        fi
        chmod 600 "$file"
        addr="$(deliver_vm_field "$engine" address)"
        names="$(jq -r '(.proxy.certificate_names // []) | join(", ")' "$file")"
        if ! jq -e --arg a "$addr" '(.proxy.certificate_names // []) | index($a) != null' "$file" >/dev/null; then
            deliver_blocked 2 "$vm" "the address $addr of $engine is not covered by its certificate (it covers: ${names:-nothing}): add $addr to the names of its proxy and run its phase 1 again, or run the link script by hand with --host $engine=<a name it covers>"
            return 0
        fi
        hostargs+=(--host "$engine=$addr")
        tmp+=("$file")
    done
    log_info "$vm: phase 2, running $(basename "$(deliver_script_path 2 "$vm")") with the link file of ${engines[*]}"
    deliver_remote_run 2 "$vm" "$(deliver_script_path 2 "$vm")" "${tmp[@]}" -- "${hostargs[@]}" || rc=$?
    rm -rf "$DELIVER_RUN/link-$vm"
    deliver_record_run 2 "$vm" "$rc"
}

# --- The plan and the result ---------------------------------------------------------------------

# deliver_selected <vm>: the VM is one the run is restricted to (all of them without --only).
deliver_selected() {
    local o
    [[ ${#DELIVER_ONLY[@]} -gt 0 ]] || return 0
    for o in "${DELIVER_ONLY[@]}"; do [[ "$o" != "$1" ]] || return 0; done
    return 1
}

deliver_runs_phase() {
    [[ -z "$DELIVER_PHASE" || "$DELIVER_PHASE" == "$1" ]]
}

deliver_mode_of() {
    if [[ -n "$(deliver_vm_field "$1" host_key_fingerprint)" ]]; then printf 'fingerprint'; else printf 'first-use'; fi
}

deliver_print_plan() {
    local vm engines gen="${DELIVER_GEN_DIR:-a new generation, made in $PWD}" p2=0
    {
        printf '\n%s\n' "$(rule "deliver")"
        printf 'Generation: %s\n' "$gen"
        printf 'User: %s, identity: %s, known_hosts: %s\n' "$(deliver_ssh_field user)" "$(deliver_ssh_field identity_file "the default of ssh")" "$DELIVER_KH"
        for vm in "${DELIVER_VMS[@]}"; do
            deliver_selected "$vm" || continue
            printf '  %s  %s port %s, host key: %s\n' "$vm" "$(deliver_vm_field "$vm" address)" "$(deliver_port "$vm")" \
                "$(if [[ "$(deliver_mode_of "$vm")" == fingerprint ]]; then printf 'pinned to %s' "$(deliver_vm_field "$vm" host_key_fingerprint)"; else printf 'trust on first use (a changed key is refused)'; fi)"
            if deliver_runs_phase 1; then
                printf '      phase 1: copy easy-cs-ai-1-install-%s.sh to /tmp/easy-cs-ai-deliver/phase1 (0700) of the VM, run it %s in the transient unit easy-cs-ai-phase1 (it goes on if the connection drops), follow its log, remove the folder\n' "$vm" "$(deliver_is_root && printf 'as root' || printf 'as root with sudo')"
            fi
            if deliver_runs_phase 2 && deliver_has_phase2 "$vm"; then
                p2=1
                mapfile -t engines < <(deliver_engines_of "$vm")
                printf '      phase 2: fetch the link file of %s, copy them with easy-cs-ai-2-link-%s.sh, run it with --host for each\n' "${engines[*]}" "$vm"
            fi
        done
        ((!p2)) || printf 'The API key of an engine VM transits through a private temporary folder (0700) of this machine, removed at the end in every case; nothing prints it.\n'
        printf 'The scripts run detached: Ctrl-C or a lost connection leaves the install running; run deliver again to re-attach to it.\n'
        printf 'Logs: <generation>/logs/<phase>-<vm>.log (0600)\n'
    } >&2
}

# deliver_document <exit>: the --json document.
deliver_document() {
    local exit="$1" vm vms='{}' entry p1 p2
    for vm in "${DELIVER_VMS[@]}"; do
        p1="$(deliver_outcome 1 "$vm")"
        p2="$(deliver_outcome 2 "$vm")"
        if [[ "$p1" == null ]]; then
            p1="$(jq -nc --arg r "$(if ! deliver_selected "$vm"; then printf 'not selected (--only)'; elif ! deliver_runs_phase 1; then printf 'not requested (--phase)'; else printf 'not run'; fi)" '{state: "skipped", reason: $r}')"
        fi
        if [[ "$p2" == null ]]; then
            p2="$(jq -nc --arg r "$(if ! deliver_has_phase2 "$vm"; then printf 'no phase 2 for this VM'; elif ! deliver_selected "$vm"; then printf 'not selected (--only)'; elif ! deliver_runs_phase 2; then printf 'not requested (--phase)'; else printf 'not run'; fi)" '{state: "skipped", reason: $r}')"
        fi
        if ((DELIVER_DRY)); then
            [[ "$(jq -r .state <<<"$p1")" != skipped || "$(jq -r .reason <<<"$p1")" == "not run" ]] && p1='{"state":"planned"}'
            [[ "$(jq -r .state <<<"$p2")" != skipped || "$(jq -r .reason <<<"$p2")" == "not run" ]] && p2='{"state":"planned"}'
        fi
        entry="$(jq -nc --arg a "$(deliver_vm_field "$vm" address)" --argjson port "$(deliver_port "$vm")" --arg m "$(deliver_mode_of "$vm")" \
            --arg fp "$(deliver_vm_field "$vm" host_key_fingerprint)" --argjson p1 "$p1" --argjson p2 "$p2" \
            '{address: $a, port: $port, host_key: $m} + (if $fp == "" then {} else {host_key_fingerprint: $fp} end) + {phases: {"1": $p1, "2": $p2}}')"
        vms="$(jq -c --arg v "$vm" --argjson e "$entry" '. + {($v): $e}' <<<"$vms")"
    done
    jq -nc --argjson sv "$DELIVER_RESULT_VERSION" --argjson exit "$exit" --argjson dry "$DELIVER_DRY" \
        --arg gen "$DELIVER_GEN_ID" --arg dir "$DELIVER_GEN_DIR" --argjson vms "$vms" --argjson w "$DELIVER_WARNINGS" '
        {schema_version: $sv, command: "deliver", ok: ($exit == 0), exit: $exit, dry_run: ($dry == 1),
         generation: (if $gen == "" then null else $gen end), directory: (if $dir == "" then null else $dir end),
         vms: $vms, warnings: $w}'
}

# deliver_exit_code: 1 a script failed, 4 a VM unreachable, a host key refused or a phase blocked, 5 a transfer.
deliver_exit_code() {
    local f states
    states="$(for f in "$DELIVER_RUN"/res-*.json; do [[ -f "$f" ]] && jq -r '[.state, (.error // "")] | join(" ")' "$f"; done)"
    if grep -q '^failed script$' <<<"$states"; then printf 1
    elif grep -Eq '^(blocked|failed (unreachable|host_key))' <<<"$states"; then printf 4
    elif grep -q '^failed' <<<"$states"; then printf 5
    else printf 0; fi
}

# --- Main ----------------------------------------------------------------------------------------

deliver_cleanup() {
    [[ -z "${DELIVER_RUN:-}" ]] || rm -rf "$DELIVER_RUN"
    DELIVER_RUN=""
}

# deliver_detach <exit>: an interruption of deliver (Ctrl-C, TERM) only stops the following: the runs on the
# VMs go on, and the message says how to re-attach to them and how to stop them.
deliver_detach() {
    local f vm phase u opts=""
    for f in "$DELIVER_RUN"/running-*; do
        [[ -f "$f" ]] || continue
        read -r vm phase <"$f"
        u="$(deliver_unit "$phase")"
        [[ "$(deliver_port "$vm")" == 22 ]] || opts="-p $(deliver_port "$vm") "
        log_warn "$vm: interrupted, but the phase $phase goes on there (it is not stopped). Run deliver again to re-attach to it; to stop it: ssh $opts$(deliver_target "$vm" ssh) $(deliver_sudo)systemctl stop $u"
    done
    [[ ${#DELIVER_PIDS[@]} -eq 0 ]] || kill "${DELIVER_PIDS[@]}" 2>/dev/null || true
    deliver_cleanup
    exit "$1"
}

deliver_main() {
    deliver_parse_args "$@"
    _require_jq
    deliver_load_config
    local vm o unknown hosts_rc=0 rc
    # the hosts document: every VM of the configuration in it (exit 2 otherwise), an unknown one is a warning
    unknown="$(deliver_validate_hosts "$DELIVER_HOSTS_FILE" "${DELIVER_VMS[@]}")" || hosts_rc=$?
    ((hosts_rc == 0)) || deliver_fail "$EXIT_USAGE" "the hosts document is not valid (see above)"
    DELIVER_HOSTS="$(jq -c . "$DELIVER_HOSTS_FILE")"
    deliver_index_hosts
    while IFS= read -r vm; do
        [[ -n "$vm" ]] || continue
        log_warn "the hosts document names '$vm', which is not a VM of the configuration: ignored"
        DELIVER_WARNINGS="$(jq -c --arg v "$vm" '. + [{code: "unknown_vm", vm: $v, message: ("the hosts document names " + $v + ", which is not a VM of the configuration")}]' <<<"$DELIVER_WARNINGS")"
    done <<<"$unknown"
    for o in "${DELIVER_ONLY[@]}"; do
        printf '%s\n' "${DELIVER_VMS[@]}" | grep -qxF "$o" || deliver_fail "$EXIT_USAGE" "--only $o: not a VM of the configuration"
    done
    DELIVER_KH="${EASY_CS_AI_KNOWN_HOSTS:-${XDG_CONFIG_HOME:-$HOME/.config}/easy-cs-ai/known_hosts}"
    deliver_generation
    DELIVER_RUN="$(mktemp -d "${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/easy-cs-ai-deliver.XXXXXX")" ||
        deliver_fail "$EXIT_ERROR" "cannot create a private temporary folder"
    chmod 700 "$DELIVER_RUN"
    trap 'deliver_cleanup' EXIT
    trap 'deliver_detach 130' INT
    trap 'deliver_detach 143' TERM
    deliver_print_plan
    if ((DELIVER_DRY)); then
        log_info "dry run: nothing connected, nothing copied, nothing written"
        if ((DELIVER_JSON)); then deliver_document 0; fi
        return 0
    fi
    if ((!DELIVER_YES)); then
        [[ -t 0 ]] || deliver_fail "$EXIT_USAGE" "deliver changes the VMs: confirm with --yes (nothing is asked when it does not run in a terminal)"
        read -r -p "Proceed? (y/n) " o
        [[ "$o" == y || "$o" == Y ]] || {
            log_info "cancelled, nothing done"
            return 0
        }
    fi
    # the known_hosts of the tool, private
    if mkdir -p "$(dirname "$DELIVER_KH")"; then chmod 700 "$(dirname "$DELIVER_KH")" 2>/dev/null || true; fi
    (umask 077; : >>"$DELIVER_KH") || deliver_fail "$EXIT_ERROR" "cannot write $DELIVER_KH"
    if ! mkdir -p "$DELIVER_GEN_DIR/logs" || ! chmod 700 "$DELIVER_GEN_DIR/logs"; then
        deliver_fail "$EXIT_ERROR" "cannot write in $DELIVER_GEN_DIR"
    fi
    if deliver_runs_phase 1; then
        for vm in "${DELIVER_VMS[@]}"; do
            deliver_selected "$vm" || continue
            deliver_phase1 "$vm" &
            DELIVER_PIDS+=("$!")
        done
    fi
    if deliver_runs_phase 2; then
        for vm in "${DELIVER_VMS[@]}"; do
            { deliver_selected "$vm" && deliver_has_phase2 "$vm"; } || continue
            deliver_phase2 "$vm" &
            DELIVER_PIDS+=("$!")
        done
    fi
    for o in "${DELIVER_PIDS[@]}"; do wait "$o" || true; done
    rc="$(deliver_exit_code)"
    if ((DELIVER_JSON)); then deliver_document "$rc"; fi
    deliver_summary "$rc"
    return "$rc"
}

deliver_summary() {
    local vm n=0 failed=0 s
    for vm in "${DELIVER_VMS[@]}"; do
        for s in 1 2; do
            case "$(deliver_state_of "$s" "$vm")" in
            done) n=$((n + 1)) ;;
            failed | blocked) failed=$((failed + 1)) ;;
            esac
        done
    done
    if (($1 == 0)); then
        log_info "delivered: $n phase(s) done"
    else
        log_error "$failed phase(s) failed or blocked, $n done (exit $1); the logs are in $DELIVER_GEN_DIR/logs; nothing was removed, run deliver again after fixing the cause"
    fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    set -uo pipefail
    find_home() {
        local candidate
        for candidate in "${EASY_CS_AI_HOME:-}" "$DELIVER_HERE/../.." "$DELIVER_HERE/../../install_scripts"; do
            if [[ -n "$candidate" && -r "$candidate/lib/common.sh" ]]; then
                (cd "$candidate" && pwd)
                return 0
            fi
        done
        printf '[ERROR] cannot find the easy-cs-ai scripts (set EASY_CS_AI_HOME)\n' >&2
        exit 1
    }
    HOME_DIR="$(find_home)"
    export EASY_CS_AI_LIB="$HOME_DIR/lib"
    # shellcheck source=../../install_scripts/lib/common.sh
    source "$EASY_CS_AI_LIB/common.sh"
    deliver_main "$@"
fi
