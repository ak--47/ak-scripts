---
name: add-script
description: Add a new command to ak-scripts in the standard way (scaffold, contract, deps, config, lint). Use when the user asks for a new script, CLI, command, or shell helper in this repo, or to turn a one-off shell snippet into a reusable command.
---

# Add a script to ak-scripts

The contract lives in `AGENTS.md` under "Script contract". Read it before step 3. This repo is public.

## Steps

1. **Pin down the command.** Know these before you write code: what it acts on (positional args), which flags it needs, what it prints to stdout, and whether it changes or deletes anything. Ask the user only about what the request leaves open. Done when you can write the one-line `# usage:`.

2. **Scaffold.** Pick a snake_case name that is not already in `bin/` (`ls bin/`). Run:
   ```
   tools/new.sh <name> "<one-line description>"
   ```
   Done when `bin/<name>.sh` exists. Never hand-create the file; the template carries the contract boilerplate.

3. **Implement.** Edit `bin/<name>.sh`. Keep the template's shape: `usage`, `die`, `usage_error`, `log`, `need`, `need_value`, `main "$@"`. Replace the template's example `--parallel` and `--dry-run` flags with the real ones. Update `# usage:`, `usage()`, and arg parsing together so they match. Done when every rule in the contract holds; check each rule by number.

4. **Declare dependencies.** List every external command the script calls that stock macOS lacks in `# deps:` (or `none`), and call `need <cmd>` for each after help parsing. For any command not already in `brew_hint()` in `tools/doctor.sh`, add its install line there. Done when `tools/doctor.sh <name>` shows each dependency.

5. **Config, only if the script needs secrets or values specific to one environment.** Create `config/<name>.env.example` with placeholder values and a comment per value. Read the real file at `"$(dirname "$0")/../config/<name>.env"` and fail with a copy instruction when it is missing. Done when `git status` lists the `.example` file and never the real `.env`.

6. **Verify.** All must pass:
   - `tools/lint.sh bin/<name>.sh`
   - `bin/<name>.sh --help`, then `bin/<name>.sh` with no args (expect usage on stderr and exit 2), then one real run on safe input. For a destructive script, the safe run is `--dry-run`.
   - `gitleaks dir bin/<name>.sh config/ --redact --no-banner` and a read of the diff for employer, customer, or personal values.

7. **Register.** Add a row to the command table in `README.md`. Tell the user to run `reload_scripts` in open shells.

Report the file path, the usage line, the verification output, and any new dependency or config file the user must set up.
