"""Spend tracking against a hard cap, estimated from the usage each API response reports."""

from __future__ import annotations

import threading
from dataclasses import dataclass, field

# USD per million tokens (input, output). Deliberately on the high side, so the cap holds even if
# a model is cheaper than listed. Override with the PRICES_USD environment variable in run.sh.
PRICES_PER_MILLION: dict[str, tuple[float, float]] = {
    "claude-opus-5-5": (15.0, 75.0),
    "claude-sonnet-5-5": (3.0, 15.0),
    "openai-flagship": (10.0, 40.0),
}


CACHE_WRITE_MULTIPLIER = 1.25
CACHE_READ_MULTIPLIER = 0.1


class SpendCapReached(Exception):  # noqa: N818
    """Raised when the next call would exceed the hard cap."""


@dataclass
class Spend:
    cap_usd: float
    total_usd: float = 0.0
    by_model: dict[str, float] = field(default_factory=dict)
    _lock: threading.Lock = field(default_factory=threading.Lock)

    def check(self) -> None:
        if self.total_usd >= self.cap_usd:
            raise SpendCapReached(f"spent ${self.total_usd:.2f} of ${self.cap_usd:.2f}")

    def record(
        self,
        model: str,
        input_tokens: int,
        output_tokens: int,
        cache_write_tokens: int = 0,
        cache_read_tokens: int = 0,
    ) -> float:
        input_price, output_price = PRICES_PER_MILLION.get(
            model, PRICES_PER_MILLION["openai-flagship"]
        )
        weighted_input = (
            input_tokens
            + cache_write_tokens * CACHE_WRITE_MULTIPLIER
            + cache_read_tokens * CACHE_READ_MULTIPLIER
        )
        cost = (weighted_input * input_price + output_tokens * output_price) / 1_000_000
        with self._lock:
            self.total_usd += cost
            self.by_model[model] = self.by_model.get(model, 0.0) + cost
        return cost
