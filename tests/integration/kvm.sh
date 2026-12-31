#!/usr/bin/env bash
# `easy-cs-ai integration kvm` end to end on a real hypervisor, with assertions: the scenario of
# docs/spec-kvm.md (decision 9), see tests/integration/README.md.
#
#   kvm.sh [--keep]
#
# plan, apply (creation, delivery, marks), apply again (nothing created), a domain of the same name with
# no mark (exit 2), status, destroy (the disks stay), apply (exit 4, a stale volume),
# destroy --delete-disks, apply, destroy --delete-disks. A topology of two VMs, an engine and a web.
# It runs the command of this working tree; the scripts download the package built from it, served on
# the network of the scenario (a released version is downloaded from its release, this one is not).
# It touches only what it makes: the domains of its topology, the network ecsai-kvm (made when absent,
# removed at the end) and a throw-away domain with no mark. It refuses to start when a domain of its
# names exists. --keep leaves the VMs and the network for inspection. Exit 0 when every check passes.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
WORK="${ECSAI_KVM_TEST_DIR:-$HOME/.cache/easy-cs-ai-kvm}"
MODEL="${ECSAI_TEST_MODEL:-llama3.2:1b}"
NET="${ECSAI_KVM_TEST_NETWORK:-ecsai-kvm}"
SUBNET="${ECSAI_KVM_TEST_SUBNET:-192.168.170}"
HTTP_PORT="${ECSAI_KVM_TEST_PORT:-8098}"
TOPOLOGY=kvmtest
OTHER=kvmother
ENGINE="ecsai-$TOPOLOGY-engine"
WEB="ecsai-$TOPOLOGY-web"
FOREIGN="ecsai-$OTHER-engine"
KEEP=0
[[ "${1:-}" != --keep ]] || KEEP=1
export LIBVIRT_DEFAULT_URI=qemu:///system LC_ALL=C

PASS=0 FAIL=0 FAILED=()
step() { printf '\n== %s (%s) ==\n' "$*" "$(date +%T)"; }
ok() { PASS=$((PASS + 1)); printf '  ok    %s\n' "$1"; }
ko() { FAIL=$((FAIL + 1)); FAILED+=("$1"); printf '  FAIL  %s\n' "$1"; }
check() { # <description> <command…>
    local desc="$1"
    shift
    if "$@" >/dev/null 2>&1; then ok "$desc"; else ko "$desc"; fi
}
expect() { # <description> <expected> <actual>
    if [[ "$2" == "$3" ]]; then ok "$1"; else ko "$1 (expected '$2', got '$3')"; fi
}

SERVE_PID="" MADE_NET=0 MADE_FOREIGN=0 STARTED=0

# kvm <log> <verb> [args…]: the command of this working tree, from the folder of the scenario
kvm() {
    local log="$1" verb="$2" rc
    shift 2
    (cd "$WORK/run" && bash "$ROOT/package/bin/easy-cs-ai" integration kvm "$verb" "$CONFIG" --target "$TARGET" "$@") >"$WORK/$log.log" 2>&1
    rc=$?
    printf '  ..    %s %s: exit %s, log %s\n' "$verb" "$*" "$rc" "$WORK/$log.log"
    return $rc
}
# shows <log> <text>
shows() { grep -qF -- "$2" "$WORK/$1.log"; }
domains() { virsh list --all --name | grep -cxE "$ENGINE|$WEB"; }
volumes() { virsh vol-list default | awk '{print $1}' | grep -cxE "($ENGINE|$WEB)(\.qcow2|-seed\.iso)"; }
mark() { virsh metadata "$1" urn:easy-cs-ai:marks:1 --config 2>/dev/null | grep -o "$2=[\"'][^\"']*" | sed 's/.*=.//'; }
uuids() { virsh domuuid "$ENGINE" 2>/dev/null; virsh domuuid "$WEB" 2>/dev/null; }
address() { virsh domifaddr "$1" --source lease | awk '$3 == "ipv4" { split($4, a, "/"); print a[1]; exit }'; }
on() { # <domain> <command>
    ssh -i "$WORK/key" -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR "ubuntu@$(address "$1")" "$2"
}
healthy() { # <domain> <number of components>
    on "$1" 'sudo easy-cs-ai status --json' | jq -e --argjson n "$2" 'length == $n and all(.[]; .healthy == true)' >/dev/null
}

cleanup() {
    [[ -z "$SERVE_PID" ]] || kill "$SERVE_PID" 2>/dev/null
    ((!MADE_FOREIGN)) || virsh undefine "$FOREIGN" >/dev/null 2>&1
    if ((KEEP)); then
        printf '\n--keep: the VMs, their disks and the network %s are left\n' "$NET"
        return
    fi
    if ((STARTED)) && (($(domains) + $(volumes) > 0)); then
        printf '\n== clean-up ==\n'
        kvm cleanup destroy --yes --delete-disks
    fi
    if ((MADE_NET)); then
        virsh net-destroy "$NET" >/dev/null 2>&1
        virsh net-undefine "$NET" >/dev/null 2>&1
    fi
}
trap cleanup EXIT

step "the machine"
for t in virsh virt-install qemu-img xorriso gpgv ssh ssh-keygen curl jq python3; do
    command -v "$t" >/dev/null || { echo "missing tool: $t" >&2; exit 1; }
done
virsh list >/dev/null || { echo "libvirt does not answer on $LIBVIRT_DEFAULT_URI" >&2; exit 1; }
if virsh list --all --name | grep -qxE "$ENGINE|$WEB|$FOREIGN"; then
    echo "a domain of the scenario exists already ($ENGINE, $WEB or $FOREIGN): not touched, remove it first" >&2
    exit 1
fi
free -m | sed 's/^/  /'
virsh list --all | sed 's/^/  /'
mkdir -p "$WORK/run" "$WORK/dist"
[[ -f "$WORK/key" ]] || ssh-keygen -q -t ed25519 -N '' -C easy-cs-ai-kvm-test -f "$WORK/key"
export EASY_CS_AI_HOME="$ROOT/install_scripts" EASY_CS_AI_KNOWN_HOSTS="$WORK/known_hosts" XDG_STATE_HOME="$WORK/state"
rm -f "$WORK/known_hosts"
rm -rf "$WORK/run"/easy-cs-ai-*

if ! virsh net-list --all --name | grep -qxF "$NET"; then
    cat >"$WORK/net.xml" <<EOF
<network>
  <name>$NET</name>
  <forward mode='nat'/>
  <bridge name='virbr-ecsaikvm' stp='on' delay='0'/>
  <ip address='$SUBNET.1' netmask='255.255.255.0'>
    <dhcp><range start='$SUBNET.10' end='$SUBNET.50'/></dhcp>
  </ip>
</network>
EOF
    virsh net-define "$WORK/net.xml" >/dev/null || exit 1
    MADE_NET=1
    virsh net-start "$NET" >/dev/null || { echo "cannot start the network $NET ($SUBNET.0/24 used? ECSAI_KVM_TEST_SUBNET)" >&2; exit 1; }
fi

step "the package of this working tree, served on $NET"
bash "$ROOT/package/build.sh" --output "$WORK/dist" >"$WORK/build.log" 2>&1 || { tail "$WORK/build.log"; exit 1; }
VERSION="$(sed -n 's/^readonly CLI_VERSION=//p' "$ROOT/package/bin/easy-cs-ai")"
PKG="easy-cs-ai-$VERSION.tar.gz"
URL="http://$SUBNET.1:$HTTP_PORT/$PKG"
(cd "$WORK/dist" && exec python3 -m http.server "$HTTP_PORT" --bind "$SUBNET.1" >/dev/null 2>&1) &
SERVE_PID=$!
check "the package is served at the URL of the scripts" curl -fsS --noproxy '*' --retry 10 --retry-delay 1 --retry-all-errors -o /dev/null -I "$URL"
# `script`, as the command runs it, with the package of this tree; everything else as it is
cat >"$WORK/easy-cs-ai" <<EOF
#!/bin/sh
if [ "\$1" = script ]; then
    exec bash "$ROOT/package/bin/easy-cs-ai" "\$@" --package-format tarball --package-version "$VERSION" --package-url "$URL" --package-file "$WORK/dist/$PKG"
fi
exec bash "$ROOT/package/bin/easy-cs-ai" "\$@"
EOF
chmod +x "$WORK/easy-cs-ai"
export EASY_CS_AI_BIN="$WORK/easy-cs-ai"

CONFIG="$WORK/config.json"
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
target() { # <file> <topology>
    cat >"$1" <<EOF
{ "schema_version": 1, "topology": "$2", "network": "$NET",
  "image": { "name": "ubuntu-24.04" },
  "ssh": { "user": "ubuntu", "identity_file": "$WORK/key" },
  "vm_defaults": { "vcpus": 2, "memory_mb": 3072, "disk_gb": 24 },
  "vms": { "engine": { "vcpus": 4, "memory_mb": 4096, "disk_gb": 20 }, "web": {} } }
EOF
}
TARGET="$WORK/target.json"
target "$TARGET" "$TOPOLOGY"

step "plan writes nothing"
kvm plan plan
expect "plan exits 0" 0 "$?"
check "plan says where a size comes from" shows plan "(target)"
expect "no domain made" 0 "$(domains)"
expect "no volume made" 0 "$(volumes)"

step "apply: creation, delivery, marks"
STARTED=1
kvm apply apply --yes
rc=$?
expect "apply exits 0" 0 "$rc"
((rc == 0)) || tail -40 "$WORK/apply.log" | sed 's/^/    | /'
expect "two domains" 2 "$(domains)"
expect "four volumes" 4 "$(volumes)"
for d in "$ENGINE" "$WEB"; do
    expect "$d is running" running "$(virsh domstate "$d")"
    expect "$d carries the mark of the topology" "$TOPOLOGY" "$(mark "$d" topology)"
    expect "$d carries its version" "$VERSION" "$(mark "$d" version)"
    check "$d has phase 1 marked" test -n "$(mark "$d" phase1)"
    check "$d starts with the hypervisor" grep -qE '^Autostart: +enable' <(virsh dominfo "$d")
done
check "the web VM has phase 2 marked" test -n "$(mark "$WEB" phase2)"
check "the engine VM is healthy (3 components)" healthy "$ENGINE" 3
check "the web VM is healthy (2 components)" healthy "$WEB" 2
check "the model of the engine VM is linked in LibreChat" grep -q link-script <(on "$WEB" 'sudo easy-cs-ai component chat-interface libre-chat list-endpoints')

step "apply again creates nothing"
before="$(uuids)"
kvm apply2 apply --yes
expect "apply exits 0" 0 "$?"
expect "the domains are the same ones" "$before" "$(uuids)"

step "a domain of the same name with no mark"
cat >"$WORK/foreign.xml" <<EOF
<domain type='kvm'>
  <name>$FOREIGN</name>
  <memory unit='MiB'>128</memory>
  <os><type arch='x86_64'>hvm</type></os>
</domain>
EOF
virsh define "$WORK/foreign.xml" >/dev/null && MADE_FOREIGN=1
target "$WORK/target-other.json" "$OTHER"
TARGET="$WORK/target-other.json" kvm foreign plan
expect "plan exits 2" 2 "$?"
check "the domain is still there" virsh dominfo "$FOREIGN"
virsh undefine "$FOREIGN" >/dev/null && MADE_FOREIGN=0

step "status"
kvm status status
expect "status exits 0" 0 "$?"
addr="$(address "$ENGINE")"
check "the engine VM has an address" test -n "$addr"
check "status gives it" shows status "$addr"

step "destroy keeps the disks"
kvm destroy destroy --yes
expect "destroy exits 0" 0 "$?"
expect "no domain left" 0 "$(domains)"
expect "the volumes stay" 4 "$(volumes)"

step "apply on the disks that stayed"
kvm stale apply --yes
expect "apply exits 4" 4 "$?"
check "it names the stale volume" shows stale "stale volume"
expect "no domain made" 0 "$(domains)"

step "destroy --delete-disks"
kvm delete destroy --yes --delete-disks
expect "destroy exits 0" 0 "$?"
expect "no volume left" 0 "$(volumes)"

step "apply after it"
kvm apply3 apply --yes
rc=$?
expect "apply exits 0" 0 "$rc"
((rc == 0)) || tail -40 "$WORK/apply3.log" | sed 's/^/    | /'
expect "two domains" 2 "$(domains)"
check "the web VM is healthy (2 components)" healthy "$WEB" 2

if ((!KEEP)); then
    step "destroy at the end"
    kvm end destroy --yes --delete-disks
    expect "destroy exits 0" 0 "$?"
    expect "no domain left" 0 "$(domains)"
    expect "no volume left" 0 "$(volumes)"
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0)) || printf '  %s\n' "${FAILED[@]}"
((FAIL == 0))
