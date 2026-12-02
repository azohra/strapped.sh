#!/bin/sh
set -eu

out=${1:-strapped}
out_dir=$(dirname "$out")
mkdir -p "$out_dir"
tmp=$(mktemp "$out_dir/.strapped-build.XXXXXX")
trap 'rm -f "$tmp"' EXIT

if [ -n "${STRAPPED_VERSION:-}" ]; then
    case "$STRAPPED_VERSION" in
        *[!A-Za-z0-9._+-]*)
            printf 'assemble.sh: invalid STRAPPED_VERSION: %s\n' "$STRAPPED_VERSION" >&2
            exit 1
            ;;
    esac
    awk -v ver="$STRAPPED_VERSION" '
        !replaced && /^STRAPPED_VERSION=/ {
            printf "STRAPPED_VERSION=\047%s\047\n", ver
            replaced = 1
            next
        }
        { print }
    ' src/00-header.sh >"$tmp"
    cat \
        src/10-yaml.sh \
        src/20-runtime.sh \
        src/30-primitives.sh \
        src/40-cli.sh >>"$tmp"
else
    cat \
        src/00-header.sh \
        src/10-yaml.sh \
        src/20-runtime.sh \
        src/30-primitives.sh \
        src/40-cli.sh >"$tmp"
fi

chmod 0755 "$tmp"
mv -f "$tmp" "$out"
