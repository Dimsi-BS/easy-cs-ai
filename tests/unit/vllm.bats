#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

# vLLM runs one instance per model: install puts the software and a template unit
# and starts nothing, add-model creates an instance (docs/spec-script-contract.md,
# "Engines with one instance per model"). The real start is not tested here (it
# needs a GPU), only the files, the state and the refusals.

setup() {
    SCRIPT="${BATS_TEST_DIRNAME}/../../install_scripts/engine/vllm.sh"
    export EASY_CS_AI_ROOT="$BATS_TEST_TMPDIR/root"
    SYS="$EASY_CS_AI_ROOT"
    STATE="$SYS/var/lib/easy-cs-ai"
    UNIT="$SYS/etc/systemd/system/vllm@.service"
    ENVDIR="$SYS/etc/easy-cs-ai/vllm"
    unset EASY_CS_AI_VLLM_BASE_PORT EASY_CS_AI_VLLM_BIND EASY_CS_AI_VLLM_VERSION EASY_CS_AI_VLLM_METHOD \
        EASY_CS_AI_NVIDIA_SMI EASY_CS_AI_PYTHON EASY_CS_AI_LOCK_HELD
}

vllm() { run --separate-stderr bash "$SCRIPT" "$@"; }

state() { jq -r "$1" "$STATE/components/vllm.json"; }

fake_program() { # <name> <exit code> [<output>]
    mkdir -p "$BATS_TEST_TMPDIR/bin"
    printf '#!/usr/bin/env bash\n[[ -z "%s" ]] || echo "%s"\nexit %s\n' "${3:-}" "${3:-}" "$2" >"$BATS_TEST_TMPDIR/bin/$1"
    chmod +x "$BATS_TEST_TMPDIR/bin/$1"
    printf '%s\n' "$BATS_TEST_TMPDIR/bin/$1"
}

# --- describe, help, usage -----------------------------------------------------

@test "describe prints valid metadata, one instance per model, without root or state" {
    vllm describe
    [ "$status" -eq 0 ]
    run jq -r '.name, .type, .health_timeout, .resources.per_model, (.options | map(.name) | join(",")), (.action_options["add-model"] | map(.name) | join(","))' <<<"$output"
    [ "${lines[0]}" = "vllm" ]
    [ "${lines[1]}" = "engine" ]
    [ "${lines[2]}" = "600" ]
    [ "${lines[3]}" = "true" ]
    [[ "${lines[4]}" == method,bind,base-port,version,* ]]
    [ "${lines[5]}" = "gpu-memory-percent,max-model-len" ]
}

@test "--help and --version print on stdout and succeed" {
    vllm --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"Usage: vllm.sh"* ]]
    vllm install --version
    [ "$status" -eq 0 ]
    [ "$output" = "0.1.0" ]
}

@test "usage errors exit 2" {
    vllm
    [ "$status" -eq 2 ]
    vllm frobnicate
    [ "$status" -eq 2 ]
    vllm install --nope
    [ "$status" -eq 2 ]
    vllm install --base-port abc
    [ "$status" -eq 2 ]
    vllm install --base-port 70000
    [ "$status" -eq 2 ]
    vllm install --bind 'a b'
    [ "$status" -eq 2 ]
    vllm install --version not-a-version
    [ "$status" -eq 2 ]
    vllm add-model
    [ "$status" -eq 2 ]
    vllm add-model 'bad name;rm'
    [ "$status" -eq 2 ]
    vllm add-model a/b --gpu-memory-percent 99
    [ "$status" -eq 2 ]
    vllm add-model a/b --max-model-len 10
    [ "$status" -eq 2 ]
}

@test "the docker method is reserved: refused with a usage error, an unknown one too" {
    vllm install --method docker
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"not implemented yet"* ]]
    vllm install --method conda
    [ "$status" -eq 2 ]
}

# --- install -----------------------------------------------------------------------

@test "install records the state with no model, the template unit and no pending manifest" {
    vllm install
    [ "$status" -eq 0 ]
    [ "$(state '.name, .type, .version, .default, .params.method, .params.bind, .params["base-port"]' | paste -sd,)" = "vllm,engine,0.11.0,true,venv,127.0.0.1,8001" ]
    [ "$(state '.models | length')" = "0" ]
    [ "$(state '.service // "none"')" = "none" ]
    [ "$(state '.endpoint // "none"')" = "none" ]
    [ ! -e "$STATE/pending/vllm.json" ]
    grep -q 'EnvironmentFile=/etc/easy-cs-ai/vllm/%i.env' "$UNIT"
    grep -q 'ExecStart=/opt/vllm/bin/vllm serve ${VLLM_MODEL} ' "$UNIT"
    grep -q '^User=vllm' "$UNIT"
    [ -d "$ENVDIR" ]
    run jq -c '.files, .data_dirs' "$STATE/components/vllm.json"
    [[ "${lines[0]}" == *"/etc/systemd/system/vllm@.service"* ]]
    [[ "${lines[1]}" == *"/var/lib/vllm"* ]]
}

@test "install starts nothing and checks no health" {
    vllm install
    [[ "$stderr" != *"systemctl enable"* && "$stderr" != *"systemctl start"* ]]
    [[ "$stderr" == *"ready to receive a model"* ]]
}

@test "install in test mode downloads nothing" {
    vllm install
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"would create /opt/vllm"* ]]
}

@test "install journals start and end" {
    vllm install --base-port 9000
    [[ "$stderr" == *"vllm install start version=0.11.0 params=method=venv,bind=127.0.0.1,base-port=9000"* ]]
    [[ "$stderr" == *"vllm install end exit=0"* ]]
}

@test "options come from the environment, the command line wins" {
    export EASY_CS_AI_VLLM_BASE_PORT=8100
    vllm install
    [ "$(state '.params["base-port"]')" = "8100" ]
    vllm install --base-port 8200
    [ "$(state '.params["base-port"]')" = "8200" ]
}

@test "a second install with the same parameters changes nothing" {
    vllm install
    before="$(cat "$STATE/components/vllm.json")"
    vllm install
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"already installed"* ]]
    [ "$(cat "$STATE/components/vllm.json")" = "$before" ]
}

@test "a reinstall keeps the recorded models" {
    vllm install
    vllm add-model Qwen/Qwen2.5-0.5B-Instruct
    vllm install --version 0.11.1
    [ "$status" -eq 0 ]
    [ "$(state .version)" = "0.11.1" ]
    [ "$(state '.models[0].name')" = "Qwen/Qwen2.5-0.5B-Instruct" ]
}

@test "install without a GPU exits 3" {
    export EASY_CS_AI_NVIDIA_SMI
    EASY_CS_AI_NVIDIA_SMI="$(fake_program nvidia-smi 9)"
    vllm install
    [ "$status" -eq 3 ]
    [[ "$stderr" == *"no NVIDIA GPU"* ]]
    [ ! -e "$STATE/components/vllm.json" ]
}

@test "install with a GPU passes the check" {
    export EASY_CS_AI_NVIDIA_SMI
    EASY_CS_AI_NVIDIA_SMI="$(fake_program nvidia-smi 0 'GPU 0: Fake')"
    vllm install
    [ "$status" -eq 0 ]
}

@test "install with an unsupported Python exits 3, with a supported one it passes" {
    export EASY_CS_AI_PYTHON
    EASY_CS_AI_PYTHON="$(fake_program python3 0 3.13)"
    vllm install
    [ "$status" -eq 3 ]
    [[ "$stderr" == *"Python 3.13 is not supported"* ]]
    EASY_CS_AI_PYTHON="$(fake_program python3 0 3.12)"
    vllm install
    [ "$status" -eq 0 ]
    EASY_CS_AI_PYTHON="$(fake_program python3 0 3.8)"
    vllm install
    [ "$status" -eq 3 ]
}

@test "--dry-run changes nothing" {
    vllm install --dry-run
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"dry run"* ]]
    [ ! -e "$STATE/components/vllm.json" ]
    [ ! -e "$UNIT" ]
}

@test "install fails at once when the component lock is held" {
    mkdir -p "$STATE/locks"
    (
        exec 8>>"$STATE/locks/engine-vllm.lock"
        flock 8
        sleep 5
    ) &
    holder=$!
    sleep 1
    vllm install
    kill "$holder" 2>/dev/null || true
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"another action is running on vllm"* ]]
}

# --- status ------------------------------------------------------------------------

@test "status of a missing component exits 4" {
    vllm status
    [ "$status" -eq 4 ]
    run jq -r '.installed, .version' <<<"$output"
    [ "${lines[0]}" = "false" ]
    [ "${lines[1]}" = "null" ]
}

@test "an engine with no instance is healthy" {
    vllm install
    vllm status
    [ "$status" -eq 0 ]
    run jq -c '[.installed, .running, .healthy, .models]' <<<"$output"
    [ "$output" = '[true,true,true,[]]' ]
}

@test "status lists every instance and exits 6 when one does not answer (test mode never does)" {
    vllm install
    vllm add-model a/one
    vllm status
    [ "$status" -eq 6 ]
    run jq -c '[.healthy, .models]' <<<"$output"
    [ "$output" = '[false,[{"name":"a/one","running":false,"healthy":false}]]' ]
}

# --- models ------------------------------------------------------------------------

@test "model actions need an installed engine" {
    vllm add-model a/b
    [ "$status" -eq 4 ]
    vllm list-models
    [ "$status" -eq 4 ]
    vllm remove-model a/b
    [ "$status" -eq 4 ]
}

@test "add-model writes the instance, records unit and port, and list-models reads them" {
    vllm install
    vllm add-model Qwen/Qwen2.5-0.5B-Instruct --max-model-len 4096
    [ "$status" -eq 0 ]
    f="$ENVDIR/qwen-qwen2-5-0-5b-instruct.env"
    [ -f "$f" ]
    grep -qx 'VLLM_MODEL=Qwen/Qwen2.5-0.5B-Instruct' "$f"
    grep -qx 'VLLM_PORT=8001' "$f"
    grep -qx 'VLLM_HOST=127.0.0.1' "$f"
    grep -qx 'VLLM_GPU_UTILIZATION=0.90' "$f"
    grep -qx 'VLLM_EXTRA_ARGS="--max-model-len 4096"' "$f"
    [[ "$stderr" == *"systemctl enable --now vllm@qwen-qwen2-5-0-5b-instruct.service"* ]]
    [ "$(state '.models[0] | [.name, .unit, .port, .exposed_via, (.linked_to | length), .options["gpu-memory-percent"], .options["max-model-len"]] | map(tostring) | join(",")')" = \
        "Qwen/Qwen2.5-0.5B-Instruct,vllm@qwen-qwen2-5-0-5b-instruct.service,8001,null,0,90,4096" ]
    vllm list-models
    [ "$status" -eq 0 ]
    run jq -r '.[0].name, .[0].port' <<<"$output"
    [ "${lines[0]}" = "Qwen/Qwen2.5-0.5B-Instruct" ]
    [ "${lines[1]}" = "8001" ]
}

@test "add-model of a model already served changes nothing" {
    vllm install
    vllm add-model a/one
    before="$(cat "$STATE/components/vllm.json")"
    vllm add-model a/one
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"already served"* ]]
    [ "$(cat "$STATE/components/vllm.json")" = "$before" ]
}

@test "each model gets the next free port from the base port, and the GPU memory is shared" {
    vllm install --base-port 8300
    vllm add-model a/one --gpu-memory-percent 40
    vllm add-model b/two --gpu-memory-percent 40
    [ "$status" -eq 0 ]
    [ "$(state '[.models[].port] | map(tostring) | join(",")')" = "8300,8301" ]
}

@test "urls holds one local address per model, and follows add-model and remove-model" {
    vllm install --base-port 8300
    [ "$(state '(.urls // []) | length')" = "0" ]
    vllm add-model a/one --gpu-memory-percent 40
    vllm add-model b/two --gpu-memory-percent 40
    [ "$(jq -c .urls "$STATE/components/vllm.json")" = '[{"url":"http://127.0.0.1:8300","scope":"local","model":"a/one"},{"url":"http://127.0.0.1:8301","scope":"local","model":"b/two"}]' ]
    vllm remove-model a/one
    [ "$(jq -c .urls "$STATE/components/vllm.json")" = '[{"url":"http://127.0.0.1:8301","scope":"local","model":"b/two"}]' ]
}

@test "add-model refuses a second model when the GPU memory would be over-committed (exit 4)" {
    vllm install
    vllm add-model a/one
    vllm add-model b/two
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"90% + 90%"* ]]
    [ "$(state '.models | length')" = "1" ]
    [ ! -e "$ENVDIR/b-two.env" ]
}

@test "add-model refuses two models with the same instance name" {
    vllm install
    vllm add-model a/one --gpu-memory-percent 40
    vllm add-model A-one --gpu-memory-percent 40
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"same instance name"* ]]
}

@test "add-model and remove-model --dry-run change nothing" {
    vllm install
    vllm add-model a/one --dry-run
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"would start vllm@a-one.service"* ]]
    [ "$(state '.models | length')" = "0" ]
    [ ! -e "$ENVDIR/a-one.env" ]
}

@test "remove-model stops and removes the instance, and forgets the model" {
    vllm install
    vllm add-model a/one
    vllm remove-model a/one
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"systemctl disable --now vllm@a-one.service"* ]]
    [ ! -e "$ENVDIR/a-one.env" ]
    [ "$(state '.models | length')" = "0" ]
    vllm remove-model a/one
    [ "$status" -eq 4 ]
}

@test "the wiring the CLI records on a model survives a reinstall" {
    vllm install
    vllm add-model a/one
    jq '.models[0].linked_to = ["librechat"] | .models[0].exposed_via = "nginx"' "$STATE/components/vllm.json" >"$BATS_TEST_TMPDIR/s.json"
    cp "$BATS_TEST_TMPDIR/s.json" "$STATE/components/vllm.json"
    vllm install --base-port 8500
    [ "$(state '.models[0].exposed_via')" = "nginx" ]
}

# --- uninstall ---------------------------------------------------------------------

@test "uninstall stops every instance and removes the unit, the instance files and the state" {
    vllm install
    vllm add-model a/one
    vllm uninstall
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"systemctl disable --now vllm@a-one.service"* ]]
    [ ! -e "$UNIT" ]
    [ ! -e "$ENVDIR" ]
    [ ! -e "$STATE/components/vllm.json" ]
    [ ! -e "$STATE/pending/vllm.json" ]
}

@test "uninstall keeps the model files unless --purge" {
    vllm install
    mkdir -p "$SYS/var/lib/vllm/huggingface"
    vllm uninstall
    [ -d "$SYS/var/lib/vllm" ]
    vllm install
    vllm uninstall --purge
    [ ! -d "$SYS/var/lib/vllm" ]
}

@test "uninstall of a component that is not installed exits 4" {
    vllm uninstall
    [ "$status" -eq 4 ]
}

@test "uninstall cleans a failed install left as a pending manifest" {
    mkdir -p "$STATE/pending" "$SYS/etc/systemd/system"
    printf '{"name":"vllm","type":"engine","files":["/etc/systemd/system/vllm@.service"],"units":[],"data_dirs":[]}\n' \
        >"$STATE/pending/vllm.json"
    : >"$UNIT"
    vllm uninstall
    [ "$status" -eq 0 ]
    [ ! -e "$UNIT" ]
    [ ! -e "$STATE/pending/vllm.json" ]
}

@test "uninstall is refused while another component requires vllm, unless --force" {
    vllm install
    bash -c "source '${BATS_TEST_DIRNAME}/../../install_scripts/lib/common.sh'; state_write librechat '{\"name\":\"librechat\",\"type\":\"chat-interface\",\"requires\":[\"vllm\"]}'"
    vllm uninstall
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"librechat requires vllm"* ]]
    vllm uninstall --force
    [ "$status" -eq 0 ]
}

# --- installing again and the options it does not repeat (docs/decision-reinstall-options.md) ---

@test "installing again warns about an option that goes back to its default, --keep-options keeps it" {
    vllm install --base-port 8200
    vllm install
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"[WARN] vllm: base-port was 8200 and goes back to its default"* ]]
    vllm install --base-port 8200
    vllm install --keep-options
    [ "$status" -eq 0 ]
    [[ "$stderr" != *"goes back"* ]]
    [ "$(state '.params["base-port"]')" = "8200" ]
    vllm install --keep-options --base-port 8300
    [ "$(state '.params["base-port"]')" = "8300" ]
}
