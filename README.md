# ak-scripts

Small command-line tools for cloud storage, media, and local dev chores. Each tool is one bash file in `bin/`. A loader turns every file into a shell command, so `bin/port_kill.sh` becomes `port_kill`.

Works on macOS with zsh or bash.

## Setup on a new Mac

You need [Homebrew](https://brew.sh) and git. Run each block in order. Every step is safe to run again.

1. Clone the repo. Any folder works. These steps use `~/code/ak-scripts`.
   ```bash
   mkdir -p ~/code
   git clone https://github.com/ak--47/ak-scripts.git ~/code/ak-scripts
   ```

2. Load the commands in every new shell. This adds one line to `~/.zshrc` (zsh is the macOS default).
   ```bash
   grep -q 'ak-scripts/ak-scripts.sh' ~/.zshrc 2>/dev/null || \
     echo 'source "$HOME/code/ak-scripts/ak-scripts.sh"' >> ~/.zshrc
   source ~/.zshrc
   ```
   For bash, use `~/.bash_profile` in place of `~/.zshrc`. macOS Terminal opens bash as a login shell, which reads `~/.bash_profile`, not `~/.bashrc`.

3. Turn on the pre-commit hook. It runs a secret scan before each commit, because this repo is public.
   ```bash
   git -C ~/code/ak-scripts config core.hooksPath .githooks
   brew install gitleaks shellcheck
   ```

4. Check the machine.
   ```bash
   doctor_scripts
   ```
   Lines marked `MISS` are required by at least one command. The doctor ends with the install commands for them; copy and run those. Lines marked `warn` are optional tools or missing config. Run `doctor_scripts` again until it reports no missing items.

5. Sign in to the cloud tools you use. The scripts call these CLIs with your own credentials.
   ```bash
   gcloud auth login
   gcloud auth application-default login   # ls_models uses this
   aws configure                           # only for s3:// paths
   ```

6. Add config for the scripts that need it. The doctor lists them under "Config". Copy each example and fill in real values. Git ignores the real files.
   ```bash
   cd ~/code/ak-scripts
   cp config/toggle_cc.env.example config/toggle_cc.env
   cp config/toggle_litellm.env.example config/toggle_litellm.env
   chmod 600 config/*.env
   ```

7. Confirm it works.
   ```bash
   list_scripts
   port_kill --help
   ```

To move the repo later, change the `source` line in your shell config. The loader finds its own folder, so nothing else changes.

## Use

| Command | What it does |
| --- | --- |
| `list_scripts` | List every command with a one-line description. |
| `<name> --help` | Show usage for one command. |
| `reload_scripts` | Pick up added, changed, or removed scripts in the current shell. |
| `doctor_scripts [name]` | Check dependencies, config, and setup for all commands or one. |
| `new_script <name> "<desc>"` | Create `bin/<name>.sh` from the template. |

## Commands

<!-- commands:start -->
| Command | What it does |
| --- | --- |
| `ak_tag` | Generate glitchy robot "A K" producer tags as WAV files; an optional prompt steers the sound via Gemini |
| `ask_c` | Ask Claude a question from the terminal |
| `ask_g` | Ask Gemini a question from the terminal |
| `ask_o` | Ask GPT (OpenAI) a question from the terminal |
| `bigquery_table_setup` | Create a BigQuery external table over gzipped files in GCS, plus a view of the .json.gz rows |
| `copy_bucket` | Copy or mirror objects between cloud storage locations (GCS/S3) |
| `count_files` | Count files matching a pattern in cloud storage |
| `count_lines` | Count lines in cloud storage files matching a wildcard |
| `count_lines_simple` | Count lines in GCS files matching a wildcard (simplified, no file locking) |
| `find_matching_string` | Find the first exact string match in cloud storage files |
| `find_string` | Find the first string match in GCS files (stops at first match) |
| `find_string_alt` | Find the first string match in cloud storage files (GCS/S3, gzip aware) |
| `get_basenames` | Extract and count unique basenames from bucket files |
| `head_lines` | Stream the first N lines of a cloud storage file (gs:// or s3://) into a new file |
| `list_bucket_folders` | Print a human-readable tree of folders in a GCS bucket or prefix |
| `ls_models` | List Claude models available on Vertex AI Model Garden, with context window info |
| `mirror_site` | Mirror a website with httrack using polite, anti-bot-detection crawling |
| `monitor_bucket` | Monitor a GCS bucket path for file changes in real time |
| `move_amp` | Copy amplitude files (*_YYYY-MM-DD_*.json.gz) in a date range between cloud storage paths |
| `parallel_gunzip` | Decompress many .gz files in cloud storage in parallel, writing results to another GCS location |
| `port_kill` | Kill the process listening on a TCP port |
| `rename_files` | Bulk rename files in GCS in parallel (add/remove extension, replace, prefix, suffix) |
| `size_buckets` | Show the size of every GCS bucket plus a grand total |
| `size_single_bucket` | Show the size of each item in a GCS bucket or path, plus a total |
| `small_images` | Compress PNG and JPEG images without reducing dimensions |
| `stem_split` | Split audio files into stems (vocals, drums, bass, other) locally |
| `svg_to_png` | Convert SVG files to PNG with specified dimensions |
| `sync_buckets` | Sync GCS buckets with filtering and reporting |
| `toggle_cc` | Flip Claude Code auth between Vertex AI and enterprise OAuth login |
| `toggle_litellm` | Reach the private LiteLLM gateway through an IAP SSH tunnel |
| `tube_dl` | Download YouTube URLs as MP3 (or MP4) in parallel into ~/tmp |
| `validate_json` | Validate JSON files in cloud storage with parallel processing |
<!-- commands:end -->

## Add a script

Run `new_script <name> "<one-line description>"`, then edit `bin/<name>.sh`. Every script follows the contract in [AGENTS.md](AGENTS.md): a header with `desc`, `usage`, and `deps`; `--help`; standard exit codes; results on stdout, logs on stderr. Check your work with `tools/lint.sh bin/<name>.sh`.

Coding agents use the `add-script` skill in `.claude/skills/`, which runs the same steps.

## Public repo rules

This repo is public. Keep secrets, customer names, internal hostnames, and project IDs out of it. Scripts read those values from flags, environment variables, or `config/<name>.env`. The pre-commit hook runs gitleaks on every commit.
