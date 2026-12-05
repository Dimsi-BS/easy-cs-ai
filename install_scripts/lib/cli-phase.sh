#!/usr/bin/env bash
# run-phase: the command the generated scripts end on (docs/spec-cli.md#run-phase, docs/spec-multi-vm.md,
# "Follow-up scripts"). Sourced by package/bin/easy-cs-ai after cli-ai.sh; CLI_SELF is the dispatcher.
#
#   easy-cs-ai run-phase install <bundle>
#   easy-cs-ai run-phase link <bundle> [--host <engine-vm>=<host>]... [--prune] [--keep-link-files] <link-file>...
#
# The bundle is a JSON file the generated script writes (mode 0600): no secret, no address. The phases are
# sequences of other commands (apply, component ... export-link, component ... add-endpoint), each of which
# takes its own lock and is journaled; run-phase takes none.

readonly PHASE_BUNDLE_VERSION=1

# phase_bundle <phase> <path>: validate the bundle, print it. Usage error (exit 2) when it is not one.
phase_bundle() {
    local phase="$1" path="$2" doc
    [[ -f "$path" ]] || fail "$EXIT_USAGE" "bundle not found: $path"
    jq -e 'type == "object"' "$path" >/dev/null 2>&1 || fail "$EXIT_USAGE" "the bundle is not a JSON object: $path"
    doc="$(jq -c . "$path")"
    [[ "$(jq -r '.schema_version // empty' <<<"$doc")" == "$PHASE_BUNDLE_VERSION" ]] ||
        fail "$EXIT_USAGE" "the bundle has an unsupported schema_version (expected $PHASE_BUNDLE_VERSION): $path"
    [[ "$(jq -r '.phase // empty' <<<"$doc")" == "$phase" ]] ||
        fail "$EXIT_USAGE" "the bundle is not one of the phase '$phase': $path"
    jq -e '(.generation | type == "string") and (.links | type == "array")' <<<"$doc" >/dev/null ||
        fail "$EXIT_USAGE" "the bundle lacks its generation or its links: $path"
    jq -e '(has("upgrade") | not) or (.upgrade | type == "boolean")' <<<"$doc" >/dev/null ||
        fail "$EXIT_USAGE" "the bundle has an \"upgrade\" that is not true or false: $path"
    printf '%s\n' "$doc"
}

# phase_install_script <vm> <generation>: the name of the install script of a VM, for the messages.
phase_install_script() {
    if [[ -n "$1" ]]; then printf 'easy-cs-ai-1-install-%s.sh' "$1"; else printf 'easy-cs-ai-1-install.sh'; fi
}

# phase_cli <args…>: the CLI again, one step of the phase. The steps of what it runs are not recorded: the
# result document of run-phase lists the steps of the phase only (apply, export-link, add-endpoint).
phase_cli() { env -u EASY_CS_AI_STEPS_FILE bash "$CLI_SELF" "$@"; }

# --- run-phase install ------------------------------------------------------------

phase_install() {
    local bundle_path="" arg doc vm gen links nlinks slice proxy rc=0
    while [[ $# -gt 0 ]]; do
        arg="$1"
        shift
        case "$arg" in
        -*) fail "$EXIT_USAGE" "unknown option: $arg" ;;
        *) [[ -z "$bundle_path" ]] || fail "$EXIT_USAGE" "one bundle at a time"; bundle_path="$arg" ;;
        esac
    done
    [[ -n "$bundle_path" ]] || fail "$EXIT_USAGE" "run-phase install needs a bundle" "easy-cs-ai run-phase install <bundle>"
    doc="$(phase_bundle install "$bundle_path")"
    jq -e '.slice | type == "object"' <<<"$doc" >/dev/null || fail "$EXIT_USAGE" "the bundle has no slice: $bundle_path"
    vm="$(jq -r '.vm // empty' <<<"$doc")"
    gen="$(jq -r '.generation' <<<"$doc")"
    links="$(jq -c '.links' <<<"$doc")"
    nlinks="$(jq 'length' <<<"$links")"
    proxy="$(jq -r '[.slice.vms[0].components[]? | select(.component | startswith("proxy/")) | .component | sub("^proxy/"; "")][0] // empty' <<<"$doc")"
    if ((nlinks > 0)) && [[ -z "$proxy" ]]; then
        fail "$EXIT_PRECONDITION" "a link leaves this VM but its slice has no proxy to publish the models"
    fi
    if ((DRY)); then
        log_info "plan: apply the slice of ${vm:-this VM}$([[ "$(jq -r '.upgrade // false' <<<"$doc")" != true ]] || printf ' with --upgrade')"
        ((nlinks == 0)) || log_info "plan: write the link file of ${vm:-this VM} (proxy $proxy, $nlinks link(s))"
        return 0
    fi
    need_root run-phase install
    slice="$(mktemp)"
    chmod 600 "$slice"
    jq '.slice' <<<"$doc" >"$slice"
    local sf aflags=()
    sf="$(mktemp)"
    [[ "$(jq -r '.upgrade // false' <<<"$doc")" != true ]] || aflags+=(--upgrade)
    [[ -z "${EASY_CS_AI_VERBOSE:-}" ]] || aflags+=(--verbose)
    # apply writes the status of its components in its own steps file; run-phase reports them as its own
    env EASY_CS_AI_STEPS_FILE="$sf" bash "$CLI_SELF" apply "$slice" "${aflags[@]}" || rc=$?
    if [[ -n "${EASY_CS_AI_STEPS_FILE:-}" ]]; then grep '^~' "$sf" >>"$EASY_CS_AI_STEPS_FILE" || true; fi
    rm -f "$slice" "$sf"
    record_step "apply" "$rc"
    ((rc == 0)) || exit "$rc"
    ((nlinks > 0)) || return 0
    local flags=(--generation "$gen" --links -)
    [[ -z "$vm" ]] || flags=(--vm "$vm" "${flags[@]}")
    printf '%s\n' "$links" | phase_cli component proxy "$proxy" export-link "${flags[@]}" >/dev/null || rc=$?
    record_step "export-link" "$rc"
    if ((rc != 0)); then
        fail "$EXIT_ERROR" "${vm:-this VM} is installed but its link file is NOT written (export-link failed, exit $rc)" "run the script again: apply changes nothing and the export is tried again"
    fi
    log_info "the link file of ${vm:-this VM} is written"
}

# --- run-phase link -----------------------------------------------------------------

# phase_probe <host> <port> <cert-file>: succeeds when the proxy answers on the HTTPS port within 5 s, the
# connection being verified against the certificate of the link file (any HTTP status will do).
phase_probe() {
    "${EASY_CS_AI_LINK_CURL:-curl}" -sS -o /dev/null -m 5 --cacert "$3" "https://$1:$2/easy-cs-ai/health" 2>/dev/null
}

# phase_pick_host <file-json> <cert-file> <override>: the host of the URL for one engine VM.
phase_pick_host() {
    local file="$1" cert="$2" override="$3" port candidate
    if [[ -n "$override" ]]; then
        printf '%s\n' "$override"
        return 0
    fi
    port="$(jq -r '.proxy.port' <<<"$file")"
    while IFS= read -r candidate; do
        [[ -n "$candidate" ]] || continue
        if phase_probe "$candidate" "$port" "$cert"; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done < <(jq -r '[.proxy.server_name] + (.proxy.certificate_names // []) | map(select(. != null and . != "")) | (reduce .[] as $x ([]; if index([$x]) then . else . + [$x] end))[]' <<<"$file")
    return 1
}

# phase_prune <bundle-doc> <prune>: the endpoints that a link script created on a chat interface of
# this VM (marked `link-script`) and that the bundle no longer lists. Without <prune> they are only
# listed; with it they are removed. An endpoint added by hand carries no mark and is never touched.
phase_prune() {
    local doc="$1" prune="$2" impl list stale name rc=0
    while IFS= read -r impl; do
        [[ -n "$impl" ]] || continue
        list="$(phase_cli component chat-interface "$impl" list-endpoints 2>/dev/null)" || continue
        stale="$(jq -r --arg i "$impl" --argjson doc "$doc" '
            ($doc.links | map(select(.chat_interface.implementation == $i) | .endpoint)) as $keep
            | .[] | select(.created_by == "link-script" and ([.name] | inside($keep) | not)) | .name' <<<"$list")"
        while IFS= read -r name; do
            [[ -n "$name" ]] || continue
            if ((prune)); then
                rc=0
                phase_cli component chat-interface "$impl" remove-endpoint "$name" >/dev/null || rc=$?
                record_step "remove-endpoint $name" "$rc"
                if ((rc == 0)); then log_info "endpoint $name removed: no link of the configuration lists it any more"; else
                    log_error "remove-endpoint failed for $name (exit $rc)"
                    return "$EXIT_ERROR"
                fi
            else
                log_warn "endpoint $name was created by a link script and no link lists it any more: --prune removes it"
            fi
        done <<<"$stale"
    done < <(jq -r '.links[].chat_interface.implementation' <<<"$doc" | sort -u)
}

phase_link() {
    local bundle_path="" arg doc vm gen keep=0 prune=0 files=() hosts=() f json mode
    while [[ $# -gt 0 ]]; do
        arg="$1"
        shift
        case "$arg" in
        --host)
            [[ $# -gt 0 && "$1" == ?*=?* ]] || fail "$EXIT_USAGE" "--host needs <engine-vm>=<host>"
            hosts+=("$1")
            shift
            ;;
        --keep-link-files) keep=1 ;;
        --prune) prune=1 ;;
        -*) fail "$EXIT_USAGE" "unknown option: $arg" ;;
        *)
            if [[ -z "$bundle_path" ]]; then bundle_path="$arg"; else files+=("$arg"); fi
            ;;
        esac
    done
    [[ -n "$bundle_path" ]] || fail "$EXIT_USAGE" "run-phase link needs a bundle" "easy-cs-ai run-phase link <bundle> <link-file>..."
    doc="$(phase_bundle link "$bundle_path")"
    vm="$(jq -r '.vm // empty' <<<"$doc")"
    gen="$(jq -r '.generation' <<<"$doc")"
    ((${#files[@]} > 0)) || fail "$EXIT_USAGE" "no link file given" "copy the link file of each engine VM here and give it to the script"

    # the link files: readable, a link file, not readable by others
    local -A byvm=() bad=() k
    for f in "${files[@]}"; do
        [[ -f "$f" && -r "$f" ]] || fail "$EXIT_USAGE" "link file not readable: $f"
        json="$(jq -c . "$f" 2>/dev/null)" || fail "$EXIT_USAGE" "not a link file (not JSON): $f"
        jq -e 'type == "object" and has("api_key") and has("proxy") and has("models")' <<<"$json" >/dev/null 2>&1 ||
            fail "$EXIT_USAGE" "not a link file: $f"
        [[ "$(jq -r '.schema_version' <<<"$json")" == 1 ]] || fail "$EXIT_USAGE" "link file of an unknown schema_version: $f"
        mode="$(stat -c '%a' "$f")"
        if ((8#$mode & 8#077)); then
            fail "$EXIT_USAGE" "link file $f has mode $mode, it holds an API key" "run: chmod 600 $f"
        fi
        k="$(jq -r '.vm // "_"' <<<"$json")"
        byvm["$k"]="$json"
    done

    # prerequisites, all reported before anything is linked
    local problems=0 link from impl chat
    while IFS= read -r link; do
        from="$(jq -r '.from.vm // ""' <<<"$link")"
        if [[ -z "${byvm[${from:-_}]+x}" ]]; then
            log_error "no link file for the engine VM '$from' (copy /var/lib/easy-cs-ai/link${from:+-$from}.json from it, written by $(phase_install_script "$from"))"
            problems=1
        fi
    done < <(jq -c '.links[]' <<<"$doc")
    local seen=" "
    for k in "${!byvm[@]}"; do
        from="${k/#_/}"
        json="${byvm[$k]}"
        if [[ "$(jq -r '.generation // ""' <<<"$json")" != "$gen" ]]; then
            log_error "the link file of '${from:-this VM}' is of another generation ($(jq -r '.generation // "none"' <<<"$json"), not $gen): run $(phase_install_script "$from") of $gen on that VM and copy its new file"
            bad["$k"]=1
            problems=1
        fi
    done
    while IFS= read -r chat; do
        [[ -n "$chat" && "$seen" != *" $chat "* ]] || continue
        seen+="$chat "
        if ((!DRY)) && ! bash "$(resolve_script chat-interface "$chat")" status >/dev/null 2>&1; then
            fail "$EXIT_PRECONDITION" "the chat interface $chat of this VM is not installed or not healthy" "run $(phase_install_script "$vm") first"
        fi
    done < <(jq -r '.links[].chat_interface.implementation' <<<"$doc")

    # the host of each engine VM, the models each file must hold
    local -A host=() certfile=()
    PHASE_TMP="$(mktemp -d)"
    chmod 700 "$PHASE_TMP"
    trap 'rm -rf "$PHASE_TMP"' EXIT
    local h
    for k in "${!byvm[@]}"; do
        from="${k/#_/}"
        [[ -z "${bad[$k]+x}" ]] || continue
        json="${byvm[$k]}"
        certfile["$k"]="$PHASE_TMP/ca-$k.pem"
        jq -r '.proxy.certificate' <<<"$json" >"${certfile[$k]}"
        h=""
        for arg in "${hosts[@]}"; do
            if [[ "${arg%%=*}" == "${from}" ]]; then h="${arg#*=}"; fi
        done
        if [[ -n "$h" ]]; then
            jq -e --arg h "$h" '(.proxy.certificate_names // []) | index($h)' <<<"$json" >/dev/null ||
                fail "$EXIT_USAGE" "--host $from=$h: the certificate of that VM does not cover '$h'" "it covers: $(jq -r '(.proxy.certificate_names // []) | join(", ")' <<<"$json")"
        fi
        if ((DRY)); then
            host["$k"]="${h:-$(jq -r '.proxy.server_name' <<<"$json")}"
        elif ! host["$k"]="$(phase_pick_host "$json" "${certfile[$k]}" "$h")"; then
            log_error "no host of '${from:-this VM}' answers on port $(jq -r '.proxy.port' <<<"$json"): candidates $(jq -r '[.proxy.server_name] + (.proxy.certificate_names // []) | unique | join(", ")' <<<"$json")" \
                "(let the VMs reach one another, or give --host ${from}=<host>)"
            unset "host[$k]"
            problems=1
        fi
    done

    # what is linked, what is missing
    local missing=0 failed=0 linked=0 engine endpoint model name url port keyfile rc
    while IFS= read -r link; do
        from="$(jq -r '.from.vm // ""' <<<"$link")"
        k="${from:-_}"
        [[ -n "${byvm[$k]+x}" && -n "${host[$k]+x}" ]] || { missing=$((missing + 1)); continue; }
        json="${byvm[$k]}"
        engine="$(jq -r '.model.engine' <<<"$link")"
        model="$(jq -r '.model.model' <<<"$link")"
        name="$(jq -r --arg e "$engine" --arg m "$model" '[.models[] | select(.engine == $e and .model == $m)][0].name // empty' <<<"$json")"
        if [[ -z "$name" ]]; then
            log_error "the link file of '${from:-this VM}' does not hold $model of $engine: run $(phase_install_script "$from") again once the model is installed, and copy its new file"
            missing=$((missing + 1))
            continue
        fi
        port="$(jq -r '.proxy.port' <<<"$json")"
        url="https://${host[$k]}$([[ "$port" == 443 ]] || printf ':%s' "$port")/$name/v1"
        impl="$(jq -r '.chat_interface.implementation' <<<"$link")"
        endpoint="$(jq -r '.endpoint' <<<"$link")"
        if ((DRY)); then
            log_info "plan: link $model of $engine on '${from:-this VM}' to $impl as $endpoint ($url)"
            continue
        fi
        keyfile="$PHASE_TMP/key"
        (umask 077; jq -r '.api_key' <<<"$json" >"$keyfile")
        rc=0
        phase_cli component chat-interface "$impl" add-endpoint "$endpoint" "$url" --model "$model" \
            --api-key-file "$keyfile" --ca-file "${certfile[$k]}" --created-by link-script >/dev/null || rc=$?
        rm -f "$keyfile"
        record_step "add-endpoint $endpoint" "$rc"
        if ((rc == 0)); then linked=$((linked + 1)); else
            log_error "add-endpoint failed for $endpoint (exit $rc)"
            failed=$((failed + 1))
        fi
    done < <(jq -c '.links[]' <<<"$doc")
    ((!DRY)) || return 0
    log_info "linked $linked model(s)"
    if ((problems || missing)); then
        log_info "link files kept: run the script again after fixing the above"
        fail "$EXIT_PRECONDITION" "not everything is linked: $missing model(s) left, see the messages above"
    fi
    if ((failed)); then
        log_info "link files kept: run the script again after fixing the above"
        fail "$EXIT_ERROR" "$failed endpoint(s) could not be created"
    fi
    local prc=0
    phase_prune "$doc" "$prune" || prc=$?
    if ((prc)); then
        log_info "link files kept: run the script again after fixing the above"
        return "$prc"
    fi
    if ((keep)); then
        log_info "link files kept: they hold the API key of the engine VM, delete them once you no longer need them"
    else
        local left=0
        for f in "${files[@]}"; do
            rm -f -- "$f" 2>/dev/null || true
            if [[ -e "$f" ]]; then
                log_warn "could not remove the link file $f: delete it by hand, it holds the API key of the engine VM"
                left=1
            fi
        done
        ((left)) || log_info "link files removed (their keys are kept as secrets of the chat interface: uninstall --purge removes them)"
    fi
}

# phase_link_script <vm>: the name of the link script of a VM, for the messages.
phase_link_script() { printf 'easy-cs-ai-2-link-%s.sh' "$1"; }

# phase_failure_hint <phase> <exit-code> <args…>: after a phase failed, say what to do
# (docs/spec-multi-vm.md#when-a-script-fails): where to look, and that the same script is run again.
# Nothing is printed when the bundle cannot be read: the call itself was wrong, not the run.
phase_failure_hint() {
    local phase="$1" rc="$2" bundle="" arg doc vm script cmd
    shift 2
    while [[ $# -gt 0 ]]; do
        arg="$1"
        shift
        case "$arg" in
        --host) shift ;;
        -*) ;;
        *) bundle="$arg"; break ;;
        esac
    done
    [[ -n "$bundle" ]] || return 0
    doc="$( (phase_bundle "$phase" "$bundle") 2>/dev/null)" || return 0
    vm="$(jq -r '.vm // empty' <<<"$doc")"
    if [[ "$phase" == install ]]; then
        script="$(phase_install_script "$vm")"
        cmd="sudo ./$script"
    else
        script="$(phase_link_script "$vm")"
        cmd="sudo ./$script <link-file>..."
    fi
    log_error "$script failed (exit $rc)."
    {
        printf 'What to do:\n'
        printf '  - What failed is in the messages above. Every action that changed the VM is also in the journal: journalctl -t easy-cs-ai\n'
        printf '  - Fix the cause, then run the same script again as root:\n      %s\n' "$cmd"
        printf '    The scripts are idempotent: what is done is kept and only what is missing is done. Nothing has to be removed first.\n'
    } >&2
}

# phase_run <phase> <args…>: the phase in a subshell (its failures exit), then the hint when it failed.
phase_run() {
    local phase="$1" rc=0
    shift
    ("phase_$phase" "$@") || rc=$?
    ((rc == 0 || DRY)) || phase_failure_hint "$phase" "$rc" "$@"
    return "$rc"
}

cmd_run_phase() {
    _require_jq
    local phase="${1:-}"
    [[ $# -eq 0 ]] || shift
    case "$phase" in
    install | link) phase_run "$phase" "$@" ;;
    "") fail "$EXIT_USAGE" "run-phase needs a phase" "easy-cs-ai run-phase install|link <bundle>" ;;
    *) fail "$EXIT_USAGE" "unknown phase '$phase'" "phases: install, link" ;;
    esac
}
