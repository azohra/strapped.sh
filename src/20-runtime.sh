
# --- Emitted script runtime (tree-shaken) -----------------------------------

emit_runtime_pkg() {
    cat <<'EOF'
PKG_MGR=''
APT_UPDATED=0

pkg_detect() {
    if [ -n "$PKG_MGR" ]; then
        return 0
    fi
    if command -v dpkg-query >/dev/null 2>&1 && command -v apt-get >/dev/null 2>&1; then
        PKG_MGR='apt'
    elif command -v apk >/dev/null 2>&1; then
        PKG_MGR='apk'
    elif command -v rpm >/dev/null 2>&1 && command -v dnf >/dev/null 2>&1; then
        PKG_MGR='dnf'
    elif command -v pacman >/dev/null 2>&1; then
        PKG_MGR='pacman'
    elif command -v brew >/dev/null 2>&1; then
        PKG_MGR='brew'
    else
        printf 'strapped: no supported package manager found (expected apt, apk, dnf, pacman, or brew)\n' >&2
        exit 1
    fi
}

pkg_has() {
    pkg_detect
    case "$PKG_MGR" in
        apt) dpkg-query -W -f='${Status}\n' "$1" 2>/dev/null | grep -Fqx 'install ok installed' ;;
        apk) apk info -e "$1" >/dev/null 2>&1 ;;
        dnf) rpm -q "$1" >/dev/null 2>&1 ;;
        pacman) pacman -Qi "$1" >/dev/null 2>&1 ;;
        brew) brew list --versions "$1" >/dev/null 2>&1 ;;
    esac
}

pkg_install() {
    pkg_detect
    case "$PKG_MGR" in
        apt)
            if [ "$APT_UPDATED" -eq 0 ]; then
                DEBIAN_FRONTEND=noninteractive apt-get update -qq
                APT_UPDATED=1
            fi
            DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "$@"
            ;;
        apk) apk add --no-cache "$@" ;;
        dnf) dnf install -y "$@" ;;
        pacman) pacman -S --noconfirm --needed "$@" ;;
        brew) brew install "$@" ;;
    esac
}

EOF
}

emit_runtime_path_mode() {
    cat <<'EOF'
path_mode() {
    _pm_m=$(stat -c '%a' "$1" 2>/dev/null || stat -f '%Mp%Lp' "$1")
    while [ "${#_pm_m}" -gt 1 ]; do
        case "$_pm_m" in
            0*) _pm_m=${_pm_m#0} ;;
            *) break ;;
        esac
    done
    printf '%s\n' "$_pm_m"
}

EOF
}

emit_runtime_path_owner() {
    cat <<'EOF'
path_has_owner() {
    _pho_path=$1
    _pho_want=$2
    case "$_pho_want" in
        *:*)
            _pho_got=$(stat -c '%U:%G %u:%g' "$_pho_path" 2>/dev/null || stat -f '%Su:%Sg %u:%g' "$_pho_path")
            ;;
        *)
            _pho_got=$(stat -c '%U %u' "$_pho_path" 2>/dev/null || stat -f '%Su %u' "$_pho_path")
            ;;
    esac
    [ "${_pho_got% *}" = "$_pho_want" ] || [ "${_pho_got#* }" = "$_pho_want" ]
}

EOF
}

emit_runtime_write_file() {
    cat <<'EOF'
write_file_atomic() {
    _wfa_dest=$1
    _wfa_mode=${2:-}
    _wfa_owner=${3:-}
    _wfa_dir=$(dirname "$_wfa_dest")
    mkdir -p "$_wfa_dir"
    _wfa_tmp=$(mktemp "$_wfa_dir/.strapped.XXXXXX")
    if ! cat >"$_wfa_tmp"; then
        rm -f "$_wfa_tmp"
        return 1
    fi
    if [ -z "$_wfa_mode" ]; then
        if [ -e "$_wfa_dest" ]; then
            _wfa_mode=$(path_mode "$_wfa_dest")
        else
            _wfa_mode=$(printf '%04o' "$((0666 & ~0$(umask)))")
        fi
    fi
    if ! chmod "$_wfa_mode" "$_wfa_tmp"; then
        rm -f "$_wfa_tmp"
        return 1
    fi
    if [ -n "$_wfa_owner" ]; then
        if ! chown "$_wfa_owner" "$_wfa_tmp"; then
            rm -f "$_wfa_tmp"
            return 1
        fi
    fi
    if ! mv -f "$_wfa_tmp" "$_wfa_dest"; then
        rm -f "$_wfa_tmp"
        return 1
    fi
}

EOF
}

emit_runtime_append_line() {
    cat <<'EOF'
append_line() {
    _al_path=$1
    _al_line=$2
    mkdir -p "$(dirname "$_al_path")"
    if [ -s "$_al_path" ] && [ "$(tail -c 1 "$_al_path" | wc -l)" -eq 0 ]; then
        printf '\n' >>"$_al_path"
    fi
    printf '%s\n' "$_al_line" >>"$_al_path"
}

EOF
}

emit_runtime_git() {
    if [ "$NEED_GIT_REF" -eq 1 ]; then
        cat <<'EOF'
git_at_ref() {
    _gar_dest=$1
    _gar_ref=$2
    [ -d "$_gar_dest/.git" ] || return 1
    _gar_head=$(git -C "$_gar_dest" rev-parse HEAD 2>/dev/null) || return 1
    _gar_want=$(git -C "$_gar_dest" rev-parse --verify "${_gar_ref}^{commit}" 2>/dev/null \
        || git -C "$_gar_dest" rev-parse --verify "origin/${_gar_ref}^{commit}" 2>/dev/null) || return 1
    [ "$_gar_head" = "$_gar_want" ]
}

EOF
    fi
    cat <<'EOF'
git_sync() {
    _gs_repo=$1
    _gs_dest=$2
    _gs_ref=${3:-}
    if [ ! -d "$_gs_dest/.git" ]; then
        mkdir -p "$(dirname "$_gs_dest")"
        git clone "$_gs_repo" "$_gs_dest"
    else
        git -C "$_gs_dest" fetch --all --tags --prune
    fi
    if [ -n "$_gs_ref" ]; then
        if git -C "$_gs_dest" show-ref --verify --quiet "refs/remotes/origin/$_gs_ref"; then
            git -C "$_gs_dest" checkout -B "$_gs_ref" "origin/$_gs_ref"
        else
            git -C "$_gs_dest" checkout "$_gs_ref"
        fi
    fi
}

EOF
}

emit_runtime_svc() {
    cat <<'EOF'
SVC_MGR=''

svc_detect() {
    if [ -n "$SVC_MGR" ]; then
        return 0
    fi
    if command -v systemctl >/dev/null 2>&1; then
        SVC_MGR='systemd'
    elif command -v rc-service >/dev/null 2>&1 && command -v rc-update >/dev/null 2>&1; then
        SVC_MGR='openrc'
    else
        printf 'strapped: no supported service manager found (expected systemctl or rc-service)\n' >&2
        exit 1
    fi
}

svc_openrc_enabled() {
    rc-update show default 2>/dev/null | awk -v s="$1" '$1 == s { f = 1 } END { exit !f }'
}

svc_check() {
    svc_detect
    _sc_name=$1
    _sc_state=$2
    case "$SVC_MGR" in
        systemd)
            case "$_sc_state" in
                running|started) systemctl is-active --quiet "$_sc_name" ;;
                stopped) ! systemctl is-active --quiet "$_sc_name" ;;
                enabled) systemctl is-enabled --quiet "$_sc_name" && systemctl is-active --quiet "$_sc_name" ;;
                disabled) ! systemctl is-enabled --quiet "$_sc_name" && ! systemctl is-active --quiet "$_sc_name" ;;
            esac
            ;;
        openrc)
            case "$_sc_state" in
                running|started) rc-service "$_sc_name" status >/dev/null 2>&1 ;;
                stopped) ! rc-service "$_sc_name" status >/dev/null 2>&1 ;;
                enabled) svc_openrc_enabled "$_sc_name" && rc-service "$_sc_name" status >/dev/null 2>&1 ;;
                disabled) ! svc_openrc_enabled "$_sc_name" && ! rc-service "$_sc_name" status >/dev/null 2>&1 ;;
            esac
            ;;
    esac
}

svc_apply() {
    svc_detect
    _sa_name=$1
    _sa_state=$2
    case "$SVC_MGR" in
        systemd)
            case "$_sa_state" in
                running|started) systemctl start "$_sa_name" ;;
                stopped) systemctl stop "$_sa_name" ;;
                enabled) systemctl enable --now "$_sa_name" ;;
                disabled) systemctl disable --now "$_sa_name" ;;
            esac
            ;;
        openrc)
            case "$_sa_state" in
                running|started) rc-service "$_sa_name" start ;;
                stopped) rc-service "$_sa_name" stop ;;
                enabled) rc-update add "$_sa_name" default && rc-service "$_sa_name" start ;;
                disabled)
                    rc-service "$_sa_name" stop 2>/dev/null || true
                    if svc_openrc_enabled "$_sa_name"; then
                        rc-update del "$_sa_name" default
                    fi
                    ;;
            esac
            ;;
    esac
}

EOF
}

emit_runtime_require_cmd() {
    cat <<'EOF'
require_cmd() {
    if ! command -v "$1" >/dev/null 2>&1; then
        printf 'strapped: step %s requires %s on PATH\n' "$2" "$1" >&2
        return 1
    fi
}

EOF
}

emit_runtime_handlers() {
    while IFS='	' read -r _erh_idx _erh_id _erh_name; do
        if grep -Fqx -- "$_erh_name" "$COMPILE_DIR/used_handlers.txt"; then
            printf 'NOTIFY_%s=0\n' "$_erh_id"
        fi
    done <"$COMPILE_DIR/handlers.tsv"
    printf '\n'

    while IFS='	' read -r _erh_idx _erh_id _erh_name; do
        if grep -Fqx -- "$_erh_name" "$COMPILE_DIR/used_handlers.txt"; then
            printf 'handler_apply_%s() {\n' "$_erh_idx"
            indent_body <"$COMPILE_DIR/handler_body_${_erh_idx}.tmp"
            printf '}\n\n'
        fi
    done <"$COMPILE_DIR/handlers.tsv"

    printf 'run_handlers() {\n'
    while IFS='	' read -r _erh_idx _erh_id _erh_name; do
        if grep -Fqx -- "$_erh_name" "$COMPILE_DIR/used_handlers.txt"; then
            _erh_q=$(sh_quote "$_erh_name")
            printf "    if [ \"\$NOTIFY_%s\" -eq 1 ]; then\n" "$_erh_id"
            printf '        step_begin %s\n' "$(sh_quote "handler:$_erh_name")"
            printf '        handler_apply_%s\n' "$_erh_idx"
            printf "        step_finish 'handler' %s\n" "$_erh_q"
            printf '    fi\n'
        fi
    done <"$COMPILE_DIR/handlers.tsv"
    printf '}\n\n'
}

emit_runtime_step_helpers() {
    cat <<'EOF'
step_select() {
    if [ -n "$ONLY_STEP" ] && [ "$ONLY_STEP" != "$1" ]; then
        return 1
    fi
    MATCHED_STEPS=$((MATCHED_STEPS + 1))
    return 0
}

step_should_apply() {
    case "$MODE" in
        check)
            printf '[drift] %s\n' "$1"
            DRIFT=1
            return 1
            ;;
        dry-run)
            printf '[would-run] %s\n' "$1"
            DRIFT=1
            return 1
            ;;
        apply)
            return 0
            ;;
    esac
}

step_begin() {
    CURRENT_STEP=$1
    if [ "$VERBOSE" -eq 0 ]; then
        CURRENT_LOG=$(mktemp "${TMPDIR:-/tmp}/strapped.XXXXXX")
        exec 3>&1 4>&2 >"$CURRENT_LOG" 2>&1
    fi
}

step_finish() {
    if [ "$VERBOSE" -eq 0 ]; then
        exec 1>&3 2>&4 3>&- 4>&-
        rm -f "$CURRENT_LOG"
        CURRENT_LOG=''
    fi
    CURRENT_STEP=''
    printf '[%s] %s\n' "$1" "$2"
}

EOF
}

emit_script() {
    _es_recipe_base=$1

    printf '#!/bin/sh\n'
    printf '# Generated by strapped %s from %s\n' "$STRAPPED_VERSION" "$_es_recipe_base"
    printf '# Do not edit by hand; update the recipe and re-run strapped compile.\n'
    printf 'set -eu\n\n'

    cat <<'EOF'
MODE='apply'
ONLY_STEP=''
VERBOSE=0
DRIFT=0
MATCHED_STEPS=0
CURRENT_STEP=''
CURRENT_LOG=''

EOF

    printf 'usage() {\n'
    printf '    cat <<'\''USAGE'\''\n'
    printf 'Usage: %s [options]\n\n' "$RECIPE_NAME"
    printf 'Options:\n'
    printf '  --check         Check state without changing anything (exit 0 converged, 2 drift, 1 error)\n'
    printf '  --dry-run       List steps that would run without applying them (exit 2 on drift)\n'
    printf '  --only <step>   Run only the named step\n'
    printf '  --verbose       Show command output while applying\n'
    printf '  -h, --help      Show this help\n'
    if [ -s "$COMPILE_DIR/step_names.txt" ]; then
        printf '\nSteps:\n'
        while IFS= read -r _es_sname; do
            printf '  %s\n' "$_es_sname"
        done <"$COMPILE_DIR/step_names.txt"
    fi
    printf 'USAGE\n'
    printf '}\n\n'

    cat <<'EOF'
while [ $# -gt 0 ]; do
    case "$1" in
        --check)
            MODE='check'
            ;;
        --dry-run)
            MODE='dry-run'
            ;;
        --only)
            shift
            if [ $# -eq 0 ]; then
                printf 'strapped: --only requires a step name\n' >&2
                exit 1
            fi
            ONLY_STEP=$1
            ;;
        --only=*)
            ONLY_STEP=${1#--only=}
            ;;
        --verbose)
            VERBOSE=1
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            printf 'strapped: unknown option: %s (try --help)\n' "$1" >&2
            exit 1
            ;;
    esac
    shift
done

EOF

    case "$RECIPE_TARGET" in
        linux)
            cat <<'EOF'
if [ "$(uname -s)" != 'Linux' ]; then
    printf 'strapped: script targets linux, but this host is %s\n' "$(uname -s)" >&2
    exit 1
fi

EOF
            ;;
        darwin)
            cat <<'EOF'
if [ "$(uname -s)" != 'Darwin' ]; then
    printf 'strapped: script targets darwin, but this host is %s\n' "$(uname -s)" >&2
    exit 1
fi

EOF
            ;;
    esac

    if [ -s "$COMPILE_DIR/env_required.txt" ]; then
        while IFS= read -r _es_var; do
            printf "if [ -z \"\${%s:-}\" ]; then\n" "$_es_var"
            printf '    printf '\''strapped: required environment variable %%s is unset or empty\\n'\'' %s >&2\n' "$(sh_quote "$_es_var")"
            printf '    exit 1\n'
            printf 'fi\n'
        done <"$COMPILE_DIR/env_required.txt"
        printf '\n'
    fi

    cat <<'EOF'
trap '
    if [ -n "$CURRENT_STEP" ]; then
        if [ -n "$CURRENT_LOG" ]; then
            exec 1>&3 2>&4 3>&- 4>&-
        fi
        printf "[error] %s\n" "$CURRENT_STEP" >&2
        if [ -n "$CURRENT_LOG" ] && [ -s "$CURRENT_LOG" ]; then
            cat "$CURRENT_LOG" >&2
        fi
        rm -f "$CURRENT_LOG"
        exit 1
    fi
' EXIT

EOF

    [ "$NEED_PKG" -eq 1 ] && emit_runtime_pkg
    [ "$NEED_PATH_MODE" -eq 1 ] && emit_runtime_path_mode
    [ "$NEED_PATH_OWNER" -eq 1 ] && emit_runtime_path_owner
    [ "$NEED_WRITE_FILE" -eq 1 ] && emit_runtime_write_file
    [ "$NEED_APPEND_LINE" -eq 1 ] && emit_runtime_append_line
    [ "$NEED_GIT_SYNC" -eq 1 ] && emit_runtime_git
    [ "$NEED_SVC" -eq 1 ] && emit_runtime_svc
    [ "$NEED_REQUIRE_CMD" -eq 1 ] && emit_runtime_require_cmd
    [ "$NEED_HANDLERS" -eq 1 ] && emit_runtime_handlers

    if [ "$STEP_COUNT" -gt 0 ]; then
        emit_runtime_step_helpers
        cat "$COMPILE_DIR/steps.sh"
        cat "$COMPILE_DIR/calls.sh"
    fi

    cat <<'EOF'
if [ -n "$ONLY_STEP" ] && [ "$MATCHED_STEPS" -eq 0 ]; then
    printf 'strapped: unknown step %s (run --help to list steps)\n' "$ONLY_STEP" >&2
    exit 1
fi
EOF

    if [ "$NEED_HANDLERS" -eq 1 ]; then
        cat <<'EOF'

if [ "$MODE" = 'apply' ]; then
    run_handlers
fi
EOF
    fi

    cat <<'EOF'

if [ "$DRIFT" -ne 0 ]; then
    exit 2
fi
exit 0
EOF
}
