#!/bin/sh
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
STRAPPED="$ROOT/strapped"

if ! command -v docker >/dev/null 2>&1; then
    printf 'container.sh: docker is required\n' >&2
    exit 1
fi
if ! docker info >/dev/null 2>&1; then
    printf 'container.sh: docker daemon is not reachable\n' >&2
    exit 1
fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/strapped-container.XXXXXX")
ACTIVE_CID=''
cleanup() {
    if [ -n "$ACTIVE_CID" ]; then
        docker rm -f "$ACTIVE_CID" >/dev/null 2>&1 || true
    fi
    rm -rf "$WORK"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

cat >"$WORK/recipe.yml" <<'EOF'
strapped:
  name: container-smoke
  target: linux

packages:
  - jq
  - tree

dirs:
  - path: /srv/strapped-test
    mode: "0750"

files:
  - path: /srv/strapped-test/app.conf
    mode: "0640"
    content: |
      # literal shell bytes must survive intact
      greeting='hello world'
      home=$HOME
      cmd=`id`
    notify: mark-reloaded

lines:
  - path: /srv/strapped-test/env.list
    line: "STRAPPED_ENV='container $HOME'"
    notify: mark-reloaded

symlinks:
  - src: /srv/strapped-test/app.conf
    dest: /srv/strapped-test/current.conf

steps:
  - name: verify-jq
    deps:
      - jq
    check: test -f /srv/strapped-test/jq.ok
    apply: jq -n '{ok:true}' > /srv/strapped-test/jq.ok

handlers:
  mark-reloaded:
    apply: printf 'reloaded\n' >> /srv/strapped-test/handler.log
EOF

"$STRAPPED" lint "$WORK/recipe.yml" &
lint_pid=$!
"$STRAPPED" compile "$WORK/recipe.yml" -o "$WORK/setup.sh" &
compile_pid=$!
(
    trap - EXIT HUP INT TERM
    if [ $# -gt 0 ]; then
        for _img in "$@"; do
            docker image inspect "$_img" >/dev/null 2>&1 || docker pull -q "$_img" >/dev/null
        done
    else
        for _img in alpine:3 debian:12-slim; do
            docker image inspect "$_img" >/dev/null 2>&1 || docker pull -q "$_img" >/dev/null
        done
    fi
) &
pull_pid=$!

prep_rc=0
wait "$lint_pid" || prep_rc=$?
wait "$compile_pid" || prep_rc=$?
wait "$pull_pid" || prep_rc=$?
[ "$prep_rc" -eq 0 ] || exit "$prep_rc"

cat >"$WORK/verify.sh" <<'EOF'
#!/bin/sh
set -eu

fail() {
    printf 'FAIL: %s\n' "$1" >&2
    exit 1
}

assert_contains() {
    if ! grep -Fq -- "$2" "$1"; then
        printf 'FAIL: expected %s in %s\n' "$2" "$1" >&2
        cat "$1" >&2
        exit 1
    fi
}

assert_not_contains() {
    if grep -Fq -- "$2" "$1"; then
        printf 'FAIL: unexpected %s in %s\n' "$2" "$1" >&2
        cat "$1" >&2
        exit 1
    fi
}

has_apt_lists() {
    for _f in /var/lib/apt/lists/*_Packages; do
        [ -e "$_f" ] && return 0
    done
    return 1
}

# 1. Initial --check must detect drift (exit 2) without mutating host or apt cache
rc=0
sh /tmp/setup.sh --check >/tmp/check1.out || rc=$?
[ "$rc" -eq 2 ] || fail "initial --check exited $rc, want 2"
assert_contains /tmp/check1.out '[drift] package:jq'
assert_contains /tmp/check1.out '[drift] package:tree'
assert_contains /tmp/check1.out '[drift] dir:/srv/strapped-test'
assert_contains /tmp/check1.out '[drift] file:/srv/strapped-test/app.conf'
assert_contains /tmp/check1.out '[drift] line:/srv/strapped-test/env.list'
assert_contains /tmp/check1.out '[drift] symlink:/srv/strapped-test/current.conf'
assert_contains /tmp/check1.out '[drift] verify-jq'
[ ! -e /srv/strapped-test ] || fail 'initial --check created /srv/strapped-test'
if command -v apt-get >/dev/null 2>&1 && has_apt_lists; then
    fail 'initial --check populated /var/lib/apt/lists'
fi

# 2. --dry-run must report [would-run] (exit 2) without mutating host or apt cache
rc=0
sh /tmp/setup.sh --dry-run >/tmp/dry.out || rc=$?
[ "$rc" -eq 2 ] || fail "--dry-run exited $rc, want 2"
assert_contains /tmp/dry.out '[would-run] package:jq'
assert_contains /tmp/dry.out '[would-run] file:/srv/strapped-test/app.conf'
[ ! -e /srv/strapped-test ] || fail '--dry-run created /srv/strapped-test'
if command -v apt-get >/dev/null 2>&1 && has_apt_lists; then
    fail '--dry-run populated /var/lib/apt/lists'
fi

# 3. First apply must converge packages, primitives, steps, and run handler once
sh /tmp/setup.sh >/tmp/apply1.out
assert_contains /tmp/apply1.out '[changed] package:jq'
assert_contains /tmp/apply1.out '[changed] package:tree'
assert_contains /tmp/apply1.out '[changed] dir:/srv/strapped-test'
assert_contains /tmp/apply1.out '[changed] file:/srv/strapped-test/app.conf'
assert_contains /tmp/apply1.out '[changed] line:/srv/strapped-test/env.list'
assert_contains /tmp/apply1.out '[changed] symlink:/srv/strapped-test/current.conf'
assert_contains /tmp/apply1.out '[changed] verify-jq'
assert_contains /tmp/apply1.out '[handler] mark-reloaded'

command -v jq >/dev/null 2>&1 || fail 'jq not installed'
command -v tree >/dev/null 2>&1 || fail 'tree not installed'
[ "$(stat -c '%a' /srv/strapped-test)" = '750' ] || fail 'dir mode mismatch'
[ "$(stat -c '%a' /srv/strapped-test/app.conf)" = '640' ] || fail 'file mode mismatch'

cat >/tmp/expected.conf <<'CONF'
# literal shell bytes must survive intact
greeting='hello world'
home=$HOME
cmd=`id`
CONF
cmp -s /tmp/expected.conf /srv/strapped-test/app.conf || fail 'file content mismatch'
grep -Fqx -- "STRAPPED_ENV='container \$HOME'" /srv/strapped-test/env.list || fail 'line content mismatch'
[ -L /srv/strapped-test/current.conf ] || fail 'symlink missing'
[ "$(readlink /srv/strapped-test/current.conf)" = '/srv/strapped-test/app.conf' ] || fail 'symlink target mismatch'
[ "$(jq -r '.ok' /srv/strapped-test/jq.ok)" = 'true' ] || fail 'verify-jq output mismatch'
hcount=$(wc -l </srv/strapped-test/handler.log)
[ "$((hcount))" -eq 1 ] || fail "handler ran $((hcount)) times, want 1"

# 4. Second apply must be idempotent (zero changes, handler does not re-run)
sh /tmp/setup.sh >/tmp/apply2.out
assert_not_contains /tmp/apply2.out '[changed]'
assert_not_contains /tmp/apply2.out '[handler]'
assert_contains /tmp/apply2.out '[ok] package:jq'
assert_contains /tmp/apply2.out '[ok] verify-jq'
hcount2=$(wc -l </srv/strapped-test/handler.log)
[ "$((hcount2))" -eq 1 ] || fail "handler re-ran on second apply (count=$((hcount2)))"

# 5. Final --check must exit 0 with zero drift
sh /tmp/setup.sh --check >/tmp/check2.out
assert_not_contains /tmp/check2.out '[drift]'
assert_contains /tmp/check2.out '[ok] package:jq'
assert_contains /tmp/check2.out '[ok] symlink:/srv/strapped-test/current.conf'

# 6. Drift injection and re-convergence
rm -f /srv/strapped-test/current.conf
rc=0
sh /tmp/setup.sh --check >/tmp/drift.out || rc=$?
[ "$rc" -eq 2 ] || fail "drift --check exited $rc, want 2"
assert_contains /tmp/drift.out '[drift] symlink:/srv/strapped-test/current.conf'
sh /tmp/setup.sh >/tmp/reconverge.out
assert_contains /tmp/reconverge.out '[ok] package:jq'
assert_contains /tmp/reconverge.out '[changed] symlink:/srv/strapped-test/current.conf'
sh /tmp/setup.sh --check >/dev/null

printf 'container check passed\n'
EOF

run_image() {
    _ri_image=$1
    printf '=== Testing %s ===\n' "$_ri_image"
    ACTIVE_CID=$(docker create "$_ri_image" /bin/sh /tmp/verify.sh)
    docker cp "$WORK/setup.sh" "$ACTIVE_CID:/tmp/setup.sh"
    docker cp "$WORK/verify.sh" "$ACTIVE_CID:/tmp/verify.sh"
    docker start -a "$ACTIVE_CID"
    docker rm -f "$ACTIVE_CID" >/dev/null 2>&1 || true
    ACTIVE_CID=''
}

if [ $# -gt 0 ]; then
    for img in "$@"; do
        run_image "$img"
    done
else
    run_image alpine:3
    run_image debian:12-slim
fi
