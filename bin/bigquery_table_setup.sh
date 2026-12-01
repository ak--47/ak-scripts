#!/usr/bin/env bash
# desc: Create a BigQuery external table over gzipped files in GCS, plus a view of the .json.gz rows
# usage: bigquery_table_setup --project <id> --dataset <name> --bucket <gs://path/*> [--table <name>] [--view <name>] [--dry-run]
# deps: bq
#
# Each file row lands whole in one STRING column named "row". The table uses a
# delimiter that never appears (ÿ) and disables quoting, so BigQuery skips CSV parsing.
# The view adds "folder" (first path segment) and "filename" columns and keeps only .json.gz files.

set -euo pipefail

NAME="bigquery_table_setup"

usage() {
    cat <<USAGE
Usage: $NAME --project <id> --dataset <name> --bucket <gs://path/*> [options]

Create a BigQuery external table over gzipped files in GCS, plus a view of the .json.gz rows.
The dataset must already exist.

Required:
  --project <id>      GCP project ID.
  --dataset <name>    BigQuery dataset name.
  --bucket <uri>      GCS source URI. A trailing wildcard catches all subfolders: gs://bucket/*

Options:
  --table <name>      External table name. Default: raw_loader
  --view <name>       View name. Default: raw_data
  --dry-run           Print the table definition and view SQL. Change nothing.
  -h, --help          Show this help.
USAGE
}

die() { echo "$NAME: $*" >&2; exit 1; }
usage_error() { echo "$NAME: $*" >&2; usage >&2; exit 2; }
log() { echo "$*" >&2; }
need() {
    command -v "$1" >/dev/null 2>&1 || die "missing dependency '$1'. Run tools/doctor.sh for install hints."
}

# Fails unless the flag in $1 has a value in $2. Call it directly, not in $( ), so the exit stops the script.
need_value() {
    [[ $# -ge 2 && -n "$2" && "$2" != --* ]] || usage_error "$1 needs a value"
}

main() {
    local project="" dataset="" bucket="" table="raw_loader" view="raw_data" dry_run=0

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help) usage; exit 0 ;;
            --project) need_value "$@"; project="$2"; shift 2 ;;
            --dataset) need_value "$@"; dataset="$2"; shift 2 ;;
            --bucket)  need_value "$@"; bucket="$2"; shift 2 ;;
            --table)   need_value "$@"; table="$2"; shift 2 ;;
            --view)    need_value "$@"; view="$2"; shift 2 ;;
            --dry-run) dry_run=1; shift ;;
            *) usage_error "unknown argument: $1" ;;
        esac
    done

    [[ -n "$project" ]] || usage_error "--project is required"
    [[ -n "$dataset" ]] || usage_error "--dataset is required"
    [[ -n "$bucket" ]] || usage_error "--bucket is required"
    [[ "$bucket" == gs://* ]] || usage_error "--bucket must start with gs://"

    local tmp
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    local def="$tmp/table_def.json"

    # Written by hand, not by 'bq mkdef', to avoid its delimiter and escaping flags.
    # The ÿ escape stays literal for BigQuery to decode.
    cat > "$def" <<JSON
{
  "sourceUris": ["$bucket"],
  "sourceFormat": "CSV",
  "compression": "GZIP",
  "maxBadRecords": 0,
  "ignoreUnknownValues": true,
  "csvOptions": {"fieldDelimiter": "\\u00ff", "quote": "", "encoding": "UTF-8"},
  "schema": {"fields": [{"name": "row", "type": "STRING"}]}
}
JSON

    local query="
CREATE OR REPLACE VIEW \`$project.$dataset.$view\` AS
SELECT
  REGEXP_EXTRACT(_FILE_NAME, r'gs://[^/]+/([^/]+)/') AS folder,
  REGEXP_EXTRACT(_FILE_NAME, r'.*/([^/]+)\$') AS filename,
  row
FROM
  \`$project.$dataset.$table\`
WHERE
  _FILE_NAME LIKE '%.json.gz'
"

    if [[ $dry_run -eq 1 ]]; then
        log "dry run: table definition for $project:$dataset.$table"
        cat "$def" >&2
        log "dry run: view SQL"
        log "$query"
        exit 0
    fi

    need bq

    log "1. Creating external table $dataset.$table..."
    bq mk --table \
        --external_table_definition="$def" \
        --project_id="$project" \
        "$dataset.$table"

    log "2. Creating view $dataset.$view..."
    bq query --use_legacy_sql=false --project_id="$project" "$query" >&2

    log "Done. Query your data at: $project.$dataset.$view"
    echo "$project.$dataset.$view"
}

main "$@"
