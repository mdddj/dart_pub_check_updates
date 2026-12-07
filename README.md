**English** | [简体中文](README.zh-CN.md)

# dart_pub_check_updates (`pcu`)

A fast Dart / Flutter `pub.dev` dependency update checker and upgrader inspired by [npm-check-updates](https://github.com/raineorshine/npm-check-updates) (`ncu`), written in pure **Zig (0.17.1)** with zero external dependencies.

## Features

- **Lossless in-place `pubspec.yaml` rewriting**: Surgically replaces version constraint spans while preserving comments, inline comments, indentation, quote styles, and `sdk` / `path` / `git` / `hosted` entries.
- **Dart `pub_semver` engine**: Supports `^` (including `0.x.y` and `0.0.z`), exact pins, `>=x <y` ranges, and `any`, preserving existing constraint styles (or stripping ranges with `--removeRange`).
- **Flexible upgrade targets (`--target`)**: `latest` (default), `newest`, `greatest`, `minor`, `patch`, and `semver`.
- **Grouped & colorized diff output**: Groups upgrades into `Patch`, `Minor`, `Major`, and `Major version zero` by default, highlighting only the changed version suffix in green / cyan / red.
- **Supply-chain cooldown (`--cooldown`)**: Ignores versions published more recently than the specified duration (e.g., `7d`, `12h`, `30m`), falling back to the greatest eligible version on `--target latest`.
- **Dart SDK compatibility (`--sdk`)**: Filters candidate package versions against your project's `environment.sdk` constraint.
- **Interactive selector (`-i` / `--interactive`)**: TTY UI with arrow/Vim navigation, `Space` toggle, `a` toggle all, and `--interactiveSelect` (`auto`, `none`, `patch`, `minor`, `all`).
- **Doctor mode (`-d -u` / `--doctor -u`)**: Optimistically upgrades all dependencies and runs install + tests; if tests fail, isolates breaking upgrades one-by-one and saves only passing upgrades.
- **Monorepo & workspaces**: Supports `--deep` recursive discovery and `-w` / `--workspaces` for Dart 3.5+ `workspace:` packages.
- **Disk cache & custom registries**: Supports `--cache` (default `~/.pcu-cache.json`), `--registry`, and `PUB_HOSTED_URL`.
- **JSON & CI integration**: Supports `--jsonUpgraded`, `--jsonDeps`, `--jsonAll`, `--stdin`, and `-e 2` (exits with status `1` when upgrades are available).

## Build & Install

Requires **Zig 0.17.1**:

```sh
# Build ReleaseFast binary (output: ./zig-out/bin/pcu)
zig build -Doptimize=ReleaseFast

# Install to user local bin (make sure ~/.local/bin is in PATH)
install -m 755 ./zig-out/bin/pcu ~/.local/bin/pcu

# Run unit tests
zig build test
```

## Quick Usage

```sh
# Check pubspec.yaml in the current directory
pcu

# Upgrade dependencies in place
pcu -u

# Upgrade only patch and minor versions
pcu -t minor -u

# Interactive mode
pcu -i

# Enforce a 7-day cooldown and display skipped packages
pcu -c 7d --format group,cooldown

# Show dependency section, publish age, repository URL, and pubspec.lock version
pcu --format group,dep,time,repo,installedVersion

# Filter by Dart SDK compatibility and exclude discontinued packages
pcu --sdk --no-deprecated

# Run doctor mode to keep only upgrades that pass pub get + tests
pcu -du

# Read from stdin and emit JSON of upgraded packages
cat pubspec.yaml | pcu --stdin --jsonUpgraded

# Check all workspace packages
pcu -w
```

## Key CLI Options

| Option | Description |
| :--- | :--- |
| `-u, --upgrade` | Overwrite `pubspec.yaml` with upgraded versions |
| `-i, --interactive` | Interactive selector (implies `-u` unless JSON output is set) |
| `--interactiveSelect <mode>` | Pre-selection in `-i`: `auto`, `none`, `patch`, `minor`, `all` |
| `-t, --target <value>` | `latest` (default), `newest`, `greatest`, `minor`, `patch`, `semver` |
| `-f, --filter <pattern>` | Include packages matching glob, list, `!negation`, or `/regex/` |
| `-x, --reject <pattern>` | Exclude matching packages |
| `--dep <sections>` | Sections to check: `prod`, `dev`, `overrides` (default: `prod,dev`) |
| `-m, --minimal` | Skip upgrades already satisfied by the current constraint |
| `--pre [0\|1]` | Include prerelease versions |
| `--removeRange` | Strip range operators (e.g., `^1.2.3` → `1.2.3`) |
| `-c, --cooldown <period>` | Minimum release age (e.g., `7`, `7d`, `12h`, `30m`) |
| `--sdk` | Filter versions compatible with `environment.sdk` |
| `--no-deprecated` | Exclude discontinued packages |
| `-r, --registry <url>` | Custom pub registry URL (falls back to `PUB_HOSTED_URL` / `https://pub.dev`) |
| `--format <values>` | `group`, `no-group`, `dep`, `time`, `repo`, `homepage`, `installedVersion`, `lines`, `cooldown` |
| `-j, --jsonAll`, `--jsonDeps`, `--jsonUpgraded` | JSON output modes |
| `-e, --errorLevel <1\|2>` | `1`: exit `0` unless error; `2`: exit `1` if upgrades exist |
| `--deep`, `-w, --workspaces` | Recursive or workspace discovery |
| `--install <mode>` | Post-`-u` behavior: `prompt` (default), `always`, `never` |
| `-d, --doctor` | Test upgrades individually with `-u` |
| `--cache`, `--cacheFile`, `--cacheExpiration`, `--cacheClear` | Local response cache controls |

Run `pcu --help` for the complete option list.

## Configuration File (`.pcurc.json`)

Options are merged in the following precedence (highest to lowest):

1. CLI arguments
2. `.pcurc.json` in the current working directory
3. `.pcurc.json` in the project directory (next to `pubspec.yaml`)
4. `~/.pcurc.json`

Example `.pcurc.json`:

```json
{
  "target": "minor",
  "cooldown": "3d",
  "sdk": true,
  "deprecated": false,
  "format": ["group", "dep", "time"],
  "reject": ["internal_*"]
}
```
