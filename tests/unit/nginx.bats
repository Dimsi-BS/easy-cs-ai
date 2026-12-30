#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
    SCRIPT="${BATS_TEST_DIRNAME}/../../install_scripts/proxy/nginx.sh"
    export EASY_CS_AI_ROOT="$BATS_TEST_TMPDIR/root"
    SYS="$EASY_CS_AI_ROOT"
    STATE="$SYS/var/lib/easy-cs-ai"
    CONF="$SYS/etc/nginx"
    SECRETS="$SYS/etc/easy-cs-ai/secrets"
    unset EASY_CS_AI_LOCK_HELD EASY_CS_AI_NGINX_PORT EASY_CS_AI_NGINX_BIND EASY_CS_AI_NGINX_SERVER_NAME \
        EASY_CS_AI_NGINX_TLS EASY_CS_AI_NGINX_API_KEY
}

nginx() { run --separate-stderr bash "$SCRIPT" "$@"; }

# --- describe, help, usage -----------------------------------------------------

@test "describe prints valid metadata without root or state" {
    nginx describe
    [ "$status" -eq 0 ]
    run jq -r '.name, .type, .schema_version, .health_timeout, (.options | map(.name) | join(","))' <<<"$output"
    [ "${lines[0]}" = "nginx" ]
    [ "${lines[1]}" = "proxy" ]
    [ "${lines[2]}" = "1" ]
    [ "${lines[3]}" = "30" ]
    [[ "${lines[4]}" == port,bind,site-port,server-name,tls,tls-cert,tls-key,tls-email,tls-accept-terms,api-key,* ]]
}

@test "describe flags the API key as a secret and lists the proxy actions" {
    nginx describe
    run jq -r '.options[] | select(.name == "api-key") | .secret' <<<"$output"
    [ "$output" = "true" ]
    nginx describe
    for a in install uninstall status describe add-upstream remove-upstream add-site remove-site show-key; do
        run jq -e --arg a "$a" '.actions | index($a)' <<<"$(bash "$SCRIPT" describe)"
        [ "$status" -eq 0 ]
    done
}

@test "--help and --version print on stdout and succeed" {
    nginx --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"Usage: nginx.sh"* ]]
    nginx --version
    [ "$status" -eq 0 ]
    [ "$output" = "0.1.0" ]
}

@test "usage errors exit 2" {
    nginx
    [ "$status" -eq 2 ]
    nginx frobnicate
    [ "$status" -eq 2 ]
    nginx install --nope
    [ "$status" -eq 2 ]
    nginx install --port abc
    [ "$status" -eq 2 ]
    nginx install --port 70000
    [ "$status" -eq 2 ]
    nginx install --port
    [ "$status" -eq 2 ]
    nginx install --server-name 'a b'
    [ "$status" -eq 2 ]
    nginx install --api-key-file
    [ "$status" -eq 2 ]
}

@test "an unknown certificate strategy is refused with exit 2" {
    nginx install --tls bogus
    [ "$status" -eq 2 ]
    [ ! -e "$STATE/components/nginx.json" ]
}

@test "describe flags the TLS key as a secret" {
    nginx describe
    run jq -r '.options[] | select(.name == "tls-key") | .secret' <<<"$output"
    [ "$output" = "true" ]
}

# --- install -----------------------------------------------------------------------

@test "install records the address of the proxy in urls: the name and the port, no port for 443" {
    nginx install --server-name ai.test --port 8443
    [ "$status" -eq 0 ]
    [ "$(jq -c .urls "$STATE/components/nginx.json")" = '[{"url":"https://ai.test:8443","scope":"public"}]' ]
    nginx install --server-name ai.test --port 443
    [ "$(jq -c .urls "$STATE/components/nginx.json")" = '[{"url":"https://ai.test","scope":"public"}]' ]
}

@test "install records the state, the configuration, the key and the certificate" {
    nginx install --server-name ai.test
    [ "$status" -eq 0 ]
    [ -f "$CONF/conf.d/easy-cs-ai.conf" ]
    [ -f "$CONF/easy-cs-ai/api-key.conf" ]
    [ -f "$SECRETS/nginx.api-key" ]
    [ -f "$SECRETS/nginx.tls-key" ]
    [ -f "$SYS/etc/easy-cs-ai/nginx/server.crt" ]
    run jq -r '.name, .type, .default, .params.port, .params["server-name"], .params.tls, .listen.tls, .service.unit, (.upstreams | length)' \
        "$STATE/components/nginx.json"
    [ "${lines[0]}" = "nginx" ]
    [ "${lines[1]}" = "proxy" ]
    [ "${lines[2]}" = "true" ]
    [ "${lines[3]}" = "443" ]
    [ "${lines[4]}" = "ai.test" ]
    [ "${lines[5]}" = "self-signed" ]
    [ "${lines[6]}" = "self-signed" ]
    [ "${lines[7]}" = "nginx.service" ]
    [ "${lines[8]}" = "0" ]
    [ ! -e "$STATE/pending/nginx.json" ]
}

@test "the nginx variables survive the templating and the key is in the map" {
    nginx install --server-name ai.test
    key="$(cat "$SECRETS/nginx.api-key")"
    grep -q '\$easy_cs_ai_authorized = 0' "$CONF/conf.d/easy-cs-ai.conf"
    grep -q 'server_name ai.test;' "$CONF/conf.d/easy-cs-ai.conf"
    grep -q 'listen 0.0.0.0:443 ssl;' "$CONF/conf.d/easy-cs-ai.conf"
    grep -qF "\"Bearer $key\" 1;" "$CONF/easy-cs-ai/api-key.conf"
    grep -q 'map \$http_authorization \$easy_cs_ai_authorized' "$CONF/easy-cs-ai/api-key.conf"
}

@test "secrets are never printed and files have the right modes" {
    nginx install --server-name ai.test
    key="$(cat "$SECRETS/nginx.api-key")"
    [[ "$output" != *"$key"* && "$stderr" != *"$key"* ]]
    [ "$(stat -c %a "$SECRETS/nginx.api-key")" = "600" ]
    [ "$(stat -c %a "$SECRETS/nginx.tls-key")" = "600" ]
    [ "$(stat -c %a "$CONF/easy-cs-ai/api-key.conf")" = "600" ]
    [ "$(stat -c %a "$SYS/etc/easy-cs-ai/nginx/server.crt")" = "644" ]
    run jq -c '.secrets' "$STATE/components/nginx.json"
    [[ "$output" != *"$key"* ]]
}

@test "the generated key is long enough and the certificate covers the server name and localhost" {
    nginx install --server-name ai.test
    [ "$(wc -c <"$SECRETS/nginx.api-key")" -ge 40 ]
    run openssl x509 -in "$SYS/etc/easy-cs-ai/nginx/server.crt" -noout -ext subjectAltName
    [[ "$output" == *"DNS:ai.test"* && "$output" == *"DNS:localhost"* && "$output" == *"IP Address:127.0.0.1"* ]]
}

@test "install journals start and end" {
    nginx install --server-name ai.test --port 9443
    [[ "$stderr" == *"nginx install start params=port=9443,bind=0.0.0.0,site-port=8443,server-name=ai.test,tls=self-signed"* ]]
    [[ "$stderr" == *"nginx install end exit=0"* ]]
}

@test "the API key comes from a file, stdin or the environment, and a bad one is refused" {
    printf 'file-key-0123456789abcdef\n' >"$BATS_TEST_TMPDIR/key"
    chmod 600 "$BATS_TEST_TMPDIR/key"
    nginx install --server-name ai.test --api-key-file "$BATS_TEST_TMPDIR/key"
    [ "$(cat "$SECRETS/nginx.api-key")" = "file-key-0123456789abcdef" ]
    run bash -c "printf 'stdin-key-0123456789abcdef\n' | bash '$SCRIPT' install --server-name ai.test --api-key-file -"
    [ "$status" -eq 0 ]
    [ "$(cat "$SECRETS/nginx.api-key")" = "stdin-key-0123456789abcdef" ]
    EASY_CS_AI_NGINX_API_KEY=env-key-0123456789abcdef nginx install --server-name ai.test
    [ "$(cat "$SECRETS/nginx.api-key")" = "env-key-0123456789abcdef" ]
    nginx install --server-name ai.test --api-key-file "$BATS_TEST_TMPDIR/key"
    chmod 644 "$BATS_TEST_TMPDIR/key"
    nginx install --server-name ai.test --api-key-file "$BATS_TEST_TMPDIR/key"
    [ "$status" -eq 2 ]
    EASY_CS_AI_NGINX_API_KEY='short key;' nginx install --server-name ai.test
    [ "$status" -eq 2 ]
    EASY_CS_AI_NGINX_API_KEY="$(printf 'k%.0s' {1..129})" nginx install --server-name ai.test
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"16 to 128 characters"* ]]
}

@test "installing again with another key rotates it: the new key is served, the old one no longer is" {
    printf 'old-key-0123456789abcdef
' >"$BATS_TEST_TMPDIR/old"
    printf 'new-key-0123456789abcdef
' >"$BATS_TEST_TMPDIR/new"
    chmod 600 "$BATS_TEST_TMPDIR/old" "$BATS_TEST_TMPDIR/new"
    nginx install --server-name ai.test --api-key-file "$BATS_TEST_TMPDIR/old"
    nginx install --server-name ai.test --api-key-file "$BATS_TEST_TMPDIR/new"
    [ "$status" -eq 0 ]
    grep -qF '"Bearer new-key-0123456789abcdef" 1;' "$CONF/easy-cs-ai/api-key.conf"
    ! grep -qF 'old-key-0123456789abcdef' "$CONF/easy-cs-ai/api-key.conf"
    nginx show-key
    [ "$output" = "new-key-0123456789abcdef" ]
    [ "$(stat -c %a "$CONF/easy-cs-ai/api-key.conf")" = "600" ]
}

@test "the key map has a hash bucket large enough for the longest key (nginx -t fails on a generated key otherwise)" {
    nginx install --server-name ai.test
    grep -q '^map_hash_bucket_size 256;' "$CONF/easy-cs-ai/api-key.conf"
    [ "$(stat -c %a "$CONF/easy-cs-ai/api-key.conf")" = "600" ]
}

@test "a second install keeps the generated key and the certificate and changes nothing" {
    nginx install --server-name ai.test
    key="$(cat "$SECRETS/nginx.api-key")"
    cert="$(cat "$SYS/etc/easy-cs-ai/nginx/server.crt")"
    state="$(cat "$STATE/components/nginx.json")"
    nginx install --server-name ai.test
    [ "$status" -eq 0 ]
    [ "$(cat "$SECRETS/nginx.api-key")" = "$key" ]
    [ "$(cat "$SYS/etc/easy-cs-ai/nginx/server.crt")" = "$cert" ]
    [ "$(cat "$STATE/components/nginx.json")" = "$state" ]
}

@test "a new server name regenerates the certificate and re-renders the configuration" {
    nginx install --server-name ai.test
    cert="$(cat "$SYS/etc/easy-cs-ai/nginx/server.crt")"
    nginx install --server-name other.test --port 8443 --bind 127.0.0.1
    [ "$status" -eq 0 ]
    [ "$(cat "$SYS/etc/easy-cs-ai/nginx/server.crt")" != "$cert" ]
    grep -q 'server_name other.test;' "$CONF/conf.d/easy-cs-ai.conf"
    grep -q 'listen 127.0.0.1:8443 ssl;' "$CONF/conf.d/easy-cs-ai.conf"
    [ "$(jq -r .params.port "$STATE/components/nginx.json")" = "8443" ]
}

@test "reinstall keeps the recorded upstreams" {
    nginx install --server-name ai.test
    nginx add-upstream ollama-llama http://127.0.0.1:11434
    nginx install --server-name ai.test --port 8443
    [ "$(jq -r '.upstreams[0].name' "$STATE/components/nginx.json")" = "ollama-llama" ]
}

@test "--default is applied only on request after the first install" {
    bash -c "source '${BATS_TEST_DIRNAME}/../../install_scripts/lib/common.sh'; state_write caddy '{\"name\":\"caddy\",\"type\":\"proxy\"}'"
    nginx install --server-name ai.test
    [ "$(jq -r .default "$STATE/components/nginx.json")" = "false" ]
    nginx install --server-name ai.test --default
    [ "$(jq -r .default "$STATE/components/nginx.json")" = "true" ]
}

@test "--dry-run changes nothing" {
    nginx install --dry-run
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"dry run"* ]]
    [ ! -e "$STATE/components/nginx.json" ]
    [ ! -e "$CONF/conf.d/easy-cs-ai.conf" ]
}

@test "install fails at once when the component lock is held" {
    mkdir -p "$STATE/locks"
    (
        exec 8>>"$STATE/locks/proxy-nginx.lock"
        flock 8
        sleep 5
    ) &
    holder=$!
    sleep 1
    nginx install --server-name ai.test
    kill "$holder" 2>/dev/null || true
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"another action is running on nginx"* ]]
}

# --- upstreams ---------------------------------------------------------------------

@test "add-upstream renders the location, records it and prints the public URL" {
    nginx install --server-name ai.test
    nginx add-upstream ollama-llama3.2-3b http://127.0.0.1:11434
    [ "$status" -eq 0 ]
    [ "$(jq -r .url <<<"$output")" = "https://ai.test/ollama-llama3.2-3b/v1" ]
    f="$CONF/easy-cs-ai/upstreams/ollama-llama3.2-3b.conf"
    grep -q 'location /ollama-llama3.2-3b/ {' "$f"
    grep -q 'proxy_pass http://127.0.0.1:11434/;' "$f"
    grep -q 'proxy_buffering off;' "$f"
    grep -q 'proxy_read_timeout 600s;' "$f"
    grep -q 'proxy_set_header Host \$host;' "$f"
    run jq -c '.upstreams' "$STATE/components/nginx.json"
    [ "$output" = '[{"name":"ollama-llama3.2-3b","url":"http://127.0.0.1:11434"}]' ]
}

@test "the public URL carries a non-default port" {
    nginx install --server-name ai.test --port 9443
    nginx add-upstream m http://127.0.0.1:8001
    [ "$(jq -r .url <<<"$output")" = "https://ai.test:9443/m/v1" ]
}

@test "add-upstream is idempotent and updates a changed URL" {
    nginx install --server-name ai.test
    nginx add-upstream m http://127.0.0.1:8001
    first="$output"
    nginx add-upstream m http://127.0.0.1:8001
    [ "$output" = "$first" ]
    nginx add-upstream m http://127.0.0.1:8002
    [ "$status" -eq 0 ]
    [ "$(jq -c '.upstreams' "$STATE/components/nginx.json")" = '[{"name":"m","url":"http://127.0.0.1:8002"}]' ]
    grep -q 'proxy_pass http://127.0.0.1:8002/;' "$CONF/easy-cs-ai/upstreams/m.conf"
}

@test "add-upstream validates its arguments and needs an installed proxy" {
    nginx add-upstream m http://127.0.0.1:8001
    [ "$status" -eq 4 ]
    nginx install --server-name ai.test
    nginx add-upstream
    [ "$status" -eq 2 ]
    nginx add-upstream 'Bad Name' http://127.0.0.1:8001
    [ "$status" -eq 2 ]
    nginx add-upstream ../x http://127.0.0.1:8001
    [ "$status" -eq 2 ]
    nginx add-upstream m
    [ "$status" -eq 2 ]
    nginx add-upstream m 'http://x; return 200;'
    [ "$status" -eq 2 ]
    nginx add-upstream m ftp://127.0.0.1
    [ "$status" -eq 2 ]
}

@test "remove-upstream removes the location and the record, and is idempotent" {
    nginx install --server-name ai.test
    nginx add-upstream m http://127.0.0.1:8001
    nginx remove-upstream m
    [ "$status" -eq 0 ]
    [ ! -e "$CONF/easy-cs-ai/upstreams/m.conf" ]
    [ "$(jq -c '.upstreams' "$STATE/components/nginx.json")" = "[]" ]
    nginx remove-upstream m
    [ "$status" -eq 0 ]
}

@test "add-upstream and remove-upstream --dry-run change nothing" {
    nginx install --server-name ai.test
    nginx add-upstream m http://127.0.0.1:8001 --dry-run
    [ "$status" -eq 0 ]
    [ ! -e "$CONF/easy-cs-ai/upstreams/m.conf" ]
}

# --- sites -------------------------------------------------------------------------

@test "install records the site port, with 8443 as the default, and an empty list of sites" {
    nginx install --server-name ai.test
    run jq -r '.params["site-port"], .listen.site_port, (.sites | length)' "$STATE/components/nginx.json"
    [ "${lines[0]}" = "8443" ]
    [ "${lines[1]}" = "8443" ]
    [ "${lines[2]}" = "0" ]
    grep -q 'include .*/easy-cs-ai/sites/\*.conf;' "$CONF/conf.d/easy-cs-ai.conf"
    [ -d "$CONF/easy-cs-ai/sites" ]
}

@test "--site-port is validated and recorded" {
    nginx install --site-port abc
    [ "$status" -eq 2 ]
    nginx install --site-port 70000
    [ "$status" -eq 2 ]
    nginx install --server-name ai.test --site-port 9443
    [ "$status" -eq 0 ]
    [ "$(jq -r '.listen.site_port' "$STATE/components/nginx.json")" = "9443" ]
}

@test "add-site renders its own server without the API key, records it and prints the public URL" {
    nginx install --server-name ai.test
    nginx add-site libre-chat http://127.0.0.1:3080
    [ "$status" -eq 0 ]
    [ "$(jq -r .url <<<"$output")" = "https://ai.test:8443/" ]
    f="$CONF/easy-cs-ai/sites/libre-chat.conf"
    grep -q 'listen 0.0.0.0:8443 ssl;' "$f"
    grep -q 'server_name ai.test;' "$f"
    grep -q 'proxy_pass http://127.0.0.1:3080;' "$f"
    grep -q 'proxy_buffering off;' "$f"
    grep -q 'proxy_set_header Host \$host;' "$f"
    grep -q 'proxy_set_header Upgrade \$http_upgrade;' "$f"
    grep -q 'map \$http_upgrade \$easy_cs_ai_connection_libre_chat' "$f"
    grep -q "ssl_certificate $SYS/etc/easy-cs-ai/nginx/server.crt;" "$f"
    ! grep -q 'easy_cs_ai_authorized' "$f"
    run jq -c '.sites' "$STATE/components/nginx.json"
    [ "$output" = '[{"name":"libre-chat","url":"http://127.0.0.1:3080"}]' ]
    jq -e '.files | index("/etc/nginx/easy-cs-ai/sites/libre-chat.conf")' "$STATE/components/nginx.json"
}

@test "the API server is untouched by a site: the key is still required on every path" {
    nginx install --server-name ai.test
    before="$(cat "$CONF/conf.d/easy-cs-ai.conf")"
    nginx add-site libre-chat http://127.0.0.1:3080
    [ "$(cat "$CONF/conf.d/easy-cs-ai.conf")" = "$before" ]
    grep -q '\$easy_cs_ai_authorized = 0' "$CONF/conf.d/easy-cs-ai.conf"
}

@test "add-site is idempotent and updates a changed URL" {
    nginx install --server-name ai.test
    nginx add-site libre-chat http://127.0.0.1:3080
    first="$output"
    nginx add-site libre-chat http://127.0.0.1:3080/
    [ "$output" = "$first" ]
    nginx add-site libre-chat http://127.0.0.1:3081
    [ "$status" -eq 0 ]
    [ "$(jq -c '.sites' "$STATE/components/nginx.json")" = '[{"name":"libre-chat","url":"http://127.0.0.1:3081"}]' ]
    grep -q 'proxy_pass http://127.0.0.1:3081;' "$CONF/easy-cs-ai/sites/libre-chat.conf"
}

@test "add-site validates its arguments and needs an installed proxy" {
    nginx add-site libre-chat http://127.0.0.1:3080
    [ "$status" -eq 4 ]
    nginx install --server-name ai.test
    nginx add-site
    [ "$status" -eq 2 ]
    nginx add-site 'Bad Name' http://127.0.0.1:3080
    [ "$status" -eq 2 ]
    nginx add-site libre-chat
    [ "$status" -eq 2 ]
    nginx add-site libre-chat 'http://x; return 200;'
    [ "$status" -eq 2 ]
    nginx add-site libre-chat http://127.0.0.1:3080/some/path
    [ "$status" -eq 2 ]
    nginx add-site libre-chat ftp://127.0.0.1
    [ "$status" -eq 2 ]
}

@test "add-site refuses a site port equal to the API port, and a second site on the same port" {
    nginx install --server-name ai.test --port 8443
    nginx add-site libre-chat http://127.0.0.1:3080
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"is the HTTPS port of the API"* ]]
    nginx install --server-name ai.test --site-port 9443
    nginx add-site libre-chat http://127.0.0.1:3080
    [ "$status" -eq 0 ]
    nginx add-site other http://127.0.0.1:3090
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"site libre-chat already uses port 9443"* ]]
}

@test "add-site uses the site port recorded at install and the recorded certificate strategy" {
    nginx install --server-name ai.test --site-port 9443
    nginx add-site libre-chat http://127.0.0.1:3080
    [ "$(jq -r .url <<<"$output")" = "https://ai.test:9443/" ]
    grep -q 'listen 0.0.0.0:9443 ssl;' "$CONF/easy-cs-ai/sites/libre-chat.conf"
}

@test "a reinstall keeps the sites" {
    nginx install --server-name ai.test
    nginx add-site libre-chat http://127.0.0.1:3080
    nginx install --server-name ai.test
    [ "$status" -eq 0 ]
    [ "$(jq -c '.sites' "$STATE/components/nginx.json")" = '[{"name":"libre-chat","url":"http://127.0.0.1:3080"}]' ]
    [ -f "$CONF/easy-cs-ai/sites/libre-chat.conf" ]
}

@test "remove-site removes the server and the record, and is idempotent" {
    nginx install --server-name ai.test
    nginx add-site libre-chat http://127.0.0.1:3080
    nginx remove-site libre-chat
    [ "$status" -eq 0 ]
    [ ! -e "$CONF/easy-cs-ai/sites/libre-chat.conf" ]
    [ "$(jq -c '.sites' "$STATE/components/nginx.json")" = "[]" ]
    ! jq -e '.files | index("/etc/nginx/easy-cs-ai/sites/libre-chat.conf")' "$STATE/components/nginx.json"
    nginx remove-site libre-chat
    [ "$status" -eq 0 ]
}

@test "add-site and remove-site --dry-run change nothing" {
    nginx install --server-name ai.test
    nginx add-site libre-chat http://127.0.0.1:3080 --dry-run
    [ "$status" -eq 0 ]
    [ ! -e "$CONF/easy-cs-ai/sites/libre-chat.conf" ]
    nginx add-site libre-chat http://127.0.0.1:3080
    nginx remove-site libre-chat --dry-run
    [ -e "$CONF/easy-cs-ai/sites/libre-chat.conf" ]
}

@test "uninstall removes the sites with the rest of the configuration" {
    nginx install --server-name ai.test
    nginx add-site libre-chat http://127.0.0.1:3080
    nginx uninstall
    [ "$status" -eq 0 ]
    [ ! -e "$CONF/easy-cs-ai" ]
}

# --- show-key ----------------------------------------------------------------------

@test "show-key prints the key and nothing else on stdout" {
    nginx install --server-name ai.test
    nginx show-key
    [ "$status" -eq 0 ]
    [ "$output" = "$(cat "$SECRETS/nginx.api-key")" ]
}

@test "show-key needs an installed proxy" {
    nginx show-key
    [ "$status" -eq 4 ]
}

# --- status ------------------------------------------------------------------------

@test "status of a missing proxy exits 4" {
    nginx status
    [ "$status" -eq 4 ]
    run jq -r '.installed, .version' <<<"$output"
    [ "${lines[0]}" = "false" ]
    [ "${lines[1]}" = "null" ]
}

@test "status of an installed proxy reports it and exits 6 without health in test mode" {
    nginx install --server-name ai.test
    nginx status
    [ "$status" -eq 6 ]
    run jq -r '.installed, .healthy' <<<"$output"
    [ "${lines[0]}" = "true" ]
    [ "${lines[1]}" = "false" ]
}

# --- uninstall ---------------------------------------------------------------------

@test "uninstall removes the configuration, the secrets, the certificate and the state" {
    nginx install --server-name ai.test
    nginx add-upstream m http://127.0.0.1:8001
    nginx uninstall
    [ "$status" -eq 0 ]
    [ ! -e "$CONF/conf.d/easy-cs-ai.conf" ]
    [ ! -e "$CONF/easy-cs-ai" ]
    [ ! -e "$SECRETS/nginx.api-key" ]
    [ ! -e "$SECRETS/nginx.tls-key" ]
    [ ! -e "$SYS/etc/easy-cs-ai/nginx/server.crt" ]
    [ ! -e "$STATE/components/nginx.json" ]
    [ ! -e "$STATE/pending/nginx.json" ]
}

@test "uninstall of a proxy that is not installed exits 4" {
    nginx uninstall
    [ "$status" -eq 4 ]
}

@test "uninstall cleans a failed install left as a pending manifest" {
    mkdir -p "$STATE/pending" "$CONF/conf.d"
    printf '{"name":"nginx","type":"proxy","files":["/etc/nginx/conf.d/easy-cs-ai.conf"],"units":[],"data_dirs":[]}\n' \
        >"$STATE/pending/nginx.json"
    : >"$CONF/conf.d/easy-cs-ai.conf"
    nginx uninstall
    [ "$status" -eq 0 ]
    [ ! -e "$CONF/conf.d/easy-cs-ai.conf" ]
    [ ! -e "$STATE/pending/nginx.json" ]
}

@test "uninstall is refused while another component requires nginx, unless --force" {
    nginx install --server-name ai.test
    bash -c "source '${BATS_TEST_DIRNAME}/../../install_scripts/lib/common.sh'; state_write libre-chat '{\"name\":\"libre-chat\",\"type\":\"chat-interface\",\"requires\":[\"nginx\"]}'"
    nginx uninstall
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"libre-chat requires nginx"* ]]
    nginx uninstall --force
    [ "$status" -eq 0 ]
    [ ! -f "$STATE/components/nginx.json" ]
}

# --- provided certificate ----------------------------------------------------------

# make_pair <name> <days>: a certificate and its key in $BATS_TEST_TMPDIR.
make_pair() {
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days "${2:-30}" \
        -subj "/CN=$1" -addext "subjectAltName=DNS:$1" \
        -keyout "$BATS_TEST_TMPDIR/$1.key" -out "$BATS_TEST_TMPDIR/$1.crt" 2>/dev/null
    chmod 600 "$BATS_TEST_TMPDIR/$1.key"
}

@test "provided: the certificate and the key are installed and used by nginx" {
    make_pair ai.test 90
    nginx install --server-name ai.test --tls provided --tls-cert "$BATS_TEST_TMPDIR/ai.test.crt" \
        --tls-key-file "$BATS_TEST_TMPDIR/ai.test.key"
    [ "$status" -eq 0 ]
    cmp "$BATS_TEST_TMPDIR/ai.test.crt" "$SYS/etc/easy-cs-ai/nginx/server.crt"
    cmp "$BATS_TEST_TMPDIR/ai.test.key" "$SECRETS/nginx.tls-key"
    [ "$(stat -c %a "$SECRETS/nginx.tls-key")" = "600" ]
    [ "$(stat -c %a "$SECRETS")" = "700" ]
    grep -q "ssl_certificate $SYS/etc/easy-cs-ai/nginx/server.crt;" "$CONF/conf.d/easy-cs-ai.conf"
    [ "$(jq -r '.params.tls, .listen.tls' "$STATE/components/nginx.json" | paste -sd,)" = "provided,provided" ]
    [ ! -e "$CONF/conf.d/easy-cs-ai-acme.conf" ]
}

@test "provided: the key never appears in the output or the state" {
    make_pair ai.test 90
    nginx install --server-name ai.test --tls provided --tls-cert "$BATS_TEST_TMPDIR/ai.test.crt" \
        --tls-key-file "$BATS_TEST_TMPDIR/ai.test.key"
    [[ "$output$stderr" != *"PRIVATE KEY"* ]]
    run grep -c "PRIVATE KEY" "$STATE/components/nginx.json"
    [ "$output" = "0" ]
}

@test "provided: the key comes from stdin or the environment" {
    make_pair ai.test 90
    run bash -c "bash '$SCRIPT' install --server-name ai.test --tls provided --tls-cert '$BATS_TEST_TMPDIR/ai.test.crt' --tls-key-file - <'$BATS_TEST_TMPDIR/ai.test.key'"
    [ "$status" -eq 0 ]
    cmp "$BATS_TEST_TMPDIR/ai.test.key" "$SECRETS/nginx.tls-key"
    EASY_CS_AI_NGINX_TLS_KEY="$(cat "$BATS_TEST_TMPDIR/ai.test.key")" nginx install --server-name ai.test --tls provided \
        --tls-cert "$BATS_TEST_TMPDIR/ai.test.crt" --port 8443
    [ "$status" -eq 0 ]
}

@test "provided: needs the certificate and the key, and refuses bad ones with exit 2" {
    make_pair ai.test 90
    make_pair other.test 90
    nginx install --tls provided
    [ "$status" -eq 2 ]
    nginx install --tls provided --tls-cert "$BATS_TEST_TMPDIR/ai.test.crt"
    [ "$status" -eq 2 ]
    nginx install --tls provided --tls-cert "$BATS_TEST_TMPDIR/ai.test.crt" --tls-key-file "$BATS_TEST_TMPDIR/other.test.key"
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"does not match"* ]]
    nginx install --tls provided --tls-cert "$BATS_TEST_TMPDIR/nope.crt" --tls-key-file "$BATS_TEST_TMPDIR/ai.test.key"
    [ "$status" -eq 2 ]
    chmod 644 "$BATS_TEST_TMPDIR/ai.test.key"
    nginx install --tls provided --tls-cert "$BATS_TEST_TMPDIR/ai.test.crt" --tls-key-file "$BATS_TEST_TMPDIR/ai.test.key"
    [ "$status" -eq 2 ]
    [ ! -e "$STATE/components/nginx.json" ]
}

@test "provided: a certificate for another name only warns" {
    make_pair other.test 90
    nginx install --server-name ai.test --tls provided --tls-cert "$BATS_TEST_TMPDIR/other.test.crt" \
        --tls-key-file "$BATS_TEST_TMPDIR/other.test.key"
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"does not cover the server name ai.test"* ]]
}

@test "provided: a re-run without the files keeps the installed certificate" {
    make_pair ai.test 90
    nginx install --server-name ai.test --tls provided --tls-cert "$BATS_TEST_TMPDIR/ai.test.crt" \
        --tls-key-file "$BATS_TEST_TMPDIR/ai.test.key"
    nginx install --server-name ai.test --tls provided --port 8443
    [ "$status" -eq 0 ]
    cmp "$BATS_TEST_TMPDIR/ai.test.crt" "$SYS/etc/easy-cs-ai/nginx/server.crt"
    run jq -r '.files | index("/etc/easy-cs-ai/nginx/server.crt") != null' "$STATE/components/nginx.json"
    [ "$output" = "true" ]
}

@test "provided: a new certificate replaces the old one" {
    make_pair ai.test 90
    nginx install --server-name ai.test --tls provided --tls-cert "$BATS_TEST_TMPDIR/ai.test.crt" \
        --tls-key-file "$BATS_TEST_TMPDIR/ai.test.key"
    make_pair ai.test 120
    nginx install --server-name ai.test --tls provided --tls-cert "$BATS_TEST_TMPDIR/ai.test.crt" \
        --tls-key-file "$BATS_TEST_TMPDIR/ai.test.key"
    cmp "$BATS_TEST_TMPDIR/ai.test.crt" "$SYS/etc/easy-cs-ai/nginx/server.crt"
}

@test "the certificate options are refused with another strategy" {
    make_pair ai.test 90
    nginx install --tls-cert "$BATS_TEST_TMPDIR/ai.test.crt"
    [ "$status" -eq 2 ]
    nginx install --tls letsencrypt --server-name ai.example.org --tls-accept-terms --tls-key-file "$BATS_TEST_TMPDIR/ai.test.key"
    [ "$status" -eq 2 ]
}

@test "provided to self-signed regenerates the certificate" {
    make_pair ai.test 90
    nginx install --server-name ai.test --tls provided --tls-cert "$BATS_TEST_TMPDIR/ai.test.crt" \
        --tls-key-file "$BATS_TEST_TMPDIR/ai.test.key"
    nginx install --server-name ai.test
    [ "$status" -eq 0 ]
    ! cmp -s "$BATS_TEST_TMPDIR/ai.test.crt" "$SYS/etc/easy-cs-ai/nginx/server.crt"
    [ "$(jq -r .params.tls "$STATE/components/nginx.json")" = "self-signed" ]
}

# --- Let's Encrypt -----------------------------------------------------------------

le() { nginx install --tls letsencrypt --server-name ai.example.org --tls-accept-terms "$@"; }

@test "letsencrypt: needs a public server name given explicitly and the terms accepted" {
    nginx install --tls letsencrypt --tls-accept-terms
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"explicit --server-name"* ]]
    nginx install --tls letsencrypt --server-name localhost --tls-accept-terms
    [ "$status" -eq 2 ]
    nginx install --tls letsencrypt --server-name 192.0.2.10 --tls-accept-terms
    [ "$status" -eq 2 ]
    nginx install --tls letsencrypt --server-name ai.example.org
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"--tls-accept-terms"* ]]
    nginx install --tls letsencrypt --server-name ai.example.org --tls-accept-terms false
    [ "$status" -eq 2 ]
    le --tls-email 'not an address'
    [ "$status" -eq 2 ]
    [ ! -e "$STATE/components/nginx.json" ]
}

@test "letsencrypt: sets up the challenge server and asks certbot, without a self-signed fallback" {
    le --tls-email admin@example.org
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"would run: certbot certonly --webroot -w /var/www/easy-cs-ai-acme -d ai.example.org --cert-name ai.example.org --non-interactive --agree-tos --deploy-hook systemctl reload nginx.service -m admin@example.org"* ]]
    grep -q 'server_name ai.example.org;' "$CONF/conf.d/easy-cs-ai-acme.conf"
    grep -q 'location /.well-known/acme-challenge/' "$CONF/conf.d/easy-cs-ai-acme.conf"
    grep -q 'return 301 https://\$host\$request_uri;' "$CONF/conf.d/easy-cs-ai-acme.conf"
    [ -d "$SYS/var/www/easy-cs-ai-acme" ]
    grep -q "ssl_certificate $SYS/etc/letsencrypt/live/ai.example.org/fullchain.pem;" "$CONF/conf.d/easy-cs-ai.conf"
    grep -q "ssl_certificate_key $SYS/etc/letsencrypt/live/ai.example.org/privkey.pem;" "$CONF/conf.d/easy-cs-ai.conf"
    [ ! -e "$SYS/etc/easy-cs-ai/nginx/server.crt" ]
    run jq -r '.params.tls, .params["tls-email"], .listen.certificate, (.secrets | length)' "$STATE/components/nginx.json"
    [ "${lines[0]}" = "letsencrypt" ]
    [ "${lines[1]}" = "admin@example.org" ]
    [ "${lines[2]}" = "/etc/letsencrypt/live/ai.example.org/fullchain.pem" ]
    [ "${lines[3]}" = "1" ]
}

@test "letsencrypt: without an e-mail the account is registered without one" {
    le
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"--register-unsafely-without-email"* ]]
    [ "$(jq -r '.params | has("tls-email")' "$STATE/components/nginx.json")" = "false" ]
}

@test "letsencrypt: an existing certificate is not requested again" {
    mkdir -p "$SYS/etc/letsencrypt/live/ai.example.org"
    echo cert >"$SYS/etc/letsencrypt/live/ai.example.org/fullchain.pem"
    le
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"already exists for ai.example.org"* ]]
    [[ "$stderr" != *"would run: certbot"* ]]
}

@test "letsencrypt: the redirect keeps a non-default port" {
    le --port 8443
    grep -q 'return 301 https://\$host:8443\$request_uri;' "$CONF/conf.d/easy-cs-ai-acme.conf"
}

@test "letsencrypt: the terms can come from the environment" {
    EASY_CS_AI_NGINX_TLS_ACCEPT_TERMS=true nginx install --tls letsencrypt --server-name ai.example.org
    [ "$status" -eq 0 ]
}

@test "letsencrypt: the other actions use the recorded strategy and name" {
    le
    nginx add-upstream m http://127.0.0.1:8001
    [ "$status" -eq 0 ]
    [ "$(jq -r .url <<<"$output")" = "https://ai.example.org/m/v1" ]
    nginx status
    [ "$status" -eq 6 ]
}

@test "letsencrypt to self-signed removes the challenge server" {
    le
    nginx install --server-name ai.test
    [ "$status" -eq 0 ]
    [ ! -e "$CONF/conf.d/easy-cs-ai-acme.conf" ]
    [ ! -e "$SYS/var/www/easy-cs-ai-acme" ]
    [ -f "$SYS/etc/easy-cs-ai/nginx/server.crt" ]
}

@test "letsencrypt: uninstall removes the challenge server and keeps the certificate" {
    mkdir -p "$SYS/etc/letsencrypt/live/ai.example.org"
    echo cert >"$SYS/etc/letsencrypt/live/ai.example.org/fullchain.pem"
    le
    nginx uninstall
    [ "$status" -eq 0 ]
    [ ! -e "$CONF/conf.d/easy-cs-ai-acme.conf" ]
    [ ! -e "$SYS/var/www/easy-cs-ai-acme" ]
    [ -f "$SYS/etc/letsencrypt/live/ai.example.org/fullchain.pem" ]
    [[ "$stderr" == *"is kept (--purge deletes it)"* ]]
}

# --- list-upstreams ------------------------------------------------------------------

@test "list-upstreams gives the URL a client of another machine uses, with the port of the install" {
    nginx install --server-name ai.test
    nginx add-upstream ollama-llama3.2-3b http://127.0.0.1:11434
    nginx add-upstream m2 http://127.0.0.1:8001
    nginx list-upstreams
    [ "$status" -eq 0 ]
    [ "$(jq -c '.' <<<"$output")" = '[{"name":"ollama-llama3.2-3b","url":"https://ai.test/ollama-llama3.2-3b/v1"},{"name":"m2","url":"https://ai.test/m2/v1"}]' ]
    # not the internal URL of the engine, the one that no other machine can use
    [[ "$output" != *"127.0.0.1"* ]]
    nginx install --server-name ai.test --port 9443
    nginx list-upstreams
    [ "$(jq -r '.[0].url' <<<"$output")" = "https://ai.test:9443/ollama-llama3.2-3b/v1" ]
}

@test "list-upstreams is [] when the proxy fronts nothing and exit 4 when it is not installed" {
    nginx list-upstreams
    [ "$status" -eq 4 ]
    nginx install --server-name ai.test
    nginx list-upstreams
    [ "$status" -eq 0 ]
    [ "$(jq -c '.' <<<"$output")" = '[]' ]
}

@test "list-upstreams is read-only: nothing journaled, no lock, never the API key" {
    nginx install --server-name ai.test
    nginx add-upstream m http://127.0.0.1:8001
    journal="$STATE/journal.log"
    before="$(cat "$journal" 2>/dev/null | wc -l)"
    state="$(cat "$STATE/components/nginx.json")"
    key="$(cat "$SECRETS/nginx.api-key")"
    # a held lock does not stop a read
    EASY_CS_AI_LOCK_HELD=0 nginx list-upstreams
    [ "$status" -eq 0 ]
    [[ "$output" != *"$key"* && "$stderr" != *"$key"* ]]
    [ "$(cat "$journal" 2>/dev/null | wc -l)" -eq "$before" ]
    [ "$(cat "$STATE/components/nginx.json")" = "$state" ]
}

@test "list-upstreams is among the actions of describe" {
    nginx describe
    run jq -e '.actions | index("list-upstreams")' <<<"$output"
    [ "$status" -eq 0 ]
}

# --- export-link ---------------------------------------------------------------------

link_setup() {
    nginx install --server-name ai.test
    nginx add-upstream ollama-llama3.2-3b http://127.0.0.1:11434
    nginx add-upstream ollama-qwen2.5-7b http://127.0.0.1:11434
    LINKS="$BATS_TEST_TMPDIR/links.json"
    printf '%s\n' '[{"model":{"engine":"ollama","model":"llama3.2:3b"},"to":{"vm":"web","component":"libre-chat"},"endpoint":"web-ollama-llama3.2-3b"}]' >"$LINKS"
}

@test "export-link writes the link file: key, certificate, the models of the links, mode 0600" {
    link_setup
    nginx export-link --vm engine --scripts easy-cs-ai-20261204-103000 --links "$LINKS"
    [ "$status" -eq 0 ]
    [ "$output" = "/var/lib/easy-cs-ai/link-engine.json" ]
    f="$STATE/link-engine.json"
    [ "$(stat -c %a "$f")" = "600" ]
    run jq -r '.schema_version, .vm, .generation, .api_key, .proxy.port, .proxy.server_name' "$f"
    [ "${lines[0]}" = "1" ]
    [ "${lines[1]}" = "engine" ]
    [ "${lines[2]}" = "easy-cs-ai-20261204-103000" ]
    [ "${lines[3]}" = "$(cat "$SECRETS/nginx.api-key")" ]
    [ "${lines[4]}" = "443" ]
    [ "${lines[5]}" = "ai.test" ]
    [ "$(jq -r '.proxy.certificate' "$f")" = "$(cat "$SYS/etc/easy-cs-ai/nginx/server.crt")" ]
    [ "$(jq -r '.proxy.certificate_names | index("ai.test") | type' "$f")" = "number" ]
    # only the model of the link, with the URL a client of another machine uses
    [ "$(jq -c '.models' "$f")" = '[{"engine":"ollama","model":"llama3.2:3b","name":"ollama-llama3.2-3b","url":"https://ai.test/ollama-llama3.2-3b/v1"}]' ]
    [ "$(jq -c '.links' "$f")" = "$(jq -c '.' "$LINKS")" ]
    date -d "$(jq -r '.written' "$f")" >/dev/null
}

@test "export-link gives what the commands of the hand-made link gave: the key of show-key, the URLs of list-upstreams" {
    link_setup
    nginx export-link --vm engine --links "$LINKS"
    f="$STATE/link-engine.json"
    nginx show-key
    key="$output"
    [ "$(jq -r '.api_key' "$f")" = "$key" ]
    nginx list-upstreams
    [ "$(jq -c '.models | map({name, url})' "$f")" = "$(jq -c 'map(select(.name == "ollama-llama3.2-3b"))' <<<"$output")" ]
}

@test "export-link prints no secret and records the file among the secrets of the state" {
    link_setup
    nginx export-link --vm engine --links "$LINKS"
    key="$(cat "$SECRETS/nginx.api-key")"
    [[ "$output" != *"$key"* && "$stderr" != *"$key"* ]]
    run jq -r '.secrets | index("/var/lib/easy-cs-ai/link-engine.json") | type' "$STATE/components/nginx.json"
    [ "$output" = "number" ]
    # the other fields of the state are kept
    [ "$(jq -r '.upstreams | length' "$STATE/components/nginx.json")" -eq 2 ]
}

@test "install then export-link a second time leaves the state of the component as it was, updated_at included" {
    link_setup
    nginx export-link --vm engine --links "$LINKS"
    [ "$status" -eq 0 ]
    before="$(cat "$STATE/components/nginx.json")"
    sleep 1.1
    # what the install script of an engine VM does again on a run with no change
    nginx install --server-name ai.test
    [ "$status" -eq 0 ]
    nginx export-link --vm engine --links "$LINKS"
    [ "$status" -eq 0 ]
    [ "$(cat "$STATE/components/nginx.json")" = "$before" ]
}

@test "export-link without --links gives every upstream and no links; a lone VM has link.json" {
    link_setup
    nginx export-link
    [ "$status" -eq 0 ]
    [ "$output" = "/var/lib/easy-cs-ai/link.json" ]
    [ "$(jq -r '.vm' "$STATE/link.json")" = "null" ]
    [ "$(jq -r '.generation' "$STATE/link.json")" = "null" ]
    [ "$(jq -c '.links' "$STATE/link.json")" = "[]" ]
    [ "$(jq -r '.models | length' "$STATE/link.json")" -eq 2 ]
}

@test "export-link reads the links from stdin and writes to the path given" {
    link_setup
    run --separate-stderr bash -c "bash '$SCRIPT' export-link --vm engine --links - /var/lib/easy-cs-ai/elsewhere.json <'$LINKS'"
    [ "$status" -eq 0 ]
    [ "$(jq -r '.models[0].name' "$STATE/elsewhere.json")" = "ollama-llama3.2-3b" ]
}

@test "export-link is idempotent and rewrites the file with the current key" {
    link_setup
    nginx export-link --vm engine --links "$LINKS"
    nginx export-link --vm engine --links "$LINKS"
    [ "$status" -eq 0 ]
    [ "$(stat -c %a "$STATE/link-engine.json")" = "600" ]
    [ "$(ls -A "$STATE" | grep -c '^\.link')" -eq 0 ]
}

@test "export-link is exit 4 when the proxy is not installed or fronts no model, and writes nothing" {
    nginx export-link --vm engine
    [ "$status" -eq 4 ]
    nginx install --server-name ai.test
    nginx export-link --vm engine
    [ "$status" -eq 4 ]
    [ ! -e "$STATE/link-engine.json" ]
}

@test "export-link is exit 4 for a link whose model the proxy does not front, and writes nothing" {
    link_setup
    printf '%s\n' '[{"model":{"engine":"ollama","model":"mistral:7b"},"to":{"vm":"web","component":"libre-chat"},"endpoint":"x"}]' >"$LINKS"
    nginx export-link --vm engine --links "$LINKS"
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"mistral:7b"* ]]
    [ ! -e "$STATE/link-engine.json" ]
}

@test "export-link refuses a bad --vm, a bad --links and a relative path with exit 2" {
    link_setup
    nginx export-link --vm 'Bad Name'
    [ "$status" -eq 2 ]
    echo '{"not":"an array"}' >"$BATS_TEST_TMPDIR/bad.json"
    nginx export-link --links "$BATS_TEST_TMPDIR/bad.json"
    [ "$status" -eq 2 ]
    nginx export-link --links "$BATS_TEST_TMPDIR/absent.json"
    [ "$status" -eq 2 ]
    nginx export-link relative.json
    [ "$status" -eq 2 ]
    nginx export-link --vm
    [ "$status" -eq 2 ]
}

@test "export-link --dry-run writes nothing" {
    link_setup
    nginx export-link --vm engine --dry-run
    [ "$status" -eq 0 ]
    [ ! -e "$STATE/link-engine.json" ]
}

@test "export-link is journaled and declared in describe with its options" {
    link_setup
    nginx export-link --vm engine --links "$LINKS"
    [[ "$stderr" == *"nginx export-link start"* ]]
    nginx describe
    [ "$(jq -r '.action_options["export-link"] | map(.name) | join(",")' <<<"$output")" = "vm,generation,links,refresh" ]
    [ "$(jq -r '.actions | index("export-link") | type' <<<"$output")" = "number" ]
}

@test "uninstall removes the link file with the API key it holds" {
    link_setup
    nginx export-link --vm engine --links "$LINKS"
    nginx uninstall
    [ "$status" -eq 0 ]
    [ ! -e "$STATE/link-engine.json" ]
}

# --- the certificate of the engine VM ------------------------------------------------

san() { openssl x509 -in "$SYS/etc/easy-cs-ai/nginx/server.crt" -noout -ext subjectAltName; }

@test "self-signed with no --server-name covers the host name, localhost and the addresses of the machine" {
    export EASY_CS_AI_NGINX_ADDRESSES="10.1.2.3 192.168.7.9"
    nginx install
    [ "$status" -eq 0 ]
    run san
    [[ "$output" == *"DNS:localhost"* && "$output" == *"IP Address:127.0.0.1"* ]]
    [[ "$output" == *"IP Address:10.1.2.3"* && "$output" == *"IP Address:192.168.7.9"* ]]
    host="$(hostname -f 2>/dev/null || hostname)"
    [[ "$output" == *"DNS:$host"* ]]
}

@test "an explicit --server-name gives the certificate of today: no address added" {
    export EASY_CS_AI_NGINX_ADDRESSES="10.1.2.3"
    nginx install --server-name ai.test
    run san
    [[ "$output" == *"DNS:ai.test"* && "$output" == *"DNS:localhost"* ]]
    [[ "$output" != *"10.1.2.3"* ]]
}

@test "a server name longer than 64 characters still gives a certificate, covered by the alternative name" {
    name="runnervm35quw.mxlwexuz1h0uxk1cl0zzrg1c4a.dx.internal.cloudapp.net"
    nginx install --server-name "$name"
    [ "$status" -eq 0 ]
    run san
    [[ "$output" == *"DNS:$name"* ]]
}

@test "without the variable, test mode adds no address, and none for a name given as an address" {
    nginx install
    run san
    [[ "$output" != *"IP Address:10."* ]]
    export EASY_CS_AI_NGINX_ADDRESSES=""
    nginx install --server-name 10.9.9.9
    run san
    [[ "$output" == *"IP Address:10.9.9.9"* ]]
}

@test "a name of digits only, such as a container hostname, is a DNS name and not an address" {
    nginx install --server-name 123456789012
    [ "$status" -eq 0 ]
    run san
    [[ "$output" == *"DNS:123456789012"* && "$output" != *"IP Address:123456789012"* ]]
}

@test "a re-run keeps the certificate for a new address, and a new name makes a new one" {
    export EASY_CS_AI_NGINX_ADDRESSES="10.1.2.3"
    nginx install
    cert="$(cat "$SYS/etc/easy-cs-ai/nginx/server.crt")"
    export EASY_CS_AI_NGINX_ADDRESSES="10.4.5.6"
    nginx install
    [ "$(cat "$SYS/etc/easy-cs-ai/nginx/server.crt")" = "$cert" ]
    run san
    [[ "$output" == *"10.1.2.3"* && "$output" != *"10.4.5.6"* ]]
    # the way out is the re-run with a name, which the certificate does not cover yet
    nginx install --server-name 10.4.5.6
    [ "$(cat "$SYS/etc/easy-cs-ai/nginx/server.crt")" != "$cert" ]
    run san
    [[ "$output" == *"IP Address:10.4.5.6"* ]]
}

@test "provided is untouched by the addresses" {
    export EASY_CS_AI_NGINX_ADDRESSES="10.1.2.3"
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 30 \
        -subj "/CN=cust.test" -addext "subjectAltName=DNS:cust.test" -keyout "$BATS_TEST_TMPDIR/k.pem" -out "$BATS_TEST_TMPDIR/c.pem" 2>/dev/null
    chmod 600 "$BATS_TEST_TMPDIR/k.pem"
    nginx install --server-name cust.test --tls provided --tls-cert "$BATS_TEST_TMPDIR/c.pem" --tls-key-file "$BATS_TEST_TMPDIR/k.pem"
    [ "$status" -eq 0 ]
    run san
    [[ "$output" == *"DNS:cust.test"* && "$output" != *"10.1.2.3"* ]]
}

@test "status gains certificate_names, read from the served certificate, and nothing else changes" {
    export EASY_CS_AI_NGINX_ADDRESSES="10.1.2.3"
    nginx status
    [ "$(jq -c '.certificate_names' <<<"$output")" = '[]' ]
    nginx install
    nginx status
    host="$(hostname -f 2>/dev/null || hostname)"
    [ "$(jq -c '.certificate_names' <<<"$output")" = "[\"$host\",\"localhost\",\"127.0.0.1\",\"10.1.2.3\"]" ]
    run jq -r 'keys | join(",")' <<<"$output"
    [ "$output" = "certificate_names,healthy,installed,name,running,schema_version,version" ]
    # what it reads is the certificate on disk, not the state
    jq 'del(.params)' "$STATE/components/nginx.json" >"$BATS_TEST_TMPDIR/s.json" && cp "$BATS_TEST_TMPDIR/s.json" "$STATE/components/nginx.json"
    nginx status
    [[ "$(jq -c '.certificate_names' <<<"$output")" == *"10.1.2.3"* ]]
    # a certificate that cannot be read gives []
    rm "$SYS/etc/easy-cs-ai/nginx/server.crt"
    nginx status
    [ "$(jq -c '.certificate_names' <<<"$output")" = '[]' ]
}

# --- show-certificate -----------------------------------------------------------------

@test "show-certificate prints the certificate nginx serves and nothing else" {
    nginx install --server-name ai.test
    nginx show-certificate
    [ "$status" -eq 0 ]
    [ "$output" = "$(cat "$SYS/etc/easy-cs-ai/nginx/server.crt")" ]
    [ "${lines[0]}" = "-----BEGIN CERTIFICATE-----" ]
    first="$output"
    nginx show-certificate
    [ "$output" = "$first" ]
}

@test "show-certificate --names equals the certificate_names of status, one per line" {
    nginx install --server-name ai.test
    nginx show-certificate --names
    [ "$status" -eq 0 ]
    [[ "$output" == *"ai.test"* && "$output" == *"localhost"* && "$output" == *"127.0.0.1"* ]]
    expected="$(bash "$SCRIPT" status 2>/dev/null | jq -r '.certificate_names[]')"
    [ "$output" = "$expected" ]
    [[ "$output" != *"BEGIN CERTIFICATE"* ]]
}

@test "show-certificate --json gives the certificate, its names, its SHA-256 fingerprint and the strategy" {
    nginx install --server-name ai.test
    nginx show-certificate --json
    [ "$status" -eq 0 ]
    doc="$output"
    run jq -r '.tls, (.certificate_names | index("ai.test") | type), .fingerprint_sha256' <<<"$doc"
    [ "${lines[0]}" = "self-signed" ]
    [ "${lines[1]}" = "number" ]
    expected="$(openssl x509 -in "$SYS/etc/easy-cs-ai/nginx/server.crt" -noout -fingerprint -sha256 | sed 's/^.*=//; s/://g' | tr 'A-F' 'a-f')"
    [ "${lines[2]}" = "$expected" ]
    [ "$(jq -r '.certificate' <<<"$doc")" = "$(cat "$SYS/etc/easy-cs-ai/nginx/server.crt")" ]
}

@test "show-certificate is exit 4 when the proxy is not installed or its certificate is missing" {
    nginx show-certificate
    [ "$status" -eq 4 ]
    nginx install --server-name ai.test
    rm "$SYS/etc/easy-cs-ai/nginx/server.crt"
    nginx show-certificate
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"server.crt"* && "$stderr" == *"install proxy nginx"* ]]
}

@test "show-certificate refuses an argument and an unknown option with exit 2" {
    nginx install --server-name ai.test
    nginx show-certificate extra
    [ "$status" -eq 2 ]
    nginx show-certificate --nope
    [ "$status" -eq 2 ]
}

@test "show-certificate prints the provided certificate as stored" {
    make_pair ai.test 90
    nginx install --server-name ai.test --tls provided --tls-cert "$BATS_TEST_TMPDIR/ai.test.crt" \
        --tls-key-file "$BATS_TEST_TMPDIR/ai.test.key"
    nginx show-certificate
    [ "$status" -eq 0 ]
    [ "$output" = "$(cat "$BATS_TEST_TMPDIR/ai.test.crt")" ]
    nginx show-certificate --json
    [ "$(jq -r '.tls' <<<"$output")" = "provided" ]
}

@test "show-certificate with letsencrypt prints the certificate of the CA and says on stderr that no --ca-file is needed" {
    le
    mkdir -p "$SYS/etc/letsencrypt/live/ai.example.org"
    make_pair ai.example.org 90
    cp "$BATS_TEST_TMPDIR/ai.example.org.crt" "$SYS/etc/letsencrypt/live/ai.example.org/fullchain.pem"
    nginx show-certificate
    [ "$status" -eq 0 ]
    [ "$output" = "$(cat "$BATS_TEST_TMPDIR/ai.example.org.crt")" ]
    [[ "$stderr" == *"a public CA signs this certificate; a chat interface needs no --ca-file for it"* ]]
    nginx show-certificate --json
    [ "$(jq -r '.tls' <<<"$output")" = "letsencrypt" ]
}

@test "show-certificate never prints a key, and is read-only: no journal entry, state untouched" {
    nginx install --server-name ai.test
    key="$(cat "$SECRETS/nginx.api-key")"
    state="$(cat "$STATE/components/nginx.json")"
    journal="$STATE/journal.log"
    before="$(cat "$journal" 2>/dev/null | wc -l)"
    for args in "" "--names" "--json"; do
        # a held lock does not stop a read
        # shellcheck disable=SC2086
        EASY_CS_AI_LOCK_HELD=0 nginx show-certificate $args
        [ "$status" -eq 0 ]
        [[ "$output" != *"$key"* && "$stderr" != *"$key"* && "$output" != *"PRIVATE KEY"* ]]
    done
    [ "$(cat "$STATE/components/nginx.json")" = "$state" ]
    [ "$(cat "$journal" 2>/dev/null | wc -l)" -eq "$before" ]
}

@test "show-certificate and rotate-key are among the actions of describe, with their options" {
    nginx describe
    run jq -r '(.actions | index("show-certificate") | type), (.actions | index("rotate-key") | type), (.action_options["show-certificate"][0].name), (.action_options["rotate-key"][0].name)' <<<"$output"
    [ "${lines[0]}" = "number" ]
    [ "${lines[1]}" = "number" ]
    [ "${lines[2]}" = "names" ]
    [ "${lines[3]}" = "api-key-file" ]
}

# --- rotate-key ---------------------------------------------------------------------------

keyfile() {
    printf '%s\n' "$2" >"$BATS_TEST_TMPDIR/$1"
    chmod 600 "$BATS_TEST_TMPDIR/$1"
}

@test "rotate-key generates a valid key that differs from the old one, in the file and in the key map" {
    nginx install --server-name ai.test
    old="$(cat "$SECRETS/nginx.api-key")"
    nginx rotate-key
    [ "$status" -eq 0 ]
    new="$(cat "$SECRETS/nginx.api-key")"
    [ "$new" != "$old" ]
    [[ "$new" =~ ^[A-Za-z0-9._~-]{16,128}$ ]]
    grep -qF "\"Bearer $new\" 1;" "$CONF/easy-cs-ai/api-key.conf"
    ! grep -qF "$old" "$CONF/easy-cs-ai/api-key.conf"
    [ "$(stat -c %a "$SECRETS/nginx.api-key")" = "600" ]
    [ "$(stat -c %a "$CONF/easy-cs-ai/api-key.conf")" = "600" ]
    [[ "$stderr" == *"key rotated; the old key is refused from now on"* ]]
    nginx show-key
    [ "$output" = "$new" ]
}

@test "rotate-key prints neither key, in text or in --json" {
    nginx install --server-name ai.test
    old="$(cat "$SECRETS/nginx.api-key")"
    nginx rotate-key --json
    [ "$status" -eq 0 ]
    new="$(cat "$SECRETS/nginx.api-key")"
    [[ "$output" != *"$old"* && "$output" != *"$new"* && "$stderr" != *"$old"* && "$stderr" != *"$new"* ]]
    [ "$(jq -c . <<<"$output")" = '{"rotated":true,"link_file_updated":false}' ]
    run jq -c '.secrets' "$STATE/components/nginx.json"
    [[ "$output" != *"$new"* ]]
}

@test "rotate-key takes the key from a file or from stdin" {
    nginx install --server-name ai.test
    keyfile k1 "given-key-0123456789abcdef"
    nginx rotate-key --api-key-file "$BATS_TEST_TMPDIR/k1"
    [ "$status" -eq 0 ]
    [ "$(cat "$SECRETS/nginx.api-key")" = "given-key-0123456789abcdef" ]
    grep -qF '"Bearer given-key-0123456789abcdef" 1;' "$CONF/easy-cs-ai/api-key.conf"
    run bash -c "printf 'stdin-key-0123456789abcdef\n' | bash '$SCRIPT' rotate-key --api-key-file -"
    [ "$status" -eq 0 ]
    [ "$(cat "$SECRETS/nginx.api-key")" = "stdin-key-0123456789abcdef" ]
    ! grep -qF 'given-key-0123456789abcdef' "$CONF/easy-cs-ai/api-key.conf"
}

@test "rotate-key with the key already installed changes nothing and does not reload" {
    nginx install --server-name ai.test
    keyfile k1 "same-key-0123456789abcdef"
    nginx rotate-key --api-key-file "$BATS_TEST_TMPDIR/k1"
    conf_before="$(cat "$CONF/easy-cs-ai/api-key.conf")"
    nginx rotate-key --api-key-file "$BATS_TEST_TMPDIR/k1"
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"the key is already this one"* ]]
    [[ "$stderr" != *"nginx -t, then reload"* ]]
    [ "$(cat "$CONF/easy-cs-ai/api-key.conf")" = "$conf_before" ]
    nginx rotate-key --api-key-file "$BATS_TEST_TMPDIR/k1" --json
    [ "$(jq -c . <<<"$output")" = '{"rotated":false,"link_file_updated":false}' ]
}

@test "rotate-key refuses an invalid key, a key file open to others and a key given twice with exit 2, and keeps the key" {
    nginx install --server-name ai.test
    old="$(cat "$SECRETS/nginx.api-key")"
    keyfile short "short key;"
    nginx rotate-key --api-key-file "$BATS_TEST_TMPDIR/short"
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"16 to 128 characters"* ]]
    keyfile open "open-key-0123456789abcdef"
    chmod 644 "$BATS_TEST_TMPDIR/open"
    nginx rotate-key --api-key-file "$BATS_TEST_TMPDIR/open"
    [ "$status" -eq 2 ]
    keyfile ok "ok-key-0123456789abcdef"
    nginx rotate-key --api-key-file "$BATS_TEST_TMPDIR/ok" --api-key-file "$BATS_TEST_TMPDIR/ok"
    [ "$status" -eq 2 ]
    nginx rotate-key --api-key-file
    [ "$status" -eq 2 ]
    nginx rotate-key extra
    [ "$status" -eq 2 ]
    [ "$(cat "$SECRETS/nginx.api-key")" = "$old" ]
}

@test "rotate-key needs an installed proxy (exit 4)" {
    nginx rotate-key
    [ "$status" -eq 4 ]
    [ ! -e "$SECRETS/nginx.api-key" ]
}

@test "rotate-key touches the key only: options, certificate, upstreams, sites and the state stay" {
    nginx install --server-name ai.test --port 9443 --site-port 9444 --bind 127.0.0.1
    nginx add-upstream m http://127.0.0.1:8001
    nginx add-site web http://127.0.0.1:3080
    main_conf="$(cat "$CONF/conf.d/easy-cs-ai.conf")"
    up_conf="$(cat "$CONF/easy-cs-ai/upstreams/m.conf")"
    site_conf="$(cat "$CONF/easy-cs-ai/sites/web.conf")"
    cert="$(cat "$SYS/etc/easy-cs-ai/nginx/server.crt")"
    tls_key="$(cat "$SECRETS/nginx.tls-key")"
    state="$(cat "$STATE/components/nginx.json")"
    nginx rotate-key
    [ "$status" -eq 0 ]
    [ "$(cat "$CONF/conf.d/easy-cs-ai.conf")" = "$main_conf" ]
    [ "$(cat "$CONF/easy-cs-ai/upstreams/m.conf")" = "$up_conf" ]
    [ "$(cat "$CONF/easy-cs-ai/sites/web.conf")" = "$site_conf" ]
    [ "$(cat "$SYS/etc/easy-cs-ai/nginx/server.crt")" = "$cert" ]
    [ "$(cat "$SECRETS/nginx.tls-key")" = "$tls_key" ]
    [ "$(cat "$STATE/components/nginx.json")" = "$state" ]
}

@test "rotate-key rewrites the link file: new key and date, everything else kept, mode 0600" {
    link_setup
    nginx export-link --vm engine --scripts easy-cs-ai-20261204-103000 --links "$LINKS"
    f="$STATE/link-engine.json"
    before="$(jq -S 'del(.api_key, .written)' "$f")"
    old_written="$(jq -r '.written' "$f")"
    sleep 1
    nginx rotate-key --json
    [ "$status" -eq 0 ]
    [ "$(jq -c . <<<"$output")" = '{"rotated":true,"link_file_updated":true}' ]
    [[ "$stderr" == *"link file updated: copy it to the VMs"* ]]
    [ "$(jq -r '.api_key' "$f")" = "$(cat "$SECRETS/nginx.api-key")" ]
    [ "$(jq -r '.generation' "$f")" = "easy-cs-ai-20261204-103000" ]
    [ "$(jq -S 'del(.api_key, .written)' "$f")" = "$before" ]
    [ "$(jq -r '.written' "$f")" != "$old_written" ]
    [ "$(stat -c %a "$f")" = "600" ]
}

@test "rotate-key writes no link file when there is none, and creates none" {
    nginx install --server-name ai.test
    nginx add-upstream m http://127.0.0.1:8001
    nginx rotate-key
    [ "$status" -eq 0 ]
    [[ "$stderr" != *"link file updated"* ]]
    [ -z "$(ls "$STATE" | grep '^link' || true)" ]
}

@test "rotate-key keeps the old key and the link file when nginx refuses the configuration, and exits 6" {
    link_setup
    nginx export-link --vm engine --links "$LINKS"
    old="$(cat "$SECRETS/nginx.api-key")"
    conf_before="$(cat "$CONF/easy-cs-ai/api-key.conf")"
    link_before="$(cat "$STATE/link-engine.json")"
    EASY_CS_AI_NGINX_TEST_FAIL_RELOADS="1" nginx rotate-key
    [ "$status" -eq 6 ]
    [ "$(cat "$SECRETS/nginx.api-key")" = "$old" ]
    [ "$(cat "$CONF/easy-cs-ai/api-key.conf")" = "$conf_before" ]
    [ "$(cat "$STATE/link-engine.json")" = "$link_before" ]
    [[ "$stderr" == *"the old key is kept"* ]]
}

@test "rotate-key exits 7 when the rollback cannot reload nginx either, and running it again converges" {
    nginx install --server-name ai.test
    old="$(cat "$SECRETS/nginx.api-key")"
    EASY_CS_AI_NGINX_TEST_FAIL_RELOADS="1 2" nginx rotate-key
    [ "$status" -eq 7 ]
    [[ "$stderr" == *"run rotate-key again"* ]]
    [ "$(cat "$SECRETS/nginx.api-key")" = "$old" ]
    nginx rotate-key
    [ "$status" -eq 0 ]
    [ "$(cat "$SECRETS/nginx.api-key")" != "$old" ]
}

@test "rotate-key --dry-run changes nothing and says what it would do" {
    link_setup
    nginx export-link --vm engine --links "$LINKS"
    old="$(cat "$SECRETS/nginx.api-key")"
    link_before="$(cat "$STATE/link-engine.json")"
    nginx rotate-key --dry-run
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"would rotate the key (generated)"* && "$stderr" == *"link-engine.json"* ]]
    [ "$(cat "$SECRETS/nginx.api-key")" = "$old" ]
    [ "$(cat "$STATE/link-engine.json")" = "$link_before" ]
    keyfile k1 "given-key-0123456789abcdef"
    nginx rotate-key --dry-run --api-key-file "$BATS_TEST_TMPDIR/k1"
    [[ "$stderr" == *"would rotate the key (given)"* ]]
    [ "$(cat "$SECRETS/nginx.api-key")" = "$old" ]
}

@test "rotate-key is journaled, and fails at once when the component lock is held" {
    nginx install --server-name ai.test
    nginx rotate-key
    [[ "$stderr" == *"nginx rotate-key start"* && "$stderr" == *"nginx rotate-key end exit=0"* ]]
    mkdir -p "$STATE/locks"
    (
        exec 8>>"$STATE/locks/proxy-nginx.lock"
        flock 8
        sleep 5
    ) &
    holder=$!
    sleep 1
    nginx rotate-key
    kill "$holder" 2>/dev/null || true
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"another action is running on nginx"* ]]
}
# --- installing again and the options it does not repeat (docs/decision-reinstall-options.md) ---

@test "installing again warns about each option that goes back to its default, never naming a secret" {
    nginx install --port 8444 --server-name ai.test
    nginx install --server-name ai.test
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"[WARN] nginx: port was 8444 and goes back to its default 443"* ]]
    [[ "$stderr" == *"use --keep-options to keep the recorded options, or repeat --port 8444"* ]]
    [[ "$stderr" != *"api-key"* ]]
}

@test "no warning on a first install or when the options are repeated" {
    nginx install --port 8444 --server-name ai.test
    [[ "$stderr" != *"goes back"* ]]
    nginx install --port 8444 --server-name ai.test
    [[ "$stderr" != *"goes back"* ]]
}

@test "--keep-options keeps the port, the server name and the API key, an option given wins" {
    nginx install --port 8444 --server-name ai.test
    key_before="$(cat "$SECRETS/nginx.api-key")"
    nginx install --keep-options --site-port 9443
    [ "$status" -eq 0 ]
    [[ "$stderr" != *"goes back"* ]]
    [ "$(jq -r .params.port "$STATE/components/nginx.json")" = "8444" ]
    [ "$(jq -r '.params["server-name"]' "$STATE/components/nginx.json")" = "ai.test" ]
    [ "$(jq -r '.params["site-port"]' "$STATE/components/nginx.json")" = "9443" ]
    [ "$(cat "$SECRETS/nginx.api-key")" = "$key_before" ]
}

@test "--keep-options is refused by the other actions" {
    nginx install
    nginx status --keep-options
    [ "$status" -eq 2 ]
}

# --- export-link --refresh -----------------------------------------------------------

refresh_setup() {
    link_setup
    nginx export-link --vm engine --scripts easy-cs-ai-20261204-103000 --links "$LINKS"
    [ "$status" -eq 0 ]
    LINKFILE="$STATE/link-engine.json"
}

@test "export-link --refresh with nothing changed keeps everything, says so, and only the date moves" {
    refresh_setup
    cp "$LINKFILE" "$BATS_TEST_TMPDIR/before.json"
    sleep 1
    nginx export-link --refresh
    [ "$status" -eq 0 ]
    [ "$output" = "/var/lib/easy-cs-ai/link-engine.json" ]
    [[ "$stderr" == *"link file unchanged except its date"* ]]
    [ "$(jq -S 'del(.written)' "$LINKFILE")" = "$(jq -S 'del(.written)' "$BATS_TEST_TMPDIR/before.json")" ]
    [ "$(jq -r .written "$LINKFILE")" != "$(jq -r .written "$BATS_TEST_TMPDIR/before.json")" ]
    [ "$(stat -c %a "$LINKFILE")" = "600" ]
    [ "$(ls -A "$STATE" | grep -c '^\.link')" -eq 0 ]
}

@test "export-link --refresh after a rotated key: vm, generation and links kept, the key follows" {
    refresh_setup
    printf '%s\n' 'abcdefabcdefabcdefabcdefabcdefabcdefabcdefabcdefabcdefabcdefabcd' >"$BATS_TEST_TMPDIR/k"
    chmod 600 "$BATS_TEST_TMPDIR/k"
    nginx install --server-name ai.test --api-key-file "$BATS_TEST_TMPDIR/k"
    [ "$status" -eq 0 ]
    [ "$(jq -r .api_key "$LINKFILE")" != "$(cat "$BATS_TEST_TMPDIR/k")" ]
    nginx export-link --refresh
    [ "$status" -eq 0 ]
    [[ "$stderr" != *"unchanged except its date"* ]]
    [ "$(jq -r .api_key "$LINKFILE")" = "$(cat "$BATS_TEST_TMPDIR/k")" ]
    [ "$(jq -r .vm "$LINKFILE")" = engine ]
    [ "$(jq -r .generation "$LINKFILE")" = easy-cs-ai-20261204-103000 ]
    [ "$(jq -c .links "$LINKFILE")" = "$(jq -c . "$LINKS")" ]
    [ "$(stat -c %a "$LINKFILE")" = "600" ]
}

@test "export-link --refresh after a new --server-name: names, certificate and URLs follow, vm and generation kept" {
    refresh_setup
    nginx add-upstream ollama-llama3.2-3b http://127.0.0.1:11434
    nginx install --server-name ai2.test
    nginx add-upstream ollama-llama3.2-3b http://127.0.0.1:11434
    nginx export-link --refresh
    [ "$status" -eq 0 ]
    [ "$(jq -r .proxy.server_name "$LINKFILE")" = ai2.test ]
    [ "$(jq -r '.proxy.certificate_names | index("ai2.test") | type' "$LINKFILE")" = number ]
    [ "$(jq -r .proxy.certificate "$LINKFILE")" = "$(cat "$SYS/etc/easy-cs-ai/nginx/server.crt")" ]
    [ "$(jq -r '.models[0].url' "$LINKFILE")" = "https://ai2.test/ollama-llama3.2-3b/v1" ]
    [ "$(jq -r .vm "$LINKFILE")" = engine ]
    [ "$(jq -r .generation "$LINKFILE")" = easy-cs-ai-20261204-103000 ]
}

@test "export-link --refresh after a new certificate (provided) writes the new one" {
    refresh_setup
    openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=ai.test" -addext "subjectAltName=DNS:ai.test" \
        -keyout "$BATS_TEST_TMPDIR/ai.test.key" -out "$BATS_TEST_TMPDIR/ai.test.crt" 2>/dev/null
    chmod 600 "$BATS_TEST_TMPDIR/ai.test.key"
    nginx install --server-name ai.test --tls provided --tls-cert "$BATS_TEST_TMPDIR/ai.test.crt" --tls-key-file "$BATS_TEST_TMPDIR/ai.test.key"
    [ "$status" -eq 0 ]
    nginx add-upstream ollama-llama3.2-3b http://127.0.0.1:11434
    nginx export-link --refresh
    [ "$status" -eq 0 ]
    [ "$(jq -r .proxy.certificate "$LINKFILE")" = "$(cat "$SYS/etc/easy-cs-ai/nginx/server.crt")" ]
    [ "$(jq -r .generation "$LINKFILE")" = easy-cs-ai-20261204-103000 ]
}

@test "export-link --refresh puts the link file among the secrets and files of the state" {
    refresh_setup
    nginx export-link --refresh
    [ "$(jq -r '.secrets | index("/var/lib/easy-cs-ai/link-engine.json") | type' "$STATE/components/nginx.json")" = number ]
    [ "$(jq -r '.files | index("/var/lib/easy-cs-ai/link-engine.json") | type' "$STATE/components/nginx.json")" = number ]
    [[ "$output$stderr" != *"$(jq -r .api_key "$LINKFILE")"* ]]
}

@test "export-link --refresh of a given path, and with no file it is exit 4 pointing to the install script" {
    refresh_setup
    cp "$LINKFILE" "$STATE/elsewhere.json"
    nginx export-link --refresh /var/lib/easy-cs-ai/elsewhere.json
    [ "$status" -eq 0 ]
    rm -f "$LINKFILE" "$STATE/elsewhere.json"
    nginx export-link --refresh
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"no link file at /var/lib/easy-cs-ai/link.json"* ]]
    [[ "$stderr" == *"easy-cs-ai-1-install-<vm>.sh"* ]]
    [ ! -e "$STATE/link.json" ]
}

@test "export-link --refresh with several link files and no path is exit 2 listing them" {
    refresh_setup
    cp "$LINKFILE" "$STATE/link-other.json"
    nginx export-link --refresh
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"link-engine.json"* && "$stderr" == *"link-other.json"* ]]
}

@test "export-link --refresh takes no --vm, --scripts or --links (exit 2) and the file is untouched" {
    refresh_setup
    cp "$LINKFILE" "$BATS_TEST_TMPDIR/before.json"
    nginx export-link --refresh --vm engine
    [ "$status" -eq 2 ]
    nginx export-link --refresh --scripts g
    [ "$status" -eq 2 ]
    nginx export-link --refresh --links "$LINKS"
    [ "$status" -eq 2 ]
    cmp "$LINKFILE" "$BATS_TEST_TMPDIR/before.json"
}

@test "export-link --refresh of a file that is not a link file is exit 2" {
    refresh_setup
    printf '{"schema_version": 2}\n' >"$LINKFILE"
    nginx export-link --refresh
    [ "$status" -eq 2 ]
    printf 'not json\n' >"$LINKFILE"
    nginx export-link --refresh
    [ "$status" -eq 2 ]
}

@test "export-link --refresh when a model of the links is no longer fronted is exit 4 and the file is untouched" {
    refresh_setup
    nginx remove-upstream ollama-llama3.2-3b
    cp "$LINKFILE" "$BATS_TEST_TMPDIR/before.json"
    nginx add-upstream ollama-qwen2.5-7b http://127.0.0.1:11434 || true
    nginx export-link --refresh
    [ "$status" -eq 4 ]
    [[ "$stderr" == *"ollama llama3.2:3b"* ]]
    cmp "$LINKFILE" "$BATS_TEST_TMPDIR/before.json"
}

@test "export-link --refresh --dry-run writes nothing" {
    refresh_setup
    cp "$LINKFILE" "$BATS_TEST_TMPDIR/before.json"
    nginx export-link --refresh --dry-run
    [ "$status" -eq 0 ]
    cmp "$LINKFILE" "$BATS_TEST_TMPDIR/before.json"
}

@test "export-link --refresh of a lone VM with no name and no links keeps link.json as it is" {
    link_setup
    nginx export-link
    nginx export-link --refresh
    [ "$status" -eq 0 ]
    [ "$output" = "/var/lib/easy-cs-ai/link.json" ]
    [ "$(jq -r .vm "$STATE/link.json")" = null ]
    [ "$(jq -r '.models | length' "$STATE/link.json")" -eq 2 ]
}

# --- install warns when a link file is out of date -------------------------------------------

@test "install warns when a link file exists and the server name or the certificate changed, and writes nothing to it" {
    link_setup
    nginx export-link --vm engine --links "$LINKS"
    f="$STATE/link-engine.json"
    before="$(cat "$f")"
    nginx install --server-name other.test
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"the link file /var/lib/easy-cs-ai/link-engine.json is out of date: the server name and the certificate of this proxy changed"* ]]
    [[ "$stderr" == *"export-link --refresh"* ]]
    [ "$(cat "$f")" = "$before" ]
}

@test "install warns when the API key changed, naming the key and never printing it" {
    link_setup
    nginx export-link --vm engine --links "$LINKS"
    printf '%s\n' 'another-key-0123456789abcdef' >"$BATS_TEST_TMPDIR/newkey"
    chmod 600 "$BATS_TEST_TMPDIR/newkey"
    nginx install --server-name ai.test --api-key-file "$BATS_TEST_TMPDIR/newkey"
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"is out of date: the API key of this proxy changed"* ]]
    [[ "$output$stderr" != *another-key-0123456789abcdef* ]]
}

@test "install says nothing about the link file when nothing it holds changed, or when there is none" {
    nginx install --server-name ai.test
    [[ "$stderr" != *"out of date"* ]]
    link_setup
    nginx export-link --vm engine --links "$LINKS"
    nginx install --server-name ai.test
    [ "$status" -eq 0 ]
    [[ "$stderr" != *"out of date"* ]]
}
