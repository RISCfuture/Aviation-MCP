"""Runs the format questions against each presenter, model and scenario, and grades the answers.

Usage: harness.py --binary PATH [--runs 2] [--cap-usd 60] [--only ID,...] [--presenters ...]
Reads ANTHROPIC_API_KEY and OPENAI_API_KEY from the environment (run.sh loads them) and never
writes or prints them.
"""

from __future__ import annotations

import argparse
import json
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from dataclasses import asdict, dataclass
from datetime import UTC, datetime
from itertools import product
from pathlib import Path

from grader import grade
from http_client import ApiError, scrub
from mcp_client import LocalServer
from providers import (
    AnthropicConversation,
    OpenAIConversation,
    latest_openai_flagship,
)
from questions import QUESTIONS, Question
from spend import Spend, SpendCapReached

PRESENTERS = ["indexed", "indexed-age", "inline", "keyed", "keyed-age", "keyed-markdown"]
CLAUDE_MODELS = ["claude-opus-5-5", "claude-sonnet-5-5"]
DATABASES = {"base": "aviation_eval", "expired": "aviation_eval_expired"}
FIRST_PORT = 18800
RESULTS_ROOT = Path(__file__).parent / "results"
OUT_OF_QUOTA: set[str] = set()


@dataclass
class Job:
    presenter: str
    model: str
    question: Question
    run: int


def conversation(model: str, openai_model: str, spend: Spend):
    if model == "openai-flagship":
        return OpenAIConversation(openai_model, spend)
    return AnthropicConversation(model, spend)


def values_pass(question: Question, answer: str) -> dict[str, bool]:
    lowered = answer.lower()
    return {
        **{f"has:{p}": any(a.lower() in lowered for a in p.split("|")) for p in question.expect},
        **{f"lacks:{p}": p.lower() not in lowered for p in question.forbid},
    }


def run_job(job: Job, server: LocalServer, openai_model: str, spend: Spend) -> dict:
    started = time.monotonic()
    row = {
        "presenter": job.presenter,
        "model": openai_model if job.model == "openai-flagship" else job.model,
        "question": job.question.id,
        "run": job.run,
    }
    if job.model in OUT_OF_QUOTA:
        return {**row, "error": "skipped: the account has no remaining credit"}
    try:
        transcript = conversation(job.model, openai_model, spend).run(job.question.text, server)
    except SpendCapReached:
        raise
    except (ApiError, RuntimeError) as error:
        if "insufficient_quota" in str(error) or "credit_balance" in str(error):
            OUT_OF_QUOTA.add(job.model)
        return {**row, "error": scrub(str(error))[:300]}
    checks = values_pass(job.question, transcript.answer)
    try:
        verdict = grade(job.question, transcript.answer, spend)
    except ApiError as error:
        verdict = {"error": scrub(str(error))[:300]}
    return {
        **row,
        **{k: v for k, v in asdict(transcript).items() if k != "answer"},
        "answer": transcript.answer,
        "value_checks": checks,
        "values_pass": all(checks.values()),
        "grade": verdict,
        "seconds": round(time.monotonic() - started, 1),
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", type=Path, required=True)
    parser.add_argument("--runs", type=int, default=2)
    parser.add_argument("--cap-usd", type=float, default=60.0)
    parser.add_argument("--only", default="")
    parser.add_argument("--presenters", default=",".join(PRESENTERS))
    parser.add_argument("--models", default=",".join([*CLAUDE_MODELS, "openai-flagship"]))
    parser.add_argument("--workers", type=int, default=4)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()

    spend = Spend(args.cap_usd)
    openai_model = latest_openai_flagship() if "openai-flagship" in args.models else ""
    only = set(filter(None, args.only.split(",")))
    questions = [q for q in QUESTIONS if not only or q.id in only]
    output = args.output or RESULTS_ROOT / datetime.now(UTC).strftime("%Y%m%dT%H%M%SZ")
    output.mkdir(parents=True, exist_ok=True)
    rows_path = output / "rows.jsonl"
    stopped = ""
    port = FIRST_PORT
    # Runs are the outer loop, so reaching the cap leaves balanced coverage.
    for run in range(1, args.runs + 1):
        for presenter, scenario in product(args.presenters.split(","), DATABASES):
            jobs = [
                Job(presenter, model, q, run)
                for q in questions
                if q.scenario == scenario
                for model in args.models.split(",")
            ]
            if not jobs:
                continue
            port += 1
            server = LocalServer(args.binary, _serving(DATABASES[scenario]), presenter, port)
            try:
                with ThreadPoolExecutor(args.workers) as pool, rows_path.open("a") as rows:
                    futures = [pool.submit(run_job, j, server, openai_model, spend) for j in jobs]
                    for future in futures:
                        try:
                            row = future.result()
                        except SpendCapReached as reached:
                            stopped = str(reached)
                            continue
                        rows.write(json.dumps(row) + "\n")
                        rows.flush()
                        print(
                            f"{row['presenter']} {row['model']} {row['question']}: "
                            f"{row.get('values_pass', row.get('error'))} "
                            f"${spend.total_usd:.2f}",
                            flush=True,
                        )
            finally:
                server.close()
    summary = {
        "openai_model": openai_model,
        "spend_usd": round(spend.total_usd, 2),
        "spend_by_model": {k: round(v, 2) for k, v in spend.by_model.items()},
        "cap_usd": args.cap_usd,
        "stopped_at_cap": stopped,
        "models_out_of_quota": sorted(OUT_OF_QUOTA),
    }
    (output / "summary.json").write_text(json.dumps(summary, indent=2))
    print(json.dumps(summary, indent=2))
    return 0


def _serving(database: str) -> str:
    return f"postgres://aviation_eval_serve@localhost/{database}?sslmode=disable"


if __name__ == "__main__":
    sys.exit(main())
