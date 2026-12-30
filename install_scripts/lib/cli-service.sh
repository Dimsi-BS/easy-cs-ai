#!/usr/bin/env bash
# The `service` command of the CLI: start, stop, enable, disable, status.
# See docs/spec-service-commands.md. Sourced by package/bin/easy-cs-ai after
# common.sh and cli-base.sh; uses DRY, fail, need_root, uninstall_order,
# script_path, is_type and the state helpers of the dispatcher.

# Seconds between two health probes of `start` (EASY_CS_AI_SERVICE_POLL_INTERVAL for tests).
SVC_POLL="${EASY_CS_AI_SERVICE_POLL_INTERVAL:-2}"
# Components "stopped" / "started" by a --dry-run, so that the checks that follow see the plan.
SVC_PLANNED_DOWN=" "
SVC_PLANNED_UP=" "
# The components an --all command acts on: they never make it refuse, its order is theirs.
SVC_SCOPE=" "
# One JSON object per line, one line per unit change (read back by --json).
SVC_ROWS_FILE=""

# svc_ctl <args…>: systemctl. In test mode (EASY_CS_AI_ROOT) the program is
# EASY_CS_AI_SYSTEMCTL, and the real one is never called.
svc_ctl() {
    if is_test_root; then
        [[ -n "${EASY_CS_AI_SYSTEMCTL:-}" ]] || die "$EXIT_ERROR" "test mode: EASY_CS_AI_SYSTEMCTL must name a fake systemctl"
        "$EASY_CS_AI_SYSTEMCTL" "$@"
    else
        systemctl "$@"
    fi
}

# svc_units <name>: the units of an installed component, one per line: those of
# service.units (service.unit for an older state), then the unit of each model.
svc_units() {
    state_read "$1" 2>/dev/null | jq -r '
        [ ((.service.units // (if .service.unit then [.service.unit] else [] end))[]),
          ((.models // [])[] | .unit // empty) ]
        | reduce .[] as $u ([]; if index($u) then . else . + [$u] end) | .[]' || true
}

# svc_describe <type> <name> <jq filter>: a value of the describe of the component.
svc_describe() {
    local script
    script="$(script_path "$1" "$2")"
    [[ -f "$script" ]] || return 0
    bash "$script" describe 2>/dev/null | jq -r "$3" 2>/dev/null || true
}

svc_active() { svc_ctl is-active --quiet "$1" 2>/dev/null; }

# svc_component_active <name>: some unit of the component runs (or is planned up).
svc_component_active() {
    local u
    [[ "$SVC_PLANNED_DOWN" != *" $1 "* ]] || return 1
    [[ "$SVC_PLANNED_UP" != *" $1 "* ]] || return 0
    while IFS= read -r u; do
        [[ -z "$u" ]] || ! svc_active "$u" || return 0
    done < <(svc_units "$1")
    return 1
}

# svc_was_down <name>: an installed component whose units are all inactive. Never true in
# test mode without a fake systemctl, so that the commands that call it (install, apply)
# need none. Used to say that install and apply start a component again.
svc_was_down() {
    if is_test_root && [[ -z "${EASY_CS_AI_SYSTEMCTL:-}" ]]; then return 1; fi
    state_read "$1" >/dev/null 2>&1 || return 1
    [[ -n "$(svc_units "$1")" ]] || return 1
    ! svc_component_active "$1"
}

# svc_row <component> <type> <unit> <action> <result> [<implied_now>] [<healthy>]
svc_row() {
    jq -nc --arg c "$1" --arg t "$2" --arg u "$3" --arg a "$4" --arg r "$5" --arg i "${6:-false}" --arg h "${7:-}" '
        {component: $c, type: $t, unit: $u, action: $a, result: $r, implied_now: ($i == "true")}
        + (if $h == "" then {} else {healthy: ($h == "true")} end)' >>"$SVC_ROWS_FILE"
}

# svc_order <type-or-empty> <down|up>: "type name" lines of the installed components,
# dependents first (down) or dependencies first (up).
svc_order() {
    local t n list
    list="$(uninstall_order "$1")"
    while read -r t n; do
        [[ -n "$n" ]] && state_read "$n" >/dev/null 2>&1 && printf '%s %s\n' "$t" "$n"
    done <<<"$list" | { if [[ "$2" == up ]]; then tac; else cat; fi; }
}

# svc_wired <name>: the components the models of <name> (an engine) are wired to: the proxy that
# fronts them and the chat interfaces that show them. No `requires` says so: an engine serves alone.
svc_wired() {
    state_read "$1" 2>/dev/null | jq -r '(.models // [])[] | (.exposed_via // empty), ((.linked_to // [])[])' || true
}

# svc_running_dependents <name>: the installed components that need <name> and run.
svc_running_dependents() {
    local d
    while IFS= read -r d; do
        [[ -z "$d" || "$SVC_SCOPE" == *" $d "* ]] || [[ -z "$(svc_units "$d")" ]] || ! svc_component_active "$d" || printf '%s\n' "$d"
    done < <({
        dependents "$1"
        svc_wired "$1"
    } | sort -u)
}

# svc_check_stop <name>: refuse (exit 4) when a component that needs it runs.
svc_check_stop() {
    local list
    list="$(svc_running_dependents "$1" | tr '\n' ' ')"
    [[ -z "$list" ]] || fail "$EXIT_PRECONDITION" "$1 is required by $list(running)" "stop it first: easy-cs-ai service stop <type> <name>, or use --force"
}

# svc_check_start <name>: refuse (exit 4) when an installed requirement is not running.
svc_check_start() {
    local req c json
    json="$(state_read "$1")"
    while IFS= read -r req; do
        [[ -n "$req" ]] || continue
        local found=0 up=0
        for c in $(state_list); do
            [[ "$c" != "$1" ]] || continue
            if state_read "$c" | jq -e --arg r "$req" '.name == $r or .type == $r' >/dev/null; then
                [[ -n "$(svc_units "$c")" ]] || continue
                found=1
                if svc_component_active "$c"; then up=1; fi
            fi
        done
        if ((found && !up)); then
            fail "$EXIT_PRECONDITION" "$1 needs $req, which is not running" "start it first: easy-cs-ai service start <type> $req"
        fi
    done < <(jq -r '(.requires // [])[]' <<<"$json")
}

# svc_wait_healthy <type> <name> <timeout>: poll the status of the component (exit 6 on failure).
svc_wait_healthy() {
    local type="$1" name="$2" timeout="$3" script out deadline u
    script="$(script_path "$type" "$name")"
    deadline=$((SECONDS + timeout))
    log_info "waiting for $name to be healthy (up to ${timeout}s)"
    while :; do
        out="$(timeout 15 bash "$script" status 2>/dev/null || true)"
        if [[ "$(jq -r '.healthy // false' <<<"$out" 2>/dev/null || true)" == true ]]; then
            return 0
        fi
        while IFS= read -r u; do
            if [[ -n "$u" ]] && svc_ctl is-failed --quiet "$u" 2>/dev/null; then
                log_error "unit $u failed while waiting for $name"
                is_test_root || journalctl -u "$u" -n 20 --no-pager >&2 || true
                return "$EXIT_VERIFY"
            fi
        done < <(svc_units "$name")
        if ((SECONDS >= deadline)); then
            log_error "$name is not healthy after ${timeout}s"
            return "$EXIT_VERIFY"
        fi
        sleep "$SVC_POLL"
    done
}

# svc_unit_op <action> <type> <name> <unit> [<implied>]: one systemctl change on one unit.
# Prints nothing; appends a row. Returns 6 when systemctl fails.
svc_unit_op() {
    local action="$1" type="$2" name="$3" unit="$4" implied="${5:-false}" result=unchanged state
    case "$action" in
    start)
        if svc_active "$unit"; then svc_row "$name" "$type" "$unit" start unchanged "$implied"; return 0; fi
        ;;
    stop)
        if ! svc_active "$unit"; then svc_row "$name" "$type" "$unit" stop unchanged "$implied"; return 0; fi
        ;;
    enable)
        state="$(svc_ctl is-enabled "$unit" 2>/dev/null || true)"
        if [[ "$state" == enabled ]]; then svc_row "$name" "$type" "$unit" enable unchanged "$implied"; return 0; fi
        ;;
    disable)
        state="$(svc_ctl is-enabled "$unit" 2>/dev/null || true)"
        if [[ "$state" != enabled ]]; then svc_row "$name" "$type" "$unit" disable unchanged "$implied"; return 0; fi
        ;;
    esac
    if ((DRY)); then
        log_info "plan: systemctl $action $unit"
        svc_row "$name" "$type" "$unit" "$action" planned "$implied"
        return 0
    fi
    log_info "systemctl $action $unit"
    if ! svc_ctl "$action" "$unit" >&2; then
        log_error "systemctl $action $unit failed"
        svc_row "$name" "$type" "$unit" "$action" failed "$implied"
        return "$EXIT_VERIFY"
    fi
    case "$action" in
    start) result=started ;;
    stop) result=stopped ;;
    enable) result=enabled ;;
    disable) result=disabled ;;
    esac
    if [[ "$action" == stop ]] && svc_active "$unit"; then
        log_error "$unit is still active after stop"
        svc_row "$name" "$type" "$unit" stop failed "$implied"
        return "$EXIT_VERIFY"
    fi
    svc_row "$name" "$type" "$unit" "$action" "$result" "$implied"
}

# svc_do <action> <type> <name> <now> <implied> <wait> <timeout>: the change on all the
# units of a component (under its lock). Return code: 0, or 6.
svc_do() {
    local action="$1" type="$2" name="$3" now="$4" implied="$5" wait="$6" timeout="$7" u rc=0 started=0 units
    units="$(svc_units "$name")"
    log_event "service $action $type $name units=$(tr '\n' ',' <<<"$units")${now:+ now=$now}"
    case "$action" in
    start)
        for u in $units; do
            svc_active "$u" || started=1
            svc_unit_op start "$type" "$name" "$u" || rc=$?
            ((rc == 0)) || return "$rc"
        done
        ;;
    stop)
        for u in $units; do svc_unit_op stop "$type" "$name" "$u" || rc=$?; done
        ;;
    enable)
        for u in $units; do svc_unit_op enable "$type" "$name" "$u" || rc=$?; done
        ((rc == 0)) || return "$rc"
        if ((now)); then
            svc_do start "$type" "$name" 0 false "$wait" "$timeout"
            return $?
        fi
        ;;
    disable)
        if ((now)); then
            for u in $units; do svc_unit_op stop "$type" "$name" "$u" "$implied" || rc=$?; done
            ((rc == 0)) || return "$rc"
        fi
        for u in $units; do svc_unit_op disable "$type" "$name" "$u" "$implied" || rc=$?; done
        ;;
    esac
    ((rc == 0)) || return "$rc"
    case "$action" in
    stop) SVC_PLANNED_DOWN+="$name " ;;
    start) SVC_PLANNED_UP+="$name " ;;
    esac
    if [[ "$action" == start ]] && ((started && wait && !DRY)); then
        if svc_wait_healthy "$type" "$name" "$timeout"; then
            jq -c --arg c "$name" 'if .component == $c and .action == "start" and .result == "started" then . + {healthy: true} else . end' "$SVC_ROWS_FILE" >"$SVC_ROWS_FILE.new" && mv "$SVC_ROWS_FILE.new" "$SVC_ROWS_FILE"
        else
            rc=$?
            jq -c --arg c "$name" 'if .component == $c and .action == "start" and .result == "started" then . + {healthy: false} else . end' "$SVC_ROWS_FILE" >"$SVC_ROWS_FILE.new" && mv "$SVC_ROWS_FILE.new" "$SVC_ROWS_FILE"
            return "$rc"
        fi
    fi
    return 0
}

# svc_status [<type> <name>]: one row per unit, the word of is-active and of is-enabled.
svc_status() {
    local t n u a e rows=() list
    if (($# >= 2)); then
        list="$1 $2"
        state_read "$2" >/dev/null 2>&1 || fail "$EXIT_PRECONDITION" "$2 is not installed"
    else
        list="$(svc_order "${1:-}" up)"
    fi
    while read -r t n; do
        [[ -n "$n" ]] || continue
        while IFS= read -r u; do
            [[ -n "$u" ]] || continue
            a="$(svc_ctl is-active "$u" 2>/dev/null || true)"
            e="$(svc_ctl is-enabled "$u" 2>/dev/null || true)"
            rows+=("$(jq -nc --arg c "$n" --arg t "$t" --arg u "$u" --arg a "${a:-unknown}" --arg e "${e:-not-found}" '{component: $c, type: $t, unit: $u, active: $a, enabled: $e}')")
        done < <(svc_units "$n")
    done <<<"$list"
    if ((_OPT_JSON)); then
        if ((${#rows[@]})); then printf '%s\n' "${rows[@]}" | jq -sc .; else echo '[]'; fi
        return 0
    fi
    printf '%-14s%-32s%-10s%s\n' COMPONENT UNIT ACTIVE ENABLED
    if ((${#rows[@]})); then
        printf '%s\n' "${rows[@]}" | jq -r '[.component, .unit, .active, .enabled] | @tsv' |
            while IFS=$'\t' read -r c u a e; do printf '%-14s%-32s%-10s%s\n' "$c" "$u" "$a" "$e"; done
    fi
}

# cmd_service <start|stop|enable|disable|status> [<type> <name> | [<type>] --all] [options]
cmd_service() {
    local sub="${1:-}" type="" name="" all=0 now=0 force=0 wait=1 timeout="" arg
    [[ -n "$sub" ]] || fail "$EXIT_USAGE" "service needs a subcommand" "start, stop, enable, disable or status"
    shift
    case "$sub" in
    start | stop | enable | disable | status) ;;
    *) fail "$EXIT_USAGE" "unknown service command '$sub'" "start, stop, enable, disable or status" ;;
    esac
    while (($#)); do
        arg="$1"
        shift
        case "$arg" in
        --all) all=1 ;;
        --now)
            [[ "$sub" == enable || "$sub" == disable ]] || fail "$EXIT_USAGE" "--now is for enable and disable"
            now=1
            ;;
        --force)
            [[ "$sub" == stop || "$sub" == disable ]] || fail "$EXIT_USAGE" "--force is for stop and disable"
            force=1
            ;;
        --no-wait)
            [[ "$sub" == start || "$sub" == enable ]] || fail "$EXIT_USAGE" "--no-wait is for start and enable"
            wait=0
            ;;
        --health-timeout)
            [[ "$sub" == start || "$sub" == enable ]] || fail "$EXIT_USAGE" "--health-timeout is for start and enable"
            timeout="${1:-}"
            [[ "$timeout" =~ ^[0-9]+$ ]] || fail "$EXIT_USAGE" "--health-timeout needs a number of seconds"
            shift
            ;;
        -*) fail "$EXIT_USAGE" "unknown option '$arg' for service $sub" ;;
        *)
            if [[ -z "$type" ]]; then type="$arg"; elif [[ -z "$name" ]]; then name="$arg"; else fail "$EXIT_USAGE" "unexpected argument '$arg'"; fi
            ;;
        esac
    done
    if [[ "$sub" == status ]]; then
        [[ -z "$type" ]] || is_type "$type" || fail "$EXIT_USAGE" "unknown component type '$type'" "types: ${TYPES[*]}"
        [[ -z "$name" || $all -eq 0 ]] || fail "$EXIT_USAGE" "--all cannot be combined with a component name"
        _require_jq
        svc_status ${type:+"$type"} ${name:+"$name"}
        return 0
    fi
    [[ -z "$type" ]] || is_type "$type" || fail "$EXIT_USAGE" "unknown component type '$type'" "types: ${TYPES[*]}"
    if ((all)); then
        [[ -z "$name" ]] || fail "$EXIT_USAGE" "--all cannot be combined with a component name"
    elif [[ -z "$name" ]]; then
        fail "$EXIT_USAGE" "service $sub needs a component" "easy-cs-ai service $sub <type> <name>, or easy-cs-ai service $sub --all"
    fi
    ((DRY)) || need_root service "$sub" "$@"
    _require_jq
    SVC_ROWS_FILE="$(mktemp)"
    local rc=0
    (svc_run "$sub" "$type" "$name" "$all" "$now" "$force" "$wait" "$timeout") || rc=$?
    if ((_OPT_JSON)); then
        jq -sc . "$SVC_ROWS_FILE"
    fi
    rm -f "$SVC_ROWS_FILE" "$SVC_ROWS_FILE.new"
    return "$rc"
}

# svc_run <sub> <type> <name> <all> <now> <force> <wait> <timeout>
svc_run() {
    local sub="$1" type="$2" name="$3" all="$4" now="$5" force="$6" wait="$7" timeout="$8"
    local list t n units dir implied action stop_on_disable rc
    # what the command does, and in which order
    local starting=0
    case "$sub" in
    start) starting=1 ;;
    enable) ((now)) && starting=1 ;;
    esac
    dir=down
    ((starting)) && dir=up
    if ((all)); then
        list="$(svc_order "$type" "$dir")"
        [[ -n "$list" ]] || { log_info "nothing installed, nothing to do"; return 0; }
        SVC_SCOPE=" $(awk '{print $2}' <<<"$list" | tr '\n' ' ') "
    else
        resolve_script "$type" "$name" >/dev/null
        state_read "$name" >/dev/null 2>&1 || fail "$EXIT_PRECONDITION" "$name is not installed"
        [[ "$(state_read "$name" | jq -r '.type')" == "$type" ]] || fail "$EXIT_USAGE" "$name is not a $type"
        list="$type $name"
    fi
    while read -r t n; do
        [[ -n "$n" ]] || continue
        units="$(svc_units "$n")"
        if [[ -z "$units" ]]; then
            if ((all)); then
                log_info "$n has no service, skipped"
                continue
            fi
            fail "$EXIT_PRECONDITION" "$n has no unit to act on"
        fi
        implied=false
        action="$sub"
        local do_now="$now"
        if [[ "$sub" == disable && "$now" == 0 ]]; then
            stop_on_disable="$(svc_describe "$t" "$n" '.service.stop_on_disable // false')"
            if [[ "$stop_on_disable" == true ]] && svc_component_active "$n"; then
                log_warn "$n: its containers restart with Docker at the next boot, stopping it too"
                do_now=1
                implied=true
                ((force)) || svc_check_stop "$n"
            fi
        elif [[ "$sub" == stop || ( "$sub" == disable && "$now" == 1 ) ]]; then
            ((force)) || svc_check_stop "$n"
        fi
        if [[ "$sub" == start || ( "$sub" == enable && "$now" == 1 ) ]]; then
            svc_check_start "$n"
        fi
        local tmo="$timeout"
        if [[ -z "$tmo" ]]; then
            tmo="$(svc_describe "$t" "$n" '.health_timeout // 60')"
            [[ "$tmo" =~ ^[0-9]+$ ]] || tmo=60
        fi
        rc=0
        if ((DRY)); then
            svc_do "$action" "$t" "$n" "$do_now" "$implied" "$wait" "$tmo" || rc=$?
        else
            with_component_lock "$t" "$n" "service-$sub" svc_do "$action" "$t" "$n" "$do_now" "$implied" "$wait" "$tmo" || rc=$?
        fi
        ((rc == 0)) || fail "$rc" "service $sub failed for $n"
    done <<<"$list"
}
