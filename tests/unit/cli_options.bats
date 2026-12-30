#!/usr/bin/env bats

# A wrong option makes the command fail, before anything changes
# (docs/spec-cli-options.md). Real scripts, in EASY_CS_AI_ROOT mode.

bats_require_minimum_version 1.5.0

setup() {
    REPO="${BATS_TEST_DIRNAME}/../.."
    CLI="$REPO/package/bin/easy-cs-ai"
    export EASY_CS_AI_HOME="$REPO/install_scripts"
    export EASY_CS_AI_LIB="$REPO/install_scripts/lib"
    export EASY_CS_AI_ROOT="$BATS_TEST_TMPDIR/root"
    mkdir -p "$EASY_CS_AI_ROOT"
    unset EASY_CS_AI_LOCK_HELD
}

cli() { run --separate-stderr bash "$CLI" "$@"; }

# refused <message-fragment> <args…>: exit 2, the message, and nothing written
refused() {
    local message="$1"
    shift
    cli "$@"
    echo "$* -> $status $stderr"
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"$message"* ]]
    [ -z "$(find "$EASY_CS_AI_ROOT" -type f)" ]
}

@test "--dry-run, --json and --verbose before the command are refused, with where they go" {
    refused "--dry-run goes after the command: easy-cs-ai uninstall --all --dry-run" --dry-run uninstall --all
    refused "easy-cs-ai status --json --dry-run" --dry-run --json status
    refused "--json goes after the command" --json status
    refused "--verbose goes after the command" --verbose status
    refused "easy-cs-ai service stop --all --dry-run" service --dry-run stop --all
    refused "--dry-run goes after the command" component --dry-run engine ollama install
    refused "easy-cs-ai component engine ollama install --dry-run" component engine ollama --dry-run install
}

@test "an unknown component name is exit 2 for uninstall and install" {
    refused "unknown chat-interface 'nosuch'" uninstall chat-interface nosuch --dry-run
    refused "unknown chat-interface 'nosuch'" install chat-interface nosuch --port 1 --dry-run
}

@test "an option with no effect on a command of the CLI is refused" {
    local command
    for command in status catalog host guide; do
        refused "--dry-run does not apply to $command" "$command" --dry-run
    done
    refused "--dry-run does not apply to config schema" config schema --dry-run
    refused "--dry-run does not apply to service status" service status --dry-run
    refused "--dry-run does not apply to help" help --dry-run
    refused "--json does not apply to version" version --json
}

@test "an unknown option or an unexpected argument is refused" {
    refused "unknown option: --nimporte" --nimporte status
    refused "status takes no argument" status --nimporte
    refused "status takes no argument" status nginx
    refused "version takes no argument" version nimporte
    refused "--version takes no argument" --version --nimporte
    refused "--help takes no argument" --help status
    refused "unknown option for uninstall: --nimporte" uninstall --all --nimporte
    refused "unexpected argument" uninstall engine ollama extra
    refused "unknown option for exec" exec --nimporte engine ollama ps
    refused "install needs a component" install --help
}

@test "an option given twice is refused, unless it is made to be repeated" {
    refused "--vm is given more than once" apply stack.json --vm a --vm b
    refused "--dry-run is given more than once" uninstall --all --dry-run --dry-run
    refused "--engine is given more than once" remove m --engine=a --engine b
    refused "--port is given more than once" install engine ollama --port 1 --port 2
    refused "--purge is given more than once" uninstall --all --purge --purge
    refused "--verbose is given more than once" exec --verbose --verbose engine ollama ps
    refused "--upgrade is given more than once" script stack.json --upgrade --upgrade
    run -2 bash "$REPO/install_scripts/engine/ollama.sh" install --version 1.0.0 --component-version 1.0.0
    [[ "$output" == *"--version is given more than once"* ]]
    run -2 bash "$REPO/install_scripts/engine/ollama.sh" status --json --json
    # repeatable ones pass the check and fail later, on the files that do not exist
    cli relink missing.json --host a=1.example --host b=2.example
    [[ "$stderr" != *"more than once"* ]]
}

@test "install checks the whole line before it installs anything" {
    refused "--purge does not apply to install" install engine ollama --purge
    refused "unknown option: --nimporte" install engine ollama --nimporte
    refused "unexpected argument: extra" install engine ollama --port 1234 extra
    # the option of one component, given to the whole stack: nothing is installed
    refused "unknown option: --db-port" install --defaults --db-port=27018
}

@test "a script refuses what its action does not take" {
    local ollama="$REPO/install_scripts/engine/ollama.sh"
    local nginx="$REPO/install_scripts/proxy/nginx.sh"
    local llmfit="$REPO/install_scripts/provisioning/llmfit.sh"
    run -2 bash "$ollama" status --port 1
    [[ "$output" == *"--port does not apply to status"* ]]
    run -2 bash "$ollama" status --dry-run
    run -2 bash "$ollama" uninstall --default
    run -2 bash "$ollama" install --purge
    run -2 bash "$ollama" --dry-run install
    [[ "$output" == *"--dry-run goes after the action"* ]]
    run -2 bash "$ollama" install --help
    run -2 bash "$ollama" --dry-run --help
    run -2 bash "$ollama" add-model a b
    run -2 bash "$nginx" show-key --names
    run -2 bash "$nginx" list-upstreams extra
    run -2 bash "$llmfit" size m --force
}

@test "uninstall with --dry-run after the command changes nothing" {
    cli component proxy nginx install
    [ "$status" -eq 0 ]
    cli component engine ollama install
    [ "$status" -eq 0 ]
    # a model exposed by the proxy, as `add` records it
    cli component proxy nginx add-upstream ollama-m http://127.0.0.1:11434
    [ "$status" -eq 0 ]
    local state="$EASY_CS_AI_ROOT/var/lib/easy-cs-ai/components/ollama.json"
    jq '.models = [{name: "m", exposed_via: "nginx", linked_to: []}]' "$state" >"$state.new"
    mv "$state.new" "$state"
    local before
    before="$(find "$EASY_CS_AI_ROOT" -type f ! -path '*/log/*' -exec sha256sum {} + | sort)"
    cli uninstall --all --dry-run
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"plan: uninstall engine ollama"* ]]
    cli uninstall engine ollama --dry-run
    [ "$status" -eq 0 ]
    [ "$(find "$EASY_CS_AI_ROOT" -type f ! -path '*/log/*' -exec sha256sum {} + | sort)" = "$before" ]
}

@test "deliver and integration follow the same rule" {
    refused "--dry-run goes after the command" --dry-run deliver stack.json
    refused "--hosts is given more than once" deliver stack.json --hosts a --hosts b
    refused "unknown argument: --nimporte" deliver stack.json --nimporte
    refused "--dry-run does not apply to the list of integrations" integration --dry-run
    # --only is made to be repeated: the refusal is about the missing hosts document
    refused "deliver needs --hosts" deliver stack.json --only a --only b
}
