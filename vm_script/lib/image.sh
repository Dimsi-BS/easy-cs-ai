# shellcheck shell=bash
# The base image of a VM: the four ways to name it, the download, the verification and the cache
# (docs/spec-kvm.md#the-image). Sourced by `kvm` (vm_script/lib/integration-kvm.sh) and meant for
# tests/integration/vm.sh too. It reads no target file and calls no hypervisor: it gets the fields
# of `image` as arguments. Needs curl, sha256sum, awk and, for a known image, gpgv.
#
#   image_ensure <name> <url> <path> <sha256>   Print the path of the verified file on stdout.
#                                               Empty strings for the fields not given.
#   image_status <name> <url> <path> <sha256>   Print "ok <text>", "fail <text>" or "todo <text>"
#                                               (cached / to download), with no network, nothing written.
#   image_untested <name> <url> <path>          Succeeds when the image is not the known one, so that
#                                               the plan says it is not tested by the project.
#
# Exit codes: 0 ok; 2 the fields do not describe one image (the target is wrong); 4 verification
# failed (bad signature, sum that does not match, pinned build that moved, tool or keyring missing);
# 5 the download failed. Messages go to stderr, one line each, prefixed "image:".
#
# Environment (the tests set them; there is no reason to otherwise):
#   ECSAI_IMAGE_CACHE    cache directory, default ~/.cache/easy-cs-ai/images
#   ECSAI_IMAGE_KEYRING  keyring for gpgv, default the one shipped with the package
#
# This layer does NOT refuse a VM with resources.gpu_memory_gb (exit 2): it only sees the image,
# `kvm` checks the sizes of the VM and does that refusal.

# The key of the list of sums of the known image: UEC Image Automatic Signing Key. The fingerprint
# is the pin: the signature must be made by this key, whatever else the keyring holds.
readonly IMAGE_KEY_FINGERPRINT=D2EB44626FDDC30B513D5BB71A5D6C4C7DB87C81

_image_here="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"

_image_err() { printf 'image: %s\n' "$*" >&2; }

# _image_known <name>: set _IMG_BASE and _IMG_FILE, fail for an unknown name
_image_known() {
    case "$1" in
    ubuntu-24.04)
        _IMG_BASE=https://cloud-images.ubuntu.com/releases/noble/release
        _IMG_FILE=ubuntu-24.04-server-cloudimg-amd64.img
        ;;
    *) return 1 ;;
    esac
}

_image_cache_dir() { printf '%s' "${ECSAI_IMAGE_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/easy-cs-ai/images}"; }

_image_keyring() {
    local c
    if [[ -n "${ECSAI_IMAGE_KEYRING:-}" ]]; then
        printf '%s' "$ECSAI_IMAGE_KEYRING"
        return
    fi
    # in the package (…/easy-cs-ai/ubuntu-cloudimage-keyring.gpg) then in the source tree
    for c in "$_image_here/../../ubuntu-cloudimage-keyring.gpg" "$_image_here/../../package/ubuntu-cloudimage-keyring.gpg"; do
        if [[ -r "$c" ]]; then
            printf '%s' "$c"
            return
        fi
    done
    printf '%s' "$_image_here/../../package/ubuntu-cloudimage-keyring.gpg"
}

_image_sum() { sha256sum "$1" | awk '{print tolower($1)}'; }

# _image_valid_sum <text>: 64 hexadecimal digits
_image_valid_sum() { [[ "$1" =~ ^[0-9a-fA-F]{64}$ ]]; }

# _image_validate <name> <url> <path> <sha256>: exit 2 unless one of the four forms
_image_validate() {
    local name="$1" url="$2" path="$3" sum="$4" n=0
    [[ -n "$name" ]] && n=$((n + 1))
    [[ -n "$url" ]] && n=$((n + 1))
    [[ -n "$path" ]] && n=$((n + 1))
    if ((n != 1)); then
        _image_err "give exactly one of name, url or path (got $n)"
        return 2
    fi
    if [[ -n "$sum" ]] && ! _image_valid_sum "$sum"; then
        _image_err "sha256 is 64 hexadecimal digits (a SHA-256), got: $sum"
        return 2
    fi
    if [[ -n "$name" ]]; then
        if ! _image_known "$name"; then
            _image_err "unknown image name \"$name\" (known: ubuntu-24.04); another image is given by url or path with its sha256"
            return 2
        fi
    elif [[ -z "$sum" ]]; then
        _image_err "sha256 is required with ${url:+url}${path:+path}: the administrator is the source of trust"
        return 2
    fi
    if [[ -n "$url" && ! "$url" =~ ^https?://[^/]+/.*[^/?#]$ ]]; then
        _image_err "url must be an http(s) address of a file: $url"
        return 2
    fi
    return 0
}

# _image_cached <file> [<pin>]: the file is there, has its noted sum, still matches it, and equals
# the pin when one is given. Never looks at the list of the day.
_image_cached() {
    local file="$1" pin="${2:-}" noted
    [[ -f "$file" && -f "$file.sha256" ]] || return 1
    noted="$(awk 'NR == 1 {print tolower($1)}' "$file.sha256")"
    _image_valid_sum "$noted" || return 1
    [[ -z "$pin" || "$noted" == "${pin,,}" ]] || return 1
    [[ "$(_image_sum "$file")" == "$noted" ]]
}

_image_download() { # <url> <destination>
    curl -fsSL --retry 3 -o "$2" "$1"
}

# _image_fetch_to_cache <url> <file> <expected sum>: download, verify, note. Exit 5 or 4.
_image_fetch_to_cache() {
    local url="$1" file="$2" want="${3,,}" got
    mkdir -p "$(dirname "$file")" || return 5
    rm -f "$file.part"
    if ! _image_download "$url" "$file.part"; then
        rm -f "$file.part"
        _image_err "download failed: $url"
        return 5
    fi
    got="$(_image_sum "$file.part")"
    if [[ "$got" != "$want" ]]; then
        rm -f "$file.part"
        _image_err "checksum mismatch for $url: expected $want, got $got; nothing kept"
        return 4
    fi
    # no note until the file is verified and in place; the note is written last, atomically
    rm -f "$file.sha256"
    mv -f "$file.part" "$file" || return 5
    printf '%s  %s\n' "$want" "$(basename "$file")" >"$file.sha256.part" && mv -f "$file.sha256.part" "$file.sha256"
}

# _image_verify_signature <sums> <signature>: gpgv against the shipped keyring only, then the
# signer must be the pinned key.
_image_verify_signature() {
    local sums="$1" sig="$2" kr out home signer
    command -v gpgv >/dev/null 2>&1 || {
        _image_err "gpgv is missing (sudo apt install gpgv)"
        return 4
    }
    kr="$(_image_keyring)"
    [[ -r "$kr" ]] || {
        _image_err "keyring not found: $kr"
        return 4
    }
    home="$(mktemp -d)" || return 4
    # a private home: neither the keyring nor the trust of the user is looked at
    out="$(gpgv --homedir "$home" --keyring "$kr" --status-fd 1 "$sig" "$sums" 2>/dev/null)"
    local rc=$?
    rm -rf "$home"
    if ((rc != 0)); then
        _image_err "bad signature of the list of sums"
        return 4
    fi
    signer="$(awk '$1 == "[GNUPG:]" && $2 == "VALIDSIG" {print toupper($NF)}' <<<"$out")"
    if [[ "$signer" != "$IMAGE_KEY_FINGERPRINT" ]]; then
        _image_err "the list of sums is not signed by the pinned key (${signer:-no valid signature})"
        return 4
    fi
}

# _image_known_ensure <name> <pin>: the known image, with signature
_image_known_ensure() {
    local name="$1" pin="${2,,}" file tmp sums published rc
    _image_known "$name"
    file="$(_image_cache_dir)/$_IMG_FILE"
    if _image_cached "$file" "$pin"; then
        printf '%s\n' "$file"
        return 0
    fi
    tmp="$(mktemp -d)" || return 5
    published=
    rc=0
    {
        _image_download "$_IMG_BASE/SHA256SUMS" "$tmp/SHA256SUMS" &&
            _image_download "$_IMG_BASE/SHA256SUMS.gpg" "$tmp/SHA256SUMS.gpg"
    } || {
        _image_err "download failed: the list of sums or its signature at $_IMG_BASE"
        rc=5
    }
    if ((rc == 0)); then
        _image_verify_signature "$tmp/SHA256SUMS" "$tmp/SHA256SUMS.gpg" || rc=$?
    fi
    if ((rc == 0)); then
        sums="$tmp/SHA256SUMS"
        published="$(awk -v f="$_IMG_FILE" '$2 == "*" f || $2 == f {print tolower($1); exit}' "$sums")"
        if ! _image_valid_sum "$published"; then
            _image_err "no sum published for $_IMG_FILE"
            rc=4
        elif [[ -n "$pin" && "$published" != "$pin" ]]; then
            _image_err "the published build moved: sha256 in the target is $pin, the signed list gives $published; update sha256 or drop it"
            rc=4
        fi
    fi
    ((rc == 0)) && { _image_fetch_to_cache "$_IMG_BASE/$_IMG_FILE" "$file" "$published" || rc=$?; }
    rm -rf "$tmp"
    ((rc == 0)) || return "$rc"
    printf '%s\n' "$file"
}

_image_url_ensure() {
    local url="$1" pin="${2,,}" base file
    base="${url%%[?#]*}"
    base="${base##*/}"
    file="$(_image_cache_dir)/$base"
    if ! _image_cached "$file" "$pin"; then
        _image_fetch_to_cache "$url" "$file" "$pin" || return $?
    fi
    printf '%s\n' "$file"
}

_image_path_ensure() {
    local path="$1" pin="${2,,}" got
    if [[ ! -f "$path" ]]; then
        _image_err "no such file: $path"
        return 4
    fi
    got="$(_image_sum "$path")"
    if [[ "$got" != "$pin" ]]; then
        _image_err "checksum mismatch for $path: expected $pin, got $got"
        return 4
    fi
    printf '%s\n' "$path"
}

image_ensure() {
    local name="${1:-}" url="${2:-}" path="${3:-}" sum="${4:-}"
    _image_validate "$name" "$url" "$path" "$sum" || return 2
    if [[ -n "$name" ]]; then
        _image_known_ensure "$name" "$sum"
    elif [[ -n "$url" ]]; then
        _image_url_ensure "$url" "$sum"
    else
        _image_path_ensure "$path" "$sum"
    fi
}

image_status() {
    local name="${1:-}" url="${2:-}" path="${3:-}" sum="${4:-}" file base got
    _image_validate "$name" "$url" "$path" "$sum" 2>&1 | sed 's/^image: /fail /'
    if ((PIPESTATUS[0] != 0)); then return 2; fi
    if [[ -n "$path" ]]; then
        if [[ ! -f "$path" ]]; then
            printf 'fail image file not found: %s\n' "$path"
            return 4
        fi
        got="$(_image_sum "$path")"
        if [[ "$got" == "${sum,,}" ]]; then
            printf 'ok image %s, checksum matches\n' "$path"
        else
            printf 'fail image %s: checksum is %s, the target gives %s\n' "$path" "$got" "${sum,,}"
            return 4
        fi
        return 0
    fi
    if [[ -n "$name" ]]; then
        _image_known "$name"
        file="$(_image_cache_dir)/$_IMG_FILE"
    else
        base="${url%%[?#]*}"
        file="$(_image_cache_dir)/${base##*/}"
    fi
    if _image_cached "$file" "$sum"; then
        printf 'ok image %s, cached and verified\n' "$file"
    else
        printf 'todo image to download%s\n' "${name:+ (signature of the list of sums checked then)}"
    fi
}

image_untested() { [[ -z "${1:-}" ]]; }
