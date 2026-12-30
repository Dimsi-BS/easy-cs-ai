#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

# package/get-nfpm.sh and package/install-from-source.sh, with stand-ins for curl, uname, sudo,
# apt-get and nfpm in the PATH: nothing is downloaded and nothing is installed.

setup() {
    ROOT="${BATS_TEST_DIRNAME}/../.."
    FAKE="$BATS_TEST_TMPDIR/fakebin"
    WWW="$BATS_TEST_TMPDIR/www"
    LOG="$BATS_TEST_TMPDIR/calls.log"
    DIST="$BATS_TEST_TMPDIR/dist"
    mkdir -p "$FAKE" "$WWW"
    : >"$LOG"
    export LOG WWW
    export ECSAI_PKG_CACHE="$BATS_TEST_TMPDIR/cache"
    unset ECSAI_NFPM ECSAI_NFPM_VERSION
    VERSION="$(sed -n 's/^readonly CLI_VERSION=//p' "$ROOT/package/bin/easy-cs-ai")"

    # curl: serves $WWW/<basename of the url>, logs the url
    cat >"$FAKE/curl" <<'F'
#!/usr/bin/env bash
out="" url=""
while [[ $# -gt 0 ]]; do
    case "$1" in -o) out="$2"; shift 2 ;; -*) shift ;; *) url="$1"; shift ;; esac
done
printf 'curl %s\n' "$url" >>"$LOG"
cp "$WWW/$(basename "$url")" "$out"
F
    # uname: FAKE_UNAME_S / FAKE_UNAME_M, else Linux x86_64
    cat >"$FAKE/uname" <<'F'
#!/usr/bin/env bash
case "$1" in -s) echo "${FAKE_UNAME_S:-Linux}" ;; -m) echo "${FAKE_UNAME_M:-x86_64}" ;; *) echo Linux ;; esac
F
    cat >"$FAKE/sudo" <<'F'
#!/usr/bin/env bash
printf 'sudo %s\n' "$*" >>"$LOG"
exec "$@"
F
    cat >"$FAKE/apt-get" <<'F'
#!/usr/bin/env bash
printf 'apt-get %s\n' "$*" >>"$LOG"
F
    cat >"$FAKE/easy-cs-ai" <<'F'
#!/usr/bin/env bash
echo "easy-cs-ai fake"
F
    # nfpm: writes the package it was asked for
    cat >"$FAKE/nfpm" <<'F'
#!/usr/bin/env bash
printf 'nfpm %s\n' "$*" >>"$LOG"
packager="" target=""
while [[ $# -gt 0 ]]; do
    case "$1" in package) shift ;; --config) shift 2 ;; --packager) packager="$2"; shift 2 ;; --target) target="$2"; shift 2 ;; *) exit 64 ;; esac
done
printf 'fake %s\n' "$packager" >"${target}easy-cs-ai-fake.$packager"
F
    chmod +x "$FAKE"/*
    PATH="$FAKE:/usr/bin:/bin"
}

# A release of nfpm in $WWW: the archive (holding a script), checksums.txt
serve_release() {
    local arch="${1:-x86_64}" archive
    archive="nfpm_2.47.0_Linux_${arch}.tar.gz"
    mkdir -p "$BATS_TEST_TMPDIR/rel"
    printf '#!/usr/bin/env bash\necho downloaded nfpm\n' >"$BATS_TEST_TMPDIR/rel/nfpm"
    chmod +x "$BATS_TEST_TMPDIR/rel/nfpm"
    tar czf "$WWW/$archive" -C "$BATS_TEST_TMPDIR/rel" nfpm
    (cd "$WWW" && sha256sum "$archive" >checksums.txt)
}

get_nfpm() { bash "$ROOT/package/get-nfpm.sh" "$@"; }
install_from_source() { bash "$ROOT/package/install-from-source.sh" --output "$DIST" "$@"; }

# --- get-nfpm.sh ---------------------------------------------------------------------------

@test "get-nfpm prints ECSAI_NFPM without looking further" {
    ECSAI_NFPM=/some/nfpm run --separate-stderr get_nfpm
    [ "$status" -eq 0 ]
    [ "$output" = /some/nfpm ]
}

@test "get-nfpm takes the nfpm of the PATH before downloading" {
    run --separate-stderr get_nfpm
    [ "$status" -eq 0 ]
    [ "$output" = "$FAKE/nfpm" ]
    [ ! -s "$LOG" ]
}

@test "get-nfpm downloads the release binary, checks it, caches it, and does not download twice" {
    rm "$FAKE/nfpm"
    serve_release
    run --separate-stderr get_nfpm
    [ "$status" -eq 0 ]
    [ "$output" = "$ECSAI_PKG_CACHE/nfpm-2.47.0/nfpm" ]
    [ "$("$output")" = "downloaded nfpm" ]
    grep -q 'curl https://github.com/goreleaser/nfpm/releases/download/v2.47.0/nfpm_2.47.0_Linux_x86_64.tar.gz' "$LOG"
    grep -q 'curl https://github.com/goreleaser/nfpm/releases/download/v2.47.0/checksums.txt' "$LOG"
    : >"$LOG"
    run --separate-stderr get_nfpm
    [ "$status" -eq 0 ]
    [ "$output" = "$ECSAI_PKG_CACHE/nfpm-2.47.0/nfpm" ]
    [ ! -s "$LOG" ]
}

@test "get-nfpm takes the arm64 archive on aarch64" {
    rm "$FAKE/nfpm"
    serve_release arm64
    FAKE_UNAME_M=aarch64 run --separate-stderr get_nfpm
    [ "$status" -eq 0 ]
    grep -q 'Linux_arm64.tar.gz' "$LOG"
}

@test "get-nfpm refuses a checksum that does not match and leaves nothing in the cache" {
    rm "$FAKE/nfpm"
    serve_release
    # another first character whatever it was: a checksum starting with 0 must change too
    sed -i 's/^0/1/;t;s/^./0/' "$WWW/checksums.txt"
    run --separate-stderr get_nfpm
    [ "$status" -ne 0 ]
    [[ "$stderr" == *"does not match"* ]]
    [ ! -e "$ECSAI_PKG_CACHE/nfpm-2.47.0" ]
    [ -z "$(ls -A "$ECSAI_PKG_CACHE")" ]
}

@test "get-nfpm refuses an architecture without a binary, and a system other than Linux" {
    rm "$FAKE/nfpm"
    FAKE_UNAME_M=ppc64le run --separate-stderr get_nfpm
    [ "$status" -eq 2 ]
    [[ "$stderr" == *ppc64le* ]]
    FAKE_UNAME_S=Darwin run --separate-stderr get_nfpm
    [ "$status" -eq 2 ]
    [[ "$stderr" == *Linux* ]]
}

@test "get-nfpm --dry-run downloads nothing" {
    rm "$FAKE/nfpm"
    run --separate-stderr get_nfpm --dry-run
    [ "$status" -eq 0 ]
    [ "$output" = "$ECSAI_PKG_CACHE/nfpm-2.47.0/nfpm" ]
    [[ "$stderr" == *"would download"* ]]
    [ ! -s "$LOG" ]
    [ ! -e "$ECSAI_PKG_CACHE" ]
}

# --- install-from-source.sh ----------------------------------------------------------------

@test "install-from-source builds the deb then installs it with apt-get --reinstall" {
    run --separate-stderr install_from_source --nfpm "$FAKE/nfpm"
    [ "$status" -eq 0 ]
    [ -x "$DIST/stage/bin/easy-cs-ai" ]
    [ -f "$DIST/easy-cs-ai_${VERSION}_all.deb" ]
    grep -q "apt-get install -y --reinstall --allow-downgrades $DIST/easy-cs-ai_${VERSION}_all.deb" "$LOG"
    # nfpm ran before apt-get
    [ "$(grep -n '^nfpm' "$LOG" | tail -1 | cut -d: -f1)" -lt "$(grep -n 'apt-get' "$LOG" | head -1 | cut -d: -f1)" ]
    [[ "$output" == *"package:  $DIST/easy-cs-ai_${VERSION}_all.deb"* ]]
    [[ "$output" == *"sha256:   "* ]]
    [[ "$output" == *"installed: easy-cs-ai fake"* ]]
}

@test "install-from-source uses sudo for the install only, when not root" {
    [ "$(id -u)" -ne 0 ] || skip "root"
    install_from_source --nfpm "$FAKE/nfpm" >/dev/null 2>&1
    [ "$(grep -c '^sudo' "$LOG")" -eq 1 ]
    grep -q '^sudo apt-get install' "$LOG"
}

@test "install-from-source --no-install never calls apt-get nor sudo, and prints the command" {
    run --separate-stderr install_from_source --no-install --nfpm "$FAKE/nfpm"
    [ "$status" -eq 0 ]
    [ -f "$DIST/easy-cs-ai_${VERSION}_all.deb" ]
    ! grep -q 'apt-get\|sudo' "$LOG"
    [[ "$output" == *"install it with: sudo apt-get install -y --reinstall --allow-downgrades $DIST/easy-cs-ai_${VERSION}_all.deb"* ]]
}

@test "install-from-source --dry-run prints the steps and runs none" {
    rm "$FAKE/nfpm"
    run --separate-stderr install_from_source --dry-run
    [ "$status" -eq 0 ]
    [ ! -s "$LOG" ]
    [ ! -e "$DIST" ]
    [ ! -e "$ECSAI_PKG_CACHE" ]
    [[ "$stderr" == *"package/build.sh --output $DIST"* ]]
    [[ "$stderr" == *"package/build-native.sh --nfpm $ECSAI_PKG_CACHE/nfpm-2.47.0/nfpm --output $DIST"* ]]
    [[ "$stderr" == *"apt-get install -y --reinstall --allow-downgrades $DIST/easy-cs-ai_${VERSION}_all.deb"* ]]
}

@test "install-from-source downloads nfpm through get-nfpm.sh when it is not given" {
    rm "$FAKE/nfpm"
    serve_release
    # the downloaded nfpm is the stand-in that writes packages
    cat >"$BATS_TEST_TMPDIR/rel/nfpm" <<'F'
#!/usr/bin/env bash
target=""
while [[ $# -gt 0 ]]; do case "$1" in --target) target="$2"; shift 2 ;; --packager) p="$2"; shift 2 ;; *) shift ;; esac; done
printf 'fake\n' >"${target}easy-cs-ai-fake.$p"
F
    tar czf "$WWW/nfpm_2.47.0_Linux_x86_64.tar.gz" -C "$BATS_TEST_TMPDIR/rel" nfpm
    (cd "$WWW" && sha256sum nfpm_2.47.0_Linux_x86_64.tar.gz >checksums.txt)
    run --separate-stderr install_from_source --no-install
    [ "$status" -eq 0 ]
    [ -x "$ECSAI_PKG_CACHE/nfpm-2.47.0/nfpm" ]
    [ -f "$DIST/easy-cs-ai_${VERSION}_all.deb" ]
}

@test "install-from-source refuses another system or architecture before doing anything" {
    FAKE_UNAME_S=Darwin run --separate-stderr install_from_source --nfpm "$FAKE/nfpm"
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"Linux only"* ]]
    FAKE_UNAME_M=armv7l run --separate-stderr install_from_source --nfpm "$FAKE/nfpm"
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"unsupported architecture"* ]]
    [ ! -e "$DIST" ]
    [ ! -s "$LOG" ]
}

@test "install-from-source names the missing tool and the apt line" {
    rm "$FAKE/apt-get"
    run --separate-stderr install_from_source --nfpm "$FAKE/nfpm"
    # apt-get may exist in /usr/bin on the machine running the test: only check when it does not
    if ! command -v apt-get >/dev/null; then
        [ "$status" -eq 2 ]
        [[ "$stderr" == *"missing: apt-get"* ]]
    fi
}

@test "install-from-source refuses an unknown argument" {
    run --separate-stderr install_from_source --nope
    [ "$status" -eq 2 ]
}
