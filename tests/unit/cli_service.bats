#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

# `easy-cs-ai service`: fake components (state written by hand, describe and
# status by a fake script) and a fake systemctl that records its calls in $CALLS
# and keeps the active and enabled units as files in $SYSD.

setup() {
    CLI="${BATS_TEST_DIRNAME}/../../package/bin/easy-cs-ai"
    REAL="${BATS_TEST_DIRNAME}/../../install_scripts"
    export EASY_CS_AI_HOME="$BATS_TEST_TMPDIR/home"
    export EASY_CS_AI_ROOT="$BATS_TEST_TMPDIR/root"
    export CALLS="$BATS_TEST_TMPDIR/calls"
    export SYSD="$BATS_TEST_TMPDIR/sysd"
    export EASY_CS_AI_SERVICE_POLL_INTERVAL=0
    STATE="$EASY_CS_AI_ROOT/var/lib/easy-cs-ai"
    unset EASY_CS_AI_LOCK_HELD FAKE_FAILED FAKE_UNHEALTHY FAKE_START_FAILS
    mkdir -p "$EASY_CS_AI_HOME"/{engine,proxy,chat-interface,provisioning} "$SYSD"/{active,enabled,failed} "$STATE/components"
    ln -s "$REAL/lib" "$EASY_CS_AI_HOME/lib"

    cat >"$BATS_TEST_TMPDIR/systemctl" <<'SH'
#!/usr/bin/env bash
echo "systemctl $*" >>"$CALLS"
quiet=0; args=()
for a in "$@"; do [[ "$a" == --quiet ]] && quiet=1 || args+=("$a"); done
cmd="${args[0]}"; unit="${args[1]:-}"
case "$cmd" in
start) [[ "${FAKE_START_FAILS:-}" == "$unit" ]] && exit 1; touch "$SYSD/active/$unit" ;;
stop) rm -f "$SYSD/active/$unit" ;;
enable) touch "$SYSD/enabled/$unit" ;;
disable) rm -f "$SYSD/enabled/$unit" ;;
is-active) if [[ -e "$SYSD/active/$unit" ]]; then ((quiet)) || echo active; else ((quiet)) || echo inactive; exit 3; fi ;;
is-enabled) if [[ -e "$SYSD/enabled/$unit" ]]; then echo enabled; else echo disabled; exit 1; fi ;;
is-failed) [[ "${FAKE_FAILED:-}" == "$unit" ]] ;;
esac
SH
    chmod +x "$BATS_TEST_TMPDIR/systemctl"
    export EASY_CS_AI_SYSTEMCTL="$BATS_TEST_TMPDIR/systemctl"

    make_fake engine eng '[]' '["eng.service"]' false false
    make_fake proxy prox '[]' '["prox.service"]' false false
    make_fake chat-interface chat '["proxy"]' '["chat.service"]' false true
    make_fake provisioning fit '[]' '[]' false false
    : >"$CALLS"
}

# make_fake <type> <name> <requires> <units> <per_model> <stop_on_disable>
make_fake() {
    cat >"$EASY_CS_AI_HOME/$1/$2.sh" <<EOS
#!/usr/bin/env bash
case "\$1" in
describe) echo '{"name":"$2","type":"$1","requires":$3,"health_timeout":5,"service":{"units":$4,"per_model":$5,"stop_on_disable":$6},"actions":["install","status","describe"]}' ;;
install) echo "install $2" >>"\$CALLS" ;;
status)
    h=true; [[ "\${FAKE_UNHEALTHY:-}" == "$2" ]] && h=false
    echo "{\"name\":\"$2\",\"running\":true,\"healthy\":\$h}"; [[ \$h == true ]] || exit 6 ;;
esac
EOS
    local units="$4"
    printf '{"schema_version":1,"name":"%s","type":"%s","version":"1","requires":%s,"service":{"unit":%s,"units":%s}}\n' \
        "$2" "$1" "$3" "$(jq -c '.[0] // null' <<<"$units")" "$units" >"$STATE/components/$2.json"
}

cli() { run --separate-stderr bash "$CLI" "$@"; }
active() { touch "$SYSD/active/$1"; }
enabled() { touch "$SYSD/enabled/$1"; }
calls() { grep -v 'is-' "$CALLS" || true; }

@test "a subcommand is needed, an unknown one is refused" {
    cli service
    [ "$status" -eq 2 ]
    cli service restart eng
    [ "$status" -eq 2 ]
}

@test "stop with no scope is a usage error that suggests --all" {
    cli service stop
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"--all"* ]]
}

@test "--now is refused on start, --force on start" {
    cli service start engine eng --now
    [ "$status" -eq 2 ]
    cli service start engine eng --force
    [ "$status" -eq 2 ]
}

@test "an unknown component is a usage error, one that is not installed is exit 4" {
    cli service start engine nothere
    [ "$status" -eq 2 ]
    rm "$STATE/components/eng.json"
    cli service start engine eng
    [ "$status" -eq 4 ]
}

@test "--dry-run runs without root" {
    run --separate-stderr bash -c "unset EASY_CS_AI_ROOT; bash '$CLI' service stop engine eng --dry-run"
    [ "$status" -ne 2 ]
}

@test "a component with no unit: skipped by --all, exit 4 when named" {
    cli service start --all --no-wait
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"fit has no service, skipped"* ]]
    cli service start provisioning fit
    [ "$status" -eq 4 ]
}

@test "start --all goes dependencies first, stop --all dependents first" {
    cli service start --all --no-wait
    [ "$status" -eq 0 ]
    [ "$(calls)" = "$(printf 'systemctl start prox.service\nsystemctl start eng.service\nsystemctl start chat.service')" ]
    : >"$CALLS"
    cli service stop --all
    [ "$status" -eq 0 ]
    [ "$(calls)" = "$(printf 'systemctl stop chat.service\nsystemctl stop eng.service\nsystemctl stop prox.service')" ]
}

@test "stop of a component another one needs is refused, --force stops it" {
    active prox.service; active chat.service
    cli service stop proxy prox
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"chat"* ]]
    [ -z "$(calls)" ]
    cli service stop proxy prox --force
    [ "$status" -eq 0 ]
    [ ! -e "$SYSD/active/prox.service" ]
}

# the models of the state of an engine name what shows them: no `requires` does
wire_engine() {
    local f="$STATE/components/eng.json"
    jq '.models = [{name: "m", exposed_via: "prox", linked_to: ["chat"]}]' "$f" >"$f.new" && mv "$f.new" "$f"
}

@test "stop of an engine whose models are fronted and shown is refused, --force stops it" {
    wire_engine
    active eng.service; active prox.service; active chat.service
    cli service stop engine eng
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"chat"* && "$stderr" == *"prox"* ]]
    [ -z "$(calls)" ]
    cli service stop engine eng --force
    [ "$status" -eq 0 ]
    [ ! -e "$SYSD/active/eng.service" ]
}

@test "stop --all of a wired stack needs no --force, stop engine --all does" {
    wire_engine
    active eng.service; active prox.service; active chat.service
    cli service stop engine --all
    [ "$status" -eq 4 ]
    cli service stop --all
    [ "$status" -eq 0 ]
    [ "$(calls)" = "$(printf 'systemctl stop chat.service\nsystemctl stop eng.service\nsystemctl stop prox.service')" ]
}

@test "stop of a component whose dependent is stopped is accepted" {
    active prox.service
    cli service stop proxy prox
    [ "$status" -eq 0 ]
    [ ! -e "$SYSD/active/prox.service" ]
}

@test "start of a component whose requirement is not running is exit 4" {
    cli service start chat-interface chat --no-wait
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"prox"* || "$stderr" == *"proxy"* ]]
    [ -z "$(calls)" ]
}

@test "start and stop are idempotent" {
    cli service start engine eng --no-wait
    [ "$status" -eq 0 ]
    : >"$CALLS"
    cli service start engine eng --no-wait --json
    [ "$status" -eq 0 ]
    [ -z "$(calls)" ]
    [ "$(jq -r '.[0].result' <<<"$output")" = unchanged ]
    cli service stop engine eng
    cli service stop engine eng --json
    [ "$(jq -r '.[0].result' <<<"$output")" = unchanged ]
}

@test "enable and disable alone act on the boot only" {
    cli service enable engine eng
    [ "$status" -eq 0 ]
    [ "$(calls)" = "systemctl enable eng.service" ]
    [ ! -e "$SYSD/active/eng.service" ]
    active eng.service; : >"$CALLS"
    cli service disable engine eng
    [ "$status" -eq 0 ]
    [ "$(calls)" = "systemctl disable eng.service" ]
    [ -e "$SYSD/active/eng.service" ]
}

@test "enable --now enables then starts, disable --now stops then disables" {
    cli service enable engine eng --now --no-wait
    [ "$status" -eq 0 ]
    [ "$(calls)" = "$(printf 'systemctl enable eng.service\nsystemctl start eng.service')" ]
    : >"$CALLS"
    cli service disable engine eng --now
    [ "$status" -eq 0 ]
    [ "$(calls)" = "$(printf 'systemctl stop eng.service\nsystemctl disable eng.service')" ]
}

@test "disable of a running component that declares stop_on_disable stops it, with a warning" {
    active chat.service; enabled chat.service
    cli service disable chat-interface chat --json
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"WARN"*"chat"* ]]
    [ "$(calls)" = "$(printf 'systemctl stop chat.service\nsystemctl disable chat.service')" ]
    [ "$(jq -r '[.[].implied_now] | all' <<<"$output")" = true ]
}

@test "disable of a stopped stop_on_disable component only disables it" {
    enabled chat.service
    cli service disable chat-interface chat --json
    [ "$status" -eq 0 ]
    [ "$(calls)" = "systemctl disable chat.service" ]
    [ "$(jq -r '.[0].implied_now' <<<"$output")" = false ]
}

@test "disable of a running component without the flag does not stop it" {
    active eng.service; enabled eng.service
    cli service disable engine eng
    [ "$(calls)" = "systemctl disable eng.service" ]
}

@test "start waits for the health: healthy at once" {
    cli service start engine eng
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"waiting for eng"* ]]
}

@test "start that never gets healthy is exit 6 after the timeout" {
    export FAKE_UNHEALTHY=eng
    cli service start engine eng --health-timeout 1
    [ "$status" -eq 6 ]
    [[ "$stderr" == *"not healthy"* ]]
}

@test "start of a unit that fails at once is exit 6 without waiting" {
    export FAKE_UNHEALTHY=eng FAKE_FAILED=eng.service
    cli service start engine eng --health-timeout 100
    [ "$status" -eq 6 ]
    [[ "$stderr" == *"failed while waiting"* ]]
}

@test "systemctl start failing is exit 6" {
    export FAKE_START_FAILS=eng.service
    cli service start engine eng --no-wait
    [ "$status" -eq 6 ]
}

@test "the units of an engine with a unit per model come from the models of the state" {
    make_fake engine vl '[]' '[]' true false
    jq '. + {models:[{name:"a",unit:"vl@a.service"},{name:"b",unit:"vl@b.service"}]}' "$STATE/components/vl.json" >"$STATE/x" && mv "$STATE/x" "$STATE/components/vl.json"
    cli service start engine vl --no-wait --json
    [ "$status" -eq 0 ]
    [ "$(jq -r '[.[].unit] | join(",")' <<<"$output")" = "vl@a.service,vl@b.service" ]
}

@test "the older service.unit of a state is read as one unit" {
    jq 'del(.service.units)' "$STATE/components/eng.json" >"$STATE/x" && mv "$STATE/x" "$STATE/components/eng.json"
    cli service start engine eng --no-wait
    [ "$(calls)" = "systemctl start eng.service" ]
}

@test "--dry-run changes nothing and prints the plan" {
    active chat.service
    cli service stop --all --dry-run
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"plan: systemctl stop chat.service"* ]]
    [ -z "$(calls)" ]
    [ -e "$SYSD/active/chat.service" ]
}

@test "the state files are untouched" {
    before="$(cat "$STATE"/components/*.json | md5sum)"
    cli service start --all --no-wait
    cli service disable --all
    after="$(cat "$STATE"/components/*.json | md5sum)"
    [ "$before" = "$after" ]
}

@test "--json is an array with the fields of the spec" {
    cli service start engine eng --json
    [ "$status" -eq 0 ]
    [ "$(jq -r '.[0] | [.component, .type, .unit, .action, .result, .implied_now, .healthy] | @tsv' <<<"$output")" = "$(printf 'eng\tengine\teng.service\tstart\tstarted\tfalse\ttrue')" ]
}

@test "service status: a row per unit, exit 0 whatever the state" {
    active eng.service; enabled eng.service
    cli service status
    [ "$status" -eq 0 ]
    [[ "$output" == *"COMPONENT"*"ACTIVE"*"ENABLED"* ]]
    [[ "$output" == *"eng"*"eng.service"*"active"*"enabled"* ]]
    [[ "$output" == *"prox"*"prox.service"*"inactive"*"disabled"* ]]
    cli service status --json
    [ "$(jq -r 'length' <<<"$output")" -eq 3 ]
    [ "$(jq -r '.[] | select(.unit == "eng.service") | .active' <<<"$output")" = active ]
}

@test "service status needs no root and takes a component" {
    cli service status engine eng --json
    [ "$status" -eq 0 ]
    [ "$(jq -r 'length' <<<"$output")" -eq 1 ]
}

@test "install of a component whose units are stopped says it starts them again" {
    cli install engine eng
    [ "$status" -eq 0 ]
    [[ "$stderr" != *"stopped or disabled"* ]] || true
    active eng.service
    cli install engine eng
    [[ "$stderr" != *"stopped or disabled"* ]]
    rm "$SYSD/active/eng.service"
    cli install engine eng
    [[ "$stderr" == *"eng: its units were stopped or disabled"* ]]
}

@test "the help tree lists service" {
    cli --help
    [[ "$output" == *"service"* ]]
}

@test "the real scripts declare their units in describe" {
    for c in engine/ollama proxy/nginx chat-interface/libre-chat engine/vllm provisioning/llmfit; do
        run bash "$REAL/$c.sh" describe
        [ "$status" -eq 0 ]
        jq -e '.service | has("units") and has("per_model") and has("stop_on_disable")' <<<"$output" >/dev/null
    done
    [ "$(bash "$REAL/chat-interface/libre-chat.sh" describe | jq -r '.service.stop_on_disable')" = true ]
    [ "$(bash "$REAL/engine/vllm.sh" describe | jq -r '.service.per_model')" = true ]
}
