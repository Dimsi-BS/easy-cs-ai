#!/usr/bin/env bash
@@HEADER@@
set -euo pipefail

PACKAGE_URL=@@URL@@
PACKAGE_VERSION=@@VERSION@@
PACKAGE_SHA256=@@SHA256@@
PACKAGE_FORMAT=@@FORMAT@@
PHASE=@@PHASE@@

log() { printf '[%s] %s\n' "$1" "$2" >&2; }
die() {
    local code="$1"
    shift
    log ERROR "$*"
    log ERROR "${0##*/} failed (exit $code)."
    {
        echo "What to do:"
        echo "  - What failed is in the messages above. Every action that changed the VM is also in the journal: journalctl -t easy-cs-ai"
        echo "  - Fix the cause, then run the same script again as root:"
        echo "      sudo ./${0##*/}$([[ $PHASE != link ]] || echo ' <link-file>...')"
        echo "    The scripts are idempotent: what is done is kept and only what is missing is done. Nothing has to be removed first."
    } >&2
    exit "$code"
}

[[ "${EUID:-$(id -u)}" -eq 0 ]] || die 4 "this script must run as root"
command -v curl >/dev/null 2>&1 || die 4 "curl is required"

# The version of the installed CLI: the first word of `easy-cs-ai --version` (a release also prints
# the commit, `0.1.0-rc3 (abc1234)`). Empty when it cannot be read.
installed_version() {
    local out
    out="$(easy-cs-ai --version 2>/dev/null || true)"
    printf '%s\n' "${out%%[[:space:]]*}"
}

valid_version() { [[ "$1" =~ ^[0-9]+(\.[0-9]+)*(-[0-9A-Za-z]+([.-][0-9A-Za-z]+)*)?$ ]]; }

# ident_cmp <a> <b>: -1, 0 or 1 for two identifiers of a pre-release: numbers by value and before words,
# a word by its letters, then its number (rc3 < rc10).
ident_cmp() {
    local a="$1" b="$2" pa="" pb="" na="" nb=""
    if [[ "$a" =~ ^[0-9]+$ && "$b" =~ ^[0-9]+$ ]]; then
        na="$a" nb="$b"
    elif [[ "$a" =~ ^[0-9]+$ ]]; then
        echo -1
        return
    elif [[ "$b" =~ ^[0-9]+$ ]]; then
        echo 1
        return
    else
        pa="$a" pb="$b"
        if [[ "$a" =~ ^([A-Za-z]*)([0-9]*)$ ]]; then pa="${BASH_REMATCH[1]}" na="${BASH_REMATCH[2]}"; fi
        if [[ "$b" =~ ^([A-Za-z]*)([0-9]*)$ ]]; then pb="${BASH_REMATCH[1]}" nb="${BASH_REMATCH[2]}"; fi
    fi
    if [[ "$pa" < "$pb" ]]; then echo -1; return; fi
    if [[ "$pa" > "$pb" ]]; then echo 1; return; fi
    if [[ -n "$na" ]]; then na=$((10#$na)); else na=-1; fi
    if [[ -n "$nb" ]]; then nb=$((10#$nb)); else nb=-1; fi
    if ((na < nb)); then echo -1; elif ((na > nb)); then echo 1; else echo 0; fi
}

# version_cmp <a> <b>: -1, 0 or 1, a pre-release ordered before its release (0.1.0-rc3 < 0.1.0-rc4 < 0.1.0),
# the order `dpkg --compare-versions` gives with a tilde.
version_cmp() {
    local a="$1" b="$2" ca cb pa="" pb="" i x y r
    local -a xa xb ia ib
    ca="${a%%-*}" cb="${b%%-*}"
    if [[ "$a" == *-* ]]; then pa="${a#*-}"; fi
    if [[ "$b" == *-* ]]; then pb="${b#*-}"; fi
    IFS=. read -ra xa <<<"$ca"
    IFS=. read -ra xb <<<"$cb"
    for ((i = 0; i < ${#xa[@]} || i < ${#xb[@]}; i++)); do
        x=$((10#${xa[i]:-0})) y=$((10#${xb[i]:-0}))
        if ((x < y)); then echo -1; return; fi
        if ((x > y)); then echo 1; return; fi
    done
    if [[ -z "$pa" && -z "$pb" ]]; then echo 0; return; fi
    if [[ -z "$pa" ]]; then echo 1; return; fi
    if [[ -z "$pb" ]]; then echo -1; return; fi
    IFS=.- read -ra ia <<<"$pa"
    IFS=.- read -ra ib <<<"$pb"
    for ((i = 0; i < ${#ia[@]} && i < ${#ib[@]}; i++)); do
        r="$(ident_cmp "${ia[i]}" "${ib[i]}")"
        if [[ "$r" != 0 ]]; then echo "$r"; return; fi
    done
    if ((${#ia[@]} < ${#ib[@]})); then echo -1; elif ((${#ia[@]} > ${#ib[@]})); then echo 1; else echo 0; fi
}
# A cloud image has no apt lists: without this, "apt-get install" cannot find jq (nor the dependencies of the .deb).
# The error of apt stays on stderr, above this message.
# A fresh image holds the dpkg lock while unattended-upgrades runs at its first boot: apt waits for it (15 minutes at most).
apt_refresh() { apt-get update -qq -o DPkg::Lock::Timeout=900 >&2 || die 5 "apt-get update failed (no network?): the dependencies of easy-cs-ai cannot be installed"; }
install_package() {
    local tmp file actual
    tmp="$(mktemp -d)"
    file="$tmp/package.$PACKAGE_FORMAT"
    log INFO "downloading $PACKAGE_URL"
    curl -fsSL --retry 3 --retry-delay 5 -o "$file" "$PACKAGE_URL" || die 5 "download failed: $PACKAGE_URL"
    actual="$(sha256sum "$file" | cut -d' ' -f1)"
    [[ "$actual" == "$PACKAGE_SHA256" ]] || die 5 "checksum mismatch, nothing installed"
    case "$PACKAGE_FORMAT" in
    deb)
        apt_refresh
        DEBIAN_FRONTEND=noninteractive apt-get install -y -o DPkg::Lock::Timeout=900 "$file" >&2
        ;;
    rpm)
        if command -v dnf >/dev/null 2>&1; then dnf install -y "$file" >&2; else rpm -U --replacepkgs "$file" >&2; fi
        ;;
    tar.gz)
        if ! command -v jq >/dev/null 2>&1; then
            if command -v apt-get >/dev/null 2>&1; then apt_refresh; apt-get install -y -o DPkg::Lock::Timeout=900 jq >&2; else dnf install -y jq >&2; fi
        fi
        mkdir -p /opt/easy-cs-ai
        tar -xzf "$file" -C /opt/easy-cs-ai --strip-components=1
        ln -sf /opt/easy-cs-ai/bin/easy-cs-ai /usr/local/bin/easy-cs-ai
        ;;
    esac
    rm -rf "$tmp"
}

# The installed package against the pinned one (docs/spec-update.md#the-trap-to-close-an-old-script-must-not-downgrade):
# none: install; equal: nothing to do; older: install the pinned one (the upgrade); newer or unreadable: stop,
# nothing downloaded, nothing installed, nothing run.
if command -v easy-cs-ai >/dev/null 2>&1; then
    installed="$(installed_version)"
    valid_version "$installed" ||
        die 1 "the version of the installed easy-cs-ai cannot be read (easy-cs-ai --version gave '$installed'): nothing was downloaded, installed or run"
    valid_version "$PACKAGE_VERSION" || die 1 "the version pinned by this script is not readable: $PACKAGE_VERSION"
    case "$(version_cmp "$installed" "$PACKAGE_VERSION")" in
    0) log INFO "easy-cs-ai $PACKAGE_VERSION is already installed" ;;
    -1)
        log INFO "easy-cs-ai $installed is installed, installing $PACKAGE_VERSION"
        install_package
        ;;
    *)
        die 1 "easy-cs-ai $installed is installed, newer than the $PACKAGE_VERSION this script pins: it would downgrade the package, so nothing was downloaded, installed or run. Generate the scripts again for the installed version (easy-cs-ai script <file> --package-version $installed), or install $PACKAGE_VERSION by hand if the downgrade is wanted"
        ;;
    esac
else
    install_package
fi
bundle="$(mktemp)"
trap 'rm -f "$bundle"' EXIT
chmod 600 "$bundle"
cat >"$bundle" <<'@@DELIMITER@@'
@@BUNDLE@@
@@DELIMITER@@

rc=0
easy-cs-ai run-phase @@PHASE@@ "$bundle"@@ARGS@@ || rc=$?
exit "$rc"
