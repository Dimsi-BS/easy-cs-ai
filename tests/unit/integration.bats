#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

# The common library of the integrations (vm_script/lib/integration.sh), docs/spec-integration-commands.md:
# target file, generation, plan, apply (create, mark, deliver, mark), status, destroy, --json, exit codes.
# Against a FAKE integration (tests/unit/integration/fake-place.sh: the functions of a place over a
# folder) and a fake `easy-cs-ai` on the PATH (script, config validate, deliver) that records its
# arguments and answers a programmable --json. Nothing of kvm or cloudstack is involved.

setup() {
    T="${BATS_TEST_DIRNAME}/integration"
    DRIVER="$T/driver.sh"
    export STUB_LOG="$BATS_TEST_TMPDIR/stub.log" FAKE_LOG="$BATS_TEST_TMPDIR/fake.log" FAKE_PLACE="$BATS_TEST_TMPDIR/place"
    export EASY_CS_AI_KNOWN_HOSTS="$BATS_TEST_TMPDIR/known_hosts"
    export XDG_STATE_HOME="$BATS_TEST_TMPDIR/state"
    export EASY_CS_AI_WAIT_INTERVAL=0 EASY_CS_AI_CHARSET=ascii
    unset STUB_UNREACHABLE_P1 STUB_UNREACHABLE_P2 STUB_GEN STUB_SCRIPT_RC STUB_HOSTS_RC DRIVER_SCRIPT_ARGS STUB_FAIL_P1 STUB_FAIL_P2 STUB_BLOCK_P1 STUB_BLOCK_P2 STUB_DELIVER_RAW STUB_DELIVER_RC
    unset FAKE_CHECK_FAIL FAKE_FAIL_CREATE FAKE_FAIL_MARK FAKE_NO_ADDRESS FAKE_FAIL_DESTROY EASY_CS_AI_BIN
    mkdir -p "$BATS_TEST_TMPDIR/bin" "$FAKE_PLACE/vms" "$BATS_TEST_TMPDIR/work"
    cp "$T/easy-cs-ai" "$BATS_TEST_TMPDIR/bin/easy-cs-ai"
    chmod +x "$BATS_TEST_TMPDIR/bin/easy-cs-ai"
    export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
    : >"$STUB_LOG"
    : >"$FAKE_LOG"
    cd "$BATS_TEST_TMPDIR/work"
    printf -- '-----BEGIN OPENSSH PRIVATE KEY-----\nSECRETKEYCONTENT\n-----END OPENSSH PRIVATE KEY-----\n' >"$BATS_TEST_TMPDIR/id_key"
    chmod 600 "$BATS_TEST_TMPDIR/id_key"
    CFG="$BATS_TEST_TMPDIR/cfg.json"
    TARGET="$BATS_TEST_TMPDIR/target.json"
    two_vm_config "$CFG"
    write_target
}

two_vm_config() {
    cat >"$1" <<JSON
{ "schema_version": 2,
  "vms": [ { "name": "engine", "components": [ { "component": "engine/eng", "name": "eng", "models": [ { "model": "m1", "name": "m1" } ] } ] },
           { "name": "web", "components": [ { "component": "chat-interface/chat", "name": "chat" } ] } ],
  "links": [ { "model": { "vm_ref": "engine", "component_ref": "eng", "model_ref": "m1" },
               "chat_interface": { "vm_ref": "web", "component_ref": "chat" } } ] }
JSON
}

# write_target [<jq filter applied to the default target>]
write_target() {
    jq "${1:-.}" >"$TARGET" <<JSON
{ "schema_version": 1, "topology": "chat-prod",
  "ssh": { "user": "ubuntu", "identity_file": "$BATS_TEST_TMPDIR/id_key" },
  "vm_defaults": { "cpus": 2 },
  "vms": { "engine": { "cpus": 4 }, "web": {} } }
JSON
}

# drive <verb> [args…]: the target and the configuration are given.
drive() {
    local verb="$1"
    shift
    run --separate-stderr bash "$DRIVER" "$verb" "$CFG" --target "$TARGET" "$@"
}

# yes_drive <verb> [args…]: with --yes.
yes_drive() {
    local verb="$1"
    shift
    drive "$verb" --yes "$@"
}

fake_calls() { grep -c "^$1" "$FAKE_LOG" || true; }
stub_calls() { grep -c "^$1" "$STUB_LOG" || true; }
writes() { grep -cE '^(create|mark_write|destroy) ' "$FAKE_LOG" || true; }
# a VM that exists in the place, marked as the library marks it
seed() { # <vm> [<phase1-generation> [<phase2-generation>]]
    local d="$FAKE_PLACE/vms/ecsai-chat-prod-$1"
    mkdir -p "$d"
    printf 'running\n' >"$d/state"
    printf '10.0.0.%s\n' "$((RANDOM % 200 + 1))" >"$d/address"
    printf 'topology=chat-prod\nvm=%s\nversion=0.1.0\n' "$1" >"$d/marks"
    [[ -z "${2:-}" ]] || printf 'phase1=%s\n' "$2" >>"$d/marks"
    [[ -z "${3:-}" ]] || printf 'phase2=%s\n' "$3" >>"$d/marks"
}
mark() { sed -n "s/^$2=//p" "$FAKE_PLACE/vms/ecsai-chat-prod-$1/marks"; }
# gdir: the folder of the last generation written here
gdir() { ls -d "$PWD"/easy-cs-ai-* | tail -1; }

# fake_gen <id>: a folder of a generation in the current folder, with the scripts the fake `script` writes
fake_gen() {
    mkdir -p "$1"
    printf "PACKAGE_VERSION='0.1.0'\n" >"$1/easy-cs-ai-1-install-engine.sh"
    printf "PACKAGE_VERSION='0.1.0'\n" >"$1/easy-cs-ai-1-install-web.sh"
    printf 'link\n' >"$1/easy-cs-ai-2-link-web.sh"
}

# --- the size: the resources of the configuration, the target wins ------------------------------

@test "the entry given to create holds the resources of the VM over the vm_defaults, the entry of the VM over both, field by field" {
    jq '.vms[0].resources = {vcpus: 8, memory_mb: 16384, disk_gb: 60, bogus: 1}' "$CFG" >"$CFG.2" && mv "$CFG.2" "$CFG"
    write_target '.vms.engine.memory_mb = 8192 | .vm_defaults.disk_gb = 40 | .vm_defaults.gpu_memory_gb = 4'
    yes_drive apply --create-only
    [ "$status" -eq 0 ]
    [ "$(sed -n 's/^entry engine //p' "$FAKE_LOG" | jq -c '{vcpus, memory_mb, disk_gb, bogus}')" = '{"vcpus":8,"memory_mb":8192,"disk_gb":60,"bogus":null}' ]
    [ "$(sed -n 's/^entry engine //p' "$FAKE_LOG" | jq -c '.gpu_memory_gb')" = 4 ]
    # a VM with no resources gets only what the target gives
    [ "$(sed -n 's/^entry web //p' "$FAKE_LOG" | jq -c '{vcpus, memory_mb, disk_gb}')" = '{"vcpus":null,"memory_mb":null,"disk_gb":40}' ]
}

# --- the target file ------------------------------------------------------------------------

@test "a VM is named <prefix>-<topology>-<vm>, the prefix ecsai by default" {
    yes_drive apply
    [ "$status" -eq 0 ]
    [ -d "$FAKE_PLACE/vms/ecsai-chat-prod-engine" ]
    [ -d "$FAKE_PLACE/vms/ecsai-chat-prod-web" ]
}

@test "name_prefix is configurable, and an empty one turns the prefix off; the marks hold the names of the configuration" {
    write_target '. + {name_prefix: "lab"}'
    yes_drive apply --create-only
    [ -d "$FAKE_PLACE/vms/lab-chat-prod-engine" ]
    [ "$(sed -n 's/^vm=//p' "$FAKE_PLACE/vms/lab-chat-prod-engine/marks")" = engine ]
    rm -rf "$FAKE_PLACE/vms"/*
    write_target '. + {name_prefix: ""}'
    yes_drive apply --create-only
    [ -d "$FAKE_PLACE/vms/chat-prod-engine" ]
}

@test "a name over 63 characters, or a prefix with a bad character, is exit 2 before anything is created" {
    write_target ". + {name_prefix: \"$(printf 'p%.0s' {1..50})\"}"
    drive plan
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"63"* ]]
    write_target '. + {name_prefix: "a_b"}'
    yes_drive apply
    [ "$status" -eq 2 ]
    [ "$(writes)" -eq 0 ]
}

@test "the name of exactly 63 characters is accepted, 64 is not" {
    # <prefix>-<topology>-engine: 'ecsai-' (6) + topology + '-engine' (7) = 63 for a topology of 50
    write_target ". + {topology: \"$(printf 't%.0s' {1..50})\"}"
    drive plan
    [ "$status" -eq 0 ]
    write_target ". + {topology: \"$(printf 't%.0s' {1..51})\"}"
    drive plan
    [ "$status" -eq 2 ]
}

@test "a missing entry of the configuration in vms is exit 2, an unknown entry a warning" {
    write_target 'del(.vms.web)'
    drive plan
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"web"* ]]
    write_target '.vms.ghost = {}'
    drive plan
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"ghost"* ]]
}

@test "vm_defaults cannot give an address or a fingerprint" {
    write_target '.vm_defaults.address = "10.0.0.9"'
    drive plan
    [ "$status" -eq 2 ]
    write_target '.vm_defaults.host_key_fingerprint = "SHA256:Zk3mQ0o1l5q8n2X7r9tVbYd4cHjUeWfA6sLpGxN1iR0"'
    drive plan
    [ "$status" -eq 2 ]
}

@test "a target that still has defaults is refused, the message names vm_defaults" {
    write_target '.defaults = .vm_defaults | del(.vm_defaults)'
    drive plan
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"vm_defaults"* ]]
}

@test "a malformed fingerprint is exit 2 before anything is created" {
    write_target '.vms.web.host_key_fingerprint = "MD5:aa:bb"'
    yes_drive apply
    [ "$status" -eq 2 ]
    [ "$(writes)" -eq 0 ]
}

@test "a credential in the target is refused (exit 2) wherever it is, not ignored" {
    local k
    for k in apikey secretkey password token secret ApiKey; do
        write_target ".vms.web.nested = {\"$k\": \"hunter2\"}"
        drive plan
        [ "$status" -eq 2 ]
        [[ "$stderr" == *"credential"* ]]
        [[ "$stderr$output" != *hunter2* ]]
    done
}

@test "an identity_file that holds a private key instead of a path is refused" {
    write_target '.ssh.identity_file = "-----BEGIN OPENSSH PRIVATE KEY-----\nabc\n-----END OPENSSH PRIVATE KEY-----"'
    drive plan
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"path"* ]]
    [[ "$stderr$output" != *abc* ]]
}

@test "identity_file: a relative path is relative to the target file, a missing key is refused before any write" {
    write_target '.ssh.identity_file = "nokey"'
    yes_drive apply
    [ "$status" -eq 4 ]
    [[ "$output" == *"nokey"* ]]
    [ "$(writes)" -eq 0 ]
    cp "$BATS_TEST_TMPDIR/id_key" "$BATS_TEST_TMPDIR/nokey"
    drive plan
    [ "$status" -eq 0 ]
}

@test "the target must be schema_version 1 JSON with a topology and an ssh section" {
    printf 'not json' >"$TARGET"
    drive plan
    [ "$status" -eq 2 ]
    write_target '.schema_version = 2'
    drive plan
    [ "$status" -eq 2 ]
    write_target 'del(.topology)'
    drive plan
    [ "$status" -eq 2 ]
    write_target 'del(.ssh.user)'
    drive plan
    [ "$status" -eq 2 ]
}

# --- plan -------------------------------------------------------------------------------------

@test "plan lists the checks and, per VM, exactly what it would create and run, and changes nothing" {
    drive plan
    [ "$status" -eq 0 ]
    [[ "$output" == *"the hypervisor answers"* ]]
    [[ "$output" == *"engine (ecsai-chat-prod-engine): missing"*"create: to do, phase 1: to do, phase 2: -"* ]]
    [[ "$output" == *"web (ecsai-chat-prod-web): missing"*"create: to do, phase 1: to do, phase 2: to do"* ]]
    [[ "$output" == *"open port 22"* ]]
    [ "$(writes)" -eq 0 ]
    [ "$(stub_calls 'deliver .*--phase')" -eq 0 ]
    [ -z "$(ls "$BATS_TEST_TMPDIR/work")" ]
}

@test "plan shows what exists as done and does not list it again to create" {
    seed engine easy-cs-ai-20261211-100001
    fake_gen easy-cs-ai-20261211-100001
    drive plan
    [ "$status" -eq 0 ]
    [[ "$output" == *"engine (ecsai-chat-prod-engine): running"*"create: done, phase 1: done"* ]]
    [[ "$output" == *"web (ecsai-chat-prod-web): missing"*"create: to do"* ]]
}

@test "plan resumes the most recent incomplete generation named by the marks, from its folder, and says so" {
    STUB_FAIL_P1=web yes_drive apply
    g="$(basename "$(gdir)")"
    drive plan
    [ "$status" -eq 0 ]
    [[ "$output" == *"Generation: resume $g"* ]]
    [[ "$output" == *"engine (ecsai-chat-prod-engine): running"*"phase 1: done"* ]]
    drive plan --json
    jq -e --arg g "$g" '.generation.id == $g and .generation.action == "resume"' <<<"$output"
    [ "$(ls -d easy-cs-ai-* | wc -l)" -eq 1 ]
}

@test "plan with nothing run, or everything complete, is a new generation, in a temporary folder" {
    drive plan
    [[ "$output" == *"Generation: new generation"* ]]
    [ -z "$(ls "$BATS_TEST_TMPDIR/work")" ]
    yes_drive apply
    drive plan --json
    jq -e '.generation.action == "new"' <<<"$output"
    [ "$(ls -d easy-cs-ai-* | wc -l)" -eq 1 ]
}

@test "the incomplete generation is not resumed when the scripts of the configuration changed: a new one, the old folder untouched" {
    STUB_FAIL_P1=web yes_drive apply
    old="$(basename "$(gdir)")"
    printf 'something else\n' >>"$old/easy-cs-ai-1-install-engine.sh"
    yes_drive apply
    [ "$status" -eq 0 ]
    [ "$(ls -d easy-cs-ai-* | wc -l)" -eq 2 ]
    [[ "$output" == *"differ from those of the incomplete generation $old"* ]]
    [ "$(mark engine phase1)" != "$old" ]
    grep -q 'something else' "$old/easy-cs-ai-1-install-engine.sh"
}

@test "an incomplete generation whose folder is not found is exit 4 with its identifier, and nothing is created" {
    seed engine easy-cs-ai-20261211-100001
    yes_drive apply
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"easy-cs-ai-20261211-100001"*"$PWD"* ]]
    [ "$(writes)" -eq 0 ]
    [ "$(stub_calls 'script ')" -eq 0 ]
}

@test "--generation is not an option of plan and apply: they find it from the marks" {
    drive plan --generation "$BATS_TEST_TMPDIR/g1"
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"marks"* ]]
    yes_drive apply --generation "$BATS_TEST_TMPDIR/g1"
    [ "$status" -eq 2 ]
}

@test "the hosts document is checked by deliver (its validator) before anything is created" {
    STUB_HOSTS_RC=2 yes_drive apply
    [ "$status" -eq 2 ]
    [ "$(writes)" -eq 0 ]
    grep -q 'deliver .*--dry-run' "$STUB_LOG"
}

# --- refusals before any write ------------------------------------------------------------

@test "a reference of the place that is not found is refused before any write, with the code of the check" {
    FAKE_CHECK_FAIL=4 yes_drive apply
    [ "$status" -eq 4 ]
    [[ "$output" == *"FAIL"*"network"* ]]
    [ "$(writes)" -eq 0 ]
    [ -z "$(ls "$BATS_TEST_TMPDIR/work")" ]
}

@test "a place that is unreachable is exit 5, an ambiguous reference exit 2" {
    FAKE_CHECK_FAIL=5 yes_drive apply
    [ "$status" -eq 5 ]
    FAKE_CHECK_FAIL=2 yes_drive apply
    [ "$status" -eq 2 ]
    [ "$(writes)" -eq 0 ]
}

@test "a missing tool (the command easy-cs-ai) is refused before any write" {
    EASY_CS_AI_BIN=no-such-command-ecsai yes_drive apply
    [ "$status" -eq 4 ]
    [ "$(writes)" -eq 0 ]
}

@test "a resource of that name without the mark is not ours: exit 2, nothing created, nothing touched" {
    mkdir -p "$FAKE_PLACE/vms/ecsai-chat-prod-engine"
    echo mine >"$FAKE_PLACE/vms/ecsai-chat-prod-engine/data"
    yes_drive apply
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"not ours"* ]]
    [ "$(writes)" -eq 0 ]
    [ "$(cat "$FAKE_PLACE/vms/ecsai-chat-prod-engine/data")" = mine ]
    [ ! -e "$FAKE_PLACE/vms/ecsai-chat-prod-engine/marks" ]
}

@test "a resource marked for another topology is not ours either" {
    mkdir -p "$FAKE_PLACE/vms/ecsai-chat-prod-engine"
    printf 'topology=other\nvm=engine\n' >"$FAKE_PLACE/vms/ecsai-chat-prod-engine/marks"
    yes_drive apply
    [ "$status" -eq 2 ]
    [ "$(writes)" -eq 0 ]
}

# --- apply ------------------------------------------------------------------------------------

@test "nothing changes before the confirmation: declined, no create, no mark, no deliver" {
    run --separate-stderr bash -c "echo n | bash '$DRIVER' apply '$CFG' --target '$TARGET'"
    [ "$status" -eq 1 ]
    [ "$(writes)" -eq 0 ]
    [ "$(stub_calls 'deliver .*--phase')" -eq 0 ]
    [[ "$output" == *"create: to do"* ]]
    run --separate-stderr bash -c "bash '$DRIVER' apply '$CFG' --target '$TARGET' </dev/null"
    [ "$status" -eq 1 ]
    [ "$(writes)" -eq 0 ]
}

@test "a yes on the input confirms" {
    run --separate-stderr bash -c "echo y | bash '$DRIVER' apply '$CFG' --target '$TARGET'"
    [ "$status" -eq 0 ]
    [ "$(fake_calls 'create ')" -eq 2 ]
}

@test "apply creates the VMs in the order of the configuration, marks them, runs phase 1 then phase 2 through deliver" {
    yes_drive apply
    [ "$status" -eq 0 ]
    [ "$(grep '^create ' "$FAKE_LOG" | awk '{print $2}' | paste -sd,)" = engine,web ]
    [ "$(mark engine topology)" = chat-prod ]
    [ "$(mark engine vm)" = engine ]
    [ "$(mark engine version)" = 0.1.0 ]
    g="$(basename "$(gdir)")"
    [ "$(mark engine phase1)" = "$g" ]
    [ "$(mark web phase1)" = "$g" ]
    [ "$(mark web phase2)" = "$g" ]
    [ -z "$(mark engine phase2)" ]
    grep -q -- "deliver $CFG --hosts .* --generation $PWD/$g --phase 1 .*--yes --json --only engine --only web" "$STUB_LOG"
    grep -q -- "--phase 2 .*--yes --json --only web" "$STUB_LOG"
    [ "$(stub_calls 'deliver .*--phase 1')" -eq 1 ]
    [ "$(stub_calls 'deliver .*--phase 2')" -eq 1 ]
    [[ "$output" == *"Done"* ]]
}

@test "the entry given to the creation is the vm_defaults overridden by the VM's own fields" {
    yes_drive apply
    grep -q '^entry engine {"cpus":4}' "$FAKE_LOG"
    grep -q '^entry web {"cpus":2}' "$FAKE_LOG"
}

@test "the hosts document: ssh section, address the place reports, ssh_port and fingerprint of the target" {
    write_target '.vms.web.ssh_port = 2222 | .vms.web.host_key_fingerprint = "SHA256:Zk3mQ0o1l5q8n2X7r9tVbYd4cHjUeWfA6sLpGxN1iR0" | .ssh.port = 22'
    yes_drive apply
    [ "$status" -eq 0 ]
    h="$STUB_LOG.hosts.1"
    [ "$(jq -r .schema_version "$h")" = 1 ]
    [ "$(jq -r .ssh.user "$h")" = ubuntu ]
    [ "$(jq -r .ssh.identity_file "$h")" = "$BATS_TEST_TMPDIR/id_key" ]
    [ "$(jq -r .vms.web.ssh_port "$h")" = 2222 ]
    [ "$(jq -r .vms.web.host_key_fingerprint "$h")" = "SHA256:Zk3mQ0o1l5q8n2X7r9tVbYd4cHjUeWfA6sLpGxN1iR0" ]
    [ "$(jq -r .vms.engine.address "$h")" = "$(cat "$FAKE_PLACE/vms/ecsai-chat-prod-engine/address")" ]
    # only the path of the key, never its content
    ! grep -q SECRETKEYCONTENT "$h"
}

@test "an address of the target wins over the one the place reports" {
    write_target '.vms.engine.address = "198.51.100.7"'
    yes_drive apply
    [ "$(jq -r .vms.engine.address "$STUB_LOG.hosts.1")" = 198.51.100.7 ]
}

@test "an apply of a complete generation is a new generation (nothing is resumed), a resume of an incomplete one is idempotent" {
    STUB_FAIL_P2=web yes_drive apply
    g="$(gdir)"
    : >"$FAKE_LOG"
    : >"$STUB_LOG"
    unset STUB_FAIL_P2
    yes_drive apply
    [ "$status" -eq 0 ]
    [ "$(ls -d easy-cs-ai-* | wc -l)" -eq 1 ]
    [ "$(writes)" -eq 1 ]
    [ "$(stub_calls 'deliver .*--phase 1')" -eq 0 ]
    : >"$STUB_LOG"
    yes_drive apply
    [ "$(ls -d easy-cs-ai-* | wc -l)" -eq 2 ]
    [ "$(stub_calls 'deliver .*--phase 1')" -eq 1 ]
}

@test "a new generation runs the new scripts: the marks of the old one do not count (update path)" {
    yes_drive apply
    : >"$FAKE_LOG"
    : >"$STUB_LOG"
    yes_drive apply
    [ "$status" -eq 0 ]
    [ "$(fake_calls 'create ')" -eq 0 ]
    [ "$(stub_calls 'deliver .*--phase 1')" -eq 1 ]
    [ "$(mark engine phase1)" = "$(basename "$(gdir)")" ]
}

@test "--create-only creates and marks the VMs and runs nothing on them" {
    yes_drive apply --create-only
    [ "$status" -eq 0 ]
    [ "$(fake_calls 'create ')" -eq 2 ]
    [ "$(mark engine topology)" = chat-prod ]
    [ -z "$(mark engine phase1)" ]
    [ "$(stub_calls 'deliver .*--phase')" -eq 0 ]
}

@test "plan, then apply, run the generation plan showed" {
    STUB_FAIL_P1=web yes_drive apply
    g="$(gdir)"
    drive plan
    [[ "$output" == *"resume $(basename "$g")"* ]]
    yes_drive apply
    [ "$(ls -d easy-cs-ai-* | wc -l)" -eq 1 ]
    [ "$(mark web phase1)" = "$(basename "$g")" ]
    [ "$(mark engine phase1)" = "$(basename "$g")" ]
}

@test "apply --dry-run is the plan: nothing is written" {
    yes_drive apply --dry-run
    [ "$status" -eq 0 ]
    [ "$(writes)" -eq 0 ]
    [ "$(stub_calls 'deliver .*--phase')" -eq 0 ]
}

# --- a failure at each step, and the resume ---------------------------------------------------

@test "a creation that fails does not stop the others; its phases are blocked; exit 1; nothing is removed" {
    FAKE_FAIL_CREATE=engine yes_drive apply
    [ "$status" -eq 1 ]
    [ -d "$FAKE_PLACE/vms/ecsai-chat-prod-web" ]
    [ ! -d "$FAKE_PLACE/vms/ecsai-chat-prod-engine" ]
    [ "$(fake_calls destroy)" -eq 0 ]
    [ -n "$(mark web phase1)" ]
    [ -z "$(mark web phase2)" ]
    [[ "$stderr" == *"resume with: "* && "$stderr" != *"--generation"* ]]
}

@test "the resume after a failed creation creates only the missing VM and runs only the missing phases" {
    FAKE_FAIL_CREATE=engine yes_drive apply
    g="$(gdir)"
    : >"$FAKE_LOG"
    : >"$STUB_LOG"
    unset FAKE_FAIL_CREATE
    yes_drive apply
    [ "$status" -eq 0 ]
    [ "$(grep '^create ' "$FAKE_LOG" | awk '{print $2}')" = engine ]
    grep -q -- '--phase 1 .*--only engine$' "$STUB_LOG"
    ! grep -q -- '--phase 1 .*--only web' "$STUB_LOG"
    grep -q -- '--phase 2 .*--only web' "$STUB_LOG"
    [ "$(mark web phase2)" = "$(basename "$g")" ]
}

@test "a phase 1 that fails on a VM: no mark, the others go on, the phase 2 that waits for it is blocked (exit 4: a precondition)" {
    STUB_FAIL_P1=engine yes_drive apply
    [ "$status" -eq 4 ]
    [ -z "$(mark engine phase1)" ]
    [ -n "$(mark web phase1)" ]
    [ -z "$(mark web phase2)" ]
    [ "$(stub_calls 'deliver .*--phase 2')" -eq 0 ]
    [ "$(fake_calls destroy)" -eq 0 ]
    [[ "$output" == *"exit 7"* ]]
}

@test "the resume after a failed phase 1 runs phase 1 on that VM only, then phase 2" {
    STUB_FAIL_P1=engine yes_drive apply
    g="$(gdir)"
    : >"$STUB_LOG"
    : >"$FAKE_LOG"
    unset STUB_FAIL_P1
    yes_drive apply
    [ "$status" -eq 0 ]
    [ "$(fake_calls 'create ')" -eq 0 ]
    grep -q -- '--phase 1 .*--only engine$' "$STUB_LOG"
    ! grep -q -- '--phase 1 .*--only web' "$STUB_LOG"
    [ "$(mark web phase2)" = "$(basename "$g")" ]
}

@test "a phase 2 that fails: phase 1 marks stay, no phase 2 mark, resume runs phase 2 only" {
    STUB_FAIL_P2=web yes_drive apply
    [ "$status" -eq 1 ]
    [ -n "$(mark web phase1)" ]
    [ -z "$(mark web phase2)" ]
    g="$(gdir)"
    : >"$STUB_LOG"
    unset STUB_FAIL_P2
    yes_drive apply
    [ "$status" -eq 0 ]
    [ "$(stub_calls 'deliver .*--phase 1')" -eq 0 ]
    [ "$(stub_calls 'deliver .*--phase 2')" -eq 1 ]
}

@test "a mark that cannot be written is reported and does not fail the VM: the phase runs again next time" {
    FAKE_FAIL_MARK=phase1 yes_drive apply
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"phase1"*"could not be written"* ]]
    [ -z "$(mark engine phase1)" ]
    g="$(gdir)"
    : >"$STUB_LOG"
    unset FAKE_FAIL_MARK
    yes_drive apply
    [ "$(stub_calls 'deliver .*--phase 1')" -eq 1 ]
    [ "$(mark engine phase1)" = "$(basename "$g")" ]
}

@test "a VM with no address after the wait is blocked (exit 4), the others go on" {
    FAKE_NO_ADDRESS=engine yes_drive apply --timeout-s 0
    [ "$status" -eq 4 ]
    [ -z "$(mark engine phase1)" ]
    [ -n "$(mark web phase1)" ]
    [[ "$output" == *"no address"* ]]
    # left out of --only, but in the hosts document with a placeholder: deliver wants every VM of the
    # configuration in it (it exits 2 for the VM that is missing, and delivers nothing)
    [ "$(jq -r '.vms.engine.address' "$STUB_LOG.hosts.1")" = 192.0.2.1 ]
    ! grep -q -- '--only engine' "$STUB_LOG"
}

@test "a phase 2 alone (the phase 1 done by an earlier run) puts the address of the engine VM in the hosts document" {
    yes_drive apply --create-only
    for v in engine web; do printf 'phase1=%s\n' "$(gdir | xargs basename)" >>"$FAKE_PLACE/vms/ecsai-chat-prod-$v/marks"; done
    : >"$STUB_LOG"
    yes_drive apply
    [ "$status" -eq 0 ]
    [ "$(stub_calls 'deliver .*--phase 1')" -eq 0 ]
    [ "$(jq -r .vms.engine.address "$STUB_LOG.hosts.2")" = "$(cat "$FAKE_PLACE/vms/ecsai-chat-prod-engine/address")" ]
    [ -n "$(mark web phase2)" ]
}

@test "a phase 2 whose engine VM has no address any more is blocked, not sent to deliver with a placeholder to wait on" {
    yes_drive apply --create-only
    for v in engine web; do printf 'phase1=%s\n' "$(gdir | xargs basename)" >>"$FAKE_PLACE/vms/ecsai-chat-prod-$v/marks"; done
    : >"$STUB_LOG"
    FAKE_NO_ADDRESS=engine yes_drive apply
    [ "$status" -eq 4 ]
    [ "$(stub_calls 'deliver .*--phase')" -eq 0 ]
    [ -z "$(mark web phase2)" ]
    [[ "$stderr$output" == *"has no address"* ]]
}

@test "the configuration is validated by script and deliver: the library never runs config validate, and the errors of script are shown" {
    STUB_SCRIPT_RC=2 drive plan
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"unknown engine"* ]]
    yes_drive apply
    [ "$status" -eq 0 ]
    ! grep -q '^config' "$STUB_LOG"
}

@test "what deliver refuses of the hosts document is shown: its message and its problems, exit 2, nothing created" {
    write_target '.vms.web.ssh_port = "2222"'
    yes_drive apply
    [ "$status" -eq 2 ]
    [ "$(writes)" -eq 0 ]
    [[ "$stderr" == *"vms.web.ssh_port must be a port number"* ]]
    [[ "$stderr" == *"the hosts document is not valid"* ]]
}

@test "a refusal of deliver at the run is the cause of the phase of each VM, not a mere 'nothing reported'" {
    STUB_DELIVER_RAW='{"schema_version":1,"command":"deliver","ok":false,"exit":2,"message":"the hosts document is not valid (see above)"}' STUB_DELIVER_RC=2 yes_drive apply --json
    [ "$status" -eq 2 ]
    jq -e '.vms[0].causes.phase1 | contains("the hosts document is not valid")' <<<"$output"
}

@test "the exit code is that of the most serious problem: a creation that fails (1) and a VM with no address (4) give 4" {
    FAKE_FAIL_CREATE=web FAKE_NO_ADDRESS=engine yes_drive apply --timeout-s 0
    [ "$status" -eq 4 ]
}

@test "the exit code of deliver is mapped as it is when it reports nothing usable" {
    STUB_DELIVER_RAW='not json' STUB_DELIVER_RC=4 yes_drive apply
    [ "$status" -eq 4 ]
    [ -z "$(mark engine phase1)" ]
    STUB_DELIVER_RAW='not json' STUB_DELIVER_RC=5 yes_drive apply
    [ "$status" -eq 5 ]
}

@test "a VM that deliver reports unreachable is failed with its code 4 and no mark; a script failure stays 1" {
    STUB_UNREACHABLE_P1=engine yes_drive apply --json
    [ "$status" -eq 4 ]
    jq -e '.vms[0].steps.phase1 == "failed" and .vms[0].failures[0].exit_code == 4 and (.vms[0].causes.phase1 | startswith("unreachable"))' <<<"$output"
    [ -z "$(mark engine phase1)" ]
    [ -n "$(mark web phase1)" ]
}

@test "a created VM whose marks cannot be written is reported and never adopted" {
    FAKE_FAIL_MARK=topology yes_drive apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"never adopted"* ]]
    [ "$(stub_calls 'deliver .*--phase')" -eq 0 ]
    # the next run finds a resource of that name that is not ours: exit 2
    unset FAKE_FAIL_MARK
    yes_drive apply
    [ "$status" -eq 2 ]
}

# --- no secret ----------------------------------------------------------------------------------

@test "no secret in the plan, the logs, the marks or the documents" {
    yes_drive apply --json
    [ "$status" -eq 0 ]
    all="$output$stderr$(cat "$FAKE_PLACE"/vms/*/marks "$FAKE_LOG" "$STUB_LOG")"
    [[ "$all" != *SECRETKEYCONTENT* ]]
    [[ "$all" != *"PRIVATE KEY"* ]]
}

# --- status -------------------------------------------------------------------------------------

@test "status lists the VMs, the missing ones and the progress marks, and changes nothing" {
    seed engine easy-cs-ai-20261211-100001
    drive status
    [ "$status" -eq 0 ]
    [[ "$output" == *"engine (ecsai-chat-prod-engine): running"*"phase 1: done"* ]]
    [[ "$output" == *"web (ecsai-chat-prod-web): missing"* ]]
    [ "$(writes)" -eq 0 ]
}

@test "status lists a VM that carries the mark and that the configuration no longer names, apart" {
    seed old
    drive status
    [[ "$output" == *"Not in the configuration"*"old: running"* ]]
}

@test "status refuses a resource without the mark that has the name of a VM: it is not ours" {
    mkdir -p "$FAKE_PLACE/vms/ecsai-chat-prod-web"
    drive status
    [ "$status" -eq 2 ]
}

@test "status does not need the entries of the VMs in the target" {
    write_target 'del(.vms.web)'
    drive status
    [ "$status" -eq 0 ]
}

# --- destroy ------------------------------------------------------------------------------------

@test "destroy lists the marked VMs, asks, removes them (the one the configuration no longer names too) and says what happens to the disks" {
    seed engine
    seed web
    seed old
    mkdir -p "$FAKE_PLACE/vms/by-hand"
    run --separate-stderr bash -c "echo n | bash '$DRIVER' destroy '$CFG' --target '$TARGET'"
    [ "$status" -eq 1 ]
    [ "$(fake_calls destroy)" -eq 0 ]
    [[ "$output" == *"the disks are deleted"* ]]
    yes_drive destroy
    [ "$status" -eq 0 ]
    [ ! -d "$FAKE_PLACE/vms/ecsai-chat-prod-engine" ]
    [ ! -d "$FAKE_PLACE/vms/ecsai-chat-prod-old" ]
    [ -d "$FAKE_PLACE/vms/by-hand" ]
}

@test "destroy never touches a resource without the mark, even with the name of a VM of the configuration" {
    seed engine
    mkdir -p "$FAKE_PLACE/vms/ecsai-chat-prod-web"
    yes_drive destroy
    [ "$status" -eq 2 ]
    [ "$(fake_calls destroy)" -eq 0 ]
    [ -d "$FAKE_PLACE/vms/ecsai-chat-prod-engine" ]
}

@test "destroy removes the known_hosts line of each VM, and says what to remove by hand for a VM with no address" {
    seed engine
    seed web
    addr="$(cat "$FAKE_PLACE/vms/ecsai-chat-prod-engine/address")"
    ssh-keygen -q -t ed25519 -N '' -f "$BATS_TEST_TMPDIR/hk"
    printf '%s %s\n' "$addr" "$(cut -d' ' -f1,2 "$BATS_TEST_TMPDIR/hk.pub")" >"$EASY_CS_AI_KNOWN_HOSTS"
    printf '%s %s\n' "192.0.2.77" "$(cut -d' ' -f1,2 "$BATS_TEST_TMPDIR/hk.pub")" >>"$EASY_CS_AI_KNOWN_HOSTS"
    FAKE_NO_ADDRESS=web yes_drive destroy
    [ "$status" -eq 0 ]
    ! grep -q "^$addr " "$EASY_CS_AI_KNOWN_HOSTS"
    grep -q '^192.0.2.77 ' "$EASY_CS_AI_KNOWN_HOSTS"
    [[ "$stderr" == *"remove its line"* ]]
}

@test "a destroy that fails is exit 1 and the others go on" {
    seed engine
    seed web
    FAKE_FAIL_DESTROY=engine yes_drive destroy
    [ "$status" -eq 1 ]
    [ -d "$FAKE_PLACE/vms/ecsai-chat-prod-engine" ]
    [ ! -d "$FAKE_PLACE/vms/ecsai-chat-prod-web" ]
}

@test "destroy --dry-run lists and removes nothing" {
    seed engine
    drive destroy --dry-run
    [ "$status" -eq 0 ]
    [ "$(fake_calls destroy)" -eq 0 ]
}

# --- --json -------------------------------------------------------------------------------------

@test "plan --json: the minimal shape, per VM name, state, address, marks and the three steps, and the generation" {
    drive plan --json
    [ "$status" -eq 0 ]
    jq -e '.command == "plan" and .topology == "chat-prod" and .name_prefix == "ecsai" and (.generation.id | startswith("easy-cs-ai-"))
        and (.vms | length == 2) and .exit_code == 0 and (.checks | length > 0)' <<<"$output"
    jq -e '.vms[0] | .name == "engine" and .full_name == "ecsai-chat-prod-engine" and .state == "missing" and .address == null
        and .marks == {} and .steps == {create: "to do", phase1: "to do", phase2: null}' <<<"$output"
    jq -e '.vms[1].steps.phase2 == "to do"' <<<"$output"
}

@test "apply --json and status --json carry the progress marks and the failures with their cause" {
    STUB_FAIL_P1=engine yes_drive apply --json
    [ "$status" -eq 4 ]
    jq -e '.command == "apply" and .exit_code == 4 and .vms[0].steps.phase1 == "failed"
        and .vms[0].failures[0].exit_code == 1 and (.vms[0].causes.phase1 | contains("exit 7"))
        and .vms[1].steps.phase1 == "done" and .vms[1].steps.phase2 == "blocked"' <<<"$output"
    drive status --json
    jq -e '.command == "status" and .generation == null and .vms[0].marks.topology == "chat-prod"
        and .vms[0].state == "running" and (.vms[0].address | length > 0)' <<<"$output"
}

@test "--json: an error is an object with the exit code, nothing else on stdout" {
    write_target '.schema_version = 9'
    drive plan --json
    [ "$status" -eq 2 ]
    jq -e '.exit_code == 2 and (.error | length > 0)' <<<"$output"
}

@test "apply --json cannot ask a question: --yes is needed" {
    drive apply --json
    [ "$status" -eq 2 ]
}

@test "status --json lists what the configuration no longer names apart" {
    seed old
    drive status --json
    jq -e '.not_in_configuration[0].name == "old"' <<<"$output"
}

# --- usage ----------------------------------------------------------------------------------------

@test "usage errors are exit 2: no target, unknown option, --create-only on plan, --generation on status, unknown verb" {
    run --separate-stderr bash "$DRIVER" plan "$CFG"
    [ "$status" -eq 2 ]
    drive plan --bogus
    [ "$status" -eq 2 ]
    drive plan --create-only
    [ "$status" -eq 2 ]
    drive status --generation x
    [ "$status" -eq 2 ]
    run --separate-stderr bash "$DRIVER" frobnicate "$CFG" --target "$TARGET"
    [ "$status" -eq 2 ]
}

@test "an integration that lacks one of the functions of the contract is refused" {
    run --separate-stderr bash -c "
        source '$BATS_TEST_DIRNAME/../../install_scripts/lib/common.sh'
        source '$BATS_TEST_DIRNAME/../../vm_script/lib/integration.sh'
        integration_main nothing plan '$CFG' --target '$TARGET'"
    [ "$status" -ne 0 ]
    [[ "$stderr" == *"nothing_check"* ]]
}

@test "the library holds nothing of the fake place: it only calls the functions of the contract" {
    ! grep -n 'FAKE_\|fake_' "${BATS_TEST_DIRNAME}/../../vm_script/lib/integration.sh"
}

# --- The lock per topology and ssh.wait_s (decided 2026-12-18) ---------------------------------

# hold_lock [<topology>]: another run holds the lock of the topology until the end of the test.
hold_lock() {
    local f="$XDG_STATE_HOME/easy-cs-ai/fake-${1:-chat-prod}.lock"
    mkdir -p "$(dirname "$f")"
    printf 'fake apply (pid 4242)\n' >"$f"
    flock -n "$f" sleep 30 >/dev/null 2>&1 3>&- &
    HOLDER=$!
    sleep 0.3
}

release_lock() { kill "${HOLDER:-0}" 2>/dev/null || true; }

@test "apply and destroy take a lock named after the integration and the topology in the state directory" {
    skip_without_flock
    yes_drive apply
    [ "$status" -eq 0 ]
    [ -f "$XDG_STATE_HOME/easy-cs-ai/fake-chat-prod.lock" ]
    yes_drive destroy
    [ "$status" -eq 0 ]
}

@test "a second apply on the same topology exits 4 at once and says who holds the lock; nothing is written" {
    skip_without_flock
    hold_lock
    yes_drive apply
    release_lock
    [ "$status" -eq 4 ]
    [[ "$output$stderr" == *"fake apply (pid 4242)"* ]]
    [ "$(writes)" -eq 0 ]
    [ "$(stub_calls deliver)" -eq 0 ]
}

@test "a second destroy on the same topology exits 4 and destroys nothing" {
    skip_without_flock
    yes_drive apply
    hold_lock
    yes_drive destroy
    release_lock
    [ "$status" -eq 4 ]
    [ "$(fake_calls destroy)" -eq 0 ]
}

@test "the lock is per topology: another topology is not blocked" {
    skip_without_flock
    hold_lock other-topology
    yes_drive apply
    release_lock
    [ "$status" -eq 0 ]
}

@test "plan, status and apply --dry-run take no lock" {
    skip_without_flock
    hold_lock
    drive plan
    [ "$status" -eq 0 ]
    drive status
    [ "$status" -eq 0 ]
    drive apply --dry-run
    release_lock
    [ "$status" -eq 0 ]
}

@test "the lock is released when the run ends" {
    skip_without_flock
    yes_drive apply
    [ "$status" -eq 0 ]
    yes_drive apply
    [ "$status" -eq 0 ]
}

@test "ssh.wait_s is the wait handed to deliver (default 300), and --timeout-s wins" {
    yes_drive apply
    grep -q -- '--timeout-s 300' "$STUB_LOG"
    : >"$STUB_LOG"
    yes_drive destroy
    write_target '.ssh.wait_s = 90'
    yes_drive apply
    grep -q -- '--timeout-s 90' "$STUB_LOG"
    yes_drive destroy
    : >"$STUB_LOG"
    yes_drive apply --timeout-s 12
    grep -q -- '--timeout-s 12' "$STUB_LOG"
}

@test "ssh.wait_s is validated with the other ssh fields (exit 2)" {
    for bad in '"x"' '-1' '1.5' 'null' 'true'; do
        write_target ".ssh.wait_s = $bad"
        drive plan
        [ "$status" -eq 2 ]
        [[ "$output$stderr" == *"ssh.wait_s"* ]]
    done
    write_target '.ssh.wait_s = 0'
    drive plan
    [ "$status" -eq 0 ]
}

skip_without_flock() { command -v flock >/dev/null || skip "flock is not installed"; }

# --- against the real script and deliver (no VM, nothing connects: --dry-run) ----------------------------

# the real command, a real configuration (ollama, nginx, librechat: the stubs of the other tests would not pass
# `config validate`) and the real scripts of the package, with a made-up checksum (nothing is downloaded)
real_setup() {
    local root="${BATS_TEST_DIRNAME}/../.."
    export EASY_CS_AI_BIN="$root/package/bin/easy-cs-ai" EASY_CS_AI_HOME="$root/install_scripts"
    export EASY_CS_AI_GENERATION_TIME=20261211-101010
    export DRIVER_SCRIPT_ARGS="--package-sha256 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    cat >"$CFG" <<'JSON'
{"schema_version":2,"vms":[
 {"name":"engine","components":[{"component":"proxy/nginx"},{"component":"engine/ollama","name":"ollama","models":[{"model":"m1","name":"m1","force":true}]}]},
 {"name":"web","components":[{"component":"proxy/nginx"},{"component":"chat-interface/libre-chat","name":"chat"}]}],
 "links":[{"model":{"vm_ref":"engine","component_ref":"ollama","model_ref":"m1"},"chat_interface":{"vm_ref":"web","component_ref":"chat"}}]}
JSON
}

@test "real script and deliver: plan writes the scripts, the hosts document with placeholders passes the validator of deliver (dry run)" {
    real_setup
    drive plan --json
    [ "$status" -eq 0 ]
    [ "$(jq -r '.generation.id' <<<"$output")" = easy-cs-ai-20261211-101010 ]
    [ "$(writes)" -eq 0 ]
}

@test "real deliver: a fingerprint that is not SHA256:<43 characters> is refused by plan (through deliver) and by deliver on its own" {
    real_setup
    write_target '.vms.web.host_key_fingerprint = "SHA256:short"'
    drive plan
    [ "$status" -eq 2 ]
    write_target '.vms.web.host_key_fingerprint = "SHA256:Zk3mQ0o1l5q8n2X7r9tVbYd4cHjUeWfA6sLpGxN1iR0"'
    drive plan
    [ "$status" -eq 0 ]
    # the validator of deliver, on its own and with no generation: what plan now calls before reading the place
    jq -n --arg id "$BATS_TEST_TMPDIR/id_key" '{schema_version:1, ssh:{user:"ubuntu", identity_file:$id}, vms:{engine:{address:"192.0.2.1"}, web:{address:"192.0.2.1", host_key_fingerprint:"SHA256:short"}}}' >"$BATS_TEST_TMPDIR/hosts.json"
    run --separate-stderr "$EASY_CS_AI_BIN" deliver "$CFG" --hosts "$BATS_TEST_TMPDIR/hosts.json" --dry-run --json
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"vms.web.host_key_fingerprint must be SHA256:"* ]]
    jq '.vms.web.host_key_fingerprint = "SHA256:Zk3mQ0o1l5q8n2X7r9tVbYd4cHjUeWfA6sLpGxN1iR0"' "$BATS_TEST_TMPDIR/hosts.json" >"$BATS_TEST_TMPDIR/hosts2.json"
    run --separate-stderr "$EASY_CS_AI_BIN" deliver "$CFG" --hosts "$BATS_TEST_TMPDIR/hosts2.json" --dry-run --json
    [ "$status" -eq 0 ]
    [ "$(jq -r '.vms.web.phases["1"].state, .vms.engine.phases["2"].state, .vms.engine.phases["2"].reason' <<<"$output" | tr '\n' ' ')" = "planned skipped no phase 2 for this VM " ]
}

@test "real deliver: a port as a string is refused by plan, through deliver, with its message" {
    real_setup
    write_target '.vms.web.ssh_port = "2222"'
    drive plan
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"vms.web.ssh_port must be a port number"* ]]
}

@test "real deliver: an invalid configuration is refused (exit 2) before the place is read and anything created; deliver gives the hint to see its errors" {
    real_setup
    printf '%s' '{"schema_version":2,"vms":[{"name":"engine","components":[{"component":"engine/nope"}]},{"name":"web","components":[]}]}' >"$CFG"
    yes_drive apply
    [ "$status" -eq 2 ]
    [ "$(writes)" -eq 0 ]
    [[ "$stderr" == *"is not a valid configuration"* ]]
    [[ "$stderr" == *"config validate"* ]]
    [ "$(fake_calls find)" -eq 0 ]
}

@test "the result of a VM is read from the document of the real deliver: planned, skipped with its reason, done, blocked, failed" {
    run bash -c '
        source "'"$BATS_TEST_DIRNAME"'/../../install_scripts/lib/common.sh"
        source "'"$BATS_TEST_DIRNAME"'/../../vm_script/lib/integration.sh"
        INT_DELIVER_JSON='"'"'{"vms":{
          "a":{"phases":{"1":{"state":"planned"},"2":{"state":"skipped","reason":"no phase 2 for this VM"}}},
          "b":{"phases":{"1":{"state":"done","exit_code":0,"log":"l"},"2":{"state":"blocked","error":"blocked","exit_code":4,"waits_for":"the phase 1 of a"}}},
          "c":{"phases":{"1":{"state":"failed","error":"script","exit_code":7,"log":"l"},"2":{"state":"failed","error":"unreachable","exit_code":4,"message":"no answer"}}},
          "d":{"phases":{"1":{"state":"failed","error":"transfer","exit_code":5,"message":"scp failed"}}}}}'"'"'
        for q in "a 1" "a 2" "b 1" "b 2" "c 1" "c 2" "d 1" "e 1"; do printf "%s=%s|\n" "$q" "$(_int_deliver_result $q)"; done'
    [ "$status" -eq 0 ]
    [[ "$output" == *"a 1=planned"$'\t'"0"$'\t'"-"$'\t'"|"* ]]
    [[ "$output" == *"a 2=skipped"$'\t'"0"$'\t'"-"$'\t'"no phase 2 for this VM|"* ]]
    [[ "$output" == *"b 2=blocked"$'\t'"4"$'\t'"blocked"$'\t'"the phase 1 of a|"* ]]
    [[ "$output" == *"c 1=failed"$'\t'"7"$'\t'"script"$'\t'"|"* ]]
    [[ "$output" == *"c 2=failed"$'\t'"4"$'\t'"unreachable"$'\t'"no answer|"* ]]
    [[ "$output" == *"d 1=failed"$'\t'"5"$'\t'"transfer"$'\t'"scp failed|"* ]]
    [[ "$output" == *"e 1=|"* ]]
}

# --- the size warning: the library compares (docs/decision-integration-open-points.md, 1) ---------

@test "a VM smaller than its resources is a warning in the text of plan and in the warnings of --json, with no exit code" {
    jq '.vms[0].resources = {vcpus: 8, memory_mb: 16384, disk_gb: 60}' "$CFG" >"$CFG.2" && mv "$CFG.2" "$CFG"
    write_target '.vms.engine = {vcpus: 4, memory_mb: 16384, disk_gb: 80}'
    drive plan
    [ "$status" -eq 0 ]
    [[ "$output" == *"Warning: engine: vcpus is 4, smaller than the 8 of the configuration"* ]]
    # equal or larger: nothing; strictly smaller only
    [[ "$output" != *"memory_mb is"* && "$output" != *"disk_gb is"* ]]
    drive plan --json
    [ "$status" -eq 0 ]
    jq -e '[.warnings[] | select(.kind == "size_smaller")] == [{kind: "size_smaller", text: .warnings[0].text, vm: "engine", field: "vcpus", have: 4, wanted: 8}]' <<<"$output"
}

@test "the warning is printed again before the confirmation of apply, never blocks, and the VMs are created" {
    jq '.vms[0].resources = {vcpus: 8}' "$CFG" >"$CFG.2" && mv "$CFG.2" "$CFG"
    write_target '.vms.engine = {vcpus: 2}'
    yes_drive apply
    [ "$status" -eq 0 ]
    [[ "$output" == *"Warning: engine: vcpus is 2"* ]]
    [ "$(fake_calls create)" -eq 2 ]
    # once: not repeated in the report at the end
    [ "$(grep -c 'Warning: engine: vcpus' <<<"$output")" -eq 1 ]
}

@test "a figure the integration does not give is said, never silence; a figure the configuration does not give is not compared" {
    jq '.vms[0].resources = {vcpus: 4, memory_mb: 8192}' "$CFG" >"$CFG.2" && mv "$CFG.2" "$CFG"
    FAKE_SIZE='{"vcpus": 4}' drive plan --json
    [ "$status" -eq 0 ]
    jq -e '[.warnings[] | {kind, vm, field, have, wanted}] == [{kind: "size_unknown", vm: "engine", field: "memory_mb", have: null, wanted: 8192}]' <<<"$output"
    FAKE_SIZE='{"vcpus": 4}' drive plan
    [[ "$output" == *"Warning: size of engine not checked: memory_mb unknown"* ]]
}

@test "gpu_memory_gb is not compared: one line says the administrator checks it" {
    jq '.vms[0].resources = {vcpus: 2, gpu_memory_gb: 24}' "$CFG" >"$CFG.2" && mv "$CFG.2" "$CFG"
    drive plan --json
    jq -e '[.warnings[] | select(.kind == "gpu_memory_not_checked") | {vm, field, wanted}] == [{vm: "engine", field: "gpu_memory_gb", wanted: 24}]' <<<"$output"
    ! jq -e '.warnings[] | select(.kind == "size_smaller" or .kind == "size_unknown")' <<<"$output"
}

@test "a VM with no resources is not checked, and the integration is not asked its size" {
    drive plan --json
    [ "$status" -eq 0 ]
    jq -e '.warnings == []' <<<"$output"
    [ "$(fake_calls size)" -eq 0 ]
}

@test "a hook that fails, or an integration with no hook, says the size was not checked" {
    jq '.vms[0].resources = {vcpus: 4}' "$CFG" >"$CFG.2" && mv "$CFG.2" "$CFG"
    FAKE_SIZE_FAIL=1 drive plan --json
    [ "$status" -eq 0 ]
    jq -e '[.warnings[] | select(.kind == "size_not_checked") | .vm] == ["engine"]' <<<"$output"
    sed 's/^fake_size() {/fake_size_disabled() {/' "$T/fake-place.sh" >"$BATS_TEST_TMPDIR/fake-nosize.sh"
    sed "s|fake-place.sh|$BATS_TEST_TMPDIR/fake-nosize.sh|; s|\"\$ROOT/tests/unit/integration/$BATS_TEST_TMPDIR|\"$BATS_TEST_TMPDIR|" "$DRIVER" >/dev/null
    run --separate-stderr bash -c "source '$T/../../../install_scripts/lib/common.sh'; source '$T/../../../vm_script/lib/integration.sh'; source '$BATS_TEST_TMPDIR/fake-nosize.sh'; INT_SCRIPT_ARGS=(--package-version 0.1.0); integration_main fake plan '$CFG' --target '$TARGET' --json"
    [ "$status" -eq 0 ]
    jq -e '[.warnings[] | select(.kind == "size_not_checked")] | length == 1' <<<"$output"
}

# --- the timeouts: one per wait, the unit in the name (decision 2) ---------------------------------

@test "--timeout is refused: it was renamed --timeout-s" {
    yes_drive apply --timeout 5
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"renamed --timeout-s"* ]]
    [ "$(writes)" -eq 0 ]
}

@test "--timeout-s needs a number of seconds" {
    drive plan --timeout-s soon
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"--timeout-s needs a number of seconds"* ]]
}

@test "the wait for the address says which wait ended and the value" {
    FAKE_NO_ADDRESS=engine yes_drive apply --timeout-s 0 --json
    [ "$status" -eq 4 ]
    jq -e '.vms[0].causes.phase1 | contains("wait for the address ended after 0s") and contains("--timeout-s")' <<<"$output"
}

# --- the next steps after an apply (decision 3) -----------------------------------------------------

@test "a complete apply prints no next step and the --json document has an empty next_steps" {
    yes_drive apply --json
    [ "$status" -eq 0 ]
    jq -e '.next_steps == []' <<<"$output"
    yes_drive destroy
    yes_drive apply
    [[ "$output" != *"What is left to do"* ]]
    [[ "$output" == *"Done: every VM"* ]]
}

@test "after a failed phase 2 the steps of the link stay (allow-network, copy-link-file, run-link), run-install is gone, with the resume command" {
    STUB_FAIL_P2=web yes_drive apply --json
    [ "$status" -eq 1 ]
    jq -e '[.next_steps[].id] == ["allow-network", "copy-link-file", "run-link"]' <<<"$output"
    jq -e '.next_steps[0] | .vm_ref == "engine" and .link == {from: "engine", to: "web"} and (.text | length > 0)' <<<"$output"
    yes_drive destroy
    STUB_FAIL_P2=web yes_drive apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"What is left to do:"* ]]
    [[ "$output" == *"  1. Let the VM web reach the VM engine."* ]]
    [[ "$output" == *"  3. On the VM web, run its link script."* ]]
    [[ "$output" != *"Run each script as root"* ]]
    [[ "$stderr" == *"resume with"* ]]
}

@test "a phase 1 that fails keeps run-install, and the steps after it" {
    STUB_FAIL_P1=engine yes_drive apply --json
    [ "$status" -ne 0 ]
    jq -e '[.next_steps[].id] == ["run-install", "allow-network", "copy-link-file", "run-link"]' <<<"$output"
}

@test "the resume that succeeds drops the steps: they are read from the marks of the generation, not remembered" {
    STUB_FAIL_P2=web yes_drive apply
    [ "$status" -eq 1 ]
    yes_drive apply --json
    [ "$status" -eq 0 ]
    jq -e '.next_steps == []' <<<"$output"
}

@test "--create-only leaves every step: nothing was run" {
    yes_drive apply --create-only --json
    [ "$status" -eq 0 ]
    jq -e '[.next_steps[].id] == ["run-install", "allow-network", "copy-link-file", "run-link"]' <<<"$output"
}

@test "plan and status have no next_steps key; apply with nothing to do has an empty one" {
    yes_drive apply
    drive plan --json
    ! jq -e 'has("next_steps")' <<<"$output"
    drive status --json
    ! jq -e 'has("next_steps")' <<<"$output"
    yes_drive apply --json
    jq -e '.next_steps == []' <<<"$output"
}

# --- the ssh and vm fields of the target are tested by deliver, before the place is read ----------------

@test "plan: the hosts document is validated by deliver with no generation, before the place is read" {
    drive plan
    [ "$status" -eq 0 ]
    # the first call of deliver is the validation of the target alone, with a placeholder for every VM
    local first
    first="$(grep '^deliver ' "$STUB_LOG" | head -1)"
    [[ "$first" == *--dry-run* && "$first" != *--generation* ]]
}

@test "a refusal of deliver on the target stops plan before the place is read: no find, no creation" {
    write_target '.vms.web.ssh_port = "2222"'
    drive plan
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"vms.web.ssh_port must be a port number"* ]]
    [[ "$stderr" == *"built from $TARGET"* ]]
    [ "$(fake_calls find)" -eq 0 ]
}

@test "a port written as a string is refused for ssh.port as for ssh_port, by deliver" {
    write_target '.ssh.port = "22"'
    drive plan
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"ssh.port must be a port number"* ]]
    [ "$(fake_calls find)" -eq 0 ]
}

@test "status and destroy build no hosts document: they keep the light tests of the fingerprints and ports, deliver is not called" {
    local bad
    for bad in '.vms.web.ssh_port = "2222"' '.ssh.port = "22"' '.vms.web.host_key_fingerprint = "MD5:aa:bb"'; do
        write_target "$bad"
        drive status
        [ "$status" -eq 2 ]
        [[ "$stderr" == *"$TARGET"* ]]
        yes_drive destroy
        [ "$status" -eq 2 ]
    done
    [ "$(stub_calls deliver)" -eq 0 ]
}
