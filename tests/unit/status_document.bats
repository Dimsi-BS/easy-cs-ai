#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

# The status document of a VM (docs/spec-cloudstack.md#the-status-document), generated from the state,
# the status of the components and the access log of the proxy, in EASY_CS_AI_ROOT mode.

setup() {
    SCRIPT="${BATS_TEST_DIRNAME}/../../install_scripts/lib/status-document.sh"
    export EASY_CS_AI_ROOT="$BATS_TEST_TMPDIR/root"
    COMP="$EASY_CS_AI_ROOT/var/lib/easy-cs-ai/components"
    LOG="$EASY_CS_AI_ROOT/var/log/nginx/easy-cs-ai-status.log"
    STATUS="$BATS_TEST_TMPDIR/status.json"
    unset EASY_CS_AI_LOCK_HELD EASY_CS_AI_STATUS_ACCESS_LOG EASY_CS_AI_BIN EASY_CS_AI_STATE_DIR
    export EASY_CS_AI_MEMINFO="$BATS_TEST_TMPDIR/meminfo"
    printf 'MemTotal:       16777216 kB\nMemFree:         1000000 kB\nMemAvailable:    8388608 kB\n' >"$EASY_CS_AI_MEMINFO"
    NOW=1760000000
    mkdir -p "$COMP" "${LOG%/*}" "$EASY_CS_AI_ROOT/var/lib/ollama"
    cat >"$COMP/ollama.json" <<JSON
{"schema_version":1,"name":"ollama","type":"engine","version":"0.5.7","data_dirs":["/var/lib/ollama"],
 "models":[{"name":"llama3.2:3b","exposed_via":"nginx","linked_to":["libre-chat"]},{"name":"Qwen2.5:7B","exposed_via":null}]}
JSON
    cat >"$COMP/nginx.json" <<JSON
{"schema_version":1,"name":"nginx","type":"proxy","version":"1.24.0","listen":{"certificate":"/etc/easy-cs-ai/nginx/server.crt"}}
JSON
    cat >"$COMP/libre-chat.json" <<JSON
{"schema_version":1,"name":"libre-chat","type":"chat-interface","version":"0.8.7",
 "endpoints":[{"name":"ollama-llama3.2-3b","url":"https://web/ollama-llama3.2-3b/v1","model":"llama3.2:3b"}]}
JSON
    cat >"$STATUS" <<JSON
[{"name":"libre-chat","type":"chat-interface","running":true,"healthy":true},
 {"name":"nginx","type":"proxy","running":true,"healthy":true},
 {"name":"ollama","type":"engine","running":true,"healthy":false}]
JSON
    : >"$LOG"
}

gen() { run --separate-stderr bash "$SCRIPT" generate --status-file "$STATUS" --now "$NOW" --vm web "$@"; }

# req <seconds ago> <status> <request time> <location>
req() { printf '%s.250 %s %s %s\n' "$((NOW - $1))" "$2" "$3" "$4" >>"$LOG"; }

q() { jq -r "$1" <<<"$output"; }

make_cert() {
    mkdir -p "$EASY_CS_AI_ROOT/etc/easy-cs-ai/nginx"
    openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj /CN=web.example \
        -addext "subjectAltName=DNS:web.example,IP:10.0.0.5" \
        -keyout "$BATS_TEST_TMPDIR/k.pem" -out "$EASY_CS_AI_ROOT/etc/easy-cs-ai/nginx/server.crt" 2>/dev/null
}

# --- usage ---------------------------------------------------------------------

@test "--help and --version succeed, a bad call exits 2" {
    run bash "$SCRIPT" --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"Usage: status-document.sh generate"* ]]
    run bash "$SCRIPT" --version
    [ "$output" = "0.1.0" ]
    run bash "$SCRIPT"
    [ "$status" -eq 2 ]
    run bash "$SCRIPT" frobnicate
    [ "$status" -eq 2 ]
    run bash "$SCRIPT" generate --nope
    [ "$status" -eq 2 ]
    run bash "$SCRIPT" generate --now abc
    [ "$status" -eq 2 ]
}

# --- fields --------------------------------------------------------------------

@test "the document has its schema, the VM, the date and the package version" {
    gen --package-version 0.4.0
    [ "$status" -eq 0 ]
    [ "$(q .schema_version)" = "1" ]
    [ "$(q .vm)" = "web" ]
    [ "$(q .generated_at)" = "2025-10-09T08:53:20Z" ]
    [ "$(q .package_version)" = "0.4.0" ]
}

@test "components carry running and healthy from the status of the CLI" {
    gen
    [ "$(q '[.components[] | "\(.name):\(.type):\(.running):\(.healthy)"] | join(",")')" = \
        "libre-chat:chat-interface:true:true,ollama:engine:true:false,nginx:proxy:true:true" ]
}

@test "without the status of the CLI the components are listed with running and healthy unknown" {
    export EASY_CS_AI_BIN="$BATS_TEST_TMPDIR/absent"
    run --separate-stderr bash "$SCRIPT" generate --now "$NOW" --vm web
    [ "$status" -eq 0 ]
    [ "$(q '[.components[] | .running] | unique | tostring')" = "[null]" ]
    [ "$(q '.components | length')" = "3" ]
}

@test "the status is read from the CLI named by EASY_CS_AI_BIN" {
    printf '#!/usr/bin/env bash\ncat "%s"\n' "$STATUS" >"$BATS_TEST_TMPDIR/fake-cli"
    chmod +x "$BATS_TEST_TMPDIR/fake-cli"
    export EASY_CS_AI_BIN="$BATS_TEST_TMPDIR/fake-cli"
    run --separate-stderr bash "$SCRIPT" generate --now "$NOW" --vm web
    [ "$(q '[.components[] | select(.name == "nginx") | .healthy][0]')" = "true" ]
}

@test "a model is placed by its engine and its location, served follows the engine" {
    gen
    [ "$(q '.models | length')" = "2" ]
    [ "$(q '.models[0].name')" = "Qwen2.5:7B" ]
    [ "$(q '.models[0].location')" = "ollama-qwen2.5-7b" ]
    [ "$(q '.models[1] | "\(.name) \(.engine) \(.served) \(.exposed_via) \(.location)"')" = \
        "llama3.2:3b ollama true nginx ollama-llama3.2-3b" ]
}

@test "the endpoints of a chat interface are listed with no key" {
    gen
    [ "$(q '.endpoints | length')" = "1" ]
    [ "$(q '.endpoints[0] | "\(.chat_interface) \(.name) \(.model) \(.url)"')" = \
        "libre-chat ollama-llama3.2-3b llama3.2:3b https://web/ollama-llama3.2-3b/v1" ]
    [ "$(q '.endpoints[0] | has("key")')" = "false" ]
}

@test "the system part has the free disk of the model store and the memory" {
    gen
    [ "$(q '.system.memory_total_gb')" = "16" ]
    [ "$(q '.system.memory_available_gb')" = "8" ]
    [ "$(q '.system.model_store_free_gb | type')" = "number" ]
}

# --- use of the models ------------------------------------------------------------

@test "no access log means no request, and no last request" {
    rm -f "$LOG"
    gen
    [ "$status" -eq 0 ]
    [ "$(q '.models[1].requests | tostring')" = '{"5m":0,"1h":0,"24h":0}' ]
    [ "$(q '.models[1].last_request_at')" = "null" ]
    [ "$(q '.models[1].latency_ms | tostring')" = '{"median":null,"p95":null}' ]
}

@test "requests and errors are counted per model over 5 minutes, 1 hour and 24 hours" {
    L=ollama-llama3.2-3b
    req 60 200 1.0 $L
    req 120 200 1.0 $L
    req 200 500 2.0 $L
    req 1800 200 1.0 $L
    req 1800 404 1.0 $L
    req 7200 200 1.0 $L
    req 80000 200 1.0 $L
    req 90000 200 1.0 $L
    gen
    [ "$(q '.models[1].requests | tostring')" = '{"5m":3,"1h":5,"24h":7}' ]
    [ "$(q '.models[1].errors | tostring')" = '{"5m":1,"1h":2,"24h":2}' ]
}

@test "the date of the last request is kept beyond 24 hours" {
    req 200000 200 1.0 ollama-llama3.2-3b
    gen
    [ "$(q '.models[1].requests["24h"]')" = "0" ]
    [ "$(q '.models[1].last_request_at')" = "2025-10-07T01:20:00Z" ]
}

@test "latency is the median and the 95th percentile over the last hour, in ms" {
    L=ollama-llama3.2-3b
    for t in 0.1 0.2 0.3 0.4 0.5 0.6 0.7 0.8 0.9 1.0; do req 100 200 "$t" $L; done
    req 5000 200 99 $L
    gen
    [ "$(q '.models[1].latency_ms | tostring')" = '{"median":500,"p95":1000}' ]
}

@test "the requests of two models are not mixed" {
    req 60 200 1.0 ollama-llama3.2-3b
    req 60 200 1.0 ollama-qwen2.5-7b
    req 60 200 1.0 ollama-qwen2.5-7b
    gen
    [ "$(q '.models[1].requests["5m"]')" = "1" ]
    # a model that is not exposed by the proxy has no use to count
    [ "$(q '.models[0].requests["5m"]')" = "0" ]
}

@test "lines that are not requests of a model are ignored" {
    printf 'garbage\n%s.1 200 abc ollama-llama3.2-3b\n%s.1 200 1.0 -\n%s.1 200\n' "$NOW" "$NOW" "$NOW" >>"$LOG"
    req 10 200 1.0 ollama-llama3.2-3b
    gen
    [ "$status" -eq 0 ]
    [ "$(q '.models[1].requests["24h"]')" = "1" ]
}

@test "no content of a request, no key and no secret is in the document" {
    make_cert
    printf 'USER_PROMPT_SECRET\n' >>"$LOG"
    req 10 200 1.0 ollama-llama3.2-3b
    gen
    [[ "$output" != *USER_PROMPT_SECRET* ]]
    [ "$(q '[paths(scalars) | map(tostring) | join(".")] | map(select(test("key|secret|token|prompt"; "i"))) | length')" = "0" ]
}

@test "--access-log and EASY_CS_AI_STATUS_ACCESS_LOG name the log" {
    mkdir -p "$EASY_CS_AI_ROOT/other"
    printf '%s.1 200 1.0 ollama-llama3.2-3b\n' "$((NOW - 5))" >"$EASY_CS_AI_ROOT/other/a.log"
    gen --access-log /other/a.log
    [ "$(q '.models[1].requests["5m"]')" = "1" ]
    export EASY_CS_AI_STATUS_ACCESS_LOG=/other/a.log
    gen
    [ "$(q '.models[1].requests["5m"]')" = "1" ]
}

# --- certificate --------------------------------------------------------------------

@test "the certificate has the names it covers and its expiry" {
    make_cert
    NOW="$(date +%s)" gen
    [ "$(q '.certificate.names | sort | join(",")')" = "10.0.0.5,web.example" ]
    [ "$(q '.certificate.expires_in_days >= 29 and .certificate.expires_in_days <= 30')" = "true" ]
    [[ "$(q .certificate.expires_at)" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T ]]
}

@test "no readable certificate gives null" {
    gen
    [ "$(q .certificate)" = "null" ]
}

# --- output ---------------------------------------------------------------------------

@test "--output writes the document atomically, readable by all, and leaves nothing behind" {
    run bash "$SCRIPT" generate --status-file "$STATUS" --now "$NOW" --vm web --output /var/www/status.json
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    F="$EASY_CS_AI_ROOT/var/www/status.json"
    jq -e '.vm == "web"' "$F"
    [ "$(stat -c %a "$F")" = "644" ]
    run bash "$SCRIPT" generate --status-file "$STATUS" --now "$((NOW + 60))" --vm web --output /var/www/status.json
    [ "$(jq -r .generated_at "$F")" = "2025-10-09T08:54:20Z" ]
    [ "$(ls -A "${F%/*}" | wc -l)" -eq 1 ]
}

@test "the same inputs give the same document" {
    req 60 200 1.0 ollama-llama3.2-3b
    gen
    first="$output"
    gen
    [ "$output" = "$first" ]
}
