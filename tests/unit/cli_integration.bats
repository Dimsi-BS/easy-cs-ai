#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

# The command `integration` (docs/spec-cli.md#integrations, docs/decision-integration-command.md):
# the list read from vm_script/lib/integration-<name>.sh, the refusals (exit 2), the old form
# `<name> …` and the hand-over to integration_main. Against the FAKE integration of
# tests/unit/integration (the files of a place over a folder) and the fake `easy-cs-ai` that
# records `script`, `config validate` and `deliver`.

setup() {
    CLI="${BATS_TEST_DIRNAME}/../../package/bin/easy-cs-ai"
    REAL="${BATS_TEST_DIRNAME}/../../install_scripts"
    T="${BATS_TEST_DIRNAME}/integration"
    export EASY_CS_AI_HOME="$BATS_TEST_TMPDIR/home"
    export EASY_CS_AI_CHARSET=ascii EASY_CS_AI_WAIT_INTERVAL=0
    export EASY_CS_AI_KNOWN_HOSTS="$BATS_TEST_TMPDIR/known_hosts"
    export STUB_LOG="$BATS_TEST_TMPDIR/stub.log" FAKE_LOG="$BATS_TEST_TMPDIR/fake.log" FAKE_PLACE="$BATS_TEST_TMPDIR/place"
    unset EASY_CS_AI_BIN STUB_GEN
    mkdir -p "$EASY_CS_AI_HOME/vm_script/lib" "$FAKE_PLACE/vms" "$BATS_TEST_TMPDIR/work" "$BATS_TEST_TMPDIR/bin"
    ln -s "$REAL/lib" "$EASY_CS_AI_HOME/lib"
    cp "$BATS_TEST_DIRNAME/../../vm_script/lib/integration.sh" "$EASY_CS_AI_HOME/vm_script/lib/integration.sh"
    cp "$T/fake-place.sh" "$EASY_CS_AI_HOME/vm_script/lib/integration-fake.sh"
    cp "$T/easy-cs-ai" "$BATS_TEST_TMPDIR/bin/easy-cs-ai"
    chmod +x "$BATS_TEST_TMPDIR/bin/easy-cs-ai"
    export EASY_CS_AI_BIN="$BATS_TEST_TMPDIR/bin/easy-cs-ai"
    : >"$STUB_LOG"
    : >"$FAKE_LOG"
    cd "$BATS_TEST_TMPDIR/work"
    printf -- '-----BEGIN OPENSSH PRIVATE KEY-----\nKEY\n-----END OPENSSH PRIVATE KEY-----\n' >"$BATS_TEST_TMPDIR/id_key"
    chmod 600 "$BATS_TEST_TMPDIR/id_key"
    cat >cfg.json <<JSON
{ "schema_version": 2,
  "vms": [ { "name": "engine", "components": [ { "component": "engine/eng", "name": "eng" } ] } ] }
JSON
    cat >target.json <<JSON
{ "schema_version": 1, "topology": "chat-prod",
  "ssh": { "user": "ubuntu", "identity_file": "$BATS_TEST_TMPDIR/id_key" },
  "vms": { "engine": {} } }
JSON
}

has() { [[ "$1" == *"$2"* ]]; }

@test "integration lists the integrations shipped, one per line, and not the library itself" {
    cp "$EASY_CS_AI_HOME/vm_script/lib/integration-fake.sh" "$EASY_CS_AI_HOME/vm_script/lib/integration-other.sh"
    run --separate-stderr bash "$CLI" integration
    [ "$status" -eq 0 ]
    [ "$output" = $'fake\nother' ]
}

@test "a new integration file is found with no change of the CLI" {
    run --separate-stderr bash "$CLI" integration
    [ "$output" = fake ]
    cp "$EASY_CS_AI_HOME/vm_script/lib/integration-fake.sh" "$EASY_CS_AI_HOME/vm_script/lib/integration-proxmox.sh"
    run --separate-stderr bash "$CLI" integration
    has "$output" proxmox
}

@test "integration alone has no JSON form: --json is exit 2, before or after, and points to catalog" {
    run --separate-stderr bash "$CLI" --json integration
    [ "$status" -eq 2 ]
    has "$stderr" "--json goes after the command"
    run --separate-stderr bash "$CLI" integration --json
    [ "$status" -eq 2 ]
    has "$stderr" "not available with --json"
}

@test "integration with an unknown name is exit 2 and lists the valid ones" {
    run --separate-stderr bash "$CLI" integration nope plan
    [ "$status" -eq 2 ]
    has "$stderr" "unknown integration 'nope'"
    has "$stderr" "integrations: fake"
}

@test "integration <name> with a word that is not a verb is exit 2 and lists the four verbs" {
    run --separate-stderr bash "$CLI" integration fake explode cfg.json
    [ "$status" -eq 2 ]
    has "$stderr" "unknown verb 'explode'"
    has "$stderr" "plan apply status destroy"
}

@test "integration <name> with no verb prints the help of the integration, exit 0, nothing run" {
    run --separate-stderr bash "$CLI" integration fake
    [ "$status" -eq 0 ]
    has "$output" "Usage: fake <plan|apply|status|destroy>"
    has "$output" "--target"
    [ ! -s "$FAKE_LOG" ]
}

@test "the old form is not a command: kvm … is exit 2 and the hint says integration" {
    cp "$EASY_CS_AI_HOME/vm_script/lib/integration-fake.sh" "$EASY_CS_AI_HOME/vm_script/lib/integration-kvm.sh"
    run --separate-stderr bash "$CLI" kvm apply cfg.json
    [ "$status" -eq 2 ]
    has "$stderr" "unknown command 'kvm'"
    has "$stderr" "easy-cs-ai integration kvm"
}

@test "a word that is neither a command nor an integration keeps the usual hint" {
    run --separate-stderr bash "$CLI" kvm apply
    [ "$status" -eq 2 ]
    has "$stderr" "run: easy-cs-ai help"
}

@test "integration <name> plan hands over to the library: the checks are run, nothing is created" {
    run --separate-stderr bash "$CLI" integration fake plan cfg.json --target target.json
    [ "$status" -eq 0 ]
    has "$output" "the hypervisor answers"
    grep -q '^check' "$FAKE_LOG"
    ! grep -q '^create' "$FAKE_LOG"
}

@test "the exit code of the library is the one of the command (a failed check)" {
    FAKE_CHECK_FAIL=4 run --separate-stderr bash "$CLI" integration fake plan cfg.json --target target.json
    [ "$status" -eq 4 ]
}

@test "the library usage errors are exit 2 (no target)" {
    run --separate-stderr bash "$CLI" integration fake plan cfg.json
    [ "$status" -eq 2 ]
    has "$stderr" "--target"
}

@test "--json before the command is refused, nothing run" {
    run --separate-stderr bash "$CLI" --json integration fake plan cfg.json --target target.json
    [ "$status" -eq 2 ]
    has "$stderr" "--json goes after the command"
    [ ! -s "$FAKE_LOG" ]
}

@test "--json after the verb is read by the library too" {
    run --separate-stderr bash "$CLI" integration fake plan cfg.json --target target.json --json
    [ "$status" -eq 0 ]
    [ "$(jq -r .topology <<<"$output")" = chat-prod ]
}

@test "apply --create-only creates the VMs of the configuration in the place" {
    run --separate-stderr bash "$CLI" integration fake apply cfg.json --target target.json --yes --create-only
    [ "$status" -eq 0 ]
    [ -d "$FAKE_PLACE/vms/ecsai-chat-prod-engine" ]
}

@test "the help lists integration in the tree of the commands" {
    run --separate-stderr bash "$CLI" help
    has "$output" "integration [<name> [plan|apply|status|destroy"
}
