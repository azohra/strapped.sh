#!/bin/sh
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
STRAPPED="$ROOT/strapped"
FIXTURES="$ROOT/test/fixtures"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/strapped-test.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
COUNTS="$WORK/counts.log"
: >"$COUNTS"

pass() {
    printf 'P\n' >>"$COUNTS"
    printf 'ok: %s\n' "$1"
}

fail() {
    printf 'F\n' >>"$COUNTS"
    printf 'FAIL: %s\n' "$1" >&2
}

assert_eq() {
    _ae_got=$1
    _ae_want=$2
    _ae_label=$3
    if [ "$_ae_got" = "$_ae_want" ]; then
        pass "$_ae_label"
    else
        fail "$_ae_label (got '$_ae_got', want '$_ae_want')"
    fi
}

assert_contains() {
    _ac_file=$1
    _ac_needle=$2
    _ac_label=$3
    if grep -Fq -- "$_ac_needle" "$_ac_file"; then
        pass "$_ac_label"
    else
        fail "$_ac_label (missing '$_ac_needle')"
    fi
}

assert_not_contains() {
    _anc_file=$1
    _anc_needle=$2
    _anc_label=$3
    if grep -Fq -- "$_anc_needle" "$_anc_file"; then
        fail "$_anc_label (unexpectedly found '$_anc_needle')"
    else
        pass "$_anc_label"
    fi
}

file_mode() {
    _fm_m=$(stat -c '%a' "$1" 2>/dev/null || stat -f '%Mp%Lp' "$1")
    while [ "${#_fm_m}" -gt 1 ]; do
        case "$_fm_m" in
            0*) _fm_m=${_fm_m#0} ;;
            *) break ;;
        esac
    done
    printf '%s\n' "$_fm_m"
}

# Invariant: every function defined in an emitted script is called in it.
assert_all_functions_called() {
    _afc_script=$1
    _afc_label=$2
    _afc_unused=$(awk '
        NR == FNR {
            if ($0 ~ /^[A-Za-z_][A-Za-z0-9_]*\(\) *\{/) {
                fn = $0
                sub(/\(\).*$/, "", fn)
                defs[fn] = FNR
            }
            next
        }
        {
            for (fn in defs) {
                if (FNR == defs[fn]) continue
                if (index($0, fn) > 0 && $0 ~ ("(^|[^A-Za-z0-9_])" fn "([^A-Za-z0-9_]|$)")) {
                    used[fn] = 1
                }
            }
        }
        END {
            for (fn in defs) {
                if (!(fn in used)) print fn
            }
        }
    ' "$_afc_script" "$_afc_script")
    if [ -z "$_afc_unused" ]; then
        pass "$_afc_label"
    else
        fail "$_afc_label (unused functions: $_afc_unused)"
    fi
}

check_secret_rejected() {
    _csr_name=$1
    _csr_file=$2
    _csr_rc=0
    "$STRAPPED" compile "$_csr_file" >"$WORK/sec.out" 2>&1 || _csr_rc=$?
    if [ "$_csr_rc" -ne 0 ] && grep -Fq 'secret guardrail' "$WORK/sec.out"; then
        pass "secret guardrail rejects $_csr_name"
    else
        fail "secret guardrail rejects $_csr_name (rc=$_csr_rc)"
    fi
}

check_compile_fails() {
    _ccf_name=$1
    _ccf_file=$2
    _ccf_needle=$3
    _ccf_rc=0
    "$STRAPPED" compile "$_ccf_file" >"$WORK/err.out" 2>&1 || _ccf_rc=$?
    if [ "$_ccf_rc" -ne 0 ] && grep -Fq -- "$_ccf_needle" "$WORK/err.out"; then
        pass "$_ccf_name"
    else
        fail "$_ccf_name (rc=$_ccf_rc)"
    fi
}

run_job() {
    _rj_name=$1
    _rj_fn=$2
    (
        trap - EXIT
        "$_rj_fn" >"$WORK/job_${_rj_name}.out" 2>"$WORK/job_${_rj_name}.err"
    ) &
}

collect_job() {
    _cj_name=$1
    _cj_pid=$2
    _cj_rc=0
    wait "$_cj_pid" || _cj_rc=$?
    [ -f "$WORK/job_${_cj_name}.out" ] && cat "$WORK/job_${_cj_name}.out"
    [ -f "$WORK/job_${_cj_name}.err" ] && cat "$WORK/job_${_cj_name}.err" >&2
    if [ "$_cj_rc" -ne 0 ]; then
        fail "job ${_cj_name} exited unexpectedly (rc=${_cj_rc})"
    fi
}

job_compile_s2() {
    "$STRAPPED" compile "$FIXTURES/sandbox.yml" -o "$WORK/s2.sh"
}

job_compile_s1() {
    "$STRAPPED" compile "$FIXTURES/sandbox.yml" >"$WORK/s1.sh"
}

job_lint_sandbox() {
    if "$STRAPPED" lint "$FIXTURES/sandbox.yml"; then
        pass 'lint sandbox.yml'
    else
        fail 'lint sandbox.yml'
    fi
}

job_errors_and_cli() {
    # compile -o exits non-zero on internal failure without leaving broken output or temp files
    mkdir -p "$WORK/fail_out"
    rc=0
    TMPDIR="$WORK/no-such-tmp" "$STRAPPED" compile "$FIXTURES/minimal.yml" -o "$WORK/fail_out/out.sh" >/dev/null 2>&1 || rc=$?
    leftovers=$(find "$WORK/fail_out" -mindepth 1)
    if [ "$rc" -ne 0 ] && [ -z "$leftovers" ]; then
        pass 'compile -o fails cleanly on internal error with no leaked files'
    else
        fail "compile -o internal error hygiene (rc=$rc, leftovers='$leftovers')"
    fi

    # lint warns on stderr when shellcheck is missing
    NOSC="$WORK/no_shellcheck"
    mkdir -p "$NOSC"
    for cmd in awk basename cat cmp dirname grep head mktemp rm sed sh tail tr wc ysh; do
        p=$(command -v "$cmd")
        ln -sf "$p" "$NOSC/$cmd"
    done
    if PATH="$NOSC" "$STRAPPED" lint "$FIXTURES/minimal.yml" 2>"$WORK/nosc.err" \
        && grep -Fq 'shellcheck not found' "$WORK/nosc.err"; then
        pass 'lint warns when shellcheck is unavailable'
    else
        fail 'lint warns when shellcheck is unavailable'
    fi

    # Compile-time and runtime validation errors
    cat >"$WORK/bad_notify.yml" <<'EOF'
dirs:
  - path: ~/a
    notify: missing-handler
EOF
    check_compile_fails 'undefined notify handler fails compile' "$WORK/bad_notify.yml" 'undefined handler'

    cat >"$WORK/bad_strap.yml" <<'EOF'
does_not_exist:
  foo: bar
EOF
    check_compile_fails 'missing custom strap fails compile' "$WORK/bad_strap.yml" 'no local strap found'

    cat >"$WORK/bad_param.yml" <<EOF
strapped:
  straps_dir: $FIXTURES/straps
write_stamp:
  dest: only-one-param
EOF
    check_compile_fails 'missing custom strap param fails compile' "$WORK/bad_param.yml" 'missing required parameter'

    mkdir -p "$WORK/raw_straps"
    cat >"$WORK/raw_straps/badraw.yml" <<'EOF'
name: bad-raw
params:
  - target
check: test -f {{raw:target}}
apply: touch {{raw:target}}
EOF
    cat >"$WORK/bad_raw.yml" <<'EOF'
strapped:
  straps_dir: raw_straps
badraw:
  target: /tmp/x
EOF
    check_compile_fails 'unopted {{raw:param}} fails compile' "$WORK/bad_raw.yml" 'raw_params'

    cat >"$WORK/bad_multiline_line.yml" <<'EOF'
lines:
  - path: ~/a
    line: |
      first
      second
EOF
    check_compile_fails 'multi-line lines[].line fails compile' "$WORK/bad_multiline_line.yml" 'single line'

    cat >"$WORK/bad_key.yml" <<'EOF'
files:
  - path: ~/a
    content: hello
    mdoe: "0644"
EOF
    check_compile_fails 'unknown built-in key (mdoe:) fails compile' "$WORK/bad_key.yml" "unknown key 'mdoe'"

    cat >"$WORK/fail_step.yml" <<EOF
steps:
  - name: abort-on-error
    check: "false"
    apply: |
      false
      touch "$WORK/should_not_exist"
EOF
    "$STRAPPED" compile "$WORK/fail_step.yml" -o "$WORK/fail_step.sh"
    rc=0
    "$WORK/fail_step.sh" >"$WORK/fail.out" 2>&1 || rc=$?
    if [ "$rc" -eq 1 ] && grep -Fq '[error] abort-on-error' "$WORK/fail.out" && [ ! -e "$WORK/should_not_exist" ]; then
        pass 'multi-line apply aborts on first error under set -eu'
    else
        fail "multi-line apply aborts on first error (rc=$rc)"
    fi

    # ysh preflight handles missing ysh and broken shims cleanly (never "recipe root must be a YAML mapping")
    NOYSH="$WORK/no_ysh"
    mkdir -p "$NOYSH"
    for cmd in awk basename cat cmp dirname grep head mktemp rm sed sh tail tr wc; do
        p=$(command -v "$cmd")
        ln -sf "$p" "$NOYSH/$cmd"
    done

    rc=0
    PATH="$NOYSH" "$STRAPPED" compile "$FIXTURES/minimal.yml" >"$WORK/noysh.out" 2>&1 || rc=$?
    if [ "$rc" -eq 1 ] \
        && grep -Fq 'ysh (azohra/yaml.sh) is required to compile recipes' "$WORK/noysh.out" \
        && ! grep -Fq 'recipe root must be a YAML mapping' "$WORK/noysh.out"; then
        pass 'missing ysh exits 1 with clear install message'
    else
        fail "missing ysh preflight (rc=$rc)"
    fi

    BADSHIM="$WORK/bad_ysh_shim"
    mkdir -p "$BADSHIM"
    for cmd in awk basename cat cmp dirname grep head mktemp rm sed sh tail tr wc; do
        p=$(command -v "$cmd")
        ln -sf "$p" "$BADSHIM/$cmd"
    done
    printf '#!/bin/sh\nexit 127\n' >"$BADSHIM/ysh"
    chmod +x "$BADSHIM/ysh"

    rc=0
    PATH="$BADSHIM" "$STRAPPED" compile "$FIXTURES/minimal.yml" -o "$WORK/should_not_create/out.sh" >"$WORK/badshim.out" 2>&1 || rc=$?
    if [ "$rc" -eq 1 ] \
        && grep -Fq 'ysh (azohra/yaml.sh) is required to compile recipes' "$WORK/badshim.out" \
        && ! grep -Fq 'recipe root must be a YAML mapping' "$WORK/badshim.out" \
        && [ ! -e "$WORK/should_not_create" ]; then
        pass 'broken ysh shim exits 1 with clear install message and leaves output untouched'
    else
        fail "broken ysh shim preflight (rc=$rc)"
    fi

    # Unstamped installer refuses to run
    rc=0
    sh "$ROOT/_static/_www/install" >"$WORK/unstamped.out" 2>&1 || rc=$?
    if [ "$rc" -eq 1 ] && grep -Fq 'not stamped with a release version' "$WORK/unstamped.out"; then
        pass 'unstamped _static/_www/install refuses to run'
    else
        fail "unstamped _static/_www/install (rc=$rc)"
    fi
}

job_diff_match_and_sandbox() {
    if "$STRAPPED" diff "$FIXTURES/sandbox.yml" "$WORK/s2.sh" >/dev/null; then
        pass 'diff exits 0 on match'
    else
        fail 'diff exits 0 on match'
    fi

    # Sandbox lifecycle on sandbox.yml + tamper/re-converge
    SB="$WORK/sb"
    mkdir -p "$SB/home" "$SB/cwd"

    if (cd "$SB/cwd" && env -u APP_SECRET HOME="$SB/home" "$WORK/s2.sh" --help >/dev/null 2>&1); then
        pass 'emitted --help works without env_required'
    else
        fail 'emitted --help works without env_required'
    fi

    rc=0
    (cd "$SB/cwd" && env -u APP_SECRET HOME="$SB/home" "$WORK/s2.sh" --check >"$WORK/noenv.out" 2>&1) || rc=$?
    if [ "$rc" -eq 1 ] && grep -Fq 'APP_SECRET' "$WORK/noenv.out"; then
        pass 'env_required rejects unset variable with exit 1'
    else
        fail "env_required rejects unset variable with exit 1 (rc=$rc)"
    fi

    rc=0
    (cd "$SB/cwd" && APP_SECRET='s3cr3t-val' HOME="$SB/home" "$WORK/s2.sh" --check >"$WORK/check1.out") || rc=$?
    assert_eq "$rc" '2' 'initial --check exits 2'
    assert_contains "$WORK/check1.out" '[drift] dir:~/my work dir' 'initial --check reports drift'
    if [ ! -e "$SB/home/my work dir" ] && [ ! -e "$SB/home/handler.log" ]; then
        pass 'initial --check leaves filesystem untouched'
    else
        fail 'initial --check leaves filesystem untouched'
    fi

    rc=0
    (cd "$SB/cwd" && APP_SECRET='s3cr3t-val' HOME="$SB/home" "$WORK/s2.sh" --dry-run >"$WORK/dry.out") || rc=$?
    assert_eq "$rc" '2' '--dry-run exits 2'
    assert_contains "$WORK/dry.out" '[would-run] write-stamp' '--dry-run reports [would-run]'
    if [ ! -e "$SB/home/my work dir" ] && [ ! -e "$SB/home/handler.log" ]; then
        pass '--dry-run leaves filesystem and handlers untouched'
    else
        fail '--dry-run leaves filesystem and handlers untouched'
    fi

    (cd "$SB/cwd" && APP_SECRET='s3cr3t-val' HOME="$SB/home" "$WORK/s2.sh" >"$WORK/apply1.out")
    assert_contains "$WORK/apply1.out" '[changed] dir:~/my work dir' 'apply1 creates dir'
    assert_contains "$WORK/apply1.out" '[changed] write-stamp' 'apply1 runs custom strap'
    assert_contains "$WORK/apply1.out" '[handler] record-reload' 'apply1 runs notified handler'
    hcount=$(wc -l <"$SB/home/handler.log")
    assert_eq "$((hcount))" '1' 'handler runs once despite multiple notifying steps'

    assert_eq "$(file_mode "$SB/home/my work dir")" '750' 'dir mode applied'
    assert_eq "$(file_mode "$SB/home/my work dir/quoted 'file'.txt")" '600' 'file mode applied'
    assert_eq "$(file_mode "$SB/home/from-src.conf")" '644' 'src file mode applied'

    cat >"$WORK/expected_quoted.txt" <<'EOF'
single 'quote' stays literal
dollar $HOME stays literal
backtick `uname` stays literal
EOF_STRAPPED_2
EOF
    if cmp -s "$SB/home/my work dir/quoted 'file'.txt" "$WORK/expected_quoted.txt"; then
        pass "file content preserves quotes, \$HOME, backticks, and heredoc collision"
    else
        fail "file content preserves quotes, \$HOME, backticks, and heredoc collision"
    fi

    if cmp -s "$SB/home/from-src.conf" "$FIXTURES/sample.conf"; then
        pass 'file src: embeds exact local file contents'
    else
        fail 'file src: embeds exact local file contents'
    fi

    assert_contains "$SB/home/profile.sh" "export GREETING='hello \$HOME \`id\`'" "line preserves single quotes, \$HOME, backticks"
    assert_contains "$SB/home/profile.sh" '-o pipefail-like-leading-dash' 'line handles leading dash'

    if [ -L "$SB/home/links/current.conf" ] && [ "$(readlink "$SB/home/links/current.conf")" = "$SB/home/from-src.conf" ]; then
        pass 'symlink points to expanded target'
    else
        fail 'symlink points to expanded target'
    fi

    assert_eq "$(cat "$SB/home/secret.out")" 's3cr3t-val' 'step reads required env var'
    assert_eq "$(cat "$SB/cwd/stamp dir/note.txt")" "hello 'world' \$HOME \`uname\`" 'custom strap safely quotes params'

    # Second apply: all [ok], handler does NOT run again
    (cd "$SB/cwd" && APP_SECRET='s3cr3t-val' HOME="$SB/home" "$WORK/s2.sh" >"$WORK/apply2.out")
    assert_not_contains "$WORK/apply2.out" '[changed]' 'apply2 makes no changes'
    assert_not_contains "$WORK/apply2.out" '[handler]' 'apply2 does not re-run handler'
    hcount2=$(wc -l <"$SB/home/handler.log")
    assert_eq "$((hcount2))" '1' 'handler log count unchanged on second apply'

    # Final --check exits 0
    (cd "$SB/cwd" && APP_SECRET='s3cr3t-val' HOME="$SB/home" "$WORK/s2.sh" --check >"$WORK/check2.out")
    assert_not_contains "$WORK/check2.out" '[drift]' 'final --check has zero drift'
    assert_contains "$WORK/check2.out" '[ok] write-stamp' 'final --check reports [ok]'

    # Tamper with converged file (content and mode) -> --check detects drift -> apply restores
    printf 'tampered\n' >"$SB/home/from-src.conf"
    chmod 0600 "$SB/home/from-src.conf"
    rc=0
    (cd "$SB/cwd" && APP_SECRET='s3cr3t-val' HOME="$SB/home" "$WORK/s2.sh" --check >"$WORK/tamper_check.out") || rc=$?
    assert_eq "$rc" '2' 'tampered file causes --check exit 2'
    assert_contains "$WORK/tamper_check.out" '[drift] file:~/from-src.conf' 'tampered file reported as drift'
    (cd "$SB/cwd" && APP_SECRET='s3cr3t-val' HOME="$SB/home" "$WORK/s2.sh" >/dev/null)
    if cmp -s "$SB/home/from-src.conf" "$FIXTURES/sample.conf" && [ "$(file_mode "$SB/home/from-src.conf")" = '644' ]; then
        pass 'apply restores tampered file content and mode'
    else
        fail 'apply restores tampered file content and mode'
    fi

    # --only runs only the named step
    SB_ONLY="$WORK/sb_only"
    mkdir -p "$SB_ONLY/home" "$SB_ONLY/cwd"
    (cd "$SB_ONLY/cwd" && APP_SECRET='only-val' HOME="$SB_ONLY/home" "$WORK/s2.sh" --only write-secret-marker --verbose >"$WORK/only.out")
    assert_contains "$WORK/only.out" '[changed] write-secret-marker' '--only applies target step'
    if [ -f "$SB_ONLY/home/secret.out" ] && [ ! -e "$SB_ONLY/home/my work dir" ]; then
        pass '--only skips unrelated steps'
    else
        fail '--only skips unrelated steps'
    fi

    rc=0
    (cd "$SB_ONLY/cwd" && APP_SECRET='only-val' HOME="$SB_ONLY/home" "$WORK/s2.sh" --only nonexistent >/dev/null 2>&1) || rc=$?
    assert_eq "$rc" '1' '--only unknown step exits 1'

    # git primitive end-to-end with local repo and ref
    GIT_SRC="$WORK/git_src"
    GIT_BARE="$WORK/git_bare.git"
    mkdir -p "$GIT_SRC"
    git -C "$GIT_SRC" init -q
    git -C "$GIT_SRC" config user.email 'test@example.com'
    git -C "$GIT_SRC" config user.name 'Test'
    printf 'v1\n' >"$GIT_SRC/version.txt"
    git -C "$GIT_SRC" add version.txt
    git -C "$GIT_SRC" commit -q -m 'v1'
    git -C "$GIT_SRC" tag v1.0.0
    printf 'v2\n' >"$GIT_SRC/version.txt"
    git -C "$GIT_SRC" add version.txt
    git -C "$GIT_SRC" commit -q -m 'v2'
    git clone -q --bare "$GIT_SRC" "$GIT_BARE"

    cat >"$WORK/git.yml" <<EOF
strapped:
  name: git-test
git:
  - repo: $GIT_BARE
    dest: ~/cloned-repo
    ref: v1.0.0
  - repo: $GIT_BARE
    dest: ~/cloned-head
EOF
    "$STRAPPED" compile "$WORK/git.yml" -o "$WORK/git.sh"
    mkdir -p "$WORK/git_home"
    rc=0
    HOME="$WORK/git_home" "$WORK/git.sh" --check >/dev/null || rc=$?
    assert_eq "$rc" '2' 'git --check before clone exits 2'
    HOME="$WORK/git_home" "$WORK/git.sh" >/dev/null
    assert_eq "$(cat "$WORK/git_home/cloned-repo/version.txt")" 'v1' 'git checks out pinned ref'
    assert_eq "$(cat "$WORK/git_home/cloned-head/version.txt")" 'v2' 'git without ref clones default branch'
    if HOME="$WORK/git_home" "$WORK/git.sh" --check >/dev/null; then
        pass 'git --check after apply exits 0'
    else
        fail 'git --check after apply exits 0'
    fi
}

job_diff_mismatch_and_target() {
    cp "$WORK/s2.sh" "$WORK/s2_modified.sh"
    printf '# drift\n' >>"$WORK/s2_modified.sh"
    rc=0
    "$STRAPPED" diff "$FIXTURES/sandbox.yml" "$WORK/s2_modified.sh" >"$WORK/diff.out" || rc=$?
    if [ "$rc" -eq 1 ] && grep -Fq -- '-# drift' "$WORK/diff.out"; then
        pass 'diff exits 1 with unified diff on mismatch'
    else
        fail "diff exits 1 with unified diff on mismatch (rc=$rc)"
    fi

    rc=0
    "$STRAPPED" diff "$FIXTURES/sandbox.yml" "$WORK/missing.sh" >/dev/null 2>&1 || rc=$?
    assert_eq "$rc" '2' 'diff exits 2 on error'

    # target OS guard
    cur_os=$(uname -s)
    if [ "$cur_os" = 'Darwin' ]; then
        ok_target='darwin'
        bad_target='linux'
    else
        ok_target='linux'
        bad_target='darwin'
    fi
    cat >"$WORK/target_ok.yml" <<EOF
strapped:
  name: target-ok
  target: $ok_target
dirs:
  - path: $WORK/t_ok
EOF
    cat >"$WORK/target_bad.yml" <<EOF
strapped:
  name: target-bad
  target: $bad_target
dirs:
  - path: $WORK/t_bad
EOF
    "$STRAPPED" compile "$WORK/target_ok.yml" -o "$WORK/target_ok.sh"
    "$STRAPPED" compile "$WORK/target_bad.yml" -o "$WORK/target_bad.sh"
    if "$WORK/target_ok.sh" >/dev/null; then
        pass 'matching target OS succeeds'
    else
        fail 'matching target OS succeeds'
    fi
    rc=0
    "$WORK/target_bad.sh" >/dev/null 2>&1 || rc=$?
    assert_eq "$rc" '1' 'mismatched target OS fails loudly'
}

job_fixtures_and_pkg() {
    for f in "$FIXTURES/minimal.yml" "$FIXTURES/packages_services.yml"; do
        b=$(basename "$f")
        if "$STRAPPED" lint "$f"; then
            pass "lint $b"
        else
            fail "lint $b"
        fi
    done

    "$STRAPPED" compile "$FIXTURES/minimal.yml" -o "$WORK/minimal.sh"
    "$STRAPPED" compile "$FIXTURES/packages_services.yml" -o "$WORK/ps.sh"

    # packages and services with mocked managers + OpenRC exact match + missing-manager failure
    MOCK_APT="$WORK/mock_apt"
    mkdir -p "$MOCK_APT/bin" "$MOCK_APT/state" "$MOCK_APT/home"
    cat >"$MOCK_APT/bin/dpkg-query" <<EOF
#!/bin/sh
pkg=\$3
if [ -f "$MOCK_APT/state/pkg_\$pkg" ]; then
    printf 'install ok installed\n'
    exit 0
fi
exit 1
EOF
    cat >"$MOCK_APT/bin/apt-get" <<EOF
#!/bin/sh
if [ "\$1" = 'update' ]; then
    printf 'update\n' >>"$MOCK_APT/state/apt_updates"
    exit 0
fi
if [ "\$1" = 'install' ] && [ "\$2" = '-y' ] && [ "\$3" = '--no-install-recommends' ]; then
    shift 3
    for _pkg in "\$@"; do
        touch "$MOCK_APT/state/pkg_\$_pkg"
    done
    exit 0
fi
printf 'unexpected apt-get args: %s\n' "\$*" >&2
exit 1
EOF
    cat >"$MOCK_APT/bin/systemctl" <<EOF
#!/bin/sh
case "\$1" in
    is-active) [ -f "$MOCK_APT/state/svc_active_\$3" ] ;;
    is-enabled) [ -f "$MOCK_APT/state/svc_enabled_\$3" ] ;;
    enable)
        touch "$MOCK_APT/state/svc_enabled_\$3"
        touch "$MOCK_APT/state/svc_active_\$3"
        ;;
esac
EOF
    chmod +x "$MOCK_APT/bin/dpkg-query" "$MOCK_APT/bin/apt-get" "$MOCK_APT/bin/systemctl"

    rc=0
    HOME="$MOCK_APT/home" PATH="$MOCK_APT/bin:$PATH" "$WORK/ps.sh" --check >/dev/null || rc=$?
    assert_eq "$rc" '2' 'apt+systemd initial --check exits 2'
    if [ ! -e "$MOCK_APT/state/apt_updates" ]; then
        pass 'apt --check never runs apt-get update'
    else
        fail 'apt --check never runs apt-get update'
    fi
    rc=0
    HOME="$MOCK_APT/home" PATH="$MOCK_APT/bin:$PATH" "$WORK/ps.sh" --dry-run >/dev/null || rc=$?
    assert_eq "$rc" '2' 'apt+systemd --dry-run exits 2'
    if [ ! -e "$MOCK_APT/state/apt_updates" ]; then
        pass 'apt --dry-run never runs apt-get update'
    else
        fail 'apt --dry-run never runs apt-get update'
    fi
    HOME="$MOCK_APT/home" PATH="$MOCK_APT/bin:$PATH" "$WORK/ps.sh" >/dev/null
    apt_upd_count=$(wc -l <"$MOCK_APT/state/apt_updates")
    assert_eq "$((apt_upd_count))" '1' 'apt-get update runs once across multiple package installs'
    HOME="$MOCK_APT/home" PATH="$MOCK_APT/bin:$PATH" "$WORK/ps.sh" >/dev/null
    apt_upd_count2=$(wc -l <"$MOCK_APT/state/apt_updates")
    assert_eq "$((apt_upd_count2))" '1' 'converged apt apply does not re-run apt-get update'
    if HOME="$MOCK_APT/home" PATH="$MOCK_APT/bin:$PATH" "$WORK/ps.sh" --check >/dev/null; then
        pass 'apt+systemd converges and --check exits 0'
    else
        fail 'apt+systemd converges and --check exits 0'
    fi

    # Mock brew (ripgrep -> rg) + OpenRC (seed demo-svcd to verify exact match, not substring)
    MOCK_BREW="$WORK/mock_brew"
    mkdir -p "$MOCK_BREW/bin" "$MOCK_BREW/state" "$MOCK_BREW/home"
    for cmd in awk cat chmod dirname grep mkdir mktemp mv printf rm stat tail touch wc; do
        p=$(command -v "$cmd")
        ln -sf "$p" "$MOCK_BREW/bin/$cmd"
    done
    printf ' demo-svcd | default\n' >"$MOCK_BREW/state/rc_enabled"
    cat >"$MOCK_BREW/bin/brew" <<EOF
#!/bin/sh
case "\$1" in
    list) [ -f "$MOCK_BREW/state/brew_\$3" ] ;;
    install) touch "$MOCK_BREW/state/brew_\$2" ;;
esac
EOF
    cat >"$MOCK_BREW/bin/rc-service" <<EOF
#!/bin/sh
case "\$2" in
    status) [ -f "$MOCK_BREW/state/rc_active_\$1" ] ;;
    start) touch "$MOCK_BREW/state/rc_active_\$1" ;;
esac
EOF
    cat >"$MOCK_BREW/bin/rc-update" <<EOF
#!/bin/sh
case "\$1" in
    show) cat "$MOCK_BREW/state/rc_enabled" 2>/dev/null || true ;;
    add) printf ' %s | default\n' "\$2" >>"$MOCK_BREW/state/rc_enabled" ;;
esac
EOF
    chmod +x "$MOCK_BREW/bin/brew" "$MOCK_BREW/bin/rc-service" "$MOCK_BREW/bin/rc-update"

    # Active demo-svc without being listed in rc-update (only demo-svcd is listed) must still drift!
    touch "$MOCK_BREW/state/rc_active_demo-svc"
    rc=0
    HOME="$MOCK_BREW/home" PATH="$MOCK_BREW/bin" "$WORK/ps.sh" --only service:demo-svc --check >/dev/null || rc=$?
    assert_eq "$rc" '2' 'OpenRC enabled check does not substring-match demo-svcd'
    rm -f "$MOCK_BREW/state/rc_active_demo-svc"

    HOME="$MOCK_BREW/home" PATH="$MOCK_BREW/bin" "$WORK/ps.sh" >/dev/null
    if [ -f "$MOCK_BREW/state/brew_rg" ] && [ -f "$MOCK_BREW/state/brew_curl" ]; then
        pass 'packages per-manager brew override installs rg'
    else
        fail 'packages per-manager brew override installs rg'
    fi
    if HOME="$MOCK_BREW/home" PATH="$MOCK_BREW/bin" "$WORK/ps.sh" --check >/dev/null; then
        pass 'brew+openrc converges and --check exits 0'
    else
        fail 'brew+openrc converges and --check exits 0'
    fi

    # Missing package manager fails loudly (never falls back to command -v)
    MOCK_NONE="$WORK/mock_none"
    mkdir -p "$MOCK_NONE/bin"
    for cmd in cat chmod dirname grep mkdir mktemp mv printf rm; do
        p=$(command -v "$cmd")
        ln -sf "$p" "$MOCK_NONE/bin/$cmd"
    done
    printf '#!/bin/sh\nexit 0\n' >"$MOCK_NONE/bin/curl"
    chmod +x "$MOCK_NONE/bin/curl"
    rc=0
    PATH="$MOCK_NONE/bin" "$WORK/ps.sh" --only package:curl --check >"$WORK/nopkg.out" 2>&1 || rc=$?
    if [ "$rc" -eq 1 ] && grep -Fq 'no supported package manager' "$WORK/nopkg.out"; then
        pass 'missing package manager fails loudly without command -v fallback'
    else
        fail "missing package manager fails loudly (rc=$rc)"
    fi
}

job_modes_tpl_secrets() {
    # Files without mode preserve existing permissions / respect umask; sticky dir mode converges; check stdout silenced
    cat >"$WORK/modes.yml" <<'EOF'
dirs:
  - path: ~/sticky
    mode: "1777"
files:
  - path: ~/new.conf
    content: |
      fresh=1
  - path: ~/existing.sh
    content: |
      #!/bin/sh
      echo updated
steps:
  - name: quiet-check
    check: command -v sh
    apply: "true"
EOF
    "$STRAPPED" compile "$WORK/modes.yml" -o "$WORK/modes.sh"
    mkdir -p "$WORK/modes_home"
    printf '#!/bin/sh\necho old\n' >"$WORK/modes_home/existing.sh"
    chmod 0755 "$WORK/modes_home/existing.sh"
    (umask 022 && HOME="$WORK/modes_home" "$WORK/modes.sh" >"$WORK/modes_apply.out")
    assert_eq "$(file_mode "$WORK/modes_home/new.conf")" '644' 'new file without mode respects umask 022'
    assert_eq "$(file_mode "$WORK/modes_home/existing.sh")" '755' 'existing file without mode preserves 0755'
    assert_eq "$(file_mode "$WORK/modes_home/sticky")" '1777' 'sticky dir mode 1777 applied'
    if HOME="$WORK/modes_home" "$WORK/modes.sh" --check >"$WORK/modes_check.out"; then
        pass 'sticky mode and mode-less files converge cleanly'
    else
        fail 'sticky mode and mode-less files converge cleanly'
    fi
    assert_not_contains "$WORK/modes_check.out" '/bin/sh' 'check stdout does not leak into output'

    # Single-pass {{param}} substitution: no cross-param injection, literal {{...}} allowed
    mkdir -p "$WORK/tpl_straps"
    cat >"$WORK/tpl_straps/pair.yml" <<'EOF'
name: pair
params:
  - a
  - b
  - dest
check: |
  test -f {{dest}}
apply: |
  printf '%s|%s\n' {{a}} {{b}} > {{dest}}
EOF
    cat >"$WORK/tpl.yml" <<EOF
strapped:
  straps_dir: tpl_straps
pair:
  a: "{{b}} and {{mustache}}"
  b: "x; touch $WORK/pwned"
  dest: "$WORK/pair.out"
EOF
    "$STRAPPED" compile "$WORK/tpl.yml" -o "$WORK/tpl.sh"
    "$WORK/tpl.sh" >/dev/null
    if [ ! -e "$WORK/pwned" ] && [ "$(cat "$WORK/pair.out")" = "{{b}} and {{mustache}}|x; touch $WORK/pwned" ]; then
        pass 'single-pass strap substitution blocks cross-param injection and keeps literal {{...}}'
    else
        fail 'single-pass strap substitution blocks cross-param injection and keeps literal {{...}}'
    fi

    # Secret guardrail (rejects hardcoded secrets, allows non-secret suffixes, expands env_required strap params)
    cat >"$WORK/sec_privkey.yml" <<'EOF'
files:
  - path: ~/id
    content: |
      -----BEGIN OPENSSH PRIVATE KEY-----
      fake-body
      -----END OPENSSH PRIVATE KEY-----
EOF
    check_secret_rejected 'private key' "$WORK/sec_privkey.yml"

    cat >"$WORK/sec_ghp.yml" <<'EOF'
lines:
  - path: ~/.env
    line: "GITHUB_TOKEN=ghp_1234567890abcdef"
EOF
    check_secret_rejected 'ghp_ token' "$WORK/sec_ghp.yml"

    cat >"$WORK/sec_sk.yml" <<'EOF'
lines:
  - path: ~/.env
    line: "OPENAI=sk-proj1234567890abcdef"
EOF
    check_secret_rejected 'sk- key' "$WORK/sec_sk.yml"

    cat >"$WORK/sec_akia.yml" <<'EOF'
lines:
  - path: ~/.env
    line: "AWS=AKIAIOSFODNN7EXAMPLE"
EOF
    check_secret_rejected 'AKIA key' "$WORK/sec_akia.yml"

    cat >"$WORK/sec_xoxb.yml" <<'EOF'
lines:
  - path: ~/.env
    line: "SLACK=xoxb-123456789-abcdef"
EOF
    check_secret_rejected 'xoxb- token' "$WORK/sec_xoxb.yml"

    cat >"$WORK/sec_keyname.yml" <<'EOF'
strapped:
  straps_dir: fixtures_unused
custom:
  api_key: "literal-not-env"
EOF
    check_secret_rejected 'literal api_key' "$WORK/sec_keyname.yml"

    printf 'secret=gho_1234567890abcdef\n' >"$WORK/leaked.txt"
    cat >"$WORK/sec_src.yml" <<EOF
files:
  - path: ~/leaked
    src: $WORK/leaked.txt
EOF
    check_secret_rejected 'secret in files[].src' "$WORK/sec_src.yml"

    mkdir -p "$WORK/sec_ok_straps"
    cat >"$WORK/sec_ok_straps/auth.yml" <<'EOF'
name: auth-write
params:
  - token
  - token_url
  - password_file
  - dest
check: |
  test -f {{dest}} && printf '%s|%s|%s\n' {{token}} {{token_url}} {{password_file}} | cmp -s - {{dest}}
apply: |
  printf '%s|%s|%s\n' {{token}} {{token_url}} {{password_file}} > {{dest}}
EOF
    cat >"$WORK/sec_ok.yml" <<EOF
strapped:
  straps_dir: sec_ok_straps
  env_required:
    - MY_TOKEN
auth:
  token: "\${MY_TOKEN:?missing}"
  token_url: "https://auth.example.com/token"
  password_file: "/etc/app/pw"
  dest: "$WORK/auth.out"
EOF
    "$STRAPPED" compile "$WORK/sec_ok.yml" -o "$WORK/sec_ok.sh"
    if MY_TOKEN='runtime-secret-42' "$WORK/sec_ok.sh" >/dev/null \
        && [ "$(cat "$WORK/auth.out")" = 'runtime-secret-42|https://auth.example.com/token|/etc/app/pw' ]; then
        pass 'env_required strap param expands at runtime and token_url/password_file are accepted'
    else
        fail 'env_required strap param expands at runtime and token_url/password_file are accepted'
    fi
}

# Wave 1: 4 balanced CPU-bound jobs (compile sandbox x2, lint sandbox, error/CLI checks)
run_job compile_s2 job_compile_s2
pid_compile_s2=$!
run_job compile_s1 job_compile_s1
pid_compile_s1=$!
run_job lint_sandbox job_lint_sandbox
pid_lint_sandbox=$!
run_job errors_and_cli job_errors_and_cli
pid_errors_and_cli=$!

collect_job compile_s2 "$pid_compile_s2"
collect_job compile_s1 "$pid_compile_s1"
collect_job lint_sandbox "$pid_lint_sandbox"
collect_job errors_and_cli "$pid_errors_and_cli"

if [ -f "$WORK/s1.sh" ] && [ -f "$WORK/s2.sh" ] && cmp -s "$WORK/s1.sh" "$WORK/s2.sh" && [ -x "$WORK/s2.sh" ]; then
    pass 'compile determinism and -o executable'
else
    fail 'compile determinism and -o executable'
fi

# Wave 2: 4 balanced jobs consuming s2.sh and covering remaining fixtures/primitives/guardrails
run_job diff_match_and_sandbox job_diff_match_and_sandbox
pid_diff_match_and_sandbox=$!
run_job diff_mismatch_and_target job_diff_mismatch_and_target
pid_diff_mismatch_and_target=$!
run_job fixtures_and_pkg job_fixtures_and_pkg
pid_fixtures_and_pkg=$!
run_job modes_tpl_secrets job_modes_tpl_secrets
pid_modes_tpl_secrets=$!

collect_job diff_match_and_sandbox "$pid_diff_match_and_sandbox"
collect_job diff_mismatch_and_target "$pid_diff_mismatch_and_target"
collect_job fixtures_and_pkg "$pid_fixtures_and_pkg"
collect_job modes_tpl_secrets "$pid_modes_tpl_secrets"

# Tree-shaking invariant (every defined function is called) and zero eval
for compiled in "$WORK/minimal.sh" "$WORK/s2.sh" "$WORK/ps.sh"; do
    base=$(basename "$compiled")
    assert_all_functions_called "$compiled" "every defined function called in $base"
    if grep -Eq '(^|[^A-Za-z0-9_])eval([^A-Za-z0-9_]|$)' "$compiled"; then
        fail "zero eval in $base"
    else
        pass "zero eval in $base"
    fi
done
assert_not_contains "$WORK/s2.sh" 'unused-handler' 'tree-shake omits unreferenced handler'

PASS=$(grep -c '^P$' "$COUNTS" || true)
FAIL=$(grep -c '^F$' "$COUNTS" || true)
printf '\nSummary: %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
