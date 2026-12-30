#!/usr/bin/env bash
# The life of vLLM on a machine with an NVIDIA GPU, with assertions, see tests/integration/README.md.
#
#   vllm-gpu.sh [--keep]
#
# The machine is one of:
#   ECSAI_VM_GPU=0000:01:00.0,0000:01:00.1   a VM of ours (vm.sh) that gets this GPU by VFIO passthrough
#   ECSAI_VM_REMOTE=user@host                a machine you already have with a GPU (a cloud VM, a workstation):
#                                            a fresh Ubuntu 24.04, SSH access, passwordless sudo
# It installs the NVIDIA driver itself when `nvidia-smi` does not answer (a prerequisite of the test: the
# project does not install drivers), then installs vLLM through the generated script, chats with a real
# model through the proxy and LibreChat, shares the GPU between two models, reboots, fails on purpose and
# removes everything. Leaves the machine as found unless --keep or a failure. Exit 0 when every check passes.
#
# STATUS: written, NOT RUN. No machine with a GPU was available when it was written: expect to correct it the
# first time (a timing, a message, a package of the cloud image). Run it, then correct this header, the README,
# docs/decision-vllm-install.md (the measurements it prints) and TODO.md.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -z "${ECSAI_VM_GPU:-}" && -z "${ECSAI_VM_REMOTE:-}" ]]; then
    printf 'This test needs a GPU: set ECSAI_VM_GPU (PCI addresses, a VM of ours gets the GPU) or ECSAI_VM_REMOTE (user@host, a machine that has one), see tests/integration/README.md\n' >&2
    exit 2
fi
# a VM of ours that fits the models and the Python environment of vLLM (PyTorch with CUDA is several GB)
export ECSAI_VM_NAME="${ECSAI_VM_NAME:-ecsai-vllm-gpu}"
export ECSAI_VM_MEMORY="${ECSAI_VM_MEMORY:-16384}"
export ECSAI_VM_VCPUS="${ECSAI_VM_VCPUS:-8}"
export ECSAI_VM_DISK="${ECSAI_VM_DISK:-80}"
VM="$HERE/vm.sh"
WORK="${ECSAI_VM_DIR:-$HOME/.cache/easy-cs-ai-vm}"
# small, ungated Hugging Face models, so that the test needs no token and downloads little
MODEL="${ECSAI_VLLM_MODEL:-Qwen/Qwen2.5-0.5B-Instruct}"
MODEL2="${ECSAI_VLLM_MODEL2:-HuggingFaceTB/SmolLM2-135M-Instruct}"
KEEP=0
[[ "${1:-}" != --keep ]] || KEEP=1

PASS=0 FAIL=0 FAILED=()
PW="Ft-$(head -c 12 /dev/urandom | od -An -tx1 | tr -d ' \n')"
REPORT="$WORK/vllm-gpu-report.txt"
mkdir -p "$WORK"
: >"$REPORT"

step() { printf '\n== %s ==\n' "$*"; }
measure() { printf '%s: %s\n' "$1" "$2" | tee -a "$REPORT" >/dev/null; printf '        %s: %s\n' "$1" "$2"; }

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

# out <command run on the machine>: its output. SSH answers 255 when the connection itself fails
# (right after a reboot), which is retried: the command never ran.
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

slug() { tr '[:upper:]' '[:lower:]' <<<"$1" | sed 's/[^a-z0-9.-]/-/g'; }
# the systemd instance of a model, as vllm.sh names it
instance() { tr '[:upper:]' '[:lower:]' <<<"$1" | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//'; }

UP="vllm-$(slug "$MODEL")"
UNIT="vllm@$(instance "$MODEL").service"
CERT=/etc/easy-cs-ai/nginx/server.crt

# chat <port> <model>: a real answer from the instance, sent to it directly
chat() {
    out "curl -s --max-time 120 http://127.0.0.1:$1/v1/chat/completions -H 'Content-Type: application/json' -d '{\"model\":\"$2\",\"messages\":[{\"role\":\"user\",\"content\":\"Say hello.\"}],\"max_tokens\":16}' | jq '(.choices[0].message.content | length) > 0'"
}

# wait_health <port> <seconds>
wait_health() {
    local _ deadline=$((SECONDS + $2))
    while ((SECONDS < deadline)); do
        [[ "$(out "curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:$1/health")" == 200 ]] && return 0
        sleep 10
    done
    return 1
}

all_healthy() { out 'sudo easy-cs-ai status --json' | jq -e 'length == 4 and all(.[]; .healthy == true)' >/dev/null; }
vllm_status() { out 'sudo easy-cs-ai component engine vllm status'; }
gpu_apps() { out 'nvidia-smi --query-compute-apps=pid --format=csv,noheader | wc -l'; }

register_code() { out "curl -s -o /dev/null -w '%{http_code}' -X POST http://127.0.0.1:3080/api/auth/register -H 'Content-Type: application/json' -d '{\"name\":\"Gpu\",\"username\":\"gpu\",\"email\":\"gpu@example.test\",\"password\":\"$PW\",\"confirm_password\":\"$PW\"}'"; }

wait_reboot() {
    "$VM" ssh 'sudo systemctl reboot' >/dev/null 2>&1 || true
    sleep 30
    local _
    for _ in $(seq 1 60); do "$VM" ssh true >/dev/null 2>&1 && return 0; sleep 5; done
    return 1
}

# shellcheck disable=SC2016 # the command is meant to be expanded on the machine, not here
leftovers() {
    out 'echo "state $(ls /var/lib/easy-cs-ai/components 2>/dev/null | wc -l) $(ls /var/lib/easy-cs-ai/pending 2>/dev/null | wc -l)
files $(sudo find /etc/easy-cs-ai -type f 2>/dev/null | wc -l)
units $(ls /etc/systemd/system | grep -cE "vllm|libre-chat")
venv $(ls -d /opt/vllm 2>/dev/null | wc -l) $(ls -d /var/lib/vllm 2>/dev/null | wc -l) $(id vllm >/dev/null 2>&1 && echo user || echo none)
nginx $(ls /etc/nginx/conf.d | wc -l) $(ls -d /etc/nginx/easy-cs-ai 2>/dev/null | wc -l)
docker $(sudo docker ps -a -q 2>/dev/null | wc -l) $(sudo docker volume ls -q 2>/dev/null | wc -l) $(sudo docker images -q 2>/dev/null | wc -l)
gpu $(nvidia-smi --query-compute-apps=pid --format=csv,noheader | wc -l)
ports $(ss -ltn | awk "NR>1 {print \$4}" | grep -cE ":(443|8443|3080|27017|8001|8002)$")"' | tr '\n' ';'
}

cleanup() {
    if ((!KEEP)); then
        printf '\n== clean-up ==\n'
        "$VM" ssh 'sudo easy-cs-ai uninstall --all --purge >/dev/null 2>&1; true' || true
    fi
}
trap cleanup EXIT

# --- 0. the machine and its driver --------------------------------------------------------------------

step "0. the machine, its GPU and its driver"
if [[ -z "${ECSAI_VM_REMOTE:-}" && "$("$VM" status)" == "no VM"* ]]; then "$VM" create || exit 2; fi
"$VM" start || exit 2
if ! "$VM" ssh 'nvidia-smi -L' >/dev/null 2>&1; then
    printf '  the driver is not there: installing the NVIDIA server driver (a prerequisite of the test, not of the project)\n'
    "$VM" ssh 'lspci | grep -qi nvidia' || { printf '  FAIL  no NVIDIA device on the machine (lspci)\n'; KEEP=1; exit 2; }
    "$VM" ssh 'sudo apt-get update -qq && sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq ubuntu-drivers-common pciutils >/dev/null && sudo ubuntu-drivers install --gpgpu' ||
        { printf '  FAIL  the driver could not be installed: install it by hand and run again\n'; KEEP=1; exit 2; }
    wait_reboot || { printf '  FAIL  the machine does not come back\n'; KEEP=1; exit 2; }
fi
"$VM" ssh 'nvidia-smi -L' >/dev/null 2>&1 || { printf '  FAIL  nvidia-smi does not answer: the test cannot start\n'; KEEP=1; exit 2; }
measure "gpu" "$(out 'nvidia-smi --query-gpu=name,memory.total,driver_version --format=csv,noheader | head -1')"
# shellcheck disable=SC2016 # expanded on the machine, not here
measure "os" "$(out '. /etc/os-release; echo "$PRETTY_NAME, Python $(python3 -V 2>&1 | cut -d" " -f2)"')"
"$VM" ssh 'sudo easy-cs-ai uninstall --all --purge >/dev/null 2>&1; true' || true

CONFIG="$WORK/vllm-gpu.json"
cat >"$CONFIG" <<EOF
{
  "schema_version": 2,
  "vms": [ { "name": "vm-1", "components": [
    { "component": "provisioning/llmfit" },
    { "component": "proxy/nginx", "options": { "server-name": "localhost" } },
    { "component": "engine/vllm", "name": "vllm", "models": [ { "model": "$MODEL", "name": "$MODEL" } ] },
    { "component": "chat-interface/libre-chat", "name": "libre-chat" }
  ] } ],
  "links": [ { "model": { "vm_ref": "vm-1", "component_ref": "vllm", "model_ref": "$MODEL" },
               "chat_interface": { "vm_ref": "vm-1", "component_ref": "libre-chat" } } ]
}
EOF

# --- 1. install and chat ------------------------------------------------------------------------------

step "1. the generated script installs vLLM and a model, and the model answers"
t0=$SECONDS
"$VM" run "$CONFIG"
expect "the script exits 0" 0 "$?"
measure "install and first model, seconds (image cached or not: see the log)" "$((SECONDS - t0))"
check "the four components are healthy" all_healthy
expect "vLLM is healthy with one instance" true "$(vllm_status | jq '.healthy and (.models | length) == 1 and .models[0].healthy')"
expect "the instance is $UNIT, active" active "$(out "systemctl is-active $UNIT")"
expect "it runs as the vllm user" vllm "$(out "ps -o user= -p \$(systemctl show -p MainPID --value $UNIT) | tr -d ' '")"
expect "the instance is recorded with its port, its wiring and no component-level endpoint" \
    '[8001,"nginx",["libre-chat"],null]' \
    "$(out "sudo jq -c '[.models[0].port, .models[0].exposed_via, .models[0].linked_to, .endpoint]' /var/lib/easy-cs-ai/components/vllm.json")"
check "the model is on the GPU (a compute process is listed by nvidia-smi)" test "$(gpu_apps)" -ge 1
expect "the instance answers /health" 200 "$(out "curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8001/health")"
expect "it lists the model under its own name" "$MODEL" "$(out 'curl -s http://127.0.0.1:8001/v1/models | jq -r ".data[0].id"')"
expect "a chat answers, sent to the instance" true "$(chat 8001 "$MODEL")"

step "   through the proxy and the chat interface"
expect "API without the key" 401 "$(out "curl -s --cacert $CERT -o /dev/null -w '%{http_code}' https://localhost/$UP/v1/models")"
expect "API with the key" 200 "$(out "curl -s --cacert $CERT -o /dev/null -w '%{http_code}' -H \"Authorization: Bearer \$(sudo easy-cs-ai component proxy nginx show-key)\" https://localhost/$UP/v1/models")"
expect "a chat answers, through the proxy" true "$(out "curl -s --cacert $CERT -H \"Authorization: Bearer \$(sudo easy-cs-ai component proxy nginx show-key)\" -H 'Content-Type: application/json' https://localhost/$UP/v1/chat/completions -d '{\"model\":\"$MODEL\",\"messages\":[{\"role\":\"user\",\"content\":\"Say hello.\"}],\"max_tokens\":16,\"stream\":false}' | jq '(.choices[0].message.content | length) > 0'")"
expect "registration is open (the default)" 200 "$(register_code)"
expect "LibreChat lists the endpoint" true "$(out "TOK=\$(curl -s -X POST http://127.0.0.1:3080/api/auth/login -H 'Content-Type: application/json' -d '{\"email\":\"gpu@example.test\",\"password\":\"$PW\"}' | jq -r .token); curl -s http://127.0.0.1:3080/api/endpoints -H \"Authorization: Bearer \$TOK\" | jq 'has(\"$UP\")'")"

step "   what to put in the decision (docs/decision-vllm-install.md, open questions)"
measure "vllm version and Python of the environment" "$(out '/opt/vllm/bin/pip show vllm | sed -n "s/^Version: //p"; /opt/vllm/bin/python -V' | tr '\n' ' ')"
measure "size of /opt/vllm, MB (the disk preflight asks 12288 free)" "$(out 'sudo du -sm /opt/vllm | cut -f1')"
measure "size of the model files in /var/lib/vllm, MB" "$(out 'sudo du -sm /var/lib/vllm | cut -f1')"
measure "groups of the vllm user (is video or render needed?)" "$(out 'id -nG vllm')"
# shellcheck disable=SC2016 # expanded on the machine, not here
measure "the GPU devices" "$(out 'ls -l /dev/nvidia* 2>/dev/null | awk "{print \$1, \$3, \$4, \$NF}"' | tr '\n' ';')"
measure "GPU memory used by the instance (nvidia-smi), MiB" "$(out 'nvidia-smi --query-compute-apps=used_memory --format=csv,noheader,nounits | tr "\n" " "')"
measure "seconds from the start of the unit to /health (journal)" "$(out "sudo journalctl -u $UNIT --no-pager -o short-unix | awk 'NR==1 {s=\$1} /Application startup complete/ {print int(\$1-s); exit}'")"

# --- 2. the GPU share ---------------------------------------------------------------------------------

step "2. a second model is refused while the first holds 90% of the GPU"
"$VM" ssh "sudo easy-cs-ai component engine vllm add-model '$MODEL2' >/dev/null 2>&1"
expect "add-model exits 4" 4 "$?"
expect "the state still holds one model" 1 "$(out "sudo jq '.models | length' /var/lib/easy-cs-ai/components/vllm.json")"
expect "no instance file was left" 0 "$(out "ls /etc/easy-cs-ai/vllm | grep -c '$(instance "$MODEL2")'")"

# --- 3. again -----------------------------------------------------------------------------------------

step "3. the same script again changes nothing and restarts nothing"
since="$(out "systemctl show -p ActiveEnterTimestamp --value $UNIT")"
second="$("$VM" run "$CONFIG")"
expect "the script exits 0" 0 "$?"
check "it says the model is already added" grep -q 'already added' <<<"$second"
expect "the instance was not restarted" "$since" "$(out "systemctl show -p ActiveEnterTimestamp --value $UNIT")"
check "still healthy" all_healthy

# --- 4. reboot ----------------------------------------------------------------------------------------

step "4. a reboot brings the instance back by itself"
wait_reboot
check "the driver is loaded again" "$VM" ssh 'nvidia-smi -L'
t0=$SECONDS
check "the instance answers /health within 10 minutes" wait_health 8001 600
measure "seconds from the reboot to /health (the model is cached)" "$((SECONDS - t0))"
check "the four components are healthy" all_healthy
expect "a chat answers again" true "$(chat 8001 "$MODEL")"

# --- 5. a model that cannot start ---------------------------------------------------------------------

step "5. a model that cannot be loaded is reported and cleaned (exit 6)"
BAD="nonexistent-org/does-not-exist-$$"
"$VM" ssh "sudo easy-cs-ai component engine vllm add-model '$BAD' --gpu-memory-percent 5 --health-timeout 90 >/dev/null 2>&1"
expect "add-model exits 6" 6 "$?"
expect "the state still holds one model" 1 "$(out "sudo jq '.models | length' /var/lib/easy-cs-ai/components/vllm.json")"
expect "no instance file was left for it" 0 "$(out "ls /etc/easy-cs-ai/vllm | grep -c '$(instance "$BAD")'")"
expect "no unit was left for it" 0 "$(out "systemctl list-units --all --no-legend 'vllm@$(instance "$BAD")*' | wc -l")"
expect "the first model still answers" true "$(chat 8001 "$MODEL")"

# --- 6. two models on one GPU -------------------------------------------------------------------------

step "6. two models share the GPU, 40% each"
"$VM" ssh "sudo easy-cs-ai remove '$MODEL' >/dev/null 2>&1"
expect "remove exits 0" 0 "$?"
expect "its instance is gone" inactive "$(out "systemctl is-active $UNIT")"
expect "no compute process is left on the GPU" 0 "$(gpu_apps)"
"$VM" ssh "sudo easy-cs-ai component engine vllm add-model '$MODEL' --gpu-memory-percent 40 >/dev/null 2>&1"
expect "the first model is added with 40%" 0 "$?"
"$VM" ssh "sudo easy-cs-ai component engine vllm add-model '$MODEL2' --gpu-memory-percent 40 >/dev/null 2>&1"
expect "the second model is added with 40%" 0 "$?"
expect "the two instances have the ports 8001 and 8002" '[8001,8002]' "$(out "sudo jq -c '[.models[].port]' /var/lib/easy-cs-ai/components/vllm.json")"
expect "vLLM reports two healthy instances" true "$(vllm_status | jq '.healthy and (.models | length) == 2 and all(.models[]; .healthy)')"
check "two compute processes share the GPU" test "$(gpu_apps)" -ge 2
expect "the first model answers" true "$(chat 8001 "$MODEL")"
expect "the second model answers" true "$(chat 8002 "$MODEL2")"
measure "GPU memory used by the two instances, MiB" "$(out 'nvidia-smi --query-compute-apps=used_memory --format=csv,noheader,nounits | tr "\n" " "')"
"$VM" ssh "sudo easy-cs-ai component engine vllm remove-model '$MODEL2' >/dev/null 2>&1"
expect "remove-model exits 0" 0 "$?"
expect "the port 8002 is closed" 0 "$(out "ss -ltn | grep -c ':8002 '")"
expect "the first model still answers" true "$(chat 8001 "$MODEL")"

# --- 7. everything out --------------------------------------------------------------------------------

step "7. uninstall --all --purge leaves the machine as found (the driver stays)"
"$VM" ssh 'sudo easy-cs-ai uninstall --all --purge >/dev/null 2>&1'
expect "exit 0" 0 "$?"
expect "nothing of the project is left (state, files, units, environment, user, nginx, docker, GPU, ports)" \
    "state 0 0;files 0;units 0;venv 0 0 none;nginx 0 0;docker 0 0 0;gpu 0;ports 0;" "$(leftovers)"

# --- summary ------------------------------------------------------------------------------------------

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
printf '\nmeasurements (also in %s), to copy into docs/decision-vllm-install.md:\n' "$REPORT"
sed 's/^/  /' "$REPORT"
if ((FAIL > 0)); then
    printf '\nfailed:\n'
    printf '  - %s\n' "${FAILED[@]}"
    KEEP=1 # look at what failed
    exit 1
fi
