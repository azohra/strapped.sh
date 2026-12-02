
# --- CLI entrypoint ---------------------------------------------------------

cli_usage() {
    cat <<'USAGE'
Usage: strapped <command> [options]

Commands:
  compile <recipe.yml> [-o <out.sh>]  Compile a YAML recipe to POSIX /bin/sh
  diff <recipe.yml> <existing.sh>     Diff compiled output against existing.sh (exit 0 match, 1 diff, 2 error)
  lint <recipe.yml>                   Compile and check with sh -n and shellcheck -s sh

Options:
  -V, --version                       Print version
  -h, --help                          Show this help
USAGE
}

cmd_compile() {
    _cc_recipe=''
    _cc_out=''
    while [ $# -gt 0 ]; do
        case "$1" in
            -o|--output)
                shift
                [ $# -gt 0 ] || die 'compile: -o requires an output path'
                _cc_out=$1
                ;;
            -h|--help)
                cli_usage
                exit 0
                ;;
            -*)
                die "compile: unknown option: $1"
                ;;
            *)
                if [ -n "$_cc_recipe" ]; then
                    die "compile: unexpected argument '$1' (expected one recipe path)"
                fi
                _cc_recipe=$1
                ;;
        esac
        shift
    done

    [ -n "$_cc_recipe" ] || die 'compile: missing recipe path (usage: strapped compile <recipe.yml> [-o <out.sh>])'
    require_ysh

    if [ -n "$_cc_out" ]; then
        _cc_dir=$(dirname "$_cc_out")
        mkdir -p "$_cc_dir"
        CLI_TMP=$(mktemp "$_cc_dir/.strapped-out.XXXXXX") || die 'compile: failed to create temporary file'
        compile_recipe "$_cc_recipe" >"$CLI_TMP"
        chmod 0755 "$CLI_TMP"
        mv -f "$CLI_TMP" "$_cc_out"
        CLI_TMP=''
    else
        compile_recipe "$_cc_recipe"
    fi
}

cmd_diff() {
    ERR_EXIT=2
    if [ $# -ne 2 ]; then
        die 'diff: expected two arguments (usage: strapped diff <recipe.yml> <existing.sh>)'
    fi
    _cd_recipe=$1
    _cd_existing=$2
    [ -f "$_cd_existing" ] && [ -r "$_cd_existing" ] || die "diff: file not readable: $_cd_existing"
    require_ysh

    CLI_TMP=$(mktemp "${TMPDIR:-/tmp}/strapped-diff.XXXXXX") || die 'diff: failed to create temporary file'
    compile_recipe "$_cd_recipe" >"$CLI_TMP"

    if cmp -s "$_cd_existing" "$CLI_TMP"; then
        exit 0
    fi
    diff -u -L "$_cd_existing" -L "compiled:$(basename "$_cd_recipe")" "$_cd_existing" "$CLI_TMP" || true
    exit 1
}

cmd_lint() {
    if [ $# -ne 1 ]; then
        die 'lint: expected one recipe path (usage: strapped lint <recipe.yml>)'
    fi
    _cl_recipe=$1
    require_ysh
    CLI_TMP=$(mktemp "${TMPDIR:-/tmp}/strapped-lint.XXXXXX") || die 'lint: failed to create temporary file'
    compile_recipe "$_cl_recipe" >"$CLI_TMP"
    sh -n "$CLI_TMP"
    if command -v shellcheck >/dev/null 2>&1; then
        shellcheck -s sh "$CLI_TMP"
    else
        printf 'strapped: warning: shellcheck not found on PATH; skipping shellcheck\n' >&2
    fi
}

main() {
    trap '[ -n "$CLI_TMP" ] && rm -f "$CLI_TMP"; [ -n "$COMPILE_DIR" ] && rm -rf "$COMPILE_DIR"' EXIT
    if [ $# -eq 0 ]; then
        cli_usage >&2
        exit 1
    fi
    _m_cmd=$1
    shift
    case "$_m_cmd" in
        compile) cmd_compile "$@" ;;
        diff) cmd_diff "$@" ;;
        lint) cmd_lint "$@" ;;
        -V|-v|--version) printf 'strapped %s\n' "$STRAPPED_VERSION" ;;
        -h|--help) cli_usage ;;
        *) die "unknown command: $_m_cmd (try 'strapped --help')" ;;
    esac
}

main "$@"
