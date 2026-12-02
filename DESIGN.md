# strapped.sh design

`strapped.sh` compiles a declarative YAML machine recipe into one standalone POSIX `/bin/sh` script.

## Why a compiler

The retired v0.3 runtime fetched shell straps from a hosted registry and sourced them with `eval` and Bash-only syntax. Every host run depended on an external service, hid what would execute until runtime, and required Bash, `curl`, and `ysh` on the target machine.

Compiling recipes to one static `/bin/sh` file changes those constraints:

- Target hosts run the script with `/bin/sh` alone, without `strapped`, `ysh`, or network access to a registry.
- Operators review and commit the generated shell with `strapped diff` and `git diff`.
- `sh -n` and `shellcheck -s sh` check the code that runs, including custom `steps` and expanded local straps.

## Contracts

1. **Strict POSIX `/bin/sh` on both sides.** Both `strapped` and every emitted script run under `/bin/sh` with `set -eu`, zero `eval`, and zero `shellcheck -s sh` warnings.
2. **Deterministic output.** Emitted scripts contain no timestamps, absolute source paths, or random identifiers. Heredoc delimiters (`EOF_STRAPPED_<n>`) increment only when embedded content contains a matching line.
3. **Tree-shaken runtime.** Helpers (`pkg_*`, `path_mode`, `path_has_owner`, `write_file_atomic`, `append_line`, `git_*`, `svc_*`, `require_cmd`, and handler machinery) are emitted only when the recipe needs them. Unused handlers are validated at compile time and omitted from output.
4. **No indirect execution.** Steps and handlers compile to named shell functions called directly, never through `eval` or dynamic dispatch. `apply` bodies run at top level (never inside an `if`, `&&`, or `||` condition) so `set -eu` stays active on every line of a multi-line command.
5. **Fail closed on hosts and secrets.** `packages` fails loudly when no supported package manager is present instead of falling back to `command -v`. Recipes, local straps, and `files[].src` inputs containing private keys, common token prefixes, or literal values under secret-like keys fail compilation so credentials do not land in git.
6. **Local straps only.** Custom straps live alongside recipes under `<straps_dir>/<key>.yml` and expand at compile time in one pass with POSIX quoting, so substituted values are never rescanned. Unquoted `{{raw:param}}` requires explicit opt-in via `raw_params`.

## Compiler structure

Modular sources under `src/` concatenate in order via `build/assemble.sh` into the checked-in `strapped` executable:

- `src/00-header.sh`: version, diagnostics, POSIX quoting (`sh_quote`, `sh_quote_path`), octal mode normalisation, and collision-free heredoc delimiter selection.
- `src/10-yaml.sh`: `ysh` wrappers (with `env`, file, and `eval` operators disabled) and the compile-time secret guardrail.
- `src/20-runtime.sh`: tree-shaken runtime emitters, CLI flag parsing, `EXIT` error trap with FD 3/4 output capture, and script assembly.
- `src/30-primitives.sh`: compilers for the eight built-in primitives, local straps, and static handlers.
- `src/40-cli.sh`: `compile`, `diff`, `lint`, `--version`, and `--help`.

## Tradeoffs

- **Double-quoting `$` and `` ` `` in `sh_quote`.** Single-quoted literals containing `$` or backticks trigger ShellCheck `SC2016`. Switching those strings to double quotes with `\`, `"`, `$`, and `` ` `` escaped preserves exact bytes while keeping emitted scripts free of `# shellcheck disable` directives.
- **One heredoc per file.** Piping `step_content_<n>()` into both `cmp -s -` (check) and `write_file_atomic` (apply) avoids duplicating embedded files in the script and guarantees check and apply see the same bytes.
- **Literal `files` and `lines`.** Config files routinely contain `$PATH`, `$HOME`, nginx `$host`, or shell fragments that should not be interpolated. Runtime environment expansion stays in `steps`, `handlers`, and `env_required` strap parameters instead of adding a template engine to `files`.
- **Checksum-pinned `ysh` via `mise` HTTP backend.** Because `ysh` is one portable shell script, downloading the SHA-256-verified release artifact works the same on macOS and Linux CI without GitHub API rate limits or release-age delays.
- **Lazy once-per-run `apt-get update`.** Fresh Debian and Ubuntu containers and cloud VMs ship with an empty package index, so `apt-get install` fails unless `apt-get update` has run. When a recipe uses `packages`, `strapped` emits `APT_UPDATED=0` alongside `pkg_install` and runs `DEBIAN_FRONTEND=noninteractive apt-get update -qq` once right before the first `apt-get install -y --no-install-recommends`. `--check`, `--dry-run`, and converged hosts where `pkg_has` passes never run `apt-get update`.
