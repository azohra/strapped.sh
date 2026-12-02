
# --- YAML queries (ysh) and secret guardrail --------------------------------

require_ysh() {
    if [ "$YSH_VERIFIED" -eq 1 ]; then
        return 0
    fi
    if ! command -v ysh >/dev/null 2>&1 || ! ysh --version >/dev/null 2>&1; then
        die "ysh (azohra/yaml.sh) is required to compile recipes; install with 'brew install azohra/tools/ysh' or 'curl -fsSL https://yaml.azohra.com/install | sh'"
    fi
    YSH_VERIFIED=1
}

ysh_q() {
    ysh --security-disable-env-ops --security-disable-file-ops --security-disable-eval "$@"
}

ysh_key() {
    awk 'BEGIN {
        s = ARGV[1]
        out = "[\""
        n = length(s)
        for (i = 1; i <= n; i++) {
            c = substr(s, i, 1)
            if (c == "\\" || c == "\"") out = out "\\" c
            else out = out c
        }
        printf "%s\"]", out
        exit
    }' "$1"
}

ysh_type() {
    ysh_q --type "$1" "$2"
}

ysh_scalar() {
    ysh_q -r "$1" "$2"
}

ysh_len() {
    ysh_q -r "($1) | length" "$2"
}

ysh_keys() {
    ysh_q -r "($1) | keys | .[]" "$2"
}

# Write exact scalar bytes to $3, stripping the single trailing newline ysh adds.
ysh_read_raw_file() {
    _yrr_expr=$1
    _yrr_yaml=$2
    _yrr_out=$3
    _yrr_tmp="$COMPILE_DIR/ysh_raw.tmp"
    ysh_q -r "$_yrr_expr" "$_yrr_yaml" >"$_yrr_tmp"
    awk '
        NR == 1 { prev = $0; next }
        { printf "%s\n", prev; prev = $0 }
        END { if (NR > 0) printf "%s", prev }
    ' "$_yrr_tmp" >"$_yrr_out"
}

has_secret_pattern() {
    _hsp_pat='-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----|(^|[^A-Za-z0-9_])(gh[po]_[A-Za-z0-9_]{8,}|github_pat_[A-Za-z0-9_]{8,}|sk-[A-Za-z0-9_-]{12,}|AKIA[0-9A-Z]{16}([^0-9A-Z]|$)|xox[bp]-[A-Za-z0-9-]{8,})'
    if [ $# -gt 0 ]; then
        grep -Eq -e "$_hsp_pat" "$1"
    else
        grep -Eq -e "$_hsp_pat"
    fi
}

check_recipe_secrets() {
    _crs_yaml=$1

    _crs_query=$(cat <<'YSH'
.. | select(kind == "map") | to_entries[]
| select(.value | kind == "scalar")
| select(.value != null)
| select("\(.value)" != "")
| select((.key | downcase) | test("(^|[_-])(password|passwd|secret|token|api[_-]?key|apikey|access[_-]?key|private[_-]?key)$"))
| select(("\(.value)" | test("^\\$(\\{[A-Za-z_][A-Za-z0-9_]*(:[?+-][^}]*|\\?[^}]*)?\\}|[A-Za-z_][A-Za-z0-9_]*)$")) | not)
| .key
YSH
)
    _crs_bad_key=$(ysh_q -r "$_crs_query" "$_crs_yaml" | head -n 1)

    if [ -n "$_crs_bad_key" ]; then
        die "secret guardrail: hardcoded value under key '$_crs_bad_key'; pass it via strapped.env_required and reference \${VAR:?missing} in steps, handlers, or strap params (files and lines stay literal)"
    fi

    if ysh_q -r '.. | select(kind == "scalar") | select(. != null)' "$_crs_yaml" | has_secret_pattern; then
        die "secret guardrail: hardcoded secret or private key in '$_crs_yaml'; pass it via strapped.env_required and reference \${VAR:?missing} in steps, handlers, or strap params (files and lines stay literal)"
    fi
}
