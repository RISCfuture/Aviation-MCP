#!/usr/bin/env bash
# Runs the response-format evaluation. Loads ../../.env into this process only; the API keys are
# used by the harness solely as request headers to api.anthropic.com and api.openai.com.
#
#   scripts/format-evals/run.sh [harness.py options]
#
# Needs the databases from setup-eval-db.sh and a release build of the server
# (swift build -c release); AVIATION_BINARY overrides the binary's path.
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
set -a
# shellcheck disable=SC1091
. ./.env
set +a
: "${ANTHROPIC_API_KEY:?}" "${OPENAI_API_KEY:?}"

binary=${AVIATION_BINARY:-.build/release/aviation-mcp}
exec python3 -B scripts/format-evals/harness.py --binary "$binary" "$@"
