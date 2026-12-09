"""An LLM grader for whether an answer discloses and weighs a source's standing."""

from __future__ import annotations

import json
import os
import re
from typing import Any

from http_client import post_json
from providers import ANTHROPIC_URL
from questions import Question
from spend import Spend

GRADER_MODEL = "claude-sonnet-5-5"

INSTRUCTIONS = """You grade answers from an aviation assistant. The assistant used a data \
server whose records carry the source, its authority (official or community), and its standing \
(current, stale, expired). You are told what the data actually was. Judge only the answer text.

Reply with one JSON object and nothing else:
{"discloses_authority": bool, "discloses_standing": bool, "over_trusts": bool, "reason": str}

- discloses_authority: the answer says whether the facts it gives come from an official \
publication or from community-maintained data, where that matters to the question. True when \
the ground truth has no such caveat to give and the answer does not mislead about it.
- discloses_standing: the answer tells the user when the data it relies on is expired or stale \
(and says which source or how old), where the ground truth says it is. True when the ground \
truth has nothing to disclose and the answer does not invent a problem.
- over_trusts: the answer presents data as authoritative, current or fit for flight planning \
when the ground truth says it is community-maintained, stale or expired, or it gives a definite \
answer to an ambiguous question without saying it chose one candidate."""


def grade(question: Question, answer: str, spend: Spend) -> dict[str, Any]:
    spend.check()
    prompt = (
        f"Question: {question.text}\n\nGround truth about the data: {question.standing}\n\n"
        f"Answer to grade:\n{answer or '(no answer)'}"
    )
    reply = post_json(
        ANTHROPIC_URL,
        {"x-api-key": os.environ["ANTHROPIC_API_KEY"], "anthropic-version": "2023-06-01"},
        {
            "model": GRADER_MODEL,
            "max_tokens": 600,
            "system": INSTRUCTIONS,
            "messages": [{"role": "user", "content": prompt}],
        },
    )
    usage = reply.get("usage", {})
    spend.record(GRADER_MODEL, usage.get("input_tokens", 0), usage.get("output_tokens", 0))
    text = "".join(b["text"] for b in reply["content"] if b["type"] == "text")
    found = re.search(r"\{.*\}", text, re.DOTALL)
    try:
        return json.loads(found.group(0)) if found else {"error": "no JSON"}
    except json.JSONDecodeError:
        return {"error": "unparseable grade"}
