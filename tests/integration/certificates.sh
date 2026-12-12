#!/usr/bin/env bash
# The certificate strategies of the nginx proxy other than self-signed, on a real VM, with assertions,
# see tests/integration/README.md and docs/decision-nginx-certificates.md.
#
#   certificates.sh [--keep] [provided|letsencrypt|all]
#
#   provided      a certificate signed by a private CA (the VM does not trust it) and its key are installed
#                 with --tls-cert / --tls-key-file; HTTPS and the API key are checked, then the re-run,
#                 the renewal, the refusals, the switch back to self-signed and the uninstall.
#   letsencrypt   against Pebble (the ACME test server of Let's Encrypt) run on the VM: the real certbot,
#                 the real HTTP-01 challenge on port 80, a name that only the VM resolves. It proves the
#                 mechanics of the script, NOT that Let's Encrypt accepts it: see "What it does not prove".
#
# Only the proxy is installed (no engine, no chat interface): the health path of nginx answers 401
# without the key and 200 with it. Needs the VM of vm.sh (created if absent). Leaves the machine as
# found, unless --keep or a failure. Exit 0 when every check passes.
#
# STATUS: run once on an Ubuntu 24.04 VM, 65 checks, 0 failed. The Let's Encrypt part runs against Pebble,
# not against Let's Encrypt.
#
# What it does not prove (Let's Encrypt): that the production or staging ACME server issues a
# certificate for a real domain (DNS, port 80 reachable from the Internet, rate limits), and the renewal
# by certbot's timer on a real expiry date (only `certbot renew --dry-run` against Pebble is run).
# See tests/integration/README.md for the manual procedure against the staging server.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VM="$HERE/vm.sh"
WORK="${ECSAI_VM_DIR:-$HOME/.cache/easy-cs-ai-vm}"
KEEP=0
WHICH=all
for arg in "$@"; do
    case "$arg" in
    --keep) KEEP=1 ;;
    provided | letsencrypt | all) WHICH="$arg" ;;
    *)
        printf 'usage: %s [--keep] [provided|letsencrypt|all]\n' "$0" >&2
        exit 2
        ;;
    esac
done

PASS=0 FAIL=0 FAILED=()
PEBBLE_URL="${ECSAI_PEBBLE_URL:-https://github.com/letsencrypt/pebble/releases/latest/download/pebble-linux-amd64.tar.gz}"

step() { printf '\n== %s ==\n' "$*"; }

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

# out <command run on the VM>: its output (SSH answers 255 when the connection itself fails: retried)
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

# rc <command run on the VM>: its exit code
rc() {
    "$VM" ssh "$1" >/dev/null 2>&1
    printf '%s\n' "$?"
}

CERTS=/tmp/ecsai-certs
# the fingerprint of the certificate nginx serves for a name, and of a file
served_fp() { out "echo | openssl s_client -connect 127.0.0.1:443 -servername $1 2>/dev/null | openssl x509 -noout -fingerprint -sha256"; }
file_fp() { out "openssl x509 -in $1 -noout -fingerprint -sha256"; }
# code <name> <cacert> [key]: the HTTP status of the health path, the name resolved to the loopback,
# the certificate checked against that CA file (empty: the system trust store)
code() {
    local ca="" auth=""
    [[ -z "$2" ]] || ca="--cacert $2"
    [[ -z "${3:-}" ]] || auth="-H \"Authorization: Bearer $3\""
    out "curl -s $ca --resolve $1:443:127.0.0.1 $auth -o /dev/null -w '%{http_code}' https://$1/easy-cs-ai/health"
}

# shellcheck disable=SC2016 # the command is meant to be expanded on the VM, not here
leftovers() {
    out 'echo "state $(ls /var/lib/easy-cs-ai/components 2>/dev/null | wc -l) $(ls /var/lib/easy-cs-ai/pending 2>/dev/null | wc -l)
files $(sudo find /etc/easy-cs-ai -type f 2>/dev/null | wc -l)
nginx $(ls /etc/nginx/conf.d | wc -l) $(ls -d /etc/nginx/easy-cs-ai 2>/dev/null | wc -l)
acme $(ls -d /var/www/easy-cs-ai-acme 2>/dev/null | wc -l) $(sudo ls /etc/letsencrypt/live 2>/dev/null | grep -vc README)
ports $(ss -ltn | awk "NR>1 {print \$4}" | grep -cE ":(443|8443)$")"' | tr '\n' ';'
}
EMPTY="state 0 0;files 0;nginx 0 0;acme 0 0;ports 0;"

cleanup() {
    printf '\n== clean-up ==\n'
    "$VM" ssh "sudo systemctl stop ecsai-pebble 2>/dev/null; rm -rf $CERTS; true" >/dev/null 2>&1 || true
    if ((!KEEP)); then
        "$VM" ssh 'sudo easy-cs-ai uninstall --all --purge >/dev/null 2>&1; sudo sed -i "/ecsai-test-hosts/d" /etc/hosts; true' || true
    fi
}
trap cleanup EXIT

step "the VM"
if [[ "$("$VM" status)" == "no VM"* ]]; then "$VM" create; fi
"$VM" start
"$VM" ssh 'sudo easy-cs-ai uninstall --all --purge >/dev/null 2>&1; true' || true

# a configuration of the proxy alone; $1 the options, as JSON
config() {
    local file="$WORK/certificates-$1.json"
    cat >"$file" <<EOF
{
  "schema_version": 2,
  "vms": [ { "name": "vm-1", "components": [
    { "component": "proxy/nginx", "options": $2 }
  ] } ]
}
EOF
    printf '%s\n' "$file"
}

# =====================================================================================================
# provided
# =====================================================================================================
run_provided() {
    local name=provided.test cfg key fp1 fp2 fp_new

    step "provided: a test CA, a certificate for $name signed by it, and its key (made on the VM)"
    "$VM" ssh "set -e; rm -rf $CERTS; mkdir -m 700 $CERTS; cd $CERTS
        gen() { openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout \$1.key -out \$1.csr -subj /CN=\$2 2>/dev/null; chmod 600 \$1.key; }
        openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout ca.key -out ca.crt -subj /CN=ecsai-test-ca -days 30 \
            -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign 2>/dev/null
        printf 'subjectAltName=DNS:$name\n' >san.ext
        gen srv $name; openssl x509 -req -in srv.csr -CA ca.crt -CAkey ca.key -CAcreateserial -out srv.crt -days 30 -extfile san.ext 2>/dev/null
        cat srv.crt ca.crt >chain.crt
        gen srv2 $name; openssl x509 -req -in srv2.csr -CA ca.crt -CAkey ca.key -CAcreateserial -out srv2.crt -days 30 -extfile san.ext 2>/dev/null
        gen other other.test
        gen old $name; openssl x509 -req -in old.csr -CA ca.crt -CAkey ca.key -CAcreateserial -out old.crt -days 0 -extfile san.ext 2>/dev/null
        openssl pkcs8 -topk8 -v2 aes256 -passout pass:secret -in srv.key -out enc.key; chmod 600 enc.key
        cp srv.key loose.key; chmod 644 loose.key
        chmod 600 srv.key srv2.key"
    expect "the test material is there" 1 "$(out "test -s $CERTS/chain.crt -a -s $CERTS/srv2.crt && echo 1")"

    step "provided: install from a generated script (the key by its file, the certificate by its path)"
    cfg="$(config provided "{ \"server-name\": \"$name\", \"tls\": \"provided\", \"tls-cert\": \"$CERTS/chain.crt\", \"tls-key\": { \"file\": \"$CERTS/srv.key\" } }")"
    "$VM" run "$cfg"
    expect "the script exits 0" 0 "$?"
    check "the proxy is healthy" bash -c "$VM ssh 'sudo easy-cs-ai --json status' | jq -e 'length == 1 and .[0].healthy == true'"
    expect "the state says provided" provided "$(out "sudo jq -r '.listen.tls' /var/lib/easy-cs-ai/components/nginx.json")"
    expect "the certificate is copied as given" "$(file_fp $CERTS/chain.crt)" "$(file_fp /etc/easy-cs-ai/nginx/server.crt)"
    expect "the key is copied (mode 600, root)" "600 root" "$(out 'sudo stat -c "%a %U" /etc/easy-cs-ai/secrets/nginx.tls-key')"
    expect "the key is the given one" 0 "$(rc "sudo cmp $CERTS/srv.key /etc/easy-cs-ai/secrets/nginx.tls-key")"
    expect "the key is in no state file" 0 "$(out "sudo grep -rlF -f <(sed -n 2p $CERTS/srv.key) /var/lib/easy-cs-ai 2>/dev/null | wc -l")"
    expect "nginx serves that certificate" "$(file_fp $CERTS/chain.crt)" "$(served_fp $name)"

    step "provided: HTTPS and the API key"
    key="$(out 'sudo easy-cs-ai component proxy nginx show-key')"
    expect "without the key: 401 (the certificate checked against the test CA)" 401 "$(code $name $CERTS/ca.crt)"
    expect "with the key: 200" 200 "$(code $name $CERTS/ca.crt "$key")"
    expect "a client that does not know the test CA refuses the certificate (curl exit 60)" 60 "$(rc "curl -s --resolve $name:443:127.0.0.1 https://$name/easy-cs-ai/health")"

    step "provided: the same script again changes nothing"
    fp1="$(out 'sudo sha256sum /etc/easy-cs-ai/nginx/server.crt /etc/easy-cs-ai/secrets/nginx.tls-key /etc/nginx/conf.d/easy-cs-ai.conf')"
    "$VM" run "$cfg" >/dev/null
    expect "the script exits 0" 0 "$?"
    expect "same certificate, key and configuration" "$fp1" "$(out 'sudo sha256sum /etc/easy-cs-ai/nginx/server.crt /etc/easy-cs-ai/secrets/nginx.tls-key /etc/nginx/conf.d/easy-cs-ai.conf')"

    step "provided: install --tls provided without the files keeps the installed certificate"
    "$VM" ssh "sudo easy-cs-ai install proxy nginx --tls provided --server-name $name >/dev/null 2>&1"
    expect "exit 0" 0 "$?"
    expect "nginx still serves the same certificate" "$(file_fp $CERTS/chain.crt)" "$(served_fp $name)"

    step "provided: the refusals leave what runs untouched (exit 2)"
    fp2="$(served_fp $name)"
    expect "an expired certificate" 2 "$(rc "sleep 2; sudo easy-cs-ai install proxy nginx --tls provided --server-name $name --tls-cert $CERTS/old.crt --tls-key-file $CERTS/srv.key")"
    expect "a key that is not the certificate's" 2 "$(rc "sudo easy-cs-ai install proxy nginx --tls provided --server-name $name --tls-cert $CERTS/srv2.crt --tls-key-file $CERTS/other.key")"
    expect "an encrypted key" 2 "$(rc "sudo easy-cs-ai install proxy nginx --tls provided --server-name $name --tls-cert $CERTS/chain.crt --tls-key-file $CERTS/enc.key")"
    expect "a key readable by everyone" 2 "$(rc "sudo easy-cs-ai install proxy nginx --tls provided --server-name $name --tls-cert $CERTS/chain.crt --tls-key-file $CERTS/loose.key")"
    expect "a certificate without its key" 2 "$(rc "sudo easy-cs-ai install proxy nginx --tls provided --server-name $name --tls-cert $CERTS/srv2.crt")"
    expect "a certificate option with another strategy" 2 "$(rc "sudo easy-cs-ai install proxy nginx --tls self-signed --tls-cert $CERTS/srv2.crt")"
    expect "nginx serves the same certificate as before" "$fp2" "$(served_fp $name)"
    expect "and answers 200 with the key" 200 "$(code $name $CERTS/ca.crt "$key")"

    step "provided: a new pair replaces the first (the renewal is the customer's)"
    "$VM" ssh "sudo easy-cs-ai install proxy nginx --tls provided --server-name $name --tls-cert $CERTS/srv2.crt --tls-key-file - <$CERTS/srv2.key >/dev/null 2>&1"
    expect "exit 0 (the key read on stdin)" 0 "$?"
    fp_new="$(file_fp $CERTS/srv2.crt)"
    expect "nginx serves the new certificate" "$fp_new" "$(served_fp $name)"
    expect "the API key did not change" 200 "$(code $name $CERTS/ca.crt "$key")"

    step "provided: the key by the environment, never on a command line"
    "$VM" ssh "sudo EASY_CS_AI_NGINX_TLS_KEY=\"\$(cat $CERTS/srv.key)\" easy-cs-ai install proxy nginx --tls provided --server-name $name --tls-cert $CERTS/chain.crt >/dev/null 2>&1"
    expect "exit 0" 0 "$?"
    expect "nginx serves the certificate of that pair" "$(file_fp $CERTS/chain.crt)" "$(served_fp $name)"

    step "provided: back to self-signed replaces the certificate, and the key file is gone"
    "$VM" ssh "sudo easy-cs-ai install proxy nginx --tls self-signed --server-name $name >/dev/null 2>&1"
    expect "exit 0" 0 "$?"
    expect "the state says self-signed" self-signed "$(out "sudo jq -r '.listen.tls' /var/lib/easy-cs-ai/components/nginx.json")"
    check "the served certificate is no longer the provided one" test "$(served_fp $name)" != "$(file_fp $CERTS/chain.crt)"
    expect "with the key: 200 (pinned to the certificate)" 200 "$(code $name /etc/easy-cs-ai/nginx/server.crt "$key")"

    step "provided: uninstall --all --purge"
    "$VM" ssh 'sudo easy-cs-ai uninstall --all --purge >/dev/null 2>&1'
    expect "exit 0" 0 "$?"
    expect "nothing of the project is left" "$EMPTY" "$(leftovers)"
}

# =====================================================================================================
# letsencrypt, against Pebble
# =====================================================================================================
run_letsencrypt() {
    local name=le.test cfg key before

    step "letsencrypt: the usage errors need no network (exit 2, nothing written)"
    expect "no explicit server name" 2 "$(rc 'sudo easy-cs-ai install proxy nginx --tls letsencrypt --tls-accept-terms')"
    expect "an address instead of a name" 2 "$(rc 'sudo easy-cs-ai install proxy nginx --tls letsencrypt --tls-accept-terms --server-name 192.0.2.10')"
    expect "the terms not accepted" 2 "$(rc "sudo easy-cs-ai install proxy nginx --tls letsencrypt --server-name $name")"
    expect "no state, no challenge server" "$EMPTY" "$(leftovers)"

    step "letsencrypt: Pebble on the VM (a private ACME test server), $name resolved to the loopback"
    # Pebble listens on 14000 (ACME) and 15000 (management); it validates HTTP-01 on port 80 of the name
    # it resolves, here the loopback through /etc/hosts. Its own TLS certificate and the root it issues
    # from are generated here / fetched, and trusted by the VM, which is what a real client would do with
    # the root of Let's Encrypt. The binary is downloaded without a checksum (the project publishes
    # none): the VM is a throw-away one.
    "$VM" ssh "set -e; rm -rf $CERTS; mkdir -m 700 $CERTS; cd $CERTS
        mkdir pebble-dist; curl -fsSL '$PEBBLE_URL' | tar -xz -C pebble-dist; sudo install -m 755 \$(find pebble-dist -type f -name pebble | head -1) /usr/local/bin/pebble
        openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout pebble.key -out pebble.crt -subj /CN=localhost \
            -days 2 -addext subjectAltName=DNS:localhost,IP:127.0.0.1 2>/dev/null
        cat >pebble.json <<'EOF2'
{ \"pebble\": { \"listenAddress\": \"127.0.0.1:14000\", \"managementListenAddress\": \"127.0.0.1:15000\",
  \"certificate\": \"$CERTS/pebble.crt\", \"privateKey\": \"$CERTS/pebble.key\",
  \"httpPort\": 80, \"tlsPort\": 5001, \"ocspResponderURL\": \"\", \"externalAccountBindingRequired\": false } }
EOF2
        sudo cp pebble.crt /usr/local/share/ca-certificates/ecsai-pebble.crt; sudo update-ca-certificates >/dev/null
        echo '127.0.0.1 $name # ecsai-test-hosts' | sudo tee -a /etc/hosts >/dev/null
        sudo rm -rf /etc/letsencrypt/accounts; sudo mkdir -p /etc/letsencrypt; echo 'server = https://localhost:14000/dir' | sudo tee /etc/letsencrypt/cli.ini >/dev/null
        sudo systemd-run --unit ecsai-pebble --setenv=PEBBLE_VA_NOSLEEP=1 /usr/local/bin/pebble -config $CERTS/pebble.json >/dev/null
        for i in \$(seq 1 20); do curl -fs https://localhost:14000/dir >/dev/null && exit 0; sleep 1; done; exit 1"
    expect "Pebble answers its directory" 0 "$?"
    # the root Pebble issues from changes at every start: fetch it, and trust it for the probe of the script
    "$VM" ssh "curl -ks https://localhost:15000/roots/0 | sudo tee /usr/local/share/ca-certificates/ecsai-pebble-root.crt >/dev/null; sudo update-ca-certificates >/dev/null"
    expect "the issuing root is trusted by the VM" 0 "$?"

    step "letsencrypt: the generated script asks certbot, which gets a certificate through the challenge"
    cfg="$(config letsencrypt "{ \"server-name\": \"$name\", \"tls\": \"letsencrypt\", \"tls-accept-terms\": true, \"tls-email\": \"admin@example.org\" }")"
    "$VM" run "$cfg"
    expect "the script exits 0" 0 "$?"
    check "the proxy is healthy" bash -c "$VM ssh 'sudo easy-cs-ai --json status' | jq -e 'length == 1 and .[0].healthy == true'"
    expect "the state says letsencrypt" letsencrypt "$(out "sudo jq -r '.listen.tls' /var/lib/easy-cs-ai/components/nginx.json")"
    expect "the certificate is certbot's own, for the name" 1 "$(out "sudo test -s /etc/letsencrypt/live/$name/fullchain.pem && echo 1")"
    expect "nginx points to it" 1 "$(out "grep -c 'ssl_certificate /etc/letsencrypt/live/$name/fullchain.pem' /etc/nginx/conf.d/easy-cs-ai.conf")"
    expect "nginx serves it" "$(out "sudo openssl x509 -in /etc/letsencrypt/live/$name/fullchain.pem -noout -fingerprint -sha256")" "$(served_fp $name)"
    expect "the challenge server redirects port 80 to HTTPS" 301 "$(out "curl -s -o /dev/null -w '%{http_code}' --resolve $name:80:127.0.0.1 http://$name/")"
    expect "no TLS key of the project: certbot holds it (the state lists the API key only)" 1 "$(out "sudo jq '.secrets | length' /var/lib/easy-cs-ai/components/nginx.json")"
    key="$(out 'sudo easy-cs-ai component proxy nginx show-key')"
    expect "without the key: 401, the certificate verified by the system trust store" 401 "$(code $name '')"
    expect "with the key: 200" 200 "$(code $name '' "$key")"
    expect "certbot's renewal is configured: its deploy hook reloads nginx" 1 "$(out "sudo grep -c 'systemctl reload nginx.service' /etc/letsencrypt/renewal/$name.conf")"
    expect "certbot renew --dry-run succeeds against Pebble" 0 "$(rc 'sudo certbot renew --dry-run')"

    step "letsencrypt: the same script again does not ask for a second certificate"
    before="$(out "sudo ls /etc/letsencrypt/archive/$name | wc -l")"
    "$VM" run "$cfg" >/dev/null
    expect "the script exits 0" 0 "$?"
    expect "no new certificate" "$before" "$(out "sudo ls /etc/letsencrypt/archive/$name | wc -l")"

    step "letsencrypt: no silent downgrade when the ACME server is gone (exit 5, a self-signed certificate is never served)"
    "$VM" ssh 'sudo easy-cs-ai uninstall --all >/dev/null 2>&1; sudo certbot delete --cert-name '"$name"' --non-interactive >/dev/null 2>&1; sudo systemctl stop ecsai-pebble'
    "$VM" run "$cfg" >/dev/null 2>&1
    expect "the script fails with exit 5 (network)" 5 "$?"
    expect "no certificate for the name was made up" 0 "$(out "sudo ls /etc/letsencrypt/live/$name 2>/dev/null | wc -l")"
    expect "no state is recorded" 0 "$(out 'ls /var/lib/easy-cs-ai/components | grep -c nginx')"

    step "letsencrypt: uninstall keeps the certificate, --purge deletes it"
    # a transient unit is gone once stopped: start Pebble again. Its issuing root is new, so trust that one
    # (Pebble keeps its accounts in memory: the one certbot saved is unknown to the new instance)
    "$VM" ssh "sudo rm -rf /etc/letsencrypt/accounts; sudo systemd-run --unit ecsai-pebble --setenv=PEBBLE_VA_NOSLEEP=1 /usr/local/bin/pebble -config $CERTS/pebble.json >/dev/null 2>&1; true"
    for _ in $(seq 1 20); do "$VM" ssh 'curl -fs https://localhost:14000/dir >/dev/null' && break; sleep 1; done
    "$VM" ssh "curl -ks https://localhost:15000/roots/0 | sudo tee /usr/local/share/ca-certificates/ecsai-pebble-root.crt >/dev/null; sudo update-ca-certificates >/dev/null 2>&1"
    "$VM" run "$cfg" >/dev/null
    expect "the install exits 0 with Pebble back" 0 "$?"
    "$VM" ssh 'sudo easy-cs-ai uninstall proxy nginx >/dev/null 2>&1'
    expect "uninstall exits 0" 0 "$?"
    expect "the challenge server and the webroot are gone" "acme 0" "$(leftovers | tr ';' '\n' | grep '^acme' | cut -d' ' -f1,2)"
    expect "the certificate is kept" 1 "$(out "sudo test -s /etc/letsencrypt/live/$name/fullchain.pem && echo 1")"
    "$VM" run "$cfg" >/dev/null
    expect "an install finds the certificate again and does not ask for another" 0 "$?"
    "$VM" ssh 'sudo easy-cs-ai uninstall --all --purge >/dev/null 2>&1'
    expect "uninstall --all --purge exits 0" 0 "$?"
    expect "nothing of the project is left, the certificate included" "$EMPTY" "$(leftovers)"
    "$VM" ssh 'sudo systemctl stop ecsai-pebble 2>/dev/null; sudo rm -f /usr/local/share/ca-certificates/ecsai-pebble*.crt /etc/letsencrypt/cli.ini; sudo rm -rf /etc/letsencrypt/accounts; sudo update-ca-certificates --fresh >/dev/null 2>&1; true'
}

[[ "$WHICH" == letsencrypt ]] || run_provided
[[ "$WHICH" == provided ]] || run_letsencrypt

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
if ((FAIL > 0)); then
    printf '  - %s\n' "${FAILED[@]}"
    KEEP=1 # look at what failed
    exit 1
fi
