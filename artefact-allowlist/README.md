# artefact-allowlist

Fail a build when a plugin's release artefact holds anything its repository
has not explicitly allowed. Each repository keeps a `.release-allowlist` of the
top-level paths that belong in the download, and this action checks the real
artefact against it on every pull request.

An allowlist fails safe: a new dev file is caught the first time it lands in
the artefact, instead of shipping until someone adds it to an exclusion list.

## Usage

Check a built zip:

```yaml
- uses: actions/checkout@v6
- run: ./build-release.sh # writes dist/my-plugin.zip
- uses: two-inc/actions-public/artefact-allowlist@main
  with:
    artefact: dist/my-plugin.zip
```

Check what Composer installs, which is `git archive` of the tag and honours
`export-ignore` in `.gitattributes`:

```yaml
- uses: actions/checkout@v6
- uses: two-inc/actions-public/artefact-allowlist@main
  with:
    git-archive: true
```

## Inputs

| Input          | Default              | Purpose                                                                 |
| -------------- | -------------------- | ----------------------------------------------------------------------- |
| `artefact`     |                      | Path to the built artefact, a `.zip` or a directory                     |
| `git-archive`  | `false`              | `true` checks `git archive HEAD` instead; needs a prior checkout        |
| `allowlist`    | `.release-allowlist` | Path to the allowlist file                                              |
| `strip-prefix` | `auto`               | `auto`, `none`, or the name of the wrapping directory to strip          |

Set exactly one of `artefact` and `git-archive`.

## The allowlist

```text
# .release-allowlist: top-level paths shipped to merchants
src/
views/
composer.json
LICENSE
README.md
```

- One entry per line: a top-level path relative to the artefact root, after
  any wrapping directory is stripped. Directories end with `/`.
- Exact names only. Globs and nested paths are rejected.
- `#` starts a comment, either on its own line or after whitespace. Blank lines
  are ignored.

## Behaviour

- The check fails, with an error annotation for each one, when the artefact
  holds a top-level entry the allowlist does not name. Dotfiles count.
- It warns, without failing, when a listed entry is missing from the artefact.
- `.release-allowlist` must not ship. If it is in the artefact, it is an
  unlisted entry and fails like any other.
- With `strip-prefix: auto`, a single wrapping directory (for example
  `my-plugin/`) is stripped when every entry sits under it. An artefact whose
  only real top-level entry is one directory would be stripped too: set
  `strip-prefix: none` for that case.
- A path with a `..` component or a leading `/` would extract outside the
  install directory, so it fails as bad input. So does a corrupt zip.
- A symlink is an entry like any other: it must be listed to pass.
- Exit codes from `check-allowlist.sh`: 0 matches, 1 unlisted entries, 2 bad
  input such as a missing allowlist.

## Tests

```bash
bash artefact-allowlist/tests/test.sh
```

The tests build zips, directories and throwaway git repositories, and need
`zip`, `unzip` and `git`. CI runs them, plus `shellcheck`, on every change to
this directory.
