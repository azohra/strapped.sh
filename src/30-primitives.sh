
# --- Primitive, custom strap, and handler compilers -------------------------

check_allowed_keys() {
    _cak_expr=$1
    _cak_yaml=$2
    _cak_ctx=$3
    _cak_list=$4
    _cak_allowed=" $_cak_list "
    ysh_keys "$_cak_expr" "$_cak_yaml" >"$COMPILE_DIR/check_keys.tmp"
    while IFS= read -r _cak_k; do
        [ -n "$_cak_k" ] || continue
        case "$_cak_allowed" in
            *" $_cak_k "*) ;;
            *) die "$_cak_ctx: unknown key '$_cak_k' (expected one of: $_cak_list)" ;;
        esac
    done <"$COMPILE_DIR/check_keys.tmp"
}

register_step_name() {
    _rsn_base=$1
    _rsn_cand=$_rsn_base
    _rsn_n=1
    while grep -Fqx -- "$_rsn_cand" "$COMPILE_DIR/step_names.txt" 2>/dev/null; do
        _rsn_n=$((_rsn_n + 1))
        _rsn_cand="${_rsn_base}#${_rsn_n}"
    done
    printf '%s\n' "$_rsn_cand" >>"$COMPILE_DIR/step_names.txt"
    printf '%s' "$_rsn_cand"
}

handler_id_for_name() {
    awk -F '\t' -v name="$1" '$3 == name { print $2; found = 1; exit } END { if (!found) exit 1 }' \
        "$COMPILE_DIR/handlers.tsv"
}

add_notify_handler() {
    _anh_h=$1
    _anh_id=$(handler_id_for_name "$_anh_h") || die "undefined handler '$_anh_h' in notify (define it under handlers:)"
    printf '%s\n' "$_anh_h" >>"$COMPILE_DIR/used_handlers.txt"
    printf 'NOTIFY_%s=1\n' "$_anh_id" >>"$COMPILE_DIR/step_notify.tmp"
}

read_notify_list() {
    _rna_expr=$1
    _rna_yaml=$2
    : >"$COMPILE_DIR/step_notify.tmp"
    _rna_type=$(ysh_type "$_rna_expr" "$_rna_yaml")
    case "$_rna_type" in
        null)
            ;;
        string)
            add_notify_handler "$(ysh_scalar "$_rna_expr" "$_rna_yaml")"
            ;;
        sequence)
            _rna_len=$(ysh_len "$_rna_expr" "$_rna_yaml")
            _rna_i=0
            while [ "$_rna_i" -lt "$_rna_len" ]; do
                [ "$(ysh_type "${_rna_expr}[${_rna_i}]" "$_rna_yaml")" = 'string' ] \
                    || die 'notify entries must be strings'
                add_notify_handler "$(ysh_scalar "${_rna_expr}[${_rna_i}]" "$_rna_yaml")"
                _rna_i=$((_rna_i + 1))
            done
            ;;
        *)
            die 'notify must be a handler name or list of handler names'
            ;;
    esac
}

# Allocate STEP_COUNT / STEP_NAME and record notify assignments for a step.
# $1: optional item expr (empty to skip name/notify lookup), $2: yaml, $3: default name, $4: 'override' to honour item.name
prepare_step() {
    _ps_item=$1
    _ps_yaml=$2
    _ps_default=$3
    _ps_mode=${4:-override}

    if [ -n "$_ps_item" ]; then
        read_notify_list "${_ps_item}.notify" "$_ps_yaml"
        if [ "$_ps_mode" = 'override' ] && [ "$(ysh_type "${_ps_item}.name" "$_ps_yaml")" = 'string' ]; then
            _ps_base=$(ysh_scalar "${_ps_item}.name" "$_ps_yaml")
            [ -n "$_ps_base" ] || die "${_ps_item}.name must not be empty"
        else
            _ps_base=$_ps_default
        fi
    else
        : >"$COMPILE_DIR/step_notify.tmp"
        _ps_base=$_ps_default
    fi

    STEP_COUNT=$((STEP_COUNT + 1))
    STEP_NAME=$(register_step_name "$_ps_base")
}

emit_step() {
    _es_qname=$(sh_quote "$STEP_NAME")
    {
        printf 'if step_select %s; then\n' "$_es_qname"
        printf '    if step_check_%s >/dev/null; then\n' "$STEP_COUNT"
        printf '        printf '\''[ok] %%s\\n'\'' %s\n' "$_es_qname"
        printf '    elif step_should_apply %s; then\n' "$_es_qname"
        printf '        step_begin %s\n' "$_es_qname"
        printf '        step_apply_%s\n' "$STEP_COUNT"
        printf "        step_finish 'changed' %s\n" "$_es_qname"
        if [ -s "$COMPILE_DIR/step_notify.tmp" ]; then
            while IFS= read -r _es_line; do
                printf '        %s\n' "$_es_line"
            done <"$COMPILE_DIR/step_notify.tmp"
        fi
        printf '    fi\n'
        printf 'fi\n\n'
    } >>"$COMPILE_DIR/calls.sh"
}

load_handlers() {
    _lh_yaml=$1
    _lh_type=$(ysh_type '.handlers' "$_lh_yaml")
    [ "$_lh_type" = 'null' ] && return 0
    [ "$_lh_type" = 'mapping' ] || die 'handlers must be a mapping'

    _lh_idx=0
    ysh_keys '.handlers' "$_lh_yaml" >"$COMPILE_DIR/handler_keys.txt"
    while IFS= read -r _lh_name; do
        [ -n "$_lh_name" ] || continue
        _lh_idx=$((_lh_idx + 1))
        _lh_kexpr=".handlers$(ysh_key "$_lh_name")"
        [ "$(ysh_type "$_lh_kexpr" "$_lh_yaml")" = 'mapping' ] || die "handler '$_lh_name' must be a mapping"
        check_allowed_keys "$_lh_kexpr" "$_lh_yaml" "handler '$_lh_name'" 'apply'
        [ "$(ysh_type "${_lh_kexpr}.apply" "$_lh_yaml")" = 'string' ] \
            || die "handler '$_lh_name' requires an 'apply' command string"

        _lh_id=$(safe_id "$_lh_name")
        if grep -Fqx -- "$_lh_id" "$COMPILE_DIR/handler_ids.txt" 2>/dev/null; then
            _lh_id="${_lh_id}_${_lh_idx}"
        fi
        printf '%s\n' "$_lh_id" >>"$COMPILE_DIR/handler_ids.txt"
        printf '%s\t%s\t%s\n' "$_lh_idx" "$_lh_id" "$_lh_name" >>"$COMPILE_DIR/handlers.tsv"

        ysh_read_raw_file "${_lh_kexpr}.apply" "$_lh_yaml" "$COMPILE_DIR/handler_body_${_lh_idx}.tmp"
        [ -s "$COMPILE_DIR/handler_body_${_lh_idx}.tmp" ] || die "handler '$_lh_name'.apply must not be empty"
    done <"$COMPILE_DIR/handler_keys.txt"
}

emit_pkg_case() {
    _epc_default=$1
    _epc_apt=$2
    _epc_apk=$3
    _epc_dnf=$4
    _epc_pacman=$5
    _epc_brew=$6
    printf '    pkg_detect\n'
    printf "    case \"\$PKG_MGR\" in\n"
    [ -n "$_epc_apt" ] && [ "$_epc_apt" != "$_epc_default" ] && printf '        apt) _p=%s ;;\n' "$(sh_quote "$_epc_apt")"
    [ -n "$_epc_apk" ] && [ "$_epc_apk" != "$_epc_default" ] && printf '        apk) _p=%s ;;\n' "$(sh_quote "$_epc_apk")"
    [ -n "$_epc_dnf" ] && [ "$_epc_dnf" != "$_epc_default" ] && printf '        dnf) _p=%s ;;\n' "$(sh_quote "$_epc_dnf")"
    [ -n "$_epc_pacman" ] && [ "$_epc_pacman" != "$_epc_default" ] && printf '        pacman) _p=%s ;;\n' "$(sh_quote "$_epc_pacman")"
    [ -n "$_epc_brew" ] && [ "$_epc_brew" != "$_epc_default" ] && printf '        brew) _p=%s ;;\n' "$(sh_quote "$_epc_brew")"
    printf '        *) _p=%s ;;\n' "$(sh_quote "$_epc_default")"
    printf '    esac\n'
}

compile_packages() {
    _cp_yaml=$1
    [ "$(ysh_type '.packages' "$_cp_yaml")" = 'sequence' ] || die 'packages must be a list'

    NEED_PKG=1
    _cp_len=$(ysh_len '.packages' "$_cp_yaml")
    _cp_i=0
    while [ "$_cp_i" -lt "$_cp_len" ]; do
        _cp_item=".packages[${_cp_i}]"
        _cp_itype=$(ysh_type "$_cp_item" "$_cp_yaml")
        _cp_apt=''; _cp_apk=''; _cp_dnf=''; _cp_pacman=''; _cp_brew=''

        case "$_cp_itype" in
            string)
                _cp_name=$(ysh_scalar "$_cp_item" "$_cp_yaml")
                [ -n "$_cp_name" ] || die "packages[$_cp_i] must not be empty"
                prepare_step '' "$_cp_yaml" "package:$_cp_name" 'fixed'
                ;;
            mapping)
                check_allowed_keys "$_cp_item" "$_cp_yaml" "packages[$_cp_i]" 'name apt apk dnf pacman brew notify'
                [ "$(ysh_type "${_cp_item}.name" "$_cp_yaml")" = 'string' ] \
                    || die "packages[$_cp_i] mapping requires 'name'"
                _cp_name=$(ysh_scalar "${_cp_item}.name" "$_cp_yaml")
                [ -n "$_cp_name" ] || die "packages[$_cp_i].name must not be empty"
                for _cp_mgr in apt apk dnf pacman brew; do
                    _cp_mt=$(ysh_type "${_cp_item}.${_cp_mgr}" "$_cp_yaml")
                    if [ "$_cp_mt" = 'string' ]; then
                        _cp_mv=$(ysh_scalar "${_cp_item}.${_cp_mgr}" "$_cp_yaml")
                        case "$_cp_mgr" in
                            apt) _cp_apt=$_cp_mv ;;
                            apk) _cp_apk=$_cp_mv ;;
                            dnf) _cp_dnf=$_cp_mv ;;
                            pacman) _cp_pacman=$_cp_mv ;;
                            brew) _cp_brew=$_cp_mv ;;
                        esac
                    elif [ "$_cp_mt" != 'null' ]; then
                        die "packages[$_cp_i].$_cp_mgr must be a string"
                    fi
                done
                prepare_step "$_cp_item" "$_cp_yaml" "package:$_cp_name" 'fixed'
                ;;
            *)
                die "packages[$_cp_i] must be a string or mapping"
                ;;
        esac

        _cp_has_diff=0
        for _cp_ov in "$_cp_apt" "$_cp_apk" "$_cp_dnf" "$_cp_pacman" "$_cp_brew"; do
            if [ -n "$_cp_ov" ] && [ "$_cp_ov" != "$_cp_name" ]; then
                _cp_has_diff=1
            fi
        done

        if [ "$_cp_has_diff" -eq 1 ]; then
            {
                printf 'step_check_%s() {\n' "$STEP_COUNT"
                emit_pkg_case "$_cp_name" "$_cp_apt" "$_cp_apk" "$_cp_dnf" "$_cp_pacman" "$_cp_brew"
                printf "    pkg_has \"\$_p\"\n"
                printf '}\n\n'
                printf 'step_apply_%s() {\n' "$STEP_COUNT"
                emit_pkg_case "$_cp_name" "$_cp_apt" "$_cp_apk" "$_cp_dnf" "$_cp_pacman" "$_cp_brew"
                printf "    pkg_install \"\$_p\"\n"
                printf '}\n\n'
            } >>"$COMPILE_DIR/steps.sh"
        else
            _cp_q=$(sh_quote "$_cp_name")
            {
                printf 'step_check_%s() {\n' "$STEP_COUNT"
                printf '    pkg_has %s\n' "$_cp_q"
                printf '}\n\n'
                printf 'step_apply_%s() {\n' "$STEP_COUNT"
                printf '    pkg_install %s\n' "$_cp_q"
                printf '}\n\n'
            } >>"$COMPILE_DIR/steps.sh"
        fi
        emit_step
        _cp_i=$((_cp_i + 1))
    done
}

compile_dirs() {
    _cd_yaml=$1
    [ "$(ysh_type '.dirs' "$_cd_yaml")" = 'sequence' ] || die 'dirs must be a list'

    _cd_len=$(ysh_len '.dirs' "$_cd_yaml")
    _cd_i=0
    while [ "$_cd_i" -lt "$_cd_len" ]; do
        _cd_item=".dirs[${_cd_i}]"
        [ "$(ysh_type "$_cd_item" "$_cd_yaml")" = 'mapping' ] || die "dirs[$_cd_i] must be a mapping"
        check_allowed_keys "$_cd_item" "$_cd_yaml" "dirs[$_cd_i]" 'name path mode owner notify'
        [ "$(ysh_type "${_cd_item}.path" "$_cd_yaml")" = 'string' ] || die "dirs[$_cd_i] requires 'path'"

        _cd_path=$(ysh_scalar "${_cd_item}.path" "$_cd_yaml")
        [ -n "$_cd_path" ] || die "dirs[$_cd_i].path must not be empty"
        _cd_qp=$(sh_quote_path "$_cd_path")

        _cd_mode=''; _cd_norm_mode=''
        _cd_mtype=$(ysh_type "${_cd_item}.mode" "$_cd_yaml")
        if [ "$_cd_mtype" = 'string' ] || [ "$_cd_mtype" = 'integer' ]; then
            _cd_mode=$(ysh_scalar "${_cd_item}.mode" "$_cd_yaml")
            _cd_norm_mode=$(normalize_mode "$_cd_mode")
            NEED_PATH_MODE=1
        elif [ "$_cd_mtype" != 'null' ]; then
            die "dirs[$_cd_i].mode must be an octal mode string (e.g. \"0750\")"
        fi

        _cd_owner=''
        _cd_otype=$(ysh_type "${_cd_item}.owner" "$_cd_yaml")
        if [ "$_cd_otype" = 'string' ]; then
            _cd_owner=$(ysh_scalar "${_cd_item}.owner" "$_cd_yaml")
            NEED_PATH_OWNER=1
        elif [ "$_cd_otype" != 'null' ]; then
            die "dirs[$_cd_i].owner must be a string"
        fi

        prepare_step "$_cd_item" "$_cd_yaml" "dir:$_cd_path"

        {
            printf 'step_check_%s() {\n' "$STEP_COUNT"
            if [ -n "$_cd_norm_mode" ] || [ -n "$_cd_owner" ]; then
                printf '    [ -d %s ] || return 1\n' "$_cd_qp"
            else
                printf '    [ -d %s ]\n' "$_cd_qp"
            fi
            if [ -n "$_cd_norm_mode" ]; then
                if [ -n "$_cd_owner" ]; then
                    printf "    [ \"\$(path_mode %s)\" = %s ] || return 1\n" "$_cd_qp" "$(sh_quote "$_cd_norm_mode")"
                else
                    printf "    [ \"\$(path_mode %s)\" = %s ]\n" "$_cd_qp" "$(sh_quote "$_cd_norm_mode")"
                fi
            fi
            if [ -n "$_cd_owner" ]; then
                printf '    path_has_owner %s %s\n' "$_cd_qp" "$(sh_quote "$_cd_owner")"
            fi
            printf '}\n\n'

            printf 'step_apply_%s() {\n' "$STEP_COUNT"
            printf '    mkdir -p %s\n' "$_cd_qp"
            if [ -n "$_cd_mode" ]; then
                printf '    chmod %s %s\n' "$(sh_quote "$_cd_mode")" "$_cd_qp"
            fi
            if [ -n "$_cd_owner" ]; then
                printf '    chown %s %s\n' "$(sh_quote "$_cd_owner")" "$_cd_qp"
            fi
            printf '}\n\n'
        } >>"$COMPILE_DIR/steps.sh"

        emit_step
        _cd_i=$((_cd_i + 1))
    done
}

compile_files() {
    _cf_yaml=$1
    [ "$(ysh_type '.files' "$_cf_yaml")" = 'sequence' ] || die 'files must be a list'

    NEED_WRITE_FILE=1
    NEED_PATH_MODE=1
    _cf_len=$(ysh_len '.files' "$_cf_yaml")
    _cf_i=0
    while [ "$_cf_i" -lt "$_cf_len" ]; do
        _cf_item=".files[${_cf_i}]"
        [ "$(ysh_type "$_cf_item" "$_cf_yaml")" = 'mapping' ] || die "files[$_cf_i] must be a mapping"
        check_allowed_keys "$_cf_item" "$_cf_yaml" "files[$_cf_i]" 'name path content src mode owner notify'
        [ "$(ysh_type "${_cf_item}.path" "$_cf_yaml")" = 'string' ] || die "files[$_cf_i] requires 'path'"

        _cf_path=$(ysh_scalar "${_cf_item}.path" "$_cf_yaml")
        [ -n "$_cf_path" ] || die "files[$_cf_i].path must not be empty"
        _cf_qp=$(sh_quote_path "$_cf_path")

        _cf_ctype=$(ysh_type "${_cf_item}.content" "$_cf_yaml")
        _cf_stype=$(ysh_type "${_cf_item}.src" "$_cf_yaml")
        if [ "$_cf_ctype" != 'null' ] && [ "$_cf_stype" != 'null' ]; then
            die "files[$_cf_i] cannot specify both 'content' and 'src'"
        fi
        if [ "$_cf_ctype" = 'null' ] && [ "$_cf_stype" = 'null' ]; then
            die "files[$_cf_i] must specify either 'content' or 'src'"
        fi

        _cf_body="$COMPILE_DIR/file_body.tmp"
        if [ "$_cf_stype" != 'null' ]; then
            [ "$_cf_stype" = 'string' ] || die "files[$_cf_i].src must be a string"
            _cf_src_rel=$(ysh_scalar "${_cf_item}.src" "$_cf_yaml")
            _cf_src_full=$(resolve_rel_path "$RECIPE_DIR" "$_cf_src_rel")
            [ -f "$_cf_src_full" ] && [ -r "$_cf_src_full" ] || die "files[$_cf_i].src not readable: $_cf_src_full"
            if has_secret_pattern "$_cf_src_full"; then
                die "secret guardrail: hardcoded secret or private key in '$_cf_src_full'; pass it via strapped.env_required and reference \${VAR:?missing} in steps, handlers, or strap params (files and lines stay literal)"
            fi
            cp "$_cf_src_full" "$_cf_body"
        else
            [ "$_cf_ctype" = 'string' ] || die "files[$_cf_i].content must be a string"
            ysh_read_raw_file "${_cf_item}.content" "$_cf_yaml" "$_cf_body"
        fi

        _cf_mode=''; _cf_norm_mode=''
        _cf_mtype=$(ysh_type "${_cf_item}.mode" "$_cf_yaml")
        if [ "$_cf_mtype" = 'string' ] || [ "$_cf_mtype" = 'integer' ]; then
            _cf_mode=$(ysh_scalar "${_cf_item}.mode" "$_cf_yaml")
            _cf_norm_mode=$(normalize_mode "$_cf_mode")
        elif [ "$_cf_mtype" != 'null' ]; then
            die "files[$_cf_i].mode must be an octal mode string (e.g. \"0644\")"
        fi

        _cf_owner=''
        _cf_otype=$(ysh_type "${_cf_item}.owner" "$_cf_yaml")
        if [ "$_cf_otype" = 'string' ]; then
            _cf_owner=$(ysh_scalar "${_cf_item}.owner" "$_cf_yaml")
            NEED_PATH_OWNER=1
        elif [ "$_cf_otype" != 'null' ]; then
            die "files[$_cf_i].owner must be a string"
        fi

        prepare_step "$_cf_item" "$_cf_yaml" "file:$_cf_path"
        _cf_delim=$(heredoc_delim_for_file "$STEP_COUNT" "$_cf_body")

        {
            printf 'step_content_%s() {\n' "$STEP_COUNT"
            printf "    cat <<'%s'\n" "$_cf_delim"
            cat "$_cf_body"
            if [ -s "$_cf_body" ] && [ "$(tail -c 1 "$_cf_body" | wc -l)" -eq 0 ]; then
                printf '\n'
            fi
            printf '%s\n' "$_cf_delim"
            printf '}\n\n'

            printf 'step_check_%s() {\n' "$STEP_COUNT"
            printf '    [ -f %s ] || return 1\n' "$_cf_qp"
            if [ -n "$_cf_norm_mode" ]; then
                printf "    [ \"\$(path_mode %s)\" = %s ] || return 1\n" "$_cf_qp" "$(sh_quote "$_cf_norm_mode")"
            fi
            if [ -n "$_cf_owner" ]; then
                printf '    path_has_owner %s %s || return 1\n' "$_cf_qp" "$(sh_quote "$_cf_owner")"
            fi
            printf '    step_content_%s | cmp -s - %s\n' "$STEP_COUNT" "$_cf_qp"
            printf '}\n\n'

            printf 'step_apply_%s() {\n' "$STEP_COUNT"
            printf '    step_content_%s | write_file_atomic %s %s %s\n' \
                "$STEP_COUNT" "$_cf_qp" "$(sh_quote "$_cf_mode")" "$(sh_quote "$_cf_owner")"
            printf '}\n\n'
        } >>"$COMPILE_DIR/steps.sh"

        emit_step
        _cf_i=$((_cf_i + 1))
    done
}

compile_lines() {
    _cl_yaml=$1
    [ "$(ysh_type '.lines' "$_cl_yaml")" = 'sequence' ] || die 'lines must be a list'

    NEED_APPEND_LINE=1
    _cl_len=$(ysh_len '.lines' "$_cl_yaml")
    _cl_i=0
    while [ "$_cl_i" -lt "$_cl_len" ]; do
        _cl_item=".lines[${_cl_i}]"
        [ "$(ysh_type "$_cl_item" "$_cl_yaml")" = 'mapping' ] || die "lines[$_cl_i] must be a mapping"
        check_allowed_keys "$_cl_item" "$_cl_yaml" "lines[$_cl_i]" 'name path line notify'
        [ "$(ysh_type "${_cl_item}.path" "$_cl_yaml")" = 'string' ] || die "lines[$_cl_i] requires 'path'"
        [ "$(ysh_type "${_cl_item}[\"line\"]" "$_cl_yaml")" = 'string' ] || die "lines[$_cl_i] requires 'line'"

        _cl_path=$(ysh_scalar "${_cl_item}.path" "$_cl_yaml")
        [ -n "$_cl_path" ] || die "lines[$_cl_i].path must not be empty"

        ysh_read_raw_file "${_cl_item}[\"line\"]" "$_cl_yaml" "$COMPILE_DIR/line_val.tmp"
        if [ "$(wc -l <"$COMPILE_DIR/line_val.tmp")" -gt 0 ]; then
            die "lines[$_cl_i].line must be a single line (no newlines)"
        fi
        _cl_line=$(cat "$COMPILE_DIR/line_val.tmp")

        _cl_qp=$(sh_quote_path "$_cl_path")
        _cl_ql=$(sh_quote "$_cl_line")
        prepare_step "$_cl_item" "$_cl_yaml" "line:$_cl_path"

        {
            printf 'step_check_%s() {\n' "$STEP_COUNT"
            printf '    [ -f %s ] && grep -Fqx -- %s %s\n' "$_cl_qp" "$_cl_ql" "$_cl_qp"
            printf '}\n\n'
            printf 'step_apply_%s() {\n' "$STEP_COUNT"
            printf '    append_line %s %s\n' "$_cl_qp" "$_cl_ql"
            printf '}\n\n'
        } >>"$COMPILE_DIR/steps.sh"

        emit_step
        _cl_i=$((_cl_i + 1))
    done
}

compile_symlinks() {
    _cs_yaml=$1
    [ "$(ysh_type '.symlinks' "$_cs_yaml")" = 'sequence' ] || die 'symlinks must be a list'

    _cs_len=$(ysh_len '.symlinks' "$_cs_yaml")
    _cs_i=0
    while [ "$_cs_i" -lt "$_cs_len" ]; do
        _cs_item=".symlinks[${_cs_i}]"
        [ "$(ysh_type "$_cs_item" "$_cs_yaml")" = 'mapping' ] || die "symlinks[$_cs_i] must be a mapping"
        check_allowed_keys "$_cs_item" "$_cs_yaml" "symlinks[$_cs_i]" 'name src dest notify'
        [ "$(ysh_type "${_cs_item}.src" "$_cs_yaml")" = 'string' ] || die "symlinks[$_cs_i] requires 'src'"
        [ "$(ysh_type "${_cs_item}.dest" "$_cs_yaml")" = 'string' ] || die "symlinks[$_cs_i] requires 'dest'"

        _cs_src=$(ysh_scalar "${_cs_item}.src" "$_cs_yaml")
        _cs_dest=$(ysh_scalar "${_cs_item}.dest" "$_cs_yaml")
        [ -n "$_cs_src" ] || die "symlinks[$_cs_i].src must not be empty"
        [ -n "$_cs_dest" ] || die "symlinks[$_cs_i].dest must not be empty"

        _cs_qsrc=$(sh_quote_path "$_cs_src")
        _cs_qdest=$(sh_quote_path "$_cs_dest")
        prepare_step "$_cs_item" "$_cs_yaml" "symlink:$_cs_dest"

        {
            printf 'step_check_%s() {\n' "$STEP_COUNT"
            printf "    [ -L %s ] && [ \"\$(readlink %s)\" = %s ]\n" "$_cs_qdest" "$_cs_qdest" "$_cs_qsrc"
            printf '}\n\n'
            printf 'step_apply_%s() {\n' "$STEP_COUNT"
            printf "    mkdir -p \"\$(dirname %s)\"\n" "$_cs_qdest"
            printf '    ln -sfn %s %s\n' "$_cs_qsrc" "$_cs_qdest"
            printf '}\n\n'
        } >>"$COMPILE_DIR/steps.sh"

        emit_step
        _cs_i=$((_cs_i + 1))
    done
}

compile_git() {
    _cg_yaml=$1
    [ "$(ysh_type '.git' "$_cg_yaml")" = 'sequence' ] || die 'git must be a list'

    NEED_GIT_SYNC=1
    _cg_len=$(ysh_len '.git' "$_cg_yaml")
    _cg_i=0
    while [ "$_cg_i" -lt "$_cg_len" ]; do
        _cg_item=".git[${_cg_i}]"
        [ "$(ysh_type "$_cg_item" "$_cg_yaml")" = 'mapping' ] || die "git[$_cg_i] must be a mapping"
        check_allowed_keys "$_cg_item" "$_cg_yaml" "git[$_cg_i]" 'name repo dest ref notify'
        [ "$(ysh_type "${_cg_item}.repo" "$_cg_yaml")" = 'string' ] || die "git[$_cg_i] requires 'repo'"
        [ "$(ysh_type "${_cg_item}.dest" "$_cg_yaml")" = 'string' ] || die "git[$_cg_i] requires 'dest'"

        _cg_repo=$(ysh_scalar "${_cg_item}.repo" "$_cg_yaml")
        _cg_dest=$(ysh_scalar "${_cg_item}.dest" "$_cg_yaml")
        [ -n "$_cg_repo" ] || die "git[$_cg_i].repo must not be empty"
        [ -n "$_cg_dest" ] || die "git[$_cg_i].dest must not be empty"

        _cg_ref=''
        if [ "$(ysh_scalar "${_cg_item} | has(\"ref\")" "$_cg_yaml")" = 'true' ]; then
            _cg_rtype=$(ysh_type "${_cg_item}[\"ref\"]" "$_cg_yaml")
            if [ "$_cg_rtype" = 'string' ]; then
                _cg_ref=$(ysh_scalar "${_cg_item}[\"ref\"]" "$_cg_yaml")
                if [ -n "$_cg_ref" ]; then
                    NEED_GIT_REF=1
                fi
            elif [ "$_cg_rtype" != 'null' ]; then
                die "git[$_cg_i].ref must be a string"
            fi
        fi

        _cg_qrepo=$(sh_quote "$_cg_repo")
        _cg_qdest=$(sh_quote_path "$_cg_dest")
        _cg_qref=$(sh_quote "$_cg_ref")
        prepare_step "$_cg_item" "$_cg_yaml" "git:$_cg_dest"

        {
            printf 'step_check_%s() {\n' "$STEP_COUNT"
            if [ -n "$_cg_ref" ]; then
                printf '    git_at_ref %s %s\n' "$_cg_qdest" "$_cg_qref"
            else
                printf '    [ -d %s/.git ]\n' "$_cg_qdest"
            fi
            printf '}\n\n'
            printf 'step_apply_%s() {\n' "$STEP_COUNT"
            printf '    git_sync %s %s %s\n' "$_cg_qrepo" "$_cg_qdest" "$_cg_qref"
            printf '}\n\n'
        } >>"$COMPILE_DIR/steps.sh"

        emit_step
        _cg_i=$((_cg_i + 1))
    done
}

compile_services() {
    _cv_yaml=$1
    [ "$(ysh_type '.services' "$_cv_yaml")" = 'sequence' ] || die 'services must be a list'

    NEED_SVC=1
    _cv_len=$(ysh_len '.services' "$_cv_yaml")
    _cv_i=0
    while [ "$_cv_i" -lt "$_cv_len" ]; do
        _cv_item=".services[${_cv_i}]"
        [ "$(ysh_type "$_cv_item" "$_cv_yaml")" = 'mapping' ] || die "services[$_cv_i] must be a mapping"
        check_allowed_keys "$_cv_item" "$_cv_yaml" "services[$_cv_i]" 'name state notify'
        [ "$(ysh_type "${_cv_item}.name" "$_cv_yaml")" = 'string' ] || die "services[$_cv_i] requires 'name'"

        _cv_name=$(ysh_scalar "${_cv_item}.name" "$_cv_yaml")
        [ -n "$_cv_name" ] || die "services[$_cv_i].name must not be empty"

        _cv_state='running'
        _cv_stype=$(ysh_type "${_cv_item}.state" "$_cv_yaml")
        if [ "$_cv_stype" = 'string' ]; then
            _cv_state=$(ysh_scalar "${_cv_item}.state" "$_cv_yaml")
        elif [ "$_cv_stype" != 'null' ]; then
            die "services[$_cv_i].state must be a string"
        fi
        case "$_cv_state" in
            running|started|stopped|enabled|disabled) ;;
            *) die "services[$_cv_i].state must be running, started, stopped, enabled, or disabled (got '$_cv_state')" ;;
        esac

        prepare_step "$_cv_item" "$_cv_yaml" "service:$_cv_name" 'fixed'

        {
            printf 'step_check_%s() {\n' "$STEP_COUNT"
            printf '    svc_check %s %s\n' "$(sh_quote "$_cv_name")" "$(sh_quote "$_cv_state")"
            printf '}\n\n'
            printf 'step_apply_%s() {\n' "$STEP_COUNT"
            printf '    svc_apply %s %s\n' "$(sh_quote "$_cv_name")" "$(sh_quote "$_cv_state")"
            printf '}\n\n'
        } >>"$COMPILE_DIR/steps.sh"

        emit_step
        _cv_i=$((_cv_i + 1))
    done
}

emit_deps_checks() {
    _edc_expr=$1
    _edc_yaml=$2
    _edc_step=$3
    _edc_type=$(ysh_type "$_edc_expr" "$_edc_yaml")
    [ "$_edc_type" = 'null' ] && return 0
    [ "$_edc_type" = 'sequence' ] || die "deps for '$_edc_step' must be a list of command names"

    _edc_len=$(ysh_len "$_edc_expr" "$_edc_yaml")
    _edc_i=0
    while [ "$_edc_i" -lt "$_edc_len" ]; do
        [ "$(ysh_type "${_edc_expr}[${_edc_i}]" "$_edc_yaml")" = 'string' ] \
            || die "deps[$_edc_i] for '$_edc_step' must be a string"
        _edc_cmd=$(ysh_scalar "${_edc_expr}[${_edc_i}]" "$_edc_yaml")
        [ -n "$_edc_cmd" ] || die "deps[$_edc_i] for '$_edc_step' must not be empty"
        NEED_REQUIRE_CMD=1
        printf '    require_cmd %s %s\n' "$(sh_quote "$_edc_cmd")" "$(sh_quote "$_edc_step")"
        _edc_i=$((_edc_i + 1))
    done
}

compile_steps() {
    _ct_yaml=$1
    [ "$(ysh_type '.steps' "$_ct_yaml")" = 'sequence' ] || die 'steps must be a list'

    _ct_len=$(ysh_len '.steps' "$_ct_yaml")
    _ct_i=0
    while [ "$_ct_i" -lt "$_ct_len" ]; do
        _ct_item=".steps[${_ct_i}]"
        [ "$(ysh_type "$_ct_item" "$_ct_yaml")" = 'mapping' ] || die "steps[$_ct_i] must be a mapping"
        check_allowed_keys "$_ct_item" "$_ct_yaml" "steps[$_ct_i]" 'name check apply deps notify'
        [ "$(ysh_type "${_ct_item}.name" "$_ct_yaml")" = 'string' ] || die "steps[$_ct_i] requires 'name'"
        [ "$(ysh_type "${_ct_item}.check" "$_ct_yaml")" = 'string' ] || die "steps[$_ct_i] requires 'check'"
        [ "$(ysh_type "${_ct_item}.apply" "$_ct_yaml")" = 'string' ] || die "steps[$_ct_i] requires 'apply'"

        _ct_name=$(ysh_scalar "${_ct_item}.name" "$_ct_yaml")
        [ -n "$_ct_name" ] || die "steps[$_ct_i].name must not be empty"

        ysh_read_raw_file "${_ct_item}.check" "$_ct_yaml" "$COMPILE_DIR/step_check.tmp"
        ysh_read_raw_file "${_ct_item}.apply" "$_ct_yaml" "$COMPILE_DIR/step_apply.tmp"
        [ -s "$COMPILE_DIR/step_check.tmp" ] || die "steps[$_ct_i].check must not be empty"
        [ -s "$COMPILE_DIR/step_apply.tmp" ] || die "steps[$_ct_i].apply must not be empty"

        prepare_step "$_ct_item" "$_ct_yaml" "$_ct_name"

        {
            printf 'step_check_%s() {\n' "$STEP_COUNT"
            indent_body <"$COMPILE_DIR/step_check.tmp"
            printf '}\n\n'
            printf 'step_apply_%s() {\n' "$STEP_COUNT"
            emit_deps_checks "${_ct_item}.deps" "$_ct_yaml" "$STEP_NAME"
            indent_body <"$COMPILE_DIR/step_apply.tmp"
            printf '}\n\n'
        } >>"$COMPILE_DIR/steps.sh"

        emit_step
        _ct_i=$((_ct_i + 1))
    done
}

# If $1 is ${VAR} or ${VAR:?...} and VAR is in env_required.txt, emit "${VAR}"; else sh_quote $1.
quote_strap_param() {
    _qsp_val=$1
    case "$_qsp_val" in
        "\${"*"}")
            _qsp_inner=${_qsp_val#"\${"}
            _qsp_inner=${_qsp_inner%"}"}
            case "$_qsp_inner" in
                *'}'*) ;;
                *)
                    _qsp_var=${_qsp_inner%%:*}
                    _qsp_var=${_qsp_var%%\?*}
                    if is_valid_ident "$_qsp_var" \
                        && grep -Fqx -- "$_qsp_var" "$COMPILE_DIR/env_required.txt" 2>/dev/null; then
                        case "$_qsp_inner" in
                            "$_qsp_var"|"$_qsp_var":\?*|"$_qsp_var"\?*)
                                printf "\"\${%s}\"" "$_qsp_var"
                                return 0
                                ;;
                        esac
                    fi
                    ;;
            esac
            ;;
    esac
    sh_quote "$_qsp_val"
}

# Single-pass substitution of {{param}} and opted-in {{raw:param}} over template $1 -> $2.
# Never rescans substituted values; validates placeholders against the template itself.
render_strap_template() {
    _rst_tpl=$1
    _rst_out=$2
    _rst_key=$3
    awk -v dir="$COMPILE_DIR" -v key="$_rst_key" '
        function read_all(path,    buf, line, first, rc) {
            buf = ""
            first = 1
            while ((rc = (getline line < path)) > 0) {
                buf = first ? line : buf "\n" line
                first = 0
            }
            close(path)
            return buf
        }
        BEGIN {
            pfile = dir "/strap_params.txt"
            while ((getline p < pfile) > 0) {
                if (p != "") {
                    repl["{{" p "}}"] = read_all(dir "/param_q_" p ".tmp")
                }
            }
            close(pfile)
            rfile = dir "/strap_raw_params.txt"
            while ((getline rp < rfile) > 0) {
                if (rp != "") {
                    repl["{{raw:" rp "}}"] = read_all(dir "/param_r_" rp ".tmp")
                }
            }
            close(rfile)
        }
        {
            line = $0
            out = ""
            while ((start = index(line, "{{")) > 0) {
                out = out substr(line, 1, start - 1)
                rest = substr(line, start + 2)
                end = index(rest, "}}")
                if (end == 0) {
                    out = out "{{" rest
                    line = ""
                    break
                }
                tok = "{{" substr(rest, 1, end - 1) "}}"
                if (tok in repl) {
                    out = out repl[tok]
                } else if (substr(tok, 1, 6) == "{{raw:") {
                    printf "strapped: strap '\''%s'\'': unopted raw placeholder %s (add it to raw_params)\n", key, tok > "/dev/stderr"
                    exit 2
                } else {
                    printf "strapped: strap '\''%s'\'': unknown placeholder %s (declare it in params)\n", key, tok > "/dev/stderr"
                    exit 2
                }
                line = substr(rest, end + 2)
            }
            print out line
        }
    ' "$_rst_tpl" >"$_rst_out" || exit "$ERR_EXIT"
}

compile_custom_strap_item() {
    _ccs_key=$1
    _ccs_strap_file=$2
    _ccs_strap_name=$3
    _ccs_yaml=$4
    _ccs_item_expr=$5

    [ "$(ysh_type "$_ccs_item_expr" "$_ccs_yaml")" = 'mapping' ] \
        || die "strap '$_ccs_key' invocation must be a mapping"

    ysh_keys "$_ccs_item_expr" "$_ccs_yaml" >"$COMPILE_DIR/strap_inv_keys.txt"
    while IFS= read -r _ccs_ik; do
        [ -n "$_ccs_ik" ] || continue
        case "$_ccs_ik" in
            name|notify) continue ;;
        esac
        if ! grep -Fqx -- "$_ccs_ik" "$COMPILE_DIR/strap_params.txt" 2>/dev/null; then
            die "strap '$_ccs_key': unknown parameter '$_ccs_ik'"
        fi
    done <"$COMPILE_DIR/strap_inv_keys.txt"

    while IFS= read -r _ccs_p; do
        [ -n "$_ccs_p" ] || continue
        _ccs_pexpr="${_ccs_item_expr}$(ysh_key "$_ccs_p")"
        _ccs_ptype=$(ysh_type "$_ccs_pexpr" "$_ccs_yaml")
        case "$_ccs_ptype" in
            null) die "strap '$_ccs_key' is missing required parameter '$_ccs_p'" ;;
            string|integer|float|boolean) ;;
            *) die "strap '$_ccs_key' parameter '$_ccs_p' must be a scalar" ;;
        esac

        ysh_read_raw_file "$_ccs_pexpr" "$_ccs_yaml" "$COMPILE_DIR/param_r_${_ccs_p}.tmp"
        _ccs_pval=$(cat "$COMPILE_DIR/param_r_${_ccs_p}.tmp")
        quote_strap_param "$_ccs_pval" >"$COMPILE_DIR/param_q_${_ccs_p}.tmp"
    done <"$COMPILE_DIR/strap_params.txt"

    render_strap_template "$COMPILE_DIR/strap_check_tpl.tmp" "$COMPILE_DIR/strap_check.tmp" "$_ccs_key"
    render_strap_template "$COMPILE_DIR/strap_apply_tpl.tmp" "$COMPILE_DIR/strap_apply.tmp" "$_ccs_key"

    prepare_step "$_ccs_item_expr" "$_ccs_yaml" "$_ccs_strap_name"

    {
        printf 'step_check_%s() {\n' "$STEP_COUNT"
        indent_body <"$COMPILE_DIR/strap_check.tmp"
        printf '}\n\n'
        printf 'step_apply_%s() {\n' "$STEP_COUNT"
        emit_deps_checks '.deps' "$_ccs_strap_file" "$STEP_NAME"
        indent_body <"$COMPILE_DIR/strap_apply.tmp"
        printf '}\n\n'
    } >>"$COMPILE_DIR/steps.sh"

    emit_step
}

compile_custom_strap() {
    _cc_key=$1
    _cc_yaml=$2
    _cc_strap_file="${STRAPS_DIR}/${_cc_key}.yml"
    [ -f "$_cc_strap_file" ] || die "unknown recipe key '$_cc_key' (no local strap found at '$_cc_strap_file')"

    [ "$(ysh_type '.' "$_cc_strap_file")" = 'mapping' ] || die "strap '$_cc_strap_file' must be a YAML mapping"
    check_allowed_keys '.' "$_cc_strap_file" "strap '$_cc_strap_file'" 'name deps params raw_params check apply'
    check_recipe_secrets "$_cc_strap_file"

    [ "$(ysh_type '.name' "$_cc_strap_file")" = 'string' ] || die "strap '$_cc_strap_file' requires 'name'"
    [ "$(ysh_type '.check' "$_cc_strap_file")" = 'string' ] || die "strap '$_cc_strap_file' requires 'check'"
    [ "$(ysh_type '.apply' "$_cc_strap_file")" = 'string' ] || die "strap '$_cc_strap_file' requires 'apply'"

    _cc_strap_name=$(ysh_scalar '.name' "$_cc_strap_file")
    [ -n "$_cc_strap_name" ] || die "strap '$_cc_strap_file' name must not be empty"

    ysh_read_raw_file '.check' "$_cc_strap_file" "$COMPILE_DIR/strap_check_tpl.tmp"
    ysh_read_raw_file '.apply' "$_cc_strap_file" "$COMPILE_DIR/strap_apply_tpl.tmp"

    : >"$COMPILE_DIR/strap_params.txt"
    _cc_ptype=$(ysh_type '.params' "$_cc_strap_file")
    if [ "$_cc_ptype" = 'sequence' ]; then
        _cc_plen=$(ysh_len '.params' "$_cc_strap_file")
        _cc_pi=0
        while [ "$_cc_pi" -lt "$_cc_plen" ]; do
            [ "$(ysh_type ".params[${_cc_pi}]" "$_cc_strap_file")" = 'string' ] \
                || die "strap '$_cc_strap_file' params[$_cc_pi] must be a string"
            _cc_p=$(ysh_scalar ".params[${_cc_pi}]" "$_cc_strap_file")
            is_valid_ident "$_cc_p" || die "strap '$_cc_strap_file': invalid param name '$_cc_p' (must be a shell identifier)"
            printf '%s\n' "$_cc_p" >>"$COMPILE_DIR/strap_params.txt"
            _cc_pi=$((_cc_pi + 1))
        done
    elif [ "$_cc_ptype" != 'null' ]; then
        die "strap '$_cc_strap_file' params must be a list"
    fi

    : >"$COMPILE_DIR/strap_raw_params.txt"
    _cc_rptype=$(ysh_type '.raw_params' "$_cc_strap_file")
    if [ "$_cc_rptype" = 'sequence' ]; then
        _cc_rplen=$(ysh_len '.raw_params' "$_cc_strap_file")
        _cc_rpi=0
        while [ "$_cc_rpi" -lt "$_cc_rplen" ]; do
            [ "$(ysh_type ".raw_params[${_cc_rpi}]" "$_cc_strap_file")" = 'string' ] \
                || die "strap '$_cc_strap_file' raw_params[$_cc_rpi] must be a string"
            _cc_rp=$(ysh_scalar ".raw_params[${_cc_rpi}]" "$_cc_strap_file")
            is_valid_ident "$_cc_rp" || die "strap '$_cc_strap_file': invalid raw_param name '$_cc_rp' (must be a shell identifier)"
            printf '%s\n' "$_cc_rp" >>"$COMPILE_DIR/strap_raw_params.txt"
            _cc_rpi=$((_cc_rpi + 1))
        done
    elif [ "$_cc_rptype" != 'null' ]; then
        die "strap '$_cc_strap_file' raw_params must be a list"
    fi

    _cc_kexpr=".$(ysh_key "$_cc_key")"
    _cc_val_type=$(ysh_type "$_cc_kexpr" "$_cc_yaml")
    case "$_cc_val_type" in
        mapping)
            compile_custom_strap_item "$_cc_key" "$_cc_strap_file" "$_cc_strap_name" "$_cc_yaml" "$_cc_kexpr"
            ;;
        sequence)
            _cc_slen=$(ysh_len "$_cc_kexpr" "$_cc_yaml")
            _cc_si=0
            while [ "$_cc_si" -lt "$_cc_slen" ]; do
                compile_custom_strap_item "$_cc_key" "$_cc_strap_file" "$_cc_strap_name" "$_cc_yaml" "${_cc_kexpr}[${_cc_si}]"
                _cc_si=$((_cc_si + 1))
            done
            ;;
        *)
            die "strap '$_cc_key' must be a mapping or list of mappings"
            ;;
    esac
}

compile_recipe() {
    _cr_recipe=$1
    [ -f "$_cr_recipe" ] && [ -r "$_cr_recipe" ] || die "recipe not readable: $_cr_recipe"
    require_ysh

    [ "$(ysh_type '.' "$_cr_recipe")" = 'mapping' ] || die "recipe root must be a YAML mapping: $_cr_recipe"
    check_recipe_secrets "$_cr_recipe"

    COMPILE_DIR=$(mktemp -d "${TMPDIR:-/tmp}/strapped-compile.XXXXXX") || die 'failed to create temporary directory'

    : >"$COMPILE_DIR/steps.sh"
    : >"$COMPILE_DIR/calls.sh"
    : >"$COMPILE_DIR/handlers.tsv"
    : >"$COMPILE_DIR/handler_ids.txt"
    : >"$COMPILE_DIR/used_handlers.txt"
    : >"$COMPILE_DIR/step_names.txt"
    : >"$COMPILE_DIR/env_required.txt"

    STEP_COUNT=0
    STEP_NAME=''
    NEED_PKG=0
    NEED_PATH_MODE=0
    NEED_PATH_OWNER=0
    NEED_WRITE_FILE=0
    NEED_APPEND_LINE=0
    NEED_GIT_REF=0
    NEED_GIT_SYNC=0
    NEED_SVC=0
    NEED_REQUIRE_CMD=0
    NEED_HANDLERS=0

    RECIPE_DIR=$(dirname "$_cr_recipe")
    _cr_base=$(basename "$_cr_recipe")
    RECIPE_NAME=${_cr_base%.*}
    RECIPE_TARGET='any'
    STRAPS_DIR=$(resolve_rel_path "$RECIPE_DIR" 'straps')

    _cr_hdr_type=$(ysh_type '.strapped' "$_cr_recipe")
    if [ "$_cr_hdr_type" = 'mapping' ]; then
        check_allowed_keys '.strapped' "$_cr_recipe" 'strapped' 'name target straps_dir env_required'
        if [ "$(ysh_type '.strapped.name' "$_cr_recipe")" = 'string' ]; then
            RECIPE_NAME=$(ysh_scalar '.strapped.name' "$_cr_recipe")
        fi
        _cr_ttype=$(ysh_type '.strapped.target' "$_cr_recipe")
        if [ "$_cr_ttype" = 'string' ]; then
            RECIPE_TARGET=$(ysh_scalar '.strapped.target' "$_cr_recipe")
            case "$RECIPE_TARGET" in
                linux|darwin|any) ;;
                *) die "strapped.target must be linux, darwin, or any (got '$RECIPE_TARGET')" ;;
            esac
        elif [ "$_cr_ttype" != 'null' ]; then
            die 'strapped.target must be a string'
        fi
        _cr_sdtype=$(ysh_type '.strapped.straps_dir' "$_cr_recipe")
        if [ "$_cr_sdtype" = 'string' ]; then
            STRAPS_DIR=$(resolve_rel_path "$RECIPE_DIR" "$(ysh_scalar '.strapped.straps_dir' "$_cr_recipe")")
        elif [ "$_cr_sdtype" != 'null' ]; then
            die 'strapped.straps_dir must be a string'
        fi
        _cr_ertype=$(ysh_type '.strapped.env_required' "$_cr_recipe")
        if [ "$_cr_ertype" = 'sequence' ]; then
            _cr_erlen=$(ysh_len '.strapped.env_required' "$_cr_recipe")
            _cr_eri=0
            while [ "$_cr_eri" -lt "$_cr_erlen" ]; do
                [ "$(ysh_type ".strapped.env_required[${_cr_eri}]" "$_cr_recipe")" = 'string' ] \
                    || die "strapped.env_required[$_cr_eri] must be a string"
                _cr_var=$(ysh_scalar ".strapped.env_required[${_cr_eri}]" "$_cr_recipe")
                is_valid_ident "$_cr_var" || die "strapped.env_required: invalid variable name '$_cr_var' (must be a shell identifier)"
                printf '%s\n' "$_cr_var" >>"$COMPILE_DIR/env_required.txt"
                _cr_eri=$((_cr_eri + 1))
            done
        elif [ "$_cr_ertype" != 'null' ]; then
            die 'strapped.env_required must be a list of environment variable names'
        fi
    elif [ "$_cr_hdr_type" != 'null' ]; then
        die 'strapped header must be a mapping'
    fi

    load_handlers "$_cr_recipe"

    ysh_keys '.' "$_cr_recipe" >"$COMPILE_DIR/top_keys.txt"
    while IFS= read -r _cr_key; do
        case "$_cr_key" in
            ''|strapped|handlers) ;;
            packages) compile_packages "$_cr_recipe" ;;
            dirs) compile_dirs "$_cr_recipe" ;;
            files) compile_files "$_cr_recipe" ;;
            lines) compile_lines "$_cr_recipe" ;;
            symlinks) compile_symlinks "$_cr_recipe" ;;
            git) compile_git "$_cr_recipe" ;;
            services) compile_services "$_cr_recipe" ;;
            steps) compile_steps "$_cr_recipe" ;;
            *) compile_custom_strap "$_cr_key" "$_cr_recipe" ;;
        esac
    done <"$COMPILE_DIR/top_keys.txt"

    if [ -s "$COMPILE_DIR/used_handlers.txt" ]; then
        NEED_HANDLERS=1
    fi

    emit_script "$_cr_base"
}
