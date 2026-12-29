#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

# Fake components: engine/eng, engine/eng2, proxy/prox, chat-interface/chat
# (chat requires the type proxy, prox requires nothing). Every call is logged
# in $CALLS; state is written with the real helpers.

setup() {
    CLI="${BATS_TEST_DIRNAME}/../../package/bin/easy-cs-ai"
    REAL="${BATS_TEST_DIRNAME}/../../install_scripts"
    export EASY_CS_AI_HOME="$BATS_TEST_TMPDIR/home"
    export EASY_CS_AI_ROOT="$BATS_TEST_TMPDIR/root"
    export CALLS="$BATS_TEST_TMPDIR/calls"
    STATE="$EASY_CS_AI_ROOT/var/lib/easy-cs-ai"
    unset EASY_CS_AI_LOCK_HELD FAKE_FAIL FAKE_HEALTHY
    mkdir -p "$EASY_CS_AI_HOME"/{engine,proxy,chat-interface,provisioning}
    ln -s "$REAL/lib" "$EASY_CS_AI_HOME/lib"
    printf 'engine eng\nengine eng2\nproxy prox\nchat-interface chat\n' >"$EASY_CS_AI_HOME/ranks.conf"
    make_fake engine eng '[]'
    make_fake engine eng2 '[]'
    make_fake proxy prox '[]'
    make_fake chat-interface chat '["proxy"]'
    : >"$CALLS"
}

# make_fake <type> <name> <requires-json>
make_fake() {
    cat >"$EASY_CS_AI_HOME/$1/$2.sh" <<EOF
#!/usr/bin/env bash
source "\$EASY_CS_AI_LIB/common.sh"
action="\$1"; shift
echo "$2 \$action \$*" >>"\$CALLS"
case "\$action" in
describe) jq -n '{name: "$2", type: "$1", requires: $3, actions: ["install", "uninstall", "status", "describe", "add-model", "list-models", "check", "size", "add-upstream", "remove-upstream", "add-endpoint", "remove-endpoint"], native: {command: "echo", env: {FAKE_HOST: "{bind}:{port}"}}}' ;;
install)
    [[ "\${FAKE_FAIL:-}" == "$2" ]] && exit 5
    state_write $2 '{"name":"$2","type":"$1","version":"1.0","requires":$3,"params":{"bind":"127.0.0.1","port":"1234"},"models":[]}' ;;
uninstall)
    if [[ " \$* " != *" --force "* ]]; then
        for o in \$(state_list); do
            [[ "\$o" != "$2" ]] && state_read "\$o" | jq -e '(.requires // []) | any(. == "$2" or . == "$1")' >/dev/null && exit 4
        done
    fi
    state_remove $2 ;;
status)
    h=true; [[ "\${FAKE_HEALTHY:-}" == "$2" ]] && h=false
    jq -n --argjson h \$h '{name: "$2", installed: true, running: true, healthy: \$h}'; [[ \$h == true ]] || exit 6 ;;
add-model)
    [[ "\${FAKE_FAIL:-}" == "$2-add-model" ]] && exit 5
    state_write $2 "\$(state_read $2 | jq --arg m "\$1" '{name, type, models: ((.models // []) + [{name: \$m}])}')" ;;
check) echo '{"fits": true}' ;;
add-endpoint|add-upstream) echo '{"url": "http://x"}' ;;
remove-upstream|remove-endpoint) ;;
esac
EOF
}

cli() { run --separate-stderr bash "$CLI" "$@"; }

installed() { [ -f "$STATE/components/$1.json" ]; }

# --- basics ---------------------------------------------------------------------------

@test "no argument prints the usage and exits 2; help and version succeed" {
    cli
    [ "$status" -eq 2 ]
    cli help
    [ "$status" -eq 0 ]
    [[ "$output" == *"Usage: easy-cs-ai"* ]]
    # an AI agent with only the binary is sent to the guide first, then the tree of the commands
    [[ "$output" == *"Usage: easy-cs-ai"*"AI agent or program: run \`easy-cs-ai guide\` first, it tells how to use this CLI."*"easy-cs-ai"*"status"*"config"*"edit"*"validate"*"schema"*"script"*"guide "*"catalog "*"host "* ]]
    cli --version
    # the version, then the short commit hash when git (or the build stamp) gives one
    [[ "$output" =~ ^0\.1\.0-rc4(\ \([0-9a-f]{7,}\))?$ ]]
    cli version
    [[ "$output" =~ ^0\.1\.0-rc4(\ \([0-9a-f]{7,}\))?$ ]]
}

# help_tree <charset>: the help text drawn with that charset, whatever the locale
help_tree() { run --separate-stderr env EASY_CS_AI_CHARSET="$1" bash "$CLI" help; }

# has <text> <fragment>: the fragment is in the text, taken literally (no glob)
has() { [[ "$1" == *"$2"* ]]; }

@test "the commands are one tree: the same text from --help, help and the bare command" {
    export EASY_CS_AI_CHARSET=unicode
    cli --help
    [ "$status" -eq 0 ]
    local tree="$output"
    cli help
    [ "$output" = "$tree" ]
    cli
    [ "$status" -eq 2 ]
    [ "$stderr" = "$tree" ]
    # --json does not change it
    cli --json help
    [ "$output" = "$tree" ]
    has "$tree" $'easy-cs-ai\n│\n├── status '
    has "$tree" $'\n└── version'
    has "$tree" $'\n├── install '
    has "$tree" $'\n│   ├── <type> <name> [--default] [options]  '
    has "$tree" $'\n│   └── [<type>] --defaults '
    has "$tree" $'\n│   ├── new '
    has "$tree" $'\n│   ├── edit <file> '
    has "$tree" $'\n│   ├── validate <file|-> '
    has "$tree" $'\n│   └── schema '
    # no run of dashes as a branch: the tree is not confused with the options
    if has "$tree" '|-- ' || has "$tree" '`-- '; then false; fi
}

@test "every general command of the table is in the tree" {
    local c
    help_tree ascii
    for c in status install uninstall add remove apply script component exec guide catalog host config help version; do
        has "$output" $'\n'"+-  $c" || has "$output" $'\n'"\`-  $c" || { echo "missing: $c"; false; }
    done
}

@test "the tree lists the shipped components under their type, with no script run" {
    help_tree unicode
    has "$output" $'├── component '
    has "$output" $'\n│   ├── provisioning\n│   ├── proxy\n│   │   └── prox <action> [arguments]\n│   ├── engine\n│   │   ├── eng <action> [arguments]\n│   │   └── eng2 <action> [arguments]\n│   └── chat-interface\n│       └── chat <action> [arguments]\n├── exec '
    # a component added to the tree of scripts appears with no change of the CLI
    make_fake proxy prox2 '[]'
    help_tree unicode
    has "$output" $'│   │   ├── prox <action> [arguments]\n│   │   └── prox2 <action> [arguments]\n'
    [ ! -s "$CALLS" ]
}

@test "the tree is drawn with ASCII only outside a UTF-8 locale, and the charset can be forced" {
    # the locale chooses ...
    LC_ALL= LC_CTYPE= LANG=C run --separate-stderr bash "$CLI" help
    [ "$status" -eq 0 ]
    has "$output" $'\n+-  status '
    has "$output" $'\n`-  version'
    has "$output" $'\n|   `-  [<type>] --defaults'
    [ -z "$(printf '%s' "$output" | LC_ALL=C tr -d '\0-\177')" ]
    LC_ALL= LC_CTYPE= LANG=fr_FR.UTF-8 run --separate-stderr bash "$CLI" help
    has "$output" $'\n├── status '
    LC_ALL= LC_CTYPE=en_US.utf8 LANG=C run --separate-stderr bash "$CLI" help
    has "$output" $'\n├── status '
    # ... unless EASY_CS_AI_CHARSET says otherwise
    LC_ALL=C.UTF-8 EASY_CS_AI_CHARSET=ascii run --separate-stderr bash "$CLI" help
    has "$output" $'\n+-  status '
    LC_ALL=C EASY_CS_AI_CHARSET=unicode run --separate-stderr bash "$CLI" help
    has "$output" $'\n├── status '
}

@test "unknown command and unknown type are usage errors" {
    cli frobnicate
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"unknown command 'frobnicate'"* ]]
    cli install plugin x
    [ "$status" -eq 2 ]
}

@test "component with a type lists its shipped components" {
    cli component engine
    [ "$status" -eq 0 ]
    [[ "$output" == *$'eng\tnot installed'* ]]
    cli install engine eng
    cli component engine
    [[ "$output" == *$'eng\tinstalled'* ]]
}

@test "component alone lists every type with its components" {
    cli install engine eng
    cli component
    [ "$status" -eq 0 ]
    [[ "$output" == *$'engine\n  eng\tinstalled\n  eng2\tnot installed'* ]]
    [[ "$output" == *$'proxy\n  prox\tnot installed'* && "$output" == *$'chat-interface\n  chat\tnot installed'* ]]
}

@test "the lists of component have no JSON form: exit 2 pointing to catalog and status" {
    local args
    for args in "--json" "engine --json"; do
        cli component $args
        [ "$status" -eq 2 ]
        [[ "$stderr" == *"not available with --json"* && "$stderr" == *"catalog --json"* && "$stderr" == *"status --json"* ]]
        [ -z "$output" ]
    done
    cli --json component
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"catalog --json"* ]]
}

@test "component with a component and no action shows its help, as --help does" {
    cli install engine eng
    : >"$CALLS"
    cli component engine eng
    [ "$status" -eq 0 ]
    grep -qx 'eng --help ' "$CALLS"
    : >"$CALLS"
    cli component engine eng --help
    [ "$status" -eq 0 ]
    grep -qx 'eng --help ' "$CALLS"
}

@test "an action that changes the machine needs root and names the component command to retry; the others and --dry-run do not" {
    [ "$EUID" -ne 0 ] || skip "root is allowed to run it"
    cli install engine eng
    : >"$CALLS"
    run --separate-stderr env -u EASY_CS_AI_ROOT bash "$CLI" component engine eng add-model m1
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"must run as root"* && "$stderr" == *"sudo easy-cs-ai component engine eng add-model"* ]]
    [ ! -s "$CALLS" ] || ! grep -q 'eng add-model' "$CALLS"
    run --separate-stderr env -u EASY_CS_AI_ROOT bash "$CLI" --dry-run component engine eng add-model m1
    # the fake component ignores --dry-run and writes its state, which this user cannot: only the root check is under test
    [ "$status" -ne 4 ]
    [[ "$stderr" != *"must run as root"* ]]
    grep -q 'eng add-model m1' "$CALLS"
    : >"$CALLS"
    run --separate-stderr env -u EASY_CS_AI_ROOT bash "$CLI" component engine eng check m1
    [ "$status" -eq 0 ]
    grep -q 'eng check m1' "$CALLS"
}

@test "a type as the first word is an unknown command pointing to component" {
    cli engine
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"unknown command 'engine'"* && "$stderr" == *"component engine"* ]]
    cli engine eng list-models
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"component engine"* ]]
}

@test "component with an unknown type is a usage error listing the types" {
    cli component nope
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"unknown component type 'nope'"* && "$stderr" == *"types:"* ]]
    cli component nope eng list-models
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"unknown component type 'nope'"* ]]
}

# --- install --------------------------------------------------------------------------

@test "install runs the script with its options and passes the exit code" {
    cli install engine eng --port 99
    [ "$status" -eq 0 ]
    installed eng
    grep -q 'eng install --port 99' "$CALLS"
    FAKE_FAIL=eng2 cli install engine eng2
    [ "$status" -eq 5 ]
}

@test "install without a name, or without --defaults, is a usage error" {
    cli install
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"--defaults"* ]]
    cli install engine
    [ "$status" -eq 2 ]
}

@test "install fails with exit 4 and the command to run when a requirement is missing" {
    cli install chat-interface chat
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"prox is required by chat"* ]]
    [[ "$stderr" == *"easy-cs-ai install proxy prox"* ]]
    ! installed chat
}

@test "install --defaults installs the requirement first" {
    cli install chat-interface chat --defaults
    [ "$status" -eq 0 ]
    installed prox
    installed chat
    [[ "$stderr" == *"installing prox (required by chat)"* ]]
    [ "$(grep -n 'install' "$CALLS" | head -1 | grep -c prox)" -eq 1 ]
}

@test "install <type> --defaults installs the rank 1 component" {
    cli install engine --defaults
    [ "$status" -eq 0 ]
    installed eng
    ! installed eng2
}

@test "install --defaults installs the default stack and converges" {
    cli install --defaults
    [ "$status" -eq 0 ]
    installed eng
    installed prox
    installed chat
    : >"$CALLS"
    cli install --defaults
    [ "$status" -eq 0 ]
    ! grep -q ' install' "$CALLS"
}

# with_fit_stack: the default model is added with `add --defaults`, which needs llmfit.
with_fit_stack() {
    make_fake provisioning fit '[]'
    printf 'provisioning fit\n' >>"$EASY_CS_AI_HOME/ranks.conf"
    printf 'eng llama-test\n' >"$EASY_CS_AI_HOME/default-models.conf"
}

@test "install --defaults adds the default model of the engine it installed, once" {
    with_fit_stack
    cli install --defaults
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"default model llama-test to eng"* ]]
    grep -q '^eng add-model llama-test' "$CALLS"
    : >"$CALLS"
    cli install --defaults
    [ "$status" -eq 0 ]
    run ! grep -q 'add-model' "$CALLS"
}

@test "install --defaults only warns when the default model cannot be added" {
    with_fit_stack
    export FAKE_FAIL=eng-add-model
    cli install --defaults
    [ "$status" -eq 0 ]
    installed chat
    [[ "$stderr" == *"default model llama-test not added to eng"* ]]
}

@test "install --defaults without a default model for the engine adds none" {
    cli install --defaults
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"no default model known for eng"* ]]
}

@test "install --dry-run --defaults announces the default model" {
    printf 'eng llama-test\n' >"$EASY_CS_AI_HOME/default-models.conf"
    cli --dry-run install --defaults
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"would add llama-test to eng"* ]]
}

@test "install --dry-run installs nothing" {
    cli --dry-run install chat-interface chat --defaults
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"would install chat-interface chat"* ]]
    ! installed chat
    ! installed prox
}

# --- status ---------------------------------------------------------------------------

@test "status of an empty machine prints the header, a hint and exits 0" {
    cli status
    [ "$status" -eq 0 ]
    [[ "$output" == COMPONENT* ]]
    [[ "$stderr" == *"nothing installed"* ]]
}

@test "status lists components and exits 6 when one is unhealthy" {
    cli install --defaults
    cli status
    [ "$status" -eq 0 ]
    [[ "$output" == *"eng"*"engine"*"1.0"*"yes"* ]]
    FAKE_HEALTHY=prox cli status
    [ "$status" -eq 6 ]
}

@test "status --json is an array sorted by type then name" {
    cli install --defaults
    cli --json status
    run jq -r 'map(.name) | join(",")' <<<"$output"
    [ "$output" = "chat,eng,prox" ]
}

@test "status shows an unreadable state with ? and exits 1" {
    cli install engine eng
    echo '{broken' >"$STATE/components/eng.json"
    cli status
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"cannot be read"* ]]
    [[ "$output" == *"?"* ]]
}

# set_state <name> <jq filter>: change the state of a fake component
set_state() {
    local f="$STATE/components/$1.json"
    jq "$2" "$f" >"$f.new" && mv "$f.new" "$f"
}

@test "status has an URL column last: the addresses of a component joined by a comma and a space" {
    cli install --defaults
    set_state chat '. + {urls: [{url: "https://ai.example.org:8444/", scope: "public"}, {url: "http://127.0.0.1:3080", scope: "local"}]}'
    set_state eng '. + {urls: [{url: "http://127.0.0.1:11434", scope: "local"}], models: [{name: "a:1"}, {name: "b:2"}]}'
    cli status
    [ "$status" -eq 0 ]
    [[ "${lines[0]}" == COMPONENT*MODELS*URL ]]
    [[ "$output" == *"https://ai.example.org:8444/, http://127.0.0.1:3080"* ]]
    [[ "$output" == *"a:1, b:2"*"http://127.0.0.1:11434"* ]]
}

@test "status prints - for a component with no address, and the table stays aligned" {
    cli install --defaults
    set_state eng '. + {models: [{name: "a-long-model-name:7b"}]}'
    cli status
    [ "$status" -eq 0 ]
    local col
    col="$(awk 'NR == 1 { print index($0, "URL") }' <<<"$output")"
    while IFS= read -r line; do
        [[ "${line:$((col - 1))}" == "-" ]] || continue
        found=1
    done <<<"$(tail -n +2 <<<"$output")"
    [ "${found:-0}" -eq 1 ]
}

@test "status falls back on endpoint.url of an engine and url of a chat interface when there is no urls" {
    cli install --defaults
    set_state eng '. + {endpoint: {url: "http://127.0.0.1:11434"}}'
    set_state chat '. + {url: "https://ai.example.org:8444/"}'
    cli --json status
    run jq -c '[.[] | {name, urls}] | map(select(.urls | length > 0))' <<<"$output"
    [ "$output" = '[{"name":"chat","urls":[{"url":"https://ai.example.org:8444/","scope":"public"}]},{"name":"eng","urls":[{"url":"http://127.0.0.1:11434","scope":"local"}]}]' ]
}

@test "status --json has urls on every component, [] for none, and an unreadable state has none" {
    cli install --defaults
    set_state prox '. + {urls: [{url: "https://ai.example.org:8443", scope: "public"}]}'
    echo '{broken' >"$STATE/components/eng.json"
    cli --json status
    run jq -c 'map({name, urls}) | map(select(.name == "prox" or .name == "eng" or .name == "chat"))' <<<"$output"
    [[ "$output" == *'{"name":"chat","urls":[]}'* ]]
    [[ "$output" == *'{"name":"eng","urls":[]}'* ]]
    [[ "$output" == *'{"name":"prox","urls":[{"url":"https://ai.example.org:8443","scope":"public"}]}'* ]]
}

@test "status warns about a failed install left as a manifest" {
    mkdir -p "$STATE/pending"
    echo '{"name":"eng","type":"engine"}' >"$STATE/pending/eng.json"
    cli status
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"eng: failed install pending, run: easy-cs-ai uninstall engine eng"* ]]
}

# --- uninstall ------------------------------------------------------------------------

@test "uninstall runs the script; refusal lists the dependents" {
    cli install chat-interface chat --defaults
    cli uninstall proxy prox
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"required by: chat"* ]]
    installed prox
    cli uninstall chat-interface chat
    [ "$status" -eq 0 ]
    ! installed chat
}

@test "uninstall without a name, with --defaults, or --all plus a name is a usage error" {
    cli uninstall
    [ "$status" -eq 2 ]
    cli uninstall engine
    [ "$status" -eq 2 ]
    cli uninstall engine --defaults
    [ "$status" -eq 2 ]
    cli uninstall engine eng --all
    [ "$status" -eq 2 ]
}

@test "uninstall --all removes dependents first and everything" {
    cli install --defaults
    : >"$CALLS"
    cli uninstall --all
    [ "$status" -eq 0 ]
    ! installed eng
    ! installed prox
    ! installed chat
    run grep -n uninstall "$CALLS"
    chat_line="$(grep -n 'chat uninstall' "$CALLS" | cut -d: -f1)"
    prox_line="$(grep -n 'prox uninstall' "$CALLS" | cut -d: -f1)"
    [ "$chat_line" -lt "$prox_line" ]
}

@test "uninstall <type> --all is limited to the type; nothing to remove exits 0" {
    cli install --defaults
    cli uninstall engine --all
    [ "$status" -eq 0 ]
    ! installed eng
    installed prox
    cli uninstall engine --all
    [ "$status" -eq 0 ]
}

@test "uninstall --all --dry-run lists the order and removes nothing" {
    cli install --defaults
    cli --dry-run uninstall --all
    [ "$status" -eq 0 ]
    [[ "$stderr" == "[INFO] plan: uninstall chat-interface chat"* ]]
    installed eng
}

@test "uninstall --all cleans a failed install left as a manifest, last" {
    cli install engine eng
    mkdir -p "$STATE/pending"
    echo '{"name":"eng2","type":"engine"}' >"$STATE/pending/eng2.json"
    : >"$CALLS"
    cli uninstall --all
    [ "$status" -eq 0 ]
    [ "$(tail -1 "$CALLS")" = "eng2 uninstall " ]
}

@test "uninstalling an engine unwires its models, best effort" {
    cli install engine eng
    cli install proxy prox
    jq '.models = [{"name":"Llama3.2:3b","exposed_via":"prox","linked_to":[]}]' "$STATE/components/eng.json" >"$BATS_TEST_TMPDIR/e.json"
    cp "$BATS_TEST_TMPDIR/e.json" "$STATE/components/eng.json"
    cli uninstall engine eng
    [ "$status" -eq 0 ]
    grep -q 'prox remove-upstream eng-llama3.2-3b' "$CALLS"
}

@test "uninstalling a proxy clears it from the engine models" {
    cli install engine eng
    cli install proxy prox
    jq '.models = [{"name":"m","exposed_via":"prox","linked_to":[]}]' "$STATE/components/eng.json" >"$BATS_TEST_TMPDIR/e.json"
    cp "$BATS_TEST_TMPDIR/e.json" "$STATE/components/eng.json"
    cli uninstall proxy prox
    [ "$(jq -r '.models[0].exposed_via' "$STATE/components/eng.json")" = "null" ]
}

# --- component commands ---------------------------------------------------------------

@test "a contract action is forwarded with its arguments" {
    cli install engine eng
    cli component engine eng list-models --json
    [ "$status" -eq 0 ]
    grep -q 'eng list-models --json' "$CALLS"
}

@test "size is a contract action: forwarded to the script, not to the component's own program" {
    cli install engine eng
    cli component engine eng size m1
    [ "$status" -eq 0 ]
    grep -q 'eng size m1' "$CALLS"
    # the native program of the fake is `echo`: it would have printed the arguments
    [ "$output" != "size m1" ]
}

@test "global options are forwarded to the script" {
    cli --verbose install engine eng
    grep -q 'eng install --verbose' "$CALLS"
}

@test "exec runs the component's program with its arguments untouched and the recorded environment" {
    cli install engine eng
    cli exec engine eng hello world
    [ "$status" -eq 0 ]
    [ "$output" = "hello world" ]
    cli exec engine eng status
    [ "$output" = "status" ]
    cli exec engine eng -t
    [ "$output" = "-t" ]
}

@test "exec exports describe.native.env" {
    cli install engine eng
    sed -i 's/command: "echo"/command: "printenv"/' "$EASY_CS_AI_HOME/engine/eng.sh"
    cli exec engine eng FAKE_HOST
    [ "$output" = "127.0.0.1:1234" ]
}

@test "exec shows the resolved command with --verbose and plans it with --dry-run" {
    cli install engine eng
    cli --verbose exec engine eng hello
    [ "$output" = "hello" ]
    [[ "$stderr" == *"exec: FAKE_HOST=127.0.0.1:1234 echo hello"* ]]
    cli --dry-run exec engine eng hello
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [[ "$stderr" == *"plan: exec FAKE_HOST=127.0.0.1:1234 echo hello"* ]]
}

@test "exec refusals: usage errors exit 2, a missing install or program exits 4" {
    cli exec
    [ "$status" -eq 2 ]
    cli exec engine
    [ "$status" -eq 2 ]
    cli exec engine eng
    [ "$status" -eq 2 ]
    cli exec plugin eng ps
    [ "$status" -eq 2 ]
    cli exec engine nope ps
    [ "$status" -eq 2 ]
    cli exec engine eng hello
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"not installed"* ]]
    cli install engine eng
    cli --json exec engine eng hello
    [ "$status" -eq 2 ]
    sed -i 's/command: "echo"/command: "no-such-program"/' "$EASY_CS_AI_HOME/engine/eng.sh"
    cli exec engine eng hello
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"no-such-program is not found"* ]]
    sed -i "s/, native: .*}}}'/}'/" "$EASY_CS_AI_HOME/engine/eng.sh"
    cli exec engine eng hello
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"no program of its own"* ]]
}

@test "a word that is no action is a usage error pointing to exec, with or without --" {
    cli install engine eng
    cli component engine eng hello world
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"unknown action 'hello'"* && "$stderr" == *"actions: install uninstall"* && "$stderr" == *"exec engine eng hello"* ]]
    cli component engine eng -- status
    [ "$status" -eq 2 ]
    cli component engine eng -t
    [ "$status" -eq 2 ]
}

@test "an action added to describe is accepted without a change of the CLI" {
    cli install engine eng
    sed -i 's/"size",/"size", "brand-new",/' "$EASY_CS_AI_HOME/engine/eng.sh"
    cli component engine eng brand-new x
    [ "$status" -eq 0 ]
    grep -q 'eng brand-new x' "$CALLS"
}

@test "an unknown component name is a usage error listing the choices" {
    cli component engine nope list-models
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"available: eng eng2"* ]]
}

@test "install --defaults reads CRLF data files without a stray CR in the model name" {
    with_fit_stack
    printf 'eng llama-test\r\n' >"$EASY_CS_AI_HOME/default-models.conf"
    cli install --defaults
    [ "$status" -eq 0 ]
    grep -qx 'eng add-model llama-test.*' "$CALLS"
    run ! grep -q $'\r' "$CALLS"
}

# --- install again: the options it resets (docs/decision-reinstall-options.md) --------------

# a fake engine that resolves its port as the real scripts do: eng3 has the option port (default 3000)
make_fake_options() {
    cat >"$EASY_CS_AI_HOME/engine/eng3.sh" <<'FAKE'
#!/usr/bin/env bash
source "$EASY_CS_AI_LIB/common.sh"
parse_common_options "$@"
set -- "${COMMON_REST[@]}"
action="$1"; shift
case "$action" in
describe) jq -n '{name: "eng3", type: "engine", requires: [], actions: ["install", "describe"]}' ;;
install)
    while [[ $# -gt 0 ]]; do
        case "$1" in --port) set_option eng3 port "$2"; shift ;; esac
        shift
    done
    options_reset_begin eng3 port
    set_option_default eng3 port 3000
    options_reset_end
    if is_dry_run; then exit 0; fi
    state_write eng3 "$(jq -n --arg p "$(get_option eng3 port)" '{name: "eng3", type: "engine", version: "1.0", requires: [], params: {port: $p}, models: []}')"
    ;;
esac
FAKE
}

@test "install --json carries the options an install again resets in warnings, and none on a first install or with --keep-options" {
    make_fake_options
    cli --json install engine eng3 --port 4000
    [ "$status" -eq 0 ]
    [ "$(jq -c '.warnings' <<<"$output")" = "[]" ]
    cli --json install engine eng3
    [ "$status" -eq 0 ]
    [ "$(jq -c '.warnings' <<<"$output")" = '[{"code":"option_reset","component":"eng3","option":"port","old":"4000","new":"3000"}]' ]
    [[ "$stderr" == *"[WARN] eng3: port was 4000 and goes back to its default 3000"* ]]
    [ "$(jq -r '.params.port' "$STATE/components/eng3.json")" = 3000 ]
    cli install engine eng3 --port 4000
    cli --json install engine eng3 --keep-options
    [ "$status" -eq 0 ]
    [ "$(jq -c '.warnings' <<<"$output")" = "[]" ]
    [ "$(jq -r '.params.port' "$STATE/components/eng3.json")" = 4000 ]
    cli --json install engine eng3 --port 4000
    [ "$(jq -c '.warnings' <<<"$output")" = "[]" ]
}

@test "install --dry-run shows the warning of the options it would reset, changes nothing, and warns of nothing on a first install" {
    make_fake_options
    cli --dry-run install engine eng3
    [ "$status" -eq 0 ]
    [[ "$stderr" != *"WARN"* ]]
    cli install engine eng3 --port 4000
    cli --dry-run install engine eng3
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"would install engine eng3"* ]]
    [[ "$stderr" == *"[WARN] eng3: port was 4000 and goes back to its default 3000"* ]]
    [[ "$stderr" == *"use --keep-options to keep the recorded options, or repeat --port 4000"* ]]
    [ "$(jq -r '.params.port' "$STATE/components/eng3.json")" = 4000 ]
    cli --dry-run install engine eng3 --keep-options
    [[ "$stderr" != *"WARN"* ]]
    cli --dry-run --json install engine eng3
    [ "$status" -eq 0 ]
    [ "$(jq -r '.dry_run' <<<"$output")" = true ]
    [ "$(jq -c '.warnings | map([.code, .option, .old, .new])' <<<"$output")" = '[["option_reset","port","4000","3000"]]' ]
}
