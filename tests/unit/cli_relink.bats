#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

# relink (docs/spec-maintenance-commands.md, section 4) with a fake chat interface "chat": it keeps its
# endpoints in $EPS (name, url, model, created_by, a fingerprint of url|model|key|ca), records the
# arguments of every call in $CALLS and the content of the key and certificate files it is given, and
# answers add-endpoint with {"changed": true|false} like the real one. FAKE_FAIL lists failing
# "<name>-<action>" entries (exit 5).

setup() {
    CLI="${BATS_TEST_DIRNAME}/../../package/bin/easy-cs-ai"
    REAL="${BATS_TEST_DIRNAME}/../../install_scripts"
    export EASY_CS_AI_HOME="$BATS_TEST_TMPDIR/home"
    export EASY_CS_AI_ROOT="$BATS_TEST_TMPDIR/root"
    export CALLS="$BATS_TEST_TMPDIR/calls"
    export EPS="$BATS_TEST_TMPDIR/eps"
    unset EASY_CS_AI_LOCK_HELD FAKE_FAIL EASY_CS_AI_LINK_CURL REACH
    mkdir -p "$EASY_CS_AI_HOME"/{engine,proxy,chat-interface,provisioning}
    ln -s "$REAL/lib" "$EASY_CS_AI_HOME/lib"
    printf 'chat-interface chat\nchat-interface chat2\n' >"$EASY_CS_AI_HOME/ranks.conf"
    make_fake chat
    : >"$CALLS"
    : >"$EPS"
    LINKFILE="$BATS_TEST_TMPDIR/link-gpu.json"
    cat >"$BATS_TEST_TMPDIR/curl" <<'CURL'
#!/usr/bin/env bash
for a in "$@"; do case "$a" in https://*) u="$a" ;; esac; done
h="${u#https://}"
h="${h%%[:/]*}"
[[ " ${REACH:-} " == *" $h "* ]]
CURL
    chmod +x "$BATS_TEST_TMPDIR/curl"
    export EASY_CS_AI_LINK_CURL="$BATS_TEST_TMPDIR/curl"
    export REACH="gpu.example.org 10.0.0.5"
    install_chat chat
}

make_fake() {
    cat >"$EASY_CS_AI_HOME/chat-interface/$1.sh" <<FAKE
#!/usr/bin/env bash
source "\$EASY_CS_AI_LIB/common.sh"
action="\$1"; shift
echo "$1 \$action \$*" >>"\$CALLS"
[[ " \${FAKE_FAIL:-} " == *" $1-\$action "* ]] && exit 5
case "\$action" in
describe) jq -n '{name: "$1", type: "chat-interface", requires: [], options: [], actions: ["install", "uninstall", "status", "describe", "add-endpoint", "remove-endpoint", "list-endpoints"]}' ;;
install) state_write $1 '{"name":"$1","type":"chat-interface","version":"1","requires":[],"models":[]}' ;;
status) state_read $1 >/dev/null 2>&1 || exit 4 ;;
add-endpoint)
    ep="\$1"; url="\$2"; shift 2; by=""; model=""; key=""; ca=""; repl=""; dry=0
    while [[ \$# -gt 0 ]]; do
        case "\$1" in
        --created-by) by="\$2"; shift ;;
        --replaces) repl="\$2"; shift ;;
        --dry-run) dry=1 ;;
        --model) model="\$2"; shift ;;
        --api-key-file) key="\$(cat "\$2")"; echo "key=\$key" >>"\$CALLS"; echo "keymode=\$(stat -c %a "\$2")" >>"\$CALLS"; shift ;;
        --ca-file) ca="\$(cat "\$2")"; echo "ca=\$ca" >>"\$CALLS"; shift ;;
        esac
        shift
    done
    fp="\$url|\$model|\$key|\$ca|\$by"
    old="\$(awk -F'\t' -v n="\$ep" '\$1 == n { print \$5 }' "\$EPS")"
    if [[ \$dry == 1 ]]; then
        echo "dry-run \$ep" >>"\$CALLS"
        oldkey="\$(cut -d'|' -f3 <<<"\$old")"; oldca="\$(cut -d'|' -f4 <<<"\$old")"
        jq -n --arg k "\$([[ "\$oldkey" == "\$key" ]] && echo same || echo changed)" --arg c "\$([[ "\$oldca" == "\$ca" ]] && echo same || echo changed)" '{dry_run: true, url: "x", key: \$k, certificate: \$c, changed: true}'
        exit 0
    fi
    [[ -z "\$repl" ]] || { grep -v "^\$repl	" "\$EPS" >"\$EPS.t"; mv -f "\$EPS.t" "\$EPS"; echo "recreate" >>"\$CALLS"; }
    grep -v "^\$ep	" "\$EPS" >"\$EPS.t"; mv -f "\$EPS.t" "\$EPS"
    printf '%s\t%s\t%s\t%s\t%s\n' "\$ep" "\$url" "\$model" "\$by" "\$fp" >>"\$EPS"
    if [[ "\$old" == "\$fp" ]]; then echo '{"url":"x","changed":false}'; else echo '{"url":"x","changed":true}'; fi ;;
remove-endpoint)
    grep -v "^\$1	" "\$EPS" >"\$EPS.t"; mv -f "\$EPS.t" "\$EPS" ;;
list-endpoints)
    jq -Rsc 'split("\n") | map(select(length > 0) | split("\t")) | map({name: .[0], url: .[1], model: (if .[2] == "" then null else .[2] end), created_by: (if .[3] == "" then null else .[3] end)})' "\$EPS" ;;
esac
exit 0
FAKE
}

cli() { run --separate-stderr bash "$CLI" "$@"; }

install_chat() { EASY_CS_AI_LIB="$EASY_CS_AI_HOME/lib" bash "$EASY_CS_AI_HOME/chat-interface/$1.sh" install >/dev/null; : >"$CALLS"; }

# an endpoint that exists on this VM before the relink: ep <name> <url> <model> [<created_by>] [<key>] [<ca>]
ep() {
    local fp="$2|$3|${5:-old-key}|${6:-OLDPEM}|${4:-}"
    printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "${4:-}" "$fp" >>"$EPS"
}

# the link file of the VM gpu: link_file [<mode>] [<vm>] [<generation>] [<key>]
link_file() {
    local vm="${2:-gpu}" f="$BATS_TEST_TMPDIR/link-${2:-gpu}.json"
    jq -n --arg vm "$vm" --arg gen "${3:-easy-cs-ai-20261204-103000}" --arg key "${4:-secret-key-0123456789}" '
      { schema_version: 1, vm: $vm, written: "2026-12-04T10:30:00Z", api_key: $key,
        proxy: { port: 443, server_name: "gpu.example.org", certificate: "NEWPEM", certificate_names: ["gpu.example.org", "10.0.0.5"] },
        generation: $gen,
        links: [ { model: { engine: "eng", model: "m1" }, to: { vm: "web", component: "chat" }, endpoint: ($vm + "-eng-m1") } ],
        models: [ { engine: "eng", model: "m1", name: "eng-m1", url: "https://gpu.example.org/eng-m1/v1" },
                  { engine: "eng", model: "m2", name: "eng-m2", url: "https://gpu.example.org/eng-m2/v1" } ] }' >"$f"
    chmod "${1:-600}" "$f"
    LINKFILE="$f"
}

endpoints() { jq -Rsc 'split("\n") | map(select(length > 0) | split("\t") | .[0])' "$EPS"; }

# --- the update ---------------------------------------------------------------------------

@test "relink repoints an existing endpoint: url, key and certificate, the mark kept, the key never on a command line" {
    ep gpu-eng-m1 https://old.example.org/eng-m1/v1 m1 link-script
    link_file
    cli relink "$LINKFILE"
    [ "$status" -eq 0 ]
    grep -q '^gpu-eng-m1	https://gpu.example.org/eng-m1/v1	m1	link-script' "$EPS"
    grep -q '^key=secret-key-0123456789$' "$CALLS"
    grep -q '^ca=NEWPEM$' "$CALLS"
    grep -q '^keymode=600$' "$CALLS"
    grep -q '^chat add-endpoint gpu-eng-m1 https://gpu.example.org/eng-m1/v1 --model m1 --api-key-file .* --ca-file .* --created-by link-script$' "$CALLS"
    ! grep -q 'secret-key-0123456789.*add-endpoint\|add-endpoint.*secret-key' "$CALLS"
    [[ "$stderr" == *"endpoint gpu-eng-m1: updated"* ]]
    [[ "$output$stderr" != *secret-key-0123456789* ]]
}

@test "relink twice: the second run says unchanged and the copy of the link file is gone after the first" {
    ep gpu-eng-m1 https://old.example.org/eng-m1/v1 m1 link-script
    link_file
    cli relink "$LINKFILE" --keep-link-files
    [ "$status" -eq 0 ]
    [ -f "$LINKFILE" ]
    [[ "$stderr" == *"link files kept"* ]]
    cli relink "$LINKFILE"
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"endpoint gpu-eng-m1: unchanged"* ]]
    [[ "$stderr" == *"link files removed"* ]]
    [ ! -e "$LINKFILE" ]
}

@test "relink keeps an endpoint added by hand unmarked" {
    ep gpu-eng-m1 https://old.example.org/eng-m1/v1 m1
    link_file
    cli relink "$LINKFILE"
    [ "$status" -eq 0 ]
    ! grep -q -- '--created-by' "$CALLS"
}

@test "relink accepts a link file of another generation" {
    ep gpu-eng-m1 https://old.example.org/eng-m1/v1 m1 link-script
    link_file 600 gpu easy-cs-ai-20200101-000000
    cli relink "$LINKFILE"
    [ "$status" -eq 0 ]
    grep -q '^gpu-eng-m1	https://gpu.example.org' "$EPS"
}

# --- the host -------------------------------------------------------------------------------

@test "relink: the host is the server name of the file when it answers" {
    ep gpu-eng-m1 https://old/eng-m1/v1 m1 link-script
    link_file
    cli relink "$LINKFILE"
    [ "$status" -eq 0 ]
    grep -q 'https://gpu.example.org/eng-m1/v1' "$EPS"
}

@test "relink: the first covered name that answers when the server name does not" {
    ep gpu-eng-m1 https://old/eng-m1/v1 m1 link-script
    link_file
    REACH="10.0.0.5" cli relink "$LINKFILE"
    [ "$status" -eq 0 ]
    grep -q 'https://10.0.0.5/eng-m1/v1' "$EPS"
}

@test "relink --host: a name the certificate covers is used with no probe" {
    ep gpu-eng-m1 https://old/eng-m1/v1 m1 link-script
    link_file
    REACH="" cli relink "$LINKFILE" --host gpu=10.0.0.5
    [ "$status" -eq 0 ]
    grep -q 'https://10.0.0.5/eng-m1/v1' "$EPS"
}

@test "relink --host with a name the certificate does not cover is exit 2 and lists what it covers" {
    ep gpu-eng-m1 https://old/eng-m1/v1 m1 link-script
    link_file
    cli relink "$LINKFILE" --host gpu=10.9.9.9
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"does not cover '10.9.9.9'"* ]]
    [[ "$stderr" == *"gpu.example.org, 10.0.0.5"* ]]
    [ -f "$LINKFILE" ]
    ! grep -q add-endpoint "$CALLS"
}

@test "relink: no host answers is exit 4, names --host, the file is kept" {
    ep gpu-eng-m1 https://old/eng-m1/v1 m1 link-script
    link_file
    REACH="" cli relink "$LINKFILE"
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"--host gpu=<host>"* ]]
    [ -f "$LINKFILE" ]
    ! grep -q add-endpoint "$CALLS"
}

@test "relink --host for an engine VM that has no file is exit 2" {
    link_file
    cli relink "$LINKFILE" --host other=10.0.0.5
    [ "$status" -eq 2 ]
}

# --- --endpoint and --as ---------------------------------------------------------------------

@test "relink --endpoint repoints an endpoint added by hand, found by its model in the file" {
    ep hand-made https://old/x/v1 m2
    link_file
    cli relink "$LINKFILE" --endpoint hand-made=m2
    [ "$status" -eq 0 ]
    grep -q '^hand-made	https://gpu.example.org/eng-m2/v1	m2' "$EPS"
    ! grep -q -- '--created-by' "$CALLS"
}

@test "relink --endpoint with a model no file holds is exit 4" {
    ep hand-made https://old/x/v1 nope
    link_file
    cli relink "$LINKFILE" --endpoint hand-made=nope
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"no link file holds the model nope"* ]]
    [ -f "$LINKFILE" ]
}

@test "relink --endpoint: a model two engines of the file give is exit 2" {
    ep hand-made https://old/x/v1 m1
    link_file
    jq '.models += [{engine: "eng2", model: "m1", name: "eng2-m1", url: "u"}]' "$LINKFILE" >"$LINKFILE.t" && mv "$LINKFILE.t" "$LINKFILE" && chmod 600 "$LINKFILE"
    cli relink "$LINKFILE" --endpoint hand-made=m1
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"more than one engine"* ]]
}

@test "relink --endpoint --as renames while it repoints, and a second run changes nothing" {
    ep a-eng-m1 https://old/eng-m1/v1 m1 link-script
    link_file
    cli relink "$LINKFILE" --endpoint a-eng-m1=m1 --as gpu-eng-m1 --keep-link-files
    [ "$status" -eq 0 ]
    [ "$(endpoints)" = '["gpu-eng-m1"]' ]
    [ "$(grep -c ' add-endpoint ' "$CALLS")" -eq 1 ]
    grep -q ' add-endpoint gpu-eng-m1 .* --replaces a-eng-m1$' "$CALLS"
    [ "$(grep -c '^recreate$' "$CALLS")" -eq 1 ]
    ! grep -q ' remove-endpoint ' "$CALLS"
    grep -q '^gpu-eng-m1	https://gpu.example.org/eng-m1/v1	m1	link-script' "$EPS"
    : >"$CALLS"
    cli relink "$LINKFILE" --endpoint a-eng-m1=m1 --as gpu-eng-m1
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"endpoint gpu-eng-m1: unchanged"* ]]
    ! grep -q remove-endpoint "$CALLS"
    [ "$(endpoints)" = '["gpu-eng-m1"]' ]
}

@test "relink --as needs exactly one --endpoint" {
    link_file
    cli relink "$LINKFILE" --as x
    [ "$status" -eq 2 ]
    cli relink "$LINKFILE" --endpoint a=m1 --endpoint b=m2 --as x
    [ "$status" -eq 2 ]
}

# --- what is missing -------------------------------------------------------------------------

@test "relink never creates an endpoint: none of the links is here is exit 4, with the names of both sides" {
    ep other https://old/x/v1 m1
    link_file
    cli relink "$LINKFILE"
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"no link of the files has an endpoint on this VM"* ]]
    [[ "$stderr" == *"[other]"* ]]
    [[ "$stderr" == *"[gpu-eng-m1]"* ]]
    [[ "$stderr" == *"link script of the new generation"* ]]
    [ "$(endpoints)" = '["other"]' ]
    [ -f "$LINKFILE" ]
    ! grep -q add-endpoint "$CALLS"
}

@test "relink: a partial run updates what it can, reports the rest, exit 4, every file kept" {
    ep gpu-eng-m1 https://old/eng-m1/v1 m1 link-script
    link_file
    jq '.links += [{model: {engine: "eng", model: "m2"}, to: {vm: "web", component: "chat"}, endpoint: "gpu-eng-m2"}]' "$LINKFILE" >"$LINKFILE.t" && mv "$LINKFILE.t" "$LINKFILE" && chmod 600 "$LINKFILE"
    cli relink "$LINKFILE"
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"gpu-eng-m2 is not on this VM"* ]]
    [[ "$stderr" == *"link files kept"* ]]
    grep -q '^gpu-eng-m1	https://gpu.example.org' "$EPS"
    [ "$(endpoints)" = '["gpu-eng-m1"]' ]
    [ -f "$LINKFILE" ]
}

@test "relink: a model the file does not hold is exit 4 and the file is kept" {
    ep gpu-eng-m1 https://old/eng-m1/v1 m1 link-script
    link_file
    jq '.models |= map(select(.model != "m1"))' "$LINKFILE" >"$LINKFILE.t" && mv "$LINKFILE.t" "$LINKFILE" && chmod 600 "$LINKFILE"
    cli relink "$LINKFILE"
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"does not hold m1 of eng"* ]]
    [ -f "$LINKFILE" ]
}

@test "relink: an add-endpoint that fails is exit 1, the file kept" {
    ep gpu-eng-m1 https://old/eng-m1/v1 m1 link-script
    link_file
    FAKE_FAIL="chat-add-endpoint" cli relink "$LINKFILE"
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"add-endpoint failed for gpu-eng-m1"* ]]
    [ -f "$LINKFILE" ]
}

# --- the files ---------------------------------------------------------------------------------

@test "relink: a link file readable by others is exit 2 with the chmod, nothing changed" {
    ep gpu-eng-m1 https://old/eng-m1/v1 m1 link-script
    link_file 644
    cli relink "$LINKFILE"
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"chmod 600"* ]]
    ! grep -q add-endpoint "$CALLS"
}

@test "relink: no file, an unreadable file, not a link file, an unknown schema_version, an unknown option are exit 2" {
    cli relink
    [ "$status" -eq 2 ]
    cli relink "$BATS_TEST_TMPDIR/missing.json"
    [ "$status" -eq 2 ]
    printf '{"a": 1}\n' >"$BATS_TEST_TMPDIR/x.json"
    chmod 600 "$BATS_TEST_TMPDIR/x.json"
    cli relink "$BATS_TEST_TMPDIR/x.json"
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"not a link file"* ]]
    link_file
    jq '.schema_version = 9' "$LINKFILE" >"$LINKFILE.t" && mv "$LINKFILE.t" "$LINKFILE" && chmod 600 "$LINKFILE"
    cli relink "$LINKFILE"
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"unknown schema_version"* ]]
    link_file
    cli relink "$LINKFILE" --frobnicate
    [ "$status" -eq 2 ]
}

@test "relink: the files of several engine VMs are relinked in one run, and removed together" {
    ep gpu-eng-m1 https://old/eng-m1/v1 m1 link-script
    ep gpu2-eng-m1 https://old2/eng-m1/v1 m1 link-script
    link_file 600 gpu
    local first="$LINKFILE"
    link_file 600 gpu2
    cli relink "$first" "$LINKFILE"
    [ "$status" -eq 0 ]
    grep -q '^gpu-eng-m1	https://gpu.example.org' "$EPS"
    grep -q '^gpu2-eng-m1	https://gpu.example.org' "$EPS"
    [ ! -e "$first" ]
    [ ! -e "$LINKFILE" ]
}

@test "relink: two files of the same engine VM are exit 2" {
    link_file 600 gpu
    cp "$LINKFILE" "$BATS_TEST_TMPDIR/copy.json"
    cli relink "$LINKFILE" "$BATS_TEST_TMPDIR/copy.json"
    [ "$status" -eq 2 ]
}

# --- the chat interface ------------------------------------------------------------------------

@test "relink: no chat interface installed is exit 4" {
    rm -rf "$EASY_CS_AI_ROOT/var/lib/easy-cs-ai/components"
    link_file
    cli relink "$LINKFILE"
    [ "$status" -eq 4 ]
    [ -f "$LINKFILE" ]
}

@test "relink: several chat interfaces need --chat-interface" {
    make_fake chat2
    install_chat chat2
    # the first one installed is the default: with none, nothing is guessed
    local s="$EASY_CS_AI_ROOT/var/lib/easy-cs-ai/components/chat.json"
    jq '.default = false' "$s" >"$s.t" && mv "$s.t" "$s"
    ep gpu-eng-m1 https://old/eng-m1/v1 m1 link-script
    link_file
    cli relink "$LINKFILE"
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"--chat-interface"* ]]
    cli relink "$LINKFILE" --chat-interface chat
    [ "$status" -eq 0 ]
}

# --- dry run and json ---------------------------------------------------------------------------

@test "relink --dry-run prints the plan, connects to nothing, changes nothing and keeps the file" {
    ep gpu-eng-m1 https://old.example.org/eng-m1/v1 m1 link-script
    link_file
    REACH="" cli relink "$LINKFILE" --dry-run
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"plan: relink gpu-eng-m1: https://old.example.org/eng-m1/v1 -> https://gpu.example.org/eng-m1/v1"* ]]
    ! grep -q '^chat add-endpoint .* --created-by link-script$' "$CALLS"
    grep -q '^gpu-eng-m1	https://old.example.org' "$EPS"
    [[ "$output$stderr" != *secret-key-0123456789* ]]
    [ -f "$LINKFILE" ]
}

@test "relink --json: the steps add-endpoint with updated, then unchanged, and no key" {
    ep gpu-eng-m1 https://old/eng-m1/v1 m1 link-script
    link_file
    cli relink "$LINKFILE" --keep-link-files --json
    [ "$status" -eq 0 ]
    [ "$(jq -r '.command' <<<"$output")" = relink ]
    [ "$(jq -c '.steps' <<<"$output")" = '[{"step":"add-endpoint gpu-eng-m1","exit":0,"status":"updated"}]' ]
    [[ "$output" != *secret-key-0123456789* ]]
    cli relink "$LINKFILE" --json
    [ "$(jq -r '.steps[0].status' <<<"$output")" = unchanged ]
}

@test "relink is in the help tree" {
    cli --help
    [[ "$output" == *"relink <link-file>"* ]]
}

@test "relink --dry-run reports the key and the certificate as changed or same, and prints neither" {
    ep gpu-eng-m1 https://old.example.org/eng-m1/v1 m1 link-script secret-key-0123456789 OLDPEM
    link_file
    REACH="" cli relink "$LINKFILE" --dry-run
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"(key: same, certificate: changed)"* ]]
    : >"$EPS"
    ep gpu-eng-m1 https://old.example.org/eng-m1/v1 m1 link-script old-key NEWPEM
    REACH="" cli relink "$LINKFILE" --dry-run
    [[ "$stderr" == *"(key: changed, certificate: same)"* ]]
    grep -q '^gpu-eng-m1	https://old.example.org' "$EPS"
    [[ "$output$stderr" != *secret-key-0123456789* ]]
}

@test "relink --dry-run says 'not compared' when the chat interface cannot compare (not root)" {
    ep gpu-eng-m1 https://old.example.org/eng-m1/v1 m1 link-script
    link_file
    FAKE_FAIL="chat-add-endpoint" REACH="" cli relink "$LINKFILE" --dry-run
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"(key: not compared, certificate: not compared)"* ]]
}

# --- a link for another web VM ------------------------------------------------------------------

two_web_links() {
    link_file
    jq '.links += [{ model: { engine: "eng", model: "m2" }, to: { vm: "web2", component: "chat" }, endpoint: "gpu-eng-m2-w2" }]' "$LINKFILE" >"$LINKFILE.t"
    mv -f "$LINKFILE.t" "$LINKFILE"
    chmod 600 "$LINKFILE"
}

@test "relink: a link of the file for another web VM is skipped, not missing: exit 0, the file removed" {
    ep gpu-eng-m1 https://old.example.org/eng-m1/v1 m1 link-script
    two_web_links
    cli relink "$LINKFILE"
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"the link gpu-eng-m2-w2 is for the VM web2, not for this one: skipped"* ]]
    [[ "$stderr" != *"not on this VM"* ]]
    grep -q '^gpu-eng-m1	https://gpu.example.org/eng-m1/v1' "$EPS"
    [ ! -e "$LINKFILE" ]
}

@test "relink: a link for this web VM that is missing is still exit 4, one for another VM is only skipped" {
    ep gpu-eng-m1 https://old.example.org/eng-m1/v1 m1 link-script
    link_file
    jq '.links += [{ model: { engine: "eng", model: "m2" }, to: { vm: "web", component: "chat" }, endpoint: "gpu-eng-m2" },
                   { model: { engine: "eng", model: "m2" }, to: { vm: "web2", component: "chat" }, endpoint: "gpu-eng-m2-w2" }]' "$LINKFILE" >"$LINKFILE.t"
    mv -f "$LINKFILE.t" "$LINKFILE"
    chmod 600 "$LINKFILE"
    cli relink "$LINKFILE"
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"the endpoint gpu-eng-m2 is not on this VM"* ]]
    [[ "$stderr" == *"gpu-eng-m2-w2 is for the VM web2"* ]]
    [ -f "$LINKFILE" ]
}

@test "relink: a file whose links are all for another web VM is exit 4 and names the VMs it is for" {
    ep other https://old/x/v1 m1
    link_file
    cli relink "$LINKFILE"
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"for the VM(s) web"* ]]
    [ -f "$LINKFILE" ]
}
