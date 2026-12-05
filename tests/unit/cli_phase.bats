#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

# run-phase (docs/spec-cli.md#run-phase) with fake components: the engine eng and the proxy prox record
# their calls in $CALLS; the chat interface chat records the arguments of add-endpoint and the content of
# its key and certificate files. FAKE_FAIL lists failing "<name>-<action>" entries (exit 5).

setup() {
    CLI="${BATS_TEST_DIRNAME}/../../package/bin/easy-cs-ai"
    REAL="${BATS_TEST_DIRNAME}/../../install_scripts"
    export EASY_CS_AI_HOME="$BATS_TEST_TMPDIR/home"
    export EASY_CS_AI_ROOT="$BATS_TEST_TMPDIR/root"
    export CALLS="$BATS_TEST_TMPDIR/calls"
    STATE="$EASY_CS_AI_ROOT/var/lib/easy-cs-ai/components"
    unset EASY_CS_AI_LOCK_HELD FAKE_FAIL EASY_CS_AI_LINK_CURL
    mkdir -p "$EASY_CS_AI_HOME"/{engine,proxy,chat-interface,provisioning}
    ln -s "$REAL/lib" "$EASY_CS_AI_HOME/lib"
    printf 'engine eng\nproxy prox\nchat-interface chat\nprovisioning fit\n' >"$EASY_CS_AI_HOME/ranks.conf"
    make_fake engine eng
    make_fake proxy prox
    make_fake chat-interface chat
    make_fake provisioning fit
    : >"$CALLS"
    BUNDLE="$BATS_TEST_TMPDIR/bundle.json"
    LINKFILE="$BATS_TEST_TMPDIR/link-gpu.json"
    # a fake curl that answers for the hosts listed in REACH
    cat >"$BATS_TEST_TMPDIR/curl" <<'CURL'
#!/usr/bin/env bash
for a in "$@"; do case "$a" in https://*) u="$a" ;; esac; done
h="${u#https://}"
h="${h%%[:/]*}"
[[ " ${REACH:-} " == *" $h "* ]]
CURL
    chmod +x "$BATS_TEST_TMPDIR/curl"
    export EASY_CS_AI_LINK_CURL="$BATS_TEST_TMPDIR/curl"
}

make_fake() {
    cat >"$EASY_CS_AI_HOME/$1/$2.sh" <<FAKE
#!/usr/bin/env bash
source "\$EASY_CS_AI_LIB/common.sh"
action="\$1"; shift
echo "$2 \$action \$*" >>"\$CALLS"
[[ " \${FAKE_FAIL:-} " == *" $2-\$action "* ]] && exit 5
case "\$action" in
describe) jq -n '{name: "$2", type: "$1", requires: [], options: [], actions: ["install", "uninstall", "status", "describe", "add-endpoint", "remove-endpoint", "list-endpoints", "export-link"]}' ;;
install)
    state_write $2 '{"name":"$2","type":"$1","version":"1","requires":[],"endpoint":{"url":"http://127.0.0.1:1","openai_base_url":"http://127.0.0.1:1/v1","protected":false},"models":[]}' ;;
status) state_read $2 >/dev/null 2>&1 || exit 4 ;;
check) echo '{"fits": true, "reason": ""}' ;;
add-model)
    state_write $2 "\$(state_read $2 | jq --arg m "\$1" '{name, type, models: ((.models // []) + [{name: \$m, exposed_via: null, linked_to: []}])}')" ;;
add-upstream) jq -n --arg u "https://host/\$1" '{url: \$u}' ;;
add-endpoint)
    ep="\$1"; by=""
    while [[ \$# -gt 0 ]]; do
        case "\$1" in
        --created-by) by="\$2"; shift ;;
        --api-key-file) echo "key=\$(cat "\$2")" >>"\$CALLS"; echo "keymode=\$(stat -c %a "\$2")" >>"\$CALLS"; shift ;;
        --ca-file) echo "ca=\$(cat "\$2")" >>"\$CALLS"; shift ;;
        esac
        shift
    done
    grep -v "^\$ep " "\$CALLS.eps" >"\$CALLS.eps.t" 2>/dev/null; mv -f "\$CALLS.eps.t" "\$CALLS.eps" 2>/dev/null
    echo "\$ep \$by" >>"\$CALLS.eps" ;;
remove-endpoint)
    grep -v "^\$1 " "\$CALLS.eps" >"\$CALLS.eps.t"; mv -f "\$CALLS.eps.t" "\$CALLS.eps" ;;
list-endpoints)
    jq -Rsc 'split("
") | map(select(length > 0) | split(" ")) | map({name: .[0], url: "https://x", model: null, created_by: (if .[1] == "" or .[1] == null then null else .[1] end)})' "\$CALLS.eps" 2>/dev/null || echo '[]' ;;
export-link)
    echo "stdin=\$(cat)" >>"\$CALLS" ;;
esac
exit 0
FAKE
}

cli() { run --separate-stderr bash "$CLI" "$@"; }

# an install bundle: the slice of an engine VM with a proxy, and one link that leaves it
install_bundle() {
    cat >"$BUNDLE" <<'JSON'
{ "schema_version": 1, "phase": "install", "generation": "easy-cs-ai-20261204-103000", "vm": "gpu",
  "slice": { "schema_version": 2, "vms": [ { "name": "gpu", "components": [
      { "component": "proxy/prox" }, { "component": "provisioning/fit" },
      { "component": "engine/eng", "name": "eng", "models": [ { "model": "m1", "name": "m1" } ] } ] } ] },
  "links": [ { "model": { "engine": "eng", "model": "m1" }, "to": { "vm": "web", "component": "chat" }, "endpoint": "web-eng-m1" } ] }
JSON
}

# a link bundle: this VM (web) shows m1 of eng of the VM gpu in its chat interface
link_bundle() {
    cat >"$BUNDLE" <<'JSON'
{ "schema_version": 1, "phase": "link", "generation": "easy-cs-ai-20261204-103000", "vm": "web",
  "links": [ { "from": { "vm": "gpu" }, "model": { "engine": "eng", "model": "m1" },
               "chat_interface": { "component": "chat", "implementation": "chat" }, "endpoint": "web-eng-m1" } ] }
JSON
}

# the link file of the VM gpu; link_file [<generation>] [<mode>]
link_file() {
    cat >"$LINKFILE" <<JSON
{ "schema_version": 1, "vm": "gpu", "written": "2026-12-04T10:30:00Z", "api_key": "secret-key-0123456789",
  "proxy": { "port": 443, "server_name": "gpu.example.org", "certificate": "PEMTEXT",
             "certificate_names": ["gpu.example.org", "10.0.0.5"] },
  "generation": "${1:-easy-cs-ai-20261204-103000}",
  "links": [], "models": [ { "engine": "eng", "model": "m1", "name": "eng-m1", "url": "https://gpu.example.org/eng-m1/v1" } ] }
JSON
    chmod "${2:-600}" "$LINKFILE"
}

install_chat() { EASY_CS_AI_LIB="$EASY_CS_AI_HOME/lib" bash "$EASY_CS_AI_HOME/chat-interface/chat.sh" install >/dev/null; : >"$CALLS"; }

# --- usage ---------------------------------------------------------------------------------

@test "run-phase needs a phase, a known phase and a bundle" {
    cli run-phase
    [ "$status" -eq 2 ]
    cli run-phase frobnicate x
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"install, link"* ]]
    cli run-phase install
    [ "$status" -eq 2 ]
    cli run-phase install "$BATS_TEST_TMPDIR/absent.json"
    [ "$status" -eq 2 ]
}

@test "a bundle of another version, of another phase or that is not JSON is exit 2" {
    install_bundle
    cli run-phase link "$BUNDLE" "$LINKFILE"
    [ "$status" -eq 2 ]
    jq '.schema_version = 2' "$BUNDLE" >"$BUNDLE.2" && mv "$BUNDLE.2" "$BUNDLE"
    cli run-phase install "$BUNDLE"
    [ "$status" -eq 2 ]
    echo 'not json' >"$BUNDLE"
    cli run-phase install "$BUNDLE"
    [ "$status" -eq 2 ]
}

@test "run-phase is in the tree of commands, marked used by the generated scripts" {
    cli help
    [[ "$output" == *"run-phase"*"used by the generated scripts"* ]]
}

# --- install ------------------------------------------------------------------------------

@test "install applies the slice, then writes the link file with the VM, the generation and the links" {
    install_bundle
    cli run-phase install "$BUNDLE"
    [ "$status" -eq 0 ]
    [ -f "$STATE/eng.json" ] && [ -f "$STATE/prox.json" ]
    grep -q "^prox export-link --vm gpu --generation easy-cs-ai-20261204-103000 --links -$" "$CALLS"
    stdin="$(grep '^stdin=' "$CALLS")"
    [ "$(jq -c '.[0].endpoint' <<<"${stdin#stdin=}")" = '"web-eng-m1"' ]
    # the export comes after apply
    [ "$(grep -n 'eng install' "$CALLS" | head -1 | cut -d: -f1)" -lt "$(grep -n 'export-link' "$CALLS" | head -1 | cut -d: -f1)" ]
}

@test "install writes no link file when no link leaves the VM" {
    install_bundle
    jq '.links = []' "$BUNDLE" >"$BUNDLE.2" && mv "$BUNDLE.2" "$BUNDLE"
    cli run-phase install "$BUNDLE"
    [ "$status" -eq 0 ]
    run ! grep -q export-link "$CALLS"
}

@test "install of a lone VM with no name passes no --vm" {
    install_bundle
    jq '.vm = null | .slice.vms[0] |= del(.name)' "$BUNDLE" >"$BUNDLE.2" && mv "$BUNDLE.2" "$BUNDLE"
    cli run-phase install "$BUNDLE"
    [ "$status" -eq 0 ]
    grep -q "^prox export-link --generation easy-cs-ai-20261204-103000 --links -$" "$CALLS"
}

@test "install: a failure of apply writes no link file and keeps the exit code of the step" {
    install_bundle
    FAKE_FAIL="eng-install" cli run-phase install "$BUNDLE"
    [ "$status" -ne 0 ]
    run ! grep -q export-link "$CALLS"
}

@test "install: apply succeeded and export-link failed is exit 1, saying to run the script again" {
    install_bundle
    FAKE_FAIL="prox-export-link" cli run-phase install "$BUNDLE"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"link file is NOT written"* && "$stderr" == *"run the script again"* ]]
    [ -f "$STATE/eng.json" ]
}

@test "a failed phase says where to look and to run the same script again, with its name and its exit code" {
    install_bundle
    FAKE_FAIL="eng-install" cli run-phase install "$BUNDLE"
    [ "$status" -ne 0 ]
    [[ "$stderr" == *"easy-cs-ai-1-install-gpu.sh failed (exit $status)."* ]]
    [[ "$stderr" == *"journalctl -t easy-cs-ai"* ]]
    [[ "$stderr" == *"sudo ./easy-cs-ai-1-install-gpu.sh"* && "$stderr" == *"idempotent"* ]]
    FAKE_FAIL="prox-export-link" cli run-phase install "$BUNDLE"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"link file is NOT written"* && "$stderr" == *"sudo ./easy-cs-ai-1-install-gpu.sh"* ]]
    link_bundle
    link_file
    install_chat
    FAKE_FAIL="chat-add-endpoint" REACH="gpu.example.org" cli run-phase link "$BUNDLE" "$LINKFILE"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"easy-cs-ai-2-link-web.sh failed (exit 1)."* ]]
    [[ "$stderr" == *"sudo ./easy-cs-ai-2-link-web.sh <link-file>..."* ]]
    link_file easy-cs-ai-20261101-000000
    REACH="gpu.example.org" cli run-phase link "$BUNDLE" "$LINKFILE"
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"easy-cs-ai-1-install-gpu.sh of "* && "$stderr" == *"sudo ./easy-cs-ai-2-link-web.sh <link-file>..."* ]]
}

@test "the hint of a failure is not printed on success, with --dry-run or for a call that is wrong" {
    install_bundle
    cli run-phase install "$BUNDLE"
    [ "$status" -eq 0 ]
    [[ "$stderr" != *"What to do"* ]]
    cli run-phase install "$BUNDLE" --dry-run
    [[ "$stderr" != *"What to do"* ]]
    cli run-phase install "$BATS_TEST_TMPDIR/absent.json"
    [ "$status" -eq 2 ]
    [[ "$stderr" != *"What to do"* ]]
    echo '{"schema_version":1,"phase":"link"}' >"$BUNDLE.2"
    cli run-phase install "$BUNDLE.2"
    [ "$status" -eq 2 ]
    [[ "$stderr" != *"What to do"* ]]
}

@test "install: a re-run converges and writes the file again" {
    install_bundle
    cli run-phase install "$BUNDLE"
    cli run-phase install "$BUNDLE"
    [ "$status" -eq 0 ]
    [ "$(grep -c export-link "$CALLS")" -eq 2 ]
}

@test "install --dry-run prints the plan and does nothing" {
    install_bundle
    cli --dry-run run-phase install "$BUNDLE"
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"plan: apply the slice of gpu"* && "$stderr" == *"plan: write the link file"* ]]
    [ ! -s "$CALLS" ]
}

@test "install --json gives the steps it ran" {
    install_bundle
    cli --json run-phase install "$BUNDLE"
    [ "$status" -eq 0 ]
    [ "$(jq -r '.command, .ok' <<<"$output" | tr '\n' ' ')" = "run-phase true " ]
    [ "$(jq -r '[.steps[].step] | join(",")' <<<"$output")" = "apply,export-link" ]
    FAKE_FAIL="prox-export-link" cli --json run-phase install "$BUNDLE"
    [ "$status" -eq 1 ]
    [ "$(jq -r '.failed_step' <<<"$output")" = "export-link" ]
}

# --- link ---------------------------------------------------------------------------------

@test "link adds the endpoint with the URL of the file, its key and its certificate, through files" {
    link_bundle
    link_file
    install_chat
    REACH="gpu.example.org" cli run-phase link "$BUNDLE" "$LINKFILE"
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"link files removed"* ]]
    grep -q "^chat add-endpoint web-eng-m1 https://gpu.example.org/eng-m1/v1 --model m1 --api-key-file .* --ca-file " "$CALLS"
    grep -q "^key=secret-key-0123456789$" "$CALLS"
    grep -q "^keymode=600$" "$CALLS"
    grep -q "^ca=PEMTEXT$" "$CALLS"
    # the key is never on a command line, in the output or left in a file
    run ! grep -q "add-endpoint.*secret-key" "$CALLS"
    [[ "$output$stderr" != *"secret-key-0123456789"* ]]
    # the copy of the link file is removed at the end of a run that succeeded
    [ ! -e "$LINKFILE" ]
}

@test "link picks the first name of the certificate that answers, and --host overrides it" {
    link_bundle
    link_file
    install_chat
    REACH="10.0.0.5" cli run-phase link "$BUNDLE" "$LINKFILE"
    [ "$status" -eq 0 ]
    grep -q "add-endpoint web-eng-m1 https://10.0.0.5/eng-m1/v1" "$CALLS"
    : >"$CALLS"
    link_file
    # no host answers (no DNS, nothing reachable): --host gives the address and is not probed
    REACH="" cli run-phase link "$BUNDLE" --host gpu=gpu.example.org --keep-link-files "$LINKFILE"
    [ "$status" -eq 0 ]
    grep -q "add-endpoint web-eng-m1 https://gpu.example.org/eng-m1/v1" "$CALLS"
}

@test "link uses the port of the proxy in the URL when it is not 443" {
    link_bundle
    link_file
    install_chat
    jq '.proxy.port = 9443' "$LINKFILE" >"$LINKFILE.2" && mv "$LINKFILE.2" "$LINKFILE" && chmod 600 "$LINKFILE"
    REACH="gpu.example.org" cli run-phase link "$BUNDLE" "$LINKFILE"
    grep -q "https://gpu.example.org:9443/eng-m1/v1" "$CALLS"
}

@test "link: a --host the certificate does not cover is exit 2, and no host answering is exit 4" {
    link_bundle
    link_file
    install_chat
    cli run-phase link "$BUNDLE" --host gpu=other.example.org "$LINKFILE"
    [ "$status" -eq 2 ]
    REACH="" cli run-phase link "$BUNDLE" "$LINKFILE"
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"candidates"* && "$stderr" == *"--host gpu=<host>"* ]]
    run ! grep -q add-endpoint "$CALLS"
}

@test "link refuses a link file of another generation with exit 4, naming the script to run" {
    link_bundle
    link_file easy-cs-ai-20261101-000000
    install_chat
    REACH="gpu.example.org" cli run-phase link "$BUNDLE" "$LINKFILE"
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"another generation"* && "$stderr" == *"easy-cs-ai-1-install-gpu.sh"* ]]
    run ! grep -q add-endpoint "$CALLS"
}

@test "link refuses a link file readable by others with exit 2 and the chmod to run" {
    link_bundle
    link_file easy-cs-ai-20261204-103000 644
    install_chat
    cli run-phase link "$BUNDLE" "$LINKFILE"
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"chmod 600"* ]]
}

@test "link refuses a missing, unreadable or foreign file with exit 2" {
    link_bundle
    install_chat
    cli run-phase link "$BUNDLE"
    [ "$status" -eq 2 ]
    cli run-phase link "$BUNDLE" "$BATS_TEST_TMPDIR/absent.json"
    [ "$status" -eq 2 ]
    echo '{"hello":1}' >"$LINKFILE"
    chmod 600 "$LINKFILE"
    cli run-phase link "$BUNDLE" "$LINKFILE"
    [ "$status" -eq 2 ]
}

@test "link: the chat interface not installed is exit 4, naming the install script of this VM" {
    link_bundle
    link_file
    REACH="gpu.example.org" cli run-phase link "$BUNDLE" "$LINKFILE"
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"easy-cs-ai-1-install-web.sh"* ]]
    run ! grep -q add-endpoint "$CALLS"
}

@test "link connects what it can and reports the rest: a model absent from its file, a VM with no file" {
    link_bundle
    link_file
    install_chat
    jq '.links += [{ "from": { "vm": "gpu" }, "model": { "engine": "eng", "model": "m2" }, "chat_interface": { "component": "chat", "implementation": "chat" }, "endpoint": "web-eng-m2" },
                   { "from": { "vm": "other" }, "model": { "engine": "eng", "model": "m3" }, "chat_interface": { "component": "chat", "implementation": "chat" }, "endpoint": "web-eng-m3" }]' \
        "$BUNDLE" >"$BUNDLE.2" && mv "$BUNDLE.2" "$BUNDLE"
    REACH="gpu.example.org" cli run-phase link "$BUNDLE" "$LINKFILE"
    [ "$status" -eq 4 ]
    err="$stderr"
    grep -q "add-endpoint web-eng-m1 " "$CALLS"
    run ! grep -q "add-endpoint web-eng-m2" "$CALLS"
    [[ "$err" == *"m2"* && "$err" == *"easy-cs-ai-1-install-other.sh"* ]]
}

@test "link: a failing add-endpoint is exit 1" {
    link_bundle
    link_file
    install_chat
    FAKE_FAIL="chat-add-endpoint" REACH="gpu.example.org" cli run-phase link "$BUNDLE" "$LINKFILE"
    [ "$status" -eq 1 ]
}

@test "link removes the copies of the link files at the end of a run of exit 0 only" {
    link_bundle
    link_file
    install_chat
    FAKE_FAIL="chat-add-endpoint" REACH="gpu.example.org" cli run-phase link "$BUNDLE" "$LINKFILE"
    [ "$status" -eq 1 ]
    [ -f "$LINKFILE" ]
    [[ "$stderr" == *"link files kept: run the script again"* ]]
    REACH="gpu.example.org" cli run-phase link "$BUNDLE" "$LINKFILE"
    [ "$status" -eq 0 ]
    [ ! -e "$LINKFILE" ]
}

@test "link --keep-link-files keeps the copies and says they hold the key" {
    link_bundle
    link_file
    install_chat
    REACH="gpu.example.org" cli run-phase link "$BUNDLE" --keep-link-files "$LINKFILE"
    [ "$status" -eq 0 ]
    [ -f "$LINKFILE" ]
    [ "$(stat -c %a "$LINKFILE")" = 600 ]
    [[ "$stderr" == *"link files kept: they hold the API key"* ]]
    [[ "$output$stderr" != *"secret-key-0123456789"* ]]
}

@test "link keeps the copies when a precondition is not met, a host is missing or --dry-run" {
    link_bundle
    link_file
    install_chat
    REACH="" cli run-phase link "$BUNDLE" "$LINKFILE"
    [ "$status" -eq 4 ]
    [ -f "$LINKFILE" ]
    link_file other-generation
    REACH="gpu.example.org" cli run-phase link "$BUNDLE" "$LINKFILE"
    [ "$status" -eq 4 ]
    [ -f "$LINKFILE" ]
    link_file
    REACH="gpu.example.org" cli run-phase link "$BUNDLE" --dry-run "$LINKFILE"
    [ "$status" -eq 0 ]
    [ -f "$LINKFILE" ]
}

@test "link keeps the copies when --prune fails" {
    link_bundle
    link_file
    install_chat
    printf 'web-eng-old link-script\n' >"$CALLS.eps"
    FAKE_FAIL="chat-remove-endpoint" REACH="gpu.example.org" cli run-phase link "$BUNDLE" --prune "$LINKFILE"
    [ "$status" -eq 1 ]
    [ -f "$LINKFILE" ]
}

@test "link: a copy that cannot be removed is a warning and the run stays exit 0" {
    [ "$(id -u)" -ne 0 ] || skip "root can remove files of a read-only folder"
    link_bundle
    link_file
    install_chat
    dir="$BATS_TEST_TMPDIR/ro"
    mkdir "$dir"
    cp "$LINKFILE" "$dir/link.json"
    chmod 600 "$dir/link.json"
    chmod 500 "$dir"
    REACH="gpu.example.org" cli run-phase link "$BUNDLE" "$dir/link.json"
    chmod 700 "$dir"
    [ "$status" -eq 0 ]
    [ -f "$dir/link.json" ]
    [[ "$stderr" == *"could not remove the link file"* ]]
}

@test "link: --remove-link-files of the first scripts is an unknown option, and a too open file is exit 2 (nothing removed)" {
    link_bundle
    link_file
    install_chat
    cli run-phase link "$BUNDLE" --remove-link-files "$LINKFILE"
    [ "$status" -eq 2 ]
    [ -f "$LINKFILE" ]
    chmod 644 "$LINKFILE"
    REACH="gpu.example.org" cli run-phase link "$BUNDLE" "$LINKFILE"
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"chmod 600"* ]]
    [ -f "$LINKFILE" ]
}

@test "link of a lone engine VM with no name finds its file" {
    link_bundle
    jq '.links[0].from.vm = null' "$BUNDLE" >"$BUNDLE.2" && mv "$BUNDLE.2" "$BUNDLE"
    link_file
    jq '.vm = null' "$LINKFILE" >"$LINKFILE.2" && mv "$LINKFILE.2" "$LINKFILE" && chmod 600 "$LINKFILE"
    install_chat
    REACH="gpu.example.org" cli run-phase link "$BUNDLE" "$LINKFILE"
    [ "$status" -eq 0 ]
}

@test "link marks the endpoints it creates, and a stale one is listed, then removed by --prune, an endpoint added by hand never" {
    link_bundle
    link_file
    install_chat
    printf 'web-eng-old link-script
hand-made 
' >"$CALLS.eps"
    REACH="gpu.example.org" cli run-phase link "$BUNDLE" "$LINKFILE"
    [ "$status" -eq 0 ]
    grep -q "add-endpoint web-eng-m1 .* --created-by link-script" "$CALLS"
    [[ "$stderr" == *"web-eng-old was created by a link script"*"--prune"* ]]
    [[ "$stderr" != *"hand-made"* && "$stderr" != *"web-eng-m1 was created"* ]]
    run ! grep -q "remove-endpoint" "$CALLS"
    link_file
    REACH="gpu.example.org" cli run-phase link "$BUNDLE" --prune "$LINKFILE"
    [ "$status" -eq 0 ]
    grep -q "^chat remove-endpoint web-eng-old$" "$CALLS"
    err="$stderr"
    run ! grep -q "remove-endpoint hand-made\|remove-endpoint web-eng-m1" "$CALLS"
    [[ "$err" == *"endpoint web-eng-old removed"* ]]
}

@test "link --prune removes nothing when something is left to link" {
    link_bundle
    link_file
    install_chat
    printf 'web-eng-old link-script
' >"$CALLS.eps"
    cli run-phase link "$BUNDLE" --prune "$LINKFILE"
    [ "$status" -eq 4 ]
    run ! grep -q "remove-endpoint" "$CALLS"
}

@test "link --dry-run prints the plan without any key" {
    link_bundle
    link_file
    install_chat
    cli --dry-run run-phase link "$BUNDLE" "$LINKFILE"
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"plan: link m1 of eng"* && "$stderr" != *"secret-key"* ]]
    run ! grep -q add-endpoint "$CALLS"
}


# --- the update: "upgrade" in the bundle (docs/spec-update.md) ------------------------------------------------

# a fake engine `ver` whose default version is FAKE_DEFAULT and which takes --version
make_versioned() {
    cat >"$EASY_CS_AI_HOME/engine/ver.sh" <<'FAKE'
#!/usr/bin/env bash
source "$EASY_CS_AI_LIB/common.sh"
action="$1"; shift
echo "ver $action $*" >>"$CALLS"
case "$action" in
describe) jq -n --arg v "${FAKE_DEFAULT:-1}" '{name: "ver", type: "engine", component_version: $v, requires: [], options: [{name: "version", secret: false}]}' ;;
install)
    v="${FAKE_DEFAULT:-1}"
    while [[ $# -gt 0 ]]; do case "$1" in --version) v="$2"; shift ;; esac; shift; done
    state_write ver "$(jq -n --arg v "$v" '{name: "ver", type: "engine", version: $v, requires: [], models: []}')" ;;
esac
exit 0
FAKE
    printf 'engine ver\nproxy prox\nchat-interface chat\nprovisioning fit\n' >"$EASY_CS_AI_HOME/ranks.conf"
}

versioned_bundle() { # [true|false: the upgrade field, absent when empty]
    cat >"$BUNDLE" <<'JSON'
{ "schema_version": 1, "phase": "install", "generation": "easy-cs-ai-20261205-090000", "vm": null,
  "slice": { "schema_version": 2, "vms": [ { "components": [ { "component": "engine/ver", "name": "ver" } ] } ] },
  "links": [] }
JSON
    if [[ -n "${1:-}" ]]; then jq --argjson u "$1" '.upgrade = $u' "$BUNDLE" >"$BUNDLE.2" && mv "$BUNDLE.2" "$BUNDLE"; fi
}

@test "install: without upgrade in the bundle the components stay, and the log says what is available" {
    make_versioned
    versioned_bundle
    FAKE_DEFAULT=1 cli run-phase install "$BUNDLE"
    [ "$status" -eq 0 ]
    : >"$CALLS"
    FAKE_DEFAULT=2 cli run-phase install "$BUNDLE"
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"engine ver: unchanged (1), 2 available"* ]]
    run ! grep -q -- '--upgrade' "$CALLS"
    [ "$(jq -r .version "$STATE/ver.json")" = 1 ]
}

@test "install: \"upgrade\": true is passed to apply, the component follows the default of the package" {
    make_versioned
    versioned_bundle
    FAKE_DEFAULT=1 cli run-phase install "$BUNDLE"
    versioned_bundle true
    : >"$CALLS"
    FAKE_DEFAULT=2 cli run-phase install "$BUNDLE"
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"engine ver: upgraded 1 -> 2"* ]]
    [ "$(jq -r .version "$STATE/ver.json")" = 2 ]
}

@test "install: --json gives the status of each component with both versions, and the dry run says --upgrade" {
    make_versioned
    versioned_bundle true
    FAKE_DEFAULT=1 cli run-phase install "$BUNDLE"
    FAKE_DEFAULT=2 cli --json run-phase install "$BUNDLE"
    [ "$status" -eq 0 ]
    [ "$(jq -c '.components' <<<"$output")" = '[{"component":"engine/ver","status":"upgraded","version_before":"1","version":"2"}]' ]
    [ "$(jq -c '[.steps[].step]' <<<"$output")" = '["apply"]' ]
    cli --dry-run run-phase install "$BUNDLE"
    [[ "$stderr" == *"apply the slice of this VM with --upgrade"* ]]
}

@test "install: an upgrade field that is not true or false is exit 2" {
    make_versioned
    versioned_bundle
    jq '.upgrade = "yes"' "$BUNDLE" >"$BUNDLE.2" && mv "$BUNDLE.2" "$BUNDLE"
    cli run-phase install "$BUNDLE"
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"upgrade"* ]]
}
