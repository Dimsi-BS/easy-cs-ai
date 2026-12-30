#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

# The KVM integration (vm_script/lib/integration-kvm.sh), docs/spec-kvm.md, with the real library of the
# integrations, fake `virsh`, `virt-install`, `qemu-img` and `xorriso` (tests/unit/integration/kvm-bin)
# and the fake `easy-cs-ai` of the tests of the library. The image is given by `path`: the four forms and
# the signature are tested by image.bats.

setup() {
    T="${BATS_TEST_DIRNAME}/integration"
    ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    export STUB_LOG="$BATS_TEST_TMPDIR/stub.log" KVM_LOG="$BATS_TEST_TMPDIR/kvm.log" KVM_FAKE="$BATS_TEST_TMPDIR/hv"
    export EASY_CS_AI_KNOWN_HOSTS="$BATS_TEST_TMPDIR/known_hosts" XDG_STATE_HOME="$BATS_TEST_TMPDIR/state"
    export EASY_CS_AI_WAIT_INTERVAL=0 EASY_CS_AI_CHARSET=ascii ECSAI_KVM_DEV="$BATS_TEST_TMPDIR/kvm-device"
    export ECSAI_KVM_SHUTDOWN_WAIT_S=0
    unset KVM_UNREACHABLE KVM_HOST_MB KVM_POOL_FREE_GB KVM_METADATA_FAIL KVM_FAIL_MARK KVM_FAIL_UPLOAD KVM_FAIL_INSTALL KVM_IMAGE_GB
    unset STUB_FAIL_P1 STUB_FAIL_P2 STUB_GEN STUB_SCRIPT_RC STUB_HOSTS_RC EASY_CS_AI_BIN
    mkdir -p "$BATS_TEST_TMPDIR/bin" "$BATS_TEST_TMPDIR/work" "$KVM_FAKE"/{domains,seeds} "$KVM_FAKE/pools/default" "$KVM_FAKE/nets/default"
    cp "$T/easy-cs-ai" "$T"/kvm-bin/* "$BATS_TEST_TMPDIR/bin/"
    printf '#!/bin/sh\nexit 0\n' >"$BATS_TEST_TMPDIR/bin/ssh"
    chmod +x "$BATS_TEST_TMPDIR"/bin/*
    export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
    : >"$STUB_LOG"
    : >"$KVM_LOG"
    : >"$ECSAI_KVM_DEV"
    printf "<network><name>default</name><forward mode='nat'/><ip><dhcp/></ip></network>\n" >"$KVM_FAKE/nets/default/xml"
    cd "$BATS_TEST_TMPDIR/work"
    printf -- 'PRIVATE-SECRET\n' >"$BATS_TEST_TMPDIR/id_key"
    printf 'ssh-ed25519 AAAAPUBLIC ops\n' >"$BATS_TEST_TMPDIR/id_key.pub"
    printf 'IMAGE\n' >"$BATS_TEST_TMPDIR/image.img"
    CFG="$BATS_TEST_TMPDIR/cfg.json"
    TARGET="$BATS_TEST_TMPDIR/target.json"
    cat >"$CFG" <<JSON
{ "schema_version": 2,
  "vms": [ { "name": "engine", "resources": { "memory_mb": 8192, "disk_gb": 60 }, "components": [ { "component": "engine/eng", "name": "eng" } ] },
           { "name": "web", "components": [ { "component": "chat-interface/chat", "name": "chat" } ] } ],
  "links": [ { "model": { "vm_ref": "engine", "component_ref": "eng", "model_ref": "m1" },
               "chat_interface": { "vm_ref": "web", "component_ref": "chat" } } ] }
JSON
    write_target
    cat >"$BATS_TEST_TMPDIR/driver.sh" <<SH
set -euo pipefail
source "$ROOT/install_scripts/lib/common.sh"
source "$ROOT/vm_script/lib/integration.sh"
source "$ROOT/vm_script/lib/integration-kvm.sh"
INT_SCRIPT_ARGS=(--package-version 0.1.0)
integration_main kvm "\$@"
SH
    E=ecsai-chat-engine W=ecsai-chat-web
}

write_target() { # [<jq filter>]
    jq "${1:-.}" >"$TARGET" <<JSON
{ "schema_version": 1, "topology": "chat",
  "image": { "path": "image.img", "sha256": "$(sha256sum "$BATS_TEST_TMPDIR/image.img" | cut -d' ' -f1)" },
  "ssh": { "user": "ubuntu", "identity_file": "$BATS_TEST_TMPDIR/id_key" },
  "vm_defaults": { "vcpus": 2, "memory_mb": 4096, "disk_gb": 40 },
  "vms": { "engine": { "vcpus": 8 }, "web": {} } }
JSON
}

drive() {
    local verb="$1"
    shift
    run --separate-stderr bash "$BATS_TEST_TMPDIR/driver.sh" "$verb" "$CFG" --target "$TARGET" "$@"
}
create() { drive apply --yes --create-only "$@"; }
all() { printf '%s\n%s' "$output" "$stderr"; }
has() { [[ "$(all)" == *"$1"* ]] || { all; return 1; }; }
writes() { grep -cE '^(virsh (vol-create-as|vol-upload|vol-delete|metadata .*--set|net-define|net-start|start|destroy|shutdown|undefine|autostart)|virt-install --connect)' "$KVM_LOG" || true; }
volumes() { ls "$KVM_FAKE/pools/default" | tr '\n' ' '; }

@test "plan reads the hypervisor, says where each size comes from and writes nothing" {
    drive plan
    [ "$status" -eq 0 ] || { all; false; }
    has "engine (ecsai-chat-engine): 8 vCPU (target), 8192 MB (configuration), 60 GB disk (configuration), network default"
    has "web (ecsai-chat-web): 2 vCPU (default), 4096 MB (default), 40 GB disk (default)"
    has "memory: 12288 MB needed, 64512 MB left (1024 MB reserved for the hypervisor)"
    has "not tested it"
    [ "$(writes)" -eq 0 ]
}

@test "apply --create-only makes the volumes, the seed, the domain, its marks and the autostart, and runs nothing" {
    create
    [ "$status" -eq 0 ] || { all; false; }
    [ "$(volumes)" = "$E-seed.iso $E.qcow2 $W-seed.iso $W.qcow2 " ]
    [ "$(cat "$KVM_FAKE/pools/default/$E.qcow2")" = "$((60 * 1073741824))" ]
    grep -q 'topology="chat"' "$KVM_FAKE/domains/$E/metadata"
    grep -q 'vm="engine"' "$KVM_FAKE/domains/$E/metadata"
    grep -q 'version="0.1.0"' "$KVM_FAKE/domains/$E/metadata"
    [ -f "$KVM_FAKE/domains/$E/autostart" ]
    grep -q "^virt-install --connect qemu:///system --name $E --memory 8192 --vcpus 8 --cpu host-passthrough --import --disk vol=default/$E.qcow2,bus=virtio --disk vol=default/$E-seed.iso,device=cdrom --network network=default --osinfo detect=off,require=off --graphics none --noautoconsole$" "$KVM_LOG"
    ! grep -q -- '--phase' "$STUB_LOG"
}

@test "autostart false turns it off" {
    write_target '.autostart = false'
    create
    [ "$status" -eq 0 ]
    [ ! -f "$KVM_FAKE/domains/$E/autostart" ]
}

@test "the seed holds the name, the user and the public key, and no script and no secret" {
    create
    d="$KVM_FAKE/seeds/engine"
    grep -qx 'hostname: engine' "$d/user-data"
    grep -q 'name: ubuntu' "$d/user-data"
    grep -q 'ssh-ed25519 AAAAPUBLIC ops' "$d/user-data"
    grep -qx 'ssh_pwauth: false' "$d/user-data"
    grep -qx 'local-hostname: engine' "$d/meta-data"
    grep -q 'dhcp4: true' "$d/network-config"
    ! grep -rqE 'PRIVATE|runcmd|write_files' "$d"
}

@test "apply delivers the phases with the leases of libvirt as addresses" {
    drive apply --yes
    [ "$status" -eq 0 ] || { all; false; }
    [ "$(jq -r '.vms.engine.address' "$STUB_LOG.hosts.1")" = 192.168.122.10 ]
    grep -q 'phase1="' "$KVM_FAKE/domains/$E/metadata"
    grep -q 'phase2="' "$KVM_FAKE/domains/$W/metadata"
    grep -q 'topology="chat"' "$KVM_FAKE/domains/$W/metadata"
}

@test "a second apply creates nothing and takes the existing VMs as they are" {
    drive apply --yes
    : >"$KVM_LOG"
    drive apply --yes
    [ "$status" -eq 0 ] || { all; false; }
    ! grep -qE '^(virt-install --connect|virsh (vol-create-as|vol-upload|vol-delete|start|destroy|undefine))' "$KVM_LOG"
}

@test "vm_defaults that is not complete is exit 2 at plan, naming the field" {
    write_target 'del(.vm_defaults.vcpus)'
    drive plan
    [ "$status" -eq 2 ]
    has "missing: vcpus"
}

@test "a VM with gpu_memory_gb is exit 2, and nothing is written" {
    jq '.vms[0].resources.gpu_memory_gb = 8' "$CFG" >"$CFG.2" && mv "$CFG.2" "$CFG"
    create
    [ "$status" -eq 2 ]
    has "engine has gpu_memory_gb"
    [ "$(writes)" -eq 0 ]
}

@test "not enough memory, the reserve and the running domains counted, is exit 4 before any write" {
    mkdir -p "$KVM_FAKE/domains/other"
    echo running >"$KVM_FAKE/domains/other/state"
    echo 2 >"$KVM_FAKE/domains/other/vcpus"
    echo 4096 >"$KVM_FAKE/domains/other/memory"
    export KVM_HOST_MB=17000
    create
    [ "$status" -eq 4 ]
    has "not enough memory: the VMs need 12288 MB, 11880 MB are left"
    [ "$(writes)" -eq 0 ]
    drive plan
    [ "$status" -eq 4 ]
}

@test "not enough disk in the pool, on the virtual sizes, is exit 4" {
    export KVM_POOL_FREE_GB=99
    create
    [ "$status" -eq 4 ]
    has "the VMs need 100 GB, 99 GB are free"
    [ "$(writes)" -eq 0 ]
}

@test "a stale volume is exit 4 and is neither adopted nor overwritten" {
    echo 1 >"$KVM_FAKE/pools/default/$E.qcow2"
    create
    [ "$status" -eq 4 ]
    has "stale volume $E.qcow2"
    [ "$(writes)" -eq 0 ]
}

@test "a missing pool, network, public key or KVM device is exit 4 before any write" {
    write_target '.pool = "fast"'
    create
    [ "$status" -eq 4 ]
    has "no active storage pool fast"
    write_target '.network = "lan"'
    create
    [ "$status" -eq 4 ]
    has "no network lan"
    write_target
    mv "$BATS_TEST_TMPDIR/id_key.pub" "$BATS_TEST_TMPDIR/kept.pub"
    create
    [ "$status" -eq 4 ]
    has "no public key"
    mv "$BATS_TEST_TMPDIR/kept.pub" "$BATS_TEST_TMPDIR/id_key.pub"
    rm "$ECSAI_KVM_DEV"
    create
    [ "$status" -eq 4 ]
    [ "$(writes)" -eq 0 ]
}

@test "a missing tool fails the check with the apt line of the missing packages only" {
    run bash -c 'source "$1/install_scripts/lib/common.sh"; source "$1/vm_script/lib/integration-kvm.sh"
        PATH="$2" _kvm_tools virt-install qemu-img' _ "$ROOT" "$BATS_TEST_TMPDIR/only"
    [ "$status" -eq 1 ]
    [ "$output" = "fail missing tools: virt-install qemu-img (sudo apt install virtinst qemu-utils)" ]
}

@test "libvirt that does not answer is exit 5" {
    KVM_UNREACHABLE=1 drive plan
    [ "$status" -eq 5 ]
}

@test "a network with no DHCP is exit 4; one that forwards nowhere is accepted with a warning" {
    printf "<network><name>default</name><forward mode='bridge'/></network>\n" >"$KVM_FAKE/nets/default/xml"
    drive plan
    [ "$status" -eq 4 ]
    has "no DHCP of libvirt"
    printf "<network><name>default</name><ip><dhcp/></ip></network>\n" >"$KVM_FAKE/nets/default/xml"
    drive plan
    [ "$status" -eq 0 ]
    has "forwards nowhere"
}

@test "the network default is created when absent, and said in the plan" {
    rm -rf "$KVM_FAKE/nets/default"
    drive plan
    [ "$status" -eq 0 ] || { all; false; }
    has "apply creates it"
    [ ! -d "$KVM_FAKE/nets/default" ]
    create
    [ "$status" -eq 0 ] || { all; false; }
    grep -q "bridge name='virbr0'" "$KVM_FAKE/nets/default/xml"
    grep -q '^virsh net-autostart default' "$KVM_LOG"
}

@test "a domain of the same name with no mark is exit 2 and never touched; one of the same prefix is only listed" {
    mkdir -p "$KVM_FAKE/domains/ecsai-chat-old"
    echo running >"$KVM_FAKE/domains/ecsai-chat-old/state"
    drive plan
    [ "$status" -eq 0 ] || { all; false; }
    has "Not ours, same name"
    has "ecsai-chat-old"
    mv "$KVM_FAKE/domains/ecsai-chat-old" "$KVM_FAKE/domains/$E"
    create
    [ "$status" -eq 2 ]
    [ "$(writes)" -eq 0 ]
    drive status
    [ "$status" -eq 0 ] || { all; false; }
    drive destroy --yes
    [ -d "$KVM_FAKE/domains/$E" ]
}

@test "a failure of libvirt on the marks is exit 5, not a domain with no mark" {
    create
    KVM_METADATA_FAIL=1 drive status
    [ "$status" -eq 5 ]
}

@test "a creation that fails before its mark removes what this run made for that VM, and nothing made before" {
    KVM_FAIL_INSTALL=web create
    [ "$status" -eq 1 ] || { all; false; }
    [ "$(volumes)" = "$E-seed.iso $E.qcow2 " ]
    [ -d "$KVM_FAKE/domains/$E" ]
    [ ! -d "$KVM_FAKE/domains/$W" ]
    create
    [ "$status" -eq 0 ] || { all; false; }
    [ -d "$KVM_FAKE/domains/$W" ]
}

@test "a failed upload or a mark that cannot be written leaves neither volume nor domain" {
    KVM_FAIL_UPLOAD=seed create
    [ "$status" -eq 1 ]
    [ "$(volumes)" = "" ]
    KVM_FAIL_MARK=1 create
    [ "$status" -eq 1 ]
    [ "$(volumes)" = "" ]
    [ "$(ls "$KVM_FAKE/domains")" = "" ]
}

@test "a disk smaller than the image is refused" {
    KVM_IMAGE_GB=50 create
    [ "$status" -eq 4 ] || { all; false; }
    has "smaller than the image"
}

@test "a shut off VM is started and delivered, and the plan says start" {
    create
    echo 'shut off' >"$KVM_FAKE/domains/$E/state"
    drive plan
    [ "$status" -eq 0 ] || { all; false; }
    has "start: to do"
    drive apply --yes
    [ "$status" -eq 0 ] || { all; false; }
    grep -q "^virsh start $E" "$KVM_LOG"
    [ "$(jq -r '.vms.engine.address' "$STUB_LOG.hosts.1")" = 192.168.122.10 ]
}

@test "a paused VM is blocked (exit 4), the other goes on" {
    create
    echo paused >"$KVM_FAKE/domains/$W/state"
    drive apply --yes
    [ "$status" -eq 4 ] || { all; false; }
    has "is paused"
    grep -q 'phase1="' "$KVM_FAKE/domains/$E/metadata"
    ! grep -q 'phase1="' "$KVM_FAKE/domains/$W/metadata"
}

@test "a size that differs from the existing domain is a warning, and nothing is resized" {
    create
    write_target '.vms.engine.vcpus = 4 | .vms.engine.disk_gb = 80'
    drive plan --json
    [ "$status" -eq 0 ] || { all; false; }
    [ "$(jq '[.warnings[] | select(.kind == "size_differs" and .vm == "engine")] | length' <<<"$output")" = 2 ]
}

@test "destroy keeps the disks and notes them; destroy --delete-disks deletes them afterwards" {
    create
    echo 1 >"$KVM_FAKE/pools/default/unrelated.qcow2"
    drive destroy --yes
    [ "$status" -eq 0 ] || { all; false; }
    [ "$(ls "$KVM_FAKE/domains")" = "" ]
    [ "$(volumes)" = "$E-seed.iso $E.qcow2 $W-seed.iso $W.qcow2 unrelated.qcow2 " ]
    create
    [ "$status" -eq 4 ]
    has "stale volume"
    drive destroy --yes --delete-disks
    [ "$status" -eq 0 ] || { all; false; }
    [ "$(volumes)" = "unrelated.qcow2 " ]
    create
    [ "$status" -eq 0 ] || { all; false; }
}

@test "destroy --delete-disks deletes the volumes of the domains; a volume with no record is never deleted" {
    create
    drive destroy --yes --delete-disks
    [ "$status" -eq 0 ] || { all; false; }
    [ "$(volumes)" = "" ]
    echo 1 >"$KVM_FAKE/pools/default/$E.qcow2"
    drive destroy --yes --delete-disks
    [ "$status" -eq 0 ]
    [ "$(volumes)" = "$E.qcow2 " ]
}

@test "--delete-disks is an option of destroy only" {
    drive plan --delete-disks
    [ "$status" -eq 2 ]
}
