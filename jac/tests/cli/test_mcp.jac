"""Tests for the built-in `jac mcp` server (jaclang.cli.mcp)."""

import from jaclang.cli.mcp.server { JacMcpServer }
import from jaclang.cli.mcp.plugin_config { JacMcpPluginConfig }
import from jaclang.cli.mcp.resources { ResourceProvider }
import from jaclang.cli.mcp.tools { ToolProvider }
import from jaclang.cli.mcp.prompts { PromptProvider }
import from jaclang.cli.mcp.compiler_bridge { CompilerBridge }
import from jaclang.cli.mcp.mode {
    get_mcp_mode,
    set_mcp_mode,
    disabled_tools_for_mode,
    disabled_prompts_for_mode,
    VALID_MODES,
    DEFAULT_MODE
}


"""True when `result` is a dict holding every key of `spec`, each equal to
its spec value, or an instance of it when the value is a type (`object`
only requires the key)."""
def meets(result: any, spec: dict[str, any]) -> bool {
    if not isinstance(result, dict) {
        return False;
    }
    for (key, want) in spec.items() {
        if key not in result {
            return False;
        }
        if isinstance(want, type) {
            if not isinstance(result[key], want) {
                return False;
            }
        } elif result[key] != want {
            return False;
        }
    }
    return True;
}

"""The rows whose result does not meet its spec, as {label: result}. A row is
(name, args, spec) and `call(name, args)` produces its result."""
def off_spec(
    call: Callable[[str, any], any], rows: dict[str, tuple[str, any, dict[str, any]]]
) -> dict[str, any] {
    bad: dict[str, any] = {};
    for (label, row) in rows.items() {
        (name, args, spec) = row;
        result = call(name, args);
        if not meets(result, spec) {
            bad[label] = result;
        }
    }
    return bad;
}

# ── Server Tests ──
test "server keeps its transport, port and host, defaulting to stdio on 127.0.0.1:3001" {
    got = [
        (s.transport, s.port, s.host)
        for s in [
            JacMcpServer(),
            JacMcpServer(transport="sse", port=8080, host="0.0.0.0")
        ]
    ];
    assert got == [("stdio", 3001, "127.0.0.1"), ("sse", 8080, "0.0.0.0")] , got;
}

# ── Protocol Engine Tests (stdlib MCP, no external deps) ──
test "engine initialize negotiates protocol version and advertises capabilities" {
    import from jaclang.cli.mcp.protocol { build_engine }
    engine = build_engine(instructions="hello");
    resp = engine.handle_message(
        {
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": {"protocolVersion": "2025-03-26", "capabilities": {}}
        }
    );
    assert resp["id"] == 1;
    result = resp["result"];
    # A supported version the client asked for is echoed back verbatim.
    assert result["protocolVersion"] == "2025-03-26";
    assert "resources" in result["capabilities"];
    assert "tools" in result["capabilities"];
    assert "prompts" in result["capabilities"];
    assert result["serverInfo"]["name"] == "jac-mcp";
    assert result["instructions"] == "hello";
}

test "engine falls back to latest protocol version for an unknown client version" {
    import from jaclang.cli.mcp.protocol { build_engine, LATEST_PROTOCOL_VERSION }
    engine = build_engine();
    resp = engine.handle_message(
        {
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": {"protocolVersion": "1999-01-01"}
        }
    );
    assert resp["result"]["protocolVersion"] == LATEST_PROTOCOL_VERSION;
}

test "engine lists tools, prompts, and resources with MCP-shaped entries" {
    import from jaclang.cli.mcp.protocol { build_engine }
    engine = build_engine();
    tools = engine.handle_message({"jsonrpc": "2.0", "id": 1, "method": "tools/list"})[
        "result"
    ]["tools"];
    assert len(tools) > 0;
    for t in tools {
        assert "name" in t and "description" in t and "inputSchema" in t;
    }
    prompts = engine.handle_message(
        {"jsonrpc": "2.0", "id": 2, "method": "prompts/list"}
    )["result"]["prompts"];
    assert len(prompts) > 0;
    resources = engine.handle_message(
        {"jsonrpc": "2.0", "id": 3, "method": "resources/list"}
    )["result"]["resources"];
    assert len(resources) > 0;
    for r in resources {
        assert "uri" in r and "mimeType" in r;
    }
}

test "engine tools/call wraps the tool result as MCP text content" {
    import from jaclang.cli.mcp.protocol { build_engine }
    import json;
    engine = build_engine();
    resp = engine.handle_message(
        {
            "jsonrpc": "2.0",
            "id": 1,
            "method": "tools/call",
            "params": {
                "name": "check_syntax",
                "arguments": {"code": "with entry { print(1); }"}
            }
        }
    );
    content = resp["result"]["content"];
    assert content[0]["type"] == "text";
    assert json.loads(content[0]["text"])["valid"] == True;
}

test "engine returns no response for notifications (messages without an id)" {
    import from jaclang.cli.mcp.protocol { build_engine }
    engine = build_engine();
    reply = engine.handle_message(
        {"jsonrpc": "2.0", "method": "notifications/initialized"}
    );
    assert reply is None;
}

test "engine returns Invalid Request for a request with id but no method" {
    import from jaclang.cli.mcp.protocol { build_engine }
    engine = build_engine();
    resp = engine.handle_message({"jsonrpc": "2.0", "id": 7});
    assert resp["error"]["code"] == -32600;
    # A method-less object without an id is a malformed notification: dropped.
    assert engine.handle_message({"jsonrpc": "2.0"}) is None;
}

test "all-notification batch yields no reply, mixed batch returns only requests" {
    import from jaclang.cli.mcp.protocol { build_engine, _process }
    engine = build_engine();
    all_notifs = [
        {"jsonrpc": "2.0", "method": "notifications/initialized"},
        {"jsonrpc": "2.0", "method": "notifications/cancelled"}
    ];
    assert _process(engine, all_notifs) is None;
    mixed = [
        {"jsonrpc": "2.0", "method": "notifications/initialized"},
        {"jsonrpc": "2.0", "id": 1, "method": "ping"}
    ];
    out = _process(engine, mixed);
    assert isinstance(out, list) and len(out) == 1 and out[0]["id"] == 1;
}

test "engine surfaces method-not-found and invalid-params as JSON-RPC errors" {
    import from jaclang.cli.mcp.protocol { build_engine }
    engine = build_engine();
    not_found = engine.handle_message(
        {"jsonrpc": "2.0", "id": 9, "method": "does/not/exist"}
    );
    assert not_found["error"]["code"] == -32601;
    bad_params = engine.handle_message(
        {"jsonrpc": "2.0", "id": 10, "method": "resources/read", "params": {}}
    );
    assert bad_params["error"]["code"] == -32602;
}

test "engine get_prompt renders messages as text content with valid roles" {
    import from jaclang.cli.mcp.protocol { build_engine }
    engine = build_engine();
    prompts = engine.handle_message(
        {"jsonrpc": "2.0", "id": 1, "method": "prompts/list"}
    )["result"]["prompts"];
    name = prompts[0]["name"];
    args: dict[str, any] = {};
    for a in prompts[0].get("arguments", []) {
        args[a["name"]] = "x";
    }
    resp = engine.handle_message(
        {
            "jsonrpc": "2.0",
            "id": 2,
            "method": "prompts/get",
            "params": {"name": name, "arguments": args}
        }
    );
    msgs = resp["result"]["messages"];
    assert len(msgs) > 0;
    for m in msgs {
        assert m["role"] in ["user", "assistant"];
        assert m["content"]["type"] == "text";
    }
}

# ── Plugin Config Tests ──
test "get plugin metadata" {
    metadata = JacMcpPluginConfig.get_plugin_metadata();
    assert metadata["name"] == "mcp";
    assert metadata["version"] == "0.1.0";
    assert "description" in metadata;
}

test "get config schema" {
    schema = JacMcpPluginConfig.get_config_schema();
    assert schema["section"] == "mcp";
    assert "options" in schema;
    options = schema["options"];
    assert "transport" in options;
    assert "port" in options;
    assert "host" in options;
    assert "expose_grammar" in options;
    assert "enable_validate" in options;
    assert "mode" in options;
    mode_opt = options["mode"];
    assert mode_opt["default"] == "full";
}

# ── Resource Provider Tests ──
test "the resource index lists the grammar, guide and examples resources" {
    rp = ResourceProvider();
    rp.index_resources();
    uris = {r["uri"] for r in rp.list_resources()};
    missing = [
        uri
        for uri in [
            "jac://grammar/spec",
            "jac://grammar/tokens",
            "jac://guide/jac-core-cheatsheet",
            "jac://guide/jac-walker-patterns",
            "jac://examples/index"
        ]
        if uri not in uris
    ];
    assert not missing , missing;
}

test "grammar spec content" {
    rp = ResourceProvider();
    rp.index_resources();
    content = rp.read_resource("jac://grammar/spec");
    assert content;
    assert "module" in content.lower() or "::=" in content;
}

test "guide resource content" {
    rp = ResourceProvider();
    rp.index_resources();
    content = rp.read_resource("jac://guide/jac-core-cheatsheet");
    assert content;
    assert len(content) > 100;
}

test "the pitfalls guide teaches only endpoint forms and annotations the toolchain accepts" {
    import re;
    import tempfile;
    import from pathlib { Path }
    import from jaclang.compiler.driver.program { JacProgram }
    import from jaclang.compiler.driver.compile_options { CompileOptions }
    rp = ResourceProvider();
    rp.index_resources();
    content = rp.read_resource("jac://guide/pitfalls");
    blocks = re.findall(r"^```jac\n(.*?)^```", content, re.M | re.S);
    assert len(blocks) > 20;
    found: list[str] = [];
    with tempfile.TemporaryDirectory() as scratch {
        for (index, block) in enumerate(blocks) {
            if re.search(r"\b(walker|def):priv\b", block) {
                found.append(f"block {index} teaches a :priv endpoint");
            }
            source = Path(scratch) / f"block_{index}.jac";
            source.write_text(block);
            prog = JacProgram();
            prog.compile(file_path=str(source), options=CompileOptions(no_cgen=True));
            for alert in list(prog.errors_had) {
                if alert.code is not None and alert.code.code == "E1036" {
                    found.append(f"block {index}: {alert.msg}");
                }
            }
        }
    }
    assert not found , "\n".join(found);
}

test "examples index content" {
    import from pathlib { Path }
    import from tempfile { TemporaryDirectory }
    import from unittest.mock { patch }
    with TemporaryDirectory() as directory {
        checkout = Path(directory);
        (checkout / "jac" / "jaclang").mkdir(parents=True);
        (checkout / "jac" / "examples" / "chess").mkdir(parents=True);
        with patch("pathlib.Path.cwd", return_value=checkout), patch(
            "jaclang.cli.mcp.resources._github_api_get",
            side_effect=AssertionError("local examples must not require GitHub")
        ) {
            rp = ResourceProvider();
            rp.index_resources();
            content = rp.read_resource("jac://examples/index");
            assert "jac://examples/chess" in content;
        }
    }
}

test "invalid uri returns error" {
    rp = ResourceProvider();
    rp.index_resources();
    content = rp.read_resource("jac://nonexistent/resource");
    assert content.startswith("Error:");
}

test "all guide resources readable" {
    rp = ResourceProvider();
    rp.index_resources();
    resources = rp.list_resources();
    guide_resources = [
        r
        for r in resources
        if r["uri"].startswith("jac://guide/")
    ];
    assert len(guide_resources) >= 5;
    for r in guide_resources {
        content = rp.read_resource(r["uri"]);
        assert not content.startswith("Error:");
        assert len(content) > 0;
    }
}

test "example category readable" {
    rp = ResourceProvider();
    rp.index_resources();
    content = rp.read_resource("jac://examples/chess");
    if not content.startswith("Error:") {
        assert ".jac" in content.lower() or "---" in content;
    }
}

# ── Tool Provider Tests ──
test "every tool lists a name, description and input schema; the core tools are listed" {
    tools = ToolProvider().list_tools();
    unshaped = [
        t
        for t in tools
        if not ("name" in t and "description" in t and "inputSchema" in t)
    ];
    names = [t["name"] for t in tools];
    missing = [
        name
        for name in [
            "validate_jac",
            "check_syntax",
            "format_jac",
            "py_to_jac",
            "explain_error",
            "list_examples",
            "get_example",
            "search_docs",
            "get_ast",
            "lint_jac",
            "jac_to_py",
            "jac_to_js",
            "run_jac",
            "graph_visualize",
            "list_commands",
            "get_command",
            "execute_command",
            "understand_jac_and_jaseci",
            "get_resource"
        ]
        if name not in names
    ];
    assert tools and not unshaped and not missing , (unshaped, missing);
}

test "each tool call returns its result keys, or an error for bad input" {
    tp = ToolProvider();
    bad = off_spec(
        lambda (tool: str, args: any) { tp.call_tool(tool, args); },
        {
            "explain_error: unexpected token": (
                "explain_error",
                {"error_message": "unexpected token 'class'"},
                {"explanation": object, "suggestion": object}
            ),
            "explain_error: undefined name": (
                "explain_error",
                {"error_message": "name 'foo' is not defined"},
                {"explanation": object}
            ),
            "explain_error: type mismatch": (
                "explain_error",
                {"error_message": "type mismatch: expected int, got str"},
                {"explanation": object}
            ),
            "list_examples": ("list_examples", {}, {"examples": list}),
            "search_docs": ("search_docs", {"query": "walker node"}, {"results": list}),
            "get_ast": (
                "get_ast",
                {"code": _VALID_JAC},
                {"ast": object, "valid": object}
            ),
            "lint_jac": ("lint_jac", {"code": _VALID_JAC}, {"violations": list}),
            "lint_jac auto_fix": (
                "lint_jac",
                {"code": _VALID_JAC, "auto_fix": True},
                {"violations": object, "fixed_code": object, "changed": object}
            ),
            "jac_to_py": (
                "jac_to_py",
                {"code": _VALID_JAC},
                {"python_code": object, "warnings": object}
            ),
            "jac_to_js": (
                "jac_to_js",
                {"code": _CLIENT_JAC},
                {"js_code": object, "warnings": object}
            ),
            "graph_visualize": (
                "graph_visualize",
                {"code": _GRAPH_JAC},
                {"graph": str}
            ),
            # bad input is an error, not a crash
            "unknown tool": ("nonexistent_tool", {}, {"error": object}),
            "validate_jac without code": ("validate_jac", {}, {"error": object}),
            "get_ast without code": ("get_ast", {}, {"error": object}),
            "lint_jac without code": ("lint_jac", {}, {"error": object}),
            "run_jac without code": ("run_jac", {}, {"error": object}),
            "graph_visualize without code": ("graph_visualize", {}, {"error": object}),
            "get_command unknown": (
                "get_command",
                {"name": "nonexistent_cmd"},
                {"error": object}
            ),
            "get_command without name": ("get_command", {}, {"error": object})
        }
    );
    assert not bad , bad;
}

# run_jac starts a `jac` process, so broken code is an exit code or, where
# no `jac` is on PATH, an error
test "run jac invalid code" {
    tp = ToolProvider();
    result = tp.call_tool("run_jac", {"code": "this @@@ is broken"});
    assert "exit_code" in result or "error" in result;
}

test "list examples returns results when repo root is None (PyPI install)" {
    import from unittest.mock { patch }

    # Mock find_repo_root to return None, simulating a PyPI (non-editable) install,
    # and stub the GitHub API fetch so the test does not depend on live network
    # access (which is rate-limited and flaky in CI).
    fake_categories = ["chess", "jaclang_org"];
    with patch("jaclang.cli.mcp.resources.find_repo_root", return_value=None) {
        with patch(
            "jaclang.cli.mcp.resources.ResourceProvider._fetch_github_categories",
            return_value=fake_categories
        ) {
            tp = ToolProvider();
            result = tp.call_tool("list_examples", {});
        }
    }
    assert "examples" in result;
    examples = result["examples"];
    assert len(examples) > 0 , "list_examples should return results via GitHub fallback when repo root is None";
    names = [e["name"] for e in examples];
    assert "chess" in names , "Expected 'chess' in GitHub-fetched examples";
    for ex in examples {
        assert "name" in ex;
        assert "uri" in ex;
        assert ex["uri"].startswith("jac://examples/");
    }
}

# ── Compiler Bridge Tests ──
test "each compiler bridge call returns its result keys" {
    bad = off_spec(
        lambda (method: str, args: any) { getattr(CompilerBridge, method)(*args); },
        {
            "parse_snippet valid code": (
                "parse_snippet",
                [_VALID_JAC],
                {"valid": True, "errors": []}
            ),
            "parse_snippet empty code": ("parse_snippet", [""], {}),
            "format_snippet": ("format_snippet", [_VALID_JAC], {"formatted": object}),
            "py_to_jac": (
                "py_to_jac",
                ["x = 5\nprint(x)"],
                {"jac_code": object, "warnings": object}
            ),
            "lint_snippet": (
                "lint_snippet",
                [_VALID_JAC],
                {"violations": list, "changed": object}
            ),
            "lint_snippet auto_fix": (
                "lint_snippet",
                [_VALID_JAC, True],
                {"violations": object, "fixed_code": object, "changed": object}
            ),
            "jac_to_py": (
                "jac_to_py",
                [_VALID_JAC],
                {"python_code": str, "warnings": object}
            ),
            "jac_to_py broken code": (
                "jac_to_py",
                ["this @@@ is broken"],
                {"python_code": ""}
            ),
            "jac_to_js": (
                "jac_to_js",
                [_CLIENT_JAC],
                {"js_code": str, "warnings": object}
            ),
            "graph_viz_snippet dot": (
                "graph_viz_snippet",
                [_GRAPH_JAC],
                {"graph": str}
            ),
            "graph_viz_snippet mermaid": (
                "graph_viz_snippet",
                [_GRAPH_JAC, "mermaid"],
                {"graph": str}
            ),
            "create_project without a name": (
                "create_project",
                [""],
                {"success": False, "error": object}
            )
        }
    );
    assert not bad , bad;
}

test "parse invalid code" {
    result = CompilerBridge.parse_snippet("this is not valid @@@ !!!");
    assert isinstance(result, dict);
    assert result["valid"] == False;
    assert len(result["errors"]) > 0;
}

test "parse errors have correct line and col" {
    result = CompilerBridge.parse_snippet("obj Foo {\n    has x: int = 5\n}");
    assert result["valid"] == False;
    assert len(result["errors"]) > 0;
    err = result["errors"][0];
    assert err["line"] > 0 , f"Expected line > 0, got {err['line']}";
    assert err["col"] > 0 , f"Expected col > 0, got {err['col']}";
    assert "message" in err;
    assert len(err["message"]) > 0;
    assert isinstance(err["line"], int);
    assert isinstance(err["col"], int);
}

test "input size limit" {
    large_input = "x = 1;\n" * 20000;
    result = CompilerBridge.parse_snippet(large_input);
    assert result["valid"] == False;
    assert len(result["errors"]) > 0;
    assert "size" in result["errors"][0]["message"].lower();
}

test "get ast tree format" {
    result = CompilerBridge.get_ast_snippet("obj Foo { has x: int = 5; }", "tree");
    assert isinstance(result, dict);
    assert result.get("ast") is not None;
    assert result.get("valid") == True;
    assert "Foo" in result["ast"];
}

test "get ast json format" {
    result = CompilerBridge.get_ast_snippet("obj Foo { has x: int = 5; }", "json");
    assert isinstance(result, dict);
    assert result.get("ast") is not None;
    assert result.get("valid") == True;
    assert "Module" in result["ast"];
}

test "get ast invalid code" {
    result = CompilerBridge.get_ast_snippet("this is not valid @@@ !!!", "tree");
    assert isinstance(result, dict);
    assert result.get("ast") is not None;
    assert result.get("valid") == False;
    assert len(result.get("errors", [])) > 0;
}

# ── Prompt Provider Tests ──
test "every prompt lists a name, description and arguments; the core prompts are listed" {
    prompts = PromptProvider().list_prompts();
    unshaped = [
        p
        for p in prompts
        if not ("name" in p and "description" in p and "arguments" in p)
    ];
    names = [p["name"] for p in prompts];
    missing = [
        name
        for name in [
            "write_module",
            "write_impl",
            "write_walker",
            "write_node",
            "write_test",
            "write_ability",
            "debug_error",
            "fix_type_error",
            "migrate_python"
        ]
        if name not in names
    ];
    assert prompts and not unshaped and not missing , (unshaped, missing);
}

test "each prompt opens with the assistant and puts its arguments in the user message" {
    pp = PromptProvider();
    want = {
        "write_module": (
            "write_module",
            {"name": "my_module", "purpose": "manage user data"},
            "my_module"
        ),
        "write_module with impl": (
            "write_module",
            {"name": "calc", "purpose": "basic calculations", "has_impl": "true"},
            "impl"
        ),
        "write_walker": (
            "write_walker",
            {
                "name": "data_collector",
                "purpose": "collect data from graph nodes",
                "node_types": "DataNode, SummaryNode"
            },
            "data_collector"
        ),
        "debug_error": (
            "debug_error",
            {"error_output": "unexpected token", "code": "class Foo:"},
            "Jac"
        ),
        "migrate_python": (
            "migrate_python",
            {"python_code": "class Foo:\n    def __init__(self):\n        self.x = 5"},
            "class Foo"
        )
    };
    bad: dict[str, any] = {};
    for (label, row) in want.items() {
        (prompt, args, text) = row;
        msgs = pp.get_prompt(prompt, args)["messages"];
        roles = [m["role"] for m in msgs[:2]];
        if roles != ["assistant", "user"] or text not in msgs[1]["content"] {
            bad[label] = (roles, msgs[1]["content"][:200] if len(msgs) > 1 else None);
        }
    }
    assert not bad , bad;
}

test "unknown prompt returns error" {
    pp = PromptProvider();
    result = pp.get_prompt("nonexistent", {});
    assert "Unknown" in result.get("description", "") or "messages" in result;
}

# ── jac.toml Config Resolution Tests ──
#   CLI (explicit) > [mcp] in jac.toml > CLI default. The resolution
#   lives in the `mcp_cmd` command body; JacMcpServer is patched so the server
#   never actually starts -- we only capture the constructor kwargs.
glob _MCP_TOML_CFG: dict[str, any] = {
         "transport": "streamable-http",
         "port": 9000,
         "host": "0.0.0.0"
     };

"""Invoke mcp_cmd with patched config+server; return captured ctor kwargs."""
def _run_mcp_cmd(
    cfg_value: object,
    transport: str = "stdio",
    port: int = 3001,
    host: str = "127.0.0.1"
) -> dict[str, any] {
    import from unittest.mock { patch, MagicMock }
    import from jaclang.cli.commands.mcp { mcp_cmd }

    mock_jac_cfg = None;
    if cfg_value is not None {
        mock_jac_cfg = MagicMock();
        mock_jac_cfg.get_plugin_config.return_value = cfg_value;
    }
    captured: list[dict[str, any]] = [];
    def capture_ctor(**kwargs: object) -> object {
        captured.append(kwargs);
        return MagicMock();
    }
    mock_server_cls = MagicMock();
    mock_server_cls.side_effect = capture_ctor;

    with patch("jaclang.project.config.get_config", return_value=mock_jac_cfg) {
        with patch("jaclang.cli.mcp.server.JacMcpServer", mock_server_cls) {
            mcp_cmd(transport=transport, port=port, host=host);
        }
    }
    assert len(captured) == 1 , "JacMcpServer should have been instantiated once";
    return captured[0];
}

test "explicit CLI args beat jac.toml, which beats the CLI defaults" {
    # (jac.toml [mcp] section, explicit CLI args) -> (transport, port, host)
    rows = [
        (_MCP_TOML_CFG, {}, ("streamable-http", 9000, "0.0.0.0")),
        (
            _MCP_TOML_CFG,
            {"transport": "sse", "port": 8080, "host": "10.0.0.1"},
            ("sse", 8080, "10.0.0.1")
        ),
        ({}, {}, ("stdio", 3001, "127.0.0.1")),  # no [mcp] section
        (None, {}, ("stdio", 3001, "127.0.0.1"))  # no jac.toml
    ];
    got = [
        (kw["transport"], kw["port"], kw["host"])
        for kw in [_run_mcp_cmd(cfg, **cli) for (cfg, cli, _) in rows]
    ];
    assert got == [want for (_, _, want) in rows] , got;
}

test "all prompt messages use only MCP-valid roles" {
    pp = PromptProvider();
    valid_roles = ["user", "assistant"];
    for prompt in pp.list_prompts() {
        args: dict[str, any] = {};
        for arg in prompt.get("arguments", []) {
            args[arg["name"]] = "test";
        }
        result = pp.get_prompt(prompt["name"], args);
        for msg in result.get("messages", []) {
            assert msg["role"] in valid_roles , f"Prompt '{prompt[
                'name'
            ]}' has invalid MCP role '{msg[
                'role'
            ]}' — only 'user' or 'assistant' are allowed";
        }
    }
}

test "all prompts render into well-formed MCP messages through the engine" {
    import from jaclang.cli.mcp.protocol { build_engine }
    engine = build_engine();
    listed = engine.handle_message(
        {"jsonrpc": "2.0", "id": 1, "method": "prompts/list"}
    )["result"]["prompts"];
    for prompt in listed {
        args: dict[str, any] = {};
        for arg in prompt.get("arguments", []) {
            args[arg["name"]] = "test";
        }
        resp = engine.handle_message(
            {
                "jsonrpc": "2.0",
                "id": 2,
                "method": "prompts/get",
                "params": {"name": prompt["name"], "arguments": args}
            }
        );
        for msg in resp["result"]["messages"] {
            assert msg["role"] in ["user", "assistant"] , f"prompt '{prompt[
                'name'
            ]}' produced invalid MCP role '{msg['role']}'";
            assert msg["content"]["type"] == "text";
            assert isinstance(msg["content"]["text"], str);
        }
    }
}

# ── Knowledge Map Coverage ──
"""Every guide URI the knowledge map advertises must actually resolve."""
test "knowledge map guide URIs all resolve" {
    rp = ResourceProvider();
    rp.index_resources();
    km = rp.read_resource("jac://guide/understand");
    import re;
    refs = set(re.findall(r"jac://guide/[a-z0-9-]+", km));
    # The curated content guides + every guide_store skill should be present.
    uris = {r["uri"] for r in rp.list_resources()};
    missing = [
        u
        for u in sorted(refs)
        if u not in uris
    ];
    assert len(missing) == 0 , f"Knowledge map references unknown guides: {missing}";
}

# ── Compiler Bridge — New Tool Tests ──
glob _VALID_JAC = "obj Foo { has x: int = 5; }",
     _GRAPH_JAC = "node A { has val: int = 1; }\nwith entry { a = A(val=1); root ++> a; }",
     _CLIENT_JAC = "def:pub greet(name: str) -> str { return name; }";

test "run snippet prints hello" {
    result = CompilerBridge.run_snippet("with entry { print(\"hello\"); }");
    assert "stdout" in result;
    assert "exit_code" in result;
    assert result["exit_code"] == 0 , result;
    assert "hello" in result["stdout"];
}

test "run snippet invalid code fails" {
    result = CompilerBridge.run_snippet("this @@@ is broken");
    assert "exit_code" in result;
    assert result["exit_code"] != 0;
}

test "run snippet runaway loop is killed by timeout" {
    import time;
    # A genuinely non-terminating snippet. The old in-process thread runner
    # could never stop this; the subprocess worker must kill it via its
    # process group and return the timeout error promptly.
    start = time.time();
    result = CompilerBridge.run_snippet(
        "with entry { while True { print(\"x\"); } }", timeout=2
    );
    elapsed = time.time() - start;
    assert "exit_code" in result;
    assert result["exit_code"] != 0;
    assert "timed out" in result["error"];
    # Allow slack for process spawn/teardown, but it must not run forever.
    assert elapsed < 10;
}

test "run snippet large output is truncated" {
    # A snippet that would produce ~5 MB of output if uncapped (200 000 lines
    # × 26 chars). The returned stdout must be bounded by MAX_OUTPUT_SIZE and
    # carry the truncation marker.
    import from jaclang.cli.mcp.compiler_bridge {
        MAX_OUTPUT_SIZE,
        OUTPUT_TRUNCATION_MARKER
    }
    result = CompilerBridge.run_snippet(
        "with entry { for i in range(200000) { print(\"0123456789012345678901234\"); } }"
    );
    assert "stdout" in result;
    assert len(result["stdout"]) <= MAX_OUTPUT_SIZE + len(OUTPUT_TRUNCATION_MARKER);
    assert "truncated" in result["stdout"];
}

test "run snippet output exactly at cap has no truncation marker" {
    # Output that is exactly MAX_OUTPUT_SIZE bytes must not be falsely marked as
    # truncated -- _cap_read reads one extra byte to confirm overflow.
    import from jaclang.cli.mcp.compiler_bridge {
        MAX_OUTPUT_SIZE,
        OUTPUT_TRUNCATION_MARKER
    }
    # Produce exactly MAX_OUTPUT_SIZE bytes. Each `print` of 24 chars emits 25
    # bytes (24 + newline), so the iteration count is derived from the cap
    # rather than hardcoded, keeping the test correct if MAX_OUTPUT_SIZE changes.
    iterations = MAX_OUTPUT_SIZE // 25;
    snippet = f"with entry {{ for i in range({iterations}) {{ print(\"000000000000000000000000\"); }} }}";
    result = CompilerBridge.run_snippet(snippet);
    assert "stdout" in result;
    assert len(result["stdout"]) == MAX_OUTPUT_SIZE;
    assert OUTPUT_TRUNCATION_MARKER not in result["stdout"];
    assert "truncated" not in result["stdout"];
}

test "run snippet output one byte over cap is truncated" {
    # One byte beyond the cap must trigger the marker.
    import from jaclang.cli.mcp.compiler_bridge {
        MAX_OUTPUT_SIZE,
        OUTPUT_TRUNCATION_MARKER
    }
    # 4097 iterations × 25 bytes = 102425 bytes > 102400.
    snippet = "with entry { for i in range(4097) { print(\"000000000000000000000000\"); } }";
    result = CompilerBridge.run_snippet(snippet);
    assert "stdout" in result;
    assert "truncated" in result["stdout"];
    assert len(result["stdout"]) <= MAX_OUTPUT_SIZE + len(OUTPUT_TRUNCATION_MARKER);
}

test "run snippet large stderr is truncated" {
    import from jaclang.cli.mcp.compiler_bridge {
        MAX_OUTPUT_SIZE,
        OUTPUT_TRUNCATION_MARKER
    }
    # Write to stderr via sys.stderr.write.
    snippet = "import sys; with entry { for i in range(200000) { sys.stderr.write(\"0123456789012345678901234\\n\"); } }";
    result = CompilerBridge.run_snippet(snippet);
    assert "stderr" in result;
    assert len(result["stderr"]) <= MAX_OUTPUT_SIZE + len(OUTPUT_TRUNCATION_MARKER);
    assert "truncated" in result["stderr"];
}

test "list templates has cli" {
    result = CompilerBridge.list_templates();
    assert "templates" in result;
    assert len(result["templates"]) > 0;
    names = [t["name"] for t in result["templates"]];
    assert "cli" in names;
    for t in result["templates"] {
        assert "name" in t;
        assert "description" in t;
    }
}

test "create project default template" {
    import tempfile;
    tmpdir = tempfile.mkdtemp();
    result = CompilerBridge.create_project("myapp", directory=tmpdir);
    assert "success" in result;
    assert "project_path" in result;
    assert "files_created" in result;
    if result["success"] {
        assert len(result["files_created"]) > 0;
        assert any("main.jac" in f for f in result["files_created"]);
    }
}

# ── Tool Provider — New Tool Tests ──
test "run jac prints output" {
    tp = ToolProvider();
    result = tp.call_tool(
        "run_jac", {"code": "with entry { print(\"hello world\"); }"}
    );
    assert "stdout" in result;
    assert "exit_code" in result;
    assert result["exit_code"] == 0 , result;
    assert "hello world" in result["stdout"];
}

test "get command returns full args" {
    tp = ToolProvider();
    result = tp.call_tool("get_command", {"name": "run"});
    assert "name" in result;
    assert result["name"] == "run";
    assert "args" in result;
    assert isinstance(result["args"], list);
    assert len(result["args"]) > 0;
}

test "understand returns knowledge map with key sections and guide URIs" {
    tp = ToolProvider();
    result = tp.call_tool("understand_jac_and_jaseci", {});
    assert "knowledge_map" in result;
    km = result["knowledge_map"];
    assert "Language Syntax" in km
        and "Object-Spatial Programming" in km
        and "Full-Stack Development" in km;
    assert "jac://guide/pitfalls" in km and "jac://guide/jac-walker-patterns" in km;
    assert "jac://docs/" not in km;
}

test "get resource fetches valid URIs and rejects invalid ones" {
    tp = ToolProvider();
    pitfalls = tp.call_tool("get_resource", {"uri": "jac://guide/pitfalls"});
    assert "content" in pitfalls and "WRONG" in pitfalls["content"];
    wp = tp.call_tool("get_resource", {"uri": "jac://guide/jac-walker-patterns"});
    assert "content" in wp and wp["uri"] == "jac://guide/jac-walker-patterns";
    bad = tp.call_tool("get_resource", {"uri": "jac://nonexistent/fake"});
    assert "error" in bad;
    empty = tp.call_tool("get_resource", {});
    assert "error" in empty;
}

# ── Mode Tests ──
test "valid modes and default" {
    assert VALID_MODES == ["lite", "standard", "full"];
    assert DEFAULT_MODE == "full";
}

test "get_mcp_mode defaults to full when unset" {
    set_mcp_mode("");
    assert get_mcp_mode() == "full";
}

test "set_mcp_mode writes into the plugin config" {
    for m in ["lite", "standard", "full"] {
        set_mcp_mode(m);
        assert get_mcp_mode() == m;
    }
    set_mcp_mode("");
}

test "get_mcp_mode falls back on invalid value" {
    set_mcp_mode("bogus");
    assert get_mcp_mode() == DEFAULT_MODE;
    set_mcp_mode("");
}

test "disabled sets are empty for every mode (placeholder)" {
    for m in VALID_MODES {
        assert disabled_tools_for_mode(m) == set();
        assert disabled_prompts_for_mode(m) == set();
    }
}

test "list_tools returns same surface in every mode" {
    set_mcp_mode("");
    tp = ToolProvider();
    baseline = [t["name"] for t in tp.list_tools()];
    for m in VALID_MODES {
        set_mcp_mode(m);
        mode_tools = [t["name"] for t in tp.list_tools()];
        assert mode_tools == baseline , f"mode `{m}` surface diverged from baseline";
    }
    set_mcp_mode("");
}

test "list_prompts returns same surface in every mode" {
    set_mcp_mode("");
    pp = PromptProvider();
    baseline = [p["name"] for p in pp.list_prompts()];
    for m in VALID_MODES {
        set_mcp_mode(m);
        mode_prompts = [p["name"] for p in pp.list_prompts()];
        assert mode_prompts == baseline , f"mode `{m}` prompt surface diverged from baseline";
    }
    set_mcp_mode("");
}
