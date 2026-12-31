# shellcheck shell=bash
# shellcheck disable=SC2153,SC2034  # INT_* are the variables of the library this file completes
# shellcheck disable=SC2016  # the jq programs are in single quotes on purpose
# The KVM half of the library of the integrations (docs/spec-kvm.md): what `easy-cs-ai integration kvm`
# does on the libvirt of the machine it runs on. Sourced after integration.sh, which holds the loop;
# the functions below are those its contract asks of an integration. image.sh gets the base image.
#
# Environment (the tests set them; there is no reason to otherwise):
#   ECSAI_KVM_DEV             the device that says KVM is there, default /dev/kvm
#   ECSAI_KVM_SHUTDOWN_WAIT_S seconds a VM is given to shut down before it is stopped, default 60

# shellcheck source=image.sh
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/image.sh"

readonly KVM_URI=qemu:///system
readonly KVM_MARKS_NS=urn:easy-cs-ai:marks:1
readonly KVM_MARKS_KEY=ecsai

KVM_DELETE_DISKS=0

# every virsh runs with LC_ALL=C: it answers 1 to every failure, only its message tells them apart
_kvm_virsh() { LC_ALL=C virsh -c "$KVM_URI" "$@"; }

_kvm_target() { jq -r "$1" <<<"$INT_TARGET_JSON"; }
_kvm_network() { _kvm_target '.network // "default"'; }
_kvm_pool() { _kvm_target '.pool // "default"'; }
_kvm_reserve_mb() { _kvm_target '.host_reserve_memory_mb // 1024'; }
_kvm_autostart() { _kvm_target 'if .autostart == false then "false" else "true" end'; }
_kvm_volume() { printf '%s.qcow2' "$1"; }
_kvm_seed_volume() { printf '%s-seed.iso' "$1"; }

# _kvm_image_args: set KVM_IMG=(name url path sha256) from the target; a relative path is relative to it
_kvm_image_args() {
    local path
    KVM_IMG=("$(_kvm_target '.image.name // ""')" "$(_kvm_target '.image.url // ""')" "" "$(_kvm_target '.image.sha256 // ""')")
    path="$(_kvm_target '.image.path // ""')"
    [[ -z "$path" ]] || KVM_IMG[2]="$(_int_expand_path "$path" "$INT_TARGET_DIR")"
}

# _kvm_in <name> <list>: existence is tested by listing; `pool-list --name` pads its names with spaces
_kvm_in() {
    local line
    while read -r line; do # read trims the padding
        [[ "$line" != "$1" ]] || return 0
    done <<<"$2"
    return 1
}

kvm_usage() {
    printf '  --delete-disks         destroy: delete the disks and seeds too (kept by default)\n'
}

kvm_parse_option() {
    if [[ "$1" == --delete-disks && "$INT_VERB" == destroy ]]; then
        KVM_DELETE_DISKS=1
        INT_CONSUMED=1
    fi
}

# --- checks of the hypervisor ----------------------------------------------------------------

# _kvm_tools <tool>...: one "fail" line with the apt line of the missing ones
_kvm_tools() {
    local t pkg missing=() pkgs=()
    for t in "$@"; do
        command -v "$t" >/dev/null 2>&1 && continue
        case "$t" in
        virsh) pkg=libvirt-clients ;;
        virt-install) pkg=virtinst ;;
        qemu-img) pkg=qemu-utils ;;
        ssh) pkg=openssh-client ;;
        *) pkg="$t" ;;
        esac
        missing+=("$t") pkgs+=("$pkg")
    done
    ((${#missing[@]} == 0)) && return 0
    printf 'fail missing tools: %s (sudo apt install %s)\n' "${missing[*]}" "${pkgs[*]}"
    return 1
}

# _kvm_check_target: the fields of the target that are ours (exit 2)
_kvm_check_target() {
    local bad
    bad="$(jq -r '
        def name: type == "string" and test("^[A-Za-z0-9][A-Za-z0-9._-]*$");
        [ (if has("network") and (.network | name | not) then "network is the name of a libvirt network" else empty end),
          (if has("pool") and (.pool | name | not) then "pool is the name of a storage pool" else empty end),
          (if (.image | type) != "object" then "image is required: name, url or path, with sha256" else empty end),
          (if has("autostart") and (.autostart | type) != "boolean" then "autostart is true or false" else empty end),
          (if has("host_reserve_memory_mb") and (.host_reserve_memory_mb | type != "number" or . < 0 or . != floor) then "host_reserve_memory_mb is a whole number, 0 or more" else empty end)
        ] | join("; ")' <<<"$INT_TARGET_JSON")"
    if [[ -n "$bad" ]]; then
        printf 'fail %s: %s\n' "$INT_TARGET" "$bad"
        return 2
    fi
    bad="$(jq -r '[ "vcpus", "memory_mb", "disk_gb" ] - [ (.vm_defaults // {}) | to_entries[]
        | select((.value | type) == "number" and .value >= 1 and .value == (.value | floor)) | .key ] | join(", ")' <<<"$INT_TARGET_JSON")"
    if [[ -n "$bad" ]]; then
        printf 'fail %s: vm_defaults must give vcpus, memory_mb and disk_gb (whole numbers), missing: %s\n' "$INT_TARGET" "$bad"
        return 2
    fi
}

kvm_check() {
    local rc=0 dev="${ECSAI_KVM_DEV:-/dev/kvm}" creating=0 pool net nets pools xml out
    [[ "$INT_VERB" != plan && "$INT_VERB" != apply ]] || creating=1
    if ((creating)); then
        _kvm_check_target || return $?
        _kvm_image_args
        local tools=(virsh virt-install qemu-img xorriso ssh curl jq)
        [[ -z "${KVM_IMG[0]}" ]] || tools+=(gpgv)
        _kvm_tools "${tools[@]}" || return "$EXIT_PRECONDITION"
    else
        _kvm_tools virsh jq || return "$EXIT_PRECONDITION"
    fi
    if ! _kvm_virsh list --name >/dev/null 2>&1; then
        printf 'fail libvirt does not answer on %s: is libvirtd running, and is your user in the libvirt group?\n' "$KVM_URI"
        return "$EXIT_NETWORK"
    fi
    printf 'ok libvirt answers on %s\n' "$KVM_URI"
    ((creating)) || return 0

    if [[ -e "$dev" ]]; then
        printf 'ok KVM is available (%s)\n' "$dev"
    else
        printf 'fail %s is missing: no hardware virtualisation on this machine\n' "$dev"
        rc="$EXIT_PRECONDITION"
    fi
    if [[ -r "$INT_IDENTITY.pub" ]]; then
        printf 'ok the public key %s.pub goes in the VMs\n' "$INT_IDENTITY"
    else
        printf 'fail no public key %s.pub next to ssh.identity_file\n' "$INT_IDENTITY"
        rc="$EXIT_PRECONDITION"
    fi

    pool="$(_kvm_pool)"
    pools="$(_kvm_virsh pool-list --name)"
    if _kvm_in "$pool" "$pools"; then
        printf 'ok storage pool %s is active\n' "$pool"
    else
        printf 'fail no active storage pool %s (virsh pool-list --all)\n' "$pool"
        rc="$EXIT_PRECONDITION"
    fi

    net="$(_kvm_network)"
    nets="$(_kvm_virsh net-list --all --name)"
    if ! _kvm_in "$net" "$nets"; then
        if [[ "$net" == default ]]; then
            printf 'ok network default does not exist: apply creates it (NAT, 192.168.122.0/24)\n'
        else
            printf 'fail no network %s (virsh net-list --all): only default is created by this command\n' "$net"
            rc="$EXIT_PRECONDITION"
        fi
    else
        out="$(_kvm_virsh net-info "$net")"
        xml="$(_kvm_virsh net-dumpxml "$net")"
        if ! grep -qE '^Active:[[:space:]]+yes' <<<"$out"; then
            printf 'fail network %s is not active (virsh net-start %s)\n' "$net" "$net"
            rc="$EXIT_PRECONDITION"
        elif ! grep -q '<dhcp' <<<"$xml"; then
            printf 'fail network %s has no DHCP of libvirt: the address of a VM is its lease (bridged and macvtap networks are not supported)\n' "$net"
            rc="$EXIT_PRECONDITION"
        elif ! grep -q '<forward' <<<"$xml"; then
            printf 'ok network %s is active; WARNING: it forwards nowhere, the VMs have no way out to download packages and models\n' "$net"
        else
            printf 'ok network %s is active\n' "$net"
        fi
    fi

    local irc=0
    out="$(image_status "${KVM_IMG[@]}")" || irc=$?
    while IFS= read -r xml; do
        case "$xml" in
        "ok "* | "fail "*) printf '%s\n' "$xml" ;;
        "todo "*) printf 'ok %s\n' "${xml#todo }" ;;
        esac
    done <<<"$out"
    ((irc == 0)) || rc="$irc"
    if image_untested "${KVM_IMG[@]:0:3}"; then
        printf 'ok this image is not the known one: the project has not tested it\n'
    fi
    return "$rc"
}

# --- marks -----------------------------------------------------------------------------------

# _kvm_marks <domain>: "key=value" lines; no output for a domain with no mark; 5 when libvirt fails
_kvm_marks() {
    local out attr re='([A-Za-z0-9_]+)=("([^"]*)"|'\''([^'\'']*)'\'')' value
    if ! out="$(_kvm_virsh metadata "$1" "$KVM_MARKS_NS" --config 2>&1)"; then
        [[ "${out,,}" == *"metadata not found"* ]] && return 0
        log_error "cannot read the marks of $1: $out"
        return "$EXIT_NETWORK"
    fi
    while [[ "$out" =~ $re ]]; do
        attr="${BASH_REMATCH[1]}"
        value="${BASH_REMATCH[3]}${BASH_REMATCH[4]}"
        out="${out#*"${BASH_REMATCH[0]}"}"
        [[ "$attr" != xmlns* ]] || continue
        value="${value//&lt;/<}"
        value="${value//&gt;/>}"
        value="${value//&quot;/\"}"
        value="${value//&apos;/\'}"
        value="${value//&amp;/&}"
        printf '%s=%s\n' "$attr" "$value"
    done
}

kvm_mark_read() { _kvm_marks "$1"; }

# the element is replaced as a whole: the other attributes are read and written again
kvm_mark_write() {
    local domain="$1" key="$2" value="$3" marks xml='<marks' k v found=0
    marks="$(_kvm_marks "$domain")" || return $?
    while IFS='=' read -r k v; do
        [[ -n "$k" ]] || continue
        if [[ "$k" == "$key" ]]; then v="$value" found=1; fi
        xml+=" $k=\"$(_kvm_xml "$v")\""
    done <<<"$marks"
    ((found)) || xml+=" $key=\"$(_kvm_xml "$value")\""
    xml+='/>'
    _kvm_virsh metadata "$domain" "$KVM_MARKS_NS" --key "$KVM_MARKS_KEY" --set "$xml" --config >/dev/null
}

_kvm_xml() {
    local s="$1"
    s="${s//&/\&amp;}"
    s="${s//</\&lt;}"
    s="${s//>/\&gt;}"
    s="${s//\"/\&quot;}"
    printf '%s' "$s"
}

# --- find, address, size ---------------------------------------------------------------------

_kvm_domains() { _kvm_virsh list --all --name | sed '/^$/d'; }

kvm_find() {
    local topology="$1" domains d marks state prefix
    shift
    domains="$(_kvm_domains)" || return "$EXIT_NETWORK"
    prefix="$(_int_full_name '')"
    while IFS= read -r d; do
        [[ -n "$d" ]] || continue
        marks="$(_kvm_marks "$d")" || return $?
        if grep -qxF -- "topology=$topology" <<<"$marks"; then
            state="$(_kvm_virsh domstate "$d" | head -1)"
            printf 'ours\t%s\t%s\t%s\n' "$(sed -n 's/^vm=//p' <<<"$marks")" "$state" "$d"
        elif [[ "$INT_VERB" == plan || "$INT_VERB" == apply ]] && printf '%s\n' "$@" | grep -qxF -- "$d"; then
            printf 'foreign\t%s\n' "$d"
        elif [[ "$d" == "$prefix"* ]] && ! grep -q '^topology=' <<<"$marks"; then
            printf 'other\t%s\n' "$d"
        fi
    done <<<"$domains"
}

# only the lease is relied on; the guest agent is a fallback when it happens to be there
kvm_address() {
    local domain="$1" source addr
    for source in lease agent; do
        addr="$(_kvm_virsh domifaddr "$domain" --source "$source" 2>/dev/null |
            awk '$3 == "ipv4" && $4 !~ /^127\./ { split($4, a, "/"); print a[1]; exit }')" || addr=""
        if [[ -n "$addr" ]]; then
            printf '%s\n' "$addr"
            return 0
        fi
    done
}

kvm_size() { jq -c '{vcpus, memory_mb, disk_gb} | with_entries(select(.value != null))' <<<"$2"; }

# _kvm_dominfo <domain>: "<vcpus> <memory MiB>"
_kvm_dominfo() {
    _kvm_virsh dominfo "$1" 2>/dev/null | awk '
        /^CPU\(s\):/ { c = $2 }
        /^Max memory:/ { m = int($3 / 1024) }
        END { print c + 0, m + 0 }'
}

# _kvm_volume_bytes <pool> <volume> <field>: Capacity or Allocation, in bytes
_kvm_volume_bytes() {
    _kvm_virsh vol-info --bytes "$2" --pool "$1" 2>/dev/null | awk -v f="$3:" '$1 == f { print $2 }'
}

_kvm_volumes() { _kvm_virsh vol-list "$1" | awk 'NR > 2 && NF { print $1 }'; }

# --- the checks that need the VMs to create ---------------------------------------------------

# _kvm_origin <vm-json> <field>: where a size comes from
_kvm_origin() {
    jq -r --arg f "$2" 'if .target_entry | has($f) then "target" elif .resources | has($f) then "configuration" else "default" end' <<<"$1"
}

kvm_precheck() {
    local plan="$1" rc=0 pool net row name full id state field value vcpus memory disk
    local need_mem=0 need_disk=0 volumes have_vcpus have_mem have_bytes creating=0
    pool="$(_kvm_pool)"
    net="$(_kvm_network)"
    volumes="$(_kvm_volumes "$pool")"
    while IFS= read -r row; do
        name="$(jq -r '.name' <<<"$row")"
        full="$(jq -r '.full_name' <<<"$row")"
        id="$(jq -r '.id // ""' <<<"$row")"
        state="$(jq -r '.state' <<<"$row")"
        if jq -e '.entry | has("gpu_memory_gb")' >/dev/null <<<"$row"; then
            printf 'fail\t%s has gpu_memory_gb: a VM with a GPU cannot be made by this command yet\n' "$name"
            rc=2
            continue
        fi
        value="$(jq -r '.entry | [ "vcpus", "memory_mb", "disk_gb" ] as $f | . as $e
            | [ $f[] | select($e[.] | (type == "number" and . >= 1 and . == floor) | not) ] | join(", ")' <<<"$row")"
        if [[ -n "$value" ]]; then
            printf 'fail\t%s: %s must be a whole number, 1 or more\n' "$name" "$value"
            rc=2
            continue
        fi
        vcpus="$(jq -r '.entry.vcpus' <<<"$row")"
        memory="$(jq -r '.entry.memory_mb' <<<"$row")"
        disk="$(jq -r '.entry.disk_gb' <<<"$row")"

        if [[ -z "$id" ]]; then
            creating=1
            need_mem=$((need_mem + memory))
            need_disk=$((need_disk + disk))
            for field in "$(_kvm_volume "$full")" "$(_kvm_seed_volume "$full")"; do
                if _kvm_in "$field" "$volumes"; then
                    printf 'fail\ta stale volume %s is in the pool %s: it is never adopted or overwritten (destroy --delete-disks, or: virsh vol-delete %s --pool %s)\n' "$field" "$pool" "$field" "$pool"
                    ((rc != 0)) || rc="$EXIT_PRECONDITION"
                fi
            done
            printf 'note\t%s (%s): %s vCPU (%s), %s MB (%s), %s GB disk (%s), network %s; sizes are estimates, not measurements\n' \
                "$name" "$full" "$vcpus" "$(_kvm_origin "$row" vcpus)" "$memory" "$(_kvm_origin "$row" memory_mb)" \
                "$disk" "$(_kvm_origin "$row" disk_gb)" "$net"
            continue
        fi

        read -r have_vcpus have_mem <<<"$(_kvm_dominfo "$id")"
        case "$state" in
        running) printf 'wait\t%s\n' "$name" ;;
        "shut off")
            printf 'start\t%s\n' "$name"
            need_mem=$((need_mem + have_mem))
            ;;
        *) printf 'block\t%s\tthe domain %s is %s: bring it back to running or shut it off (virsh)\n' "$name" "$id" "$state" ;;
        esac
        ((have_vcpus == 0 || have_vcpus == vcpus)) || _kvm_differs "$name" "vCPU count" "$have_vcpus" "$vcpus"
        ((have_mem == 0 || have_mem == memory)) || _kvm_differs "$name" "memory (MB)" "$have_mem" "$memory"
        have_bytes="$(_kvm_volume_bytes "$pool" "$(_kvm_volume "$id")" Capacity)"
        if [[ -z "$have_bytes" ]]; then
            printf 'note\t%s: its disk %s is not in the pool %s, its size is not compared\n' "$name" "$(_kvm_volume "$id")" "$pool"
        elif ((have_bytes != disk * 1073741824)); then
            _kvm_differs "$name" "disk (GB)" "$((have_bytes / 1073741824))" "$disk"
        fi
    done < <(jq -c '.[]' <<<"$plan")

    ((need_mem == 0)) || _kvm_capacity_memory "$need_mem" || rc="$(_int_worse "$rc" "$EXIT_PRECONDITION")"
    ((!creating)) || _kvm_capacity_disk "$pool" "$need_disk" || rc="$(_int_worse "$rc" "$EXIT_PRECONDITION")"
    return "$rc"
}

_kvm_differs() {
    printf 'warn\tsize_differs\t%s\t%s: the %s of the existing VM is %s, the size asked is %s: it is ignored (to change it: destroy --delete-disks, then apply)\n' \
        "$1" "$1" "$2" "$3" "$4"
}

# the memory left is the total minus the maximum of the running domains minus the reserve: the `free`
# of the host counts the cache as used
_kvm_capacity_memory() {
    local need="$1" total used=0 d c m reserve left
    total="$(_kvm_virsh nodeinfo | awk '/^Memory size:/ { print int($3 / 1024) }')"
    while IFS= read -r d; do
        [[ -n "$d" ]] || continue
        read -r c m <<<"$(_kvm_dominfo "$d")"
        used=$((used + m))
    done < <(_kvm_virsh list --name)
    reserve="$(_kvm_reserve_mb)"
    left=$((total - used - reserve))
    if ((need > left)); then
        printf 'fail\tnot enough memory: the VMs need %s MB, %s MB are left (%s MB in all, %s MB for the running domains, %s MB reserved for the hypervisor)\n' \
            "$need" "$((left > 0 ? left : 0))" "$total" "$used" "$reserve"
        return 1
    fi
    printf 'ok\tmemory: %s MB needed, %s MB left (%s MB reserved for the hypervisor)\n' "$need" "$left" "$reserve"
}

# the virtual size of each disk, so that a pool that could not hold them once full is refused
_kvm_capacity_disk() {
    local pool="$1" need="$2" free
    free="$(_kvm_virsh pool-info --bytes "$pool" | awk '$1 == "Available:" { print int($2 / 1073741824) }')"
    if ((need > free)); then
        printf 'fail\tnot enough disk in the pool %s: the VMs need %s GB, %s GB are free\n' "$pool" "$need" "$free"
        return 1
    fi
    printf 'ok\tdisk: %s GB needed, %s GB free in the pool %s\n' "$need" "$free" "$pool"
}

# --- prepare, create, start ------------------------------------------------------------------

_kvm_default_network() {
    local f
    f="$(mktemp)" || return "$EXIT_ERROR"
    cat >"$f" <<'EOF'
<network>
  <name>default</name>
  <forward mode='nat'/>
  <bridge name='virbr0' stp='on' delay='0'/>
  <ip address='192.168.122.1' netmask='255.255.255.0'>
    <dhcp><range start='192.168.122.2' end='192.168.122.254'/></dhcp>
  </ip>
</network>
EOF
    log_info "creating the network default"
    if ! { _kvm_virsh net-define "$f" && _kvm_virsh net-start default && _kvm_virsh net-autostart default; } >&2; then
        rm -f "$f"
        log_error "the network default could not be created (is 192.168.122.0/24 already used on this machine?)"
        return "$EXIT_PRECONDITION"
    fi
    rm -f "$f"
}

kvm_prepare() {
    local plan="$1" nets
    jq -e 'any(.[]; .id == null)' >/dev/null <<<"$plan" || return 0
    _kvm_image_args
    image_ensure "${KVM_IMG[@]}" >/dev/null || return $?
    if [[ "$(_kvm_network)" == default ]]; then
        nets="$(_kvm_virsh net-list --all --name)"
        _kvm_in default "$nets" || _kvm_default_network || return $?
    fi
}

_kvm_seed() { # <folder> <vm> <domain>
    local dir="$1" vm="$2" domain="$3"
    {
        printf '#cloud-config\nhostname: %s\nusers:\n' "$vm"
        printf '  - name: %s\n' "$(_kvm_target '.ssh.user')"
        printf '    sudo: ALL=(ALL) NOPASSWD:ALL\n    shell: /bin/bash\n    lock_passwd: true\n    ssh_authorized_keys:\n'
        printf '      - %s\n' "$(jq -Rs 'rtrimstr("\n")' "$INT_IDENTITY.pub")"
        printf 'ssh_pwauth: false\n'
    } >"$dir/user-data"
    printf 'instance-id: %s-%s\nlocal-hostname: %s\n' "$domain" "$(date +%s)" "$vm" >"$dir/meta-data"
    printf 'version: 2\nethernets:\n  nics:\n    match:\n      name: "e*"\n    dhcp4: true\n' >"$dir/network-config"
    (cd "$dir" && xorriso -as mkisofs -o seed.iso -V cidata -J -r user-data meta-data network-config >/dev/null 2>&1)
}

# the --osinfo of the known image when this host's database has it
_kvm_osinfo() {
    local list
    _kvm_image_args
    if [[ "${KVM_IMG[0]}" == ubuntu-24.04 ]]; then
        list="$(virt-install --osinfo list 2>/dev/null)" || list=""
        if grep -qE '(^|[ ,])ubuntu24\.04($|[ ,])' <<<"$list"; then
            printf 'ubuntu24.04'
            return 0
        fi
    fi
    printf 'detect=off,require=off'
}

# _kvm_build <dir> <vm> <domain> <vcpus> <memory> <disk>: the volumes and the domain, up to its marks.
# KVM_MADE names what exists because of this run.
_kvm_build() {
    local dir="$1" vm="$2" domain="$3" vcpus="$4" memory="$5" disk="$6"
    local pool image virtual volume seed
    pool="$(_kvm_pool)"
    volume="$(_kvm_volume "$domain")"
    seed="$(_kvm_seed_volume "$domain")"
    _kvm_image_args
    image="$(image_ensure "${KVM_IMG[@]}")" || return $?
    virtual="$(qemu-img info --output=json "$image" | jq -r '.["virtual-size"]')" || return "$EXIT_ERROR"
    if ((virtual > disk * 1073741824)); then
        log_error "disk_gb $disk of $vm is smaller than the image ($(((virtual + 1073741823) / 1073741824)) GB)"
        return "$EXIT_PRECONDITION"
    fi
    cp "$image" "$dir/disk.qcow2" || return "$EXIT_ERROR"
    qemu-img resize -q "$dir/disk.qcow2" "${disk}G" >&2 || return "$EXIT_ERROR"
    _kvm_seed "$dir" "$vm" "$domain" || return "$EXIT_ERROR"

    _kvm_virsh vol-create-as "$pool" "$volume" "${disk}G" --format qcow2 >&2 || return "$EXIT_ERROR"
    KVM_MADE+=("$volume")
    _kvm_virsh vol-upload "$volume" "$dir/disk.qcow2" --pool "$pool" >&2 || return "$EXIT_ERROR"
    rm -f "$dir/disk.qcow2"
    _kvm_virsh vol-create-as "$pool" "$seed" "$(wc -c <"$dir/seed.iso" | tr -d ' ')B" --format raw >&2 || return "$EXIT_ERROR"
    KVM_MADE+=("$seed")
    _kvm_virsh vol-upload "$seed" "$dir/seed.iso" --pool "$pool" >&2 || return "$EXIT_ERROR"

    KVM_MADE+=(domain)
    LC_ALL=C virt-install --connect "$KVM_URI" --name "$domain" --memory "$memory" --vcpus "$vcpus" \
        --cpu host-passthrough --import --disk "vol=$pool/$volume,bus=virtio" --disk "vol=$pool/$seed,device=cdrom" \
        --network "network=$(_kvm_network)" --osinfo "$(_kvm_osinfo)" --graphics none --noautoconsole >&2 || return "$EXIT_ERROR"
}

# remove what this run made for a VM whose mark is not written, and nothing made before
_kvm_undo() { # <domain>
    local domain="$1" pool made
    pool="$(_kvm_pool)"
    for made in "${KVM_MADE[@]}"; do
        if [[ "$made" == domain ]] && _kvm_in "$domain" "$(_kvm_domains)"; then
            _kvm_virsh destroy "$domain" >/dev/null 2>&1 || true
            _kvm_virsh undefine "$domain" --nvram >/dev/null 2>&1 || log_warn "the domain $domain could not be removed: remove it by hand"
        fi
    done
    for made in "${KVM_MADE[@]}"; do
        [[ "$made" == domain ]] || _kvm_virsh vol-delete "$made" --pool "$pool" >/dev/null 2>&1 ||
            log_warn "the volume $made could not be removed from the pool $pool: remove it by hand"
    done
}

kvm_create() {
    local topology="$1" vm="$2" domain="$3" entry="$4" dir rc=0 vcpus memory disk volumes field
    KVM_MADE=()
    vcpus="$(jq -r '.vcpus' <<<"$entry")"
    memory="$(jq -r '.memory_mb' <<<"$entry")"
    disk="$(jq -r '.disk_gb' <<<"$entry")"
    volumes="$(_kvm_volumes "$(_kvm_pool)")"
    for field in "$(_kvm_volume "$domain")" "$(_kvm_seed_volume "$domain")"; do
        if _kvm_in "$field" "$volumes"; then
            log_error "a stale volume $field is in the pool: it is never overwritten"
            return "$EXIT_PRECONDITION"
        fi
    done
    dir="$(mktemp -d)" || return "$EXIT_ERROR"
    _kvm_build "$dir" "$vm" "$domain" "$vcpus" "$memory" "$disk" || rc=$?
    rm -rf "$dir"
    if ((rc == 0)); then
        { kvm_mark_write "$domain" topology "$topology" && kvm_mark_write "$domain" vm "$vm"; } >&2 || rc="$EXIT_ERROR"
    fi
    if ((rc != 0)); then
        _kvm_undo "$domain" >&2
        return "$rc"
    fi
    _kvm_forget_volumes "$domain"
    if [[ "$(_kvm_autostart)" == true ]]; then
        _kvm_virsh autostart "$domain" >&2 || log_warn "autostart of $domain could not be set: virsh autostart $domain"
    fi
    printf '%s\n' "$domain"
}

kvm_start() { _kvm_virsh start "$1" >&2 || return "$EXIT_ERROR"; }

# --- destroy ---------------------------------------------------------------------------------

# the volumes destroy kept, one "pool<TAB>volume<TAB>domain" per line: once a domain is undefined its
# mark is gone and a volume carries none, so this file is what says the volume is ours
_kvm_record() { printf '%s/easy-cs-ai/kvm-%s.volumes' "${XDG_STATE_HOME:-$HOME/.local/state}" "$INT_TOPOLOGY"; }

# _kvm_forget_volumes <domain>: drop its lines from the record
_kvm_forget_volumes() {
    local f
    f="$(_kvm_record)"
    [[ -f "$f" ]] || return 0
    awk -F'\t' -v d="$1" '$3 != d' "$f" >"$f.new" && mv -f "$f.new" "$f"
}

# _kvm_own_volumes <domain>: the volumes of the pool that are its own and attached to it
_kvm_own_volumes() {
    local domain="$1" pool sources volumes v path
    pool="$(_kvm_pool)"
    sources="$(_kvm_virsh domblklist "$domain" --details | awk 'NR > 2 && NF >= 4 { print $4 }')"
    volumes="$(_kvm_volumes "$pool")"
    for v in "$(_kvm_volume "$domain")" "$(_kvm_seed_volume "$domain")"; do
        _kvm_in "$v" "$volumes" || continue
        path="$(_kvm_virsh vol-path "$v" --pool "$pool")" || continue
        if _kvm_in "$path" "$sources"; then printf '%s\n' "$v"; fi
    done
}

kvm_destroy() {
    local domain="$1" state waited=0 limit="${ECSAI_KVM_SHUTDOWN_WAIT_S:-60}" pool volumes v f
    pool="$(_kvm_pool)"
    volumes="$(_kvm_own_volumes "$domain")"
    state="$(_kvm_virsh domstate "$domain" | head -1)"
    if [[ "$state" == running ]]; then
        _kvm_virsh shutdown "$domain" >&2 || true
        while ((waited < limit)) && [[ "$(_kvm_virsh domstate "$domain" | head -1)" != "shut off" ]]; do
            sleep 2
            waited=$((waited + 2))
        done
    fi
    [[ "$(_kvm_virsh domstate "$domain" | head -1)" == "shut off" ]] || _kvm_virsh destroy "$domain" >&2 || return "$EXIT_ERROR"
    # noted before the domain goes: nothing else would say afterwards that they are ours
    if ((!KVM_DELETE_DISKS)) && [[ -n "$volumes" ]]; then
        f="$(_kvm_record)"
        _kvm_forget_volumes "$domain"
        mkdir -p "$(dirname "$f")" || return "$EXIT_ERROR"
        while IFS= read -r v; do printf '%s\t%s\t%s\n' "$pool" "$v" "$domain"; done <<<"$volumes" >>"$f" || return "$EXIT_ERROR"
    fi
    _kvm_virsh undefine "$domain" --nvram >&2 || return "$EXIT_ERROR"
    if ((KVM_DELETE_DISKS)); then
        while IFS= read -r v; do
            [[ -z "$v" ]] || _kvm_virsh vol-delete "$v" --pool "$pool" >&2 || return "$EXIT_ERROR"
        done <<<"$volumes"
        _kvm_forget_volumes "$domain"
    fi
}

# _kvm_left: "pool<TAB>volume<TAB>domain" of the record that still exist and belong to no defined domain
_kvm_left() {
    local f pool volume domain domains
    f="$(_kvm_record)"
    [[ -f "$f" ]] || return 0
    domains="$(_kvm_domains)"
    while IFS=$'\t' read -r pool volume domain; do
        [[ -n "$volume" ]] || continue
        _kvm_in "$domain" "$domains" && continue
        _kvm_in "$volume" "$(_kvm_volumes "$pool")" && printf '%s\t%s\t%s\n' "$pool" "$volume" "$domain"
    done <"$f"
    return 0
}

kvm_remains() {
    ((KVM_DELETE_DISKS)) || return 0
    _kvm_left | awk -F'\t' '{ print "volume " $2 " (pool " $1 "), kept by an earlier destroy" }'
}

kvm_destroy_remains() {
    local left pool volume domain rc=0
    left="$(_kvm_left)"
    while IFS=$'\t' read -r pool volume domain; do
        [[ -n "$volume" ]] || continue
        if _kvm_virsh vol-delete "$volume" --pool "$pool" >&2; then
            awk -F'\t' -v p="$pool" -v v="$volume" '!($1 == p && $2 == v)' "$(_kvm_record)" >"$(_kvm_record).new" &&
                mv -f "$(_kvm_record).new" "$(_kvm_record)"
        else
            rc="$EXIT_ERROR"
        fi
    done <<<"$left"
    return "$rc"
}

kvm_destroy_note() {
    if ((KVM_DELETE_DISKS)); then
        printf 'the disks and seeds in the pool %s are deleted with the VMs (models and accounts are lost)\n' "$(_kvm_pool)"
    else
        printf 'the disks and seeds stay in the pool %s (destroy --delete-disks deletes them)\n' "$(_kvm_pool)"
    fi
}
