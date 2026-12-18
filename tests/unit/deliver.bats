#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

# easy-cs-ai deliver (docs/spec-deliver.md), with a fake ssh, scp, ssh-keyscan and ssh-keygen on the PATH.
#
# The machines are folders: $FAKE/fs/<address> is the filesystem of the VM at <address> (/tmp and
# /var/lib/easy-cs-ai are mapped into it), a command given to the fake ssh runs in bash on this machine
# with those two paths mapped, and `sudo` is a stub that runs its arguments. The scripts of the
# generation are stubs that record what they see ($EVENTS, their output) and exit with STUB_RC_<vm>.
# The fake ssh also plays the known_hosts: the key of a VM is in $FAKE/keys/<address> ("<type> <key>"
# per line), accept-new writes the first key, a key that differs from the one held is refused with
# the message of ssh, and StrictHostKeyChecking=yes refuses an address it does not know. The
# fingerprint of a key is "SHA256:" followed by the key itself, so the tests choose the fingerprints.
#
# No VM, no network: nothing here connects anywhere.

SHA=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
# base64 hashes, 43 characters: the fingerprints of the keys of the fake VMs
K_ENGINE=Zk3mQ0o1l5q8n2X7r9tVbYd4cHjUeWfA6sLpGxN1iR0
K_ENGINE2=Bk3mQ0o1l5q8n2X7r9tVbYd4cHjUeWfA6sLpGxN1iR0
K_WEB=Wk3mQ0o1l5q8n2X7r9tVbYd4cHjUeWfA6sLpGxN1iR0
K_DB=Dk3mQ0o1l5q8n2X7r9tVbYd4cHjUeWfA6sLpGxN1iR0
SECRET=sk-THE-SECRET-API-KEY-0123456789

setup() {
    DELIVER="${BATS_TEST_DIRNAME}/../../vm_script/lib/deliver.sh"
    CLI="${BATS_TEST_DIRNAME}/../../package/bin/easy-cs-ai"
    REAL="${BATS_TEST_DIRNAME}/../../install_scripts"
    export EASY_CS_AI_HOME="$REAL"
    export FAKE="$BATS_TEST_TMPDIR/fake"
    export CALLS="$BATS_TEST_TMPDIR/calls"
    export EVENTS="$BATS_TEST_TMPDIR/events"
    export EASY_CS_AI_KNOWN_HOSTS="$BATS_TEST_TMPDIR/kh/known_hosts"
    export EASY_CS_AI_DELIVER_RETRY_DELAY=0
    export TMPDIR="$BATS_TEST_TMPDIR/tmp"
    export EASY_CS_AI_CHARSET=ascii
    unset XDG_RUNTIME_DIR EASY_CS_AI_CLI FAKE_SCP_FAIL STUB_SLEEP_engine STUB_SLEEP_web STUB_SLEEP_db STUB_RC_engine STUB_RC_web STUB_RC_db STUB_SLEEP2
    mkdir -p "$FAKE"/{keys,fs,down} "$TMPDIR" "$BATS_TEST_TMPDIR/bin"
    : >"$CALLS"
    : >"$EVENTS"
    BIN="$BATS_TEST_TMPDIR/bin"
    make_fakes
    export PATH="$BIN:$PATH"
    cd "$BATS_TEST_TMPDIR"
    mkdir -p gen
    printf 'ssh-ed25519 %s\n' "$K_ENGINE" >"$FAKE/keys/10.0.0.11"
    printf 'ssh-ed25519 %s\n' "$K_WEB" >"$FAKE/keys/10.0.0.12"
    printf 'ssh-ed25519 %s\n' "$K_DB" >"$FAKE/keys/10.0.0.13"
    CFG="$BATS_TEST_TMPDIR/config.json"
    HOSTS="$BATS_TEST_TMPDIR/hosts.json"
    GEN="$BATS_TEST_TMPDIR/gen"
}

make_fakes() {
    cat >"$BIN/fake-common.sh" <<'EOF'
# shared by the fake ssh and scp: the options, then the known_hosts and the state of the VM
parse_opts() {
    OPTS="" PORT=22 IDENT="" KH="" MODE="" POS=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
        -o) OPTS+="$2 "; case "$2" in UserKnownHostsFile=*) KH="${2#*=}" ;; StrictHostKeyChecking=*) MODE="${2#*=}" ;; esac; shift 2 ;;
        -p | -P) PORT="$2"; shift 2 ;;
        -i) IDENT="$2"; shift 2 ;;
        *) POS+=("$1"); shift ;;
        esac
    done
}
# connect <address>: the host key logic of ssh, then fails like ssh when the VM is down
connect() {
    local addr="$1" spec held first
    spec="$addr"
    [[ "$PORT" == 22 ]] || spec="[$addr]:$PORT"
    if [[ -e "$FAKE/down/$addr" ]]; then
        echo "ssh: connect to host $addr port $PORT: Connection refused" >&2
        exit 255
    fi
    first="$(awk 'NR == 1 {print $2}' "$FAKE/keys/$addr")"
    held="$(awk -v s="$spec" '$1 == s {print $3}' "$KH" 2>/dev/null | head -1)"
    if [[ -n "$held" ]]; then
        if ! awk '{print $2}' "$FAKE/keys/$addr" | grep -qxF "$held"; then
            echo "@    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @" >&2
            echo "Host key verification failed." >&2
            exit 255
        fi
    elif [[ "$MODE" == accept-new ]]; then
        printf '%s ssh-ed25519 %s\n' "$spec" "$first" >>"$KH"
    else
        echo "Host key verification failed." >&2
        exit 255
    fi
}
sandbox() { ROOT="$FAKE/fs/$1"; mkdir -p "$ROOT/tmp" "$ROOT/var/lib/easy-cs-ai"; }
map() { local s="$1"; s="${s//\/tmp\/easy-cs-ai-deliver/$ROOT/tmp/easy-cs-ai-deliver}"; s="${s//\/var\/lib\/easy-cs-ai/$ROOT/var/lib/easy-cs-ai}"; printf '%s' "$s"; }
EOF
    cat >"$BIN/ssh" <<'EOF'
#!/usr/bin/env bash
source "$(dirname "$0")/fake-common.sh"
parse_opts "$@"
target="${POS[0]}"
addr="${target#*@}"
user="${target%@*}"
cmd="${POS[*]:1}"
echo "ssh $addr port=$PORT user=$user id=$IDENT opts=${OPTS}cmd=$cmd" >>"$CALLS"
connect "$addr"
sandbox "$addr"
export ECSAI_FAKE_ROOT="$ROOT" ECSAI_FAKE_HOST="$addr"
o="$(mktemp -p "$FAKE")"; e="$(mktemp -p "$FAKE")"
if [[ -n "${FAKE_NO_RUN:-}" && "$cmd" == *"bash /tmp/easy-cs-ai-deliver"* ]]; then
    rc=0
else
    bash -c "$(map "$cmd")" >"$o" 2>"$e"
    rc=$?
fi
sed "s#$ROOT##g" "$o"
sed "s#$ROOT##g" "$e" >&2
rm -f "$o" "$e"
exit "$rc"
EOF
    cat >"$BIN/scp" <<'EOF'
#!/usr/bin/env bash
source "$(dirname "$0")/fake-common.sh"
parse_opts "$@"
src="${POS[0]}"
dest="${POS[1]}"
target="${dest%%:*}"
path="${dest#*:}"
addr="${target#*@}"
addr="${addr#[}"; addr="${addr%]}"
echo "scp $addr port=$PORT id=$IDENT opts=${OPTS}src=$src dest=$path" >>"$CALLS"
[[ "${FAKE_SCP_FAIL:-}" != "$addr" ]] || { echo "scp: lost connection" >&2; exit 1; }
connect "$addr"
sandbox "$addr"
dst="$(map "$path")"
cp "$src" "$dst"
mkdir -p "$ROOT/received"
cp "$src" "$ROOT/received/${src##*/}"
EOF
    cat >"$BIN/sudo" <<'EOF'
#!/usr/bin/env bash
echo "sudo $*" >>"$CALLS"
exec "$@"
EOF
    cat >"$BIN/ssh-keyscan" <<'EOF'
#!/usr/bin/env bash
port=22
while [[ $# -gt 0 ]]; do case "$1" in -T) shift 2 ;; -p) port="$2"; shift 2 ;; *) addr="$1"; shift ;; esac; done
echo "ssh-keyscan $addr port=$port" >>"$CALLS"
[[ -f "$FAKE/keys/$addr" && ! -e "$FAKE/down/$addr" ]] || exit 0
spec="$addr"
[[ "$port" == 22 ]] || spec="[$addr]:$port"
echo "# $addr:$port SSH-2.0-fake"
while read -r type key; do echo "$spec $type $key"; done <"$FAKE/keys/$addr"
EOF
    cat >"$BIN/ssh-keygen" <<'EOF'
#!/usr/bin/env bash
case "$1" in
-lf) read -r host type key _ <"$2"; echo "256 SHA256:$key $host (${type#ssh-})" ;;
-F)
    spec="$2"; kh="$4"
    n="$(awk -v s="$spec" '$1 == s {print NR}' "$kh" 2>/dev/null | head -1)"
    [[ -n "$n" ]] || exit 1
    echo "# Host $spec found: line $n"
    awk -v s="$spec" '$1 == s' "$kh"
    ;;
*) exit 2 ;;
esac
EOF
    chmod +x "$BIN"/*
}

# the configuration: engine and db have no phase 2, web shows the model of engine
write_config() {
    cat >"$CFG" <<'JSON'
{"schema_version":2,"vms":[{"name":"engine","components":[]},{"name":"web","components":[]},{"name":"db","components":[]}],
 "links":[{"model":{"vm_ref":"engine","component_ref":"eng","model_ref":"m"},"chat_interface":{"vm_ref":"web","component_ref":"chat"}}]}
JSON
}

write_hosts() {
    cat >"$HOSTS" <<'JSON'
{"schema_version":1,
 "ssh":{"user":"ubuntu","identity_file":"~/.ssh/ops-key","port":22},
 "vms":{"engine":{"address":"10.0.0.11"},"web":{"address":"10.0.0.12"},"db":{"address":"10.0.0.13"}}}
JSON
}

# the scripts of a generation: stubs that tell what they see
write_generation() {
    local vm
    for vm in engine web db; do
        cat >"$GEN/easy-cs-ai-1-install-$vm.sh" <<STUB
#!/usr/bin/env bash
echo "start 1-$vm" >>"\$EVENTS"
echo "install of $vm: uid=\$(id -u) dir=\$(stat -c %a "\$(dirname "\$0")") file=\${0##*/}"
echo "[INFO] a line of the script"
sleep "\${STUB_SLEEP_$vm:-0}"
echo "end 1-$vm" >>"\$EVENTS"
exit "\${STUB_RC_$vm:-0}"
STUB
    done
    cat >"$GEN/easy-cs-ai-2-link-web.sh" <<'STUB'
#!/usr/bin/env bash
echo "start 2-web" >>"$EVENTS"
echo "link of web: dir=$(stat -c %a "$(dirname "$0")") args=${*//$(dirname "$0")\//}"
for a in "$@"; do
    case "$a" in */link-*.json) echo "file $(basename "$a") mode=$(stat -c %a "$a")"; echo "$a" >>"$ECSAI_FAKE_ROOT/link-files-seen"; cp "$a" "$ECSAI_FAKE_ROOT/link-copy" ;; esac
done
sleep "${STUB_SLEEP2:-0}"
echo "end 2-web" >>"$EVENTS"
exit "${STUB_RC_link:-0}"
STUB
    chmod +x "$GEN"/*.sh
}

# link <vm> [<names…>]: the link file the phase 1 of an engine VM would have written
write_link() {
    local vm="$1" names
    shift
    names="$(printf '%s\n' "${@:-10.0.0.11}" | jq -R . | jq -sc .)"
    mkdir -p "$FAKE/fs/10.0.0.11/var/lib/easy-cs-ai"
    jq -n --arg vm "$vm" --arg k "$SECRET" --argjson n "$names" '{schema_version:1, vm:$vm, api_key:$k, proxy:{port:443, server_name:"10.0.0.11", certificate_names:$n}}' \
        >"$FAKE/fs/10.0.0.11/var/lib/easy-cs-ai/link-$vm.json"
    chmod 600 "$FAKE/fs/10.0.0.11/var/lib/easy-cs-ai/link-$vm.json"
}

# deliver <args…>: the command, with the common fixtures, --yes and --json in out
deliver() {
    run --separate-stderr bash "$DELIVER" "$CFG" --hosts "$HOSTS" --generation "$GEN" --yes "$@"
}

prepare() {
    write_config
    write_hosts
    write_generation
    write_link engine
}

state() { jq -r --arg v "$1" --arg p "$2" '.vms[$v].phases[$p].state' <<<"$output"; }

# --- The hosts document ---------------------------------------------------------------------------

@test "a valid hosts document passes the validation, an unknown VM is listed and not an error" {
    write_hosts
    source "$DELIVER"
    run --separate-stderr deliver_validate_hosts "$HOSTS" engine web
    [ "$status" -eq 0 ]
    [ "$output" = "db" ]
}

@test "the validation is reusable and needs the VMs it is given: a missing VM is exit 2" {
    write_hosts
    source "$DELIVER"
    run --separate-stderr deliver_validate_hosts "$HOSTS" engine web db cache
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"'cache' of the configuration is missing"* ]]
}

@test "the host key fingerprint must be SHA256: and the 43 characters of the base64 hash" {
    source "$DELIVER"
    local bad
    for bad in "MD5:aa:bb" "SHA256:short" "$K_ENGINE" "SHA256:${K_ENGINE}=" "sha256:$K_ENGINE" 'SHA256:Zk3mQ0o1l5q8n2X7r9tVbYd4cHjUeWfA6sLpGxN1iR!'; do
        write_hosts
        jq --arg f "$bad" '.vms.web.host_key_fingerprint = $f' "$HOSTS" >"$HOSTS.x" && mv "$HOSTS.x" "$HOSTS"
        run --separate-stderr deliver_validate_hosts "$HOSTS" engine web db
        [ "$status" -eq 2 ] || { echo "accepted: $bad"; return 1; }
        [[ "$stderr" == *"host_key_fingerprint"* ]]
    done
    write_hosts
    jq --arg f "SHA256:$K_ENGINE" '.vms.web.host_key_fingerprint = $f' "$HOSTS" >"$HOSTS.x" && mv "$HOSTS.x" "$HOSTS"
    run --separate-stderr deliver_validate_hosts "$HOSTS" engine web db
    [ "$status" -eq 0 ]
}

@test "the validation refuses what is not the document: not JSON, another version, no ssh user, a port out of range, ssh_extra_options" {
    source "$DELIVER"
    printf 'not json' >"$HOSTS"
    run --separate-stderr deliver_validate_hosts "$HOSTS" a
    [ "$status" -eq 2 ]
    local edit
    for edit in '.schema_version = 2' 'del(.ssh.user)' '.ssh.port = 70000' '.vms.web.ssh_port = "22"' '.ssh.ssh_extra_options = ["-J x"]' '.vms.web.address = "-oProxyCommand=x"' '.vms = {}' '.ssh.user = "a b"'; do
        write_hosts
        jq "$edit" "$HOSTS" >"$HOSTS.x" && mv "$HOSTS.x" "$HOSTS"
        run --separate-stderr deliver_validate_hosts "$HOSTS" engine web db
        [ "$status" -eq 2 ] || { echo "accepted: $edit"; return 1; }
    done
}

@test "a VM of the configuration missing from the hosts document is exit 2 and nothing is run" {
    prepare
    jq 'del(.vms.db)' "$HOSTS" >"$HOSTS.x" && mv "$HOSTS.x" "$HOSTS"
    deliver --json
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"'db' of the configuration is missing"* ]]
    [ "$(jq -r .ok <<<"$output")" = false ]
    [ ! -s "$CALLS" ]
}

@test "a VM of the hosts document that the configuration does not have is a warning" {
    prepare
    jq '.vms.cache = {address: "10.0.0.99"}' "$HOSTS" >"$HOSTS.x" && mv "$HOSTS.x" "$HOSTS"
    deliver --json
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"[WARN]"*"'cache'"* ]]
    [ "$(jq -r '.warnings[0].code' <<<"$output")" = unknown_vm ]
    ! grep -q 10.0.0.99 "$CALLS"
}

@test "a malformed fingerprint in the hosts document is exit 2" {
    prepare
    jq '.vms.web.host_key_fingerprint = "SHA256:nope"' "$HOSTS" >"$HOSTS.x" && mv "$HOSTS.x" "$HOSTS"
    deliver
    [ "$status" -eq 2 ]
    [ ! -s "$CALLS" ]
}

# --- Phase 1 ---------------------------------------------------------------------------------------

@test "phase 1: the script copied is the one of the generation, in a 0700 folder of the VM, run as root, then removed" {
    prepare
    deliver --phase 1 --only engine
    [ "$status" -eq 0 ]
    cmp "$GEN/easy-cs-ai-1-install-engine.sh" "$FAKE/fs/10.0.0.11/received/easy-cs-ai-1-install-engine.sh"
    grep -q 'install of engine: uid=.* dir=700 file=easy-cs-ai-1-install-engine.sh' "$GEN/logs/1-engine.log"
    # a user other than root: sudo bash
    grep -q "^sudo bash .*/tmp/easy-cs-ai-deliver\.[A-Za-z0-9]*/easy-cs-ai-1-install-engine.sh" "$CALLS"
    # the folder and the copy are gone
    [ -z "$(ls -A "$FAKE/fs/10.0.0.11/tmp")" ]
}

@test "phase 1 as root: no sudo" {
    prepare
    jq '.ssh.user = "root"' "$HOSTS" >"$HOSTS.x" && mv "$HOSTS.x" "$HOSTS"
    deliver --phase 1 --only engine
    [ "$status" -eq 0 ]
    ! grep -q '^sudo' "$CALLS"
    grep -q "cmd=cd /tmp/easy-cs-ai-deliver.*bash /tmp/easy-cs-ai-deliver" "$CALLS"
}

@test "the log of a VM is in <generation>/logs/<phase>-<vm>.log, mode 0600, and the output is shown prefixed" {
    prepare
    deliver --phase 1 --only web
    [ "$status" -eq 0 ]
    [ "$(stat -c %a "$GEN/logs/1-web.log")" = 600 ]
    grep -q '\[INFO\] a line of the script' "$GEN/logs/1-web.log"
    [[ "$stderr" == *"[web] [INFO] a line of the script"* ]]
}

@test "the VMs of phase 1 run in parallel" {
    prepare
    export STUB_SLEEP_engine=1 STUB_SLEEP_web=1 STUB_SLEEP_db=1
    deliver --phase 1
    [ "$status" -eq 0 ]
    # the three scripts started before the first one ended
    local firstend lastbegin
    firstend="$(grep -n '^end' "$EVENTS" | head -1 | cut -d: -f1)"
    lastbegin="$(grep -n '^start' "$EVENTS" | tail -1 | cut -d: -f1)"
    ((lastbegin < firstend))
}

@test "a script that fails leaves the others going, is reported at the end with its exit code and its log, and exit 1" {
    prepare
    export STUB_RC_web=3
    deliver --phase 1 --json
    [ "$status" -eq 1 ]
    [ "$(state web 1)" = failed ]
    [ "$(jq -r '.vms.web.phases["1"].exit_code' <<<"$output")" = 3 ]
    [ "$(jq -r '.vms.web.phases["1"].log' <<<"$output")" = "$GEN/logs/1-web.log" ]
    [ "$(state engine 1)" = done ]
    [ "$(state db 1)" = done ]
    [ "$(jq -r .exit <<<"$output")" = 1 ]
    [[ "$stderr" == *"phase 1 failed (exit 3)"* ]]
    # nothing is removed on its own but the copy of the script
    [ -f "$GEN/logs/1-web.log" ]
    [ -z "$(ls -A "$FAKE/fs/10.0.0.12/tmp")" ]
}

# --- Phase 2 ---------------------------------------------------------------------------------------

@test "phase 2 starts after the phase 1 of its VM and of the engine VMs it reads from" {
    prepare
    export STUB_SLEEP_engine=1 STUB_SLEEP_db=0
    deliver --json
    [ "$status" -eq 0 ]
    [ "$(state web 2)" = done ]
    [ "$(state engine 2)" = skipped ]
    local e w s2
    e="$(grep -n '^end 1-engine' "$EVENTS" | cut -d: -f1)"
    w="$(grep -n '^end 1-web' "$EVENTS" | cut -d: -f1)"
    s2="$(grep -n '^start 2-web' "$EVENTS" | cut -d: -f1)"
    ((s2 > e && s2 > w))
}

@test "phase 2: the link file of the engine VM is fetched, copied 0600 to the web VM, the script run with --host, nothing left" {
    prepare
    deliver --phase 2 --json
    [ "$status" -eq 0 ]
    # the engine VM was asked for its link file, as root
    grep -q "ssh 10.0.0.11 .*cmd=sudo cat /var/lib/easy-cs-ai/link-engine.json" "$CALLS"
    # on the web VM: 0700 folder, the file 0600, the address the web VM uses
    grep -q 'link of web: dir=700 args=--host engine=10.0.0.11 link-engine.json' "$GEN/logs/2-web.log"
    grep -q 'file link-engine.json mode=600' "$GEN/logs/2-web.log"
    cmp "$FAKE/fs/10.0.0.11/var/lib/easy-cs-ai/link-engine.json" "$FAKE/fs/10.0.0.12/link-copy"
    [ -z "$(ls -A "$FAKE/fs/10.0.0.12/tmp")" ]
    # the temporary folder of this machine is gone
    [ -z "$(ls -A "$TMPDIR")" ]
}

@test "the API key is never in the output, the logs or the json" {
    prepare
    deliver --json
    [ "$status" -eq 0 ]
    ! grep -rq "$SECRET" "$GEN"
    [[ "$output$stderr" != *"$SECRET"* ]]
    ! grep -q "$SECRET" "$CALLS"
}

@test "the temporary folder of the link files is private while it exists, and removed when the script of phase 2 fails" {
    prepare
    export STUB_RC_link=7
    deliver --phase 2 --json
    [ "$status" -eq 1 ]
    [ "$(state web 2)" = failed ]
    [ "$(jq -r '.vms.web.phases["2"].exit_code' <<<"$output")" = 7 ]
    [ -z "$(ls -A "$TMPDIR")" ]
    [ -z "$(ls -A "$FAKE/fs/10.0.0.12/tmp")" ]
}

@test "the temporary folder of the link files is removed when deliver is interrupted" {
    prepare
    export STUB_SLEEP2=8
    bash "$DELIVER" "$CFG" --hosts "$HOSTS" --generation "$GEN" --yes --phase 2 >/dev/null 2>&1 &
    local pid=$! i dir=""
    for i in $(seq 100); do
        grep -q '^start 2-web' "$EVENTS" && break
        sleep 0.1
    done
    grep -q '^start 2-web' "$EVENTS"
    # the folder exists, private, and holds the link file (0600)
    dir="$(ls -d "$TMPDIR"/easy-cs-ai-deliver.* | head -1)"
    [ "$(stat -c %a "$dir")" = 700 ]
    [ "$(stat -c %a "$dir"/link-web/link-engine.json)" = 600 ]
    kill -TERM "$pid"
    wait "$pid" || true
    [ -z "$(ls -d "$TMPDIR"/easy-cs-ai-deliver.* 2>/dev/null)" ]
}

@test "phase 2 is blocked when the phase 1 of an engine VM failed in this run (exit 4, with what it waits for)" {
    prepare
    export STUB_RC_engine=2
    deliver --json
    [ "$status" -eq 1 ]
    [ "$(state engine 1)" = failed ]
    [ "$(state web 1)" = done ]
    [ "$(state web 2)" = blocked ]
    [[ "$(jq -r '.vms.web.phases["2"].waits_for' <<<"$output")" == *"phase 1 of engine"* ]]
    ! grep -q 'cat /var/lib/easy-cs-ai' "$CALLS"
    [ ! -f "$GEN/logs/2-web.log" ]
}

@test "a phase 2 blocked and nothing failed is exit 4" {
    prepare
    rm "$FAKE/fs/10.0.0.11/var/lib/easy-cs-ai/link-engine.json"
    deliver --phase 2 --json
    [ "$status" -eq 4 ]
    [ "$(state web 2)" = blocked ]
    [[ "$(jq -r '.vms.web.phases["2"].waits_for' <<<"$output")" == *"link file of engine"*"phase 1 of engine"* ]]
    [[ "$stderr" == *"blocked"* ]]
}

@test "phase 2: an address that the certificate of the engine VM does not cover stops that link and names the name to add" {
    prepare
    write_link engine engine.example 10.9.9.9
    deliver --phase 2 --json
    [ "$status" -eq 4 ]
    [ "$(state web 2)" = blocked ]
    [[ "$(jq -r '.vms.web.phases["2"].waits_for' <<<"$output")" == *"10.0.0.11"*"not covered"*"engine.example, 10.9.9.9"* ]]
    [ ! -f "$FAKE/fs/10.0.0.12/link-copy" ]
}

@test "with --phase 2 the phase 1 is trusted: it is not run" {
    prepare
    deliver --phase 2
    [ "$status" -eq 0 ]
    ! grep -q 'start 1-' "$EVENTS"
    grep -q 'start 2-web' "$EVENTS"
}

# --- Parity ----------------------------------------------------------------------------------------

@test "every script delivered to a VM is byte for byte the one of the generation, both phases" {
    prepare
    deliver
    [ "$status" -eq 0 ]
    cmp "$GEN/easy-cs-ai-1-install-engine.sh" "$FAKE/fs/10.0.0.11/received/easy-cs-ai-1-install-engine.sh"
    cmp "$GEN/easy-cs-ai-1-install-web.sh" "$FAKE/fs/10.0.0.12/received/easy-cs-ai-1-install-web.sh"
    cmp "$GEN/easy-cs-ai-1-install-db.sh" "$FAKE/fs/10.0.0.13/received/easy-cs-ai-1-install-db.sh"
    cmp "$GEN/easy-cs-ai-2-link-web.sh" "$FAKE/fs/10.0.0.12/received/easy-cs-ai-2-link-web.sh"
}

# --- Host keys -------------------------------------------------------------------------------------

@test "without a fingerprint: trust on first use, in the known_hosts of the tool, StrictHostKeyChecking=accept-new" {
    prepare
    deliver --phase 1 --json
    [ "$status" -eq 0 ]
    [ "$(wc -l <"$EASY_CS_AI_KNOWN_HOSTS")" -eq 3 ]
    grep -q "^10.0.0.11 ssh-ed25519 $K_ENGINE$" "$EASY_CS_AI_KNOWN_HOSTS"
    [ "$(stat -c %a "$EASY_CS_AI_KNOWN_HOSTS")" = 600 ]
    grep -q "ssh 10.0.0.11 .*StrictHostKeyChecking=accept-new" "$CALLS"
    grep -q "UserKnownHostsFile=$EASY_CS_AI_KNOWN_HOSTS" "$CALLS"
    [ "$(jq -r .vms.engine.host_key <<<"$output")" = first-use ]
    [[ "$stderr" == *"trust on first use"* ]]
}

@test "the known_hosts of the tool is ~/.config/easy-cs-ai/known_hosts by default" {
    prepare
    unset EASY_CS_AI_KNOWN_HOSTS XDG_CONFIG_HOME
    export HOME="$BATS_TEST_TMPDIR/userhome"
    mkdir -p "$HOME"
    deliver --phase 1 --only engine
    [ "$status" -eq 0 ]
    [ -s "$HOME/.config/easy-cs-ai/known_hosts" ]
}

@test "a changed host key is refused (exit 4) with the line to remove, the other VMs go on" {
    prepare
    mkdir -p "$(dirname "$EASY_CS_AI_KNOWN_HOSTS")"
    printf '10.0.0.12 ssh-ed25519 %s\n' "AAAAnotthekeyofthisvmAAAAAAAAAAAAAAAAAAAAAAAA" >"$EASY_CS_AI_KNOWN_HOSTS"
    deliver --phase 1 --json
    [ "$status" -eq 4 ]
    [ "$(state web 1)" = failed ]
    [ "$(jq -r '.vms.web.phases["1"].error' <<<"$output")" = host_key ]
    [[ "$stderr" == *"changed"*"ssh-keygen -R 10.0.0.12 -f $EASY_CS_AI_KNOWN_HOSTS"* ]]
    [ "$(state engine 1)" = done ]
    [ "$(state db 1)" = done ]
    # not run on the VM whose key changed
    [ ! -e "$FAKE/fs/10.0.0.12/received/easy-cs-ai-1-install-web.sh" ]
}

@test "with a fingerprint that matches one key of the VM: accepted, that key alone is pinned, StrictHostKeyChecking=yes" {
    prepare
    printf 'ssh-rsa %s\nssh-ed25519 %s\n' "$K_ENGINE2" "$K_ENGINE" >"$FAKE/keys/10.0.0.11"
    jq --arg f "SHA256:$K_ENGINE" '.vms.engine.host_key_fingerprint = $f' "$HOSTS" >"$HOSTS.x" && mv "$HOSTS.x" "$HOSTS"
    deliver --phase 1 --only engine --json
    [ "$status" -eq 0 ]
    [ "$(wc -l <"$EASY_CS_AI_KNOWN_HOSTS")" -eq 1 ]
    grep -q "^10.0.0.11 ssh-ed25519 $K_ENGINE$" "$EASY_CS_AI_KNOWN_HOSTS"
    ! grep -q "$K_ENGINE2" "$EASY_CS_AI_KNOWN_HOSTS"
    grep -q "ssh 10.0.0.11 .*StrictHostKeyChecking=yes" "$CALLS"
    ! grep -q "ssh 10.0.0.11 .*accept-new" "$CALLS"
    grep -q 'ssh-keyscan 10.0.0.11 port=22' "$CALLS"
    [ "$(jq -r .vms.engine.host_key <<<"$output")" = fingerprint ]
    [ "$(jq -r .vms.engine.host_key_fingerprint <<<"$output")" = "SHA256:$K_ENGINE" ]
}

@test "the key is read on the port of the VM and the known_hosts line follows ssh's [address]:port form" {
    prepare
    jq --arg f "SHA256:$K_ENGINE" '.vms.engine.host_key_fingerprint = $f | .vms.engine.ssh_port = 2222' "$HOSTS" >"$HOSTS.x" && mv "$HOSTS.x" "$HOSTS"
    deliver --phase 1 --only engine
    [ "$status" -eq 0 ]
    grep -q 'ssh-keyscan 10.0.0.11 port=2222' "$CALLS"
    grep -q "^\[10.0.0.11\]:2222 ssh-ed25519 $K_ENGINE$" "$EASY_CS_AI_KNOWN_HOSTS"
    grep -q "ssh 10.0.0.11 port=2222 " "$CALLS"
}

@test "a fingerprint that matches no key of the VM: refused (exit 4), nothing written, the message names both fingerprints, the others go on" {
    prepare
    jq --arg f "SHA256:$K_ENGINE2" '.vms.engine.host_key_fingerprint = $f' "$HOSTS" >"$HOSTS.x" && mv "$HOSTS.x" "$HOSTS"
    deliver --phase 1 --json
    [ "$status" -eq 4 ]
    [ "$(state engine 1)" = failed ]
    [ "$(jq -r '.vms.engine.phases["1"].error' <<<"$output")" = host_key ]
    [[ "$stderr" == *"SHA256:$K_ENGINE"*"SHA256:$K_ENGINE2"*"ssh-keygen -R 10.0.0.11"* ]]
    ! grep -q '^10.0.0.11' "$EASY_CS_AI_KNOWN_HOSTS"
    # no ssh to the refused VM at all
    ! grep -q '^ssh 10.0.0.11' "$CALLS"
    [ "$(state web 1)" = done ]
    [ "$(state db 1)" = done ]
}

@test "a known_hosts line with another key for a VM that has a fingerprint: refused (exit 4), the file is not changed" {
    prepare
    mkdir -p "$(dirname "$EASY_CS_AI_KNOWN_HOSTS")"
    printf '10.0.0.11 ssh-ed25519 %s\n' "$K_ENGINE2" >"$EASY_CS_AI_KNOWN_HOSTS"
    cp "$EASY_CS_AI_KNOWN_HOSTS" before
    jq --arg f "SHA256:$K_ENGINE" '.vms.engine.host_key_fingerprint = $f' "$HOSTS" >"$HOSTS.x" && mv "$HOSTS.x" "$HOSTS"
    deliver --phase 1 --json
    [ "$status" -eq 4 ]
    [ "$(state engine 1)" = failed ]
    [[ "$stderr" == *"holds another key"*"SHA256:$K_ENGINE"*"ssh-keygen -R 10.0.0.11 -f $EASY_CS_AI_KNOWN_HOSTS"* ]]
    # the line of that VM is as it was (the other VMs wrote theirs)
    grep -q "^10.0.0.11 ssh-ed25519 $K_ENGINE2$" "$EASY_CS_AI_KNOWN_HOSTS"
    ! grep -q "$K_ENGINE$" "$EASY_CS_AI_KNOWN_HOSTS"
    [ "$(state web 1)" = done ]
}

@test "a known_hosts line that already holds the key of the fingerprint is kept as it is" {
    prepare
    mkdir -p "$(dirname "$EASY_CS_AI_KNOWN_HOSTS")"
    printf '10.0.0.11 ssh-ed25519 %s\n' "$K_ENGINE" >"$EASY_CS_AI_KNOWN_HOSTS"
    jq --arg f "SHA256:$K_ENGINE" '.vms.engine.host_key_fingerprint = $f' "$HOSTS" >"$HOSTS.x" && mv "$HOSTS.x" "$HOSTS"
    deliver --phase 1 --only engine
    [ "$status" -eq 0 ]
    [ "$(grep -c '^10.0.0.11' "$EASY_CS_AI_KNOWN_HOSTS")" -eq 1 ]
}

@test "the plan says, per VM, which mode of host key applies" {
    prepare
    jq --arg f "SHA256:$K_ENGINE" '.vms.engine.host_key_fingerprint = $f' "$HOSTS" >"$HOSTS.x" && mv "$HOSTS.x" "$HOSTS"
    deliver --dry-run
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"engine"*"pinned to SHA256:$K_ENGINE"* ]]
    [[ "$stderr" == *"web"*"trust on first use"* ]]
    [[ "$stderr" == *"private temporary folder"* ]]
}

# --- The connection --------------------------------------------------------------------------------

@test "every ssh and scp: BatchMode, no agent forwarding, no password, the identity file and the user of the document" {
    prepare
    deliver
    [ "$status" -eq 0 ]
    local line
    while IFS= read -r line; do
        [[ "$line" == *"BatchMode=yes"* && "$line" == *"ForwardAgent=no"* && "$line" == *"PasswordAuthentication=no"* ]] || { echo "$line"; return 1; }
        [[ "$line" == *"id=$HOME/.ssh/ops-key"* ]] || { echo "$line"; return 1; }
    done < <(grep -E '^(ssh|scp) ' "$CALLS")
    grep -q '^ssh 10.0.0.12 port=22 user=ubuntu' "$CALLS"
}

@test "the ssh_port of a VM overrides the one of ssh" {
    prepare
    jq '.ssh.port = 2200 | .vms.web.ssh_port = 2222' "$HOSTS" >"$HOSTS.x" && mv "$HOSTS.x" "$HOSTS"
    deliver --phase 1 --only engine --only web
    [ "$status" -eq 0 ]
    grep -q '^ssh 10.0.0.11 port=2200 ' "$CALLS"
    grep -q '^ssh 10.0.0.12 port=2222 ' "$CALLS"
    grep -q '^scp 10.0.0.12 port=2222 ' "$CALLS"
}

@test "a VM that does not answer: exit 4 naming the VM, its address and the port to open, after the timeout; the others go on" {
    prepare
    touch "$FAKE/down/10.0.0.13"
    deliver --phase 1 --timeout-s 1 --json
    [ "$status" -eq 4 ]
    [ "$(state db 1)" = failed ]
    [ "$(jq -r '.vms.db.phases["1"].error' <<<"$output")" = unreachable ]
    [[ "$stderr" == *"db (10.0.0.13) does not answer on SSH after 1s"*"open the port 22"* ]]
    [ "$(state engine 1)" = done ]
}

@test "a VM that answers late is waited for" {
    prepare
    touch "$FAKE/down/10.0.0.13"
    ( sleep 1; rm -f "$FAKE/down/10.0.0.13" ) &
    deliver --phase 1 --only db --timeout-s 20
    [ "$status" -eq 0 ]
    [ "$(grep -c '^ssh 10.0.0.13' "$CALLS")" -ge 2 ]
}

@test "a copy that fails is a network error (exit 5) and the folder of the VM is removed" {
    prepare
    export FAKE_SCP_FAIL=10.0.0.13
    deliver --phase 1 --json
    [ "$status" -eq 5 ]
    [ "$(state db 1)" = failed ]
    [ "$(jq -r '.vms.db.phases["1"].error' <<<"$output")" = transfer ]
    [ -z "$(ls -A "$FAKE/fs/10.0.0.13/tmp")" ]
    [ "$(state engine 1)" = done ]
}

# --- Options, plan, result ------------------------------------------------------------------------

@test "--only restricts the VMs, an unknown VM is exit 2" {
    prepare
    deliver --only web --phase 1
    [ "$status" -eq 0 ]
    ! grep -q 'start 1-engine' "$EVENTS"
    grep -q 'start 1-web' "$EVENTS"
    deliver --only cache
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"--only cache"* ]]
}

@test "--phase 1 does not run phase 2, and --phase must be 1 or 2" {
    prepare
    deliver --phase 1 --json
    [ "$status" -eq 0 ]
    [ "$(state web 2)" = skipped ]
    ! grep -q 'start 2-' "$EVENTS"
    deliver --phase 3
    [ "$status" -eq 2 ]
}

@test "--dry-run prints what it would copy and run, connects to nothing, writes nothing" {
    prepare
    deliver --dry-run --json
    [ "$status" -eq 0 ]
    [ ! -s "$CALLS" ]
    [ ! -e "$GEN/logs" ]
    [ ! -e "$EASY_CS_AI_KNOWN_HOSTS" ]
    [[ "$stderr" == *"copy easy-cs-ai-1-install-engine.sh to a private folder (0700) of the VM, run it as root with sudo"* ]]
    [[ "$stderr" == *"fetch the link file of engine"*"easy-cs-ai-2-link-web.sh"* ]]
    [ "$(jq -r .dry_run <<<"$output")" = true ]
    [ "$(state web 1)" = planned ]
    [ "$(state web 2)" = planned ]
    [ "$(state engine 2)" = skipped ]
}

@test "the --json document: per VM and phase done, failed or blocked, the generation and the exit code" {
    prepare
    deliver --json
    [ "$status" -eq 0 ]
    [ "$(jq -r '.schema_version, .command, .ok, .exit' <<<"$output" | tr '\n' ' ')" = "1 deliver true 0 " ]
    [ "$(jq -r .generation <<<"$output")" = gen ]
    [ "$(jq -r .directory <<<"$output")" = "$GEN" ]
    [ "$(jq -r '.vms | keys | join(",")' <<<"$output")" = db,engine,web ]
    [ "$(state engine 1)" = done ]
    [ "$(jq -r '.vms.engine.phases["1"].log' <<<"$output")" = "$GEN/logs/1-engine.log" ]
    [ "$(jq -r '.vms.web.address' <<<"$output")" = 10.0.0.12 ]
    # stdout is the document and nothing else
    jq -e . <<<"$output" >/dev/null
}

@test "running it again is safe: the same result, the log keeps both runs" {
    prepare
    deliver --json
    [ "$status" -eq 0 ]
    deliver --json
    [ "$status" -eq 0 ]
    [ "$(grep -c '^===' "$GEN/logs/1-engine.log")" -eq 2 ]
}

@test "it needs --yes when it does not run in a terminal, and asks nothing with --dry-run" {
    prepare
    run --separate-stderr bash "$DELIVER" "$CFG" --hosts "$HOSTS" --generation "$GEN" </dev/null
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"--yes"* ]]
    [ ! -s "$CALLS" ]
}

@test "usage errors are exit 2: no hosts file, no configuration, an unknown option, a generation that is not a folder or lacks a script" {
    prepare
    run --separate-stderr bash "$DELIVER" "$CFG" --yes
    [ "$status" -eq 2 ]
    run --separate-stderr bash "$DELIVER" --hosts "$HOSTS" --yes
    [ "$status" -eq 2 ]
    run --separate-stderr bash "$DELIVER" "$CFG" --hosts "$HOSTS" --bogus
    [ "$status" -eq 2 ]
    run --separate-stderr bash "$DELIVER" "$CFG" --hosts "$HOSTS" --generation "$BATS_TEST_TMPDIR/nope" --yes
    [ "$status" -eq 2 ]
    rm "$GEN/easy-cs-ai-1-install-db.sh"
    deliver
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"no install script for db"* ]]
    printf '{"vms":[]}' >"$CFG"
    deliver
    [ "$status" -eq 2 ]
    [ ! -s "$CALLS" ]
}

@test "--json on a usage error prints an error document" {
    prepare
    deliver --phase 9 --json
    [ "$status" -eq 2 ]
    [ "$(jq -r '.ok, .exit' <<<"$output" | tr '\n' ' ')" = "false 2 " ]
}

# --- The command of the CLI ------------------------------------------------------------------------

@test "easy-cs-ai deliver is a command of the CLI, in the help and the tree" {
    run --separate-stderr bash "$CLI" deliver --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"Usage: deliver <config> --hosts <hosts-file>"* ]]
    run --separate-stderr bash "$CLI" help
    [[ "$output$stderr" == *"deliver <file> --hosts <file>"* ]]
}

@test "through the CLI, without --generation the scripts are generated by script and delivered as written (parity)" {
    local home="$BATS_TEST_TMPDIR/home"
    mkdir -p "$home"/{engine,proxy,chat-interface,provisioning} out
    ln -s "$REAL/lib" "$home/lib"
    ln -s "$REAL/../vm_script" "$BATS_TEST_TMPDIR/vm_script"
    printf 'engine eng\nproxy prox\nchat-interface chat\n' >"$home/ranks.conf"
    fake_component() {
        cat >"$home/$1/$2.sh" <<FAKE
#!/usr/bin/env bash
jq -n '{name: "$2", type: "$1", component_version: "9.9", requires: $3, platforms: ["debian","ubuntu"], options: $4} + $5'
FAKE
    }
    fake_component proxy prox '[]' '[{"name":"tls","default":"self-signed","secret":false,"description":"c"},{"name":"server-name","default":"","secret":false,"description":"n"}]' '{"actions":["install","status","show-key","list-upstreams","export-link"]}'
    fake_component engine eng '[]' '[{"name":"port","default":"11434","secret":false,"description":"p"}]' '{}'
    fake_component chat-interface chat '["proxy"]' '[]' '{"action_options":{"add-endpoint":[{"name":"model"},{"name":"api-key-file"},{"name":"ca-file"}]}}'
    cat >"$CFG" <<'JSON'
{"schema_version":2,"vms":[
 {"name":"gpu","components":[{"component":"proxy/prox"},{"component":"engine/eng","name":"eng","models":[{"model":"m","name":"m","force":true}]}]},
 {"name":"web","components":[{"component":"proxy/prox"},{"component":"chat-interface/chat","name":"chat"}]}],
 "links":[{"model":{"vm_ref":"gpu","component_ref":"eng","model_ref":"m"},"chat_interface":{"vm_ref":"web","component_ref":"chat"}}]}
JSON
    printf '{"schema_version":1,"ssh":{"user":"root"},"vms":{"gpu":{"address":"10.0.0.11"},"web":{"address":"10.0.0.12"}}}' >"$HOSTS"
    # the real scripts are not run: the fake ssh keeps what it receives and answers success
    export EASY_CS_AI_HOME="$home" EASY_CS_AI_GENERATION_TIME=20261211-101010
    export FAKE_NO_RUN=1
    mkdir -p "$FAKE/fs/10.0.0.11/var/lib/easy-cs-ai"
    jq -n --arg k "$SECRET" '{schema_version:1, vm:"gpu", api_key:$k, proxy:{certificate_names:["10.0.0.11"]}}' >"$FAKE/fs/10.0.0.11/var/lib/easy-cs-ai/link-gpu.json"
    chmod 600 "$FAKE/fs/10.0.0.11/var/lib/easy-cs-ai/link-gpu.json"
    run --separate-stderr bash "$CLI" deliver "$CFG" --hosts "$HOSTS" --yes --json --package-version 0.1.0 --package-sha256 "$SHA"
    [ "$status" -eq 0 ]
    local dir
    dir="$(jq -r .directory <<<"$output")"
    [ "$dir" = "$BATS_TEST_TMPDIR/easy-cs-ai-20261211-101010" ]
    [ "$(jq -r '.vms.gpu.phases["1"].state, .vms.web.phases["1"].state, .vms.web.phases["2"].state' <<<"$output" | tr '\n' ' ')" = "done done done " ]
    cmp "$dir/easy-cs-ai-1-install-gpu.sh" "$FAKE/fs/10.0.0.11/received/easy-cs-ai-1-install-gpu.sh"
    cmp "$dir/easy-cs-ai-1-install-web.sh" "$FAKE/fs/10.0.0.12/received/easy-cs-ai-1-install-web.sh"
    cmp "$dir/easy-cs-ai-2-link-web.sh" "$FAKE/fs/10.0.0.12/received/easy-cs-ai-2-link-web.sh"
    [ "$(stat -c %a "$dir/logs/1-gpu.log")" = 600 ]
}


@test "--timeout was renamed --timeout-s (exit 2), and --timeout-s needs a number of seconds" {
    prepare
    deliver --phase 1 --timeout 5
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"renamed --timeout-s"* ]]
    deliver --phase 1 --timeout-s soon
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"--timeout-s needs a number of seconds"* ]]
}
