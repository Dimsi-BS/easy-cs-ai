#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

# Any number of VMs, and the editor of the configuration (docs/spec-multi-vm.md): the question of
# another VM after each pass, roles, names, a pass per VM, the links question, the summary of the
# whole configuration, one script per VM, the next steps, the warnings and errors between the VMs.
#
# Fake scripts shipped (only describe answers): proxy prox with the actions and the options of the
# real nginx that matter here (tls, server-name), engine eng (option port), protected engine prot,
# chat-interface chat (requires the type proxy) with the options of add-endpoint.

SHA=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef

setup() {
    export EASY_CS_AI_CHARSET=ascii
    GEN="${BATS_TEST_DIRNAME}/../../vm_script/config.sh"
    SCRIPT="${BATS_TEST_DIRNAME}/../../vm_script/script.sh"
    OUTFILE=""
    CLI="${BATS_TEST_DIRNAME}/../../package/bin/easy-cs-ai"
    REAL="${BATS_TEST_DIRNAME}/../../install_scripts"
    export EASY_CS_AI_HOME="$BATS_TEST_TMPDIR/home"
    export EASY_CS_AI_ROOT="$BATS_TEST_TMPDIR/root"
    unset EASY_CS_AI_LOCK_HELD EASY_CS_AI_CLI_VERSION
    mkdir -p "$EASY_CS_AI_HOME"/{engine,proxy,chat-interface,provisioning}
    ln -s "$REAL/lib" "$EASY_CS_AI_HOME/lib"
    ln -s "$REAL/guide.txt" "$EASY_CS_AI_HOME/guide.txt"
    printf 'engine eng\nproxy prox\nchat-interface chat\n' >"$EASY_CS_AI_HOME/ranks.conf"
    make_fake proxy prox '[]' '[{"name":"tls","default":"self-signed","secret":false,"description":"certificate"},{"name":"server-name","default":"","secret":false,"description":"name"}]' \
        '{"actions":["install","status","show-key","list-upstreams","export-link"]}'
    make_fake engine eng '[]' '[{"name":"port","default":"11434","secret":false,"description":"Listening port"}]' '{}'
    make_fake engine prot '[]' '[]' '{"endpoint":{"protected":true}}'
    make_fake chat-interface chat '["proxy"]' '[]' '{"action_options":{"add-endpoint":[{"name":"model"},{"name":"api-key-file"},{"name":"ca-file"}]}}'
    cd "$BATS_TEST_TMPDIR"
    mkdir -p out
    GENN=0
    PKG=(--package-version 0.1.0 --package-sha256 "$SHA")
}

# make_fake <type> <name> <requires-json> <options-json> <extra-describe-json>
make_fake() {
    cat >"$EASY_CS_AI_HOME/$1/$2.sh" <<FAKE
#!/usr/bin/env bash
jq -n '{name: "$2", type: "$1", component_version: "9.9", requires: $3, platforms: ["debian","ubuntu"], options: $4} + $5'
FAKE
}

gen() {
    GENN=$((GENN + 1))
    export EASY_CS_AI_GENERATION_TIME="20261204-10$(printf '%02d%02d' $((GENN / 60)) $((GENN % 60)))"
    run --separate-stderr bash "$SCRIPT" "$@"
}
# gdir: the folder of the last generation written in out.
gdir() { ls -d out/easy-cs-ai-* | tail -1; }
# _join_lines <answers…>: one line per answer; unlike "$(printf …)", a trailing empty answer is
# kept (command substitution would strip it, dropping a default taken at the end of the session).
_join_lines() {
    local a
    REPLY_LINES=""
    for a in "$@"; do REPLY_LINES+="$a"$'\n'; done
}
# ask <answers…>: the generator with one answer per line on stdin. A session ends on the editor of the
# whole configuration, where `y` writes, then the file to write (default ./easy-cs-ai.json), and the
# confirmation of an overwrite when the file exists already.
ask() {
    _join_lines "$@"
    ANSWERS="$REPLY_LINES"
    if [[ -n "$OUTFILE" ]]; then
        ANSWERS+=$'y\n'"$OUTFILE"$'\n'
        [[ ! -e "$OUTFILE" ]] || ANSWERS+=$'y\n'
    else
        ANSWERS+=$'y\n'
    fi
    export ANSWERS
    run --separate-stderr bash -c 'bash "$0" new "${@:1}" <<<"$ANSWERS"' "$GEN" "${GEN_ARGS[@]}"
}

# ask_script <answers…>: the session writes a configuration (session.json), then `script` makes the
# scripts from it, with GEN_ARGS as its options. A session that writes nothing (cancelled) stops here.
ask_script() {
    local script_args=("${GEN_ARGS[@]}") session_err
    GEN_ARGS=()
    OUTFILE=session.json
    ask "$@"
    [ "$status" -eq 0 ] || return 0
    [ -e session.json ] || return 0
    session_err="$stderr"
    gen session.json "${script_args[@]}"
    stderr="$session_err$stderr"
    OUTFILE=""
}
# bundle <script>: the bundle of a script. embedded <script>: the slice of an install script.
bundle() { sed -n "/<<'EASY_CS_AI_BUNDLE'/,/^EASY_CS_AI_BUNDLE\$/p" "$1" | sed '1d;$d'; }
embedded() { bundle "$1" | jq .slice; }

# two_vm_file [<file> [<models-json>]]: an engine VM (proxy, engine, a model by default) and a web VM
# (proxy, chat-interface), the model shown in the chat interface: the file the session below writes.
two_vm_file() {
    local models='[ { "model": "m1", "name": "m1", "force": true } ]'
    (($# < 2)) || models="$2"
    cat >"$1" <<JSON
{
  "schema_version": 2,
  "vms": [
    { "name": "engine", "components": [
        { "component": "proxy/prox" },
        { "component": "engine/eng", "name": "eng", "models": $models } ] },
    { "name": "web", "components": [
        { "component": "proxy/prox" },
        { "component": "chat-interface/chat", "name": "chat" } ] }
  ],
  "links": [ { "model": { "vm_ref": "engine", "component_ref": "eng", "model_ref": "m1" },
               "chat_interface": { "vm_ref": "web", "component_ref": "chat" } } ]
}
JSON
}

# --- a two-VM session: role and name first, for every VM ------------------------------------------
#
# VM1: role engine, name (default "engine"), proxy and engine kept, their options kept (tls, server-name,
# port), a model, confirm. Another VM (y); VM2: role web, name (default "web"), proxy and chat-interface
# kept, the options of the proxy kept, confirm. No more VMs (n); where m1 is shown (default: web).
VM1_ANSWERS=(engine "" "" "" "" "" "" m1 y)
VM2_ANSWERS=(web "" "" "" "" "" y)
TWO_VM_SESSION=("${VM1_ANSWERS[@]}" y "${VM2_ANSWERS[@]}" n "")

# --- the question of another VM, and the three roles ---------------------------------------------

@test "the question of another VM is asked after the first pass, n (default) keeps one VM, named vm-1" {
    GEN_ARGS=(); OUTFILE=cfg.json
    # role custom, name vm-1, proxy and engine, no chat interface, options, a model
    ask "" "" y "" y "" n "" "" "" m1 y ""
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"Role of the new VM: engine, web or custom [custom]:"*"Name of the VM [vm-1]:"* ]]
    [[ "$stderr" == *"Add another VM? (y/n) [n]:"* ]]
    [ "$(jq -c '[.vms[] | .name]' cfg.json)" = '["vm-1"]' ]
    [ "$(jq -c '.vms[0].components | map(.component)' cfg.json)" = '["proxy/prox","engine/eng"]' ]
    [ "$(jq 'has("links")' cfg.json)" = "false" ]
}

@test "the question is not asked when nothing can be split" {
    rm "$EASY_CS_AI_HOME/chat-interface/chat.sh"
    GEN_ARGS=(); OUTFILE=cfg.json
    ask "" "" y "" y "" "" "" "" m1 y
    [ "$status" -eq 0 ]
    [[ "$stderr" != *"Add another VM?"* ]]
}

@test "y builds a second VM, role and name first again, and where the model is shown is asked at the end" {
    GEN_ARGS=(); OUTFILE=cfg.json
    ask "${TWO_VM_SESSION[@]}"
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"Name of the VM [engine]:"* && "$stderr" == *"Name of the VM [web]:"* ]]
    [[ "$stderr" == *"Which chat interface shows m1 (on engine)? (a VM with a chat interface, none) [web]:"* ]]
    [ "$(jq -c '[.vms[] | [.name, (.components | map(.component))]]' cfg.json)" = '[["engine",["proxy/prox","engine/eng"]],["web",["proxy/prox","chat-interface/chat"]]]' ]
    [ "$(jq -c '.vms[0].components[1].models' cfg.json)" = '[{"model":"m1","name":"m1","force":true}]' ]
    [ "$(jq -c '.links' cfg.json)" = '[{"model":{"vm_ref":"engine","component_ref":"eng","model_ref":"m1"},"chat_interface":{"vm_ref":"web","component_ref":"chat"}}]' ]
    [ "$(grep -c '^Summary' <<<"$stderr")" -eq 2 ]
    [[ "$stderr" == *"m1 on engine, shown in web"* ]]
    bash "$CLI" config validate cfg.json --target fresh --json | jq -e '.ok'
}

@test "three VMs: the question, the role and the name are asked again after each pass" {
    GEN_ARGS=(); OUTFILE=cfg.json
    ask "${VM1_ANSWERS[@]}" y \
        engine eng2 "" "" "" "" "" "" y \
        y \
        web "" "" "" "" "" y \
        n ""
    [ "$status" -eq 0 ]
    [ "$(jq -r '[.vms[].name] | join(",")' cfg.json)" = "engine,eng2,web" ]
    [ "$(jq -c '.links | length' cfg.json)" = 1 ]
}

@test "role engine or web must select the component that defines it: none is refused and asked again" {
    GEN_ARGS=(); OUTFILE=cfg.json
    ask "${VM1_ANSWERS[@]}" y \
        engine eng2 "" none "" "" "" "" "" y \
        y \
        web "" "" none "" "" "" y \
        n ""
    [ "$status" -eq 0 ]
    [ "$(grep -c 'is defined by its engine' <<<"$stderr")" -eq 1 ]
    [ "$(grep -c 'is defined by its chat-interface' <<<"$stderr")" -eq 1 ]
}

@test "role custom: every type one at a time, Add a <type>?, y by default, restarts if empty" {
    GEN_ARGS=(); OUTFILE=cfg.json
    # the second VM, custom: decline every type (nothing yet, the walk restarts), then decline proxy and
    # engine again but accept the chat interface (which pulls the proxy in as a dependency)
    ask "${VM1_ANSWERS[@]}" y \
        custom "" n n n  n n y "" y "" "" y \
        n ""
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"Add a proxy on vm-1? (y/n) [y]:"* ]]
    [[ "$stderr" == *"this VM has no component yet, choose again"* ]]
    [ "$(jq -r '.vms[] | select(.name == "vm-1") | [.components[].component] | sort | join(",")' cfg.json)" = "chat-interface/chat,proxy/prox" ]
}

@test "role custom: y then the choice of the component, rank 1 preselected" {
    GEN_ARGS=(); OUTFILE=cfg.json
    ask "${VM1_ANSWERS[@]}" y \
        custom "" y "" n y "" "" "" y \
        n ""
    [ "$status" -eq 0 ]
    [ "$(jq -r '.vms[] | select(.name == "vm-1") | [.components[].component] | sort | join(",")' cfg.json)" = "chat-interface/chat,proxy/prox" ]
}

@test "models in every pass that has an engine, each in the models of its engine; m offered only there" {
    GEN_ARGS=(); OUTFILE=cfg.json
    # VM2 (engine role, named eng2): proxy, engine, tls, server-name, port, a model, confirm
    ask "${VM1_ANSWERS[@]}" y \
        engine eng2 "" "" "" "" "" m2 y \
        y \
        web "" "" "" "" "" y \
        n "" ""
    [ "$status" -eq 0 ]
    [ "$(jq -c '[.vms[] | .name as $v | .components[] | select(.component == "engine/eng") | .models[] | [.model, $v]]' cfg.json)" = '[["m1","engine"],["m2","eng2"]]' ]
    [ "$(jq -c '.links | map(.model.model_ref)' cfg.json)" = '["m1","m2"]' ]
}

@test "m is offered at the summary of an engine-role pass and not at a web-role one" {
    GEN_ARGS=(); OUTFILE=cfg.json
    ask "${VM1_ANSWERS[@]}" y \
        engine eng2 "" "" "" "" "" "" m "" y \
        y \
        web "" "" "" "" "" m y \
        n "" ""
    [[ "$stderr" == *"redo a step: components (c), options (o), models (m)"* ]]
    [[ "$stderr" == *"redo a step: components (c), options (o)"* ]]
    [[ "$stderr" == *"'m' is not a valid answer"* ]]
}

@test "cancelling after a pass writes nothing" {
    GEN_ARGS=("${PKG[@]}" --output-in vm.sh)
    ask_script "${VM1_ANSWERS[@]}" y web "" "" "" "" n
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"cancelled, nothing written"* ]]
    [ -z "$(ls vm*.sh 2>/dev/null)" ]
}

@test "the engine role proposes a proxy even with no model: refusing goes back to the components" {
    GEN_ARGS=(); OUTFILE=cfg.json
    ask "${VM1_ANSWERS[@]}" y \
        engine eng2 none "" "" "" n "" "" "" "" "" "" y \
        n "" ""
    [[ "$stderr" == *"Other VMs reach eng through a proxy (it listens on the loopback only). Add prox? (y/n) [y]:"* ]]
    [[ "$stderr" == *"other VMs could not reach eng without a proxy, choose the components again"* ]]
}

@test "no proxy is proposed for a protected engine, not even on an engine-role pass" {
    GEN_ARGS=(); OUTFILE=cfg.json
    ask engine "" none prot "" y \
        n
    [[ "$stderr" != *"reaches prot through a proxy"* ]]
    [[ "$stderr" == *"engine prot"* ]]
}

@test "each pass is sized from its own components: a web-role pass has no model and no share of the engine's" {
    GEN_ARGS=(); OUTFILE=cfg.json
    ask engine "" "" "" "" "" "" "" y y \
        web "" "" "" "" "" y \
        n
    [ "$status" -eq 0 ]
    [ "$(grep -c 'no recommendation: this package ships no sizing component' <<<"$stderr")" -eq 2 ]
}

# --- where each model is shown -------------------------------------------------------------------------

@test "the question names the models one by one, refuses a VM with no chat interface, none writes no link" {
    GEN_ARGS=(); OUTFILE=cfg.json
    ask "${VM1_ANSWERS[@]}" y "${VM2_ANSWERS[@]}" n ghost engine none
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"a model is installed on an engine and shown in a chat interface"* ]]
    [[ "$stderr" == *"'ghost' is not a VM with a chat interface (web)"* ]]
    [[ "$stderr" == *"'engine' is not a VM with a chat interface (web)"* ]]
    [ "$(jq 'has("links")' cfg.json)" = "false" ]
    [[ "$stderr" == *"m1 on engine, shown nowhere"* ]]
}

@test "with one VM and one chat interface it is a yes or no, never linked without the answer" {
    GEN_ARGS=(); OUTFILE=cfg.json
    # role custom, name, proxy, engine, chat; options; a model; confirm; no other VM; the link
    ask "" "" y "" y "" y "" "" "" "" m1 y "" n
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"Show m1 (on vm-1) in chat? (y/n) [y]:"* ]]
    [ "$(jq 'has("links")' cfg.json)" = "false" ]
}

@test "a link written by the session designates by name: the engine, the instance and the chat interface get theirs" {
    GEN_ARGS=(); OUTFILE=cfg.json
    ask "" "" y "" y "" y "" "" "" "" m1 y "" ""
    [ "$status" -eq 0 ]
    [ "$(jq -c '.links' cfg.json)" = '[{"model":{"vm_ref":"vm-1","component_ref":"eng","model_ref":"m1"},"chat_interface":{"vm_ref":"vm-1","component_ref":"chat"}}]' ]
    [ "$(jq -r '.vms[0].components | map(.name) | join(",")' cfg.json)" = ",eng,chat" ]
}

@test "the default is the engine's own VM when it holds a chat interface" {
    GEN_ARGS=(); OUTFILE=cfg.json
    ask "${VM1_ANSWERS[@]}" y \
        custom own y "" y "" y "" "" "" "" m2 y \
        y \
        web "" "" "" "" "" y \
        n web ""
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"Which chat interface shows m2 (on own)? (a VM with a chat interface, none) [own]:"* ]]
    [[ "$stderr" == *"Which chat interface shows m1 (on engine)? (a VM with a chat interface, none) [none]:"* ]]
    [ "$(jq -c '.links | map([.model.vm_ref, .chat_interface.vm_ref])' cfg.json)" = '[["engine","web"],["own","own"]]' ]
}

# --- the scripts of a generation --------------------------------------------------------------------

@test "a session of two VMs writes a generation: the install script of each VM and the link script of the web VM" {
    GEN_ARGS=("${PKG[@]}" --output-in out)
    ask_script "${TWO_VM_SESSION[@]}"
    [ "$status" -eq 0 ]
    d=out/easy-cs-ai-20261204-100001
    [ -x $d/easy-cs-ai-1-install-engine.sh ] && [ -x $d/easy-cs-ai-1-install-web.sh ] && [ -x $d/easy-cs-ai-2-link-web.sh ]
    [ ! -e $d/easy-cs-ai-2-link-engine.sh ]
    [ "$(ls $d | wc -l)" -eq 3 ]
    [ "$(ls -A out | wc -l)" -eq 1 ]
    grep -q '^# VM: engine (1 of 2)$' $d/easy-cs-ai-1-install-engine.sh
    grep -q '^# VM: web (2 of 2)$' $d/easy-cs-ai-1-install-web.sh
    grep -q '^# Phase: 1 install$' $d/easy-cs-ai-1-install-engine.sh
    grep -q '^# Generation: easy-cs-ai-20261204-100001$' $d/easy-cs-ai-1-install-engine.sh
    grep -q '^# VM: web (2 of 2)$' $d/easy-cs-ai-2-link-web.sh
    grep -q '^# Phase: 2 link (run once phase 1 has finished on every VM it reads from)$' $d/easy-cs-ai-2-link-web.sh
    grep -q '^# Generation: easy-cs-ai-20261204-100001$' $d/easy-cs-ai-2-link-web.sh
    [ "$(embedded $d/easy-cs-ai-1-install-engine.sh | jq -c '[.vms[0].components[].component]')" = '["proxy/prox","engine/eng"]' ]
    [ "$(embedded $d/easy-cs-ai-1-install-web.sh | jq -c '[.vms[0].components[].component]')" = '["proxy/prox","chat-interface/chat"]' ]
    [ "$(embedded $d/easy-cs-ai-1-install-engine.sh | jq -c '.vms | length')" = 1 ]
    [ "$(embedded $d/easy-cs-ai-1-install-engine.sh | jq -c '.vms[0].components[1].models | map(.model)')" = '["m1"]' ]
    [ "$(embedded $d/easy-cs-ai-1-install-web.sh | jq '[.vms[0].components[] | has("models")] | any')" = "false" ]
    # the link of two machines is in no slice: it is in the bundle, apart from the slice
    [ "$(embedded $d/easy-cs-ai-1-install-engine.sh | jq 'has("links")')" = "false" ]
    [ "$(embedded $d/easy-cs-ai-1-install-web.sh | jq 'has("links")')" = "false" ]
    [ "$(bundle $d/easy-cs-ai-1-install-engine.sh | jq -c '[.schema_version, .phase, .generation, .vm, .links]')" = '[1,"install","easy-cs-ai-20261204-100001","engine",[{"model":{"engine":"eng","model":"m1"},"to":{"vm":"web","component":"chat"},"endpoint":"web-eng-m1"}]]' ]
    [ "$(bundle $d/easy-cs-ai-1-install-web.sh | jq -c '.links')" = '[]' ]
    [ "$(bundle $d/easy-cs-ai-2-link-web.sh | jq -c '[.phase, .vm, .links]')" = '["link","web",[{"from":{"vm":"engine"},"model":{"engine":"eng","model":"m1"},"chat_interface":{"component":"chat","implementation":"chat"},"endpoint":"web-eng-m1"}]]' ]
    for f in $d/*.sh; do bash -n "$f"; done
    # each script ends on one call of run-phase, the link script handing over its link files
    grep -q '^easy-cs-ai run-phase install "$bundle" || rc=$?$' $d/easy-cs-ai-1-install-engine.sh
    grep -q '^easy-cs-ai run-phase link "$bundle" "$@" || rc=$?$' $d/easy-cs-ai-2-link-web.sh
    [[ "$stderr" == *"Three scripts written in the folder $d:"*"phase 1 install"*"VM engine"*"easy-cs-ai-1-install-engine.sh"*"phase 2 link"*"VM web"*"easy-cs-ai-2-link-web.sh"* ]]
}

@test "the report of the scripts aligns its columns, and colours the VMs and the commands when colour is on" {
    export EASY_CS_AI_COLOR=always
    GEN_ARGS=("${PKG[@]}" --output-in out)
    ask_script "${TWO_VM_SESSION[@]}"
    [ "$status" -eq 0 ]
    esc=$'\033'
    [[ "$stderr" == *"${esc}[36mVM engine"* ]]
    [[ "$stderr" == *"${esc}[36mVM web   "* ]]
    [[ "$stderr" == *"${esc}[2m1."* ]]
    plain="$(sed "s/${esc}\[[0-9;]*m//g" <<<"$stderr")"
    [[ "$plain" == *"phase 1 install  VM engine  "*"easy-cs-ai-1-install-engine.sh"* ]]
    [[ "$plain" == *"  1. "* ]]
}

@test "without --output-in the generation is a folder of ./" {
    GEN_ARGS=("${PKG[@]}")
    ask_script "${TWO_VM_SESSION[@]}"
    [ "$status" -eq 0 ]
    [ -x easy-cs-ai-20261204-100001/easy-cs-ai-1-install-engine.sh ]
    [ -x easy-cs-ai-20261204-100001/easy-cs-ai-2-link-web.sh ]
}

@test "--dry-run writes nothing and prints every script, --output-in must be an existing folder" {
    GEN_ARGS=("${PKG[@]}" --output-in out --dry-run)
    ask_script "${TWO_VM_SESSION[@]}"
    [ "$status" -eq 0 ]
    [ -z "$(ls out)" ]
    two_vm_file f.json
    gen f.json "${PKG[@]}" --output-in out --dry-run
    [[ "$stderr" == *"would write out/easy-cs-ai-"*"/easy-cs-ai-1-install-engine.sh"*"would write out/easy-cs-ai-"*"/easy-cs-ai-1-install-web.sh"*"would write out/easy-cs-ai-"*"/easy-cs-ai-2-link-web.sh"* ]]
    [ -z "$(ls out)" ]
    gen f.json "${PKG[@]}" --output-in nodir
    [ "$status" -eq 2 ]
    [ ! -e nodir ]
}

@test "a folder that exists already (two runs in the same second) is exit 1, and nothing is written" {
    two_vm_file f.json
    export EASY_CS_AI_GENERATION_TIME=20261204-111111
    run --separate-stderr bash "$SCRIPT" f.json "${PKG[@]}" --output-in out
    [ "$status" -eq 0 ]
    before="$(ls -R out | md5sum)"
    run --separate-stderr bash "$SCRIPT" f.json "${PKG[@]}" --output-in out
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"exists already"* ]]
    [ "$(ls -R out | md5sum)" = "$before" ]
}

@test "an earlier generation is never touched, and no temporary folder is left behind" {
    two_vm_file f.json
    gen f.json "${PKG[@]}" --output-in out
    first="$(gdir)"
    sum="$(cat $first/*.sh | md5sum)"
    gen f.json "${PKG[@]}" --output-in out
    [ "$(ls -d out/easy-cs-ai-* | wc -l)" -eq 2 ]
    [ "$(cat $first/*.sh | md5sum)" = "$sum" ]
    [ -z "$(ls -A out | grep '^\.')" ]
}

@test "--output-as is the folder of the generation itself, its name is the identifier" {
    two_vm_file f.json
    gen f.json "${PKG[@]}" --output-as out/prod-1
    [ "$status" -eq 0 ]
    [ -x out/prod-1/easy-cs-ai-1-install-engine.sh ]
    [ -x out/prod-1/easy-cs-ai-2-link-web.sh ]
    [ "$(ls out)" = "prod-1" ]
    [ -z "$(ls -A out | grep '^\.')" ]
    grep -q 'Generation: prod-1' out/prod-1/easy-cs-ai-1-install-web.sh
    grep -q '"generation": "prod-1"' out/prod-1/easy-cs-ai-1-install-web.sh
    gen f.json --json "${PKG[@]}" --output-as out/prod-2
    [ "$(jq -c '[.generation, .directory]' <<<"$output")" = '["prod-2","out/prod-2"]' ]
}

@test "--output-as refuses an existing folder (exit 1) and a missing parent (exit 2), writing nothing" {
    two_vm_file f.json
    mkdir -p out/taken
    gen f.json "${PKG[@]}" --output-as out/taken
    [ "$status" -eq 1 ]
    [ -z "$(ls -A out/taken)" ]
    gen f.json "${PKG[@]}" --output-as nodir/gen
    [ "$status" -eq 2 ]
    [ ! -e nodir ]
    gen f.json "${PKG[@]}" --output-as ..
    [ "$status" -eq 2 ]
}

@test "--output-as in the current folder, with --dry-run writing nothing" {
    two_vm_file f.json
    gen f.json "${PKG[@]}" --output-as here --dry-run
    [ "$status" -eq 0 ]
    [ ! -e here ]
    [[ "$stderr" == *"would write here/easy-cs-ai-1-install-engine.sh"* ]]
}

@test "--output-in and --output-as are exclusive (exit 2), and --output is gone" {
    two_vm_file f.json
    gen f.json "${PKG[@]}" --output-in out --output-as out/x
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"exclusive"* ]]
    gen f.json "${PKG[@]}" --output-as out/x --output-in out
    [ "$status" -eq 2 ]
    [ -z "$(ls out)" ]
    gen f.json "${PKG[@]}" --output out
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"unknown argument: --output"* ]]
    gen f.json "${PKG[@]}" --output-as
    [ "$status" -eq 2 ]
}

@test "the session of several VMs writes one file, the VMs with their components and the links" {
    GEN_ARGS=(); OUTFILE=only.json
    ask "${TWO_VM_SESSION[@]}"
    [ -s only.json ]
    [ "$(jq -r '[.vms[].name] | join(",")' only.json)" = "engine,web" ]
    [ "$(jq -c '.links | length' only.json)" = 1 ]
}

# --- a file of VMs ---------------------------------------------------------------------------------

@test "script on a file gives the scripts of the session and the same configuration" {
    two_vm_file f.json
    mkdir fo so
    gen f.json "${PKG[@]}" --output-in fo
    [ "$status" -eq 0 ]
    file_err="$stderr"
    GEN_ARGS=("${PKG[@]}" --output-in so)
    ask_script "${TWO_VM_SESSION[@]}"
    [ "$status" -eq 0 ]
    f="$(ls -d fo/easy-cs-ai-*)"
    t="$(ls -d so/easy-cs-ai-*)"
    for n in easy-cs-ai-1-install-engine.sh easy-cs-ai-1-install-web.sh; do
        diff <(embedded $f/$n | jq -S .) <(embedded $t/$n | jq -S .)
    done
    # the same scripts but for the date and the identifier of the generation
    norm() { grep -v '^# easy-cs-ai VM\|^# Generation' "$1" | sed 's/easy-cs-ai-20[0-9-]*"/GEN"/'; }
    for n in easy-cs-ai-1-install-engine.sh easy-cs-ai-1-install-web.sh easy-cs-ai-2-link-web.sh; do
        diff <(norm $f/$n) <(norm $t/$n)
    done
    [[ "$file_err" != *"Confirm ("* ]]
    [[ "$file_err" == *"VM engine"*"VM web"* ]]
}

@test "script --json: script is null, scripts has an entry per script with its phase, the generation and its folder" {
    two_vm_file f.json
    gen f.json --json "${PKG[@]}" --output-in out
    [ "$status" -eq 0 ]
    [ "$(jq -c '[.ok, .script, .generation, .directory]' <<<"$output")" = '[true,null,"easy-cs-ai-20261204-100001","out/easy-cs-ai-20261204-100001"]' ]
    [ "$(jq -c '.scripts | map([.phase, .kind, .vm, .path, .written])' <<<"$output")" = '[[1,"install","engine","out/easy-cs-ai-20261204-100001/easy-cs-ai-1-install-engine.sh",true],[1,"install","web","out/easy-cs-ai-20261204-100001/easy-cs-ai-1-install-web.sh",true],[2,"link","web","out/easy-cs-ai-20261204-100001/easy-cs-ai-2-link-web.sh",true]]' ]
    [ "$(jq '.next_steps | length' <<<"$output")" -eq 4 ]
    [ "$(jq -r '.plan.vms | map(.name) | join(",")' <<<"$output")" = "engine,web" ]
    [ "$(jq -c '.plan.links | map([.model.vm_ref, .chat_interface.vm_ref])' <<<"$output")" = '[["engine","web"]]' ]
    jq 'del(.vms[0].name)' f.json >bad.json
    gen bad.json --json "${PKG[@]}" --output-in out
    [ "$status" -eq 2 ]
    [ "$(jq -c '[.ok, .script, .scripts, .next_steps]' <<<"$output")" = '[false,null,[],[]]' ]
    [ "$(ls out | wc -l)" -eq 1 ]
}

@test "a model on an engine VM with no proxy is refused before any script is written" {
    two_vm_file f.json
    jq 'del(.vms[0].components[0])' f.json >np.json
    gen np.json "${PKG[@]}" --output-in out
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"needs a proxy"* ]]
    [ -z "$(ls -A out)" ]
}

@test "a lone VM with no name gives easy-cs-ai-1-install.sh, with no VM line, no link script and a first step alone" {
    printf '%s' '{"schema_version":2,"vms":[{"components":[{"component":"proxy/prox"},{"component":"engine/eng"}]}]}' >one.json
    gen one.json --json "${PKG[@]}" --output-in out
    [ "$status" -eq 0 ]
    [ "$(jq -c '[.script, (.scripts | map([.phase, .kind, .vm, (.path | split("/")[-1])])), .next_steps]' <<<"$output")" = '[null,[[1,"install",null,"easy-cs-ai-1-install.sh"]],[{"id":"run-install","vm_ref":null,"script":{"phase":1,"kind":"install"},"link":null,"text":"Run each script as root on its VM."}]]' ]
    d="$(gdir)"
    [ -z "$(grep '^# VM:' $d/easy-cs-ai-1-install.sh)" ]
    [ "$(bundle $d/easy-cs-ai-1-install.sh | jq -c '[.vm, .links]')" = '[null,[]]' ]
    [ "$(ls $d)" = "easy-cs-ai-1-install.sh" ]
}

@test "a file that names one VM: its install script carries the name, the phase number is in the name" {
    printf '%s' '{"schema_version":2,"vms":[{"name":"a","components":[{"component":"proxy/prox"},{"component":"engine/eng"}]}]}' >one.json
    gen one.json --json "${PKG[@]}" --output-in out
    [ "$status" -eq 0 ]
    [ "$(jq -c '[.script, (.scripts | map(.vm)), (.scripts | map(.path | split("/")[-1]))]' <<<"$output")" = '[null,["a"],["easy-cs-ai-1-install-a.sh"]]' ]
    grep -q '^# VM: a (1 of 1)$' "$(gdir)/easy-cs-ai-1-install-a.sh"
    # a file of one VM needs no --vm
    run --separate-stderr bash "$CLI" apply one.json --dry-run
    [ "$status" -eq 0 ]
}

@test "VMs that work apart have no link script, and a link inside one VM needs none either" {
    printf '%s' '{"schema_version":2,"vms":[{"name":"a","components":[{"component":"proxy/prox"},{"component":"engine/eng"}]},{"name":"b","components":[{"component":"proxy/prox"},{"component":"engine/eng"}]}]}' >apart.json
    gen apart.json "${PKG[@]}" --output-in out
    [ "$status" -eq 0 ]
    [ "$(ls "$(gdir)")" = "$(printf 'easy-cs-ai-1-install-a.sh\neasy-cs-ai-1-install-b.sh')" ]
    two_vm_file own.json
    jq '.links[0].chat_interface.vm_ref = "engine" | .links[0].chat_interface.component_ref = "chat" | .vms[0].components += [{"component":"chat-interface/chat","name":"chat"}]' own.json >own2.json
    gen own2.json "${PKG[@]}" --output-in out
    [ "$status" -eq 0 ]
    [ ! -e "$(gdir)/easy-cs-ai-2-link-web.sh" ] && [ ! -e "$(gdir)/easy-cs-ai-2-link-engine.sh" ]
    [ "$(bundle "$(gdir)/easy-cs-ai-1-install-engine.sh" | jq -c '.links')" = '[]' ]
}

# --- the next steps ----------------------------------------------------------------------------

@test "two VMs, an engine behind a proxy with a model: the four steps of the administrator" {
    two_vm_file f.json '[{"model":"m1","name":"m1","force":true},{"model":"m2","name":"m2","force":true}]'
    jq '.links += [{"model":{"vm_ref":"engine","component_ref":"eng","model_ref":"m2"},"chat_interface":{"vm_ref":"web","component_ref":"chat"}}]' f.json >g.json
    gen g.json "${PKG[@]}" --output-in out
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"What is left to do once the VMs are up:"* ]]
    [[ "$stderr" == *"1. Run each script as root on its VM, the engine VMs first."* ]]
    [[ "$stderr" == *"sudo out/easy-cs-ai-20261204-"*"/easy-cs-ai-1-install-engine.sh   (VM engine)"* ]]
    [[ "$stderr" == *"2. Let the VM web reach the VM engine on the HTTPS port of its proxy"* ]]
    [[ "$stderr" == *"3. Copy the link file of the VM engine to the VM web:"*"/var/lib/easy-cs-ai/link-engine.json"* ]]
    [[ "$stderr" == *"4. On the VM web, run its link script as root"* ]]
    [[ "$stderr" == *"/easy-cs-ai-2-link-web.sh <link-file>...   (VM web)"* ]]
    [[ "$stderr" != *"show-key"* && "$stderr" != *"add-endpoint"* ]]
    [[ "$stderr" == *"Until step 4 is done, the model list of the chat interface stays empty."* ]]
    gen g.json --json "${PKG[@]}" --output-in out
    [ "$(jq '.next_steps | length' <<<"$output")" -eq 4 ]
    [ "$(jq -c '.next_steps | map(.id)' <<<"$output")" = '["run-install","allow-network","copy-link-file","run-link"]' ]
    [ "$(jq -r '.next_steps[0].text' <<<"$output")" = "Run each script as root on its VM, the engine VMs first." ]
    [[ "$(jq -r '.next_steps | map(.text) | join(" ")' <<<"$output")" != *"s-engine.sh"* ]]
}

@test "a script that fails before run-phase says what to do, under its own name, link files included for phase 2" {
    [ "$(id -u)" -ne 0 ] || skip "the failure under test is the one of a user who is not root"
    two_vm_file f.json
    gen f.json "${PKG[@]}" --output-in out
    [ "$status" -eq 0 ]
    run --separate-stderr bash "$(gdir)/easy-cs-ai-1-install-engine.sh"
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"easy-cs-ai-1-install-engine.sh failed (exit 4)."* ]]
    [[ "$stderr" == *"journalctl -t easy-cs-ai"* && "$stderr" == *"sudo ./easy-cs-ai-1-install-engine.sh"* && "$stderr" == *"idempotent"* ]]
    run --separate-stderr bash "$(gdir)/easy-cs-ai-2-link-web.sh"
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"sudo ./easy-cs-ai-2-link-web.sh <link-file>..."* ]]
}

@test "the steps are the validation's: config validate gives the same ones, with no script written" {
    two_vm_file f.json
    run --separate-stderr bash "$CLI" config validate f.json --target fresh --json
    [ "$status" -eq 0 ]
    doc="$output"
    gen f.json --json "${PKG[@]}" --output-in out
    [ "$(jq -c '.next_steps' <<<"$output")" = "$(jq -c '.next_steps' <<<"$doc")" ]
    run --separate-stderr bash "$CLI" config validate f.json --target fresh
    [[ "$stderr" == *"What is left to do once the VMs are up:"* ]]
}

@test "step 1 alone when a condition of the steps 2 to 4 is broken, one case per condition" {
    two_vm_file f.json
    one='[{"id":"run-install","vm_ref":null,"script":{"phase":1,"kind":"install"},"link":null,"text":"Run each script as root on its VM."}]'
    jq 'del(.links)' f.json >c1.json
    run --separate-stderr bash "$CLI" config validate c1.json --target fresh --json
    [ "$(jq -c '.next_steps' <<<"$output")" = "$one" ]
    # a link to a model of a protected engine to another VM is an error: no step at all
    jq '.vms[0].components[1].component = "engine/prot"' f.json >c3.json
    run --separate-stderr bash "$CLI" config validate c3.json --target fresh --json
    [ "$status" -eq 2 ]
    [ "$(jq -c '.next_steps' <<<"$output")" = "[]" ]
    make_fake proxy prox '[]' '[{"name":"tls","default":"self-signed","secret":false,"description":"certificate"}]' '{"actions":["install","status"]}'
    run --separate-stderr bash "$CLI" config validate f.json --target fresh --json
    [ "$(jq -c '.next_steps' <<<"$output")" = "$one" ]
    make_fake proxy prox '[]' '[{"name":"tls","default":"self-signed","secret":false,"description":"certificate"}]' '{"actions":["install","status","show-key","list-upstreams","export-link"]}'
    run --separate-stderr bash "$CLI" config validate f.json --target fresh --vm engine --json
    [ "$(jq -c '.next_steps' <<<"$output")" = "$one" ]
}

# --- the warnings and errors between the VMs ------------------------------------------------------

@test "engine_address_unknown: a self-signed proxy with no server name, a model shown on another VM" {
    two_vm_file f.json
    run --separate-stderr bash "$CLI" config validate f.json --target fresh --json
    [ "$(jq -c '[.warnings[] | select(.code == "engine_address_unknown") | .vm_ref]' <<<"$output")" = '["engine"]' ]
    [ "$status" -eq 0 ]
    # the warning points to the address the administrator gives the link script when no DNS knows the engine VM
    [[ "$(jq -r '[.warnings[] | select(.code == "engine_address_unknown")][0].message' <<<"$output")" == *"--host <engine-vm>=<address>"* ]]
    jq '(.vms[0].components[0].options) = {"server-name": "llm.example.org"}' f.json >w1.json
    jq '(.vms[0].components[0].options) = {"tls": "letsencrypt"}' f.json >w2.json
    for f in w1 w2; do
        run --separate-stderr bash "$CLI" config validate $f.json --target fresh --json
        [ "$(jq -c '[.warnings[] | select(.code == "engine_address_unknown")] | length' <<<"$output")" = 0 ]
    done
    run --separate-stderr bash "$CLI" config validate f.json --target fresh --vm engine --json
    [ "$(jq -c '[.warnings[] | select(.code == "engine_address_unknown")] | length' <<<"$output")" = 0 ]
}

@test "models_not_checked is judged per VM and shown once, in the summary of the VM that holds the model" {
    two_vm_file f.json
    gen f.json "${PKG[@]}" --output-in out
    [ "$(grep -c 'models not checked for fit on the VM' <<<"$stderr")" -eq 1 ]
    run --separate-stderr bash "$CLI" config validate f.json --target fresh --json
    [ "$(jq -c '[.warnings[] | select(.code == "models_not_checked") | .vm_ref]' <<<"$output")" = '["engine"]' ]
}

@test "the guide tells the agent to hand the next steps to the user, never to read a link file, and names no command of a link" {
    run bash "$CLI" guide
    [ "$status" -eq 0 ]
    for w in "ONE NEW FOLDER" "next_steps" "link script" "never read or copy a link file" "export-link" "copy-link-file" "run-link" "journalctl -t easy-cs-ai" "run it again"; do
        [[ "$output" == *"$w"* ]] || { echo "the guide does not name: $w"; false; }
    done
    [[ "$output" != *"add-endpoint"* && "$output" != *"list-upstreams"* ]]
}

# --- with the shipped scripts ---------------------------------------------------------------

@test "with the shipped scripts the next steps are the four, and name only actions and options that exist" {
    export EASY_CS_AI_HOME="$REAL"
    cat >real.json <<'JSON'
{
  "schema_version": 2,
  "vms": [
    { "name": "engine", "components": [
        { "component": "proxy/nginx" },
        { "component": "engine/ollama", "name": "ollama", "models": [ { "model": "llama3.2:3b", "name": "llama3.2:3b", "force": true } ] } ] },
    { "name": "web", "components": [
        { "component": "proxy/nginx" },
        { "component": "chat-interface/libre-chat", "name": "libre-chat" } ] }
  ],
  "links": [ { "model": { "vm_ref": "engine", "component_ref": "ollama", "model_ref": "llama3.2:3b" },
               "chat_interface": { "vm_ref": "web", "component_ref": "libre-chat" } } ]
}
JSON
    run --separate-stderr bash "$CLI" config validate real.json --target fresh --json
    [ "$status" -eq 0 ]
    [ "$(jq '.next_steps | length' <<<"$output")" -eq 4 ]
    nginx="$(bash "$REAL/proxy/nginx.sh" describe)"
    libre_chat="$(bash "$REAL/chat-interface/libre-chat.sh" describe)"
    for a in export-link install; do
        jq -e --arg a "$a" '.actions | index($a)' <<<"$nginx" >/dev/null
    done
    jq -e '.options | map(.name) | index("server-name")' <<<"$nginx" >/dev/null
    for o in model api-key-file ca-file; do
        jq -e --arg o "$o" '.action_options["add-endpoint"] | map(.name) | index($o)' <<<"$libre_chat" >/dev/null
    done
    jq -e '.actions | index("add-endpoint")' <<<"$libre_chat" >/dev/null
    [ "$(jq -c '[.warnings[] | select(.code == "engine_address_unknown") | .vm_ref]' <<<"$(bash "$CLI" config validate real.json --target fresh --json)")" = '["engine"]' ]
}

# --- the sizing of each pass, with a llmfit that is there --------------------------------------

make_llmfit() {
    cat >"$EASY_CS_AI_HOME/provisioning/llmfit.sh" <<'FAKE'
#!/usr/bin/env bash
# the call is logged and shown without the file of --json-file, which is a temporary name
args=() skip=0
for x in "$@"; do
    if ((skip)); then skip=0; continue; fi
    if [[ "$x" == --json-file ]]; then skip=1; continue; fi
    args+=("$x")
done
set -- "${args[@]}"
echo "$*" >>"$CALLS"
case "$1" in
describe) jq -n '{name: "llmfit", type: "provisioning", component_version: "9.9", requires: [], platforms: ["debian","ubuntu"], options: []}' ;;
status) echo '{"installed":true,"running":true,"healthy":true}' ;;
suggest) printf '   1) m1:1b   Good, needs 1 GB\n' ;;
plan) printf '\nFAKE PLAN of %s\n' "$*" ;;
esac
FAKE
    chmod +x "$EASY_CS_AI_HOME/provisioning/llmfit.sh"
    printf 'provisioning llmfit\nengine eng\nproxy prox\nchat-interface chat\n' >"$EASY_CS_AI_HOME/ranks.conf"
    export CALLS="$BATS_TEST_TMPDIR/llmfit-calls"
    : >"$CALLS"
}

@test "each pass is sized from its own components, and the cores given for the engine VM stay with it" {
    make_llmfit
    GEN_ARGS=(); OUTFILE=cfg.json
    # VM1 (engine role, "engine"): llmfit, proxy, engine, hardware first, no spec, no model.
    # VM2 (engine role, "engine-2"): same, but 16 GB RAM, no GPU and 4 cores. VM3 (web role).
    ask engine "" "" "" "" "" "" "" h "" "" "" "" y \
        y \
        engine "" "" "" "" "" "" "" h 16 "" 4 none y \
        y \
        web "" "" "" "" "" y \
        n
    [ "$status" -eq 0 ]
    grep -qx 'plan --component provisioning/llmfit --component proxy/prox --component engine/eng' "$CALLS"
    grep -qx 'plan --component provisioning/llmfit --component proxy/prox --component engine/eng --target-cpu-cores 4' "$CALLS"
    grep -qx 'plan --component proxy/prox --component chat-interface/chat' "$CALLS"
    [ "$(grep -c '^plan' "$CALLS")" -eq 3 ]
    [[ "$stderr" == *"FAKE PLAN of plan --component provisioning/llmfit"* && "$stderr" == *"FAKE PLAN of plan --component proxy/prox --component chat-interface/chat"* ]]
}

@test "in the m order the engine role asks for its models as <model>@<engine>, with its own components and no chat interface" {
    make_llmfit
    GEN_ARGS=(); OUTFILE=cfg.json
    ask engine "" "" "" "" "" "" "" m "m1, m2" y \
        y \
        web "" "" "" "" "" y \
        n "" ""
    [ "$status" -eq 0 ]
    grep -qx 'plan m1@eng m2@eng --component provisioning/llmfit --component proxy/prox --component engine/eng' "$CALLS"
    [ "$(jq -c '[.vms[0].components[] | .models[]? | .model]' cfg.json)" = '["m1","m2"]' ]
}

# --- the update: the install script against the installed package, and script --upgrade ---------------------
# (docs/spec-update.md#the-trap-to-close-an-old-script-must-not-downgrade)

# run_install <installed|none|raw:<text>> <pinned> [<sha>]: generate the install script of a lone VM pinning
# <pinned>, then run it as if root (its root check removed), with a fake easy-cs-ai that answers
# --version with <installed> (and a commit, as a release does), a fake curl serving a payload, a fake apt-get.
# Everything the fakes are asked is in $CALLS.
run_install() {
    local installed="$1" pinned="$2" sha payload bin d
    export CALLS="$BATS_TEST_TMPDIR/calls"
    : >"$CALLS"
    bin="$BATS_TEST_TMPDIR/bin"
    rm -rf "$bin"
    mkdir -p "$bin"
    payload="$BATS_TEST_TMPDIR/payload"
    printf 'the package' >"$payload"
    sha="${3:-$(sha256sum "$payload" | cut -d' ' -f1)}"
    printf '%s' '{"schema_version":2,"vms":[{"components":[{"component":"proxy/prox"},{"component":"engine/eng"}]}]}' >one.json
    gen one.json "--package-version" "$pinned" --package-sha256 "$sha" --output-in out
    [ "$status" -eq 0 ]
    d="$(gdir)"
    sed '/^\[\[ "${EUID/d' "$d/easy-cs-ai-1-install.sh" >"$BATS_TEST_TMPDIR/install.sh"
    cat >"$bin/curl" <<CURL
#!/usr/bin/env bash
echo "curl \$*" >>"$CALLS"
while [[ \$# -gt 0 ]]; do if [[ "\$1" == -o ]]; then cp "$payload" "\$2"; fi; shift; done
CURL
    printf '#!/usr/bin/env bash\necho "apt-get $*" >>"%s"\n' "$CALLS" >"$bin/apt-get"
    # the CLI of the package: in the PATH from the start, or put there by apt-get when there was none
    [[ "$installed" != none ]] || installed="$pinned"
    cat >"$BATS_TEST_TMPDIR/cli" <<CLI
#!/usr/bin/env bash
if [[ "\$1" == --version ]]; then
    case "$installed" in raw:*) printf '%s\n' "${installed#raw:}" ;; *) echo "$installed (abc1234)" ;; esac
    exit 0
fi
echo "easy-cs-ai \$*" >>"$CALLS"
CLI
    chmod +x "$BATS_TEST_TMPDIR/cli"
    if [[ "$1" != none ]]; then
        cp "$BATS_TEST_TMPDIR/cli" "$bin/easy-cs-ai"
    else
        printf 'cp "%s" "%s/easy-cs-ai"\n' "$BATS_TEST_TMPDIR/cli" "$bin" >>"$bin/apt-get"
    fi
    chmod +x "$bin"/*
    run --separate-stderr env PATH="$bin:$PATH" bash "$BATS_TEST_TMPDIR/install.sh"
}

installed_pkg() { grep -q '^apt-get install' "$CALLS"; }
phase_ran() { grep -q '^easy-cs-ai run-phase install' "$CALLS"; }

@test "install script: no package installed: it downloads, verifies the checksum, installs and runs the phase" {
    run_install none 0.1.0-rc4
    [ "$status" -eq 0 ]
    grep -q '^curl ' "$CALLS" && installed_pkg && phase_ran
}

@test "install script: apt waits for the dpkg lock that unattended-upgrades holds on a fresh image" {
    run_install none 0.1.0-rc4
    [ "$status" -eq 0 ]
    grep -q '^apt-get update .*DPkg::Lock::Timeout=' "$CALLS"
    grep -q '^apt-get install .*DPkg::Lock::Timeout=' "$CALLS"
}

@test "install script: the same version (a release prints its commit too) is already installed, nothing downloaded" {
    run_install 0.1.0-rc4 0.1.0-rc4
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"easy-cs-ai 0.1.0-rc4 is already installed"* ]]
    run ! grep -q '^curl ' "$CALLS"
    phase_ran
}

@test "install script: an older package is replaced by the pinned one, then the phase runs" {
    run_install 0.1.0-rc3 0.1.0-rc4
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"0.1.0-rc3 is installed, installing 0.1.0-rc4"* ]]
    installed_pkg && phase_ran
}

@test "install script: a newer package stops it, exit 1, nothing downloaded or installed or run, the message names both" {
    run_install 0.1.0-rc4 0.1.0-rc3
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"[ERROR] easy-cs-ai 0.1.0-rc4 is installed, newer than the 0.1.0-rc3 this script pins"* ]]
    [[ "$stderr" == *"--package-version 0.1.0-rc4"* && "$stderr" == *"by hand"* ]]
    [ ! -s "$CALLS" ]
}

@test "install script: pre-releases are ordered rc3 < rc4 < rc10 < the release" {
    local pair installed pinned
    for pair in "0.1.0-rc3 0.1.0-rc4 install" "0.1.0-rc4 0.1.0-rc10 install" "0.1.0-rc4 0.1.0 install" "0.1.0 0.1.0-rc4 stop" \
        "0.1.0-rc10 0.1.0-rc4 stop" "0.1.0 0.1.0 same" "0.1.0 0.1.1 install" "0.2.0 0.1.9 stop" "0.10.0 0.9.0 stop" "1.0.0-rc.2 1.0.0-rc.10 install"; do
        read -r installed pinned action <<<"$pair"
        run_install "$installed" "$pinned"
        case "$action" in
        install) [ "$status" -eq 0 ] && installed_pkg || { echo "$pair: $stderr"; return 1; } ;;
        same) [ "$status" -eq 0 ] && ! installed_pkg || { echo "$pair: $stderr"; return 1; } ;;
        stop) [ "$status" -eq 1 ] && [ ! -s "$CALLS" ] || { echo "$pair: $status $stderr"; return 1; } ;;
        esac
    done
}

@test "install script: an installed version that cannot be read stops it, exit 1, nothing changed" {
    run_install "raw:not a version" 0.1.0-rc4
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"cannot be read"* ]]
    [ ! -s "$CALLS" ]
    run_install "raw:" 0.1.0-rc4
    [ "$status" -eq 1 ]
    [ ! -s "$CALLS" ]
}

@test "install script: a checksum that does not match is exit 5, nothing installed, nothing run" {
    run_install 0.1.0-rc3 0.1.0-rc4 "$SHA"
    [ "$status" -eq 5 ]
    [[ "$stderr" == *"checksum mismatch, nothing installed"* ]]
    run ! installed_pkg
    run ! phase_ran
}

@test "script --upgrade writes \"upgrade\": true in the bundle of the install scripts, schema_version stays 1; without it no field" {
    two_vm_file f.json
    gen f.json "${PKG[@]}" --output-in out
    [ "$status" -eq 0 ]
    [ "$(bundle "$(gdir)/easy-cs-ai-1-install-engine.sh" | jq -c '[.schema_version, has("upgrade")]')" = '[1,false]' ]
    gen f.json "${PKG[@]}" --upgrade --output-in out
    [ "$status" -eq 0 ]
    [ "$(bundle "$(gdir)/easy-cs-ai-1-install-engine.sh" | jq -c '[.schema_version, .upgrade]')" = '[1,true]' ]
    [ "$(bundle "$(gdir)/easy-cs-ai-1-install-web.sh" | jq -c '[.schema_version, .upgrade]')" = '[1,true]' ]
    # a link script has no components to move
    [ "$(bundle "$(gdir)/easy-cs-ai-2-link-web.sh" | jq -c 'has("upgrade")')" = false ]
}
