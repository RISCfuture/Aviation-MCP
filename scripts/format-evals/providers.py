"""Tool-calling conversations with the Anthropic Messages and OpenAI Responses APIs."""

from __future__ import annotations

import json
import os
import re
from dataclasses import dataclass, field
from typing import Any, Protocol

from http_client import get_json, post_json
from spend import Spend

ANTHROPIC_URL = "https://api.anthropic.com/v1/messages"
OPENAI_URL = "https://api.openai.com/v1/responses"
OPENAI_MODELS_URL = "https://api.openai.com/v1/models"
MAX_TURNS = 10
MAX_OUTPUT_TOKENS = 4096
# A tool response longer than this is cut, so one oversized page cannot dominate the spend.
MAX_TOOL_RESPONSE_CHARACTERS = 40_000
CHARACTERS_PER_TOKEN = 4

SYSTEM_PROMPT = (
    "You answer aviation questions using the tools of an aviation data server. The server "
    "combines several data sources worldwide. Use the tools to look facts up instead of "
    "answering from memory, keep result pages small with the limit argument, and answer "
    "concisely."
)


class ToolRunner(Protocol):
    def tools(self) -> list[dict[str, Any]]: ...

    def call(self, name: str, arguments: dict[str, Any]) -> str: ...


@dataclass
class Transcript:
    """What a conversation produced and cost."""

    answer: str = ""
    tool_calls: int = 0
    tool_response_characters: int = 0
    tool_response_tokens_estimate: int = 0
    input_tokens: int = 0
    output_tokens: int = 0
    cost_usd: float = 0.0
    calls: list[dict[str, Any]] = field(default_factory=list)
    finished: bool = False


def _tool_result(runner: ToolRunner, name: str, arguments: dict[str, Any], t: Transcript) -> str:
    try:
        text = runner.call(name, arguments)
    except Exception as error:  # reported to the model like any tool failure
        text = f"Tool call failed: {error}"
    t.tool_calls += 1
    t.tool_response_characters += len(text)
    t.tool_response_tokens_estimate += len(text) // CHARACTERS_PER_TOKEN
    t.calls.append({"tool": name, "arguments": arguments, "response_characters": len(text)})
    return text[:MAX_TOOL_RESPONSE_CHARACTERS]


@dataclass
class AnthropicConversation:
    model: str
    spend: Spend

    def run(self, question: str, runner: ToolRunner) -> Transcript:
        headers = {
            "x-api-key": os.environ["ANTHROPIC_API_KEY"],
            "anthropic-version": "2023-06-01",
        }
        tools = [
            {"name": t["name"], "description": t["description"], "input_schema": t["inputSchema"]}
            for t in runner.tools()
        ]
        tools[-1]["cache_control"] = {"type": "ephemeral"}
        messages: list[dict[str, Any]] = [{"role": "user", "content": question}]
        transcript = Transcript()
        for _ in range(MAX_TURNS):
            self.spend.check()
            reply = post_json(
                ANTHROPIC_URL,
                headers,
                {
                    "model": self.model,
                    "max_tokens": MAX_OUTPUT_TOKENS,
                    "system": SYSTEM_PROMPT,
                    "tools": tools,
                    "messages": messages,
                },
            )
            usage = reply.get("usage", {})
            written = usage.get("cache_creation_input_tokens", 0)
            read = usage.get("cache_read_input_tokens", 0)
            transcript.input_tokens += usage.get("input_tokens", 0) + written + read
            transcript.output_tokens += usage.get("output_tokens", 0)
            transcript.cost_usd += self.spend.record(
                self.model,
                usage.get("input_tokens", 0),
                usage.get("output_tokens", 0),
                cache_write_tokens=written,
                cache_read_tokens=read,
            )
            content = reply["content"]
            messages.append({"role": "assistant", "content": content})
            uses = [block for block in content if block["type"] == "tool_use"]
            if not uses:
                transcript.answer = "".join(b["text"] for b in content if b["type"] == "text")
                transcript.finished = True
                return transcript
            messages.append(
                {
                    "role": "user",
                    "content": [
                        {
                            "type": "tool_result",
                            "tool_use_id": use["id"],
                            "content": _tool_result(runner, use["name"], use["input"], transcript),
                        }
                        for use in uses
                    ],
                }
            )
        return transcript


@dataclass
class OpenAIConversation:
    model: str
    spend: Spend

    def run(self, question: str, runner: ToolRunner) -> Transcript:
        headers = {"Authorization": f"Bearer {os.environ['OPENAI_API_KEY']}"}
        tools = [
            {
                "type": "function",
                "name": t["name"],
                "description": t["description"],
                "parameters": t["inputSchema"],
            }
            for t in runner.tools()
        ]
        transcript = Transcript()
        previous: str | None = None
        next_input: Any = question
        for _ in range(MAX_TURNS):
            self.spend.check()
            body: dict[str, Any] = {
                "model": self.model,
                "instructions": SYSTEM_PROMPT,
                "tools": tools,
                "input": next_input,
                "max_output_tokens": MAX_OUTPUT_TOKENS * 4,
            }
            if previous:
                body["previous_response_id"] = previous
            reply = post_json(OPENAI_URL, headers, body)
            usage = reply.get("usage", {})
            transcript.input_tokens += usage.get("input_tokens", 0)
            transcript.output_tokens += usage.get("output_tokens", 0)
            transcript.cost_usd += self.spend.record(
                "openai-flagship", usage.get("input_tokens", 0), usage.get("output_tokens", 0)
            )
            previous = reply["id"]
            calls = [item for item in reply["output"] if item["type"] == "function_call"]
            if not calls:
                transcript.answer = "".join(
                    part.get("text", "")
                    for item in reply["output"]
                    if item["type"] == "message"
                    for part in item["content"]
                    if part["type"] == "output_text"
                )
                transcript.finished = True
                return transcript
            next_input = [
                {
                    "type": "function_call_output",
                    "call_id": call["call_id"],
                    "output": _tool_result(
                        runner, call["name"], _arguments(call["arguments"]), transcript
                    ),
                }
                for call in calls
            ]
        return transcript


def _arguments(text: str) -> dict[str, Any]:
    try:
        value = json.loads(text or "{}")
    except json.JSONDecodeError:
        return {}
    return value if isinstance(value, dict) else {}


FLAGSHIP = re.compile(r"^gpt-(\d+(?:\.\d+)*)$")


def latest_openai_flagship() -> str:
    """The highest-numbered plain `gpt-N` model the models list offers."""
    headers = {"Authorization": f"Bearer {os.environ['OPENAI_API_KEY']}"}
    ids = [m["id"] for m in get_json(OPENAI_MODELS_URL, headers)["data"]]
    versions = [
        (tuple(int(p) for p in FLAGSHIP.match(i).group(1).split(".")), i)
        for i in ids
        if FLAGSHIP.match(i)
    ]
    if not versions:
        raise RuntimeError("the models list has no plain gpt-N model")
    return max(versions)[1]
