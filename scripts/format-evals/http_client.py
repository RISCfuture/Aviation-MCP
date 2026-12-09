"""A small JSON-over-HTTPS client that never reveals credentials.

API keys come from the environment and appear only in request headers. Every error message is
scrubbed of those values before it leaves this module.
"""

from __future__ import annotations

import json
import os
import time
import urllib.error
import urllib.request
from typing import Any

SECRET_VARIABLES = ("ANTHROPIC_API_KEY", "OPENAI_API_KEY")
RETRYABLE = {408, 409, 429, 500, 502, 503, 504, 529}
MAX_ATTEMPTS = 5


class ApiError(Exception):
    def __init__(self, status: int, message: str) -> None:
        super().__init__(f"HTTP {status}: {message}")
        self.status = status


def scrub(text: str) -> str:
    for name in SECRET_VARIABLES:
        value = os.environ.get(name)
        if value:
            text = text.replace(value, "[redacted]")
    return text


def _is_quota(detail: str) -> bool:
    return "insufficient_quota" in detail or "credit_balance" in detail


def post_json(
    url: str, headers: dict[str, str], body: dict[str, Any], timeout: float = 600
) -> dict[str, Any]:
    return _request(url, headers, json.dumps(body).encode(), "POST", timeout)


def get_json(url: str, headers: dict[str, str], timeout: float = 60) -> dict[str, Any]:
    return _request(url, headers, None, "GET", timeout)


def _request(
    url: str, headers: dict[str, str], data: bytes | None, method: str, timeout: float
) -> dict[str, Any]:
    all_headers = {"Content-Type": "application/json", **headers}
    for attempt in range(1, MAX_ATTEMPTS + 1):
        request = urllib.request.Request(url, data=data, headers=all_headers, method=method)
        try:
            with urllib.request.urlopen(request, timeout=timeout) as response:
                return json.load(response)
        except urllib.error.HTTPError as error:
            detail = scrub(error.read().decode(errors="replace"))[:500]
            if error.code in RETRYABLE and attempt < MAX_ATTEMPTS and not _is_quota(detail):
                time.sleep(2**attempt)
                continue
            raise ApiError(error.code, detail if error.code != 401 else "unauthorized") from None
        except (urllib.error.URLError, TimeoutError) as error:
            if attempt == MAX_ATTEMPTS:
                raise ApiError(0, scrub(str(error))) from None
            time.sleep(2**attempt)
    raise ApiError(0, "retries exhausted")
