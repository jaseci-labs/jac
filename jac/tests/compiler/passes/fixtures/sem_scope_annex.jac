"""Declarations whose `sem`s live in the annex, beside a scoped `sem` in an impl body."""

import from jaclang.byllm.lib { MockLLM }

glob llm = MockLLM(outputs=[]);

obj Box {
    has label: str,
        weight: float;
}

def pack(b: Box) -> str by llm();

def ship(b: Box) -> str;
