#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

# vm_script/lib/image.sh (docs/spec-kvm.md#the-image): the four ways to name an image, the
# signature of the list of sums, the verified cache. A fake curl serves $WEB/<host>/<path> and
# records every call; a fake gpgv reads a "signature" that holds the signer and the sum of the list
# it signs, so that a tampered list is told from a good one. No network, no VM.

PIN=D2EB44626FDDC30B513D5BB71A5D6C4C7DB87C81
OTHER=4A3CE3CD565D7EB5C810E2B97FF3F408476CF100
HOST=cloud-images.ubuntu.com
DIR=releases/noble/release
IMG=ubuntu-24.04-server-cloudimg-amd64.img

setup() {
    LIB="${BATS_TEST_DIRNAME}/../../vm_script/lib/image.sh"
    export WEB="$BATS_TEST_TMPDIR/web" CURL_LOG="$BATS_TEST_TMPDIR/curl.log" GPGV_LOG="$BATS_TEST_TMPDIR/gpgv.log"
    export ECSAI_IMAGE_CACHE="$BATS_TEST_TMPDIR/cache"
    export ECSAI_IMAGE_KEYRING="$BATS_TEST_TMPDIR/keyring.gpg"
    : >"$CURL_LOG"
    : >"$GPGV_LOG"
    : >"$ECSAI_IMAGE_KEYRING"
    LISTDIR="$WEB/$HOST/$DIR"
    AWAY="$BATS_TEST_TMPDIR/away"
    mkdir -p "$LISTDIR" "$BATS_TEST_TMPDIR/bin" "$WEB/mirror.example/dated" "$AWAY"
    export PATH="$BATS_TEST_TMPDIR/bin:$PATH"

    cat >"$BATS_TEST_TMPDIR/bin/curl" <<'STUB'
#!/usr/bin/env bash
out= url=
while (($#)); do
    case "$1" in
    -o) out="$2"; shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
    esac
done
echo "$url" >>"$CURL_LOG"
src="$WEB/${url#*://}"
[[ -f "$src" ]] || exit 22
cp "$src" "$out"
STUB
    cat >"$BATS_TEST_TMPDIR/bin/gpgv" <<'STUB'
#!/usr/bin/env bash
echo "gpgv $*" >>"$GPGV_LOG"
while (($#)); do
    case "$1" in
    --homedir | --keyring | --status-fd) shift 2 ;;
    *) break ;;
    esac
done
sig="$1" sums="$2"
IFS=: read -r verdict signer sumof <"$sig"
[[ "$verdict" == good && "$sumof" == "$(sha256sum "$sums" | awk '{print $1}')" ]] || { echo "[GNUPG:] BADSIG X Y"; exit 1; }
echo "[GNUPG:] GOODSIG X Y"
echo "[GNUPG:] VALIDSIG ${signer}SUB 2026-01-01 1 0 4 0 1 8 00 $signer"
STUB
    chmod +x "$BATS_TEST_TMPDIR/bin/"{curl,gpgv}
    # shellcheck source=../../vm_script/lib/image.sh
    source "$LIB"
}

sum_of() { sha256sum "$1" | awk '{print $1}'; }

# sign <signer>: the signature of the list of sums as it is now
sign() { printf 'good:%s:%s\n' "$1" "$(sum_of "$LISTDIR/SHA256SUMS")" >"$LISTDIR/SHA256SUMS.gpg"; }

# publish <content> [<signer>]: the image and a signed list of sums for it; sets SUM
publish() {
    printf '%s' "$1" >"$LISTDIR/$IMG"
    SUM="$(sum_of "$LISTDIR/$IMG")"
    {
        printf '%s *other.img\n' "$(printf x | sha256sum | awk '{print $1}')"
        printf '%s *%s\n' "$SUM" "$IMG"
    } >"$LISTDIR/SHA256SUMS"
    sign "${2:-$PIN}"
}

downloads() { grep -c -F "$1" "$CURL_LOG" || true; }

@test "name: downloads, checks the signature and the sum, notes the sum" {
    publish build-1
    run -0 --separate-stderr image_ensure ubuntu-24.04 "" "" ""
    [ "$output" = "$ECSAI_IMAGE_CACHE/$IMG" ]
    [ "$(cat "$output")" = build-1 ]
    [ "$(awk '{print $1}' "$output.sha256")" = "$SUM" ]
    grep -q -- "--keyring $ECSAI_IMAGE_KEYRING" "$GPGV_LOG"
    [ ! -e "$output.part" ]
}

@test "name: a bad signature is exit 4 and nothing is kept" {
    publish build-1
    echo "bad:$PIN:0" >"$LISTDIR/SHA256SUMS.gpg"
    run -4 --separate-stderr image_ensure ubuntu-24.04 "" "" ""
    [[ "$stderr" == *"bad signature"* ]]
    [ ! -e "$ECSAI_IMAGE_CACHE/$IMG" ]
    [ "$(downloads "/$IMG")" = 0 ]
}

@test "name: a list tampered after signing is exit 4" {
    publish build-1
    printf '%s *%s\n' "$(printf evil | sha256sum | awk '{print $1}')" "$IMG" >>"$LISTDIR/SHA256SUMS"
    run -4 image_ensure ubuntu-24.04 "" "" ""
    [ ! -e "$ECSAI_IMAGE_CACHE/$IMG" ]
}

@test "name: a good signature by another key than the pinned one is exit 4" {
    publish build-1 "$OTHER"
    run -4 --separate-stderr image_ensure ubuntu-24.04 "" "" ""
    [[ "$stderr" == *"not signed by the pinned key"* ]]
    [ ! -e "$ECSAI_IMAGE_CACHE/$IMG" ]
}

@test "name: an image that does not match the signed sum is exit 4, nothing kept" {
    publish build-1
    printf '%s *%s\n' "$(printf other | sha256sum | awk '{print $1}')" "$IMG" >"$LISTDIR/SHA256SUMS"
    sign "$PIN"
    run -4 --separate-stderr image_ensure ubuntu-24.04 "" "" ""
    [[ "$stderr" == *"checksum mismatch"* ]]
    [ ! -e "$ECSAI_IMAGE_CACHE/$IMG" ]
    [ ! -e "$ECSAI_IMAGE_CACHE/$IMG.part" ]
    [ ! -e "$ECSAI_IMAGE_CACHE/$IMG.sha256" ]
}

@test "name: a list that cannot be downloaded is exit 5" {
    run -5 image_ensure ubuntu-24.04 "" "" ""
}

@test "name: an image that cannot be downloaded is exit 5, nothing kept" {
    publish build-1
    mv "$LISTDIR/$IMG" "$AWAY/img"
    run -5 image_ensure ubuntu-24.04 "" "" ""
    [ ! -e "$ECSAI_IMAGE_CACHE/$IMG" ]
}

@test "name: a missing keyring is exit 4" {
    publish build-1
    mv "$ECSAI_IMAGE_KEYRING" "$AWAY/keyring"
    run -4 --separate-stderr image_ensure ubuntu-24.04 "" "" ""
    [[ "$stderr" == *"keyring not found"* ]]
}

@test "name: a missing gpgv is exit 4" {
    publish build-1
    # a PATH with the fake curl and the basic tools but no gpgv (nor the real one)
    mkdir "$BATS_TEST_TMPDIR/nogpg"
    for t in bash awk sha256sum mktemp mkdir mv cp dirname basename readlink cat sed; do
        printf '#!/bin/bash\nPATH=%q exec %q "$@"\n' "$PATH" "$(command -v "$t")" >"$BATS_TEST_TMPDIR/nogpg/$t"
        chmod +x "$BATS_TEST_TMPDIR/nogpg/$t"
    done
    cp "$BATS_TEST_TMPDIR/bin/curl" "$BATS_TEST_TMPDIR/nogpg/curl"
    PATH="$BATS_TEST_TMPDIR/nogpg" run -4 --separate-stderr image_ensure ubuntu-24.04 "" "" ""
    [[ "$stderr" == *"gpgv is missing"* ]]
}

@test "name: the cache is used without network while its noted sum matches" {
    publish build-1
    run -0 image_ensure ubuntu-24.04 "" "" ""
    : >"$CURL_LOG"
    run -0 image_ensure ubuntu-24.04 "" "" ""
    [ ! -s "$CURL_LOG" ]
}

@test "name: the cache is checked against its own sum, never against the list of the day" {
    publish build-1
    run -0 image_ensure ubuntu-24.04 "" "" ""
    publish build-2 # the release moved
    : >"$CURL_LOG"
    run -0 --separate-stderr image_ensure ubuntu-24.04 "" "" ""
    [ ! -s "$CURL_LOG" ]
    [ "$(cat "$output")" = build-1 ]
}

@test "name: a tampered cache is downloaded again" {
    publish build-1
    run -0 image_ensure ubuntu-24.04 "" "" ""
    printf tampered >"$ECSAI_IMAGE_CACHE/$IMG"
    run -0 --separate-stderr image_ensure ubuntu-24.04 "" "" ""
    [ "$(cat "$output")" = build-1 ]
    [ "$(downloads "/$IMG")" = 2 ]
}

@test "name: a cached image without its noted sum is not trusted" {
    publish build-1
    run -0 image_ensure ubuntu-24.04 "" "" ""
    mv "$ECSAI_IMAGE_CACHE/$IMG.sha256" "$AWAY/note"
    : >"$CURL_LOG"
    run -0 image_ensure ubuntu-24.04 "" "" ""
    [ "$(downloads "/SHA256SUMS")" -ge 1 ]
}

@test "name and sha256: the build is pinned, equal downloads it (any case)" {
    publish build-1
    run -0 --separate-stderr image_ensure ubuntu-24.04 "" "" "${SUM^^}"
    [ "$(cat "$output")" = build-1 ]
}

@test "name and sha256: a build that moved is exit 4 showing both sums, image not downloaded" {
    publish build-1
    old="$SUM"
    publish build-2
    run -4 --separate-stderr image_ensure ubuntu-24.04 "" "" "$old"
    [[ "$stderr" == *"$old"* && "$stderr" == *"$SUM"* ]]
    [ "$(downloads "/$IMG")" = 0 ]
    [ ! -e "$ECSAI_IMAGE_CACHE/$IMG" ]
}

@test "name and sha256: a cache of another build is not used for the pin" {
    publish build-1
    run -0 image_ensure ubuntu-24.04 "" "" ""
    publish build-2
    run -0 --separate-stderr image_ensure ubuntu-24.04 "" "" "$SUM"
    [ "$(cat "$output")" = build-2 ]
}

@test "name and sha256: a cache that is the pinned build is used without network" {
    publish build-1
    pinned="$SUM"
    run -0 image_ensure ubuntu-24.04 "" "" "$pinned"
    publish build-2
    : >"$CURL_LOG"
    run -0 --separate-stderr image_ensure ubuntu-24.04 "" "" "$pinned"
    [ ! -s "$CURL_LOG" ]
    [ "$(cat "$output")" = build-1 ]
}

@test "url and sha256: only the sum is checked, no signature, no list" {
    printf dated >"$WEB/mirror.example/dated/disk.qcow2"
    sum="$(sum_of "$WEB/mirror.example/dated/disk.qcow2")"
    run -0 --separate-stderr image_ensure "" https://mirror.example/dated/disk.qcow2 "" "$sum"
    [ "$output" = "$ECSAI_IMAGE_CACHE/disk.qcow2" ]
    [ "$(cat "$output")" = dated ]
    [ ! -s "$GPGV_LOG" ]
    [ "$(downloads SHA256SUMS)" = 0 ]
    : >"$CURL_LOG"
    run -0 image_ensure "" https://mirror.example/dated/disk.qcow2 "" "$sum"
    [ ! -s "$CURL_LOG" ]
}

@test "url and sha256: a sum that does not match is exit 4, nothing kept" {
    printf dated >"$WEB/mirror.example/dated/disk.qcow2"
    run -4 image_ensure "" https://mirror.example/dated/disk.qcow2 "" "$(printf nope | sha256sum | awk '{print $1}')"
    [ ! -e "$ECSAI_IMAGE_CACHE/disk.qcow2" ]
    [ ! -e "$ECSAI_IMAGE_CACHE/disk.qcow2.part" ]
}

@test "url: an address that is not the one of a file is exit 2" {
    s="$(printf x | sha256sum | awk '{print $1}')"
    run -2 image_ensure "" https://mirror.example/dated/ "" "$s"
    run -2 image_ensure "" ftp://mirror.example/disk.img "" "$s"
    [ ! -s "$CURL_LOG" ]
}

@test "path and sha256: nothing is downloaded, nothing cached" {
    printf local >"$BATS_TEST_TMPDIR/mine.img"
    run -0 --separate-stderr image_ensure "" "" "$BATS_TEST_TMPDIR/mine.img" "$(sum_of "$BATS_TEST_TMPDIR/mine.img")"
    [ "$output" = "$BATS_TEST_TMPDIR/mine.img" ]
    [ ! -s "$CURL_LOG" ]
    [ ! -e "$ECSAI_IMAGE_CACHE" ]
}

@test "path and sha256: a different sum or a missing file is exit 4" {
    printf local >"$BATS_TEST_TMPDIR/mine.img"
    wrong="$(printf nope | sha256sum | awk '{print $1}')"
    run -4 image_ensure "" "" "$BATS_TEST_TMPDIR/mine.img" "$wrong"
    run -4 image_ensure "" "" "$BATS_TEST_TMPDIR/none.img" "$wrong"
}

@test "the fields that do not describe one image are exit 2" {
    s="$(printf x | sha256sum | awk '{print $1}')"
    run -2 image_ensure "" "" "" ""
    run -2 image_ensure ubuntu-24.04 https://mirror.example/dated/disk.qcow2 "" ""
    run -2 image_ensure ubuntu-24.04 "" /tmp/x.img ""
    run -2 --separate-stderr image_ensure debian-12 "" "" ""
    [[ "$stderr" == *"unknown image name"* ]]
    run -2 --separate-stderr image_ensure "" https://mirror.example/dated/disk.qcow2 "" ""
    [[ "$stderr" == *"sha256 is required"* ]]
    run -2 image_ensure "" "" /tmp/x.img ""
    run -2 --separate-stderr image_ensure "" "" /tmp/x.img "${s:0:63}"
    [[ "$stderr" == *"64 hexadecimal"* ]]
    run -2 image_ensure "" "" /tmp/x.img "${s:0:63}g"
    [ ! -s "$CURL_LOG" ]
}

@test "status: no network, nothing written; todo, then ok once cached" {
    publish build-1
    run -0 image_status ubuntu-24.04 "" "" ""
    [[ "$output" == todo* ]]
    [ ! -s "$CURL_LOG" ]
    [ ! -e "$ECSAI_IMAGE_CACHE" ]
    run -0 image_ensure ubuntu-24.04 "" "" ""
    : >"$CURL_LOG"
    run -0 image_status ubuntu-24.04 "" "" ""
    [[ "$output" == ok* ]]
    [ ! -s "$CURL_LOG" ]
}

@test "status: a path with the wrong sum fails, an invalid target is exit 2" {
    printf local >"$BATS_TEST_TMPDIR/mine.img"
    run -0 image_status "" "" "$BATS_TEST_TMPDIR/mine.img" "$(sum_of "$BATS_TEST_TMPDIR/mine.img")"
    [[ "$output" == ok* ]]
    run -4 image_status "" "" "$BATS_TEST_TMPDIR/mine.img" "$(printf nope | sha256sum | awk '{print $1}')"
    [[ "$output" == fail* ]]
    run -2 image_status "" "" "" ""
    [[ "$output" == fail* ]]
}

@test "untested: only an image that is not the known one" {
    run -1 image_untested ubuntu-24.04 "" ""
    run -0 image_untested "" https://mirror.example/dated/disk.qcow2 ""
    run -0 image_untested "" "" /tmp/x.img
}

@test "the keyring shipped in package/ holds the pinned key only" {
    command -v gpg >/dev/null || skip "gpg is not installed"
    kr="${BATS_TEST_DIRNAME}/../../package/ubuntu-cloudimage-keyring.gpg"
    run -0 gpg --show-keys --with-colons "$kr"
    fprs="$(awk -F: '$1 == "fpr" {print $10}' <<<"$output")"
    [ "$fprs" = "$PIN" ]
}
