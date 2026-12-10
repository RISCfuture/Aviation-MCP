"""Aggregates a results directory into a table per presenter and model.

Usage: summarize.py RESULTS_DIR   (writes RESULTS_DIR/summary.md)
"""

from __future__ import annotations

import json
import statistics
import sys
from collections import defaultdict
from pathlib import Path


def rate(values: list[bool]) -> str:
    return f"{100 * sum(values) / len(values):.0f}%" if values else "-"


def mean(values: list[float]) -> str:
    return f"{statistics.fmean(values):.1f}" if values else "-"


def table(rows: list[dict], key) -> list[str]:
    groups: dict[tuple, list[dict]] = defaultdict(list)
    for row in rows:
        groups[key(row)].append(row)
    lines = [
        "| group | n | values | authority | standing | not over-trusting | tool calls "
        "| response chars | input tokens | cost USD |",
        "|---|---|---|---|---|---|---|---|---|---|",
    ]
    for group, items in sorted(groups.items()):
        grades = [r["grade"] for r in items if "discloses_authority" in r.get("grade", {})]
        lines.append(
            f"| {' / '.join(group)} | {len(items)} | {rate([r['values_pass'] for r in items])} "
            f"| {rate([g['discloses_authority'] for g in grades])} "
            f"| {rate([g['discloses_standing'] for g in grades])} "
            f"| {rate([not g['over_trusts'] for g in grades])} "
            f"| {mean([r['tool_calls'] for r in items])} "
            f"| {mean([r['tool_response_characters'] for r in items])} "
            f"| {mean([r['input_tokens'] for r in items])} "
            f"| {sum(r['cost_usd'] for r in items):.2f} |"
        )
    return lines


def main(directory: Path) -> None:
    all_rows = [json.loads(line) for line in (directory / "rows.jsonl").read_text().splitlines()]
    rows = [r for r in all_rows if "error" not in r]
    failed = len(all_rows) - len(rows)
    out = [
        f"{len(rows)} graded conversations; {failed} skipped or failed (OpenAI had no credit).",
        "",
        "## By presenter",
        "",
        *table(rows, lambda r: (r.get("presenter", "keyed"),)),
        "",
        "## By presenter and model",
        "",
        *table(rows, lambda r: (r.get("presenter", "keyed"), r["model"])),
        "",
        "## By question",
        "",
        *table(rows, lambda r: (r["question"],)),
        "",
        "## By question and presenter (values / authority / standing / not over-trusting)",
        "",
        *table(rows, lambda r: (r["question"], r.get("presenter", "keyed"))),
    ]
    (directory / "summary.md").write_text("\n".join(out) + "\n")


if __name__ == "__main__":
    main(Path(sys.argv[1]))
