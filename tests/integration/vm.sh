#!/usr/bin/env bash
# A throw-away Ubuntu VM under libvirt/KVM to run the install scripts for real, see
# tests/integration/README.md.
#
#   vm.sh create | start | stop | status | ssh [command] | run <config.json> [--vm <name>] [--reuse] [--update <version> [--upgrade] | --previous] [--generate-only] | serve | address | link <config.json> --vm <name> [--host <vm>=<host>]... <link-file>... | destroy [--all | --net]
#
# create    downloads the cloud image of ECSAI_VM_DISTRO (checked against the published sums), makes a NAT
#           network of its own and the VM, and waits until it answers over SSH
# run       builds the package from this working tree, generates the VM script from a
#           configuration (easy-cs-ai script), runs it as root in the VM, prints its log;
#           for a configuration that names several VMs, --vm says which script this VM runs;
#           --reuse runs a script of the generation already made (the last one), without building or
#           generating again, so that every VM of a scenario runs scripts of the same generation
#           --update <v> installs a SECOND package on the machine as the update does: this working tree with its
#           CLI_VERSION set to <v>, a new generation pinning it (with --upgrade the scripts run apply --upgrade);
#           the installed package is not removed, the script itself decides; the generation it replaces is kept
#           as previous-generation. --previous runs the install script of that previous generation again, on the
#           machine as it is (no build, no download): the no-downgrade rule makes it stop
#           --generate-only stops once the package is built and the scripts generated ($ECSAI_VM_DIR/last-generation):
#           nothing is run on the VM, `easy-cs-ai deliver` does it
# serve     serves the package of the last generation over HTTP, in the foreground, until killed
# address   the IPv4 address of the VM
# ECSAI_VM_PACKAGE_FORMAT=deb  runs the same with the .deb the release workflow builds (nfpm) instead of the tarball (default)
# link      runs the link script (phase 2) of --vm from the last generation on this VM, with the
#           link files read from the machine that runs this command (they are copied, then removed)
# ssh       a shell on the VM as the user `tester` (commands as arguments, or on stdin)
# destroy   removes the VM, its disk and its network (a network shared through ECSAI_VM_NETWORK
#           stays, unless --net); --all also removes the image cache
#
# Several VMs: ECSAI_VM_NAME picks the VM a command is for, ECSAI_VM_NETWORK puts them on one
# network so that they reach each other (see tests/integration/multi-vm.sh)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="${ECSAI_VM_DIR:-$HOME/.cache/easy-cs-ai-vm}"
NAME="${ECSAI_VM_NAME:-ecsai-test}"
# the libvirt network the VM is on: its own (named like the VM) by default, one shared with other VMs when
# ECSAI_VM_NETWORK names it (the two-VM scenario: the two machines must reach each other)
NET="${ECSAI_VM_NETWORK:-$NAME}"
MEMORY_MB="${ECSAI_VM_MEMORY:-6144}"
VCPUS="${ECSAI_VM_VCPUS:-4}"
DISK_GB="${ECSAI_VM_DISK:-40}"
# The distribution of the VM: ubuntu-24.04 (the one the scenarios were run on), debian-12 or debian-13
# (written, not run yet, see tests/integration/README.md). ECSAI_VM_IMAGE_BASE, _FILE and _SUMS replace
# the image of the preset.
DISTRO="${ECSAI_VM_DISTRO:-ubuntu-24.04}"
case "$DISTRO" in
ubuntu-24.04)
    _base=https://cloud-images.ubuntu.com/releases/noble/release
    _file=ubuntu-24.04-server-cloudimg-amd64.img
    _sums=SHA256SUMS
    ;;
debian-12)
    _base=https://cloud.debian.org/images/cloud/bookworm/latest
    _file=debian-12-genericcloud-amd64.qcow2
    _sums=SHA512SUMS
    ;;
debian-13)
    _base=https://cloud.debian.org/images/cloud/trixie/latest
    _file=debian-13-genericcloud-amd64.qcow2
    _sums=SHA512SUMS
    ;;
*)
    printf '[vm] ERROR: unknown ECSAI_VM_DISTRO %s (ubuntu-24.04, debian-12 or debian-13)
' "$DISTRO" >&2
    exit 1
    ;;
esac
IMAGE_BASE="${ECSAI_VM_IMAGE_BASE:-$_base}"
IMAGE_FILE="${ECSAI_VM_IMAGE_FILE:-$_file}"
IMAGE_SUMS="${ECSAI_VM_IMAGE_SUMS:-$_sums}"
# A GPU for the VM (tests/integration/vllm-gpu.sh): the PCI addresses of the host's GPU and of its other
# functions, comma-separated (`lspci -nn | grep -i nvidia`, e.g. 0000:01:00.0,0000:01:00.1), handed to the
# VM by VFIO passthrough. The host needs the IOMMU on and the GPU bound to vfio-pci, free of the host.
GPU_PCI="${ECSAI_VM_GPU:-}"
# Another machine instead of a VM of ours (a workstation or a cloud VM with a GPU): ECSAI_VM_REMOTE=user@host,
# the user having passwordless sudo and the machine being a fresh Ubuntu 24.04 (or Debian). Then `ssh`, `run` and
# `status` work on it, and nothing creates, stops or destroys it. ECSAI_VM_REMOTE_PORT and ECSAI_VM_REMOTE_KEY
# are the SSH port and key (the agent or the default key otherwise).
REMOTE="${ECSAI_VM_REMOTE:-}"
REMOTE_PORT="${ECSAI_VM_REMOTE_PORT:-22}"
REMOTE_KEY="${ECSAI_VM_REMOTE_KEY:-}"
HTTP_PORT="${ECSAI_VM_HTTP_PORT:-8099}"
RUN_TIMEOUT="${ECSAI_VM_RUN_TIMEOUT:-2400}"
FIRST_SUBNET=151
export LIBVIRT_DEFAULT_URI="${LIBVIRT_DEFAULT_URI:-qemu:///system}"

log() { printf '[vm] %s\n' "$*" >&2; }
die() { printf '[vm] ERROR: %s\n' "$*" >&2; exit 1; }

usage() { sed -n '2,21p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

need() {
    local missing=() c
    for c in "$@"; do command -v "$c" >/dev/null 2>&1 || missing+=("$c"); done
    [[ ${#missing[@]} -eq 0 ]] || die "missing tools: ${missing[*]} (libvirt, qemu, virt-install, xorriso, openssl, curl, jq)"
}

need_libvirt() {
    need virsh virt-install qemu-img xorriso ssh ssh-keygen curl jq
    virsh list >/dev/null 2>&1 || die "no access to $LIBVIRT_DEFAULT_URI: is libvirtd running, and is your user in the libvirt group?"
    [[ -e /dev/kvm ]] || die "/dev/kvm is missing: hardware virtualisation is not available (under WSL, nested virtualisation must be on)"
}

# --- network -------------------------------------------------------------------------------
# A NAT network of our own, so the machine's default one is left alone. Its bridge and subnet
# are numbered: a bridge that survived a restart of libvirtd (it does under WSL) makes libvirt
# refuse the same address, and a new number gets around it. $WORK/net-number keeps the number
# of the last network created here, where the next creation starts: it says nothing of a network
# that exists already (shared through ECSAI_VM_NETWORK, created with another number, started as it
# is defined), so the address of the network is always read from libvirt (net_address). There is no
# libvirt network with ECSAI_VM_REMOTE: nothing here is called for a remote machine.

net_xml() { # <number>
    cat <<EOF
<network>
  <name>$NET</name>
  <forward mode='nat'/>
  <bridge name='virbr-ecsai$1' stp='on' delay='0'/>
  <ip address='192.168.$1.1' netmask='255.255.255.0'>
    <dhcp><range start='192.168.$1.10' end='192.168.$1.50'/></dhcp>
  </ip>
</network>
EOF
}

# where the numbering of a new network starts: never the address of a network (net_address)
net_number() { cat "$WORK/net-number" 2>/dev/null || printf '%s\n' "$FIRST_SUBNET"; }

# no `| grep -q` here: grep quits at the first match, virsh then dies of SIGPIPE and pipefail turns that into a failure
net_active() {
    local info
    info="$(virsh net-info "$NET" 2>/dev/null)" || return 1
    [[ "$info" =~ Active:[[:space:]]+yes ]]
}

ensure_network() {
    local n
    net_active && return 0
    if virsh net-info "$NET" >/dev/null 2>&1 && virsh net-start "$NET" >/dev/null 2>&1; then
        log "network $NET started as it is defined, gateway $(net_address || echo none)"
        return 0
    fi
    n="$(net_number)"
    for _ in $(seq 1 20); do
        virsh net-destroy "$NET" >/dev/null 2>&1 || true
        virsh net-undefine "$NET" >/dev/null 2>&1 || true
        net_xml "$n" >"$WORK/net.xml"
        if virsh net-define "$WORK/net.xml" >/dev/null 2>&1 && virsh net-start "$NET" >/dev/null 2>&1; then
            printf '%s\n' "$n" >"$WORK/net-number"
            log "network $NET on 192.168.$n.0/24"
            return 0
        fi
        n=$((n + 1))
    done
    die "could not start a NAT network: see 'virsh net-start $NET'"
}

# net_address: the IPv4 address of the network on this machine, the <ip address='…'> of `virsh net-dumpxml`
# (the live definition when the network is started); fails when the network is not defined or has none
net_address() {
    local xml line re="<ip[[:space:]][^>]*address=['\"]([0-9]+[.][0-9]+[.][0-9]+[.][0-9]+)['\"]"
    xml="$(virsh net-dumpxml "$NET" 2>/dev/null)" || return 1
    while IFS= read -r line; do
        if [[ "$line" =~ $re ]]; then
            printf '%s\n' "${BASH_REMATCH[1]}"
            return 0
        fi
    done <<<"$xml"
    return 1
}

# gateway: the address the VM reaches this machine at, where `run` serves the package
gateway() {
    virsh net-info "$NET" >/dev/null 2>&1 || die "no libvirt network $NET: '$0 start' creates it"
    net_address || die "the libvirt network $NET has no IPv4 address (no <ip address='…'> in 'virsh net-dumpxml $NET'): run serves the package to the VM from that address"
}

# --- the VM --------------------------------------------------------------------------------

vm_exists() { [[ -n "$REMOTE" ]] || virsh dominfo "$NAME" >/dev/null 2>&1; }
vm_running() { [[ -n "$REMOTE" ]] || [[ "$(virsh domstate "$NAME" 2>/dev/null)" == running ]]; }
vm_ip() {
    if [[ -n "$REMOTE" ]]; then
        printf '%s\n' "${REMOTE#*@}"
    else
        virsh domifaddr "$NAME" 2>/dev/null | awk '/ipv4/ { split($4, a, "/"); print a[1]; exit }'
    fi
}

# the SSH options and the target: the VM of ours as `tester`, or the remote machine
ssh_opts() {
    if [[ -n "$REMOTE" ]]; then
        SSH_OPTS=(-p "$REMOTE_PORT" -o StrictHostKeyChecking=accept-new -o LogLevel=ERROR)
        [[ -z "$REMOTE_KEY" ]] || SSH_OPTS+=(-i "$REMOTE_KEY")
    else
        SSH_OPTS=(-i "$WORK/key" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR)
    fi
}
ssh_target() { if [[ -n "$REMOTE" ]]; then printf '%s\n' "$REMOTE"; else printf 'tester@%s\n' "$(vm_ip)"; fi; }

ssh_base() {
    ssh_opts
    ssh "${SSH_OPTS[@]}" -o ConnectTimeout=5 -o BatchMode=yes "$@"
}

# copy_to_vm <file> <destination>
copy_to_vm() {
    local opts
    if [[ -n "$REMOTE" ]]; then
        opts=(-P "$REMOTE_PORT" -o StrictHostKeyChecking=accept-new -o LogLevel=ERROR)
        [[ -z "$REMOTE_KEY" ]] || opts+=(-i "$REMOTE_KEY")
    else
        opts=(-i "$WORK/key" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR)
    fi
    scp -q "${opts[@]}" "$1" "$(ssh_target):$2"
}

# vm_ssh [args…]: a command on the VM; without arguments, the commands on stdin.
vm_ssh() {
    local ip target
    ip="$(vm_ip)"
    [[ -n "$ip" ]] || die "the VM has no address: is it running? ($0 start)"
    target="$(ssh_target)"
    if [[ $# -gt 0 ]]; then
        ssh_base -n "$target" "$@"
    else
        ssh_base "$target" 'bash -s'
    fi
}

wait_ssh() { # [timeout]
    local deadline=$((SECONDS + ${1:-300})) ip="" target
    while ((SECONDS < deadline)); do
        ip="$(vm_ip)"
        target="$(ssh_target)"
        if [[ -n "$ip" ]] && ssh_base "$target" true 2>/dev/null; then
            ssh_base "$target" 'cloud-init status --wait >/dev/null 2>&1 || true'
            log "the VM answers on $ip"
            return 0
        fi
        sleep 5
    done
    die "the VM does not answer over SSH after ${1:-300}s"
}

# not_remote <command>: a VM of ours is created, stopped and destroyed here, a remote machine never
not_remote() { [[ -z "$REMOTE" ]] || die "$1 is for the VMs of this script: $REMOTE is a machine you manage (ECSAI_VM_REMOTE)"; }

# image_sum <file> <published sum>: the sum of the file, in the algorithm the published one is in
# (64 hex digits: SHA-256 as Ubuntu publishes, 128: SHA-512 as Debian does).
image_sum() {
    case "${#2}" in
    64) sha256sum "$1" | awk '{print $1}' ;;
    128) sha512sum "$1" | awk '{print $1}' ;;
    *) die "unexpected checksum length for $IMAGE_FILE: ${#2}" ;;
    esac
}

fetch_image() {
    local sum image
    mkdir -p "$WORK"
    # one cached file per image, so that two distributions do not overwrite each other
    image="$WORK/base-$IMAGE_FILE"
    sum="$(curl -fsSL "$IMAGE_BASE/$IMAGE_SUMS" | awk -v f="$IMAGE_FILE" '$2 == "*" f || $2 == f { print $1 }')"
    [[ -n "$sum" ]] || die "no checksum published for $IMAGE_FILE at $IMAGE_BASE/$IMAGE_SUMS"
    if [[ ! -f "$image" || "$(image_sum "$image" "$sum")" != "$sum" ]]; then
        log "downloading $IMAGE_FILE"
        curl -fL -sS --retry 3 -o "$image.part" "$IMAGE_BASE/$IMAGE_FILE"
        mv "$image.part" "$image"
    fi
    [[ "$(image_sum "$image" "$sum")" == "$sum" ]] || die "checksum mismatch for the cloud image"
    BASE_IMAGE="$image"
}

cmd_create() {
    not_remote create
    need_libvirt
    vm_exists && die "the VM $NAME already exists: '$0 destroy' first, or '$0 start'"
    mkdir -p "$WORK"
    [[ -f "$WORK/key" ]] || ssh-keygen -q -t ed25519 -N '' -C easy-cs-ai-test -f "$WORK/key"
    fetch_image
    ensure_network

    cat >"$WORK/user-data" <<EOF
#cloud-config
hostname: $NAME
users:
  - name: tester
    sudo: ALL=(ALL) NOPASSWD:ALL
    shell: /bin/bash
    lock_passwd: true
    ssh_authorized_keys:
      - $(cat "$WORK/key.pub")
ssh_pwauth: false
EOF
    printf 'instance-id: %s-%s\nlocal-hostname: %s\n' "$NAME" "$(date +%s)" "$NAME" >"$WORK/meta-data"
    # the Debian cloud images bring no network up from the seed alone: say it (DHCP on any ethernet card)
    cat >"$WORK/network-config" <<'EOF'
version: 2
ethernets:
  nics:
    match:
      name: "e*"
    dhcp4: true
EOF
    rm -f "$WORK/seed.iso"
    (cd "$WORK" && xorriso -as mkisofs -o seed.iso -V cidata -J -r user-data meta-data network-config >/dev/null 2>&1)
    cp "$BASE_IMAGE" "$WORK/disk.qcow2"
    qemu-img resize -q "$WORK/disk.qcow2" "${DISK_GB}G"

    # the disk goes through the libvirt pool: the user's own directories are out of reach of qemu
    virsh vol-delete "$NAME.qcow2" --pool default >/dev/null 2>&1 || true
    virsh vol-delete "$NAME-seed.iso" --pool default >/dev/null 2>&1 || true
    virsh vol-create-as default "$NAME.qcow2" "${DISK_GB}G" --format qcow2 >/dev/null
    virsh vol-upload "$NAME.qcow2" "$WORK/disk.qcow2" --pool default
    virsh vol-create-as default "$NAME-seed.iso" 1M --format raw >/dev/null
    virsh vol-upload "$NAME-seed.iso" "$WORK/seed.iso" --pool default
    rm -f "$WORK/disk.qcow2"

    # a GPU by VFIO passthrough: one --host-device per PCI function (0000:01:00.0 is pci_0000_01_00_0 for libvirt)
    local gpu_args=() addr
    if [[ -n "$GPU_PCI" ]]; then
        for addr in ${GPU_PCI//,/ }; do
            [[ "$addr" =~ ^[0-9a-fA-F]{4}:[0-9a-fA-F]{2}:[0-9a-fA-F]{2}\.[0-7]$ ]] || die "ECSAI_VM_GPU: '$addr' is not a PCI address (0000:01:00.0)"
            gpu_args+=(--host-device "pci_${addr//[:.]/_}")
        done
        # memory is pinned for a passthrough device, so it must be the VM's own
        log "the GPU $GPU_PCI goes to the VM $NAME (VFIO passthrough)"
    fi
    log "creating the VM $NAME ($VCPUS vCPU, $MEMORY_MB MB, ${DISK_GB} GB)"
    virt-install --name "$NAME" --memory "$MEMORY_MB" --vcpus "$VCPUS" --cpu host-passthrough \
        --import --disk "vol=default/$NAME.qcow2,bus=virtio" --disk "vol=default/$NAME-seed.iso,device=cdrom" \
        --network "network=$NET,model=virtio" --osinfo detect=off,require=off --graphics none --noautoconsole \
        ${gpu_args[@]+"${gpu_args[@]}"} >/dev/null
    wait_ssh 300
}

# serve: the package of the last generation, at the URL its scripts hold, until this process is killed
cmd_serve() {
    local gw
    not_remote serve
    need_libvirt
    need python3
    [[ -d "$WORK/dist" ]] || die "serve: no package built yet ('$0 run <config.json> --generate-only')"
    gw="$(gateway)"
    cd "$WORK/dist" && exec python3 -m http.server "$HTTP_PORT" --bind "$gw" >/dev/null 2>&1
}

cmd_address() {
    local ip
    [[ -n "$REMOTE" ]] || need_libvirt
    ip="$(vm_ip)"
    [[ -n "$ip" ]] || die "no address for the VM $NAME: is it running?"
    printf '%s\n' "$ip"
}

cmd_start() {
    if [[ -n "$REMOTE" ]]; then
        wait_ssh 60
        return 0
    fi
    need_libvirt
    vm_exists || die "no VM $NAME: '$0 create' first"
    ensure_network
    vm_running || virsh start "$NAME" >/dev/null
    wait_ssh 300
}

cmd_stop() {
    not_remote stop
    need_libvirt
    vm_exists || return 0
    vm_running || return 0
    virsh shutdown "$NAME" >/dev/null 2>&1 || true
    for _ in $(seq 1 30); do vm_running || return 0; sleep 2; done
    virsh destroy "$NAME" >/dev/null 2>&1 || true
}

cmd_status() {
    if [[ -n "$REMOTE" ]]; then
        printf '%s: remote machine, %s
' "$REMOTE" "$(ssh_base "$REMOTE" true 2>/dev/null && echo reachable || echo unreachable)"
        return 0
    fi
    need_libvirt
    if ! vm_exists; then echo "no VM $NAME"; return 0; fi
    printf '%s: %s, address %s, network %s (gateway %s)\n' "$NAME" "$(virsh domstate "$NAME")" "$(vm_ip || true)" \
        "$NET" "$(net_address || echo none)"
}

cmd_destroy() {
    not_remote destroy
    need_libvirt
    if vm_running; then virsh destroy "$NAME" >/dev/null 2>&1 || true; fi
    if vm_exists; then virsh undefine "$NAME" --nvram >/dev/null 2>&1 || true; fi
    virsh vol-delete "$NAME.qcow2" --pool default >/dev/null 2>&1 || true
    virsh vol-delete "$NAME-seed.iso" --pool default >/dev/null 2>&1 || true
    # its own network goes with it; a shared one (ECSAI_VM_NETWORK) stays for the other VMs, unless --net or --all
    if [[ "$NET" == "$NAME" || "${1:-}" == --all || "${1:-}" == --net ]]; then
        virsh net-destroy "$NET" >/dev/null 2>&1 || true
        virsh net-undefine "$NET" >/dev/null 2>&1 || true
    fi
    if [[ "${1:-}" == --all ]]; then
        rm -rf "$WORK"
        log "removed $WORK"
    fi
    log "VM $NAME and its disk are removed"
}

# --- run -----------------------------------------------------------------------------------

# ollama_pins <version> <ollama.sh>: the sha256 of that release of Ollama (its published sha256sum.txt) in the PINNED_SHA256
# of that copy of the script, which checks the default version against it
ollama_pins() {
    local sums arch hash
    sums="$(curl -fsSL "https://github.com/ollama/ollama/releases/download/v$1/sha256sum.txt")" || die "no sha256sum.txt for Ollama $1"
    for arch in amd64 arm64; do
        hash="$(awk -v f="ollama-linux-$arch.tar.zst" '{ n = $2; sub(/^\*?(\.\/)?/, "", n); if (n == f) print $1 }' <<<"$sums")"
        [[ -z "$hash" ]] || sed -i "s/^\(    \[$arch\]=\).*/\1$hash/" "$2"
    done
}

# package_file <tarball|deb> <version>: the file name the generated script downloads (the names of the release)
package_file() {
    if [[ "$1" == deb ]]; then printf 'easy-cs-ai_%s_all.deb' "$2"; else printf 'easy-cs-ai-%s.tar.gz' "$2"; fi
}

# build_package <tree> <dist> <tarball|deb>: what the release workflow builds (package/build.sh, then
# package/build-native.sh with nfpm for the deb). nfpm: $ECSAI_NFPM, the PATH, or the cache of tests/packaging.
build_package() {
    local tree="$1" out="$2" format="$3" nfpm
    bash "$tree/package/build.sh" --output "$out" >/dev/null
    [[ "$format" == deb ]] || return 0
    nfpm="${ECSAI_NFPM:-$(command -v nfpm || true)}"
    [[ -n "$nfpm" ]] || nfpm="$(find "${ECSAI_PKG_CACHE:-$HOME/.cache/easy-cs-ai-pkg}" -name nfpm -type f -perm -u+x 2>/dev/null | head -1)"
    [[ -n "$nfpm" ]] || die "ECSAI_VM_PACKAGE_FORMAT=deb needs nfpm (ECSAI_NFPM, the PATH, or run tests/packaging/packages.sh once to cache it)"
    bash "$tree/package/build-native.sh" --nfpm "$nfpm" --output "$out" >/dev/null
}

# cmd_run <config.json> [--vm <name>]: the package of this working tree, the install script (phase 1)
# generated from the configuration, run as root in the VM; the generation is kept in
# $WORK/last-generation. A configuration that names several VMs gives one script per VM: --vm picks the
# one of this VM. Returns the exit code of the script.
cmd_run() {
    local config="${1:-}" which="" fmt pkg name version dist script gen folder gw http_pid="" rc=0 end reuse=0 arg update="" upgrade=0 previous=0 generate=0 src i embedded
    shift || true
    while [[ $# -gt 0 ]]; do
        arg="$1"
        shift
        case "$arg" in
        --vm) which="${1:-}"; shift || true ;;
        --reuse) reuse=1 ;;
        --update) update="${1:-}"; shift || true; [[ -n "$update" ]] || die "--update needs a version" ;;
        --upgrade) upgrade=1 ;;
        --previous) previous=1 ;;
        --generate-only) generate=1 ;;
        *) die "usage: $0 run <config.json> [--vm <name>] [--reuse] [--update <version> [--upgrade] | --previous]" ;;
        esac
    done
    [[ -r "$config" ]] || die "usage: $0 run <config.json> [--vm <name>] [--reuse] [--update <version> [--upgrade] | --previous]"
    ((!upgrade)) || [[ -n "$update" ]] || die "--upgrade goes with --update <version>"
    ((!previous)) || [[ -z "$update" ]] || die "--previous and --update exclude each other"
    ((!generate)) || { ((!reuse && !previous)) && [[ -z "$update" && -z "$REMOTE" ]]; } || die "--generate-only takes no --reuse, --update or --previous, and no ECSAI_VM_REMOTE"
    local package_url
    if [[ -n "$REMOTE" ]]; then
        need python3 sha256sum ssh scp jq
    else
        need_libvirt
        need python3 sha256sum
    fi
    vm_running || cmd_start
    version="$(sed -n 's/^readonly CLI_VERSION=//p' "$ROOT/package/bin/easy-cs-ai")"
    dist="$WORK/dist"
    gen="$WORK/generation"
    fmt="${ECSAI_VM_PACKAGE_FORMAT:-tarball}"
    case "$fmt" in tarball | deb) ;; *) die "ECSAI_VM_PACKAGE_FORMAT: tarball (default) or deb, not $fmt" ;; esac
    pkg="$(package_file "$fmt" "$version")"
    if [[ -n "$update" ]]; then
        # the second package: this working tree, its CLI_VERSION set to the version of the update
        version="$update"
        pkg="$(package_file "$fmt" "$version")"
        dist="$WORK/dist-update"
        src="$WORK/update-tree"
        if ((reuse)); then
            [[ -d "$WORK/last-generation" && -f "$dist/$pkg" ]] || die "--reuse --update $update: no update generation made yet"
        else
            rm -rf "$gen" "$src"
            mkdir -p "$dist" "$gen" "$src"
            cp -a "$ROOT/package" "$ROOT/install_scripts" "$ROOT/vm_script" "$src/"
            sed -i "s/^readonly CLI_VERSION=.*/readonly CLI_VERSION=$update/" "$src/package/bin/easy-cs-ai"
            # a component that really moves: the default version of Ollama in the new package (a release that exists)
            if [[ -n "${ECSAI_UPDATE_OLLAMA_VERSION:-}" ]]; then
                sed -i "s/^readonly DEFAULT_VERSION=.*/readonly DEFAULT_VERSION=$ECSAI_UPDATE_OLLAMA_VERSION/" "$src/install_scripts/engine/ollama.sh"
                # the default version is checked against PINNED_SHA256, not against the sums of its release: pin those of the new one
                ollama_pins "$ECSAI_UPDATE_OLLAMA_VERSION" "$src/install_scripts/engine/ollama.sh"
            fi
            build_package "$src" "$dist" "$fmt"
        fi
    elif ((previous)); then
        [[ -d "$WORK/previous-generation" ]] || die "--previous: no previous generation (run with --update first)"
    elif ((reuse)); then
        [[ -d "$WORK/last-generation" && -f "$dist/$pkg" ]] || die "--reuse: no generation made yet by a run without it"
    else
        rm -rf "$gen"
        mkdir -p "$dist" "$gen"
        build_package "$ROOT" "$dist" "$fmt"
    fi
    if [[ -n "$REMOTE" ]]; then
        # a machine that cannot reach this one over HTTP: the package is copied to it and read from a file
        package_url="file:///tmp/ecsai-package/$pkg"
    else
        gw="$(gateway)"
        package_url="http://$gw:$HTTP_PORT/$pkg"
    fi
    local gflags=()
    ((!upgrade)) || gflags+=(--upgrade)
    if ((!reuse && !previous)); then
        EASY_CS_AI_CLI_VERSION="$version" bash "$ROOT/vm_script/script.sh" "$config" --package-format "$fmt" \
            --package-url "$package_url" --package-file "$dist/$pkg" \
            --package-version "$version" "${gflags[@]}" --output-in "$gen" >&2
        # one new folder per generation: the install script of each VM is phase 1 (easy-cs-ai-1-install-<vm>.sh)
        folder="$(find "$gen" -maxdepth 1 -name 'easy-cs-ai-*' | sort | tail -1)"
        # an update keeps the generation it replaces: the old script is run once more after it
        # (only when the last generation pins another version: a second update to the same version, with --upgrade,
        # replaces the first one and the generation before both stays the previous one)
        if [[ -n "$update" && -d "$WORK/last-generation" && "$(cat "$WORK/last-generation/.pinned-version" 2>/dev/null)" != "$version" ]]; then
            rm -rf "$WORK/previous-generation"
            mv "$WORK/last-generation" "$WORK/previous-generation"
        fi
        rm -rf "$WORK/last-generation"
        mv "$folder" "$WORK/last-generation"
        printf '%s\n' "$version" >"$WORK/last-generation/.pinned-version"
    fi
    ((!generate)) || return 0
    folder="$WORK/last-generation"
    ((!previous)) || folder="$WORK/previous-generation"
    if jq -e '(.vms | length) > 1' "$config" >/dev/null; then
        [[ -n "$which" ]] || die "$config names several VMs: say which one this VM is with --vm <name>"
        script="$folder/easy-cs-ai-1-install-$which.sh"
        [[ -f "$script" ]] || die "$config has no VM named $which"
    elif jq -e '.vms[0] | has("name")' "$config" >/dev/null; then
        # a file of one VM that names it: one script, named after the VM, and no --vm needed
        name="$(jq -r '.vms[0].name' "$config")"
        [[ -z "$which" || "$which" == "$name" ]] || die "--vm $which: $config names the VM $name only"
        script="$folder/easy-cs-ai-1-install-$name.sh"
        [[ -f "$script" ]] || die "$config gave no script $script"
    else
        [[ -z "$which" ]] || die "--vm $which: $config names no VM"
        script="$folder/easy-cs-ai-1-install.sh"
    fi

    # the generated script skips the download when this version is installed: remove the
    # package so that it is the code of this working tree that runs (the components stay)
    # (an update or the run of the previous generation leaves the installed package: the script decides)
    if [[ -z "$update" ]] && ((!previous)); then
        vm_ssh 'sudo rm -rf /opt/easy-cs-ai /usr/local/bin/easy-cs-ai'
        if [[ "$fmt" == deb ]]; then vm_ssh 'sudo dpkg -r easy-cs-ai >/dev/null 2>&1; true'; fi
    fi
    if ((previous)); then
        :
    elif [[ -n "$REMOTE" ]]; then
        vm_ssh 'rm -rf /tmp/ecsai-package && mkdir -p /tmp/ecsai-package'
        copy_to_vm "$dist/$pkg" "/tmp/ecsai-package/$pkg"
    else
        # --reuse sends the script of an earlier generation, whose URL was fixed when it was generated: if the
        # network has another address now, the VM would download from the old one and fail with exit 5
        if ((reuse)); then
            embedded="$(sed -n "s/^PACKAGE_URL='\(.*\)'\$/\1/p" "$script" | head -1)"
            [[ -z "$embedded" || "$embedded" == "$package_url" ]] ||
                die "$script downloads the package from $embedded, but the network $NET is now at $gw (it was made again): run again without --reuse so that the scripts are generated for the new address (then the VMs of a scenario run the scripts of one generation again)"
        fi
        (cd "$dist" && exec python3 -m http.server "$HTTP_PORT" --bind "$gw" >/dev/null 2>&1) &
        http_pid=$!
        # shellcheck disable=SC2064
        trap "kill $http_pid 2>/dev/null || true" EXIT
        # the package is there before the VM downloads it: a server that could not start (the port is taken,
        # the address is not one of this machine) would only show as the exit 5 of the install script
        for i in $(seq 1 20); do
            curl -fsS --noproxy '*' --connect-timeout 2 --max-time 10 -o /dev/null -I "$package_url" 2>/dev/null && break
            if ! kill -0 "$http_pid" 2>/dev/null || ((i == 20)); then
                die "no package at $package_url: the HTTP server did not start on $gw:$HTTP_PORT (port taken, or not an address of this machine: see 'virsh net-dumpxml $NET')"
            fi
            sleep 0.5
        done
    fi
    copy_to_vm "$script" /tmp/vm-install.sh
    vm_ssh 'sudo rm -f /var/log/ecsai-install.log; sudo nohup bash -c "bash /tmp/vm-install.sh > /var/log/ecsai-install.log 2>&1; echo EXIT=\$? >> /var/log/ecsai-install.log" >/dev/null 2>&1 &'

    end=$((SECONDS + RUN_TIMEOUT))
    until vm_ssh 'sudo grep -q "^EXIT=" /var/log/ecsai-install.log' 2>/dev/null; do
        ((SECONDS < end)) || { log "the script is still running after ${RUN_TIMEOUT}s"; rc=124; break; }
        sleep 10
    done
    # the lines of the scripts, without the progress bars and the package manager's output
    vm_ssh "sudo tr '\r' '\n' </var/log/ecsai-install.log | grep -E '^(\[(INFO|WARN|ERROR)\]|EXIT=)' | cut -c1-220" || true
    if ((rc == 0)); then
        rc="$(vm_ssh "sudo sed -n 's/^EXIT=//p' /var/log/ecsai-install.log | tail -1")"
    fi
    return "$rc"
}

# cmd_link <config.json> --vm <name> <link-file>...: the link script (phase 2) of the VM, from the last
# generation, run as root in this VM with the link files copied to it (the script removes them
# at the end of a successful run). Returns the exit code of the script. The package is already installed by the
# install script (phase 1) of this VM.
cmd_link() {
    local config="${1:-}" which="" script f i=0 rc=0 remote=() opts=() files=()
    shift || true
    [[ "${1:-}" == --vm ]] || die "usage: $0 link <config.json> --vm <name> <link-file>..."
    which="${2:-}"
    shift 2 || true
    while [[ $# -gt 0 ]]; do
        case "$1" in
        --host) [[ "${2:-}" == ?*=?* ]] || die "--host needs <engine-vm>=<host>"; opts+=("--host" "$2"); shift 2 ;;
        *) files+=("$1"); shift ;;
        esac
    done
    [[ -r "$config" && -n "$which" && ${#files[@]} -gt 0 ]] || die "usage: $0 link <config.json> --vm <name> [--host <engine-vm>=<host>]... <link-file>..."
    script="$WORK/last-generation/easy-cs-ai-2-link-$which.sh"
    [[ -f "$script" ]] || die "no link script for $which in $WORK/last-generation (run the install scripts first)"
    vm_running || cmd_start
    copy_to_vm "$script" /tmp/vm-link.sh
    for f in "${files[@]}"; do
        i=$((i + 1))
        [[ -r "$f" ]] || die "link file not readable: $f"
        copy_to_vm "$f" "/tmp/ecsai-link-$i.json"
        vm_ssh "chmod 600 /tmp/ecsai-link-$i.json"
        remote+=("/tmp/ecsai-link-$i.json")
    done
    vm_ssh "sudo bash /tmp/vm-link.sh ${opts[*]} ${remote[*]}" || rc=$?
    vm_ssh "rm -f /tmp/vm-link.sh ${remote[*]}" || true
    return "$rc"
}

main() {
    local cmd="${1:-help}"
    shift || true
    case "$cmd" in
    create) cmd_create "$@" ;;
    start) cmd_start "$@" ;;
    stop) cmd_stop "$@" ;;
    status) cmd_status "$@" ;;
    ssh) vm_ssh "$@" ;;
    run) cmd_run "$@" ;;
    serve) cmd_serve "$@" ;;
    address) cmd_address "$@" ;;
    link) cmd_link "$@" ;;
    destroy) cmd_destroy "$@" ;;
    help | --help | -h) usage ;;
    *) usage >&2; exit 2 ;;
    esac
}

main "$@"
