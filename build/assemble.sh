#!/bin/sh
set -eu

out=${1:-strapped}
out_dir=$(dirname "$out")
mkdir -p "$out_dir"
tmp=$(mktemp "$out_dir/.strapped-build.XXXXXX")
trap 'rm -f "$tmp"' EXIT

cat \
    src/00-header.sh \
    src/10-yaml.sh \
    src/20-runtime.sh \
    src/30-primitives.sh \
    src/40-cli.sh >"$tmp"

chmod 0755 "$tmp"
mv -f "$tmp" "$out"
