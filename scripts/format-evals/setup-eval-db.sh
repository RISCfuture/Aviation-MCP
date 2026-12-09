#!/usr/bin/env bash
# Builds the local evaluation databases from the server's real ingestion, then engineers the
# source states the questions rely on.
#
#   aviation_eval          every source current, except a stale OpenAIP New Zealand and an
#                          expired open flightmaps Austria region
#   aviation_eval_expired  a copy in which the FAA sources (NASR, CIFP, DOF) have also lapsed
#
# Needs a local PostgreSQL with PostGIS on the default socket. Run from the repository root:
#   scripts/format-evals/setup-eval-db.sh [path/to/aviation-mcp]
# The server refuses to start with a role that can modify data, so the script also creates the
# cluster role aviation_eval_serve, which can only read the evaluation databases.
# Downloads each source over the network; a full run takes a while and several GB of disk.
set -euo pipefail

binary=${1:-.build/release/aviation-mcp}
base=aviation_eval
expired=aviation_eval_expired
countries=US,GB,CH,AT,DE,FR,CA,MX,NZ
regions=(lsas lovv ed lf)
work_dir=$(mktemp -d)
trap 'rm -rf "$work_dir"' EXIT

dropdb --if-exists "$expired"
dropdb --if-exists "$base"
createdb "$base"
psql --quiet "$base" -c 'CREATE EXTENSION IF NOT EXISTS postgis'

export APP_ROLE=ingest
export INGEST_DATABASE_URL="postgres://$USER@localhost/$base?sslmode=disable"
"$binary" migrate --yes

# Checks a source and ingests every release already in effect.
ingest() {
  local plan_file="$work_dir/${1//\//_}.json" plan
  swift_check "$1" "$plan_file"
  jq -c '.[] | select(.effectiveFrom <= (now | todate)) | [.]' "$plan_file" | while IFS= read -r plan; do
    "$binary" ingest-sources "$(jq -r '@base64' <<< "$plan")"
  done
}

swift_check() {
  [[ -x "$work_dir/check-source" ]] || swiftc \
    Sources/AviationMCP/Data/SourceDiscovery.swift Sources/AviationMCP/Data/SourceChecks.swift \
    scripts/CheckSource.swift -o "$work_dir/check-source"
  "$work_dir/check-source" "$@"
}

# NASR and CIFP of one cycle publish together.
swift_check nasr "$work_dir/nasr.json"
swift_check cifp "$work_dir/cifp.json"
jq -c --slurpfile cifp "$work_dir/cifp.json" '
  $cifp[0] as $cycles | .[] | select(.effectiveFrom <= (now | todate)) | . as $nasr
  | [$nasr] + [$cycles[] | select(.cycle == $nasr.cycle)]
' "$work_dir/nasr.json" | while IFS= read -r plan; do
  "$binary" ingest-sources "$(jq -r '@base64' <<< "$plan")"
done
ingest dof
ingest ourairports
ingest uk_aip
ingest uk_obstacles
for region in "${regions[@]}"; do ingest "ofm/$region"; done
"$binary" ingest-openaip --countries "$countries"

# Engineered states.
scripts/format-evals/engineer-states.sh

psql --quiet postgres <<'SQL'
DO $$ BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'aviation_eval_serve') THEN
    CREATE ROLE aviation_eval_serve LOGIN;
  END IF;
END $$;
SQL
for database in "$base" "$expired"; do
  psql --quiet "$database" <<SQL
GRANT CONNECT ON DATABASE $database TO aviation_eval_serve;
GRANT USAGE ON SCHEMA public TO aviation_eval_serve;
GRANT SELECT ON source_versions, aviation_records, manifests, manifest_versions, active_manifest,
  ingestion_runs, terrain_catalog, terrain_tiles TO aviation_eval_serve;
GRANT SELECT, INSERT, UPDATE, DELETE ON weather_cache, provider_budgets, provider_cooldowns,
  admission_buckets TO aviation_eval_serve;
SQL
done
psql "$base" -c "SELECT source, dataset, cycle, effective_from, effective_until FROM source_versions ORDER BY source, dataset"
