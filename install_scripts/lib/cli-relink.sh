#!/usr/bin/env bash
# relink: repoint the endpoints that already exist on this web VM to what an engine VM is now, from its link
# file (docs/spec-maintenance-commands.md, section 4). No bundle, no generation, no configuration.
# Sourced by package/bin/easy-cs-ai after cli-phase.sh, whose phase_pick_host, phase_probe and phase_cli it
# reuses (the host rule is the link script's).
#
#   easy-cs-ai relink <link-file>... [--chat-interface <name>] [--host <engine-vm>=<host>]...
#                     [--endpoint <name>=<model> [--as <new-name>]]... [--keep-link-files] [--dry-run] [--json]
#
# It never creates and never removes an endpoint of the file's links (`--as` renames one, in the same call).

# relink_load <file>: validate a link file, print it compact. Usage error (exit 2) when it is not one.
relink_load() {
    local f="$1" json mode
    [[ -f "$f" && -r "$f" ]] || fail "$EXIT_USAGE" "link file not readable: $f"
    json="$(jq -c . "$f" 2>/dev/null)" || fail "$EXIT_USAGE" "not a link file (not JSON): $f"
    jq -e 'type == "object" and has("api_key") and has("proxy") and has("models")' <<<"$json" >/dev/null 2>&1 ||
        fail "$EXIT_USAGE" "not a link file: $f"
    [[ "$(jq -r '.schema_version' <<<"$json")" == 1 ]] || fail "$EXIT_USAGE" "link file of an unknown schema_version: $f"
    mode="$(stat -c '%a' "$f")"
    if ((8#$mode & 8#077)); then
        fail "$EXIT_USAGE" "link file $f has mode $mode, it holds an API key" "run: chmod 600 $f"
    fi
    printf '%s\n' "$json"
}

relink_run() {
    local files=() hosts=() eps=() as="" want_chat="" keep=0 arg f json k from h
    while [[ $# -gt 0 ]]; do
        arg="$1"
        shift
        case "$arg" in
        --host)
            [[ $# -gt 0 && "$1" == ?*=?* ]] || fail "$EXIT_USAGE" "--host needs <engine-vm>=<host>"
            hosts+=("$1")
            shift
            ;;
        --endpoint)
            [[ $# -gt 0 && "$1" == ?*=?* ]] || fail "$EXIT_USAGE" "--endpoint needs <name>=<model>"
            eps+=("$1")
            shift
            ;;
        --as)
            [[ $# -gt 0 && -n "$1" ]] || fail "$EXIT_USAGE" "--as needs a new endpoint name"
            [[ -z "$as" ]] || fail "$EXIT_USAGE" "--as given twice"
            as="$1"
            shift
            ;;
        --chat-interface)
            [[ $# -gt 0 && -n "$1" ]] || fail "$EXIT_USAGE" "--chat-interface needs a name"
            want_chat="$1"
            shift
            ;;
        --keep-link-files) keep=1 ;;
        -*) fail "$EXIT_USAGE" "unknown option: $arg" ;;
        *) files+=("$arg") ;;
        esac
    done
    ((${#files[@]} > 0)) || fail "$EXIT_USAGE" "relink needs a link file" "easy-cs-ai relink <link-file>..."
    if [[ -n "$as" ]] && ((${#eps[@]} != 1)); then
        fail "$EXIT_USAGE" "--as needs exactly one --endpoint"
    fi

    # the link files, by engine VM ("_" for a file with no vm)
    local -A byvm=()
    for f in "${files[@]}"; do
        json="$(relink_load "$f")" || exit "$?"
        k="$(jq -r '.vm // "_"' <<<"$json")"
        [[ -z "${byvm[$k]+x}" ]] || fail "$EXIT_USAGE" "two link files for the engine VM '${k/#_/}': give the newer one"
        byvm["$k"]="$json"
    done
    local keys
    mapfile -t keys < <(printf '%s\n' "${!byvm[@]}" | sort)

    # --host: a VM of the files, a name its certificate covers
    local -A override=()
    for arg in "${hosts[@]}"; do
        from="${arg%%=*}"
        h="${arg#*=}"
        [[ -n "${byvm[$from]+x}" ]] || fail "$EXIT_USAGE" "--host $arg: no link file of the engine VM '${from/#_/}'"
        jq -e --arg h "$h" '(.proxy.certificate_names // []) | index($h)' <<<"${byvm[$from]}" >/dev/null ||
            fail "$EXIT_USAGE" "--host $from=$h: the certificate of that VM does not cover '$h'" "it covers: $(jq -r '(.proxy.certificate_names // []) | join(", ")' <<<"${byvm[$from]}")"
        override["$from"]="$h"
    done

    ((DRY)) || need_root relink
    local chat
    chat="$(single_or_default chat-interface "$want_chat")" ||
        fail "$EXIT_PRECONDITION" "no chat interface installed" "relink repoints the endpoints of a chat interface of this VM"
    if ((!DRY)) && ! bash "$(resolve_script chat-interface "$chat")" status >/dev/null 2>&1; then
        fail "$EXIT_PRECONDITION" "the chat interface $chat of this VM is not installed or not healthy"
    fi
    local existing
    existing="$(phase_cli component chat-interface "$chat" list-endpoints 2>/dev/null)" ||
        fail "$EXIT_PRECONDITION" "cannot list the endpoints of $chat"
    jq -e 'type == "array"' <<<"$existing" >/dev/null 2>&1 || fail "$EXIT_PRECONDITION" "cannot read the endpoints of $chat"

    # what to repoint: the endpoints of the links of the files, or the ones named with --endpoint
    local missing=0 problems=0 e ep model link engines n
    local work=()
    if ((${#eps[@]} > 0)); then
        for e in "${eps[@]}"; do
            ep="${e%%=*}"
            model="${e#*=}"
            engines=()
            for k in "${keys[@]}"; do
                while IFS= read -r n; do
                    engines+=("$k"$'\x1f'"$n")
                done < <(jq -r --arg m "$model" '.models[] | select(.model == $m) | .engine // ""' <<<"${byvm[$k]}")
            done
            if ((${#engines[@]} == 0)); then
                log_error "no link file holds the model $model (for the endpoint $ep): run the install script of its engine VM again and copy its new file"
                missing=$((missing + 1))
            elif ((${#engines[@]} > 1)); then
                fail "$EXIT_USAGE" "the model $model is given by more than one engine or VM in the files ($(printf '%s ' "${engines[@]//$'\x1f'/:}")): relink one file at a time"
            else
                work+=("${engines[0]%%$'\x1f'*}"$'\x1f'"$ep"$'\x1f'"${engines[0]#*$'\x1f'}"$'\x1f'"$model"$'\x1f')
            fi
        done
    else
        for k in "${keys[@]}"; do
            while IFS= read -r link; do
                [[ -n "$link" ]] || continue
                work+=("$k"$'\x1f'"$(jq -r '.endpoint' <<<"$link")"$'\x1f'"$(jq -r '.model.engine' <<<"$link")"$'\x1f'"$(jq -r '.model.model' <<<"$link")"$'\x1f'"$(jq -r '.to.vm // ""' <<<"$link")")
            done < <(jq -c '.links[]? | select(.endpoint != null)' <<<"${byvm[$k]}")
        done
    fi

    # which of them exist here; the target of each (--as: the new name when the old one is already gone)
    local item target here=0 named="" name_here engine name to foreign=0 tos=""
    local sel=()
    local -A herevms=()
    # the web VMs this VM is: the `to` of the links whose endpoint is already here
    for item in "${work[@]}"; do
        IFS=$'\x1f' read -r k ep engine model to <<<"$item"
        [[ -z "$to" ]] || case " $tos " in *" $to "*) ;; *) tos+="$to " ;; esac
        if [[ -n "$to" ]] && jq -e --arg n "$ep" 'any(.[]; .name == $n)' <<<"$existing" >/dev/null; then
            herevms["$to"]=1
        fi
    done
    for item in "${work[@]}"; do
        IFS=$'\x1f' read -r k ep engine model to <<<"$item"
        named+="$ep "
        target=""
        if jq -e --arg n "$ep" 'any(.[]; .name == $n)' <<<"$existing" >/dev/null; then
            target="$ep"
        elif [[ -n "$as" ]] && jq -e --arg n "$as" 'any(.[]; .name == $n)' <<<"$existing" >/dev/null; then
            target="$as"
        fi
        if [[ -z "$target" && -n "$to" && ${#herevms[@]} -gt 0 && -z "${herevms[$to]+x}" ]]; then
            # a link of the file for another web VM: not an endpoint missing here, nothing to do on this VM
            log_info "the link $ep is for the VM $to, not for this one: skipped"
            foreign=$((foreign + 1))
            continue
        fi
        if [[ -z "$target" ]]; then
            log_warn "the endpoint $ep is not on this VM: relink does not create it (the link script of the generation does)"
            missing=$((missing + 1))
            continue
        fi
        name="$(jq -r --arg e "$engine" --arg m "$model" '[.models[] | select((.engine // "") == $e and .model == $m)][0].name // empty' <<<"${byvm[$k]}")"
        if [[ -z "$name" ]]; then
            log_error "the link file of '${k/#_/}' does not hold $model of $engine: run its install script again once the model is installed, and copy its new file"
            missing=$((missing + 1))
            continue
        fi
        here=$((here + 1))
        sel+=("$k"$'\x1f'"$ep"$'\x1f'"$model"$'\x1f'"$name"$'\x1f'"$target")
    done
    if ((here == 0)); then
        name_here="$(jq -r 'map(.name) | join(", ")' <<<"$existing")"
        fail "$EXIT_PRECONDITION" "no link of the files has an endpoint on this VM: it has [${name_here}], the files name [${named% }]${tos:+ for the VM(s) ${tos% }}" \
            "an engine VM under another name is a change of configuration: run the link script of the new generation (with --prune)"
    fi

    # the host of each engine VM, the certificate to verify it with
    local -A host=() certfile=() nohost=()
    PHASE_TMP="$(mktemp -d)"
    chmod 700 "$PHASE_TMP"
    trap 'rm -rf "$PHASE_TMP"' EXIT
    for item in "${sel[@]}"; do
        IFS=$'\x1f' read -r k _ <<<"$item"
        [[ -z "${host[$k]+x}" && -z "${nohost[$k]+x}" ]] || continue
        json="${byvm[$k]}"
        certfile["$k"]="$PHASE_TMP/ca-$k.pem"
        jq -r '.proxy.certificate' <<<"$json" >"${certfile[$k]}"
        if ((DRY)); then
            host["$k"]="${override[$k]:-$(jq -r '.proxy.server_name' <<<"$json")}"
        elif ! host["$k"]="$(phase_pick_host "$json" "${certfile[$k]}" "${override[$k]:-}")"; then
            log_error "no host of '${k/#_/}' answers on port $(jq -r '.proxy.port' <<<"$json"): candidates $(jq -r '[.proxy.server_name] + (.proxy.certificate_names // []) | unique | join(", ")' <<<"$json")" \
                "(let the VMs reach one another, or give --host ${k}=<host>)"
            unset "host[$k]"
            nohost["$k"]=1
            problems=1
        fi
    done

    # the update
    local port url old keyfile out rc updated=0 unchanged=0 failed=0 by changed status cur_by dry key_state cert_state repl
    for item in "${sel[@]}"; do
        IFS=$'\x1f' read -r k ep model name target <<<"$item"
        if [[ -n "${nohost[$k]+x}" ]]; then
            missing=$((missing + 1))
            continue
        fi
        json="${byvm[$k]}"
        port="$(jq -r '.proxy.port' <<<"$json")"
        url="https://${host[$k]}$([[ "$port" == 443 ]] || printf ':%s' "$port")/$name/v1"
        old="$(jq -r --arg n "$target" '.[] | select(.name == $n) | .url' <<<"$existing")"
        cur_by="$(jq -r --arg n "$target" '.[] | select(.name == $n) | .created_by // empty' <<<"$existing")"
        by=()
        [[ -z "$cur_by" ]] || by=(--created-by "$cur_by")
        keyfile="$PHASE_TMP/key"
        (umask 077; jq -r '.api_key' <<<"$json" >"$keyfile")
        if ((DRY)); then
            # the chat interface compares the key and the certificate with the ones it keeps (it needs
            # root for that) and prints neither; nothing is changed and nothing connects
            key_state="not compared" cert_state="not compared"
            if dry="$(phase_cli component chat-interface "$chat" add-endpoint "$target" "$url" --model "$model" \
                --api-key-file "$keyfile" --ca-file "${certfile[$k]}" "${by[@]}" --dry-run 2>/dev/null | jq -sc '.[-1]' 2>/dev/null)" &&
                jq -e '.key and .certificate' <<<"$dry" >/dev/null 2>&1; then
                key_state="$(jq -r '.key' <<<"$dry")"
                cert_state="$(jq -r '.certificate' <<<"$dry")"
            fi
            rm -f "$keyfile"
            log_info "plan: relink $ep: $old -> $url (key: $key_state, certificate: $cert_state)$([[ -z "$as" ]] || printf ', renamed %s' "$as")"
            continue
        fi
        # --as: the old endpoint goes in the same call, so the api container is recreated once
        repl=()
        [[ -z "$as" || "$target" == "$as" ]] || repl=(--replaces "$target")
        rc=0
        out="$(phase_cli component chat-interface "$chat" add-endpoint "${as:-$target}" "$url" --model "$model" \
            --api-key-file "$keyfile" --ca-file "${certfile[$k]}" "${by[@]}" "${repl[@]}")" || rc=$?
        rm -f "$keyfile"
        if ((rc != 0)); then
            record_step "add-endpoint ${as:-$target}" "$rc"
            log_error "add-endpoint failed for ${as:-$target} (exit $rc)"
            failed=$((failed + 1))
            continue
        fi
        changed="$(jq -rs '.[-1] | if .changed == false then "false" else "true" end' <<<"$out" 2>/dev/null || echo true)"
        status=updated
        [[ "$changed" != false ]] || status=unchanged
        ((${#repl[@]} == 0)) || status=updated
        record_step "add-endpoint ${as:-$target}" 0 "$status"
        if [[ "$status" == unchanged ]]; then
            unchanged=$((unchanged + 1))
            log_info "endpoint ${as:-$target}: unchanged"
        else
            updated=$((updated + 1))
            log_info "endpoint ${as:-$target}: updated ($url)"
        fi
    done
    ((!DRY)) || return 0
    log_info "relinked: $updated updated, $unchanged unchanged"
    if ((problems || missing)); then
        log_info "link files kept: run the command again after fixing the above"
        fail "$EXIT_PRECONDITION" "not everything is relinked: $missing endpoint(s) left, see the messages above"
    fi
    if ((failed)); then
        log_info "link files kept: run the command again after fixing the above"
        fail "$EXIT_ERROR" "$failed endpoint(s) could not be updated"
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

cmd_relink() {
    _require_jq
    local rc=0
    (relink_run "$@") || rc=$?
    return "$rc"
}
