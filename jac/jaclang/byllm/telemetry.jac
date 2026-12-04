import from contextvars { ContextVar }
import logging;

glob _agent_callbacks: list[Callable[[dict[str, any]], None]] = [],
     _llm_call_hooks: list[Callable[[dict[str, any]], None]] = [],
     logger = logging.getLogger(__name__),
     _current_invocation_id: ContextVar[str | None] = ContextVar(
         'byllm_invocation_id', `default=None
     ),
     _current_tool_call_id: ContextVar[str] = ContextVar(
         'byllm_tool_call_id', `default=""
     );

def:pub register_agent_callback(callback: Callable[[dict[str, any]], None]) -> None;

def:pub register_llm_call_hook(hook: Callable[[dict[str, any]], None]) -> None;

def:pub unregister_llm_call_hook(hook: Callable[[dict[str, any]], None]) -> None;

def:pub current_tool_call_id -> str;

def _notify_llm_call(mt_run: MTRuntime) -> None;

def _aggregate_usage(usage_history: list[dict[str, any]]) -> dict[str, object];

def _emit_agent_telemetry(
    mt_run: MTRuntime,
    result: object,
    model_name: str,
    latency_ms: float,
    status: str,
    error: Exception | None
) -> None;
