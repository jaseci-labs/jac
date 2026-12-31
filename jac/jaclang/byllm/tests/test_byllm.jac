import contextlib;
import copy;
import time;
import os;
import sys;
import warnings;
import unittest.mock;

import yaml;
import from fixtures { python_lib_mode }

import jaclang.byllm.llm as _byllm_llm_mod;
import from jaclang.byllm.lib { Image, Model, ModelPool, Video }
import types;
import from jaclang.byllm.mtir { MTRuntime }
import from jaclang.byllm.exceptions {
    OutputConversionError,
    ConfigurationError,
    FinishToolError,
    McpError
}
import from jaclang.byllm.mcp { McpClient, McpTool }
import from jaclang.byllm.schema { type_display_name }
import from jaclang.byllm.types {
    IterationAction,
    IterationContext,
    Message,
    MessageRole,
    Tool
}
import from jaclang { JacRuntimeInterface as Jac }
import from jaclang.byllm.lib { MockLLM }
import from support {
    FIXTURE_DIR,
    capture_logs,
    capture_loguru,
    finish,
    fixture_path,
    load_fixture,
    mk_run,
    prompt_text,
    say,
    scripted,
    text_chunk,
    tool_names,
    call as tool_call
}


def _as_any(v: any) -> any {
    return v;
}


test "the deprecated method= parameter still runs and warns once" {
    llm = MockLLM(outputs=[say("test output")]);

    def simple_tool -> str {
        return "tool ran";
    }

    with warnings.catch_warnings(record=True) as w {
        warnings.simplefilter("always");
        def simple_task(query: str) -> str by llm(method="ReAct", tools=[simple_tool]);
        result = simple_task("hello");
    }
    assert result == "test output" , f"the call must still work, got {result!r}";
    deprecations = [
        x
        for x in w
        if issubclass(x.category, DeprecationWarning)
    ];
    assert len(deprecations) == 1 , (
        f"expected exactly one DeprecationWarning for method=, got {len(deprecations)}"
    );
    assert "'method' parameter is deprecated" in str(deprecations[0].message) , (
        f"got: {deprecations[0].message}"
    );
    assert "simple_tool" in tool_names(llm.seen[0]) , (
        "tools= must still be sent alongside the deprecated method="
    );
}


test "python lib mode" {
    person = python_lib_mode.test_get_person_info();
    assert "Alan Turing" in person.name;
    assert "1912" in str(person.birth_year);
    assert "A pioneering mathematician and computer scientist" in person.description;
    assert "breaking the Enigma code" in person.description;
}

enum _Tell { YES, NO }


test "enum without value reaches the model by its member names" {
    llm = MockLLM(outputs=[_Tell.NO]);
    def yes_or_no(question: str) -> _Tell by llm();

    assert yes_or_no("Are you a Human?") == _Tell.NO;
    schema = str(llm.sent("response_format")[0]);
    assert "YES" in schema and "NO" in schema , (
        f"both member names must reach the model, got {schema}"
    );
}


test "api key resolves from constructor, then instance config, then global config" {
    for (why, global_key, kwargs, expected) in [
        ("constructor", None, {"api_key": "sk-constructor-key"}, "sk-constructor-key"),
        (
            "instance config",
            None,
            {"config": {"api_key": "sk-config-key"}},
            "sk-config-key"
        ),
        ("global config", "sk-global-key", {}, "sk-global-key"),
        (
            "constructor over instance config",
            None,
            {"api_key": "sk-constructor-key", "config": {"api_key": "sk-config-key"}},
            "sk-constructor-key"
        ),
        (
            "instance config over global",
            "sk-global-key",
            {"config": {"api_key": "sk-config-key"}},
            "sk-config-key"
        ),
        ("empty when none provided", "", {}, "")
    ] {
        overrides = {"api_key": global_key} if global_key is not None else {};
        with unittest.mock.patch.dict(
            _byllm_llm_mod._model_config, overrides, clear=True
        ) {
            model = Model(model_name="gpt-4o-mini", **kwargs);
        }
        assert model.api_key == expected , f"{why}: got {model.api_key!r}";
    }
}

test "api key not overwritten on dispatch" {
    model = Model(model_name="gpt-4o-mini", api_key="sk-test-key");
    _no_mt: any = None;
    with contextlib.suppress(Exception) {
        model(temperature=0.5).invoke(_no_mt);
    }
    assert model.api_key == "sk-test-key";
}

test "configured model handles keep independent call parameters" {
    base = Model(model_name="mockllm", config={"outputs": ["low", "high"]});
    low = base(temperature=0.1, max_tokens=100);
    high = base(temperature=0.9, max_tokens=900);

    assert low is not base and high is not base and low is not high , (
        "configuration must return independent handles"
    );
    assert base.call_params == {} , "configuring a handle must not mutate its source";

    def ask_low(q: str) -> str by low();
    def ask_high(q: str) -> str by high();
    assert ask_low("first") == "low";
    assert ask_high("second") == "high";

    delegate = base._mock_delegate;
    assert delegate is not None;
    assert delegate.sent("temperature") == [0.1, 0.9] , (
        f"each handle must retain its temperature, got {delegate.sent('temperature')}"
    );
    assert delegate.sent("max_tokens") == [100, 900] , (
        f"each handle must retain its token limit, got {delegate.sent('max_tokens')}"
    );

    concurrent_base = Model(model_name="mockllm", config={"outputs": ["one", "two"]});
    concurrent_low = concurrent_base(temperature=0.2, max_tokens=200);
    concurrent_high = concurrent_base(temperature=0.8, max_tokens=800);
    async def ask_concurrent_low -> str by concurrent_low();
    async def ask_concurrent_high -> str by concurrent_high();
    async def run_concurrently -> tuple[str, str] {
        return await asyncio.gather(ask_concurrent_low(), ask_concurrent_high());
    }
    assert `set(asyncio.run(run_concurrently())) == {"one", "two"};
    concurrent_delegate = concurrent_base._mock_delegate;
    assert concurrent_delegate is not None;
    observed = {
        (params.get("temperature"), params.get("max_tokens"))
        for params in concurrent_delegate.seen
    };
    assert observed == {(0.2, 200), (0.8, 800)} , (
        f"overlapping calls must keep their own parameters, got {observed}"
    );
}

test "format_prompt never prints the api key and leaves params intact" {
    model = Model(model_name="gpt-4o-mini");
    params = {
        "model": "gpt-4o-mini",
        "api_key": "sk-test-secret-key1234",
        "api_base": None,
        "messages": [
            {"role": "system", "content": "test"},
            {"role": "user", "content": "test"}
        ],
        "tools": None,
        "response_format": None
    };
    log_output = model.format_prompt(params);
    assert "sk-test-secret-key1234" not in log_output;
    assert params["api_key"] == "sk-test-secret-key1234" , "format_prompt must not mutate params";
}

test "resolved api_base reaches the litellm call" {
    if not hasattr(_byllm_llm_mod.litellm, "completion") {
        testskip("litellm is not installed");
    }
    seen: dict[str, object] = {};

    def _fake_completion(**kwargs: object) -> dict[str, object] {
        seen.clear();
        seen.update(kwargs);
        return {
            "model": "gpt-4o-mini",
            "choices": [
                {
                    "message": {"role": "assistant", "content": "ok"},
                    "finish_reason": "stop"
                }
            ],
            "usage": {}
        };
    }
    def _dispatched_api_base(model: Model) -> any {
        with unittest.mock.patch.object(
            _byllm_llm_mod.litellm, "completion", _fake_completion
        ) {
            model.dispatch_no_streaming(mk_run(resp_type=str));
        }
        return seen.get("api_base");
    }
    configured = Model(
        model_name="gpt-4o-mini",
        api_key="sk-test",
        config={"base_url": "https://gateway.example.com/v1"}
    );
    assert _dispatched_api_base(configured) == "https://gateway.example.com/v1" , "a configured base_url must reach litellm";

    with unittest.mock.patch.dict(
        _byllm_llm_mod._model_config, {"base_url": ""}, clear=True
    ) {
        bare = Model(model_name="gpt-4o-mini", api_key="sk-test");
        assert _dispatched_api_base(bare) is None , "api_base must stay unset when nothing configures one";
    }
}


test "a verbose model logs the call without leaking the api key" {
    secret = "sk-secret-test-key-do-not-leak";
    model = Model(model_name="gpt-4o-mini", api_key=secret, config={"verbose": True});

    def greet(name: str) -> str by model();

    with capture_loguru() as logs {
        with scripted(model, [say("Hello, Alice!")]) {
            assert greet("Alice") == "Hello, Alice!";
        }
    }
    log_value = logs.text();
    assert "Calling LLM" in log_value , f"a verbose model must log the call: {log_value[:300]}";
    assert secret not in log_value , "the api key must never reach the log";
}


test "builtin llm compiles without glob" {
    prog = JacProgram();
    prog.compile(fixture_path("builtin_llm_no_override.jac"));
    assert not prog.errors_had , f"'llm' should be a recognized builtin, got: {prog.errors_had}";
    assert callable(load_fixture("builtin_llm_no_override").summarize);
}

import from pathlib { Path }
import from jaclang.byllm.config_loader { get_byllm_config, reset_byllm_config }
import from jaclang.runtime.runtime { JacRuntime }

glob GEMINI_FIXTURE = fixture_path("jac_toml_gemini");


test "byllm config reads model from jac.toml" {
    reset_byllm_config();
    config = get_byllm_config(Path(GEMINI_FIXTURE));
    assert config.get_model_config()['default_model'] == "gemini/gemini-1.5-pro";
}

test "byllm config defaults to gpt-4o-mini when no jac.toml" {
    reset_byllm_config();
    config = get_byllm_config(Path(FIXTURE_DIR));
    assert config.get_model_config()['default_model'] == "gpt-4o-mini";
}

test "byllm config uses full_target_path to find jac.toml regardless of cwd" {
    orig = JacRuntime.get_full_target_path();
    orig_cwd = os.getcwd();
    JacRuntime.set_full_target_path(os.path.join(GEMINI_FIXTURE, "main.jac"));
    reset_byllm_config();
    os.chdir("/tmp");
    try {
        config = get_byllm_config();
        assert config.get_model_config()['default_model'] == "gemini/gemini-1.5-pro";
    } finally {
        os.chdir(orig_cwd);
        JacRuntime.set_full_target_path(orig);
        reset_byllm_config();
    }
}

obj _TestPerson {
    has name: str,
        age: int;
}

obj _TestUnionField {
    has value: str | int;
}

obj _TestFieldless {}


test "parse_response raises OutputConversionError with the raw output attached" {
    # A union return must fail the same way, named as written.
    for (why, resp_type, raw, name) in [
        (
            "plain text",
            _TestPerson,
            "Alice is a 30 year old engineer.",
            "'_TestPerson'"
        ),
        (
            "markdown fenced json",
            _TestPerson,
            "```json\n{\"name\": \"Alice\", \"age\": 30}\n```",
            "'_TestPerson'"
        ),
        (
            "wrong json structure",
            _TestPerson,
            "{\"foo\": \"bar\", \"baz\": 99}",
            "'_TestPerson'"
        ),
        ("union return", int | None, "not json", "'int | None'")
    ] {
        raised = False;
        try {
            mk_run(resp_type=resp_type).parse_response(raw);
        } except OutputConversionError as e {
            raised = True;
            err: any = e;
            assert err.raw_output == raw , (
                f"{why}: raw_output should carry the model output, got '{err.raw_output}'"
            );
            assert name in str(e) , f"{why}: error message should name {name}, got: {e}";
            assert e.__cause__ is not None , f"{why}: the parse failure must be chained";
        }
        assert raised , f"{why}: expected OutputConversionError";
    }
}

test "return types are named the way they are written" {
    # Error messages and the retry prompt name the return type with this. A union
    # has no usable __name__ (missing before Python 3.14, just "Union" on 3.14),
    # so composite annotations are spelled out member by member.
    for (ty, expected) in [
        (int, "int"),
        (None, "None"),
        (int | None, "int | None"),
        (dict[str, list[int | None]], "dict[str, list[int | None]]"),
        (tuple[int, ...], "tuple[int, ...]")
    ] {
        got = type_display_name(ty);
        assert got == expected , f"{ty!r}: expected '{expected}', got '{got}'";
    }
}

test "parse_response passes through str returns and valid typed json" {
    raw = "This is not JSON at all";
    assert mk_run(resp_type=str).parse_response(raw) == raw , (
        "str return type should return the raw response as-is"
    );
    person = mk_run(resp_type=_TestPerson).parse_response(
        "{\"schema_object_wrapper\": {\"name\": \"Alice\", \"age\": 30}}"
    );
    assert (person.name, person.age) == ("Alice", 30) , f"got {person}";
}

test "bare container return types are a configuration error" {
    for bare in [list, dict] {
        raised = False;
        try {
            mk_run(resp_type=bare).get_output_schema();
        } except ConfigurationError as e {
            raised = True;
            assert bare.__name__ in str(e).lower() , (
                f"error message should mention '{bare.__name__}', got: {e}"
            );
        }
        assert raised , f"expected ConfigurationError for bare {bare.__name__}";
    }
}

test "unregistered tool call is recovered not fatal" {
    # resp_type is immaterial here; the subject is how an unknown tool name is
    # handled, so the default str return keeps the run valid.
    llm = MockLLM(outputs=[tool_call("nonexistent_tool", call_id="call_abc")]);
    result = llm.dispatch_no_streaming(mk_run(finish=False));

    assert len(result.tool_calls) == 1 , "Expected one recovered tool call";
    err_result = result.tool_calls[0]();
    assert "nonexistent_tool" in str(err_result.content) , (
        f"Recovered result should name the tool, got: {err_result.content}"
    );
    assert "Tool error" in str(err_result.content) , (
        f"Recovered result should be a tool error, got: {err_result.content}"
    );
}

test "finish tool error on type mismatch" {
    for (resp_type, sent, name) in [
        (_TestPerson, {"wrong_key": "value"}, "'_TestPerson'"),
        (int | None, "not a value", "'int | None'")
    ] {
        finish_tool = Tool.make_finish_tool(resp_type);

        raised = False;
        try {
            finish_tool(sent);
        } except FinishToolError as e {
            raised = True;
            assert f"does not match expected type {name}" in str(e) , (
                f"{name}: error should name the target type, got: {e}"
            );
            assert e.__cause__ is not None , f"{name}: the validation error must be chained";
        }
        assert raised , f"{name}: expected FinishToolError for mismatched input type";
    }
}

test "finish tool error not raised for valid type" {
    finish_tool = Tool.make_finish_tool(_TestPerson);
    result = finish_tool({"name": "Alice", "age": 30});
    assert result.name == "Alice" , f"Expected name='Alice', got '{result.name}'";
    assert result.age == 30 , f"Expected age=30, got '{result.age}'";
}

test "finish tool argument resolution heals recoverable shapes" {
    finish_tool = Tool.make_finish_tool(_TestPerson);
    person = {"name": "Bob", "age": 25};
    for (sent, why) in [
        ({"final_output": person}, "canonical name"),
        ({"output": person}, "misnamed argument"),
        (person, "flattened kwargs")
    ] {
        parsed = finish_tool.parse_arguments(sent);
        assert parsed["final_output"].name == "Bob" , f"{why}: got {parsed}";
    }
    bare = Tool.make_finish_tool(str).parse_arguments("just the answer");
    assert bare == {"final_output": "just the answer"} , f"bare payload: got {bare}";

    obj SelfNamed {
        has final_output: str,
            score: int;
    }
    parsed = Tool.make_finish_tool(SelfNamed).parse_arguments(
        {"final_output": "ok", "score": 5}
    );
    assert parsed["final_output"].score == 5 , f"self-named flattened: got {parsed}";
}

test "unusable tool arguments raise recoverable errors" {
    finish_tool = Tool.make_finish_tool(_TestPerson);
    def _sample_tool(city: str) -> str {
        return city;
    }
    regular = Tool(func=_sample_tool);
    for (tool, sent, needle) in [
        (finish_tool, {}, "final_output"),
        (finish_tool, {"a": 1, "b": 2}, "final_output"),
        (regular, {"location": "Paris"}, "'city'"),
        (regular, {"return": "Paris"}, "'city'"),
        (regular, ["Paris"], "JSON object")
    ] {
        raised = False;
        try {
            tool.parse_arguments(sent);
        } except ValueError as e {
            raised = True;
            assert needle in str(e) , f"{sent}: got {e}";
        }
        assert raised , f"Expected ValueError for {sent}";
    }
}

test "finish tool invocation failure raises FinishToolError not TypeError" {
    finish_tool = Tool.make_finish_tool(_TestPerson);
    raised = False;
    try {
        finish_tool();
    } except FinishToolError as e {
        raised = True;
        assert "final_output" in str(e) , f"got: {e}";
    }
    assert raised , "Expected FinishToolError for argument-less finish call";
}

glob _WELL_FORMED_FINISH = '{"final_output": {"name": "Amy", "age": 30}}',
     _HEALABLE_FINISH = '{"output": {"name": "Dana", "age": 33}}',
     _UNUSABLE_FINISH = '{"a": 1, "b": 2}';

test "dispatch heals a misnamed finish argument and recovers an unusable one" {
    import asyncio;
    for (why, arguments, use_async, expect_typed) in [
        ("sync healed", _HEALABLE_FINISH, False, True),
        ("async healed", _HEALABLE_FINISH, True, True),
        ("sync unusable", _UNUSABLE_FINISH, False, False),
        ("async unusable", _UNUSABLE_FINISH, True, False)
    ] {
        llm = MockLLM(
            model_name="test-model", outputs=[tool_call("finish_tool", arguments)]
        );
        mt_run = mk_run(resp_type=_TestPerson, finish=True);
        result: any = None;
        if use_async {
            coro: any = llm.adispatch_no_streaming(mt_run);
            result = asyncio.run(coro);
        } else {
            result = llm.dispatch_no_streaming(mt_run);
        }
        tc = result.tool_calls[0];
        if expect_typed {
            assert tc.is_finish_call() , f"{why}: healed call should still be the finish call";
            assert tc.get_output().name == "Dana" , f"{why}: expected healed typed output";
        } else {
            assert not tc.is_finish_call() , (
                f"{why}: recovered error call must not masquerade as the finish call"
            );
            content = str(tc().content);
            assert "Tool error" in content and "final_output" in content , f"{why}: got: {content}";
        }
    }
}

test "response format requests always carry the json word" {
    def _params(resp_type: type, tools: list[any]) -> dict[str, any] {
        model = Model(model_name="test-model");
        mt_run = mk_run(resp_type=resp_type, tools=tools, finish=False);
        return model.make_model_params(mt_run);
    }
    for (label, resp_type, tools, want_rf) in [
        ("typed no tools", _TestPerson, [], True),
        ("scalar no tools", int, [], True),
        ("union field", _TestUnionField, [], True),
        ("fieldless obj", _TestFieldless, [], True),
        ("plain str", str, [], False),
        ("typed with tools", _TestPerson, [Tool.make_finish_tool(_TestPerson)], False)
    ] {
        params = _params(resp_type, tools);
        has_rf = params.get("response_format") is not None;
        has_json = "json" in str(params.get("messages", [])).lower();
        assert has_rf == want_rf , f"{label}: unexpected response_format={has_rf}";
        assert has_json == want_rf , f"{label}: json-word={has_json} but rf={has_rf}";
    }
}

test "litellm debug config toggles litellm's verbose loggers" {
    import from litellm._logging {
        verbose_logger,
        verbose_router_logger,
        verbose_proxy_logger
    }
    loggers = [verbose_logger, verbose_router_logger, verbose_proxy_logger];
    for (debug, expect_disabled) in [(False, True), (True, False)] {
        for lg in loggers {
            lg.disabled = False;
        }
        with unittest.mock.patch.dict(
            _byllm_llm_mod._litellm_config,
            {"debug": debug, "drop_params": True},
            clear=True
        ) {
            Model(model_name="gpt-4o-mini");
        }
        for lg in loggers {
            assert lg.disabled == expect_disabled , (
                f"debug={debug}: {lg.name} disabled={lg.disabled}"
            );
        }
    }
}

test "litellm debug defaults to False and get_litellm_config exposes it" {
    import from jaclang.byllm.config_loader { JacByllmConfig }
    config = JacByllmConfig();
    assert config.get_default_config()["litellm"]["debug"] == False , (
        "litellm debug should default to False"
    );
    assert isinstance(config.get_litellm_config().get("debug"), bool) , (
        "get_litellm_config should expose 'debug' as a bool"
    );
}

import litellm;
import from jaclang.byllm.exceptions {
    AuthenticationError,
    RateLimitError,
    ModelNotFoundError
}


"""Some models reject a forced tool choice, which is how litellm implements
`response_format` on providers without native structured output. The call is
repeated without the forced output (the schema hint stays in the prompt and
byLLM still validates the reply), and the model is remembered so later calls
skip the doomed attempt."""
test "a model that rejects forced tool choice is asked again without it" {
    model_name = "anthropic/claude-forced-tool-test";
    seen: list[dict[str, any]] = [];
    rejection = Exception(
        'AnthropicException - tool_choice: type "tool" and "any" are not supported for this model.'
    );

    def fake_completion(**kwargs: any) -> any {
        seen.append(dict(kwargs));
        if "response_format" in kwargs {
            raise rejection;
        }
        return {
            "choices": [{"message": {"role": "assistant", "content": "{\"ok\": true}"}}]
        };
    }
    model = Model(model_name=model_name);
    params = {
        "model": model_name,
        "messages": [{"role": "user", "content": "hi"}],
        "response_format": {"type": "json_schema"},
        "tool_choice": {"type": "function", "function": {"name": "x"}}
    };
    with unittest.mock.patch("litellm.completion", side_effect=fake_completion) {
        model.model_call_no_stream(dict(params));
        model.model_call_no_stream(dict(params));
    }
    assert len(seen) == 3 , f"one rejected attempt, then two without forced output: {len(
        seen
    )}";
    assert "response_format" in seen[0];
    for later in seen[1:] {
        assert "response_format" not in later;
        assert later["tool_choice"] == "auto";
    }
}


test "provider errors map to byllm exceptions and log at ERROR regardless of debug" {
    # Rows carry byllm's classes; litellm's AuthenticationError and RateLimitError
    # share those names, so matching by name would let an unmapped error through.
    rows: list[any] = [
        (False, "AuthenticationError", AuthenticationError, "Invalid API key"),
        (True, "RateLimitError", RateLimitError, "Rate limit exceeded"),
        (False, "RateLimitError", RateLimitError, "quota exceeded"),
        (False, "NotFoundError", ModelNotFoundError, "model not found")
    ];
    for (debug, litellm_name, expected, message) in rows {
        provider_error = getattr(litellm.exceptions, litellm_name)(
            message=message, llm_provider="openai", model="gpt-4o-mini"
        );
        raised: any = None;
        with capture_loguru("ERROR") as logs {
            with unittest.mock.patch.dict(
                _byllm_llm_mod._litellm_config,
                {"debug": debug, "drop_params": True},
                clear=True
            ) {
                model = Model(model_name="gpt-4o-mini");
                with unittest.mock.patch(
                    "litellm.completion", side_effect=provider_error
                ) {
                    try {
                        model.model_call_no_stream(
                            {"model": "gpt-4o-mini", "messages": []}
                        );
                    } except Exception as e {
                        raised = e;
                    }
                }
            }
        }
        why = f"debug={debug} litellm.{litellm_name}";
        assert isinstance(raised, expected) , (
            f"{why}: expected byllm's {expected.__name__}, got {type(
                raised
            ).__module__}.{raised!r}"
        );
        assert message in str(raised) , f"{why}: message lost, got {raised}";
        assert f"LLM {expected.__name__}" in logs.text() , (
            f"{why}: logger.error should record it, got: {logs.text()}"
        );
    }
}


glob _dummy_mcp_client = McpClient(url="http://example.invalid/mcp");

test "McpTool implements Tool interface" {
    tool = McpTool(
        name="get_weather",
        description="Fetch weather for a city.",
        input_schema={
            "type": "object",
            "properties": {"city": {"type": "string"}},
            "required": ["city"]
        },
        _client=_dummy_mcp_client
    );
    assert tool.get_name() == "get_weather";
    assert not tool.is_finish_tool();

    assert tool.parse_arguments({"city": "Paris"}) == {"city": "Paris"};
}

test "McpTool.get_json_schema wraps MCP inputSchema in OpenAI envelope" {
    input_schema = {
        "type": "object",
        "properties": {"q": {"type": "string"}},
        "required": ["q"]
    };
    tool = McpTool(
        name="search",
        description="Search the web.",
        input_schema=input_schema,
        _client=_dummy_mcp_client
    );
    schema = tool.get_json_schema();
    assert schema["type"] == "function";
    assert schema["function"]["name"] == "search";
    assert schema["function"]["description"] == "Search the web.";
    assert schema["function"]["parameters"] == input_schema;
}

test "McpTool plugs into MTRuntime.get_tool() polymorphically" {
    mcp_tool = McpTool(
        name="lookup",
        description="Look something up.",
        input_schema={"type": "object", "properties": {}},
        _client=_dummy_mcp_client
    );
    mt_run = mk_run(messages=[], finish=False);

    getattr(mt_run, "tools").append(mcp_tool);
    found = mt_run.get_tool("lookup");
    assert found is mcp_tool , "MTRuntime.get_tool should resolve McpTool by name";
    assert mt_run.get_tool("nonexistent") is None;

    schemas = mt_run.get_tool_list();
    assert len(schemas) == 1;
    assert schemas[0]["function"]["name"] == "lookup";
}

test "McpClient errors when neither command nor url is set" {
    client = McpClient();
    err: McpError | None = None;
    try {
        client.connect();
    } except McpError as e {
        err = e;
    }
    assert err is not None , "McpClient must require command or url";
}

test "McpClient raises McpError when mcp package is missing" {
    with unittest.mock.patch.dict(
        sys.modules, {"mcp": None, "mcp.client": None, "mcp.client.session": None}
    ) {
        client = McpClient(command="echo", args=["test"]);
        err: McpError | None = None;
        try {
            client.connect();
        } except McpError as e {
            err = e;
        }
        assert err is not None , "connect() must raise McpError when mcp is not installed";
        assert "pip install" in str(err);
    }
}


import from jaclang.byllm.llm {
    _is_prompt_caching_eligible,
    _apply_prompt_caching,
    _CACHE_CONTROL_EPHEMERAL
}

def _cache_markers(params: dict[str, any]) -> int {
    count = len(
        [
            t
            for t in params.get("tools") or []
            if "cache_control" in t
        ]
    );
    for msg in params.get("messages") or [] {
        if not isinstance(msg, dict) {
            continue;
        }
        if "cache_control" in msg {
            count += 1;
        }
        content = msg.get("content");
        if isinstance(content, list) {
            count += len(
                [
                    p
                    for p in content
                    if isinstance(p, dict) and "cache_control" in p
                ]
            );
        }
    }
    return count;
}

test "prompt caching marks system, last non-system message, and last tool for anthropic models" {
    assert _is_prompt_caching_eligible("anthropic/claude-sonnet-4-20250514") == True;
    assert _is_prompt_caching_eligible("claude-3-opus-20240229") == True;
    assert _is_prompt_caching_eligible("gpt-4o") == False;

    stale = dict(_CACHE_CONTROL_EPHEMERAL);
    for (label, messages, tools, marked) in [
        (
            "fresh history",
            [
                {"role": "system", "content": "You are an agent."},
                {"role": "user", "content": "Do something"},
                {"role": "assistant", "content": "Calling a tool."},
                {
                    "role": "tool",
                    "content": [
                        {"type": "text", "text": "first"},
                        {"type": "text", "text": "last"}
                    ]
                }
            ],
            [
                {"type": "function", "function": {"name": "read_file"}},
                {"type": "function", "function": {"name": "finish_tool"}}
            ],
            [1, 0, 0, 1]
        ),
        (
            "history saved with stale markers",
            [
                {"role": "system", "content": "You are an agent."},
                {"role": "user", "content": "first", "cache_control": stale},
                {
                    "role": "user",
                    "content": [
                        {"type": "text", "text": "second", "cache_control": stale}
                    ]
                },
                {"role": "user", "content": "latest"}
            ],
            [
                {
                    "type": "function",
                    "function": {"name": "read_file"},
                    "cache_control": stale
                },
                {"type": "function", "function": {"name": "finish_tool"}}
            ],
            [1, 0, 0, 1]
        )
    ] {
        before = copy.deepcopy((messages, tools));
        (sent_messages, sent_tools) = _apply_prompt_caching(messages, tools);
        assert [_cache_markers({"messages": [m]}) for m in sent_messages]
            == marked , label;
        assert ["cache_control" in t for t in sent_tools] == [False, True] , label;
        assert (messages, tools) == before , f"{label}: the caller's messages and tools changed";
    }

    steer = {"role": "user", "content": "focus on a"};

    def lookup(key: str) -> str {
        return key;
    }

    def hook(ctx: IterationContext) -> IterationAction {
        ctx.messages.append(steer);
        return IterationAction.CONTINUE;
    }

    llm = MockLLM(
        model_name="anthropic/claude-test",
        outputs=[tool_call("lookup", {"key": "a"}), finish("done")]
    );

    def fetch(query: str) -> str by llm(tools=[lookup], on_iteration=hook);

    assert fetch("go") == "done";
    sent = [_cache_markers(params) for params in llm.seen];
    assert sent == [3, 3] , f"each request should carry 3 cache markers, sent {sent}";
    assert "cache_control" not in steer , "the caller's steer message was stamped";
}

test "prompt caching disabled via config" {
    with unittest.mock.patch.object(
        _byllm_llm_mod._byllm_config,
        'get_prompt_caching_config',
        return_value={'enabled': False}
    ) {
        assert _is_prompt_caching_eligible("anthropic/claude-sonnet-4-20250514")
            == False;
    }
}

test "_stream_final_answer keeps the tools array intact" {
    def tool_a(x: str) -> str {
        return x;
    }
    def tool_b(y: str) -> str {
        return y;
    }

    llm = MockLLM(model_name="anthropic/claude-test", outputs=[say("Done.")]);
    mt_run = mk_run(tools=[tool_a, tool_b], stream=True);
    expected = [t.get_name() for t in mt_run.tools];

    list(llm._stream_final_answer(mt_run));

    assert len(llm.seen) == 1;
    assert tool_names(llm.seen[0]) == expected , (
        "the narration call must send the same tools as the rest of the "
        "conversation, or Anthropic's cache prefix breaks"
    );
    assert llm.seen[0]["tool_choice"] == "none" , "must still forbid tool calls";
    assert [t.get_name() for t in mt_run.tools] == expected , "mt_run.tools was mutated";
}

test "a cut-off loop sends an identical tools payload on the narration call" {
    def search_files(query: str) -> str {
        return f"found: {query}";
    }

    llm = MockLLM(
        model_name="anthropic/claude-test",
        outputs=[tool_call("search_files", {"query": "bug"}), say("Fixed it.")]
    );
    mt_run = mk_run(
        tools=[search_files], stream=True, call_params={"max_react_iterations": 1}
    );

    list(llm._invoke_streaming(mt_run));

    sent = llm.sent("tools");
    assert len(sent) == 2 and llm.exhausted() , (
        f"expected exactly 2 LLM calls, got {len(sent)}"
    );
    assert sent[0] == sent[1] , (
        f"the narration call must send a byte-identical tools payload "
        f"(cache_control included); got {sent[1]} vs {sent[0]}"
    );
}

test "forced answer and recovery force finish_tool, keep the tools array, and heal" {
    def extra_tool(x: str) -> str {
        return x;
    }
    forced_choice = {"type": "function", "function": {"name": "finish_tool"}};

    for (why, arguments, expected_name) in [
        ("well-formed", _WELL_FORMED_FINISH, "Amy"),
        ("healable", _HEALABLE_FINISH, "Dana"),
        ("unusable", _UNUSABLE_FINISH, None)
    ] {
        expect_typed = expected_name is not None;
        llm = MockLLM(
            model_name="anthropic/claude-test",
            outputs=[tool_call("finish_tool", arguments)]
        );
        mt_run = mk_run(resp_type=_TestPerson, tools=[extra_tool]);
        expected = [t.get_name() for t in mt_run.tools];
        out: any = llm._force_final_answer(mt_run);
        assert tool_names(llm.seen[0]) == expected , (
            f"force {why}: sent {tool_names(llm.seen[0])}, expected {expected}"
        );
        assert llm.seen[0]["tool_choice"] == forced_choice , (
            f"force {why}: must force finish_tool specifically, not just narrow the tools list"
        );
        if expect_typed {
            assert out.name == expected_name , f"force {why}: expected the typed output, got: {out}";
        } else {
            assert not isinstance(out, _TestPerson) , f"force {why}: expected degradation, got: {out}";
        }

        llm = MockLLM(
            model_name="anthropic/claude-test",
            outputs=[tool_call("finish_tool", arguments)]
        );
        mt_run = mk_run(resp_type=_TestPerson, tools=[extra_tool]);
        recovery = llm._attempt_recovery(mt_run);
        assert recovery is not None , f"recover {why}: recovery should run for a structured resp_type";
        assert tool_names(llm.seen[0]) == expected , (
            f"recover {why}: sent {tool_names(llm.seen[0])}, expected {expected}"
        );
        assert llm.seen[0]["tool_choice"] == forced_choice , f"recover {why}: must force finish_tool";
        recovered: any = recovery.tool_calls[0];
        assert recovered.is_finish_call() == expect_typed , (
            f"recover {why}: is_finish_call should be {expect_typed}"
        );
        if expect_typed {
            assert recovered.get_output().name == expected_name , f"recover {why}: expected typed output";
        }
    }
}

import asyncio;
import inspect;

test "acall_llm proxy is a coroutine function" {
    assert inspect.iscoroutinefunction(Jac.acall_llm) , (
        "Jac.acall_llm must be an async function so async walkers can await it"
    );
}

# jac#8932: adispatch_streaming awaits model_call_with_stream_async, so the base
# must be a coroutine returning an async iterator, not an async generator.

"""Drain an async stream, pausing between chunks to pace the producer."""
async def _drain_8932(stream: any, pace: float = 0.0) -> str {
    acc: list[object] = [];
    async for chunk in stream {
        acc.append(chunk);
        if pace {
            await asyncio.sleep(pace);
        }
    }
    return "".join([str(c) for c in acc]);
}


"""Drive one LLM down the async streaming path, as `by llm()` does."""
async def _stream_8932(llm: _byllm_llm_mod.BaseLLM, pace: float = 0.0) -> str {
    return await _drain_8932(await llm.ainvoke(mk_run(stream=True)), pace);
}


"""Builds the whole stream before returning it, like ModelPool cost-based-routing."""
obj _EagerStream8932(_byllm_llm_mod.BaseLLM) {
    has build_s: float = 0.0;

    override def model_call_with_stream(params: dict[str, any]) -> object {
        time.sleep(self.build_s);
        return [text_chunk("eager "), text_chunk("list")];
    }
}


"""Records when each chunk is produced, so laziness can be asserted."""
obj _LazyStream8932(_byllm_llm_mod.BaseLLM) {
    has produced: list[float] = [];

    override def model_call_with_stream(params: dict[str, any]) -> object {
        for word in ["one ", "two ", "three"] {
            self.produced.append(time.perf_counter());
            yield text_chunk(word);
        }
    }
}


"""Stream while a ticker runs, to measure whether the loop stayed free."""
async def _ticked_stream_8932(llm: _byllm_llm_mod.BaseLLM) -> tuple[int, str] {
    ticks: list[int] = [0];
    stop: list[bool] = [False];

    async def _tick {
        while not stop[0] {
            ticks[0] += 1;
            await asyncio.sleep(0.01);
        }
    }
    task = asyncio.ensure_future(_tick());
    text = await _stream_8932(llm);
    stop[0] = True;
    await task;
    return (ticks[0], text);
}


test "async streaming delivers every provider shape" {
    cases: list[tuple[str, _byllm_llm_mod.BaseLLM, str]] = [
        (
            "subclass inheriting the base method",
            MockLLM(model_name="fake-8932", outputs=[say("hello world")]),
            "hello world"
        ),
        (
            "MockLLM with its outputs in config",
            _byllm_llm_mod.MockLLM(
                model_name="mockllm", config={"outputs": ["hello world"]}
            ),
            "hello world"
        ),
        (
            "provider call returning a list, as ModelPool cost-based-routing does",
            _EagerStream8932(model_name="list-8932"),
            "eager list"
        ),
        (
            "Model delegating to its mock",
            Model(model_name="mockllm", config={"outputs": ["hello world"]}),
            "hello world"
        )
    ];
    for (label, llm, expected) in cases {
        assert asyncio.run(_stream_8932(llm)) == expected , label;
    }
}


def _probe_tool_8932(query: str) -> str {
    return "probe";
}


async def _ainvoke_8932(llm: _byllm_llm_mod.BaseLLM, run: MTRuntime) -> object {
    return await llm.ainvoke(run);
}


test "Model hands async work to its delegate off the streaming path" {
    # Both ainvoke branches: handled_directly, and the tools-bound fall-through.
    cases: list[tuple[str, MTRuntime]] = [
        ("no stream, no tools", mk_run()),
        ("tools bound", mk_run(tools=[_probe_tool_8932]))
    ];
    for (label, run) in cases {
        llm = Model(model_name="mockllm", config={"outputs": ["hello world"]});
        assert asyncio.run(_ainvoke_8932(llm, run)) == "hello world" , label;
    }
}


test "async streaming keeps the loop free while an eager provider builds" {
    llm = _EagerStream8932(model_name="eager-8932", build_s=0.3);
    (ticks, text) = asyncio.run(_ticked_stream_8932(llm));
    assert text == "eager list";
    assert ticks > 10 , f"loop was blocked during the eager build: {ticks} ticks";
}


test "async streaming stays lazy: the producer waits for the consumer" {
    llm = _LazyStream8932(model_name="lazy-8932");
    assert asyncio.run(_stream_8932(llm, pace=0.12)) == "one two three";
    gaps = [llm.produced[i] - llm.produced[i - 1] for i in range(1, len(llm.produced))];
    assert all(g > 0.08 for g in gaps) , f"stream was buffered, not lazy: {gaps}";
}


# The by llm() declaration lives in a fixture: at module level here it perturbs
# the two tests that compile a fixture with JacProgram().
test "async def by llm(stream=True) streams end to end" {
    code_gen = (prog := JacProgram()).compile(fixture_path("async_stream_by_llm.jac"));
    assert not prog.errors_had , f"Compilation errors: {prog.errors_had}";
    compiled = compile(code_gen.gen.py_ast[0], filename="<ast>", mode="exec");
    module = types.ModuleType("async_stream_by_llm_fixture");
    module.__dict__["__file__"] = code_gen.loc.mod_path;
    exec(compiled, module.__dict__);
    # MockLLM implements only the sync stream call, so the base async one runs.
    module.__dict__["llm"] = MockLLM(outputs=[say("streamed reply")]);

    async def _run -> str {
        return await _drain_8932(await module.__dict__["ask"](topic="anything"));
    }
    assert asyncio.run(_run()) == "streamed reply";
}


test "model_call_no_stream_async raises and logs AuthenticationError" {
    with capture_loguru("ERROR") as logs {
        with unittest.mock.patch.dict(
            _byllm_llm_mod._litellm_config,
            {"debug": False, "drop_params": True},
            clear=True
        ) {
            model = Model(model_name="gpt-4o-mini");
            auth_err = litellm.exceptions.AuthenticationError(
                message="Invalid API key", llm_provider="openai", model="gpt-4o-mini"
            );
            async def _run_no_stream_auth {
                with unittest.mock.patch("litellm.acompletion", side_effect=auth_err) {
                    raised = False;
                    try {
                        await model.model_call_no_stream_async(
                            {"model": "gpt-4o-mini", "messages": []}
                        );
                    } except AuthenticationError as e {
                        raised = True;
                        assert "Invalid API key" in str(e);
                    }
                    assert raised , "AuthenticationError should propagate from async path";
                }
            }
            asyncio.run(_run_no_stream_auth());
        }
    }
    assert "LLM AuthenticationError" in logs.text() , (
        f"logger.error should fire for async AuthenticationError, got: {logs.text()}"
    );
}


test "model_call_with_stream_async raises and logs RateLimitError" {
    with capture_loguru("ERROR") as logs {
        with unittest.mock.patch.dict(
            _byllm_llm_mod._litellm_config,
            {"debug": False, "drop_params": True},
            clear=True
        ) {
            model = Model(model_name="gpt-4o-mini");
            rate_err = litellm.exceptions.RateLimitError(
                message="Rate limit exceeded",
                llm_provider="openai",
                model="gpt-4o-mini"
            );
            async def _run_stream_rate {
                with unittest.mock.patch("litellm.acompletion", side_effect=rate_err) {
                    raised = False;
                    try {
                        await model.model_call_with_stream_async(
                            {"model": "gpt-4o-mini", "messages": []}
                        );
                    } except RateLimitError as e {
                        raised = True;
                        assert "Rate limit" in str(e);
                    }
                    assert raised , "RateLimitError should propagate from async stream path";
                }
            }
            asyncio.run(_run_stream_rate());
        }
    }
    assert "LLM RateLimitError" in logs.text() , (
        f"logger.error should fire for async stream RateLimitError, got: {logs.text()}"
    );
}

test "model_call_http_async returns json response" {
    mock_response = unittest.mock.MagicMock();
    mock_response.json.return_value = {"choices": [{"message": {"content": "ok"}}]};
    async def _run_http_async -> any {
        mock_client = unittest.mock.AsyncMock();
        mock_client.__aenter__.return_value = mock_client;
        mock_client.post.return_value = mock_response;
        with unittest.mock.patch("httpx.AsyncClient", return_value=mock_client) {
            model = Model(model_name="gpt-4o-mini");
            result = await model.model_call_http_async(
                url="https://example.com/v1/chat/completions",
                token="test-token",
                payload={"model": "gpt-4o-mini", "messages": []},
                ca_bundle=None
            );
            return result;
        }
    }
    result = asyncio.run(_run_http_async());
    assert result == {"choices": [{"message": {"content": "ok"}}]};
}

import ast as ast3;
import from jaclang.compiler.driver.program { JacProgram }

test "async by llm() codegen emits await Jac.acall_llm not call_llm" {
    code_gen = (prog := JacProgram()).compile(fixture_path("async_by_llm.jac"));
    assert not prog.errors_had , f"Compilation errors: {prog.errors_had}";
    assert code_gen.gen.py_ast and isinstance(code_gen.gen.py_ast[0], ast3.Module) , (
        "Expected a compiled Python AST module"
    );
    py_source = ast3.unparse(code_gen.gen.py_ast[0]);

    assert "acall_llm" in py_source , (
        f"Expected 'acall_llm' in generated source for async by llm(). Got:\n{py_source}"
    );

    assert "call_llm" in py_source , (
        f"Expected 'call_llm' in generated source for sync by llm(). Got:\n{py_source}"
    );

    def _is_acall_llm_call(`node: object) -> bool {
        if not (isinstance(`node, ast3.Call)) {
            return False;
        }
        func = `node.func;
        return (
            (isinstance(func, ast3.Name) and func.id == "_jac_runtime_acall_llm")
            or (isinstance(func, ast3.Attribute) and func.attr == "acall_llm")
        );
    }
    await_nodes = [
        n
        for n in ast3.walk(code_gen.gen.py_ast[0])
        if isinstance(n, ast3.Await) and _is_acall_llm_call(n.value)
    ];
    assert len(await_nodes) >= 1 , (
        "Expected at least one ast3.Await(value=Call(acall_llm, ...)) in generated AST"
    );

    all_acall_nodes = [
        n
        for n in ast3.walk(code_gen.gen.py_ast[0])
        if _is_acall_llm_call(n)
    ];
    awaited_values = {
        id(n.value)
        for n in ast3.walk(code_gen.gen.py_ast[0])
        if isinstance(n, ast3.Await)
    };
    bare_acall_nodes = [
        n
        for n in all_acall_nodes
        if id(n) not in awaited_values
    ];
    assert len(bare_acall_nodes) == 0 , (
        f"Found {len(bare_acall_nodes)} bare (non-awaited) acall_llm call(s) — "
        "async by llm() must always be awaited"
    );
}

test "an async by llm() call runs end to end through its model" {
    code_gen = (prog := JacProgram()).compile(fixture_path("async_by_llm.jac"));
    assert not prog.errors_had , f"Compilation errors: {prog.errors_had}";
    assert code_gen.gen.py_ast and isinstance(code_gen.gen.py_ast[0], ast3.Module);

    compiled = compile(code_gen.gen.py_ast[0], filename="<ast>", mode="exec");
    module = types.ModuleType("async_by_llm_fixture");
    module.__dict__["__file__"] = code_gen.loc.mod_path;
    exec(compiled, module.__dict__);
    llm = MockLLM(outputs=[say("summary")]);
    module.__dict__["llm"] = llm;

    async def _run_end_to_end -> str {
        return await module.__dict__["get_summary"](text="hello world");
    }
    result = asyncio.run(_run_end_to_end());

    assert result == "summary" , f"expected the queued answer, got {result!r}";
    assert "hello world" in prompt_text(llm) , (
        f"the argument must reach the model, got {prompt_text(llm)}"
    );
}


test "recover_tool_calls recovers a reply that is a tool call, not one that names a tool" {
    # A reply that only names a tool must not call it, a tagged call wins over a
    # tool named before it (#11009), and a recovered call must survive JSON
    # encoding, or the next request drops it.
    import json;
    import from jaclang.byllm.tool_protocol { recover_tool_calls }
    import from litellm { Message as ProviderMessage }

    call_json = "{\"name\": \"look\", \"arguments\": {\"page\": \"a\"}}";
    for (content, is_call) in [
        ("Not look(page=\"b\").\n<tool_call>" + call_json + "</tool_call>", True),
        (call_json, True),
        ("Use {.\n<tool_call>" + call_json + "</tool_call>", True),
        ("look(page=\"a\")</tool_call>", True),
        ("```json\n" + call_json + "\n```", True),
        ("look(page=\"a\")", True),
        ("<|tool_call>call:look{page:<|\"|>a<|\"|>}<tool_call|>", True),
        ("You could also run look(page=\"a\") later.", False),
        ("Example: " + call_json + " calls it.", False)
    ] {
        out = recover_tool_calls(
            ProviderMessage(role="assistant", content=content), ["look"]
        );
        tcs = json.loads(json.dumps(out.get("tool_calls") or []));
        calls = [json.loads(tc["function"]["arguments"]) for tc in tcs];
        assert calls == ([{"page": "a"}] if is_call else []) , f"{content!r}: got {out}";
        assert (out["content"] == content) != is_call , f"{content!r}: got {out}";
    }
}


test "linearize_tool_messages renders calls and results as text" {
    import from jaclang.byllm.tool_protocol { linearize_tool_messages }
    import from litellm.types.utils { ChatCompletionMessageToolCall, Function }
    msgs = [
        {"role": "system", "content": "sys"},
        {"role": "user", "content": "how many?"},
        {
            "role": "assistant",
            "content": "",
            "tool_calls": [
                ChatCompletionMessageToolCall(
                    function=Function(name="get_count", arguments="{}")
                )
            ]
        },
        {"role": "tool", "tool_call_id": "abc", "name": "get_count", "content": "7"}
    ];
    out = linearize_tool_messages(msgs);

    assert out[0]["role"] == "system";
    assert out[1]["role"] == "user";

    assert out[2]["role"] == "assistant";
    assert "<tool_call>" in out[2]["content"];
    assert "get_count" in out[2]["content"];

    assert out[3]["role"] == "user";
    assert "<tool_response>" in out[3]["content"];
    assert "7" in out[3]["content"];
}


test "gemma models default to the text tool protocol" {
    m = Model(model_name="ollama/gemma4:31b");
    assert m.supports_native_tools == False;

    m2 = Model(model_name="ollama/gemma4:31b", config={"native_tools": True});
    assert m2.supports_native_tools == True;

    m3 = Model(model_name="gpt-4o");
    assert m3.supports_native_tools == True;
}


def _needs_arg_tool(x: int) -> str {
    return str(x);
}


def _raising_tool -> str {
    raise ValueError("kaboom");
}


def _writer_tool(file_path: str, content: str) -> str {
    return f"wrote {len(content)} bytes to {file_path}";
}


test "a handled tool failure returns a Tool error at WARNING, even for a callable without __name__" {
    import functools;
    for (why, func, named) in [
        ("missing required argument", _needs_arg_tool, "_needs_arg_tool"),
        ("functools.partial without __name__", functools.partial(_raising_tool), "")
    ] {
        with capture_logs() as logs {
            result: any = Tool(func=func)();
        }
        assert isinstance(result, str) and result.startswith("Tool error:") , (
            f"{why}: unexpected return: {result!r}"
        );
        text = logs.text();
        assert "WARNING" in text , f"{why}: expected a WARNING record, got: {text!r}";
        if named {
            assert named in text , f"{why}: WARNING should name the tool, got: {text!r}";
        }
        assert "ERROR" not in text , f"{why}: handled tool failure must not log at ERROR: {text!r}";
        assert "Traceback (most recent call last)" not in text , (
            f"{why}: handled tool failure must not emit a traceback: {text!r}"
        );
    }
}

test "damaged and truncated tool calls are told apart and get the advice that fits (issue #7657)" {
    import from litellm.types.utils { ChatCompletionMessageToolCall, Function }
    for (why, arguments, expect_damaged) in [
        (
            "cut off mid-arguments",
            '{"file_path": "/app/Landing.jac", "content": "node Landing { has t',
            True
        ),
        ("argument-less call", "", False)
    ] {
        message = {
            "tool_calls": [
                ChatCompletionMessageToolCall(
                    id="call_1",
                    function=Function(name="write_code", arguments=arguments),
                    type="function"
                )
            ],
            "content": ""
        };
        damaged = _byllm_llm_mod._sanitize_tool_calls(_as_any(message));
        assert ("call_1" in damaged) == expect_damaged , f"{why}: damaged={damaged!r}";
        assert not _byllm_llm_mod._truncated_call_ids(_as_any(message), "tool_calls") , (
            f"{why}: the truncation guard must not be the thing catching this"
        );
    }

    mt_run = mk_run(tools=[_writer_tool], finish=False);
    cut = ChatCompletionMessageToolCall(
        id="call_1",
        function=Function(name="_writer_tool", arguments='{"file_path"'),
        type="function"
    );
    for (why, truncated, damaged, expect, forbid) in [
        ("truncated at max_tokens", `set(["call_1"]), `set(), "smaller payload", ""),
        (
            "damaged in transit",
            `set(),
            `set(["call_1"]),
            "same call again unchanged",
            "smaller payload"
        )
    ] {
        parsed = _byllm_llm_mod._parse_tool_calls(mt_run, [cut], truncated, damaged);
        tool_obj: any = parsed[0].tool;
        advice = str(tool_obj.func());
        assert expect in advice , f"{why}: expected {expect!r} in {advice!r}";
        if forbid {
            assert forbid not in advice , f"{why}: must not say {forbid!r}: {advice!r}";
        }
    }
}


def _fresh_probe(code: str) -> str {
    import subprocess;
    import sys;
    result = subprocess.run(
        [sys.executable, "-c", code], capture_output=True, text=True, timeout=300
    );
    assert result.returncode == 0 , f"probe failed: {result.stderr[-3000:]}";
    return result.stdout;
}

# litellm costs seconds to import, so byllm loads it on first use; a cold
# serve pod that never calls a model must never pay for it.
test "importing byllm and building a model loads neither litellm nor openai" {
    out = _fresh_probe(
        "import sys\n"
        "import jaclang.byllm.llm as llm\n"
        "llm.Model(model_name='gpt-4o-mini')\n"
        "llm.MockLLM(outputs=['x'])\n"
        "print('litellm=' + str('litellm' in sys.modules))\n"
        "print('openai=' + str('openai' in sys.modules))\n"
    );
    assert "litellm=False" in out , out;
    assert "openai=False" in out , out;
}

test "litellm settings and load hooks apply when litellm is first imported" {
    out = _fresh_probe(
        "import sys\n"
        "import jaclang.byllm.llm as llm\n"
        "from jaclang.byllm._optdeps.litellm import LiteLLMMessage, when_litellm_loaded\n"
        "llm.Model(model_name='gpt-4o-mini')\n"
        "seen = []\n"
        "when_litellm_loaded(lambda mod: seen.append(mod.__name__))\n"
        "import litellm\n"
        "print('seen=' + ','.join(seen))\n"
        "print('drop_params=' + str(litellm.drop_params))\n"
        "print('suppress=' + str(litellm.suppress_debug_info))\n"
        "msg = LiteLLMMessage(role='assistant', content='hi')\n"
        "print('message=' + str(isinstance(msg, litellm.types.utils.Message)))\n"
        "print('stand_in=' + str(isinstance(msg, LiteLLMMessage)))\n"
        "print('proxy_same=' + str(llm.litellm.completion is litellm.completion))\n"
        "from jaclang.byllm.exceptions import LLMTimeout\n"
        "print('timeout_is_provider=' + str(issubclass(LLMTimeout, litellm.Timeout)))\n"
        "try:\n"
        "    raise LLMTimeout(message='slow', model='m')\n"
        "except litellm.Timeout as caught:\n"
        "    print('caught_status=' + str(caught.status_code))\n"
    );
    assert "seen=litellm" in out , out;
    assert "drop_params=True" in out , out;
    assert "suppress=True" in out , out;
    assert "message=True" in out , out;
    assert "stand_in=True" in out , out;
    assert "proxy_same=True" in out , out;
    assert "timeout_is_provider=True" in out , out;
    assert "caught_status=408" in out , out;
}
