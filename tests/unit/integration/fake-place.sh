# shellcheck shell=bash
# A fake integration, "fake": the functions of a place (docs/spec-integration-commands.md, "What an
# integration provides") over a folder, for the tests of vm_script/lib/integration.sh. Sourced by
# driver.sh. The place is FAKE_PLACE/vms/<full name>/{marks,state,address}; every call is logged
# in FAKE_LOG. Failures are injected through the environment:
#   FAKE_CHECK_FAIL=<code>      the check fails with that code
#   FAKE_FAIL_CREATE=<vm>       the creation of that VM fails (exit 1)
#   FAKE_FAIL_MARK=<key>        the write of that mark fails
#   FAKE_NO_ADDRESS=<vm>        the place reports no address for that VM
#   FAKE_FAIL_DESTROY=<vm>      the destruction of that VM fails
#   FAKE_SIZE=<json>            the size the place gives (default: the fields of the entry); FAKE_SIZE_FAIL=1: the hook fails

_fake_log() { printf '%s\n' "$*" >>"$FAKE_LOG"; }
_fake_vm() { printf '%s/vms/%s' "$FAKE_PLACE" "$1"; }

fake_check() {
    _fake_log "check"
    if [[ -n "${FAKE_CHECK_FAIL:-}" ]]; then
        printf 'fail network "lan" not found\n'
        return "$FAKE_CHECK_FAIL"
    fi
    printf 'ok the hypervisor answers\nok network "lan" found\n'
}

fake_find() {
    local topology="$1" name d marks
    shift
    _fake_log "find $topology"
    for d in "$FAKE_PLACE"/vms/*/; do
        [[ -d "$d" ]] || continue
        name="$(basename "$d")"
        marks="$d/marks"
        if [[ -f "$marks" ]] && grep -qx "topology=$topology" "$marks"; then
            printf 'ours\t%s\t%s\t%s\n' "$(sed -n 's/^vm=//p' "$marks")" "$(cat "$d/state" 2>/dev/null || echo running)" "$name"
        fi
    done
    for name in "$@"; do
        if [[ -d "$(_fake_vm "$name")" ]] && ! grep -qx "topology=$topology" "$(_fake_vm "$name")/marks" 2>/dev/null; then
            printf 'foreign\t%s\n' "$name"
        fi
    done
}

fake_create() {
    local topology="$1" vm="$2" full="$3" entry="$4"
    _fake_log "create $vm $full"
    _fake_log "entry $vm $entry"
    [[ "${FAKE_FAIL_CREATE:-}" != "$vm" ]] || return 1
    mkdir -p "$(_fake_vm "$full")"
    printf 'running\n' >"$(_fake_vm "$full")/state"
    printf '10.0.0.%s\n' "$(find "$FAKE_PLACE/vms" -mindepth 1 -maxdepth 1 | wc -l)" >"$(_fake_vm "$full")/address"
    printf '%s\n' "$full"
}

fake_address() {
    local vm
    vm="$(sed -n 's/^vm=//p' "$(_fake_vm "$1")/marks" 2>/dev/null)"
    [[ "${FAKE_NO_ADDRESS:-}" != "$vm" ]] || return 0
    cat "$(_fake_vm "$1")/address" 2>/dev/null || true
}

fake_mark_write() {
    _fake_log "mark_write $1 $2=$3"
    [[ "${FAKE_FAIL_MARK:-}" != "$2" ]] || return 1
    local f
    f="$(_fake_vm "$1")/marks"
    touch "$f"
    grep -v "^$2=" "$f" >"$f.new" || true
    printf '%s=%s\n' "$2" "$3" >>"$f.new"
    mv "$f.new" "$f"
}

fake_mark_read() { cat "$(_fake_vm "$1")/marks" 2>/dev/null || true; }

fake_destroy() {
    _fake_log "destroy $2"
    [[ "${FAKE_FAIL_DESTROY:-}" != "$2" ]] || return 1
    rm -rf "$(_fake_vm "$1")"
}

fake_destroy_note() { printf 'the disks are deleted with the VM\n'; }
fake_notes() { printf 'open port 22 on the network\n'; }
# the size the place gives (the optional hook of the library): the fields of the entry, unless FAKE_SIZE
# (a JSON object printed as it is) or FAKE_SIZE_FAIL says otherwise
fake_size() {
    _fake_log "size $1"
    [[ -z "${FAKE_SIZE_FAIL:-}" ]] || return 1
    if [[ -n "${FAKE_SIZE:-}" ]]; then printf '%s\n' "$FAKE_SIZE"; return 0; fi
    jq -c '{vcpus, memory_mb, disk_gb} | with_entries(select(.value != null))' <<<"$2"
}
