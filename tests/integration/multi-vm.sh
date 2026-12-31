#!/usr/bin/env bash
# The inference engine on one real VM and the web interface on another, with assertions, see
# tests/integration/README.md and docs/spec-multi-vm.md.
#
#   multi-vm.sh [--keep]
#
# Two VMs of vm.sh on one network (`ecsai-engine` and `ecsai-web`), created if absent: the engine VM
# holds llmfit, nginx, Ollama and a model, the web VM nginx and LibreChat (the topology of rc4). The
# scripts are generated once from one configuration that names its two VMs and links the web VM to
# the engine VM, and `easy-cs-ai deliver` runs them by SSH from a hosts document that gives the address
# of each VM (docs/spec-deliver.md): the install script of each VM (phase 1, the engine VM writes its
# link file), then the link file carried to the web VM and its link script (phase 2). The later steps
# (update, replace) run the scripts with vm.sh. A second
# endpoint to the same model is then added on the web VM by hand, with the commands of the component,
# which stay tested (`add-endpoint`, then `relink --endpoint`).
# Each endpoint is checked down to a conversation through the chat route of LibreChat, with a test account
# (chat_through_libre_chat, the helper of lib/libre-chat-chat.sh shared with lifecycle.sh), after
# the link, the update, the second run, `rotate` and `replace`.
# Then `rotate` (the key rotated, relink) and `replace` (the engine VM replaced, relink) with no new generation.
# Run on two VMs on 2026-12-30, every step included, in two forms: with vm.sh for the first install and
# link (branch 0.2.0: 238 passed, 0 failed), and through `deliver` (branch kvm-cloudstack-integration).
# This merge of the two has not run on a VM.
# Leaves both machines empty (`uninstall --all --purge`), unless --keep or a failure. Exit 0 when every
# check passes.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VM="$HERE/vm.sh"
# shellcheck source=lib/libre-chat-chat.sh
source "$HERE/lib/libre-chat-chat.sh"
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
    out "$1" 'sudo easy-cs-ai status --json' | jq -e --argjson n "$2" 'length == $n and all(.[]; .healthy == true)' >/dev/null
}

# (LibreChat answers 429 after 7 logins in 5 minutes: wait for the window, a refusal for that reason says nothing of the account)
login_code() {
    local c _
    for _ in 1 2 3 4 5 6 7 8; do
        c="$(out "$1" "curl -s -o /dev/null -w '%{http_code}' -X POST http://127.0.0.1:3080/api/auth/login -H 'Content-Type: application/json' -d '{\"email\":\"multivm@example.test\",\"password\":\"$PW\"}'")"
        [[ "$c" != 429 ]] && break
        sleep 40
    done
    printf '%s' "$c"
}
register_code() { out "$1" "curl -s -o /dev/null -w '%{http_code}' -X POST http://127.0.0.1:3080/api/auth/register -H 'Content-Type: application/json' -d '{\"name\":\"Multi VM\",\"username\":\"multivm\",\"email\":\"multivm@example.test\",\"password\":\"$PW\",\"confirm_password\":\"$PW\"}'"; }

# endpoints_of_libre_chat <E|W>: the names of the endpoints LibreChat lists for the test account
endpoints_of_libre_chat() { out "$1" "TOK=; for _ in 1 2 3 4 5 6 7 8; do TOK=\$(curl -s -X POST http://127.0.0.1:3080/api/auth/login -H 'Content-Type: application/json' -d '{\"email\":\"multivm@example.test\",\"password\":\"$PW\"}' | jq -r '.token // empty'); [ -n \"\$TOK\" ] && break; sleep 40; done; curl -s http://127.0.0.1:3080/api/endpoints -H \"Authorization: Bearer \$TOK\" | jq -r 'keys | join(\",\")'"; }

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
units $(ls /etc/systemd/system | grep -cE "ollama|libre-chat")
nginx $(ls /etc/nginx/conf.d | wc -l) $(ls -d /etc/nginx/easy-cs-ai 2>/dev/null | wc -l)
docker $(sudo docker ps -a -q 2>/dev/null | wc -l) $(sudo docker volume ls -q 2>/dev/null | wc -l) $(sudo docker images -q 2>/dev/null | wc -l)
ollama $(ls /usr/local/bin/ollama /usr/local/lib/ollama 2>/dev/null | wc -l) $(id ollama >/dev/null 2>&1 && echo user || echo none)
llmfit $(command -v llmfit | wc -l)
ports $(ss -ltn | awk "NR>1 {print \$4}" | grep -cE ":(443|8443|3080|27017|11434)$")"' | tr '\n' ';'
}

EMPTY="state 0 0;files 0;units 0;nginx 0 0;docker 0 0 0;ollama 0 none;llmfit 0;ports 0;"

# the HTTP server of the package, while phase 1 runs
SERVE_PID=""
stop_serving() {
    [[ -z "$SERVE_PID" ]] || kill "$SERVE_PID" 2>/dev/null || true
    SERVE_PID=""
}

# deliver_phase <1|2>: `easy-cs-ai deliver` of this working tree, run here as an administrator runs it, with the
# scripts of the last generation. Its --json document is in $DELIVER_OUT, what it shows (the plan, the output of
# the VMs, prefixed [<vm>]) in $DELIVER_LOG; its exit code is returned. The known_hosts is one of this run: the
# VMs of vm.sh are made again under addresses already seen.
DELIVER_LOG="$WORK/deliver.log"
deliver_phase() {
    local rc
    DELIVER_OUT="$(EASY_CS_AI_KNOWN_HOSTS="$WORK/known_hosts" EASY_CS_AI_HOME="$HERE/../../install_scripts" \
        bash "$HERE/../../package/bin/easy-cs-ai" deliver "$CONFIG" --hosts "$HOSTS" \
        --generation "$WORK/last-generation" --phase "$1" --yes --json 2>"$DELIVER_LOG")"
    rc=$?
    ((rc == 0)) || tail -30 "$DELIVER_LOG" | sed 's/^/    | /'
    return $rc
}
# delivered <vm> <phase>: the state deliver gives for that phase of that VM
delivered() { jq -r --arg v "$1" --arg p "$2" '.vms[$v].phases[$p].state' <<<"$DELIVER_OUT"; }

cleanup() {
    stop_serving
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
sudo docker exec -i $2 easy-cs-ai-libre-chat-api-1 node - '$LINK_URL' '$MODEL' <<'JS'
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

# chat_through_libre_chat <endpoint>: a conversation through the chat route of LibreChat on the web VM (its default port),
# with the test account; prints `reply` when the model answers it, else what went wrong (libre_chat_conversation)
chat_through_libre_chat() { libre_chat_conversation 3080 "$1" "$MODEL" multivm@example.test "$PW" script_out W; }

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
created_by_of() {
    local v
    for _ in 1 2 3; do
        v="$(out W 'sudo easy-cs-ai component chat-interface libre-chat list-endpoints' | jq -r --arg e "$1" '.[] | select(.name == $e) | .created_by')"
        [[ -z "$v" ]] || break
        sleep 2
    done
    printf '%s' "$v"
}

# endpoint_checks <endpoint>: what an endpoint of the web VM to the engine VM must be, whoever made it: listed by
# LibreChat, its key a secret of its own, the call of the api container answered, and a conversation through LibreChat
endpoint_checks() {
    local ep="$1" label secret_env listed
    label="$(label_of "$ep")"
    case ",$(endpoints_of_libre_chat W)," in *",$ep,"*) listed=yes ;; *) listed=no ;; esac
    expect "$label: LibreChat lists the endpoint $ep" yes "$listed"
    secret_env="/etc/easy-cs-ai/secrets/libre-chat-endpoint-$ep.env"
    expect "$label: the key is a secret of its own: mode 600" 600 "$(out W "sudo stat -c %a $secret_env")"
    # shellcheck disable=SC2016 # expanded on the VM
    expect "$label: the key is nowhere else in the configuration or the state" 0 \
        "$(out W 'K=$(sudo cut -d= -f2- '"$secret_env"'); sudo grep -rqF -- "$K" /etc/easy-cs-ai/libre-chat /var/lib/easy-cs-ai; echo $((1 - $?))')"
    expect "$label: the api container has the key in its environment" 1 "$(out W "sudo docker exec easy-cs-ai-libre-chat-api-1 printenv $(keyvar_of "$ep") | grep -c .")"
    expect "$label: the engine answers the api container through HTTPS, the key and the certificate of the bundle" "200 true" "$(chat_from_container "$ep" '')"
    expect "$label: the model answers a message sent through LibreChat (its chat route, the test account)" reply "$(chat_through_libre_chat "$ep")"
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
        { "component": "chat-interface/libre-chat", "name": "libre-chat" } ] }
  ],
  "links": [
    { "model": { "vm_ref": "engine", "component_ref": "ollama", "model_ref": "$MODEL" },
      "chat_interface": { "vm_ref": "web", "component_ref": "libre-chat" } }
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

step "the install script (phase 1) of each VM, by deliver: one generation, a hosts document"
E run "$CONFIG" --vm engine --generate-only
expect "one generation is made, nothing run on the VMs" 0 "$?"
# as `vm.sh run` does: the installed package is removed, so that it is the code of this working tree that runs
for side in E W; do
    "$side" ssh 'sudo rm -rf /opt/easy-cs-ai /usr/local/bin/easy-cs-ai; sudo dpkg -r easy-cs-ai >/dev/null 2>&1; true'
done
HOSTS="$WORK/hosts.json"
jq -n --arg key "$WORK/key" --arg e "$(E address)" --arg w "$(W address)" \
    '{schema_version: 1, ssh: {user: "tester", identity_file: $key}, vms: {engine: {address: $e}, web: {address: $w}}}' >"$HOSTS"
rm -f "$WORK/known_hosts"
ECSAI_VM_NAME="$ENGINE_VM" "$VM" serve &
SERVE_PID=$!
PACKAGE_URL="$(sed -n "s/^PACKAGE_URL='\(.*\)'\$/\1/p" "$WORK/last-generation/easy-cs-ai-1-install-engine.sh" | head -1)"
check "the package is served at the URL of the scripts" curl -fsS --noproxy '*' --retry 10 --retry-delay 1 --retry-all-errors -o /dev/null -I "$PACKAGE_URL"
deliver_phase 1
expect "deliver --phase 1 exits 0" 0 "$?"
stop_serving
expect "deliver reports phase 1 done on both VMs" "done done" "$(delivered engine 1) $(delivered web 1)"
for side in E W; do
    expect "$side: the run folder of phase 1 is removed" 0 "$(out "$side" 'sudo ls -d /tmp/easy-cs-ai-deliver/phase1 2>/dev/null | wc -l')"
    expect "$side: the transient unit of phase 1 is gone" inactive "$(out "$side" 'systemctl is-active easy-cs-ai-phase1')"
done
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
case ",$(endpoints_of_libre_chat W)," in *",$LINK_ENDPOINT,"* | *",$ENDPOINT_MANUAL,"*) listed=yes ;; *) listed=no ;; esac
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
# the web VM reaches it at. The host is the address of the engine VM: it is what deliver gives to the link script with
# --host (the address of the hosts document), and what the steps below give to vm.sh link and to relink.
derive_link_target() {
    KEY="$(jq -r '.api_key' "$LINKFILE")"
    CERT="$(jq -r '.proxy.certificate' "$LINKFILE")"
    NAMES="$(jq -c '.proxy.certificate_names' "$LINKFILE")"
    URL="$(jq -r '.models[0].url' "$LINKFILE")"
    HOST="$(sed -E 's#^https://([^/:]+).*#\1#' <<<"$URL")"
    LINK_HOST="$(E address)"
    LINK_URL="${URL/\/\/$HOST/\/\/$LINK_HOST}"
}
derive_link_target
check "the URL is a public one, not the loopback of the engine" test "$HOST" != 127.0.0.1 -a "$HOST" != localhost
# shellcheck disable=SC2016 # a jq program
check "the host of the URL is one of the names the certificate covers" jq -e --arg h "$HOST" 'index($h) != null' <<<"$NAMES"
# shellcheck disable=SC2016 # a jq program
check "the certificate covers the address of the engine VM, the one of the hosts document" jq -e --arg a "$LINK_HOST" 'index($a) != null' <<<"$NAMES"

step "the web VM reaches the engine VM on its HTTPS port"
put_engine_files
expect "without the key: 401" 401 "$(out W "curl -s --cacert /tmp/engine.crt -o /dev/null -w '%{http_code}' $LINK_URL/models")"
expect "with the key: 200" 200 "$(out W "curl -s --cacert /tmp/engine.crt -o /dev/null -w '%{http_code}' -H \"Authorization: Bearer \$(cat /tmp/engine.key)\" $LINK_URL/models")"
expect "without the certificate the self-signed one is refused (verification is never off)" 60 "$(out W "curl -s -o /dev/null $LINK_URL/models; echo \$?")"
W ssh 'rm -f /tmp/engine.key /tmp/engine.crt' >/dev/null 2>&1

# --- 3. the link: the link script, then a second endpoint by hand ------------------------------------

step "link the model on the web VM: deliver carries the link file and runs the link script"
deliver_phase 2
rc=$?
# what the script says (it never prints the key)
printf '  note  the link script said:\n%s\n' "$(grep '^\[web\]' "$DELIVER_LOG" | tail -8 | sed 's/^/    | /')"
printf '  note  api container of the web VM: %s\n' "$(out W 'sudo docker inspect -f "started={{.State.StartedAt}}" easy-cs-ai-libre-chat-api-1')"
expect "deliver --phase 2 exits 0" 0 "$rc"
expect "deliver reports phase 2 done on the web VM" 'done' "$(delivered web 2)"
check "deliver logged no key" test "$(grep -rlF -e "$KEY" "$DELIVER_LOG" "$WORK/last-generation/logs" 2>/dev/null | wc -l)" = 0
check "deliver put no key in its --json" test "${DELIVER_OUT//"$KEY"/}" = "$DELIVER_OUT"
expect "the link file is left in no folder of the web VM" 0 "$(out W 'sudo find /tmp/easy-cs-ai-deliver -name "link-*" 2>/dev/null | wc -l')"
check "LibreChat is ready again" wait_ready W
expect "link script: the endpoint is marked as created by the link script" link-script "$(created_by_of "$LINK_ENDPOINT")"
# shellcheck disable=SC2016 # a jq program
check "link script: its URL is the HTTPS URL of the model on the engine VM" jq -e --arg e "$LINK_ENDPOINT" '.[] | select(.name == $e) | .url | test("^https://.+/ollama-.+/v1$")' \
    <<<"$(out W 'sudo easy-cs-ai component chat-interface libre-chat list-endpoints')"
endpoint_checks "$LINK_ENDPOINT"
res_without_bundle="$(chat_from_container "$LINK_ENDPOINT" '-e NODE_EXTRA_CA_CERTS=')"
check "without the bundle the certificate is refused: the verification is on" test "${res_without_bundle%% *}" = error

step "   deliver phase 2 a second time changes nothing"
START_LINKED="$(out W 'sudo docker inspect -f "{{.State.StartedAt}}" easy-cs-ai-libre-chat-api-1')"
deliver_phase 2
expect "the second deliver --phase 2 exits 0" 0 "$?"
expect "the api container was not recreated" "$START_LINKED" "$(out W 'sudo docker inspect -f "{{.State.StartedAt}}" easy-cs-ai-libre-chat-api-1')"

step "a second endpoint to the same model on the web VM: by hand, with the commands of the component"
LINK_EP_BEFORE="$(out W 'sudo easy-cs-ai component chat-interface libre-chat list-endpoints' | jq -c --arg e "$LINK_ENDPOINT" '.[] | select(.name == $e)')"
put_engine_files
W ssh "sudo easy-cs-ai component chat-interface libre-chat add-endpoint $ENDPOINT_MANUAL '$LINK_URL' --model '$MODEL' --api-key-file /tmp/engine.key --ca-file /tmp/engine.crt >/dev/null 2>&1"
expect "add-endpoint exits 0" 0 "$?"
W ssh 'rm -f /tmp/engine.key /tmp/engine.crt' >/dev/null 2>&1
check "LibreChat is ready again" wait_ready W
expect "by hand: the endpoint is not marked as created by the link script" null "$(created_by_of "$ENDPOINT_MANUAL")"
expect "the endpoint of the link script is unchanged" "$LINK_EP_BEFORE" \
    "$(out W 'sudo easy-cs-ai component chat-interface libre-chat list-endpoints' | jq -c --arg e "$LINK_ENDPOINT" '.[] | select(.name == $e)')"
endpoint_checks "$ENDPOINT_MANUAL"
rm -f "$LINKFILE"

# --- 4. update ----------------------------------------------------------------------------------------
# Run on two VMs on 2026-12-11: the proof asked by the exit criterion 3 of docs/rc4.md.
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
    out "$1" 'sudo sh -c "cd /var/lib/easy-cs-ai/components && sha256sum *.json"; sudo sh -c "cd /etc/easy-cs-ai/secrets && sha256sum * | sort"; sudo sha256sum /etc/easy-cs-ai/nginx/server.crt; for u in $(ls /etc/systemd/system | grep -E "ollama|libre-chat" | grep "\.service$"); do systemctl show -p ActiveEnterTimestamp "$u"; done'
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
# a message written before the update, to be read again after it (the conversations are in the database of LibreChat)
MARKER="before-update-$(head -c 6 /dev/urandom | od -An -tx1 | tr -d ' \n')"
expect "a message holding a marker is answered through LibreChat, before the update" reply \
    "$(LIBRE_CHAT_MESSAGE="Remember $MARKER and say hello." chat_through_libre_chat "$LINK_ENDPOINT")"
expect "the message is in the conversations of the account, before the update" found \
    "$(libre_chat_find_message 3080 multivm@example.test "$PW" "$MARKER" script_out W)"
MODELS_BEFORE="$(out E 'sudo easy-cs-ai component engine ollama list-models' | jq -c '[.[].name]')"
OLLAMA_BEFORE="$(out E 'sudo jq -r .version /var/lib/easy-cs-ai/components/ollama.json')"
kept_of() { out "$1" 'sudo sh -c "cd /etc/easy-cs-ai/secrets && sha256sum * | sort"; sudo sha256sum /etc/easy-cs-ai/nginx/server.crt'; }
declare -A KEPT_BEFORE=([E]="$(kept_of E)" [W]="$(kept_of W)")
declare -A SNAP_BEFORE=([E]="$(snapshot E)" [W]="$(snapshot W)")
out E 'sudo cp /var/lib/easy-cs-ai/components/nginx.json /tmp/nginx.before.json' >/dev/null

step "   without --upgrade: the new package is installed, no component moves, nothing is restarted"
# the generation is made once (E, which builds), the web VM runs its script
run_update
printf '  note  what changed in the nginx state of the engine VM:\n%s\n' "$(out E 'sudo diff /tmp/nginx.before.json /var/lib/easy-cs-ai/components/nginx.json | head -20')"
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
    expect "$(label_of "$ep"): the model answers through LibreChat, after the update" reply "$(chat_through_libre_chat "$ep")"
done
expect "the message written before the update is read again after it" found \
    "$(libre_chat_find_message 3080 multivm@example.test "$PW" "$MARKER" script_out W)"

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
before_web="$(out W 'sudo sh -c "cd /etc/easy-cs-ai && sha256sum libre-chat/* secrets/libre-chat-endpoint-* | sort"')"
# (read again when the answer is empty: a dropped SSH connection gave an empty snapshot once, and the comparison below failed)
engine_files() { local v; for _ in 1 2 3; do v="$(out E 'sudo sh -c "cd /etc/easy-cs-ai && find . -type f | sort | xargs sha256sum"')"; [[ -z "$v" ]] || break; sleep 2; done; printf '%s' "$v"; }
before_engine="$(engine_files)"
second_engine="$(E run "$CONFIG" --vm engine --update "$NEWV" --reuse)"
expect "the engine script exits 0" 0 "$?"
check "it says the model is already added" grep -q 'already added' <<<"$second_engine"
W run "$CONFIG" --vm web --update "$NEWV" --reuse >/dev/null
expect "the web script exits 0" 0 "$?"
check "the engine VM is still healthy" healthy E 3
expect "the files of the engine VM are the same" "$before_engine" "$(engine_files)"
check "the web VM is still healthy" healthy W 2
check "LibreChat is ready on the web VM" wait_ready W
expect "the files of the web VM, the keys and the certificates of both endpoints included, are the same" "$before_web" \
    "$(out W 'sudo sh -c "cd /etc/easy-cs-ai && sha256sum libre-chat/* secrets/libre-chat-endpoint-* | sort"')"
for ep in "${ENDPOINTS[@]}"; do
    label="$(label_of "$ep")"
    case ",$(endpoints_of_libre_chat W)," in *",$ep,"*) listed=yes ;; *) listed=no ;; esac
    expect "$label: the endpoint is still listed" yes "$listed"
    expect "$label: the engine still answers the api container" "200 true" "$(chat_from_container "$ep" '')"
    expect "$label: the model still answers through LibreChat" reply "$(chat_through_libre_chat "$ep")"
done

# --- 6. rotate and 7. replace ---------------------------------------------------------------------------
# Run on two VMs on 2026-12-11: the proof asked by docs/spec-maintenance-commands.md (steps `rotate` and
# `replace`) and by docs/rc4.md#4. Neither step generates a script again: the web VM is repaired by `relink` from the
# link file of the engine VM, copied by hand, and the folder of the last generation is the same before and after.

# generation_sum: what the scripts of the last generation are (a new generation would change it)
# current_generation: the name of the generation of the last scripts (step 5 generates scripts again, so the generation
# that a link file names after it is no longer the one of step 1)
current_generation() { sed -n "/<<'EASY_CS_AI_BUNDLE'/,/^EASY_CS_AI_BUNDLE\$/p" "$WORK/last-generation/easy-cs-ai-1-install-engine.sh" | sed '1d;$d' | jq -r .generation; }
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
api_started() { out W 'sudo docker inspect -f "{{.State.StartedAt}}" easy-cs-ai-libre-chat-api-1'; }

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
        expect "$1: $label: the model answers through LibreChat" reply "$(chat_through_libre_chat "$ep")"
        expect "$1: $label: the key is still a secret of its own: mode 600" 600 "$(out W "sudo stat -c %a /etc/easy-cs-ai/secrets/libre-chat-endpoint-$ep.env")"
    done
    expect "$1: no script was generated again" "$GEN_SUM" "$(generation_sum)"
}

# web_files: what the web VM holds for its endpoints (the configuration of LibreChat, the key of each endpoint); a
# dry run must not change it
web_files() { out W 'sudo sh -c "cd /etc/easy-cs-ai && sha256sum libre-chat/* secrets/libre-chat-endpoint-* | sort"'; }

# relink_dry_run <label> <key: changed|same> <certificate: changed|same>: `relink --dry-run` with the file in
# $LINKFILE prints the plan for both endpoints (the one of the link script, then the one added by hand named with
# --endpoint) and changes nothing: no file, no new container, the old key still in the bundle
relink_dry_run() {
    local files start
    files="$(web_files)"
    start="$(api_started)"
    set_host_args
    relink_on --dry-run "${HOST_ARGS[@]}"
    expect "$1: relink --dry-run exits 0" 0 "$?"
    check "$1: the plan names the endpoint of the link script" grep -q "relink $LINK_ENDPOINT" <<<"$RELINK_OUT"
    check "$1: the plan says the key is $2" grep -q "key: $2" <<<"$RELINK_OUT"
    check "$1: the plan says the certificate is $3" grep -q "certificate: $3" <<<"$RELINK_OUT"
    check "$1: it printed no key" test "$(grep -cF -e "$KEY" -e "$OLD_KEY" <<<"$RELINK_OUT")" = 0
    relink_on --dry-run --endpoint "$ENDPOINT_MANUAL=$MODEL" "${HOST_ARGS[@]}"
    expect "$1: relink --dry-run --endpoint exits 0" 0 "$?"
    check "$1: the plan names the endpoint added by hand" grep -q "relink $ENDPOINT_MANUAL" <<<"$RELINK_OUT"
    expect "$1: the dry run changed no file of the web VM" "$files" "$(web_files)"
    expect "$1: the api container was not recreated" "$start" "$(api_started)"
    W ssh 'rm -f /tmp/ecsai-relink.json' >/dev/null 2>&1
}

# ---- 6. rotate: a key rotated on the engine VM ----

step "6. rotate: the key of the engine VM is rotated, the web VM is relinked, no script is generated again"
GEN_SUM="$(generation_sum)"
fetch_linkfile
GENERATION="$(jq -r .generation "$LINKFILE")"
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
    check "$label: LibreChat gets no reply (the chat shows an error)" test "$(chat_through_libre_chat "$ep")" != reply
done

step "   relink --dry-run: the plan of the repair, nothing changed"
relink_dry_run rotate changed same

step "   relink, from the link file copied to the web VM (no bundle, no generation)"
relink_web rotate
check "the api container of the web VM was recreated" test "$(api_started)" != "$OLD_START"
after_relink rotate

step "   relink again with the same file: nothing changes"
START_RELINKED="$(api_started)"
set_host_args
relink_on "${HOST_ARGS[@]}"
expect "the second relink exits 0" 0 "$?"
check "it says the endpoint is unchanged" grep -q 'endpoint .*: unchanged' <<<"$RELINK_OUT"
check "it updated nothing" grep -q 'relinked: 0 updated' <<<"$RELINK_OUT"
expect "the api container was not recreated" "$START_RELINKED" "$(api_started)"
printf '  note  the second relink said:\n%s\n' "$(tail -12 <<<"$RELINK_OUT" | awk '{ print "    | " $0 }')"
printf '  note  api container: %s\n' "$(out W 'sudo docker inspect -f "restarts={{.RestartCount}} oom={{.State.OOMKilled}} exit={{.State.ExitCode}} started={{.State.StartedAt}}" easy-cs-ai-libre-chat-api-1')"
rm -f "$LINKFILE"

# ---- 7. replace: an engine VM replaced by another one, same name, same script ----

step "7. replace: the engine VM is destroyed and installed again from the same script, the web VM is relinked"
GEN_SUM="$(generation_sum)"
GENERATION="$(current_generation)"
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
    check "$label: LibreChat gets no reply" test "$(chat_through_libre_chat "$ep")" != reply
done

step "   relink --dry-run: the plan names a new key and a new certificate, nothing changed"
relink_dry_run replace changed changed

step "   relink, from the link file of the new engine VM copied to the web VM (no bundle, no generation)"
relink_web replace
after_relink replace

# ---- 7b. the options of the maintenance commands that no step used: --dry-run and --replaces of add-endpoint, --as of relink ----

step "7b. add-endpoint --dry-run, relink --as and add-endpoint --replaces: an endpoint renamed twice, one change each"
FILES_7B="$(web_files)"
START_7B="$(api_started)"
add_endpoint_by_hand() { # <name> <extra options…>: the endpoint of the engine VM (the key and the certificate of $KEY and $CERT)
    local name="$1"
    shift
    put_engine_files
    out W "sudo easy-cs-ai component chat-interface libre-chat add-endpoint $name '$LINK_URL' --model '$MODEL' --api-key-file /tmp/engine.key --ca-file /tmp/engine.crt $*"
}
dry="$(add_endpoint_by_hand "$ENDPOINT_MANUAL" --dry-run)"
expect "add-endpoint --dry-run, the same url, key and certificate: nothing would change" \
    "true same same same false" "$(jq -r '[.dry_run, .url, .key, .certificate, .changed] | join(" ")' <<<"$dry" 2>/dev/null)"
check "add-endpoint --dry-run printed no key" test "$(grep -cF -e "$KEY" <<<"$dry")" = 0
GOOD_KEY="$KEY"
KEY="not-the-key-$(head -c 6 /dev/urandom | od -An -tx1 | tr -d ' \n')"
dry="$(add_endpoint_by_hand "$ENDPOINT_MANUAL" --dry-run)"
expect "add-endpoint --dry-run with another key: the key would change, the rest not" \
    "true same changed same true" "$(jq -r '[.dry_run, .url, .key, .certificate, .changed] | join(" ")' <<<"$dry" 2>/dev/null)"
KEY="$GOOD_KEY"
W ssh 'rm -f /tmp/engine.key /tmp/engine.crt' >/dev/null 2>&1
expect "the dry runs changed no file of the web VM" "$FILES_7B" "$(web_files)"
expect "the dry runs did not recreate the api container" "$START_7B" "$(api_started)"

RENAMED=engine-renamed
fetch_linkfile
derive_link_target
set_host_args
relink_on --endpoint "$ENDPOINT_MANUAL=$MODEL" --as "$RENAMED" "${HOST_ARGS[@]}"
expect "relink --endpoint --as exits 0" 0 "$?"
check "the api container was recreated (the change)" test "$(api_started)" != "$START_7B"
check "LibreChat is ready on the web VM" wait_ready W
case ",$(endpoints_of_libre_chat W)," in *",$RENAMED,"*) listed=yes ;; *) listed=no ;; esac
expect "the new name is listed" yes "$listed"
case ",$(endpoints_of_libre_chat W)," in *",$ENDPOINT_MANUAL,"*) listed=yes ;; *) listed=no ;; esac
expect "the old name is gone" no "$listed"
expect "the new endpoint has a key of its own: mode 600" 600 "$(out W "sudo stat -c %a /etc/easy-cs-ai/secrets/libre-chat-endpoint-$RENAMED.env")"
expect "the key of the old endpoint was removed with it" 0 "$(out W "ls /etc/easy-cs-ai/secrets/libre-chat-endpoint-$ENDPOINT_MANUAL.env 2>/dev/null | wc -l")"
expect "the engine answers the api container for the new name" "200 true" "$(chat_from_container "$RENAMED" '')"
expect "the model answers through LibreChat for the new name" reply "$(chat_through_libre_chat "$RENAMED")"
expect "the endpoint of the link script is untouched" link-script "$(created_by_of "$LINK_ENDPOINT")"
W ssh 'rm -f /tmp/ecsai-relink.json' >/dev/null 2>&1

START_7B="$(api_started)"
add_endpoint_by_hand "$ENDPOINT_MANUAL" --replaces "$RENAMED" >/dev/null 2>&1
expect "add-endpoint --replaces exits 0" 0 "$?"
W ssh 'rm -f /tmp/engine.key /tmp/engine.crt' >/dev/null 2>&1
check "the api container was recreated (the change)" test "$(api_started)" != "$START_7B"
check "LibreChat is ready on the web VM" wait_ready W
case ",$(endpoints_of_libre_chat W)," in *",$ENDPOINT_MANUAL,"*) listed=yes ;; *) listed=no ;; esac
expect "the original name is back" yes "$listed"
case ",$(endpoints_of_libre_chat W)," in *",$RENAMED,"*) listed=yes ;; *) listed=no ;; esac
expect "the replaced endpoint is gone" no "$listed"
expect "the key of the replaced endpoint was removed with it" 0 "$(out W "ls /etc/easy-cs-ai/secrets/libre-chat-endpoint-$RENAMED.env 2>/dev/null | wc -l")"
expect "the engine answers the api container for the restored name" "200 true" "$(chat_from_container "$ENDPOINT_MANUAL" '')"
expect "the model answers through LibreChat for the restored name" reply "$(chat_through_libre_chat "$ENDPOINT_MANUAL")"
rm -f "$LINKFILE"

# --- 7c. the engine VM: the warning of remove, a given key; the web VM: remove-endpoint ----------------------

step "7c. remove-endpoint on the web VM, the warning of remove on the engine VM, rotate-key --api-key-file"
W ssh "sudo easy-cs-ai component chat-interface libre-chat remove-endpoint '$ENDPOINT_MANUAL' >/dev/null 2>&1"
expect "remove-endpoint exits 0" 0 "$?"
case ",$(endpoints_of_libre_chat W)," in *",$ENDPOINT_MANUAL,"*) listed=yes ;; *) listed=no ;; esac
expect "the endpoint added by hand is gone" no "$listed"
case ",$(endpoints_of_libre_chat W)," in *",$LINK_ENDPOINT,"*) listed=yes ;; *) listed=no ;; esac
expect "the endpoint of the link script stays" yes "$listed"
check "LibreChat is ready on the web VM" wait_ready W

warn="$(E ssh "sudo easy-cs-ai remove '$MODEL' --dry-run" 2>&1)"
expect "remove --dry-run exits 0" 0 "$?"
check "it warns that other VMs show the model" grep -q "is shown by other VMs" <<<"$warn"
check "it names the endpoint of the web VM" grep -q "the endpoint $LINK_ENDPOINT of the VM web" <<<"$warn"
expect "the model is still served by the engine VM" "[\"$MODEL\"]" "$(out E 'sudo easy-cs-ai component engine ollama list-models' | jq -c '[.[].name]')"

PREV_KEY="$(out E 'sudo easy-cs-ai component proxy nginx show-key')"
GIVEN_KEY="multivm-$(head -c 12 /dev/urandom | od -An -tx1 | tr -d ' \n')"
E ssh "printf '%s' '$GIVEN_KEY' | sudo easy-cs-ai component proxy nginx rotate-key --api-key-file - >/dev/null 2>&1"
expect "rotate-key --api-key-file - exits 0" 0 "$?"
expect "show-key prints the given key" "$GIVEN_KEY" "$(out E 'sudo easy-cs-ai component proxy nginx show-key')"
expect "the previous key gets a 401" 401 "$(models_code "$PREV_KEY")"
expect "the given key gets a 200" 200 "$(models_code "$GIVEN_KEY")"
expect "the link file of the engine VM holds the given key" "$GIVEN_KEY" "$(out E 'sudo jq -r .api_key /var/lib/easy-cs-ai/link-engine.json')"
E ssh "printf '%s' short | sudo easy-cs-ai component proxy nginx rotate-key --api-key-file - >/dev/null 2>&1"
expect "an invalid key exits 2" 2 "$?"
expect "and the key is unchanged" "$GIVEN_KEY" "$(out E 'sudo easy-cs-ai component proxy nginx show-key')"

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
