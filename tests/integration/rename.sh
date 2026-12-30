#!/usr/bin/env bash
# The rename of librechat to libre-chat on a real VM (docs/decision-readable-names.md): a machine installed
# by v0.1.0-rc4 is upgraded to this tree. LibreChat is refused (exit 4) and the old installation stays; the
# way out the message gives (uninstall with the previous package, then upgrade) is then followed.
#
#   rename.sh [--keep]
#
# Needs the VM of vm.sh (created if absent) and the tag v0.1.0-rc4 in this clone. Leaves the VM empty unless
# --keep or a failure. Exit 0 when every check passes.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
VM="$HERE/vm.sh"
WORK="${ECSAI_VM_DIR:-$HOME/.cache/easy-cs-ai-vm}"
MODEL="${ECSAI_TEST_MODEL:-llama3.2:1b}"
OLD_TAG=v0.1.0-rc4
KEEP=0
[[ "${1:-}" != --keep ]] || KEEP=1
PASS=0 FAIL=0 FAILED=()
PW="Ft-$(head -c 12 /dev/urandom | od -An -tx1 | tr -d ' \n')"

step() { printf '\n== %s ==\n' "$*"; }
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
out() {
    local res rc _
    for _ in 1 2 3 4; do
        res="$("$VM" ssh "$1" 2>/dev/null)"
        rc=$?
        [[ $rc -ne 255 ]] && break
        sleep 5
    done
    printf '%s\n' "$res"
}
account() { # <register|login>
    out "curl -s -o /dev/null -w '%{http_code}' -X POST http://127.0.0.1:3080/api/auth/$1 -H 'Content-Type: application/json' -d '{\"name\":\"Rename\",\"username\":\"rename\",\"email\":\"rename@example.test\",\"password\":\"$PW\",\"confirm_password\":\"$PW\"}'"
}
# old_stack: what the installation of the old version is made of
old_stack() {
    out 'sudo sha256sum /var/lib/easy-cs-ai/components/librechat.json | cut -c1-16; sudo docker ps --format "{{.Names}}" | grep -c "^easy-cs-ai-librechat-"; sudo docker volume ls -q | grep -c "^easy-cs-ai-librechat_"; sudo ls /etc/easy-cs-ai/secrets | grep -c "^librechat"' | paste -sd' ' -
}
new_traces() {
    out 'echo "$(sudo ls /var/lib/easy-cs-ai/components /var/lib/easy-cs-ai/pending 2>/dev/null | grep -c libre-chat) $(sudo docker ps -a --format "{{.Names}}" | grep -c libre-chat) $(sudo docker volume ls -q | grep -c libre-chat) $(sudo ls /etc/easy-cs-ai/secrets | grep -c libre-chat)"'
}
# the new package does not know librechat: `uninstall --all --purge` leaves its volumes and secrets, removed here
# so that the next scenario on this VM finds it empty
empty_vm() {
    "$VM" ssh 'sudo easy-cs-ai uninstall --all --purge >/dev/null 2>&1
        sudo sh -c "rm -f /etc/easy-cs-ai/secrets/librechat*"
        command -v docker >/dev/null && sudo docker volume ls -q | grep "^easy-cs-ai-librechat_" | xargs -r sudo docker volume rm >/dev/null
        true' || true
}
cleanup() {
    rm -rf "$OLD"
    ((KEEP)) || { printf '\n== clean-up ==\n'; empty_vm; }
}

config() { # <component name of LibreChat> <file>
    cat >"$2" <<EOF
{
  "schema_version": 2,
  "vms": [ { "name": "vm-1", "components": [
    { "component": "provisioning/llmfit" },
    { "component": "proxy/nginx", "options": { "server-name": "localhost" } },
    { "component": "engine/ollama", "name": "ollama", "models": [ { "model": "$MODEL", "name": "$MODEL" } ] },
    { "component": "chat-interface/$1", "name": "$1" }
  ] } ],
  "links": [ { "model": { "vm_ref": "vm-1", "component_ref": "ollama", "model_ref": "$MODEL" },
               "chat_interface": { "vm_ref": "vm-1", "component_ref": "$1" } } ]
}
EOF
}

OLD="$(mktemp -d)"
git -C "$ROOT" archive "$OLD_TAG" | tar -x -C "$OLD" || { echo "no tag $OLD_TAG in $ROOT" >&2; exit 1; }
trap cleanup EXIT
mkdir -p "$WORK"
config librechat "$WORK/rename-old.json"
config libre-chat "$WORK/rename-new.json"
NEWV="$(sed -n 's/^readonly CLI_VERSION=//p' "$ROOT/package/bin/easy-cs-ai")"

step "the VM"
if [[ "$("$VM" status)" == "no VM"* ]]; then "$VM" create; fi
"$VM" start
empty_vm

step "1. $OLD_TAG installs its stack, and an account is registered"
bash "$OLD/tests/integration/vm.sh" run "$WORK/rename-old.json"
expect "the script of $OLD_TAG exits 0" 0 "$?"
expect "the account is registered" 200 "$(account register)"
before="$(old_stack)"
expect "the old installation: state, 3 containers, volumes and secrets under librechat" yes \
    "$([[ "$before" =~ ^[0-9a-f]{16}\ 3\ [1-9][0-9]*\ [1-9][0-9]*$ ]] && echo yes || echo "$before")"

step "2. the upgrade to $NEWV is refused for LibreChat, and the old installation stays"
"$VM" run "$WORK/rename-new.json" --update "$NEWV" >"$WORK/rename-upgrade.log" 2>&1
rc=$?
cat "$WORK/rename-upgrade.log"
expect "the generated script exits 4" 4 "$rc"
expect "the message names the old name and the way out" yes \
    "$(grep -q "uninstall chat-interface librechat" "$WORK/rename-upgrade.log" && echo yes || echo no)"
expect "the new package is installed" "$NEWV" "$(out 'easy-cs-ai --version' | cut -d' ' -f1)"
expect "install chat-interface libre-chat exits 4" 4 "$(out 'sudo easy-cs-ai install chat-interface libre-chat >/dev/null 2>&1; echo $?')"
# --defaults leaves alone a type that has a component, the old one included: no refusal, nothing installed (checked below)
expect "install --defaults exits 0" 0 "$(out 'sudo easy-cs-ai install --defaults >/dev/null 2>&1; echo $?')"
# FAILS today (exit 127, TODO.md): the decision says exit 2
expect "the old name is unknown to the new package (exit 2)" 2 \
    "$(out 'sudo easy-cs-ai uninstall chat-interface librechat >/dev/null 2>&1; echo $?')"
expect "no second LibreChat: no state, container, volume or secret under libre-chat" "0 0 0 0" "$(new_traces)"
expect "the old installation is as it was" "$before" "$(old_stack)"
expect "the old account still logs in" 200 "$(account login)"
printf '        status of the new package on this machine:\n'
out 'sudo easy-cs-ai status 2>&1; echo "exit $?"' | sed 's/^/        /'

step "3. the way out: the previous package uninstalls LibreChat, then the upgrade"
# the previous package again (vm.sh removes the installed one before it installs that of its own tree)
bash "$OLD/tests/integration/vm.sh" run "$WORK/rename-old.json" >"$WORK/rename-downgrade.log" 2>&1
expect "the script of $OLD_TAG runs again" 0 "$?"
expect "uninstall chat-interface librechat with the previous package exits 0" 0 \
    "$(out 'sudo easy-cs-ai uninstall chat-interface librechat >/dev/null 2>&1; echo $?')"
"$VM" run "$WORK/rename-new.json" --update "$NEWV" >"$WORK/rename-after.log" 2>&1
rc=$?
cat "$WORK/rename-after.log"
expect "the script of $NEWV then exits 0" 0 "$rc"
expect "every component is healthy, LibreChat under its new name" "libre-chat:true llmfit:true nginx:true ollama:true" \
    "$(out 'sudo easy-cs-ai status --json' | jq -r '[.[] | "\(.name):\(.healthy)"] | sort | join(" ")')"
expect "the old account is not carried over (a new database)" 200 "$(account register)"
printf '        volumes left: %s\n' "$(out 'sudo docker volume ls -q' | paste -sd' ' -)"

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
if ((FAIL > 0)); then
    printf '  - %s\n' "${FAILED[@]}"
    KEEP=1
    exit 1
fi
