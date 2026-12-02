<p align="center">
  <img src="_static/_www/brand/hero.svg" alt="strapped.sh — YAML recipes in. One plain /bin/sh script out." width="900">
</p>

<p align="center">
  <a href="https://strapped.azohra.com">Website</a> ·
  <a href="https://strapped.azohra.com/docs/">Docs</a> ·
  <a href="DESIGN.md">Design</a>
</p>

---

`strapped.sh` compiles a YAML machine recipe into one POSIX `/bin/sh` script you can read in a pull request before running it on a box. Target hosts need `/bin/sh` and whatever utilities your steps call; the compiler itself is `/bin/sh` plus [YAML.sh](https://github.com/azohra/yaml.sh) (`ysh`).

Write a recipe (`box.yml`):

```yaml
strapped:
  name: dev-box
  target: linux

packages:
  - git
  - name: ripgrep
    apt: ripgrep
    brew: rg

dirs:
  - path: ~/.config/app
    mode: "0750"

files:
  - path: ~/.config/app/config.ini
    mode: "0644"
    content: |
      colour = auto
    notify: reload-app

handlers:
  reload-app:
    apply: printf 'reloaded\n'
```

Lint, compile, and run it:

```console
$ ./strapped lint box.yml
$ ./strapped compile box.yml -o box.sh
$ ./box.sh --check       # exit 0 converged, 2 drift, 1 error
$ ./box.sh --dry-run     # print [would-run] without changing anything
$ ./box.sh               # converge state and run notified handlers once
```

For the file step above, `strapped` emits one heredoc function shared by check and apply, expands leading `~/` to `"${HOME}/..."`, and writes through a temp file in the destination directory:

```sh
step_content_4() {
    cat <<'EOF_STRAPPED_4'
colour = auto
EOF_STRAPPED_4
}

step_check_4() {
    [ -f "${HOME}/.config/app/config.ini" ] || return 1
    [ "$(path_mode "${HOME}/.config/app/config.ini")" = '644' ] || return 1
    step_content_4 | cmp -s - "${HOME}/.config/app/config.ini"
}

step_apply_4() {
    step_content_4 | write_file_atomic "${HOME}/.config/app/config.ini" '0644' ''
}
```

Only the helpers a recipe uses end up in `box.sh`. Output is deterministic, contains no `eval`, and passes `shellcheck -s sh` with zero warnings.

## Install

With Homebrew (installs `azohra/tools/ysh` alongside `strapped`):

```sh
brew install azohra/tools/strapped
```

Or download the checksum-pinned release script directly:

```sh
curl -fsSL https://strapped.azohra.com/install | sh
```

Set `STRAPPED_INSTALL_DIR` to install into another directory (`curl -fsSL https://strapped.azohra.com/install | STRAPPED_INSTALL_DIR="$HOME/.local/bin" sh`). Compiling recipes also requires `ysh` ([YAML.sh](https://yaml.azohra.com)), which you can install with `brew install azohra/tools/ysh` or `curl -fsSL https://yaml.azohra.com/install | sh`.

## Prerequisites

Compiling recipes needs `/bin/sh`, standard POSIX utilities (`awk`, `cmp`, `diff`, `grep`, `mktemp`, `sed`, `tr`), and `ysh` (`azohra/yaml.sh`). `strapped lint` runs `shellcheck -s sh` when `shellcheck` is on `PATH`, and warns on stderr if it is absent.

With `mise`:

```sh
mise install
```

Running a compiled script needs `/bin/sh` and the host utilities its steps invoke.

## CLI

```sh
strapped compile <recipe.yml> [-o <out.sh>]  # emit POSIX /bin/sh to stdout or atomically to out.sh
strapped diff <recipe.yml> <existing.sh>     # exit 0 match, 1 diff (unified), 2 error
strapped lint <recipe.yml>                   # compile and check with sh -n and shellcheck -s sh
strapped --version
strapped --help
```

Compiled output is deterministic, so `strapped diff` and `git diff` stay clean when a recipe has not changed. Generated scripts accept `--check`, `--dry-run`, `--only <step>`, `--verbose`, and `--help`.

## Recipe schema

An optional `strapped:` header sets metadata and preflight guards:

- `name`: label printed by `--help` (defaults to the recipe filename stem).
- `target`: `linux`, `darwin`, or `any` (default). `linux` and `darwin` emit a `uname -s` check before steps run.
- `straps_dir`: directory for local custom straps (defaults to `straps` relative to the recipe file).
- `env_required`: environment variables that must be set and non-empty before steps run (exits `1` otherwise).

Unknown keys in any recipe, primitive, handler, or local strap mapping fail compilation.

### Built-in primitives

| Key | Fields | Behaviour |
| --- | --- | --- |
| `packages` | string or `{ name, apt?, apk?, dnf?, pacman?, brew?, notify? }` | Checks and installs via `dpkg-query`/`apt-get`, `apk`, `rpm`/`dnf`, `pacman`, or `brew`. Fails if none is present; never falls back to `command -v`. On `apt-get`, refreshes the index once with `apt-get update -qq` on the first install and passes `--no-install-recommends`. |
| `dirs` | `{ path, name?, mode?, owner?, notify? }` | Checks existence, octal mode, and owner; applies with `mkdir -p`, `chmod`, and `chown`. |
| `files` | `{ path, content \| src, name?, mode?, owner?, notify? }` | Embeds inline `content` or local `src` (relative to the recipe) in a collision-free single-quoted heredoc; checks with `cmp -s -` and writes atomically via `mktemp` and `mv`. |
| `lines` | `{ path, line, name?, notify? }` | Checks a single literal line with `grep -Fqx` (multi-line values fail compilation); creates parent directories and appends if absent. |
| `symlinks` | `{ src, dest, name?, notify? }` | Checks `readlink`; creates parent directories and runs `ln -sfn`. |
| `git` | `{ repo, dest, ref?, name?, notify? }` | Clones or fetches and checks out `ref` (branch, tag, or commit). |
| `services` | `{ name, state?, notify? }` | Manages `running`/`started`, `stopped`, `enabled`, or `disabled` via `systemctl` or OpenRC (`rc-service`/`rc-update`). |
| `steps` | `{ name, check, apply, deps?, notify? }` | Runs arbitrary POSIX `check` and `apply` commands; silences `check` stdout while keeping stderr, and verifies `deps` with `command -v` before applying. |

When `files` omits `mode`, an existing file keeps its permissions and a new file uses `0666 & ~umask`.

Default step names for `--only <step>` are `package:<name>`, `service:<name>`, `dir:<path>`, `file:<path>`, `line:<path>`, `symlink:<dest>`, `git:<dest>`, or the strap's `name`. `steps` requires `name`; `dirs`, `files`, `lines`, `symlinks`, `git`, and local straps accept an optional `name` override. Duplicate names are disambiguated with `#2`, `#3`, and so on.

### Local straps

Any top-level recipe key outside the built-in keys resolves to `<straps_dir>/<key>.yml`:

```yaml
name: write-stamp
deps:
  - printf
params:
  - dest
  - message
check: |
  test -f {{dest}} && [ "$(cat {{dest}})" = {{message}} ]
apply: |
  mkdir -p "$(dirname {{dest}})"
  printf '%s\n' {{message}} > {{dest}}
```

`{{param}}` expands in one pass with POSIX quoting, so substituted values are never rescanned for placeholders. Unquoted `{{raw:param}}` fails compilation unless the strap lists that parameter under `raw_params`. Straps are local files; `strapped` never fetches straps over the network.

### Handlers and secrets

Define handlers under `handlers: { <name>: { apply: <cmd> } }` and trigger them with `notify` (a handler name or list of names) on any step. Notified handlers run once at the end of `apply`, never in `--check` or `--dry-run`, and never on a second run when every step is already `[ok]`. Referencing an undefined handler fails compilation; defined handlers that nothing notifies are validated and omitted from output.

Compilation rejects obvious hardcoded secrets in recipes, local straps, and `files[].src` files: private key headers, `ghp_`/`gho_`/`github_pat_`, `sk-`, `AKIA...`, `xox[bp]-`, and non-`${...}` values under keys ending in `password`, `passwd`, `secret`, `token`, `api_key`, `apikey`, `access_key`, or `private_key`.

To pass secrets at runtime, declare the variable in `strapped.env_required` and reference `${VAR:?missing}` where shell expansion runs:

- **`steps` and `handlers`**: shell code executes as written, so `${VAR:?missing}` expands from the target host's environment.
- **Custom strap parameters**: when a parameter's entire value is `${VAR}` or `${VAR:?...}` and `VAR` is listed in `strapped.env_required`, `strapped` emits `"${VAR}"` instead of quoting it literally.
- **`files` and `lines`**: always literal text, never expanded, so `$HOME`, `$PATH`, and config variables survive verbatim.

## Development

Source modules live in `src/` and assemble into the checked-in `strapped` executable via `build/assemble.sh`.

```sh
mise run build   # assemble ./strapped from src/
mise run check   # validate mise tasks, check build parity, lint, and run tests
```

See [DESIGN.md](DESIGN.md) for the architecture and tradeoffs. The retired v0.3 source is preserved at git tag `v0.3-archive`.

## License

[MIT](LICENSE)
