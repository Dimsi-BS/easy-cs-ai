#!/usr/bin/env bash
# The inference engine on one real VM and the web interface on another, with assertions, see
# tests/integration/README.md and docs/spec-multi-vm.md.
#
#   multi-vm.sh [--keep]
#
# Two VMs of vm.sh on one network (`ecsai-engine` and `ecsai-web`), created if absent: the engine VM
# holds llmfit, nginx, Ollama and a model, the web VM nginx and LibreChat (the topology of rc4). The
# scripts are generated once from one configuration that names its two VMs and links the web VM to
# the engine VM: the install script of each VM runs (phase 1, the engine VM first, which writes its
# link file), the link file is copied to the web VM and its link script runs (phase 2). A second
# endpoint to the same model is then added on the web VM by hand, with the commands of the component,
# which stay tested (`add-endpoint`, then `relink --endpoint`).
# Each endpoint is checked down to a conversation through the chat route of LibreChat, with a test account
# (chat_through_librechat; written, not run on a VM), after the link, the update, the second run, `rotate` and `replace`.
# Then (written, not run) `rotate` (the key rotated, relink) and `replace` (the engine VM replaced, relink) with no new generation.
# Leaves both machines empty (`uninstall --all --purge`), unless --keep or a failure. Exit 0 when every
# check passes.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VM="$HERE/vm.sh"
WORK="${ECSAI_VM_DIR:-$HOME/.cache/easy-cs-ai-vm}"
MODEL="${ECSAI_TEST_MODEL:-llama3.2:1b}"
ENDPOINT_MANUAL=engine-llm
KEEP=0
[[ "${1:-}" != --keep ]] || KEEP=1

export ECSAI_VM_NETWORK="${ECSAI_VM_NETWORK:-ecsai-net}"
ENGINE_VM="${ECSAI_ENGINE_VM:-ecsai-engine}"
WEB_VM="${ECSAI_WEB_VM:-ecsai-web}"

# the two endpoints of the web VM, both to the model of the engine VM: the link script names its own
# <chat VM>-<engine>-<model>, the second is added by hand
slug() { tr '[:upper:]' '[:lower:]' <<<"$1" | sed 's/[^a-z0-9.-]/-/g'; }
LINK_ENDPOINT="web-ollama-$(slug "$MODEL")"
ENDPOINTS=("$LINK_ENDPOINT" "$ENDPOINT_MANUAL")
# label_of <endpoint>: how the assertions below name it
label_of() { if [[ "$1" == "$LINK_ENDPOINT" ]]; then printf 'link script'; else printf 'by hand'; fi; }
keyvar_of() { tr 'a-z.-' 'A-Z__' <<<"$1" | sed 's/^/EASY_CS_AI_KEY_/'; }

# E <vm.sh args>, W <vm.sh args>: vm.sh for the engine VM and for the web VM
E() { ECSAI_VM_NAME="$ENGINE_VM" ECSAI_VM_MEMORY="${ECSAI_ENGINE_MEMORY:-4096}" ECSAI_VM_DISK="${ECSAI_ENGINE_DISK:-20}" "$VM" "$@"; }
W() { ECSAI_VM_NAME="$WEB_VM" ECSAI_VM_MEMORY="${ECSAI_WEB_MEMORY:-3072}" ECSAI_VM_DISK="${ECSAI_WEB_DISK:-24}" "$VM" "$@"; }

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

# out <E|W> <command run on that VM>: its output. SSH answers 255 when the connection itself
# fails (right after a reboot, for instance), which is retried: the command never ran.
out() {
    local side="$1" res rc _
    for _ in 1 2 3 4; do
        res="$("$side" ssh "$2" 2>/dev/null)"
        rc=$?
        [[ $rc -ne 255 ]] && break
        sleep 5
    done
    printf '%s\n' "$res"
}

# script_out <E|W>: the output of the commands read on stdin, run on that VM. Nothing secret
# goes on a command line this way: the script travels over the SSH connection.
script_out() { "$1" ssh 2>/dev/null; }

healthy() { # <E|W> <number of components>
    out "$1" 'sudo easy-cs-ai --json status' | jq -e --argjson n "$2" 'length == $n and all(.[]; .healthy == true)' >/dev/null
}

login_code() { out "$1" "curl -s -o /dev/null -w '%{http_code}' -X POST http://127.0.0.1:3080/api/auth/login -H 'Content-Type: application/json' -d '{\"email\":\"multivm@example.test\",\"password\":\"$PW\"}'"; }
register_code() { out "$1" "curl -s -o /dev/null -w '%{http_code}' -X POST http://127.0.0.1:3080/api/auth/register -H 'Content-Type: application/json' -d '{\"name\":\"Multi VM\",\"username\":\"multivm\",\"email\":\"multivm@example.test\",\"password\":\"$PW\",\"confirm_password\":\"$PW\"}'"; }

# endpoints_of_librechat <E|W>: the names of the endpoints LibreChat lists for the test account
endpoints_of_librechat() { out "$1" "TOK=\$(curl -s -X POST http://127.0.0.1:3080/api/auth/login -H 'Content-Type: application/json' -d '{\"email\":\"multivm@example.test\",\"password\":\"$PW\"}' | jq -r .token); curl -s http://127.0.0.1:3080/api/endpoints -H \"Authorization: Bearer \$TOK\" | jq -r 'keys | join(\",\")'"; }

wait_ready() { # <E|W>, LibreChat, up to 5 minutes
    local _
    for _ in $(seq 1 60); do
        [[ "$(out "$1" "curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:3080/readyz")" == 200 ]] && return 0
        sleep 5
    done
    return 1
}

# shellcheck disable=SC2016 # the command is meant to be expanded on the VM, not here
leftovers() { # <E|W>
    out "$1" 'echo "state $(ls /var/lib/easy-cs-ai/components 2>/dev/null | wc -l) $(ls /var/lib/easy-cs-ai/pending 2>/dev/null | wc -l)
files $(sudo find /etc/easy-cs-ai -type f 2>/dev/null | wc -l)
units $(ls /etc/systemd/system | grep -cE "ollama|librechat")
nginx $(ls /etc/nginx/conf.d | wc -l) $(ls -d /etc/nginx/easy-cs-ai 2>/dev/null | wc -l)
docker $(sudo docker ps -a -q 2>/dev/null | wc -l) $(sudo docker volume ls -q 2>/dev/null | wc -l) $(sudo docker images -q 2>/dev/null | wc -l)
ollama $(ls /usr/local/bin/ollama /usr/local/lib/ollama 2>/dev/null | wc -l) $(id ollama >/dev/null 2>&1 && echo user || echo none)
llmfit $(command -v llmfit | wc -l)
ports $(ss -ltn | awk "NR>1 {print \$4}" | grep -cE ":(443|8443|3080|27017|11434)$")"' | tr '\n' ';'
}

EMPTY="state 0 0;files 0;units 0;nginx 0 0;docker 0 0 0;ollama 0 none;llmfit 0;ports 0;"

cleanup() {
    if ((!KEEP)); then
        printf '\n== clean-up ==\n'
        E ssh 'sudo easy-cs-ai uninstall --all --purge >/dev/null 2>&1; true' || true
        W ssh 'sudo easy-cs-ai uninstall --all --purge >/dev/null 2>&1; rm -f /tmp/engine.key /tmp/engine.crt; true' || true
    fi
}
trap cleanup EXIT

# chat_from_container <endpoint> <extra docker exec options>: the call LibreChat makes for that endpoint of the web
# VM: the URL of the engine, the key from its environment, the certificate from the bundle it trusts
# (NODE_EXTRA_CA_CERTS), with Node as it runs in the image.
chat_from_container() {
    script_out W <<EOF
sudo docker exec -i $2 easy-cs-ai-librechat-api-1 node - '$LINK_URL' '$MODEL' <<'JS'
const [url, model] = process.argv.slice(2);
fetch(url + '/chat/completions', {
  method: 'POST',
  headers: { 'content-type': 'application/json', authorization: 'Bearer ' + process.env.$(keyvar_of "$1") },
  body: JSON.stringify({ model, messages: [{ role: 'user', content: 'Say hello.' }], max_tokens: 16, stream: false }),
}).then(async (r) => {
  const j = await r.json();
  console.log(r.status, ((j.choices || [{ message: { content: '' } }])[0].message.content || '').length > 0);
}).catch((e) => console.log('error', (e.cause && e.cause.code) || e.message));
JS
EOF
}

# chat_through_librechat <endpoint>: a conversation through the chat route of LibreChat on the web VM, as its web
# page holds one (the routes of LibreChat 0.8.7, the version librechat.sh pins). The test account logs in, the
# message is posted to the endpoint (POST /api/agents/chat/<endpoint>: the generation starts on the server, the
# answer is its stream and conversation ids), the SSE stream of the generation is followed until its final event (a
# 404 when it is already over), then the conversation is read back (GET /api/messages/<conversation>). Prints `reply`
# when the conversation holds a reply of the model with text and no error, else what went wrong. An error of the
# engine (a refused key or certificate) is no failed request: LibreChat stores it as an error part of the reply. The
# password goes on the standard input of curl, never on a command line.
chat_through_librechat() {
    {
        printf 'endpoint=%q model=%q\n' "$1" "$MODEL"
        printf 'login=%q\n' "$(jq -nc --arg p "$PW" '{email: "multivm@example.test", password: $p}')"
        cat <<'SH'
api=http://127.0.0.1:3080/api
tok="$(printf '%s' "$login" | curl -s -X POST "$api/auth/login" -H 'Content-Type: application/json' --data-binary @- | jq -r '.token // empty' 2>/dev/null)"
[[ -n "$tok" ]] || { echo 'the test account does not log in'; exit 0; }
body="$(jq -nc --arg id "$(cat /proc/sys/kernel/random/uuid)" --arg e "$endpoint" --arg m "$model" '{
    text: "Say hello in one short sentence.", sender: "User", isCreatedByUser: true, messageId: $id,
    parentMessageId: "00000000-0000-0000-0000-000000000000", conversationId: null,
    endpoint: $e, endpointType: "custom", model: $m }')"
started="$(curl -s -X POST "$api/agents/chat/$endpoint" -H "Authorization: Bearer $tok" -H 'Content-Type: application/json' -d "$body")"
stream_id="$(jq -r '.streamId // empty' <<<"$started" 2>/dev/null)"
convo="$(jq -r '.conversationId // empty' <<<"$started" 2>/dev/null)"
if [[ -z "$stream_id" || -z "$convo" ]]; then
    echo "the chat route started no generation: $(tr -s '\n' ' ' <<<"$started" | head -c 200)"
    exit 0
fi
stream="$(curl -sN --max-time 300 "$api/agents/chat/stream/$stream_id" -H "Authorization: Bearer $tok")"
case "$stream" in
*'"final":true'*) how='final event' ;;
*'event: error'*) how="error event: $(grep -m1 '^data:' <<<"$stream" | head -c 200)" ;;
*'Stream not found'*) how='over before the stream was followed' ;;
*) how='no final event within 300 s' ;;
esac
curl -s "$api/messages/$convo" -H "Authorization: Bearer $tok" | jq -r --arg how "$how" '
    def text_of: ([.content[]? | select(.type == "text") | .text | if type == "object" then .value else . end | strings] | join("")) + ((.text // "") | strings);
    if type != "array" then "the conversation cannot be read (\($how))"
    else [.[] | select(.isCreatedByUser == false)] as $r
        | if ($r | length) == 0 then "no reply in the conversation (\($how))"
          elif any($r[]; .error == true or any(.content[]?; .type == "error")) then
              "an error in the reply (\($how)): " + ([$r[] | .content[]? | select(.type == "error") | .error | tostring] | join(" ") | gsub("\\s+"; " ") | .[0:200])
          elif any($r[]; (text_of | length) > 0) then "reply"
          else "an empty reply (\($how))" end
    end' 2>/dev/null || echo "the conversation cannot be read ($how)"
SH
    } | script_out W
}

# put_engine_files: the key and the certificate of the engine VM ($KEY, $CERT) in /tmp/engine.key and /tmp/engine.crt
# on the web VM (mode 600), as an administrator copies them for the commands typed by hand. They travel on the
# standard input of the SSH connection, never on a command line.
put_engine_files() {
    script_out W <<EOF
umask 077
cat > /tmp/engine.key <<'K'
$KEY
K
cat > /tmp/engine.crt <<'C'
$CERT
C
EOF
}

# created_by_of <endpoint>: who made that endpoint of the web VM, as list-endpoints says (`link-script`, or `null`
# for an endpoint added by hand)
created_by_of() { out W 'sudo easy-cs-ai component chat-interface librechat list-endpoints' | jq -r --arg e "$1" '.[] | select(.name == $e) | .created_by'; }

# endpoint_checks <endpoint>: what an endpoint of the web VM to the engine VM must be, whoever made it: listed by
# LibreChat, its key a secret of its own, the call of the api container answered, and a conversation through LibreChat
endpoint_checks() {
    local ep="$1" label secret_env listed
    label="$(label_of "$ep")"
    case ",$(endpoints_of_librechat W)," in *",$ep,"*) listed=yes ;; *) listed=no ;; esac
    expect "$label: LibreChat lists the endpoint $ep" yes "$listed"
    secret_env="/etc/easy-cs-ai/secrets/librechat-endpoint-$ep.env"
    expect "$label: the key is a secret of its own: mode 600" 600 "$(out W "sudo stat -c %a $secret_env")"
    # shellcheck disable=SC2016 # expanded on the VM
    expect "$label: the key is nowhere else in the configuration or the state" 0 \
        "$(out W 'K=$(sudo cut -d= -f2- '"$secret_env"'); sudo grep -rqF -- "$K" /etc/easy-cs-ai/librechat /var/lib/easy-cs-ai; echo $((1 - $?))')"
    expect "$label: the api container has the key in its environment" 1 "$(out W "sudo docker exec easy-cs-ai-librechat-api-1 printenv $(keyvar_of "$ep") | grep -c .")"
    expect "$label: the engine answers the api container through HTTPS, the key and the certificate of the bundle" "200 true" "$(chat_from_container "$ep" '')"
    expect "$label: the model answers a message sent through LibreChat (its chat route, the test account)" reply "$(chat_through_librechat "$ep")"
}

# --- the VMs and the configuration ----------------------------------------------------------------

step "the two VMs, on one network"
for side in E W; do
    if [[ "$("$side" status)" == "no VM"* ]]; then "$side" create; fi
    "$side" start
done

CONFIG="$WORK/multi-vm.json"
cat >"$CONFIG" <<EOF
{
  "schema_version": 2,
  "vms": [
    { "name": "engine", "components": [
        { "component": "provisioning/llmfit" },
        { "component": "proxy/nginx" },
        { "component": "engine/ollama", "name": "ollama", "models": [ { "model": "$MODEL", "name": "$MODEL" } ] } ] },
    { "name": "web", "components": [
        { "component": "proxy/nginx", "options": { "server-name": "localhost" } },
        { "component": "chat-interface/librechat", "name": "librechat" } ] }
  ],
  "links": [
    { "model": { "vm_ref": "engine", "component_ref": "ollama", "model_ref": "$MODEL" },
      "chat_interface": { "vm_ref": "web", "component_ref": "librechat" } }
  ]
}
EOF
# whatever a previous run left: both machines must start empty
E ssh 'sudo easy-cs-ai uninstall --all --purge >/dev/null 2>&1; true' || true
W ssh 'sudo easy-cs-ai uninstall --all --purge >/dev/null 2>&1; true' || true

step "the configuration is valid, and the validation gives the steps left to do"
validation="$(EASY_CS_AI_HOME="$HERE/../../install_scripts" bash "$HERE/../../package/bin/easy-cs-ai" config validate "$CONFIG" --target fresh --json 2>/dev/null)"
expect "the configuration is valid" true "$(jq -r '.ok' <<<"$validation")"
expect "four steps are given (the install scripts, the network, the copy of the link file, the link script)" \
    "run-install,allow-network,copy-link-file,run-link" "$(jq -r '[.next_steps[].id] | join(",")' <<<"$validation")"
expect "the address of the engine VM is announced as unknown (self-signed, no server name)" '["engine"]' "$(jq -c '[.warnings[] | select(.code == "engine_address_unknown") | .vm_ref]' <<<"$validation")"

# --- 1. each script on its VM, the engine VM first --------------------------------------------------

step "the install script (phase 1) of each VM: the engine VM, then the web VM, one generation"
E run "$CONFIG" --vm engine
expect "the engine script exits 0" 0 "$?"
W run "$CONFIG" --vm web --reuse
expect "the web script exits 0" 0 "$?"
check "the engine VM: llmfit, nginx and Ollama are healthy" healthy E 3
check "the web VM: nginx and LibreChat are healthy" healthy W 2
expect "the model is on the engine VM" "$MODEL" "$(out E 'sudo easy-cs-ai component engine ollama list-models' | jq -r '.[0].name')"
expect "nothing of the web VM is on the engine VM (no Docker container)" 0 "$(out E 'sudo docker ps -q 2>/dev/null | wc -l')"
expect "each VM has the header of its script" "VM: engine (1 of 2)|VM: web (2 of 2)" \
    "$(grep -h '^# VM:' "$WORK/last-generation/easy-cs-ai-1-install-engine.sh" "$WORK/last-generation/easy-cs-ai-1-install-web.sh" | sed 's/^# //' | paste -sd'|')"
expect "nothing of the engine VM is on the web VM (no Ollama)" 0 "$(out W 'command -v ollama | wc -l')"
expect "three containers run on the web VM" 3 "$(out W 'sudo docker ps -q | wc -l')"

step "   the web VM comes up with no model in its list"
expect "registration is open on the web VM" 200 "$(register_code W)"
expect "the account logs in on the web VM" 200 "$(login_code W)"
case ",$(endpoints_of_librechat W)," in *",$LINK_ENDPOINT,"* | *",$ENDPOINT_MANUAL,"*) listed=yes ;; *) listed=no ;; esac
expect "LibreChat does not list the model of the engine VM yet" no "$listed"

# --- 2. the link file, as the next steps say ---------------------------------------------------------

step "the link file of the engine VM, written by its install script, is copied here (never printed)"
LINKFILE="$WORK/link-engine.json"
(umask 077; out E 'sudo cat /var/lib/easy-cs-ai/link-engine.json' >"$LINKFILE")
expect "the link file is mode 600 on the engine VM" 600 "$(out E 'sudo stat -c %a /var/lib/easy-cs-ai/link-engine.json')"
GENERATION="$(sed -n "/<<'EASY_CS_AI_BUNDLE'/,/^EASY_CS_AI_BUNDLE\$/p" "$WORK/last-generation/easy-cs-ai-1-install-engine.sh" | sed '1d;$d' | jq -r .generation)"
expect "it names the generation of the scripts" "$GENERATION" "$(jq -r '.generation' "$LINKFILE")"
expect "it holds one model, the one that is linked" 1 "$(jq '.models | length' "$LINKFILE")"
expect "it holds the link that leaves the VM, to the web VM" '["web"]' "$(jq -c '[.links[].to.vm]' "$LINKFILE")"
# derive_link_target: from $LINKFILE (the link file of the engine VM as it is now): the key, the certificate and the URL
# the web VM reaches it at. The name of the engine VM may be unknown to the DNS of the network (it is on this one): an
# address of the engine VM that the certificate covers goes in place of the host, and is given to the link script (and
# to relink) with --host. The lookup is made on the web VM, the one that connects.
derive_link_target() {
    KEY="$(jq -r '.api_key' "$LINKFILE")"
    CERT="$(jq -r '.proxy.certificate' "$LINKFILE")"
    NAMES="$(jq -c '.proxy.certificate_names' "$LINKFILE")"
    URL="$(jq -r '.models[0].url' "$LINKFILE")"
    HOST="$(sed -E 's#^https://([^/:]+).*#\1#' <<<"$URL")"
    LINK_URL="$URL"
    LINK_HOST=""
    if [[ "$(out W "getent hosts $HOST | wc -l")" == 0 ]]; then
        ADDR="$(jq -r 'map(select(test("^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$") and . != "127.0.0.1"))[0]' <<<"$NAMES")"
        LINK_URL="${URL/\/\/$HOST/\/\/$ADDR}"
        LINK_HOST="$ADDR"
        printf '  note  %s is not known to the DNS of the network: the address %s, which the certificate covers, is used instead\n' "$HOST" "$ADDR"
    fi
}
derive_link_target
check "the URL is a public one, not the loopback of the engine" test "$HOST" != 127.0.0.1 -a "$HOST" != localhost
# shellcheck disable=SC2016 # a jq program
check "the host of the URL is one of the names the certificate covers" jq -e --arg h "$HOST" 'index($h) != null' <<<"$NAMES"
check "the certificate covers an address of the engine VM too" jq -e 'any(.[]; test("^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$") and . != "127.0.0.1")' <<<"$NAMES"

step "the web VM reaches the engine VM on its HTTPS port"
put_engine_files
expect "without the key: 401" 401 "$(out W "curl -s --cacert /tmp/engine.crt -o /dev/null -w '%{http_code}' $LINK_URL/models")"
expect "with the key: 200" 200 "$(out W "curl -s --cacert /tmp/engine.crt -o /dev/null -w '%{http_code}' -H \"Authorization: Bearer \$(cat /tmp/engine.key)\" $LINK_URL/models")"
expect "without the certificate the self-signed one is refused (verification is never off)" 60 "$(out W "curl -s -o /dev/null $LINK_URL/models; echo \$?")"
W ssh 'rm -f /tmp/engine.key /tmp/engine.crt' >/dev/null 2>&1

# --- 3. the link: the link script, then a second endpoint by hand ------------------------------------

step "link the model on the web VM: the link script, with the link file"
# a host that does not resolve here is the address the certificate covers: given to the script
host_args=()
[[ -z "$LINK_HOST" ]] || host_args=(--host "engine=$LINK_HOST")
linkout="$(W link "$CONFIG" --vm web "${host_args[@]}" "$LINKFILE" 2>&1)"
rc=$?
# what the script says (it never prints the key) is shown when it fails
((rc == 0)) || printf '%s\n' "$linkout" | tail -30 | sed 's/^/    | /'
expect "the link script exits 0" 0 "$rc"
check "LibreChat is ready again" wait_ready W
expect "link script: the endpoint is marked as created by the link script" link-script "$(created_by_of "$LINK_ENDPOINT")"
# shellcheck disable=SC2016 # a jq program
check "link script: its URL is the HTTPS URL of the model on the engine VM" jq -e --arg e "$LINK_ENDPOINT" '.[] | select(.name == $e) | .url | test("^https://.+/ollama-.+/v1$")' \
    <<<"$(out W 'sudo easy-cs-ai component chat-interface librechat list-endpoints')"
endpoint_checks "$LINK_ENDPOINT"
res_without_bundle="$(chat_from_container "$LINK_ENDPOINT" '-e NODE_EXTRA_CA_CERTS=')"
check "without the bundle the certificate is refused: the verification is on" test "${res_without_bundle%% *}" = error

step "a second endpoint to the same model on the web VM: by hand, with the commands of the component"
LINK_EP_BEFORE="$(out W 'sudo easy-cs-ai component chat-interface librechat list-endpoints' | jq -c --arg e "$LINK_ENDPOINT" '.[] | select(.name == $e)')"
put_engine_files
W ssh "sudo easy-cs-ai component chat-interface librechat add-endpoint $ENDPOINT_MANUAL '$LINK_URL' --model '$MODEL' --api-key-file /tmp/engine.key --ca-file /tmp/engine.crt >/dev/null 2>&1"
expect "add-endpoint exits 0" 0 "$?"
W ssh 'rm -f /tmp/engine.key /tmp/engine.crt' >/dev/null 2>&1
check "LibreChat is ready again" wait_ready W
expect "by hand: the endpoint is not marked as created by the link script" null "$(created_by_of "$ENDPOINT_MANUAL")"
expect "the endpoint of the link script is unchanged" "$LINK_EP_BEFORE" \
    "$(out W 'sudo easy-cs-ai component chat-interface librechat list-endpoints' | jq -c --arg e "$LINK_ENDPOINT" '.[] | select(.name == $e)')"
endpoint_checks "$ENDPOINT_MANUAL"
rm -f "$LINKFILE"

# --- 4. update ----------------------------------------------------------------------------------------
# Written, NOT RUN yet (needs the two VMs): the proof asked by the exit criterion 3 of docs/rc4.md.
# docs/spec-update.md#tests: a second package (this tree, its CLI_VERSION raised, see `vm.sh run --update`) is
# installed by the scripts of a new generation, first without --upgrade (the components stay), then with it.
# ECSAI_UPDATE_OLLAMA_VERSION, a release of Ollama other than the default of this tree, makes the package
# ship another default, so that the component really moves; without it the components stay at their version
# whatever the options, and the step checks that nothing changes.

# bump_version <v>: the patch number plus one, the pre-release dropped (0.1.0-rc4 -> 0.1.1)
bump_version() { local core="${1%%-*}"; printf '%s.%s.%s' "${core%%.*}" "$(cut -d. -f2 <<<"$core")" "$(($(cut -d. -f3 <<<"$core") + 1))"; }

# snapshot <E|W>: what an update must not touch without --upgrade: the state files, the secrets, the
# certificate, the models and the start time of the services of the stack
# shellcheck disable=SC2016 # expanded on the VM
snapshot() {
    out "$1" 'sudo sh -c "cd /var/lib/easy-cs-ai/components && sha256sum *.json"; sudo sh -c "cd /etc/easy-cs-ai/secrets && sha256sum * | sort"; sudo sha256sum /etc/easy-cs-ai/nginx/server.crt; for u in $(ls /etc/systemd/system | grep -E "ollama|librechat" | grep "\.service$"); do systemctl show -p ActiveEnterTimestamp "$u"; done'
}

# run_update <extra vm.sh options…>: the scripts of one generation, the engine VM first, then the web VM
run_update() {
    E run "$CONFIG" --vm engine --update "$NEWV" "$@" >/dev/null
    expect "the engine script of the update exits 0" 0 "$?"
    W run "$CONFIG" --vm web --update "$NEWV" --reuse >/dev/null
    expect "the web script of the update exits 0" 0 "$?"
}

step "4. update: the package of a new version, the scripts of a new generation"
CURV="$(sed -n 's/^readonly CLI_VERSION=//p' "$HERE/../../package/bin/easy-cs-ai")"
NEWV="$(bump_version "$CURV")"
MODELS_BEFORE="$(out E 'sudo easy-cs-ai component engine ollama list-models' | jq -c '[.[].name]')"
OLLAMA_BEFORE="$(out E 'sudo jq -r .version /var/lib/easy-cs-ai/components/ollama.json')"
kept_of() { out "$1" 'sudo sh -c "cd /etc/easy-cs-ai/secrets && sha256sum * | sort"; sudo sha256sum /etc/easy-cs-ai/nginx/server.crt'; }
declare -A KEPT_BEFORE=([E]="$(kept_of E)" [W]="$(kept_of W)")
declare -A SNAP_BEFORE=([E]="$(snapshot E)" [W]="$(snapshot W)")

step "   without --upgrade: the new package is installed, no component moves, nothing is restarted"
# the generation is made once (E, which builds), the web VM runs its script
run_update
for side in E W; do
    expect "$side: the installed package is the new one" "$NEWV" "$(out "$side" 'easy-cs-ai --version' | cut -d' ' -f1)"
    expect "$side: the state, the secrets, the certificate and the start times are the same" "${SNAP_BEFORE[$side]}" "$(snapshot "$side")"
done
expect "the models of the engine VM are the same" "$MODELS_BEFORE" "$(out E 'sudo easy-cs-ai component engine ollama list-models' | jq -c '[.[].name]')"
expect "the account of the web VM still logs in" 200 "$(login_code W)"

step "   with --upgrade: a component the file does not pin follows the package, what is kept is kept"
run_update --upgrade
if [[ -n "${ECSAI_UPDATE_OLLAMA_VERSION:-}" ]]; then
    expect "Ollama moved to the default of the new package" "$ECSAI_UPDATE_OLLAMA_VERSION" "$(out E 'sudo jq -r .version /var/lib/easy-cs-ai/components/ollama.json')"
else
    expect "no component moves when the new package ships the same defaults" "$OLLAMA_BEFORE" "$(out E 'sudo jq -r .version /var/lib/easy-cs-ai/components/ollama.json')"
fi
expect "the models of the engine VM are the same" "$MODELS_BEFORE" "$(out E 'sudo easy-cs-ai component engine ollama list-models' | jq -c '[.[].name]')"
for side in E W; do
    expect "$side: the secrets and the certificate are the same" "${KEPT_BEFORE[$side]}" "$(kept_of "$side")"
done
check "the engine VM is healthy" healthy E 3
check "the web VM is healthy" healthy W 2
check "LibreChat is ready on the web VM" wait_ready W
expect "the account of the web VM still logs in" 200 "$(login_code W)"
# the link of the new generation: the link file of the engine VM is written again, the link script takes it
LINKFILE="$WORK/link-engine.json"
(umask 077; out E 'sudo cat /var/lib/easy-cs-ai/link-engine.json' >"$LINKFILE")
expect "the new link file names the new generation" "$(sed -n "/<<'EASY_CS_AI_BUNDLE'/,/^EASY_CS_AI_BUNDLE\$/p" "$WORK/last-generation/easy-cs-ai-1-install-engine.sh" | sed '1d;$d' | jq -r .generation)" "$(jq -r '.generation' "$LINKFILE")"
host_args=()
[[ -z "$LINK_HOST" ]] || host_args=(--host "engine=$LINK_HOST")
W link "$CONFIG" --vm web "${host_args[@]}" "$LINKFILE" >/dev/null 2>&1
expect "the link script of the new generation exits 0" 0 "$?"
rm -f "$LINKFILE"
expect "the endpoint added by hand is still there (the link script leaves it)" null "$(created_by_of "$ENDPOINT_MANUAL")"
expect "the engine still answers through the link, after the update" "200 true" "$(chat_from_container "$LINK_ENDPOINT" '')"
for ep in "${ENDPOINTS[@]}"; do
    expect "$(label_of "$ep"): the model answers through LibreChat, after the update" reply "$(chat_through_librechat "$ep")"
done

step "   the script of the old generation, run once more, stops and changes nothing"
declare -A SNAP_UPDATED=([E]="$(snapshot E)" [W]="$(snapshot W)")
E run "$CONFIG" --vm engine --previous >/dev/null
expect "the old install script of the engine VM exits 1 (it would downgrade the package)" 1 "$?"
W run "$CONFIG" --vm web --previous >/dev/null
expect "the old install script of the web VM exits 1" 1 "$?"
for side in E W; do
    expect "$side: the installed package is still the new one" "$NEWV" "$(out "$side" 'easy-cs-ai --version' | cut -d' ' -f1)"
    expect "$side: nothing changed" "${SNAP_UPDATED[$side]}" "$(snapshot "$side")"
done

step "   the new scripts a second time change nothing"
run_update --upgrade
for side in E W; do
    expect "$side: the state, the secrets, the certificate and the start times are the same" "${SNAP_UPDATED[$side]}" "$(snapshot "$side")"
done

# --- 5. again -----------------------------------------------------------------------------------------

step "5. the two scripts again change nothing, and both endpoints survive"
before_web="$(out W 'sudo sh -c "cd /etc/easy-cs-ai && sha256sum librechat/* secrets/librechat-endpoint-* | sort"')"
before_engine="$(out E 'sudo sh -c "cd /etc/easy-cs-ai && find . -type f | sort | xargs sha256sum"')"
second_engine="$(E run "$CONFIG" --vm engine)"
expect "the engine script exits 0" 0 "$?"
check "it says the model is already added" grep -q 'already added' <<<"$second_engine"
W run "$CONFIG" --vm web >/dev/null
expect "the web script exits 0" 0 "$?"
check "the engine VM is still healthy" healthy E 3
expect "the files of the engine VM are the same" "$before_engine" \
    "$(out E 'sudo sh -c "cd /etc/easy-cs-ai && find . -type f | sort | xargs sha256sum"')"
check "the web VM is still healthy" healthy W 2
check "LibreChat is ready on the web VM" wait_ready W
expect "the files of the web VM, the keys and the certificates of both endpoints included, are the same" "$before_web" \
    "$(out W 'sudo sh -c "cd /etc/easy-cs-ai && sha256sum librechat/* secrets/librechat-endpoint-* | sort"')"
for ep in "${ENDPOINTS[@]}"; do
    label="$(label_of "$ep")"
    case ",$(endpoints_of_librechat W)," in *",$ep,"*) listed=yes ;; *) listed=no ;; esac
    expect "$label: the endpoint is still listed" yes "$listed"
    expect "$label: the engine still answers the api container" "200 true" "$(chat_from_container "$ep" '')"
    expect "$label: the model still answers through LibreChat" reply "$(chat_through_librechat "$ep")"
done

# --- 6. rotate and 7. replace ---------------------------------------------------------------------------
# Written, NOT RUN yet (needs the two VMs): the proof asked by docs/spec-maintenance-commands.md (steps `rotate` and
# `replace`) and by docs/rc4.md#4. Neither step generates a script again: the web VM is repaired by `relink` from the
# link file of the engine VM, copied by hand, and the folder of the last generation is the same before and after.

# generation_sum: what the scripts of the last generation are (a new generation would change it)
generation_sum() { (cd "$WORK/last-generation" && find . -type f | sort | xargs sha256sum | sha256sum | cut -d' ' -f1); }

# set_host_args: --host for relink, when no name of the engine VM answers (the address of derive_link_target)
set_host_args() {
    HOST_ARGS=()
    [[ -z "$LINK_HOST" ]] || HOST_ARGS=(--host "engine=$LINK_HOST")
}

# fetch_linkfile: the link file of the engine VM as it is now, to $LINKFILE (mode 600, never printed)
fetch_linkfile() {
    LINKFILE="$WORK/link-engine.json"
    (umask 077; out E 'sudo cat /var/lib/easy-cs-ai/link-engine.json' >"$LINKFILE")
}

# api_started: the start time of the api container of LibreChat on the web VM (a recreation changes it)
api_started() { out W 'sudo docker inspect -f "{{.State.StartedAt}}" easy-cs-ai-librechat-api-1'; }

# models_code <key>: the HTTP code of the HTTPS API of the engine VM for that key, asked from the web VM with the
# certificate of $CERT. The key travels on the standard input of the SSH connection, never on a command line.
models_code() {
    script_out W <<EOF
umask 077
cat > /tmp/engine.key <<'K'
$1
K
cat > /tmp/engine.crt <<'C'
$CERT
C
curl -s --cacert /tmp/engine.crt -o /dev/null -w '%{http_code}' -H "Authorization: Bearer \$(cat /tmp/engine.key)" $LINK_URL/models
rm -f /tmp/engine.key /tmp/engine.crt
EOF
}

# relink_on <relink options…>: copy $LINKFILE to the web VM (mode 600) and run `easy-cs-ai relink` there. Its output
# is in $RELINK_OUT (it never holds a key), its exit code is returned.
relink_on() {
    local rc
    script_out W <<EOF
umask 077
cat > /tmp/ecsai-relink.json <<'L'
$(cat "$LINKFILE")
L
EOF
    RELINK_OUT="$(W ssh "sudo easy-cs-ai relink /tmp/ecsai-relink.json $*" 2>&1)"
    rc=$?
    ((rc == 0)) || printf '%s\n' "$RELINK_OUT" | tail -30 | sed 's/^/    | /'
    return $rc
}

# relink_web <label>: relink both endpoints of the web VM with the file in $LINKFILE: the one of the link script (a
# link of the file), then the one added by hand (named with --endpoint: the file does not know it)
relink_web() {
    set_host_args
    relink_on "${HOST_ARGS[@]}"
    expect "$1: relink exits 0 (the endpoint of the link script, a link of the file)" 0 "$?"
    check "$1: it printed no key" test "$(grep -cF -e "$KEY" -e "$OLD_KEY" <<<"$RELINK_OUT")" = 0
    expect "$1: the copy of the link file was removed" 0 "$(out W 'ls /tmp/ecsai-relink.json 2>/dev/null | wc -l')"
    relink_on --endpoint "$ENDPOINT_MANUAL=$MODEL" "${HOST_ARGS[@]}"
    expect "$1: relink --endpoint exits 0 (the endpoint added by hand)" 0 "$?"
    check "$1: it printed no key" test "$(grep -cF -e "$KEY" -e "$OLD_KEY" <<<"$RELINK_OUT")" = 0
    expect "$1: the copy of the link file was removed again" 0 "$(out W 'ls /tmp/ecsai-relink.json 2>/dev/null | wc -l')"
}

# after_relink <label>: what the web VM does once relinked
after_relink() {
    local ep label
    check "$1: LibreChat is ready on the web VM" wait_ready W
    expect "$1: the account still logs in" 200 "$(login_code W)"
    expect "$1: relink kept who made each endpoint (the link script, by hand)" "link-script null" \
        "$(created_by_of "$LINK_ENDPOINT") $(created_by_of "$ENDPOINT_MANUAL")"
    for ep in "${ENDPOINTS[@]}"; do
        label="$(label_of "$ep")"
        expect "$1: $label: the engine answers the api container (the key and the certificate of its bundle)" "200 true" "$(chat_from_container "$ep" '')"
        expect "$1: $label: the model answers through LibreChat" reply "$(chat_through_librechat "$ep")"
        expect "$1: $label: the key is still a secret of its own: mode 600" 600 "$(out W "sudo stat -c %a /etc/easy-cs-ai/secrets/librechat-endpoint-$ep.env")"
    done
    expect "$1: no script was generated again" "$GEN_SUM" "$(generation_sum)"
}

# ---- 6. rotate: a key rotated on the engine VM ----

step "6. rotate: the key of the engine VM is rotated, the web VM is relinked, no script is generated again"
GEN_SUM="$(generation_sum)"
fetch_linkfile
derive_link_target
OLD_KEY="$KEY"
OLD_START="$(api_started)"
rotation="$(E ssh 'sudo easy-cs-ai component proxy nginx rotate-key' 2>&1)"
expect "rotate-key exits 0" 0 "$?"
NEW_KEY="$(out E 'sudo easy-cs-ai component proxy nginx show-key')"
check "the new key is not the old one" test -n "$NEW_KEY" -a "$NEW_KEY" != "$OLD_KEY"
check "rotate-key printed neither key" test "$(grep -cF -e "$OLD_KEY" -e "$NEW_KEY" <<<"$rotation")" = 0
expect "the old key gets a 401 from then on" 401 "$(models_code "$OLD_KEY")"
expect "the new key gets a 200" 200 "$(models_code "$NEW_KEY")"
check "the engine VM is still healthy" healthy E 3
expect "rotate-key rewrote the link file of the engine VM with the new key" "$NEW_KEY" "$(out E 'sudo jq -r .api_key /var/lib/easy-cs-ai/link-engine.json')"
refresh="$(E ssh 'sudo easy-cs-ai component proxy nginx export-link --refresh' 2>&1)"
expect "export-link --refresh exits 0" 0 "$?"
check "export-link --refresh printed no key" test "$(grep -cF -e "$OLD_KEY" -e "$NEW_KEY" <<<"$refresh")" = 0
fetch_linkfile
expect "the refreshed link file holds the new key" "$NEW_KEY" "$(jq -r '.api_key' "$LINKFILE")"
expect "it keeps the generation of the scripts" "$GENERATION" "$(jq -r '.generation' "$LINKFILE")"
expect "it keeps the link that leaves the VM, to the web VM" '["web"]' "$(jq -c '[.links[].to.vm]' "$LINKFILE")"
expect "it is mode 600 on the engine VM" 600 "$(out E 'sudo stat -c %a /var/lib/easy-cs-ai/link-engine.json')"
expect "show-certificate prints the certificate of the link file" "$(jq -r '.proxy.certificate' "$LINKFILE")" "$(out E 'sudo easy-cs-ai component proxy nginx show-certificate')"
expect "show-certificate --names prints the names of the link file" "$(jq -r '.proxy.certificate_names | sort | join(",")' "$LINKFILE")" \
    "$(out E 'sudo easy-cs-ai component proxy nginx show-certificate --names' | sort | paste -sd,)"
derive_link_target

step "   the web VM still holds the old key: both endpoints stop answering until it is relinked"
for ep in "${ENDPOINTS[@]}"; do
    label="$(label_of "$ep")"
    expect "$label: the engine refuses the old key" 401 "$(chat_from_container "$ep" '' | cut -d' ' -f1)"
    check "$label: LibreChat gets no reply (the chat shows an error)" test "$(chat_through_librechat "$ep")" != reply
done

step "   relink, from the link file copied to the web VM (no bundle, no generation)"
relink_web rotate
check "the api container of the web VM was recreated" test "$(api_started)" != "$OLD_START"
after_relink rotate

step "   relink again with the same file: nothing changes"
START_RELINKED="$(api_started)"
set_host_args
relink_on "${HOST_ARGS[@]}"
expect "the second relink exits 0" 0 "$?"
check "it says the endpoint is unchanged" grep -q unchanged <<<"$RELINK_OUT"
expect "the api container was not recreated" "$START_RELINKED" "$(api_started)"
rm -f "$LINKFILE"

# ---- 7. replace: an engine VM replaced by another one, same name, same script ----

step "7. replace: the engine VM is destroyed and installed again from the same script, the web VM is relinked"
GEN_SUM="$(generation_sum)"
OLD_KEY="$NEW_KEY"
OLD_CERT="$CERT"
E destroy >/dev/null 2>&1
E create
E start
# the install script of the last generation, as it is (the package of the update is the one it pins)
E run "$CONFIG" --vm engine --update "$NEWV" --reuse
expect "the install script of the engine VM exits 0 on the new VM" 0 "$?"
check "the new engine VM: llmfit, nginx and Ollama are healthy" healthy E 3
expect "the model is on the new engine VM" "$MODEL" "$(out E 'sudo easy-cs-ai component engine ollama list-models' | jq -r '.[0].name')"
expect "the new link file is mode 600" 600 "$(out E 'sudo stat -c %a /var/lib/easy-cs-ai/link-engine.json')"
fetch_linkfile
expect "it keeps the generation of the scripts" "$GENERATION" "$(jq -r '.generation' "$LINKFILE")"
check "the new VM has a key of its own" test "$(jq -r '.api_key' "$LINKFILE")" != "$OLD_KEY"
check "the new VM has a certificate of its own" test "$(jq -r '.proxy.certificate' "$LINKFILE")" != "$OLD_CERT"
expect "show-certificate prints the certificate of the new link file" "$(jq -r '.proxy.certificate' "$LINKFILE")" "$(out E 'sudo easy-cs-ai component proxy nginx show-certificate')"
derive_link_target

step "   the web VM still holds the key and the certificate of the old VM: the new engine VM does not answer them"
for ep in "${ENDPOINTS[@]}"; do
    label="$(label_of "$ep")"
    check "$label: the new engine VM does not accept the old key and bundle" test "$(chat_from_container "$ep" '')" != "200 true"
    check "$label: LibreChat gets no reply" test "$(chat_through_librechat "$ep")" != reply
done

step "   relink, from the link file of the new engine VM copied to the web VM (no bundle, no generation)"
relink_web replace
after_relink replace
rm -f "$LINKFILE"

# --- 8. everything out --------------------------------------------------------------------------------

step "8. uninstall --all --purge leaves both machines as found"
W ssh 'sudo easy-cs-ai uninstall --all --purge >/dev/null 2>&1'
expect "the web VM: exit 0" 0 "$?"
E ssh 'sudo easy-cs-ai uninstall --all --purge >/dev/null 2>&1'
expect "the engine VM: exit 0" 0 "$?"
expect "nothing of the project is left on the web VM" "$EMPTY" "$(leftovers W)"
expect "nothing of the project is left on the engine VM" "$EMPTY" "$(leftovers E)"
expect "the link file went with the proxy that wrote it" 0 "$(out E 'ls /var/lib/easy-cs-ai/link*.json 2>/dev/null | wc -l')"

# --- summary ------------------------------------------------------------------------------------------

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
if ((FAIL > 0)); then
    printf '  - %s\n' "${FAILED[@]}"
    KEEP=1 # look at what failed
    exit 1
fi
