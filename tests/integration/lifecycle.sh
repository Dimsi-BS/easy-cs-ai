#!/usr/bin/env bash
# The life of the default stack on a real VM, with assertions, see tests/integration/README.md.
#
#   lifecycle.sh [--keep]
#
# Needs the VM of vm.sh (created if absent). Leaves the machine as found, whatever the outcome,
# unless --keep (the stack then stays installed, to look at it). Exit 0 when every check passes.
# The model is checked down to a conversation through the chat route of LibreChat, with a test account
# (chat_through_libre_chat, the helper of lib/libre-chat-chat.sh shared with multi-vm.sh; written, not run on a VM).
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VM="$HERE/vm.sh"
# shellcheck source=lib/libre-chat-chat.sh
source "$HERE/lib/libre-chat-chat.sh"
WORK="${ECSAI_VM_DIR:-$HOME/.cache/easy-cs-ai-vm}"
MODEL="${ECSAI_TEST_MODEL:-llama3.2:1b}"
KEEP=0
[[ "${1:-}" != --keep ]] || KEEP=1
# the ports that step 4 moves LibreChat and its database to, and step 5b Ollama, off their defaults
LC_NEW_PORT=3090 LC_NEW_DB_PORT=27018 OLLAMA_NEW_PORT=11500
# the port LibreChat listens on: its default, then LC_NEW_PORT from step 4 until step 5 installs it again
LC_PORT=3080

PASS=0 FAIL=0 FAILED=()
# a password for the test account of this run, never reused, never written anywhere
PW="Ft-$(head -c 12 /dev/urandom | od -An -tx1 | tr -d ' \n')"

step() { printf '\n== %s ==\n' "$*"; }

# check <description> <command…>: the command succeeds
check() {
    local desc="$1"
    shift
    if "$@" >/dev/null 2>&1; then
        PASS=$((PASS + 1))
        printf '  ok    %s\n' "$desc"
    else
        FAIL=$((FAIL + 1))
        FAILED+=("$desc")
        printf '  FAIL  %s\n' "$desc"
    fi
}

vm() { "$VM" ssh "$@"; }

# on_vm <description> <command run on the VM>: the command succeeds there
on_vm() {
    local desc="$1" cmd="$2"
    check "$desc" "$VM" ssh "$cmd"
}

# out <command run on the VM>: its output. SSH answers 255 when the connection itself fails (right
# after a reboot, for instance), which is retried: the command never ran.
out() {
    local res rc _
    for _ in 1 2 3 4; do
        res="$("$VM" ssh "$1" 2>/dev/null)"
        rc=$?
        [[ $rc -ne 255 ]] && break
        sleep 5
    done
    printf '%s
' "$res"
}

# (LibreChat answers 429 after 7 logins in 5 minutes: wait for the window, a refusal for that reason says nothing of the account)
login_code() {
    local c _
    for _ in 1 2 3 4 5 6 7 8; do
        c="$(out "curl -s -o /dev/null -w '%{http_code}' -X POST http://127.0.0.1:$LC_PORT/api/auth/login -H 'Content-Type: application/json' -d '{\"email\":\"lifecycle@example.test\",\"password\":\"$PW\"}'")"
        [[ "$c" != 429 ]] && break
        sleep 40
    done
    printf '%s' "$c"
}
register_code() { out "curl -s -o /dev/null -w '%{http_code}' -X POST http://127.0.0.1:$LC_PORT/api/auth/register -H 'Content-Type: application/json' -d '{\"name\":\"$1\",\"username\":\"$2\",\"email\":\"$2@example.test\",\"password\":\"$PW\",\"confirm_password\":\"$PW\"}'"; }

# listening <port>: the local addresses that listen on the port on the VM, comma-separated ("" for none)
listening() { out "ss -Hltn 'sport = :$1' | awk '{print \$4}' | sort -u | paste -sd, -"; }
# on_every_address <port>: "yes" when what listens on the port listens on every address (0.0.0.0, [::], or *:
# the dual-stack socket a Go program such as Ollama opens for 0.0.0.0), else the addresses it listens on
on_every_address() {
    local addrs
    addrs="$(listening "$1")"
    if [[ ",$addrs" =~ ^(,(0\.0\.0\.0|\*|\[::\]):$1)+$ ]]; then echo yes; else printf '%s\n' "${addrs:-nothing}"; fi
}

# The model of the run ($UP, $MODEL) seen through the proxy ($CERT) and LibreChat: these read the variables
# step 1 sets.
# api_code <path>: the HTTP code of the API of the proxy for the path, with the key
api_code() { out "curl -s --cacert $CERT -o /dev/null -w '%{http_code}' -H \"Authorization: Bearer \$(sudo easy-cs-ai component proxy nginx show-key)\" https://localhost$1"; }
# api_chat: whether a chat reaches the model through the API of the proxy (true, or nothing)
api_chat() { out "curl -s --cacert $CERT -H \"Authorization: Bearer \$(sudo easy-cs-ai component proxy nginx show-key)\" -H 'Content-Type: application/json' https://localhost/$UP/v1/chat/completions -d '{\"model\":\"$MODEL\",\"messages\":[{\"role\":\"user\",\"content\":\"Say hello.\"}],\"max_tokens\":16,\"stream\":false}' | jq '(.choices[0].message.content | length) > 0'"; }
# lc_has_endpoint: whether LibreChat lists the endpoint of the model to the account of the run
lc_has_endpoint() { out "TOK=; for _ in 1 2 3 4 5 6 7 8; do TOK=\$(curl -s -X POST http://127.0.0.1:$LC_PORT/api/auth/login -H 'Content-Type: application/json' -d '{\"email\":\"lifecycle@example.test\",\"password\":\"$PW\"}' | jq -r '.token // empty'); [ -n \"\$TOK\" ] && break; sleep 40; done; curl -s http://127.0.0.1:$LC_PORT/api/endpoints -H \"Authorization: Bearer \$TOK\" | jq 'has(\"$UP\")'"; }
# lc_endpoint_url: the URL of the endpoint of the model in LibreChat, as list-endpoints gives it
lc_endpoint_url() { out 'sudo easy-cs-ai component chat-interface libre-chat list-endpoints' | jq -r --arg n "$UP" '.[] | select(.name == $n) | .url'; }
# chat_from_libre_chat: the call LibreChat makes for the model: the URL of its endpoint, from its api container,
# with Node as it runs in the image (as in multi-vm.sh). Prints "<HTTP status> <answered: true|false>", or
# "error <code>" when nothing answers at that URL.
chat_from_libre_chat() {
    "$VM" ssh 2>/dev/null <<EOF
url="\$(sudo easy-cs-ai component chat-interface libre-chat list-endpoints </dev/null | jq -r '.[] | select(.name == "$UP") | .url')"
sudo docker exec -i easy-cs-ai-libre-chat-api-1 node - "\$url" '$MODEL' <<'JS'
const [url, model] = process.argv.slice(2);
fetch(url + '/chat/completions', {
  method: 'POST',
  headers: { 'content-type': 'application/json' },
  body: JSON.stringify({ model, messages: [{ role: 'user', content: 'Say hello.' }], max_tokens: 16, stream: false }),
}).then(async (r) => {
  const j = await r.json();
  console.log(r.status, ((j.choices || [{ message: { content: '' } }])[0].message.content || '').length > 0);
}).catch((e) => console.log('error', (e.cause && e.cause.code) || e.message));
JS
EOF
}
# vm_script: the output of the commands read on stdin, run on the VM. Nothing secret goes on a command line this way:
# the script travels over the SSH connection.
vm_script() { "$VM" ssh 2>/dev/null; }
# chat_through_libre_chat [<endpoint> <model>]: a conversation through the chat route of LibreChat, on the port it
# listens on ($LC_PORT), with the account of the run, to the model of the run ($UP, $MODEL) by default; prints `reply`
# when the model answers it, else what went wrong (libre_chat_conversation, as in multi-vm.sh)
chat_through_libre_chat() { libre_chat_conversation "$LC_PORT" "${1:-$UP}" "${2:-$MODEL}" lifecycle@example.test "$PW" vm_script; }

expect() { # <description> <expected> <actual>
    if [[ "$2" == "$3" ]]; then
        PASS=$((PASS + 1))
        printf '  ok    %s\n' "$1"
    else
        FAIL=$((FAIL + 1))
        FAILED+=("$1 (expected '$2', got '$3')")
        printf '  FAIL  %s (expected %s, got %s)\n' "$1" "$2" "$3"
    fi
}

all_healthy() { out 'sudo easy-cs-ai status --json' | jq -e 'length == 4 and all(.[]; .healthy == true)' >/dev/null; }

wait_ready() { # up to 5 minutes
    local _
    for _ in $(seq 1 60); do
        [[ "$(out "curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:$LC_PORT/readyz")" == 200 ]] && return 0
        sleep 5
    done
    return 1
}

# shellcheck disable=SC2016 # the command is meant to be expanded on the VM, not here
leftovers() {
    out 'echo "state $(ls /var/lib/easy-cs-ai/components 2>/dev/null | wc -l) $(ls /var/lib/easy-cs-ai/pending 2>/dev/null | wc -l)
files $(sudo find /etc/easy-cs-ai -type f 2>/dev/null | wc -l)
units $(ls /etc/systemd/system | grep -cE "ollama|libre-chat")
nginx $(ls /etc/nginx/conf.d | wc -l) $(ls -d /etc/nginx/easy-cs-ai 2>/dev/null | wc -l)
docker $(sudo docker ps -a -q | wc -l) $(sudo docker volume ls -q | wc -l) $(sudo docker images -q | wc -l)
ollama $(ls /usr/local/bin/ollama /usr/local/lib/ollama 2>/dev/null | wc -l) $(id ollama >/dev/null 2>&1 && echo user || echo none)
llmfit $(command -v llmfit | wc -l)
ports $(ss -ltn | awk "NR>1 {print \$4}" | grep -cE ":('"443|8443|3080|27017|11434|$LC_NEW_PORT|$LC_NEW_DB_PORT|$OLLAMA_NEW_PORT"')$")"' | tr '\n' ';'
}

cleanup() {
    if ((!KEEP)); then
        printf '\n== clean-up ==\n'
        "$VM" ssh 'sudo easy-cs-ai uninstall --all --purge >/dev/null 2>&1; true' || true
    fi
}
trap cleanup EXIT

# --- the VM and the configuration -----------------------------------------------------------------

step "the VM"
if [[ "$("$VM" status)" == "no VM"* ]]; then "$VM" create; fi
"$VM" start

CONFIG="$WORK/lifecycle.json"
cat >"$CONFIG" <<EOF
{
  "schema_version": 2,
  "vms": [ { "name": "vm-1", "components": [
    { "component": "provisioning/llmfit" },
    { "component": "proxy/nginx", "options": { "server-name": "localhost" } },
    { "component": "engine/ollama", "name": "ollama", "models": [ { "model": "$MODEL", "name": "$MODEL" } ] },
    { "component": "chat-interface/libre-chat", "name": "libre-chat" }
  ] } ],
  "links": [ { "model": { "vm_ref": "vm-1", "component_ref": "ollama", "model_ref": "$MODEL" },
               "chat_interface": { "vm_ref": "vm-1", "component_ref": "libre-chat" } } ]
}
EOF
# whatever a previous run left: the machine must start empty
"$VM" ssh 'sudo easy-cs-ai uninstall --all --purge >/dev/null 2>&1; true' || true

# --- 1. install ---------------------------------------------------------------------------------

step "1. the generated script installs the stack on an empty machine"
"$VM" run "$CONFIG"
expect "the script exits 0" 0 "$?"
check "the four components are healthy" all_healthy
expect "the model is listed" "$MODEL" "$(out 'sudo easy-cs-ai component engine ollama list-models' | jq -r '.[0].name')"
expect "three containers run" 3 "$(out 'sudo docker ps -q | wc -l')"
# the distribution the VM was made from (ECSAI_VM_DISTRO, as vm.sh reads it): the scripts must have taken
# its own Docker repository, not Ubuntu's by default
DISTRO="${ECSAI_VM_DISTRO:-ubuntu-24.04}"
# shellcheck disable=SC2016 # expanded on the VM, not here
expect "the VM runs $DISTRO" "${DISTRO%%-*} ${DISTRO#*-}" "$(out '. /etc/os-release; echo "$ID $VERSION_ID"')"
expect "Docker's apt source is the repository of ${DISTRO%%-*}" 1     "$(out "grep -c 'download.docker.com/linux/${DISTRO%%-*} ' /etc/apt/sources.list.d/docker.list")"

step "   the API is protected, the site is not"
CERT=/etc/easy-cs-ai/nginx/server.crt
UP="ollama-$(printf '%s' "$MODEL" | tr -c 'a-z0-9.\n' '-')"
expect "API without the key" 401 "$(out "curl -s --cacert $CERT -o /dev/null -w '%{http_code}' https://localhost/$UP/v1/models")"
expect "API with the key" 200 "$(api_code "/$UP/v1/models")"
expect "site without a key" 200 "$(out "curl -s --cacert $CERT -o /dev/null -w '%{http_code}' https://localhost:8443/health")"
expect "registration is open (the default)" 200 "$(register_code Lifecycle lifecycle)"
expect "the new account logs in" 200 "$(login_code)"
expect "LibreChat lists the endpoint" true "$(lc_has_endpoint)"
expect "a chat reaches the model through the API" true "$(api_chat)"
expect "the model answers a message sent through LibreChat (its chat route, the test account)" reply "$(chat_through_libre_chat)"

# a message written before the update, to be read again after it (the conversations are in the database of LibreChat,
# which no update touches): the marker is unique to this run
MARKER="before-update-$(head -c 6 /dev/urandom | od -An -tx1 | tr -d ' \n')"
expect "a message holding a marker is answered through LibreChat, before the update" reply \
    "$(LIBRE_CHAT_MESSAGE="Remember $MARKER and say hello." chat_through_libre_chat)"
expect "the message is in the conversations of the account, before the update" found \
    "$(libre_chat_find_message "$LC_PORT" lifecycle@example.test "$PW" "$MARKER" vm_script)"

# --- 1b. update ---------------------------------------------------------------------------------
# Written, NOT RUN yet (needs the VM): the proof asked by the exit criterion 3 of docs/rc4.md,
# docs/spec-update.md#tests. A second package (this tree with its CLI_VERSION raised, see `vm.sh run
# --update`) is installed by the scripts of a new generation, without --upgrade (the components stay), then
# with it. ECSAI_UPDATE_OLLAMA_VERSION, a release of Ollama other than the default of this tree, makes the
# new package ship another default so that the component really moves; without it the step checks that
# nothing changes. Not covered here: a marker written in a conversation (only the account is checked).

# bump_version <v>: the patch number plus one, the pre-release dropped (0.1.0-rc4 -> 0.1.1)
bump_version() { local core="${1%%-*}"; printf '%s.%s.%s' "${core%%.*}" "$(cut -d. -f2 <<<"$core")" "$(($(cut -d. -f3 <<<"$core") + 1))"; }

# snapshot: the state files, the secrets, the certificate and the start time of the services
# shellcheck disable=SC2016 # expanded on the VM
snapshot() {
    out 'sudo sh -c "cd /var/lib/easy-cs-ai/components && sha256sum *.json"; sudo sh -c "cd /etc/easy-cs-ai/secrets && sha256sum * | sort"; sudo sha256sum /etc/easy-cs-ai/nginx/server.crt; for u in $(ls /etc/systemd/system | grep -E "ollama|libre-chat" | grep "\.service$"); do systemctl show -p ActiveEnterTimestamp "$u"; done'
}
kept() { out 'sudo sh -c "cd /etc/easy-cs-ai/secrets && sha256sum * | sort"; sudo sha256sum /etc/easy-cs-ai/nginx/server.crt'; }
models() { out 'sudo easy-cs-ai component engine ollama list-models' | jq -c '[.[].name]'; }
ollama_version() { out 'sudo jq -r .version /var/lib/easy-cs-ai/components/ollama.json'; }

step "1b. update: the package of a new version, the scripts of a new generation"
CURV="$(sed -n 's/^readonly CLI_VERSION=//p' "$HERE/../../package/bin/easy-cs-ai")"
NEWV="$(bump_version "$CURV")"
MODELS_BEFORE="$(models)"
OLLAMA_BEFORE="$(ollama_version)"
KEPT_BEFORE="$(kept)"
SNAP_BEFORE="$(snapshot)"

step "   without --upgrade: the new package is installed, no component moves, nothing is restarted"
"$VM" run "$CONFIG" --update "$NEWV" >/dev/null
expect "the script of the update exits 0" 0 "$?"
expect "the installed package is the new one" "$NEWV" "$(out 'easy-cs-ai --version' | cut -d' ' -f1)"
expect "the state, the secrets, the certificate and the start times are the same" "$SNAP_BEFORE" "$(snapshot)"
expect "the models are the same" "$MODELS_BEFORE" "$(models)"
expect "the account still logs in" 200 "$(login_code)"
expect "the model answers through LibreChat, after the update without --upgrade" reply "$(chat_through_libre_chat)"

step "   with --upgrade: a component the file does not pin follows the package, what is kept is kept"
"$VM" run "$CONFIG" --update "$NEWV" --upgrade >/dev/null
expect "the script of the update exits 0" 0 "$?"
if [[ -n "${ECSAI_UPDATE_OLLAMA_VERSION:-}" ]]; then
    expect "Ollama moved to the default of the new package" "$ECSAI_UPDATE_OLLAMA_VERSION" "$(ollama_version)"
else
    expect "no component moves when the new package ships the same defaults" "$OLLAMA_BEFORE" "$(ollama_version)"
fi
expect "the models are the same" "$MODELS_BEFORE" "$(models)"
expect "the secrets and the certificate are the same" "$KEPT_BEFORE" "$(kept)"
check "the four components are healthy" all_healthy
check "LibreChat answers" wait_ready
expect "the account still logs in" 200 "$(login_code)"
expect "a chat reaches the model through the API after the update" true "$(api_chat)"
expect "the model answers through LibreChat, after the update with --upgrade" reply "$(chat_through_libre_chat)"
expect "the message written before the update is read again after it" found \
    "$(libre_chat_find_message "$LC_PORT" lifecycle@example.test "$PW" "$MARKER" vm_script)"

step "   the script of the old generation, run once more, stops and changes nothing"
SNAP_UPDATED="$(snapshot)"
"$VM" run "$CONFIG" --previous >/dev/null
expect "the old install script exits 1 (it would downgrade the package)" 1 "$?"
expect "the installed package is still the new one" "$NEWV" "$(out 'easy-cs-ai --version' | cut -d' ' -f1)"
expect "nothing changed" "$SNAP_UPDATED" "$(snapshot)"

step "   the new scripts a second time change nothing"
"$VM" run "$CONFIG" --update "$NEWV" --upgrade >/dev/null
expect "the script exits 0" 0 "$?"
expect "the state, the secrets, the certificate and the start times are the same" "$SNAP_UPDATED" "$(snapshot)"

# --- 2. again -----------------------------------------------------------------------------------

step "2. the same script again changes nothing"
t0=$SECONDS
second="$("$VM" run "$CONFIG")"
expect "the script exits 0" 0 "$?"
check "it says the model is already added" grep -q 'already added' <<<"$second"
check "still healthy" all_healthy
printf '        (%ss)\n' "$((SECONDS - t0))"

# --- 2b. wrong options ------------------------------------------------------------------------------
# docs/spec-cli-options.md: a wrong option fails (exit 2) and nothing runs. Run on the installed stack, so
# that a command which ran anyway would leave a trace.

step "2b. a wrong, misplaced or useless option is refused and changes nothing"
# untouched: what a refused command must leave as it is (state, secrets, certificate, start times, containers, proxy)
untouched() {
    snapshot
    out 'sudo docker ps --no-trunc -q | sort; sudo sh -c "cat /etc/nginx/conf.d/*.conf /etc/nginx/easy-cs-ai/* 2>/dev/null | sha256sum"'
}
# refused <arguments of easy-cs-ai>: exit 2 and an ERROR line
refused() {
    local res
    res="$(out "sudo easy-cs-ai $1 </dev/null 2>&1; echo rc=\$?")"
    expect "refused: easy-cs-ai $1" "rc=2 errors=yes" \
        "$(tail -n1 <<<"$res") errors=$(grep -q '\[ERROR\]' <<<"$res" && echo yes || echo no)"
}
UNTOUCHED="$(untouched)"
refused "--dry-run uninstall --all"
refused "--json status"
refused "--verbose uninstall --all"
refused "uninstall --all --dryrun"
refused "uninstall --all --prune"
refused "uninstall --all extra"
refused "install --defaults --purge"
refused "install chat-interface libre-chat --port 3090 --port 3091"
refused "status --port 1"
refused "status --dry-run"
refused "install --help"
refused "remove --all --force"
refused "add $MODEL --prune"
refused "service stop --all --now"
refused "service start --all --force"
refused "component engine ollama list-models --dry-run"
refused "component engine ollama install --purge"
refused "component proxy nginx show-key --port 1"
res="$(out "sudo easy-cs-ai --dry-run uninstall --all 2>&1")"
check "a misplaced option names where it goes" grep -q "goes after the command: easy-cs-ai uninstall --all --dry-run" <<<"$res"
# the component script run on its own refuses too
# shellcheck disable=SC2016 # expanded on the VM
res="$(out 's=$(sudo find /opt/easy-cs-ai /usr/lib/easy-cs-ai /usr/share/easy-cs-ai -name ollama.sh -path "*engine*" 2>/dev/null | head -1); sudo bash "$s" uninstall --bogus 2>&1; echo rc=$?')"
expect "the component script alone refuses an unknown option" rc=2 "$(tail -n1 <<<"$res")"
expect "uninstall --all --dry-run exits 0" rc=0 "$(tail -n1 <<<"$(out 'sudo easy-cs-ai uninstall --all --dry-run >/dev/null 2>&1; echo rc=$?')")"
expect "nothing changed (state, secrets, certificate, start times, containers, proxy)" "$UNTOUCHED" "$(untouched)"
check "still healthy" all_healthy

# --- 3. reboot ----------------------------------------------------------------------------------

step "3. a reboot brings the stack back by itself"
"$VM" ssh 'sudo systemctl reboot' >/dev/null 2>&1 || true
sleep 20
for _ in $(seq 1 60); do "$VM" ssh true >/dev/null 2>&1 && break; sleep 5; done
check "LibreChat answers within 5 minutes" wait_ready
check "the four components are healthy" all_healthy
expect "the account is still there" 200 "$(login_code)"
expect "the model answers through LibreChat, after the reboot" reply "$(chat_through_libre_chat)"

# --- 3b. service stop, start, disable, enable ------------------------------------------------------
# docs/spec-service-commands.md#test-plan: what docs/maintenance.md says to run by hand. llmfit has no unit:
# `service` skips it and `status` keeps it healthy. The vLLM instances are for vllm-gpu.sh.

# rc_of <command run on the VM>: its exit code
rc_of() { out "$1 </dev/null >/dev/null 2>&1; echo \$?"; }
# svc_words: "<component>:<active>/<enabled>" of every unit, as `service status` reads them (without root)
svc_words() { out 'easy-cs-ai service status --json' | jq -r '[.[] | "\(.component):\(.active)/\(.enabled)"] | sort | join(" ")'; }
# health_words: "<component>:<healthy>" of every component
health_words() { out 'sudo easy-cs-ai status --json' | jq -r '[.[] | "\(.name):\(.healthy)"] | sort | join(" ")'; }
containers() { out 'sudo docker ps -a -q | wc -l'; }
reboot_vm() {
    "$VM" ssh 'sudo systemctl reboot' >/dev/null 2>&1 || true
    sleep 20
    for _ in $(seq 1 60); do "$VM" ssh true >/dev/null 2>&1 && break; sleep 5; done
}
SVC_UP="libre-chat:active/enabled nginx:active/enabled ollama:active/enabled"
SVC_OFF="libre-chat:inactive/disabled nginx:inactive/disabled ollama:inactive/disabled"
ALL_DOWN="libre-chat:false llmfit:true nginx:false ollama:false"

step "3b. service stop: dependents first, then nothing answers"
expect "every unit is active and enabled before" "$SVC_UP" "$(svc_words)"
expect "stop of the proxy while LibreChat runs is refused (exit 4)" 4 "$(rc_of 'sudo easy-cs-ai service stop proxy nginx')"
res="$(out 'sudo easy-cs-ai service stop proxy nginx 2>&1')"
check "the refusal names LibreChat" grep -q "libre-chat" <<<"$res"
expect "the refused stop changed nothing" "$SVC_UP" "$(svc_words)"
# the proxy fronts the model of the engine and LibreChat shows it: the engine is needed by both
expect "stop of the engine alone while they run is refused (exit 4)" 4 "$(rc_of 'sudo easy-cs-ai service stop engine ollama')"
res="$(out 'sudo easy-cs-ai service stop engine ollama 2>&1')"
check "the refusal names LibreChat and the proxy" grep -q "required by libre-chat nginx" <<<"$res"
expect "the refused stop changed nothing" "$SVC_UP" "$(svc_words)"
expect "stop of the engine with --force exits 0" 0 "$(rc_of 'sudo easy-cs-ai service stop engine ollama --force')"
expect "and only the engine is down" "libre-chat:true llmfit:true nginx:true ollama:false" "$(health_words)"
expect "start of the engine exits 0" 0 "$(rc_of 'sudo easy-cs-ai service start engine ollama')"
expect "stop --all --dry-run exits 0, without root" 0 "$(rc_of 'easy-cs-ai service stop --all --dry-run')"
expect "the dry run changed nothing" "$SVC_UP" "$(svc_words)"
expect "stop --all without root is refused (exit 4)" 4 "$(rc_of 'easy-cs-ai service stop --all')"
expect "stop --all exits 0" 0 "$(rc_of 'sudo easy-cs-ai service stop --all')"
expect "every unit is inactive, still enabled" "libre-chat:inactive/enabled nginx:inactive/enabled ollama:inactive/enabled" "$(svc_words)"
expect "status exits 6" 6 "$(rc_of 'sudo easy-cs-ai status')"
expect "the three components with a unit are not healthy" "$ALL_DOWN" "$(health_words)"
expect "nothing listens on 443" "" "$(listening 443)"
expect "nothing listens on 8443" "" "$(listening 8443)"
expect "stop --all again exits 0" 0 "$(rc_of 'sudo easy-cs-ai service stop --all')"
expect "start of LibreChat while the proxy is stopped is refused (exit 4)" 4 "$(rc_of 'sudo easy-cs-ai service start chat-interface libre-chat')"

step "   service start --all brings the stack back"
expect "start --all exits 0" 0 "$(rc_of 'sudo easy-cs-ai service start --all')"
expect "every unit is active and enabled" "$SVC_UP" "$(svc_words)"
check "the four components are healthy" all_healthy
expect "the model answers through LibreChat, after service start" reply "$(chat_through_libre_chat)"

step "   service disable --all, then a reboot: nothing comes back"
res="$(out 'sudo easy-cs-ai service disable --all 2>&1; echo rc=$?')"
expect "disable --all exits 0" rc=0 "$(tail -n1 <<<"$res")"
check "it warns that the containers of LibreChat restart with Docker" grep -q "restart with Docker" <<<"$res"
expect "LibreChat is stopped too, the other units keep running" \
    "libre-chat:inactive/disabled nginx:active/disabled ollama:active/disabled" "$(svc_words)"
reboot_vm
expect "after the reboot every unit is inactive and disabled" "$SVC_OFF" "$(svc_words)"
expect "no LibreChat container exists" 0 "$(containers)"
expect "status exits 6" 6 "$(rc_of 'sudo easy-cs-ai status')"
expect "nothing is healthy but llmfit" "$ALL_DOWN" "$(health_words)"
expect "nothing listens on 443" "" "$(listening 443)"

step "   service enable --all --now, then a reboot: the automatic start is back"
expect "enable --all --now exits 0" 0 "$(rc_of 'sudo easy-cs-ai service enable --all --now')"
expect "every unit is active and enabled" "$SVC_UP" "$(svc_words)"
check "the four components are healthy" all_healthy
expect "the account is still there" 200 "$(login_code)"
expect "the model answers through LibreChat, after enable --now" reply "$(chat_through_libre_chat)"
reboot_vm
check "LibreChat answers within 5 minutes" wait_ready
check "the four components are healthy" all_healthy
expect "every unit is active and enabled" "$SVC_UP" "$(svc_words)"
expect "the account is still there" 200 "$(login_code)"
expect "the model answers through LibreChat, after the reboot" reply "$(chat_through_libre_chat)"

step "   install, and the generated script, bring a disabled component back"
expect "disable --all --now exits 0" 0 "$(rc_of 'sudo easy-cs-ai service disable --all --now')"
expect "every unit is inactive and disabled" "$SVC_OFF" "$(svc_words)"
res="$(out 'sudo easy-cs-ai service disable chat-interface libre-chat --json 2>/dev/null')"
expect "disable of LibreChat already stopped only disables, and changes nothing" "unchanged false" \
    "$(jq -r '.[] | "\(.result) \(.implied_now)"' <<<"$res" | sort -u | paste -sd, -)"
res="$(out 'sudo easy-cs-ai install engine ollama --keep-options 2>&1; echo rc=$?')"
expect "install of the disabled engine exits 0" rc=0 "$(tail -n1 <<<"$res")"
check "it says it starts and enables the units again" grep -q "install starts and enables them again" <<<"$res"
expect "the engine is active and enabled, the others stay off" \
    "libre-chat:inactive/disabled nginx:inactive/disabled ollama:active/enabled" "$(svc_words)"
"$VM" run "$CONFIG" >"$WORK/apply-after-disable.log" 2>&1
expect "the generated script on a stopped stack exits 0" 0 "$?"
check "it says the stopped components are started again" grep -q "started again" "$WORK/apply-after-disable.log"
expect "every unit is active and enabled" "$SVC_UP" "$(svc_words)"
check "the four components are healthy" all_healthy
expect "the model answers through LibreChat" reply "$(chat_through_libre_chat)"

# --- 4. options and registration ----------------------------------------------------------------
# The --keep-options part is written, NOT RUN yet (needs the VM): docs/decision-reinstall-options.md. LibreChat
# first moves off its default ports, so that the options the next install does not repeat have a recorded
# value other than their default; then the registration is closed with --keep-options.

site_code() { out "curl -s --cacert $CERT -o /dev/null -w '%{http_code}' https://localhost:8443/health"; }
lc_params() { out 'sudo jq -cS .params /var/lib/easy-cs-ai/components/libre-chat.json'; }

step "4. an install again: --keep-options keeps what it does not repeat, closing the registration recreates only the api"
step "   LibreChat moves to other ports: the site follows"
"$VM" ssh "sudo easy-cs-ai install chat-interface libre-chat --port $LC_NEW_PORT --db-port $LC_NEW_DB_PORT >/dev/null 2>&1"
expect "exit 0" 0 "$?"
LC_PORT=$LC_NEW_PORT
expect "LibreChat listens on its new port" "127.0.0.1:$LC_NEW_PORT" "$(listening "$LC_NEW_PORT")"
expect "nothing listens on the old one" "" "$(listening 3080)"
expect "its database is published on its new port" "127.0.0.1:$LC_NEW_DB_PORT" "$(listening "$LC_NEW_DB_PORT")"
expect "the site answers through nginx" 200 "$(site_code)"
expect "the account still logs in" 200 "$(login_code)"
expect "the model answers through LibreChat, on its new port" reply "$(chat_through_libre_chat)"

step "   without --keep-options, --dry-run names each option that would go back to its default"
"$VM" ssh 'sudo easy-cs-ai install chat-interface libre-chat --allow-registration false --dry-run 2>&1' >"$WORK/reset.log"
expect "the dry run exits 0" 0 "$?"
check "it names the port" grep -q "port was $LC_NEW_PORT and goes back to its default 3080" "$WORK/reset.log"
check "it names the database port" grep -q "db-port was $LC_NEW_DB_PORT and goes back to its default 27017" "$WORK/reset.log"
expect "and changes nothing" "127.0.0.1:$LC_NEW_PORT" "$(listening "$LC_NEW_PORT")"

step "   closing the registration with --keep-options: the ports stay, only the api is recreated"
before="$(out "sudo docker inspect -f '{{.Id}}' easy-cs-ai-libre-chat-postgres-1")"
"$VM" ssh 'sudo easy-cs-ai install chat-interface libre-chat --keep-options --allow-registration false 2>&1' >"$WORK/keep-options.log"
expect "exit 0" 0 "$?"
expect "no option is announced as going back to its default" 0 "$(grep -c 'goes back to its default' "$WORK/keep-options.log")"
expect "the options not repeated keep their recorded value" \
    "{\"allow-registration\":\"false\",\"bind\":\"127.0.0.1\",\"db-port\":\"$LC_NEW_DB_PORT\",\"port\":\"$LC_NEW_PORT\"}" "$(lc_params)"
expect "LibreChat still listens on its port" "127.0.0.1:$LC_NEW_PORT" "$(listening "$LC_NEW_PORT")"
expect "its database still on its port" "127.0.0.1:$LC_NEW_DB_PORT" "$(listening "$LC_NEW_DB_PORT")"
expect "the database container is the same" "$before" "$(out "sudo docker inspect -f '{{.Id}}' easy-cs-ai-libre-chat-postgres-1")"
expect "a new account is refused" 403 "$(register_code Late late)"
expect "the existing account still logs in" 200 "$(login_code)"
expect "the site still answers" 200 "$(site_code)"
expect "the model still answers through LibreChat (the api recreated, its port kept)" reply "$(chat_through_libre_chat)"

# --- 5. uninstall and install again -------------------------------------------------------------

step "5. LibreChat uninstalled keeps its data, and finds it again"
out 'sudo cp /etc/easy-cs-ai/secrets/libre-chat-db.env /tmp/db.env.before' >/dev/null
"$VM" ssh 'sudo easy-cs-ai uninstall chat-interface libre-chat >/dev/null 2>&1'
expect "uninstall exits 0" 0 "$?"
expect "no container left" 0 "$(out 'sudo docker ps -a --format "{{.Names}}" | grep -c libre-chat')"
expect "the site is gone" 0 "$(out "ss -ltn | grep -c ':8443 '")"
expect "the database volume is kept" 1 "$(out 'sudo docker volume ls -q | grep -c pgdata')"
# its state went with it: the install takes the default ports again
LC_PORT=3080
"$VM" ssh 'sudo easy-cs-ai install chat-interface libre-chat --allow-registration false >/dev/null 2>&1'
expect "install exits 0" 0 "$?"
expect "it listens on its default port again" "127.0.0.1:3080" "$(listening 3080)"
expect "same database password" 0 "$(out 'sudo diff -q /tmp/db.env.before /etc/easy-cs-ai/secrets/libre-chat-db.env >/dev/null; echo $?')"
expect "the account survived" 200 "$(login_code)"
"$VM" ssh "sudo easy-cs-ai add '$MODEL' >/dev/null 2>&1"
expect "add links the model again" '["libre-chat"]' "$(out "sudo jq -c '.models[0].linked_to' /var/lib/easy-cs-ai/components/ollama.json")"
check "LibreChat answers" wait_ready
expect "the model answers through LibreChat again, in the account that survived" reply "$(chat_through_libre_chat)"

# --- 5b. the port and the address of Ollama ------------------------------------------------------
# Written, NOT RUN yet (needs the VM): the restart of the services after a change of the port or the bind of
# Ollama (docs/maintenance.md, "Change the options of a component"). The upstream of the proxy and the
# endpoint of LibreChat were written by `add` with the URL the engine had then, and nothing repoints them
# (decided: a warning only, never a repoint by the engine). The step checks the warning the install prints
# (and the `--dry-run` one), and that the chain still names the old address, which is what the warning says.
# Ollama stays there for steps 5c to 7. No conversation through LibreChat is checked here: the model does
# not answer through the proxy or LibreChat any more, and `remove` (5c) is the way out.

ollama_started() { out 'systemctl show -p ActiveEnterTimestampMonotonic --value ollama.service'; }

step "5b. Ollama moves to another port and address: the service restarts, the install warns that the proxy and LibreChat do not follow"
started="$(ollama_started)"
dry="$(out "sudo easy-cs-ai install engine ollama --port $OLLAMA_NEW_PORT --bind 0.0.0.0 --dry-run 2>&1")"
check "--dry-run warns that the model is wired to the old address" grep -q "is wired to the old one" <<<"$dry"
expect "--dry-run changes nothing" "$started" "$(ollama_started)"
res="$(out "sudo easy-cs-ai install engine ollama --port $OLLAMA_NEW_PORT --bind 0.0.0.0 2>&1; echo rc=\$?")"
expect "exit 0" rc=0 "$(tail -n1 <<<"$res")"
check "the install warns that the model is wired to the old address" grep -q "\[WARN\] ollama: the address changes from http://127.0.0.1:11434 to http://127.0.0.1:$OLLAMA_NEW_PORT, and $MODEL is wired to the old one" <<<"$res"
check "the warning names the way out (remove the model and add it again)" grep -q "remove the model and add it again" <<<"$res"
check "the service was restarted" test "$(ollama_started)" != "$started"
expect "it listens on every address, on the new port" yes "$(on_every_address "$OLLAMA_NEW_PORT")"
expect "nothing listens on the old port" "" "$(listening 11434)"
expect "the state records them" "{\"bind\":\"0.0.0.0\",\"port\":\"$OLLAMA_NEW_PORT\"}" "$(out 'sudo jq -cS .params /var/lib/easy-cs-ai/components/ollama.json')"
expect "the engine answers there" 200 "$(out "curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:$OLLAMA_NEW_PORT/api/version")"
expect "the model is kept" "[\"$MODEL\"]" "$(models)"
check "the four components are healthy" all_healthy

step "   the chain does not follow, as the warning says: the proxy and LibreChat keep the old address"
expect "the upstream of the proxy still points to the old port" "http://127.0.0.1:11434" \
    "$(out "sudo jq -r '.upstreams[] | select(.name == \"$UP\") | .url' /var/lib/easy-cs-ai/components/nginx.json")"
expect "the endpoint of LibreChat still points to the old port" "http://127.0.0.1:11434/v1" "$(lc_endpoint_url)"
check "the API no longer gets an answer from the model" test "$(api_chat)" != true
expect "LibreChat still lists the endpoint (remove, in 5c, takes it out)" true "$(lc_has_endpoint)"

# --- 5c. remove a model -------------------------------------------------------------------------
# Written, NOT RUN yet (needs the VM): docs/maintenance.md, "Remove a model". The model of the run is the only
# one: once removed, the stack serves none, which steps 6 and 7 do not need.

models_mb() { out 'sudo du -sm /usr/share/ollama/.ollama/models | cut -f1'; }

step "5c. remove takes the model out of LibreChat, the proxy and the engine"
mb="$(models_mb)"
"$VM" ssh "sudo easy-cs-ai remove '$MODEL' >/dev/null 2>&1"
expect "exit 0" 0 "$?"
expect "the engine no longer serves it" '[]' "$(models)"
expect "the state of the engine no longer names it" '[]' "$(out "sudo jq -c '[.models[].name]' /var/lib/easy-cs-ai/components/ollama.json")"
check "its files are deleted (the folder of the models shrinks)" test "$(models_mb)" -lt "$mb"
expect "the proxy no longer fronts it" '[]' "$(out 'sudo easy-cs-ai component proxy nginx list-upstreams' | jq -c '[.[].name]')"
expect "its path on the API is gone" 404 "$(api_code "/$UP/v1/models")"
expect "LibreChat no longer has its endpoint" '[]' "$(out 'sudo easy-cs-ai component chat-interface libre-chat list-endpoints' | jq -c '[.[].name]')"
check "LibreChat answers" wait_ready
expect "LibreChat no longer lists it" false "$(lc_has_endpoint)"
check "a message sent through LibreChat to its endpoint gets no reply (the chat route no longer knows it)" \
    test "$(chat_through_libre_chat)" != reply

step "   the rest still answers"
check "the four components are healthy" all_healthy
expect "the engine" 200 "$(out "curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:$OLLAMA_NEW_PORT/api/version")"
expect "the API without the key" 401 "$(out "curl -s --cacert $CERT -o /dev/null -w '%{http_code}' https://localhost/easy-cs-ai/health")"
expect "the API with the key" 200 "$(api_code /easy-cs-ai/health)"
expect "the site" 200 "$(site_code)"
expect "the account still logs in" 200 "$(login_code)"

# --- 5d. plans, flags and keys ------------------------------------------------------------------
# Run on a VM on 2026-12-19: the commands of docs/maintenance.md that no step had run before. The stack has no
# model here (5c removed it) and Ollama is on OLLAMA_NEW_PORT.

step "5d. status --json, a plan that changes nothing, --engine and --chat-interface, remove-endpoint, remove --all"
expect "status --json lists the four components" 4 "$(out 'sudo easy-cs-ai status --json' | jq 'length')"
# docs/spec-status-url.md: the URL column and `urls` of --json. The names of this stack are the loopback
# (server-name localhost): no address is `public` here, step 8 checks the public ones.
urls_of() { out 'sudo easy-cs-ai status --json' | jq -r --arg n "$1" '.[] | select(.name == $n) | [.urls[] | "\(.scope) \(.url)"] | join(", ")'; }
expect "urls of the proxy" "local https://localhost" "$(urls_of nginx)"
expect "urls of LibreChat: its site, then its local address" \
    "local https://localhost:8443/, local http://127.0.0.1:3080" "$(urls_of libre-chat)"
expect "urls of the engine follow its new port" "local http://127.0.0.1:$OLLAMA_NEW_PORT" "$(urls_of ollama)"
expect "llmfit has no address" "" "$(urls_of llmfit)"
table="$(out 'sudo easy-cs-ai status')"
check "the table ends with the URL column" grep -qE '^COMPONENT .* MODELS +URL$' <<<"$table"
check "the row of LibreChat ends with its two addresses" grep -qE '^libre-chat .* https://localhost:8443/, http://127\.0\.0\.1:3080$' <<<"$table"
check "the row of llmfit ends with -" grep -qE '^llmfit .* -$' <<<"$table"
"$VM" ssh "sudo easy-cs-ai add '$MODEL' --dry-run >/dev/null 2>&1"
expect "add --dry-run exits 0" 0 "$?"
expect "add --dry-run changed nothing: the engine serves no model" '[]' "$(models)"
expect "and the proxy fronts none" '[]' "$(out 'sudo easy-cs-ai component proxy nginx list-upstreams' | jq -c '[.[].name]')"
"$VM" ssh "sudo easy-cs-ai add llama3.1:405b --force --dry-run >/dev/null 2>&1"
expect "add --dry-run --force of a model that does not fit exits 0 (the plan; the refusal is a real add, in bats)" 0 "$?"
expect "it changed nothing" '[]' "$(models)"
"$VM" ssh "sudo easy-cs-ai add '$MODEL' --engine ollama --chat-interface libre-chat >/dev/null 2>&1"
expect "add --engine ollama --chat-interface libre-chat exits 0" 0 "$?"
expect "the engine serves the model" "[\"$MODEL\"]" "$(models)"
expect "the proxy fronts it" "[\"$UP\"]" "$(out 'sudo easy-cs-ai component proxy nginx list-upstreams' | jq -c '[.[].name]')"
expect "LibreChat shows it" "[\"$UP\"]" "$(out 'sudo easy-cs-ai component chat-interface libre-chat list-endpoints' | jq -c '[.[].name]')"
check "LibreChat answers" wait_ready
"$VM" ssh "sudo easy-cs-ai component chat-interface libre-chat remove-endpoint '$UP' >/dev/null 2>&1"
expect "remove-endpoint exits 0" 0 "$?"
expect "LibreChat no longer shows it" '[]' "$(out 'sudo easy-cs-ai component chat-interface libre-chat list-endpoints' | jq -c '[.[].name]')"
expect "the engine still serves it (remove-endpoint unlinks only)" "[\"$MODEL\"]" "$(models)"
check "LibreChat answers" wait_ready
"$VM" ssh 'sudo easy-cs-ai remove --all >/dev/null 2>&1'
expect "remove --all exits 0" 0 "$?"
expect "the engine serves no model" '[]' "$(models)"
expect "the proxy fronts none" '[]' "$(out 'sudo easy-cs-ai component proxy nginx list-upstreams' | jq -c '[.[].name]')"
"$VM" ssh 'sudo easy-cs-ai remove --all >/dev/null 2>&1'
expect "remove --all again, with nothing to remove, exits 0" 0 "$?"
check "the four components are healthy" all_healthy

step "   rotate-key --api-key-file: the given key replaces the old one, an invalid key changes nothing"
OLD_API_KEY="$(out 'sudo easy-cs-ai component proxy nginx show-key')"
GIVEN_KEY="lifecycle-$(head -c 12 /dev/urandom | od -An -tx1 | tr -d ' \n')"
"$VM" ssh "printf '%s' '$GIVEN_KEY' | sudo easy-cs-ai component proxy nginx rotate-key --api-key-file - >/dev/null 2>&1"
expect "rotate-key --api-key-file - exits 0" 0 "$?"
expect "show-key prints the given key" "$GIVEN_KEY" "$(out 'sudo easy-cs-ai component proxy nginx show-key')"
key_code() { out "curl -s --cacert $CERT -o /dev/null -w '%{http_code}' -H 'Authorization: Bearer $1' https://localhost/easy-cs-ai/health"; }
expect "the old key gets a 401" 401 "$(key_code "$OLD_API_KEY")"
expect "the given key gets a 200" 200 "$(key_code "$GIVEN_KEY")"
"$VM" ssh "printf '%s' short | sudo easy-cs-ai component proxy nginx rotate-key --api-key-file - >/dev/null 2>&1"
expect "an invalid key exits 2" 2 "$?"
expect "and the key is unchanged" "$GIVEN_KEY" "$(out 'sudo easy-cs-ai component proxy nginx show-key')"
check "the four components are healthy" all_healthy

# --- 6. a failed install ------------------------------------------------------------------------

step "6. an install that fails is reported and cleaned"
"$VM" ssh 'sudo easy-cs-ai uninstall chat-interface libre-chat >/dev/null 2>&1'
"$VM" ssh 'sudo easy-cs-ai install chat-interface libre-chat --allow-registration false --health-timeout 1 >/dev/null 2>&1'
expect "the health check fails with exit 6" 6 "$?"
expect "no state is recorded" 0 "$(out 'ls /var/lib/easy-cs-ai/components | grep -c libre-chat')"
expect "a pending manifest is left" 1 "$(out 'ls /var/lib/easy-cs-ai/pending | grep -c libre-chat')"
expect "status reports it" 1 "$(out 'sudo easy-cs-ai status 2>&1 | grep -c "failed install pending"')"
"$VM" ssh 'sudo easy-cs-ai uninstall chat-interface libre-chat >/dev/null 2>&1'
expect "uninstall cleans it" 0 "$(out 'ls /var/lib/easy-cs-ai/pending | wc -l')"
"$VM" ssh 'sudo easy-cs-ai install chat-interface libre-chat --allow-registration false >/dev/null 2>&1'
expect "a normal install then resumes" 0 "$?"
check "healthy again" all_healthy


step "   --purge of one component: the database, the images and the secrets of LibreChat go, the rest stays"
"$VM" ssh 'sudo easy-cs-ai uninstall chat-interface libre-chat --purge >/dev/null 2>&1'
expect "uninstall chat-interface libre-chat --purge exits 0" 0 "$?"
# shellcheck disable=SC2016 # the command runs on the VM
expect "no container, volume or image of LibreChat is left" "0 0 0" "$(out 'echo "$(sudo docker ps -a -q | wc -l) $(sudo docker volume ls -q | wc -l) $(sudo docker images -q | wc -l)"')"
expect "its secrets are gone" 0 "$(out 'ls /etc/easy-cs-ai/secrets | grep -c libre-chat')"
expect "the proxy and the engine stay" "nginx.json ollama.json" "$(out 'cd /var/lib/easy-cs-ai/components && ls nginx.json ollama.json | paste -sd" "')"
"$VM" ssh 'sudo easy-cs-ai install chat-interface libre-chat --allow-registration false >/dev/null 2>&1'
expect "LibreChat can be installed again after its purge" 0 "$?"
check "healthy again" all_healthy

# --- 7. everything out --------------------------------------------------------------------------

step "7. uninstall --all --purge leaves the machine as found"
"$VM" ssh 'sudo easy-cs-ai uninstall --all --purge >/dev/null 2>&1'
expect "exit 0" 0 "$?"
expect "nothing of the project is left (state, files, units, nginx, docker, ollama, llmfit, ports)" \
    "state 0 0;files 0;units 0;nginx 0 0;docker 0 0 0;ollama 0 none;llmfit 0;ports 0;" "$(leftovers)"


# --- 8. the default stack -----------------------------------------------------------------------

step "8. install --defaults installs the default stack and its default model"
DEFAULT_MODEL="$(awk '$1 == "ollama" {print $2}' "$HERE/../../install_scripts/default-models.conf")"
UPD="ollama-$(printf '%s' "$DEFAULT_MODEL" | tr -c 'a-z0-9.\n' '-')"
"$VM" ssh 'sudo easy-cs-ai install --defaults 2>&1' >"$WORK/defaults.log"
expect "install --defaults exits 0" 0 "$?"
check "the four components are healthy" all_healthy
check "the engines and chat interfaces without a script are skipped with a warning, not an error" grep -q 'WARN' "$WORK/defaults.log"
expect "the default model is the only model" "$DEFAULT_MODEL" "$(out 'sudo easy-cs-ai component engine ollama list-models' | jq -r '[.[].name] | join(",")')"
expect "it is linked to LibreChat" '["libre-chat"]' "$(out "sudo jq -c '.models[0].linked_to' /var/lib/easy-cs-ai/components/ollama.json")"
expect "API without the key" 401 "$(out "curl -sk -o /dev/null -w '%{http_code}' https://\$(hostname)/$UPD/v1/models")"
expect "API with the key" 200 "$(out "curl -sk -o /dev/null -w '%{http_code}' -H \"Authorization: Bearer \$(sudo easy-cs-ai component proxy nginx show-key)\" https://\$(hostname)/$UPD/v1/models")"
# the database went with step 7: the account of the run is registered again (the registration is open by default)
expect "registration is open on the default stack" 200 "$(register_code Lifecycle lifecycle)"
expect "the default model answers through LibreChat (its chat route, the test account)" reply "$(chat_through_libre_chat "$UPD" "$DEFAULT_MODEL")"
# docs/spec-status-url.md: the default server name is the hostname: the first address of the proxy and of the
# chat interface is public, and it answers
first_url() { out 'sudo easy-cs-ai status --json' | jq -r --arg t "$1" '.[] | select(.type == $t) | .urls[0] | "\(.scope) \(.url)"'; }
API_URL="$(first_url proxy)" SITE_URL="$(first_url chat-interface)"
expect "the first URL of the proxy is public" public "${API_URL%% *}"
expect "the first URL of the chat interface is public" public "${SITE_URL%% *}"
expect "the URL of the proxy answers 401 without the key" 401 "$(out "curl -sk -o /dev/null -w '%{http_code}' ${API_URL#* }/easy-cs-ai/health")"
expect "the URL of the proxy answers 200 with it" 200 "$(out "curl -sk -o /dev/null -w '%{http_code}' -H \"Authorization: Bearer \$(sudo easy-cs-ai component proxy nginx show-key)\" ${API_URL#* }/easy-cs-ai/health")"
expect "the URL of the chat interface answers" 200 "$(out "curl -sk -o /dev/null -w '%{http_code}' ${SITE_URL#* }health")"
"$VM" ssh 'sudo easy-cs-ai install --defaults >/dev/null 2>&1'
expect "the same command again exits 0" 0 "$?"
expect "and adds no model" 1 "$(out 'sudo easy-cs-ai component engine ollama list-models' | jq 'length')"
check "still healthy" all_healthy
"$VM" ssh 'sudo easy-cs-ai uninstall --all --dry-run >/dev/null 2>&1'
expect "uninstall --all --dry-run exits 0" 0 "$?"
check "and changed nothing: the four components are healthy" all_healthy
"$VM" ssh 'sudo easy-cs-ai uninstall --all >/dev/null 2>&1'
expect "uninstall --all (no --purge) exits 0" 0 "$?"
expect "no component is installed" 0 "$(out 'ls /var/lib/easy-cs-ai/components 2>/dev/null | wc -l')"
check "the data is kept: the database volume of LibreChat" test "$(out 'sudo docker volume ls -q | wc -l')" -gt 0
check "the data is kept: the models of the engine" test "$(out 'sudo du -sm /usr/share/ollama/.ollama/models 2>/dev/null | cut -f1')" -gt 0
"$VM" ssh 'sudo easy-cs-ai install --defaults >/dev/null 2>&1'
expect "install --defaults finds it all again, exit 0" 0 "$?"
check "the four components are healthy" all_healthy
expect "the model is served again" "$DEFAULT_MODEL" "$(out 'sudo easy-cs-ai component engine ollama list-models' | jq -r '[.[].name] | join(",")')"
"$VM" ssh 'sudo easy-cs-ai uninstall --all --purge >/dev/null 2>&1'
expect "uninstall --all --purge exits 0" 0 "$?"
expect "nothing of the project is left" \
    "state 0 0;files 0;units 0;nginx 0 0;docker 0 0 0;ollama 0 none;llmfit 0;ports 0;" "$(leftovers)"

# --- summary ------------------------------------------------------------------------------------

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
if ((FAIL > 0)); then
    printf '  - %s\n' "${FAILED[@]}"
    KEEP=1 # look at what failed
    exit 1
fi
