# Response-format evaluation

Compares the `RESULT_PRESENTER` variants by asking models aviation questions against a local
server that holds real ingested data in engineered states.

1. `swift build -c release --product aviation-mcp`
2. `setup-eval-db.sh [binary]` ingests NASR, CIFP, DOF, OurAirports, OpenAIP (US, GB, CH, AT, DE,
   FR, CA, MX, NZ), the UK AIP and obstacles, and four open flightmaps regions into
   `aviation_eval`, then `engineer-states.sh` back-dates a stale OpenAIP country (NZ), an expired
   open flightmaps region (`lovv`) and, in the copy `aviation_eval_expired`, the FAA sources.
3. `run.sh [--runs 2] [--cap-usd 60] [--presenters ...] [--models ...] [--only ID,...]` loads
   `.env`, starts one server per presenter and scenario, relays each model's tool calls to it, and
   writes `results/<timestamp>/rows.jsonl`. Set `AVIATION_BINARY` when the binary is not at
   `.build/release/aviation-mcp`.
4. `summarize.py results/<timestamp>` writes `summary.md`.

The API keys are read from the environment and appear only in request headers to
`api.anthropic.com` and `api.openai.com`; they are never logged or written. Spend is estimated
from reported token usage at deliberately high prices (`spend.py`) and stops at the cap.
