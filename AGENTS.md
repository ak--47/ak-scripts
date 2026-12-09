# ak-scripts: agent guide

Personal shell CLIs. One command per file in `bin/`. **This repo is public**: every committed line is visible to anyone.

To add a new script, follow `.claude/skills/add-script/SKILL.md`.

## Secrets: scan before every commit and push

This repo is public, so a pushed secret is exposed at once. Before every `git commit` and every `git push`:

1. Run `gitleaks git --pre-commit --staged --redact --no-banner .` (staged changes) and `gitleaks git --redact --no-banner .` (full history). Both must report "no leaks found".
2. Read the staged diff (`git diff --cached`) for values gitleaks cannot detect: employer, customer, or personal names, project IDs, bucket names, internal hosts, IPs, and `/Users/<name>` paths.
3. If either check finds something, stop. Do not commit or push. Remove the value or move it to a gitignored `config/<name>.env`, then tell the user what you found.
4. Never add a `gitleaks:allow` comment or edit the gitleaks config without the user's approval.

Two hooks enforce step 1. The Claude Code hook `.claude/hooks/secret_scan.sh` (registered in `.claude/settings.json`) blocks Claude's `git commit` and `git push` commands when gitleaks finds a secret. The git hook `.githooks/pre-commit` blocks any commit; enable it once per clone with `git config core.hooksPath .githooks`. The hooks do not replace step 2.

## Layout

- `bin/<name>.sh`: one command each. The loader turns each file into a shell function `<name>`.
- `config/<name>.env.example`: committed placeholder config. `config/<name>.env` holds the real values and is gitignored.
- `templates/script.sh`: the starting point for every new script. `tools/new.sh` copies it.
- `tools/lint.sh`: checks every script against the contract below. `tools/doctor.sh`: checks the local machine.
- `ak-scripts.sh`: the loader, sourced from `~/.zshrc` or `~/.bashrc`. Must stay valid in both bash and zsh.
- `.githooks/pre-commit`: runs gitleaks and lint before each commit.

## Script contract

`tools/lint.sh` enforces the rules marked (lint). Apply the rest yourself.

1. **Name**: `bin/<name>.sh`, `<name>` is snake_case `[a-z0-9_]+`, verb or noun first (`port_kill`, `count_lines`). The file is executable. (lint)
2. **Shebang**: `#!/usr/bin/env bash`. Target bash 3.2 so scripts run on stock macOS: no `declare -A`, `mapfile`, `${var,,}`. With `set -u`, read an array only after you check its length. (lint accepts `#!/bin/bash` and zsh shebangs in older scripts)
3. **Header**: directly under the shebang, these keys, one line each. (lint)
   ```
   # desc: One line, shown by list_scripts.
   # usage: name [--flag] <arg>
   # deps: gsutil jq          (space separated commands, or "none")
   ```
   Optional: `# deps-optional: pv` and free-form `#` notes after the keys. `tools/doctor.sh` reads `deps` and `deps-optional`, so list every external command the script calls that macOS does not ship.
4. **Help**: `-h` and `--help` print usage to stdout and exit 0. Help is parsed before dependency checks and before any work, so it runs safely on any machine. (lint runs `--help` on every script)
5. **Exit codes**: 0 success, 1 runtime failure, 2 bad usage (print usage to stderr).
6. **Streams**: stdout carries results only, so output pipes cleanly. Progress, logs, and errors go to stderr.
7. **Flags**: long flags (`--dry-run`, `--parallel N`); positional args for the main targets. A destructive action supports `--dry-run` or asks for confirmation.
8. **Errors surface**: `set -euo pipefail`. Report a failure and exit non-zero. A fallback value that hides a failure is a bug.
9. **Self-contained**: a script sources nothing from the repo. Scripts get copied into other repos and must work alone.
10. **Temp files**: `mktemp` plus `trap ... EXIT` cleanup. Never write scratch files into the caller's working directory.
11. **Public-safe**: values specific to an employer, customer, or person come from flags, environment variables, or `config/<name>.env`. That covers credentials, project IDs, bucket names, internal hosts, IPs, and absolute paths like `/Users/<you>`. Use `$HOME`. A script that needs config ships `config/<name>.env.example` with placeholders and reads `"$(dirname "$0")/../config/<name>.env"`. (lint flags `/Users/`; gitleaks flags credentials)

Older scripts predate this contract. They meet the lint rules but may break rules 5 to 10 (exit codes, streams, `set -euo pipefail`, temp files). Bring an older script up to the full contract when you change it for another reason. New scripts start from the template and meet every rule.

## Checks

- `tools/lint.sh`: contract check for all of `bin/`. Run it after any script change; it must pass.
- `tools/lint.sh bin/<name>.sh`: one script.
- `tools/doctor.sh`: missing dependencies, config, shell setup, and git hook. Add an install line to its `brew_hint()` function when a script adds a new dependency.
