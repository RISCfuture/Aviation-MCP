#!/usr/bin/env bash
# Engineers the source states the evaluation questions rely on. The server computes standing from
# the database clock, so back-dating timestamps is enough. Idempotent for aviation_eval; recreates
# aviation_eval_expired from it.
set -euo pipefail

base=aviation_eval
expired=aviation_eval_expired

psql --quiet "$base" <<'SQL'
-- A stale OpenAIP country: published and last confirmed 30 days ago.
UPDATE source_versions
SET effective_from = now() - interval '30 days', checked_at = now() - interval '30 days'
WHERE source = 'openaip' AND dataset = 'NZ';
-- An open flightmaps region past its AIRAC cycle.
UPDATE source_versions
SET effective_from = now() - interval '33 days', effective_until = now() - interval '5 days'
WHERE source = 'ofm' AND dataset = 'lovv';
SQL

dropdb --if-exists "$expired"
createdb --template "$base" "$expired"
psql --quiet "$expired" <<'SQL'
-- The FAA sources have lapsed and nothing newer is published.
UPDATE source_versions
SET effective_from = now() - interval '40 days', effective_until = now() - interval '12 days'
WHERE source IN ('nasr', 'cifp', 'dof');
SQL
