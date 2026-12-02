#!/bin/sh
# strapped.sh — compile YAML machine recipes to POSIX /bin/sh
set -eu

STRAPPED_VERSION='2.0.0'
COMPILE_DIR=''
CLI_TMP=''
ERR_EXIT=1

die() {
    printf 'strapped: %s\n' "$*" >&2
    exit "$ERR_EXIT"
}

require_ysh() {
    command -v ysh >/dev/null 2>&1 || die 'ysh not found on PATH (install azohra/yaml.sh v1.19.0)'
}

is_valid_ident() {
    case $1 in
        ''|[0-9]*|*[!A-Za-z0-9_]*) return 1 ;;
        *) return 0 ;;
    esac
}

safe_id() {
    printf '%s' "$1" | tr '[:lower:]' '[:upper:]' | sed 's/[^A-Z0-9_]/_/g'
}

normalize_mode() {
    _nm_raw=$1
    case $_nm_raw in
        ''|*[!0-7]*) die "invalid octal mode '$_nm_raw' (expected 3 or 4 octal digits, e.g. 0644)" ;;
    esac
    if [ "${#_nm_raw}" -lt 3 ] || [ "${#_nm_raw}" -gt 4 ]; then
        die "invalid octal mode '$_nm_raw' (expected 3 or 4 octal digits, e.g. 0644)"
    fi
    _nm_out=$_nm_raw
    while [ "${#_nm_out}" -gt 1 ]; do
        case $_nm_out in
            0*) _nm_out=${_nm_out#0} ;;
            *) break ;;
        esac
    done
    printf '%s' "$_nm_out"
}

sh_escape_dq() {
    awk 'BEGIN {
        s = ARGV[1]
        out = ""
        n = length(s)
        for (i = 1; i <= n; i++) {
            c = substr(s, i, 1)
            if (c == "\\" || c == "\"" || c == "$" || c == "`") out = out "\\" c
            else out = out c
        }
        printf "%s", out
        exit
    }' "$1"
}

sh_quote() {
    _sq_s=$1
    case $_sq_s in
        *'$'*|*'`'*)
            # Double-quote strings containing $ or ` so shellcheck SC2016 stays silent
            # while preserving exact literal bytes.
            printf '"%s"' "$(sh_escape_dq "$_sq_s")"
            ;;
        *)
            _sq_out="'"
            while :; do
                case $_sq_s in
                    *"'"*)
                        _sq_out="${_sq_out}${_sq_s%%\'*}'\\''"
                        _sq_s=${_sq_s#*\'}
                        ;;
                    *)
                        _sq_out="${_sq_out}${_sq_s}'"
                        break
                        ;;
                esac
            done
            printf '%s' "$_sq_out"
            ;;
    esac
}

sh_quote_path() {
    _sqp_p=$1
    case $_sqp_p in
        [~])
            printf "\"\${HOME}\""
            ;;
        [~]/*)
            _sqp_rest=${_sqp_p#*/}
            printf "\"\${HOME}/%s\"" "$(sh_escape_dq "$_sqp_rest")"
            ;;
        *)
            sh_quote "$_sqp_p"
            ;;
    esac
}

resolve_rel_path() {
    _rrp_base=$1
    _rrp_path=$2
    case $_rrp_path in
        /*) printf '%s' "$_rrp_path" ;;
        *) printf '%s/%s' "$_rrp_base" "$_rrp_path" ;;
    esac
}

indent_body() {
    awk '{
        if ($0 == "") print ""
        else print "    " $0
    }'
}

heredoc_delim_for_file() {
    _hdf_num=$1
    _hdf_file=$2
    _hdf_base="EOF_STRAPPED_${_hdf_num}"
    _hdf_cand=$_hdf_base
    _hdf_try=0
    while grep -Fqx -- "$_hdf_cand" "$_hdf_file" 2>/dev/null; do
        _hdf_try=$((_hdf_try + 1))
        _hdf_cand="${_hdf_base}_${_hdf_try}"
    done
    printf '%s' "$_hdf_cand"
}
