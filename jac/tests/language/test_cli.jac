"""Test Jac cli module."""

import from jaclang.compiler.backends.py.codegen_shim { generated_python }
import io;
import inspect;
import json;
import os;
import re;
import shutil;
import subprocess;
import sys;
import tempfile;
import traceback;
import from pathlib { Path }
import from tests.support { jac_command, compiler_python_command, JAC_ROOT }
import jaclang;
import from jaclang.cli.commands {
    analysis,
    cli_helpers,
    execution,
    project,
    tools,
    transform
}
import from jaclang.cli.commands { config as config_cmd }
import from jaclang.compiler.frontend.diagnostic_utils { resolve_diagnostic_tokens }
import from jaclang.compiler.tools.jac_formatter_pass { unparse_module }
import from jaclang.project.config { set_config }
import from jaclang.runtime.builtin { printgraph }
import from jaclang.testing.test_runner { _build_selector }

glob FIXTURES = os.path.join(JAC_ROOT, "tests", "language", "fixtures"),
     _template_state = {"initialized": False},
     _CONFIG_TOML = (
         '[project]\nname = "test-project"\nversion = "1.0.0"\n'
         'description = "A test project"\n\n'
         '[run]\ncache = false\n\n[build]\ntypecheck = true\n\n[test]\nverbose = true\n'
     );

def fixture_path(filename: str) -> str {
    return os.path.join(FIXTURES, filename);
}

def _assert_error_pretty_found(needle: str, haystack: str) {
    for line in [
        line.strip()
        for line in needle.splitlines()
        if line.strip()
    ] {
        assert line in haystack , f"Expected line not found in:\n{haystack}";
    }
}

"""Run jac check and return file count."""
def _run_jac_check(test_dir: str, ignore_pattern: (list[any] | None) = None) -> int {
    captured_stdout = io.StringIO();
    captured_stderr = io.StringIO();
    old_stdout = sys.stdout;
    old_stderr = sys.stderr;
    sys.stdout = captured_stdout;
    sys.stderr = captured_stderr;

    try {
        analysis.check([test_dir], ignore=ignore_pattern or []);
        stdout = captured_stdout.getvalue();
        stderr = captured_stderr.getvalue();
    } finally {
        sys.stdout = old_stdout;
        sys.stderr = old_stderr;
    }

    combined = stdout + stderr;
    # New format: "=== N passed in X.XXs ==="
    match_result = re.search(r"(\d+) passed", combined);
    return int(match_result.group(1)) if match_result else 0;
}

"""Set up output capture and return (stdout_capture, stderr_capture, old_stdout, old_stderr)."""
def _capture_output -> tuple[any, ...] {
    captured_stdout = io.StringIO();
    captured_stderr = io.StringIO();
    old_stdout = sys.stdout;
    old_stderr = sys.stderr;
    sys.stdout = captured_stdout;
    sys.stderr = captured_stderr;
    return (captured_stdout, captured_stderr, old_stdout, old_stderr);
}

"""Restore original stdout/stderr."""
def _restore_output(old_stdout: object, old_stderr: object) {
    sys.stdout = old_stdout;
    sys.stderr = old_stderr;
}

"""Reset the global config cache to force rediscovery."""
def _reset_config {
    import from jaclang.project { config as config_module }
    config_module._config = None;
}

"""Ensure template registry is initialized once."""
def _ensure_template_registry {
    initialized = _template_state.get("initialized", False);
    if not initialized {
        import from jaclang.project.template_registry { initialize_template_registry }
        initialize_template_registry();
        _template_state["initialized"] = True;
    }
}


"""Run a command in-process with fresh config and no stale compiler errors, and
return its exit code and output. An exception sets `raised` and prints its
traceback into the output, as the CLI would."""
def _capture(fn: any, args: list[any], kwargs: dict[str, any]) -> dict[str, any] {
    import from jaclang.runtime.runtime { JacRuntime }
    program: any = JacRuntime.program;
    program.errors_had.clear();
    program.warnings_had.clear();
    set_config(None);
    _reset_config();
    (out, err, old_out, old_err) = _capture_output();
    view: dict[str, any] = {"rc": None, "raised": False};
    try {
        view["rc"] = fn(*args, **kwargs);
    } except Exception {
        view["raised"] = True;
        traceback.print_exc(file=out);
    } finally {
        _restore_output(old_out, old_err);
        set_config(None);
        _reset_config();
    }
    view["out"] = out.getvalue();
    view["err"] = err.getvalue();
    return view;
}

"""Every expectation the view misses. `out`, `err` and `has` list texts that must
appear in stdout, stderr or either (a tuple accepts any one of its texts), or
give the whole stream as one string; `lacks`
lists texts that must appear in neither; `lines` pairs a stdout line number with
text that line must contain. Any other key must equal the view's value, and a
view that records `raised` must not have raised unless `want` says it may."""
def _wrong(view: dict[str, any], want: dict[str, any]) -> dict[str, any] {
    both = view.get("out", "") + view.get("err", "");
    streams = {"out": view.get("out", ""), "err": view.get("err", ""), "has": both};
    off: dict[str, any] = {};
    if "raised" in view and "raised" not in want {
        want = {"raised": False} | want;
    }
    for (key, expected) in want.items() {
        if key in streams and isinstance(expected, str) {
            if streams[key] != expected {
                off[key] = streams[key];
            }
        } elif key in streams {
            missing = [
                t
                for t in expected
                if not any(
                    [s in streams[key] for s in (t if isinstance(t, tuple) else (t, ))]
                )
            ];
            if missing {
                off[key] = missing;
            }
        } elif key == "lacks" {
            found = [
                t
                for t in expected
                if t in both
            ];
            if found {
                off[key] = found;
            }
        } elif key == "lines" {
            lines = view.get("out", "").split("\n");
            if any([i >= len(lines) or t not in lines[i] for (i, t) in expected]) {
                off[key] = lines[:len(expected)];
            }
        } elif view.get(key, "<missing>") != expected {
            off[key] = view.get(key, "<missing>");
        }
    }
    if off {
        off["output"] = both[-1500:];
    }
    return off;
}

def _lib_toml(name: str) -> str {
    return '[project]\nname = "'
        + name
        + '"\nversion = "0.1.0"\ndescription = ""\nentry-point = "main"\n';
}

"""Each command, run in-process on a fixture, returns its exit code and prints
what it should. `raised` is True only where the fixture's entry raises."""
test "commands on fixtures return their exit code and print their output" {
    hello = fixture_path("hello.jac");
    keyword_err = os.path.join(
        JAC_ROOT, "tests", "compiler", "fixtures", "new_keyword_err.jac"
    );
    keyword_msg = "`new(target, ...args)`";
    err2 = fixture_path("err2.jac");
    syntax_err = fixture_path("test_syntax_err.jac");
    warnings_only = fixture_path("warnings_only.jac");
    e1030 = fixture_path("check_disable_error_code_e1030.jac");
    unknown_codes = "Ignoring unknown diagnostic codes in --disable-error-code";
    cfg_graph = (
        "digraph G {\n"
        + '  0 [label="BB0\\ndef still_there\\nprint ( \\"im still here\\" ) ;", shape=box];\n'
        + '  1 [label="BB1\\n\\"Hello World!\\" |> print ;", shape=box];\n'
        + "}\n\n"
    );
    rows: list[any] = [
        # jac run on Jac files
        ("run", execution.run, [hello], {}, {"rc": 0, "out": ["Hello World!"]}),
        # Errors print, without raw ANSI codes, and fail the run; diagnostics="none"
        # hides them and passes.
        (
            "run with errors",
            execution.run,
            [keyword_err],
            {},
            {"rc": 1, "has": [keyword_msg], "lacks": ["\x1b["]}
        ),
        (
            "run with errors, diagnostics all",
            execution.run,
            [keyword_err],
            {"diagnostics": "all"},
            {"rc": 1, "has": [keyword_msg]}
        ),
        (
            "run with errors, diagnostics none",
            execution.run,
            [keyword_err],
            {"diagnostics": "none"},
            {"rc": 0, "lacks": [keyword_msg]}
        ),
        ("run syntax error", execution.run, [err2], {}, {"rc": 1, "err": ["Error"]}),
        (
            "run syntax error with an entry",
            execution.run,
            [err2],
            {"entry_name": "speak", "args": []},
            {"raised": True, "has": ["BuildFailed", "error[E0034]"]}
        ),
        (
            "run runtime error",
            execution.run,
            [fixture_path("err_runtime.jac")],
            {},
            {
                "rc": 1,
                "has": [
                    "Error: list index out of range",
                    "    print(some_list[invalid_index]);",
                    "          ^^^^^^^^^^^^^^^^^^^^^^^^",
                    "  at bar() ",
                    "  at foo() ",
                    "  at <module> ",
                    "... [internal runtime calls]"
                ],
                "lacks": [
                    "meta_importer.py",
                    "runtime.py",
                    "/jaclang/vendor/",
                    "pluggy",
                    "_multicall",
                    "_hookexec"
                ]
            }
        ),
        # The traceback points into the impl annex that holds the failing body.
        (
            "run impl error",
            execution.run,
            [fixture_path("err.jac")],
            {"entry_name": "speak", "args": []},
            {"raised": True, "has": [f'"{fixture_path("err.impl.jac")}", line 2']}
        ),
        (
            "run import error",
            execution.run,
            [fixture_path("import_error_traceback.jac")],
            {},
            {
                "rc": 1,
                "err": [
                    "Error",
                    ("No module named", "ImportError", "ModuleNotFoundError"),
                    "import from jac_nonexistent_module",
                    "import_error_traceback.jac",
                    (":7", "line 7")
                ]
            }
        ),
        # Unterminated JSX fails instead of hanging; a bare `<` in JSX text is text.
        (
            "run unterminated jsx",
            execution.run,
            [fixture_path("jsx_unterminated_hang.jac")],
            {},
            {"rc": 1, "err": ["Error"]}
        ),
        (
            "run bare < in jsx",
            execution.run,
            [fixture_path("jsx_bare_lt_in_content.jac")],
            {},
            {"rc": 0}
        ),
        # jac run on Python files
        (
            "run .py",
            execution.run,
            [fixture_path("python_run_test.py")],
            {},
            {
                "rc": 0,
                "out": [
                    "Hello from Python!",
                    "This is a test Python file.",
                    "Result: 42",
                    "Python execution completed.",
                    "10"
                ]
            }
        ),
        (
            "run .py without inherited future flags",
            execution.run,
            [fixture_path("py_entry_future_flags.py")],
            {},
            {"rc": 0, "out": ["py entry future flags clean"]}
        ),
        (
            "run .py f-strings",
            execution.run,
            [fixture_path("pyfunc_fstr.py")],
            {},
            {
                "rc": 0,
                "out": [
                    "Hello Peter",
                    "Hello Peter Peter",
                    "Peter squared is Peter Peter",
                    "PETER!  wrong poem",
                    "Hello Peter , yoo mother is Mary. Myself, I am Peter.",
                    "Left aligned: Apple | Price: 1.23"
                ]
            }
        ),
        (
            "run .py format calls",
            execution.run,
            [fixture_path("pyfunc_fmt.py")],
            {},
            {
                "rc": 0,
                "out": [
                    "One",
                    "Two",
                    "Three",
                    "baz",
                    "Processing...",
                    "Four",
                    "The End."
                ]
            }
        ),
        (
            "run .py keyword escapes",
            execution.run,
            [fixture_path("pyfunc_kwesc.py")],
            {},
            {
                "rc": 0,
                "lines": [
                    (0, "89"),
                    (1, "(13, (), {'a': 1, 'b': 2})"),
                    (2, "Functions: [{'name': 'replace_lines'"),
                    (3, "Dict: 90")
                ]
            }
        ),
        (
            "run py_run.py",
            execution.run,
            [fixture_path("py_run.py")],
            {},
            {"rc": 0, "out": ["Hello, World!", "Sum: 8"]}
        ),
        (
            "run .py bugs",
            execution.run,
            [fixture_path("jac_run_py_bugs.py")],
            {},
            {
                "rc": 0,
                "out": [
                    "Hello, my name is Alice and I am 30 years old.",
                    "MyModule initialized!"
                ]
            }
        ),
        # jac test
        (
            "test reports the failing line",
            analysis.`test,
            [],
            {"paths": [fixture_path("baddy.jac")]},
            {"out": ["baddy.test.jac:2"]}
        ),
        (
            "test --maxfail 2",
            analysis.`test,
            [],
            {"paths": [fixture_path("run_test.jac")], "maxfail": 2},
            {"out": ["2 failed", "run_test.jac"]}
        ),
        # A compound-codespace file collects and runs both its blocks (#7150).
        (
            "test native codespace file",
            analysis.`test,
            [],
            {"paths": [fixture_path("native_run_test.jac")], "maxfail": 2},
            {
                "out": ["native_run_test.jac", "1 failed", "1 passed"],
                "lacks": ["no tests ran"]
            }
        ),
        # A collected file that fails to import is an error, never a silent pass.
        (
            "test broken import",
            analysis.`test,
            [],
            {"paths": [fixture_path("native_broken_import_test.jac")]},
            {"rc": 1, "out": ["this_module_does_not_exist_7150"], "lacks": ["passed"]}
        ),
        (
            "test by name",
            analysis.`test,
            [],
            {
                "paths": [fixture_path("jactest_main.jac")],
                "test_name": "from 2 to 10",
                "verbose": True
            },
            {"out": ["1 passed", "from 2 to 10"], "lacks": ["first two"]}
        ),
        # jac check
        (
            "check",
            analysis.check,
            [[fixture_path("del_clean.jac")]],
            {},
            {"out": ["passed"]}
        ),
        ("check syntax error", analysis.check, [[err2]], {}, {"rc": 1}),
        (
            "check a non-Jac file",
            analysis.check,
            [["/nonexistent.txt"]],
            {},
            {"rc": 1, "err": ["is not a .jac file"]}
        ),
        # Warnings alone pass, under WARNINGS rather than FAILURES.
        (
            "check warnings only",
            analysis.check,
            [[warnings_only]],
            {},
            {
                "rc": 0,
                "has": [
                    "WARNINGS",
                    "defined but never used",
                    "ok",
                    "warnings_only.jac"
                ],
                "lacks": ["FAILURES"]
            }
        ),
        # A passing file never shows up under failed files next to a failing one.
        (
            "check failing and warning files",
            analysis.check,
            [[syntax_err, warnings_only]],
            {},
            {
                "rc": 1,
                "has": [
                    "FAILURES",
                    "WARNINGS",
                    "failed files",
                    "test_syntax_err.jac - "
                ],
                "lacks": ["warnings_only.jac - "]
            }
        ),
        (
            "check --nowarn",
            analysis.check,
            [[warnings_only]],
            {"nowarn": True},
            {"rc": 0, "has": ["ok"], "lacks": ["defined but never used"]}
        ),
        # A file inside the jaclang package still reports its own errors.
        (
            "check a jaclang-internal file",
            analysis.check,
            [
                [
                    os.path.join(
                        JAC_ROOT,
                        "jaclang",
                        "compiler",
                        "tests",
                        "fixtures",
                        "always_type_error.jac"
                    )
                ]
            ],
            {},
            {"rc": 1, "has": [("failed", "FAILED", "Failed")]}
        ),
        ("check E1030 fixture", analysis.check, [[e1030]], {}, {"rc": 1}),
        (
            "check --disable-error-code E1030",
            analysis.check,
            [[e1030]],
            {"disable_error_code": ["E1030"]},
            {"rc": 0, "lacks": ["FAILED"]}
        ),
        (
            "check --disable-error-code E1030,E9999",
            analysis.check,
            [[e1030]],
            {"disable_error_code": ["E1030,E9999"]},
            {"rc": 0, "has": [unknown_codes], "lacks": ["FAILED"]}
        ),
        (
            "check --disable-error-code E9999 E1030",
            analysis.check,
            [[e1030]],
            {"disable_error_code": ["E9999", "E1030"]},
            {"has": [unknown_codes, "E9999"]}
        ),
        # jac format on a file that does not parse
        (
            "format syntax error",
            analysis.format,
            [[syntax_err]],
            {},
            {
                "rc": 1,
                "has": ["FAILURES", "test_syntax_err.jac", "failed files", "error"],
                "err": ["test_syntax_err.jac"]
            }
        ),
        # tools
        ("ir ast", tools.tool, ["ir", ["ast", hello]], {}, {"out": ["+-- Token"]}),
        (
            "ir ast graph",
            tools.tool,
            ["ir", ["ast.", hello]],
            {},
            {"out": ['label="MultiString"']}
        ),
        ("ir cfg graph", tools.tool, ["ir", ["cfg.", hello]], {}, {"out": cfg_graph}),
        (
            "unknown tool",
            tools.tool,
            ["nonexistent_tool"],
            {},
            {"rc": 1, "err": ["not found"]}
        ),
        (
            "dot",
            tools.dot,
            [
                os.path.join(
                    JAC_ROOT,
                    "tests",
                    "compiler",
                    "fixtures",
                    "micro",
                    "simple_walk.jac"
                )
            ],
            {},
            {"out": [">>> Graph content saved to", "simple_walk.dot\n"]}
        ),
        ("grammar", analysis.grammar, [], {}, {"rc": 0, "out": ["::=", "module"]}),
        # py2jac and jac2py
        (
            "py2jac",
            transform.py2jac,
            [fixture_path("pyfunc.py")],
            {},
            {
                "out": [
                    "def my_print(x: object) -> None",
                    "class MyClass {",
                    '"""Print function."""'
                ]
            }
        ),
        # #6928: a `\` line continuation must not leak into the Jac and empty it.
        (
            "py2jac line continuation",
            transform.py2jac,
            [fixture_path("py2jac_line_continuation.py")],
            {},
            {"rc": 0, "out": ['"hello " "world"'], "lacks": ["\\\n"]}
        ),
        (
            "jac2py lambda annotations",
            transform.jac2py,
            [fixture_path("lambda_arg_annotation.jac")],
            {},
            {
                "out": [
                    "x = lambda a, b: b + a",
                    "y = lambda: 567",
                    "f = lambda x: 'even' if x % 2 == 0 else 'odd'"
                ]
            }
        ),
        (
            "jac2py lambda self",
            transform.jac2py,
            [fixture_path("lambda_self.jac")],
            {},
            {
                "out": [
                    "def travel(self, here: City) -> None:",
                    "def foo(a: int) -> None:",
                    "x = lambda a, b: b + a",
                    "def visit_city(self, c: City) -> None:",
                    "sorted(users, key=lambda x: x['email'], reverse=True)"
                ]
            }
        )
    ];
    wrong: dict[str, any] = {};
    try {
        for (label, fn, args, kwargs, want) in rows {
            off = _wrong(_capture(fn, args, kwargs), want);
            if off {
                wrong[label] = off;
            }
        }
    } finally {
        if os.path.exists("simple_walk.dot") {
            os.remove("simple_walk.dot");
        }
    }
    assert not wrong , wrong;
}

test "proc_file strips compound codespace suffixes to bare module stem" {
    # Issue #6696: `jac run`/`jac run --serve` failed on `.sv.jac` / `.jac`
    # entries because proc_file stripped only the trailing `.jac`, leaving
    # e.g. `main.sv`, which the meta-importer misread as the package `main.sv`
    # ("No module named 'main.sv'"). Every compound codespace suffix must
    # collapse to the bare stem so the meta-importer can resolve it.
    cases = [
        ("proj/main.jac", "main"),
        ("proj/main.jac", "main"),
        ("proj/main.jac", "main"),
        ("proj/server.py", "server"),

    ];
    for (filename, expected) in cases {
        (base, mod, mach) = cli_helpers.proc_file(filename);
        try {
            assert mod == expected , (
                f"proc_file({filename!r}) -> module {mod!r}, expected {expected!r}"
            );
        } finally {
            mach.close();
        }
    }
}

test "jac run with no filename and no resolvable entry errors cleanly" {
    # `jac run` with no file is now project-aware: it climbs to the nearest
    # jac.toml and dispatches on the project kind. JAC_ROOT's project declares
    # no entry-point, so this must fail with a clear message (not a crash).
    env: dict[str, str] = dict(os.environ);
    env["PYTHONPATH"] = JAC_ROOT;
    result = subprocess.run(
        jac_command("run"),
        cwd=JAC_ROOT,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        env=env,
    );
    combined = result.stdout + result.stderr;
    assert result.returncode != 0 , (
        f"Expected non-zero exit for bare jac run; got:\n{combined}"
    );
    assert ("entry-point" in combined) or ("jac.toml" in combined) , (
        f"Expected a project-aware run error; got:\n{combined}"
    );
    assert "NoneType" not in combined , (
        f"Should not crash with TypeError; got:\n{combined}"
    );
}

test "param name diff is an error" {
    import from jaclang.compiler.driver.program { JacProgram }
    prog = JacProgram();
    prog.compile(fixture_path("decl_defn_param_name.jac"), no_cgen=True);
    err_msgs = [str(e) for e in prog.errors_had];
    assert any(
        "'some_long_paramenter_name'" in m and "'short_name'" in m for m in err_msgs
    ) , (f"Expected param name mismatch error for method1, got: {err_msgs}");
    assert any("'param1'" in m and "'p1'" in m for m in err_msgs) , (
        f"Expected param name mismatch error for method2 param1, got: {err_msgs}"
    );
    assert any("'param2'" in m and "'p2'" in m for m in err_msgs) , (
        f"Expected param name mismatch error for method2 param2, got: {err_msgs}"
    );
    assert not any("Parameter name mismatch" in str(w) for w in prog.warnings_had);
}

test "directory discovery skips impl annexes and dedupes test annexes" {
    # Collection rules, asserted against the runner's discovery directly, on a
    # tree built for the purpose. The end-to-end CLI path for the same rules
    # lives in tests/cli/test_test_discovery.jac.
    import from jaclang.testing.test_runner { discover }
    tree_root = tempfile.mkdtemp();
    try {
        Path(os.path.join(tree_root, "widget.jac")).write_text("def area -> int;\n");
        Path(os.path.join(tree_root, "widget.impl.jac")).write_text(
            "impl area -> int {\n    return 4;\n}\n"
        );
        Path(os.path.join(tree_root, "widget.test.jac")).write_text(
            'test "widget area" {\n    assert area() == 4;\n}\n'
        );
        Path(os.path.join(tree_root, "plain_suite.jac")).write_text(
            'test "plain" {\n    assert True;\n}\n'
        );
        os.makedirs(os.path.join(tree_root, "fixtures"));
        trap = os.path.join(tree_root, "fixtures", "input.jac");
        Path(trap).write_text('test "never collected" {\n    assert False;\n}\n');

        names = [os.path.basename(f) for f in discover(directory=tree_root).files];
        # An impl annex is never a suite.
        assert "widget.impl.jac" not in names;
        # A .test.jac annex resolves to its base module, so the pair collects
        # once, reported under the base rather than the annex.
        assert "widget.test.jac" not in names;
        assert "widget.jac" in names;
        # Every .jac under a declared [test] tree_root is a suite (#7151), even one
        # whose name follows no test-naming convention.
        assert "plain_suite.jac" in names;
        # A fixtures/ input is a test input, not a suite.
        assert "input.jac" not in names;

        # ... but naming a fixtures/ file directly still collects it.
        explicit = [os.path.basename(f) for f in discover(paths=[trap]).files];
        assert explicit == ["input.jac"];
    } finally {
        shutil.rmtree(tree_root, ignore_errors=True);
    }
}

glob _EXTRAS_JAC_TOML = (
         '[project]\nname = "mypkg"\nversion = "0.1.0"\n\n'
         '[dependencies]\n\n'
         '[optional-dependencies.data]\npymongo = ">=4.0,<5.0"\nredis = ">=7.0,<8.0"\n\n'
         '[optional-dependencies.monitoring]\nprometheus-client = ">=0.21.0,<1.0.0"\n\n'
         '[optional-dependencies.all]\n"mypkg[data,monitoring]" = "*"\n'
     );

"""Commands that need a real `jac` process, each run in a temp dir holding its
`files` (`{tmp}` in an argument is that dir) unless the row names another cwd.
`changed` lists the files the command rewrote."""
test "jac commands in their own process" {
    brackets = (
        "node Todo { has title: str; }\n"
        "with entry {\n"
        "    t: Todo = Todo(title=\"x\");\n"
        "    todos: list[Todo] = [];\n"
        "    todos = todos + [t];\n"
        "    ancestors = [root-->];\n"
        "}\n"
    );
    rows: list[any] = [
        (
            "implicit run takes flags before the file",
            {},
            ["jac", "--no-cache", fixture_path("hello.jac")],
            "",
            {"rc": 0, "out": ["Hello World!"]}
        ),
        # -e takes several paths, and can be repeated.
        (
            "install -e, space-separated and repeated",
            {
                "jac.toml": _lib_toml("host"),
                "pkg-a/jac.toml": _lib_toml("pkg-a"),
                "pkg-b/jac.toml": _lib_toml("pkg-b"),
                "pkg-c/jac.toml": _lib_toml("pkg-c")
            },
            [
                "jac",
                "install",
                "-e",
                "{tmp}/pkg-a",
                "{tmp}/pkg-b",
                "-e",
                "{tmp}/pkg-c",
                "--dry-run"
            ],
            "",
            {"rc": 0, "has": ["pkg-a", "pkg-b", "pkg-c"]}
        ),
        (
            "install a package outside a project",
            {},
            ["jac", "install", "numpy", "--dry-run"],
            "",
            {"rc": 1, "has": ["No jac.toml found"]}
        ),
        (
            "install --extras with an unknown group",
            {"jac.toml": _EXTRAS_JAC_TOML},
            ["jac", "install", "--extras", "doesnotexist"],
            "",
            {"rc": 1, "has": ["doesnotexist", "Available:"]}
        ),
        (
            "install --extras with two groups",
            {"jac.toml": _EXTRAS_JAC_TOML},
            ["jac", "install", "--extras", "data", "monitoring"],
            "",
            {"has": ["Extras: data, monitoring"]}
        ),
        (
            "install --extras all",
            {"jac.toml": _EXTRAS_JAC_TOML},
            ["jac", "install", "--extras", "all"],
            "",
            {"has": ["Extras: all"]}
        ),
        # A jaclang package in the cwd must not replace the selected compiler.
        (
            "--version next to another jaclang",
            {
                "jaclang/__init__.py": "raise RuntimeError('selected the cwd compiler')\n"
            },
            jac_command("--version"),
            "",
            {"rc": 0, "out": ["jac "]}
        ),
        # The walk prunes .jac and __pycache__, so their failing tests never run.
        (
            "test -d skips hidden and pycache dirs",
            {
                "good_test.jac": 'test "good_one" {\n    assert True;\n}\n',
                ".jac/skip_test.jac": 'test "pruned_cache" {\n    assert False;\n}\n',
                "__pycache__/skip_test.jac": 'test "pruned_pyc" {\n    assert False;\n}\n'
            },
            ["jac", "test", "-d", "{tmp}", "-v"],
            "",
            {
                "rc": 0,
                "has": ["good_test.jac", "1 passed"],
                "lacks": ["skip_test.jac", "FAILED"]
            }
        ),
        # --maxfail counts across the whole run, not per file.
        (
            "test --maxfail across files",
            {},
            [
                "jac",
                "test",
                "maxfail_run_test.jac",
                "run_test.jac",
                "native_run_test.jac",
                "-m",
                "4"
            ],
            FIXTURES,
            {"rc": 1, "has": ["4 failed"]}
        ),
        # fmt -s prints bracketed Jac verbatim through the real console and
        # leaves the file alone.
        (
            "fmt -s with brackets",
            {"brackets.jac": brackets},
            ["jac", "fmt", "-s", "{tmp}/brackets.jac"],
            "",
            {"has": ["[root-->]", "+ [t]"], "changed": []}
        )
    ];
    env: dict[str, str] = dict(os.environ);
    env["JAC_TEST_JOBS"] = "0";
    wrong: dict[str, any] = {};
    for (label, files, argv, cwd, want) in rows {
        tmp = Path(tempfile.mkdtemp()).resolve();
        try {
            for (name, text) in files.items() {
                (tmp / name).parent.mkdir(parents=True, exist_ok=True);
                (tmp / name).write_text(text);
            }
            run = subprocess.run(
                [a.replace("{tmp}", str(tmp)) for a in argv],
                cwd=cwd or str(tmp),
                capture_output=True,
                text=True,
                encoding="utf-8",
                env=env
            );
            view = {
                "rc": run.returncode,
                "out": run.stdout,
                "err": run.stderr,
                "changed": [
                    n
                    for (n, text) in files.items()
                    if (tmp / n).read_text() != text
                ]
            };
            off = _wrong(view, want);
            if off {
                wrong[label] = off;
            }
        } finally {
            shutil.rmtree(tmp, ignore_errors=True);
        }
    }
    assert not wrong , wrong;
}

"""`--test_name` is a name, not a filter expression: words that are also filter
operators (`and`, `or`, `not`) still have to appear in the test's name.
`--filter` keeps them as operators."""
test "test_name matches every word literally, including and/or/not" {
    by_name = _build_selector("loads and reports or not", "");
    assert by_name is not None;
    assert by_name.matches("native command loads and reports or not");
    assert not by_name.matches("native command loads reports");
    by_filter = _build_selector("", "loads and not reports");
    assert by_filter is not None;
    assert by_filter.matches("native command loads status");
    assert not by_filter.matches("native command loads and reports status");
}

test "graph coverage" {
    graph_params = set(inspect.signature(tools.dot).parameters.keys());
    printgraph_params = set(inspect.signature(printgraph).parameters.keys());
    printgraph_params = printgraph_params - {"nd", "file", "edge_type"};
    printgraph_params.update({"initial", "saveto", "connection", "session"});
    assert printgraph_params.issubset(graph_params);
    assert len(printgraph_params) + 2 == len(graph_params);
}

test "param arg" {
    import from jaclang.compiler.driver.program { JacProgram }

    filename = fixture_path("params/test_complex_params.jac");
    captured = io.StringIO();
    old_stdout = sys.stdout;
    sys.stdout = captured;
    # Bound before the try so a failure ahead of the temp-file write surfaces
    # as itself rather than as an UnboundLocalError from the cleanup.
    jac_file_path = "";
    try {
        transform.jac2py(f"{fixture_path('params/test_complex_params.jac')}");
        py_code = generated_python(JacProgram().compile(file_path=filename).gen);

        with tempfile.NamedTemporaryFile(
            mode="w", suffix=".py", delete=False
        ) as temp_file {
            temp_file.write(py_code);
            py_file_path = temp_file.name;
        }

        try {
            jac_code = unparse_module(
                JacProgram().compile(use_str=py_code, file_path=py_file_path)
            );
            with tempfile.NamedTemporaryFile(
                mode="w", suffix=".jac", delete=False
            ) as temp_file {
                temp_file.write(jac_code);
                jac_file_path = temp_file.name;
            }
            execution.run(jac_file_path);
        } finally {
            os.remove(py_file_path);
            if jac_file_path {
                os.remove(jac_file_path);
            }
        }
    } finally {
        sys.stdout = old_stdout;
    }

    stdout_lines = [
        l
        for l in captured.getvalue().split("\n")
        if l.strip()
    ];
    expected = [
        "ULTIMATE_MIN: 1|def|2.5|0|test|100|0",
        "ULTIMATE_FULL: 1|custom|3.14|3|req|200|1",
        "SEPARATORS: 42",
        "EDGE_MIX: 1-test-2-True-1",
        "RECURSIVE: 7 11",
        "VALIDATION: x:1,y:2.5,z:10,args:1,w:True,kwargs:1"
    ];
    for line in expected {
        assert line in stdout_lines , f"Expected '{line}' in output";
    }
}

test "caching issue" {
    test_cases = [(10, True), (11, False)];
    # Write the generated test into an isolated temp dir so it never pollutes
    # the source tree and parallel worker runs cannot collide.
    with tempfile.TemporaryDirectory() as tmpdir {
        test_file = os.path.join(tmpdir, "test_caching_issue.jac");
        for (x, is_passed) in test_cases {
            with open(test_file, "w") as f {
                f.write(f'test "mytest" {{\n    assert 10 == {x};\n}}\n');
            }
            process = subprocess.Popen(
                ["jac", "test", test_file],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True
            );
            (stdout, stderr) = process.communicate();
            combined = stdout + stderr;
            # the rebuilt file must re-run (not
            # serve a stale cached result), so pass/fail flips with the assertion.
            if is_passed {
                assert "1 passed" in combined;
            } else {
                assert "1 failed" in combined;
            }
        }
    }
}

"""`jac format` rewrites only the files that need it and counts them; a file that
does not parse is left exactly as it was, with or without --lintfix. A row's
target is one of its files, or the whole dir when empty."""
test "jac format rewrites only what needs it" {
    rows: list[any] = [
        (
            {
                "needs_format.jac": 'with entry{print("hello");}',
                "already_formatted.jac": 'with entry {\n    print("hello");\n}\n'
            },
            "",
            {},
            {"rc": 0, "has": ["2/2", "(1 changed)"], "changed": ["needs_format.jac"]}
        ),
        (
            {"broken.jac": 'can foo() -> {{\n    print("broken syntax;\n}\n'},
            "broken.jac",
            {},
            {"rc": 1, "changed": []}
        ),
        (
            {
                "parse_error.jac": 'obj User {\n    can say_name() {\n        print("hi");\n    }\n}\n'
            },
            "parse_error.jac",
            {"lintfix": True},
            {"rc": 1, "changed": []}
        )
    ];
    wrong: dict[str, any] = {};
    for (files, target, kwargs, want) in rows {
        with tempfile.TemporaryDirectory() as tmpdir {
            for (name, text) in files.items() {
                Path(tmpdir, name).write_text(text);
            }
            view = _capture(
                analysis.format,
                [[os.path.join(tmpdir, target) if target else tmpdir]],
                kwargs
            );
            view["changed"] = [
                n
                for (n, text) in files.items()
                if Path(tmpdir, n).read_text() != text
            ];
            off = _wrong(view, want);
            if off {
                wrong[f"{list(files)} {kwargs}"] = off;
            }
        }
    }
    assert not wrong , wrong;
}

test "jac create and run no root files" {
    _ensure_template_registry();
    _tmpdir = tempfile.mkdtemp();
    original_cwd = os.getcwd();
    os.chdir(_tmpdir);
    try {
        project_name = "test-no-root-files";
        project_path = Path(_tmpdir) / project_name;

        captured = io.StringIO();
        old_stdout = sys.stdout;
        sys.stdout = captured;
        try {
            result = project.create(project_name);
        } finally {
            sys.stdout = old_stdout;
        }
        assert result == 0 , "jac create failed";

        # Record files after create (before run)
        # Get files/dirs in project root, excluding .jac directory.
        def get_root_files(path: Path) -> set {
            items = set();
            for item in path.iterdir() {
                if item.name != ".jac" {
                    items.add(item.name);
                }
            }
            return items;
        }

        files_before_run = get_root_files(project_path);

        # The cli scaffold dispatches argparse subcommands, so a bare run is
        # a usage error; `jac run main.jac -- greet <name>` is the happy path.
        # The template ends in sys.`exit(main()), which surfaces as SystemExit.
        os.chdir(project_path);
        captured = io.StringIO();
        old_stdout = sys.stdout;
        sys.stdout = captured;
        saved_argv = list(sys.argv);
        try {
            result = execution.run("main.jac", args=["greet", project_name]);
        } except SystemExit as e {
            result = int(e.code or 0);
        } finally {
            sys.stdout = old_stdout;
            sys.argv = saved_argv;
        }
        stdout = captured.getvalue();

        assert result == 0 , f"jac run failed: {stdout}";
        assert f"Hello, {project_name}! This is {project_name}." in stdout , stdout;

        # Record files after run
        files_after_run = get_root_files(project_path);

        # Check no new files were created in project root
        new_files = files_after_run - files_before_run;
        assert not new_files , (
            f"jac run created unexpected files in project root: {new_files}. "
            "All runtime files should be in .jac/ directory."
        );
    } finally {
        os.chdir(original_cwd);
        shutil.rmtree(_tmpdir, ignore_errors=True);
    }
}

test "jac create without name initializes current directory" {
    _ensure_template_registry();
    _tmpdir = tempfile.mkdtemp();
    original_cwd = os.getcwd();
    os.chdir(_tmpdir);
    try {
        cli_dir = Path(_tmpdir);
        dir_name = cli_dir.name;
        assert project.create() == 0;
        assert (cli_dir / "jac.toml").is_file();
        assert (cli_dir / "main.jac").is_file();
        assert not (cli_dir / "jactastic").exists();
        toml = (cli_dir / "jac.toml").read_text(encoding="utf-8");
        assert f'name = "{dir_name}"' in toml;

        # Second create in same directory should fail without --force
        assert project.create() != 0;
    } finally {
        os.chdir(original_cwd);
        shutil.rmtree(_tmpdir, ignore_errors=True);
    }
}

"""`jac install` links -e packages into the current project's venv and sends
package names to the project's installer; outside a project it refuses. Both
installers are faked: `linked` lists the packages linked (relative to the temp
dir, which holds pkg-a, pkg-b and pkg-c) and `specs` the installer's calls."""
test "jac install links editable packages and routes package names" {
    import from unittest.mock { patch }
    rows: list[any] = [
        (False, {"editable": [["pkg-a"]]}, {"rc": 1, "linked": [], "specs": []}),
        # "." is the project in the cwd.
        (True, {"editable": [["."]]}, {"rc": 0, "linked": ["."], "specs": []}),
        # [[a, b], [c]] is what `-e a b -e c` parses to.
        (
            True,
            {"editable": [["pkg-a", "pkg-b"], ["pkg-c"]]},
            {"rc": 0, "linked": ["pkg-a", "pkg-b", "pkg-c"], "specs": []}
        ),
        (
            True,
            {"pypi": True, "packages": ["numpy", "pandas"]},
            {"rc": 0, "linked": [], "specs": [["numpy", "pandas"]]}
        )
    ];
    original_cwd = os.getcwd();
    wrong: dict[str, any] = {};
    for (in_project, kwargs, want) in rows {
        tmp = Path(tempfile.mkdtemp()).resolve();
        linked: list[str] = [];
        specs: list[any] = [];
        def fake_link(self: object, src_dir: Path, site_pkgs: object) {
            linked.append(src_dir.relative_to(tmp).as_posix());
        }
        def fake_specs(
            self: object, config: object, given: object, ctx: object
        ) -> bool {
            specs.append(list(given));
            return True;
        }
        try {
            for name in ["pkg-a", "pkg-b", "pkg-c"] {
                (tmp / name).mkdir();
                (tmp / name / "jac.toml").write_text(_lib_toml(name));
            }
            if in_project {
                (tmp / "jac.toml").write_text(_lib_toml("host"));
            }
            args = dict(kwargs);
            if "editable" in args {
                args["editable"] = [
                    [n if n == "." else str(tmp / n) for n in group]
                    for group in args["editable"]
                ];
            }
            os.chdir(tmp);
            with patch(
                "jaclang.dist.publish.builder.WheelBuilder.install_editable", fake_link
            ), patch(
                "jaclang.project.providers.PythonProvider.install_specs", fake_specs
            ) {
                view = _capture(project.install, [], args);
            }
            view["linked"] = linked;
            view["specs"] = specs;
            off = _wrong(view, want);
            if off {
                wrong[f"{in_project} {kwargs}"] = off;
            }
        } finally {
            os.chdir(original_cwd);
            shutil.rmtree(tmp, ignore_errors=True);
        }
    }
    assert not wrong , wrong;
}

"""`jac config` actions, run in order on one project (so `get` sees the earlier
`set`), then `path` from a directory with no project. `json` is the type the
JSON output parses to."""
test "jac config shows, gets and edits the project's settings" {
    proj = tempfile.mkdtemp();
    bare = tempfile.mkdtemp();
    Path(proj, "jac.toml").write_text(_CONFIG_TOML);
    rows: list[any] = [
        (
            proj,
            {"action": "groups"},
            {"rc": 0, "out": ["project", "run", "build", "test", "serve"]}
        ),
        (proj, {"action": "path"}, {"rc": 0, "out": ["jac.toml"]}),
        (proj, {"action": "show"}, {"rc": 0, "out": ["test-project", "1.0.0"]}),
        (
            proj,
            {"action": "show", "group": "project"},
            {"rc": 0, "out": ["test-project"]}
        ),
        (proj, {"action": "list"}, {"rc": 0, "out": [("project", "name")]}),
        (
            proj,
            {"action": "get", "key": "project.name"},
            {"rc": 0, "out": ["test-project"]}
        ),
        (proj, {"action": "show", "output": "json"}, {"rc": 0, "json": "dict"}),
        (proj, {"action": "show", "output": "toml"}, {"rc": 0, "out": ["["]}),
        (
            proj,
            {"action": "set", "key": "project.description", "value": "Updated desc"},
            {"rc": 0}
        ),
        (
            proj,
            {"action": "get", "key": "project.description"},
            {"rc": 0, "out": ["Updated desc"]}
        ),
        (proj, {"action": "unset", "key": "project.description"}, {"rc": 0}),
        (bare, {"action": "path"}, {"has": ["jac.toml"]})
    ];
    original_cwd = os.getcwd();
    wrong: dict[str, any] = {};
    try {
        for (i, (cwd, kwargs, want)) in enumerate(rows) {
            os.chdir(cwd);
            view = _capture(config_cmd.config, [], kwargs);
            try {
                view["json"] = type(json.loads(view["out"])).__name__;
            } except ValueError {
                view["json"] = "<not json>";
            }
            off = _wrong(view, want);
            if off {
                wrong[f"{i} {kwargs}"] = off;
            }
        }
    } finally {
        os.chdir(original_cwd);
        shutil.rmtree(proj, ignore_errors=True);
        shutil.rmtree(bare, ignore_errors=True);
    }
    assert not wrong , wrong;
}

"""`jac clean` removes the .jac folders it is asked for and keeps the rest; `left`
is what remains in .jac. A row's folders are created with a file in each; with
no folder list there is no project, and clean refuses."""
test "jac clean removes the requested .jac folders" {
    rows: list[any] = [
        (None, {"force": True}, {"rc": 1, "err": ["No jac.toml found"]}),
        ([], {"force": True}, {"rc": 0, "out": ["Nothing to clean"], "left": []}),
        (["data"], {"force": True}, {"rc": 0, "out": ["Removed data:"], "left": []}),
        (
            ["cache"],
            {"cache": True, "force": True},
            {"rc": 0, "out": ["Removed cache:"], "left": []}
        ),
        (
            ["data", "cache", "venv", "client"],
            {"all": True, "force": True},
            {"rc": 0, "out": ["Clean completed successfully"], "left": []}
        ),
        (
            ["data", "cache", "venv"],
            {"data": True, "cache": True, "force": True},
            {"rc": 0, "out": ["Removed data:", "Removed cache:"], "left": ["venv"]}
        )
    ];
    original_cwd = os.getcwd();
    wrong: dict[str, any] = {};
    for (made, kwargs, want) in rows {
        with tempfile.TemporaryDirectory() as tmpdir {
            jac_dir = os.path.join(tmpdir, ".jac");
            if made is not None {
                Path(tmpdir, "jac.toml").write_text(
                    "[project]\nname = \"testproj\"\nversion = \"0.1.0\"\n"
                );
                os.makedirs(jac_dir);
                for name in made {
                    os.makedirs(os.path.join(jac_dir, name));
                    Path(jac_dir, name, "test.txt").write_text("test");
                }
            }
            os.chdir(tmpdir);
            try {
                view = _capture(project.clean, [], kwargs);
            } finally {
                os.chdir(original_cwd);
            }
            view["left"] = sorted(os.listdir(jac_dir))
                if os.path.isdir(jac_dir)
                else [];
            off = _wrong(view, want);
            if off {
                wrong[f"{made} {kwargs}"] = off;
            }
        }
    }
    assert not wrong , wrong;
}

test "syntax error pretty print" {
    import from jaclang.compiler.driver.program { JacProgram }

    program = JacProgram();
    program.compile(fixture_path("test_syntax_err.jac"));
    # The trailing string before '}' is a semicolon-less tail expression
    # (implicit return), so the 'print "..."' juncture is a syntax error
    # alongside the 'can'-signature error; with checking on the critical
    # path the recovered tree also reports its missing return annotation.
    assert len(program.errors_had) == 3 , (
        f"Expected 3 errors with improved error reporting, got {len(
            program.errors_had
        )}"
    );
    _assert_error_pretty_found(
        """
        2 |
        3 | walker w {
        4 |     can foo {
          |
    """,
        program.errors_had[0].pretty_print()
    );
    _assert_error_pretty_found("Missing ';'", program.errors_had[1].pretty_print());
}

"""`jac check` on a path counts the files it compiled: --ignore patterns drop
files, and a directory walk skips an annex its base module already compiles, but
checks it when its folder or the annex itself is named."""
test "jac check compiles the files a walk selects" {
    import from jaclang.compiler.driver.program { JacProgram }
    import from jaclang.runtime.runtime { JacRuntime }

    deep = fixture_path("deep");
    with tempfile.TemporaryDirectory() as tmpdir {
        Path(tmpdir, "mymod.jac").write_text("def greet(name: str) -> str;\n");
        impl_dir = os.path.join(tmpdir, "impl");
        os.makedirs(impl_dir);
        Path(impl_dir, "mymod.impl.jac").write_text(
            "impl greet(name: str) -> str { return name; }\n"
        );
        # No base module covers this annex.
        Path(tmpdir, "orphan.impl.jac").write_text("impl nobase.thing { return 1; }\n");
        wrong: dict[str, any] = {};
        for (target, ignore, count) in [
            (deep, ["deeper", "one_lev_dup.jac", "one_lev.jac", "mycode"], 1),
            (deep, ["one_lev*", "snd_*"], 3),
            # mymod.jac and the orphan annex, not mymod.impl.jac.
            (tmpdir, [], 2),
            (impl_dir, [], 1),
            (os.path.join(impl_dir, "mymod.impl.jac"), [], 1)
        ] {
            JacRuntime.program = JacProgram();
            got = _run_jac_check(target, ignore);
            if got != count {
                wrong[f"{os.path.basename(target)} {ignore}"] = got;
            }
        }
        assert not wrong , wrong;
    }
}

test "jac check of a directory skips the build directory and dependency trees" {
    tree_root = Path(tempfile.mkdtemp()).resolve();
    original_cwd = os.getcwd();
    broken = 'def bad() -> int {\n    return "x";\n}\n';
    try {
        (tree_root / "jac.toml").write_text(
            '[project]\nname = "walk"\nversion = "0.1.0"\n\n[build]\ndir = "out"\n'
        );
        (tree_root / "main.jac").write_text('with entry {\n    print("x");\n}\n');
        (tree_root / "pkg").mkdir();
        (tree_root / "pkg" / "ok.jac").write_text(
            "def ok() -> int {\n    return 1;\n}\n"
        );
        for vendored in [
            tree_root / ".jac" / "venv" / "lib" / "pkg" / "vendored.jac",
            tree_root / "node_modules" / "dep" / "dep.jac",
            tree_root / "out" / "gen" / "copy.jac"
        ] {
            vendored.parent.mkdir(parents=True);
            vendored.write_text(broken);
        }
        os.chdir(tree_root);
        _reset_config();
        captured = io.StringIO();
        old_stdout = sys.stdout;
        old_stderr = sys.stderr;
        sys.stdout = captured;
        sys.stderr = captured;
        try {
            rc = analysis.check(["."]);
        } finally {
            sys.stdout = old_stdout;
            sys.stderr = old_stderr;
        }
        output = captured.getvalue();
        assert rc == 0 , output;
        assert re.search(r"\b2 passed", output) , output;
        for name in ["vendored.jac", "dep.jac", "copy.jac"] {
            assert name not in output , output;
        }
        # From the parent directory the build dir still comes from the project
        # that owns the walked tree, not from the shell's directory.
        os.chdir(tree_root.parent);
        _reset_config();
        captured = io.StringIO();
        sys.stdout = captured;
        sys.stderr = captured;
        try {
            rc = analysis.check([str(tree_root)]);
        } finally {
            sys.stdout = old_stdout;
            sys.stderr = old_stderr;
        }
        output = captured.getvalue();
        assert rc == 0 and "copy.jac" not in output , output;

        # An active profile that moves the build dir moves the exclusion with it.
        (tree_root / "jac.prod.toml").write_text('[build]\ndir = "prod-out"\n');
        (tree_root / "prod-out" / "gen").mkdir(parents=True);
        (tree_root / "prod-out" / "gen" / "prod.jac").write_text(broken);
        (tree_root / "out" / "gen" / "copy.jac").unlink();
        os.environ["JAC_PROFILE"] = "prod";
        os.chdir(tree_root);
        _reset_config();
        captured = io.StringIO();
        sys.stdout = captured;
        sys.stderr = captured;
        try {
            rc = analysis.check(["."]);
        } finally {
            sys.stdout = old_stdout;
            sys.stderr = old_stderr;
        }
        output = captured.getvalue();
        assert rc == 0 and "prod.jac" not in output , output;
    } finally {
        os.environ.pop("JAC_PROFILE", None);
        _reset_config();
        os.chdir(original_cwd);
        shutil.rmtree(tree_root, ignore_errors=True);
    }
}

test "jac run warns when the running toolchain does not satisfy the project's jac-version" {
    project = Path(tempfile.mkdtemp()).resolve();
    try {
        (project / "main.jac").write_text('with entry {\n    print("ran");\n}\n');
        outcomes: dict[str, any] = {};
        for pin in ["<=0.0.1", ">=0.0.1"] {
            (project / "jac.toml").write_text(
                '[project]\nname = "pinned"\nversion = "0.1.0"\njac-version = "'
                    + pin
                    + '"\n'
            );
            outcomes[pin] = subprocess.run(
                jac_command("run", "main.jac"),
                cwd=str(project),
                capture_output=True,
                text=True
            );
        }
        unmet = outcomes["<=0.0.1"];
        assert unmet.returncode == 0 and "ran" in unmet.stdout , unmet.stderr;
        assert "this project targets jac <=0.0.1" in unmet.stderr , unmet.stderr;
        met = outcomes[">=0.0.1"];
        assert met.returncode == 0 and "ran" in met.stdout , met.stderr;
        assert "this project targets jac" not in met.stderr , met.stderr;

        # Run from outside the project: the pin that counts is the one of the
        # project that owns the file, not the shell's.
        (project / "jac.toml").write_text(
            '[project]\nname = "pinned"\nversion = "0.1.0"\njac-version = "<=0.0.1"\n'
        );
        outside = subprocess.run(
            jac_command("run", str(project / "main.jac")),
            cwd=str(project.parent),
            capture_output=True,
            text=True
        );
        assert outside.returncode == 0 and "ran" in outside.stdout , outside.stderr;
        assert "this project targets jac <=0.0.1" in outside.stderr , outside.stderr;

        # The default app and a named app are run without a file argument.
        (project / "jac.toml").write_text(
            '[project]\nname = "pinned"\nversion = "0.1.0"\njac-version = "<=0.0.1"\n'
                + 'default-app = "tool"\n\n[apps.tool]\nkind = "cli"\nentry-point = "main"\n'
        );
        for args in [[], ["tool"]] {
            routed = subprocess.run(
                jac_command("run", *args),
                cwd=str(project),
                capture_output=True,
                text=True
            );
            assert routed.returncode == 0 and "ran" in routed.stdout , routed.stderr;
            assert "this project targets jac <=0.0.1" in routed.stderr , routed.stderr;
        }
    } finally {
        shutil.rmtree(project, ignore_errors=True);
    }
}

test "jac check and jac test warn with the pin of the project that owns each file" {
    base = Path(tempfile.mkdtemp()).resolve();
    try {
        pinned = base / "pinned";
        shell = base / "shell";
        for (proj, pin) in [(pinned, "<=0.0.1"), (shell, ">=0.0.1")] {
            proj.mkdir();
            (proj / "jac.toml").write_text(
                '[project]\nname = "'
                    + proj.name
                    + '"\nversion = "0.1.0"\njac-version = "'
                    + pin
                    + '"\n'
            );
            (proj / "main.jac").write_text('with entry {\n    print("ran");\n}\n');
            (proj / "test_checks.jac").write_text(
                'test "holds" {\n    assert 1 == 1;\n}\n'
            );
        }
        # From a project whose pin is met, the pinned file's own project counts.
        for args in [
            ["check", str(pinned / "main.jac")],
            ["check", str(pinned / "main.jac"), "--lint"],
            ["test", str(pinned / "test_checks.jac")],
            ["test", str(base)]
        ] {
            run = subprocess.run(
                jac_command(*args), cwd=str(shell), capture_output=True, text=True
            );
            assert run.returncode == 0 , run.stdout + run.stderr;
            assert "this project targets jac <=0.0.1" in run.stderr , run.stderr;
        }
        # From the pinned project, a file of a project whose pin is met gets no warning.
        for args in [
            ["check", str(shell / "main.jac")],
            ["test", str(shell / "test_checks.jac")]
        ] {
            run = subprocess.run(
                jac_command(*args), cwd=str(pinned), capture_output=True, text=True
            );
            assert run.returncode == 0 , run.stdout + run.stderr;
            assert "this project targets jac" not in run.stderr , run.stderr;
        }
    } finally {
        shutil.rmtree(base, ignore_errors=True);
    }
}

test "jac check flags map to their arguments" {
    import from jaclang.cli.manifest { get_command_meta }
    import from jaclang.cli.manifest_parse { build_command_parser }
    check_meta = get_command_meta("check");
    assert check_meta is not None;
    parser = build_command_parser(check_meta);
    for (flags, dest, want) in [
        (["--disable-error-code", "E1030"], "disable_error_code", ["E1030"]),
        (["--native-coverage"], "native_coverage", True)
    ] {
        (args, _) = parser.parse_known_args(
            [fixture_path("warnings_only.jac"), *flags]
        );
        assert getattr(args, dest, None) == want , (flags, vars(args));
    }
}

test "jac check disable_error_code resolves kebab alias and comma tokens" {
    (resolved, unknown) = resolve_diagnostic_tokens(
        ["no-print", "E1030,W2001", "e9999", "E9999"]
    );
    assert resolved == ["E3012", "E1030", "W2001"] , (
        "kebab aliases and comma-separated codes should resolve"
    );
    assert unknown == ["E9999"] , ("unknown tokens should dedupe by canonical code");
}

test "jac check native coverage ranks module outcomes" {
    with tempfile.TemporaryDirectory() as td {
        with open(os.path.join(td, "pure.jac"), "w") as f {
            f.write("def add(a: int, b: int) -> int {\n    return a + b;\n}\n");
        }
        with open(os.path.join(td, "demote.jac"), "w") as f {
            f.write(
                "obj Widget {\n    has size: int = 0;\n\n    def render -> str {\n"
                    + "        return \"ok\";\n    }\n}\n\ndef build -> str {\n"
                    + "    w: any = Widget();\n    return w.render();\n}\n"
            );
        }
        with open(os.path.join(td, "blocked.jac"), "w") as f {
            f.write(
                "node Item {\n    has label: str = \"\";\n}\n\n"
                    + "def pin(label: str) -> int {\n    root ++> Item(label=label);\n"
                    + "    return 1;\n}\n"
            );
        }
        import from jaclang.compiler.frontend.codeinfo {
            get_effective_default_codespace_override,
            set_effective_default_codespace
        }
        prior_codespace = get_effective_default_codespace_override();
        set_effective_default_codespace("");
        (captured_stdout, captured_stderr, old_stdout, old_stderr) = _capture_output();
        _reset_config();
        try {
            result = analysis.check([td], native_coverage=True);
            combined = captured_stdout.getvalue() + captured_stderr.getvalue();
        } finally {
            set_effective_default_codespace(prior_codespace);
            _restore_output(old_stdout, old_stderr);
            set_config(None);
            _reset_config();
        }
        assert "native coverage" in combined.lower() , "coverage header missing";
        assert "native seams" in combined , (
            "a module whose callable demoted granularly must be reported "
            "under the native-seams section",
            combined
        );
        assert "E5092" in combined , (
            "the seam reason must carry the first error code"
        );
        assert "build: " in combined , ("the seam must name the demoted callable");
        assert "demote.jac" in combined , "seamed module path missing";
        assert "blocked.jac" in combined , "server module path missing";
        assert "pure.jac" in combined , "native module path missing";
        assert "root access (persistent graph)" in combined , (
            "server reason strings must be real signal labels"
        );
        assert result == 0 , "coverage seams must not flip exit code";
    }
}

"""A module checked a second time, from the JIR cache, types the same as the
first time. Each row's text is the error the cached run reports when the cache
drops what its row needs."""
test "jac check types the same from the JIR cache" {
    import from jaclang.compiler.driver.program { JacProgram }
    import from jaclang.runtime.runtime { JacRuntime }

    rows: list[any] = [
        # Archetype.body, for generic type inference
        (
            {
                "lib.jac": "obj Box[T] { has value: T; def get -> T { return self.value; } }",
                "main.jac": "import from lib { Box }\nwith entry { print(Box(value=42).get() + 1); }"
            },
            "No matching overload"
        ),
        # IndexSlice.slices, for the type of a list's items
        (
            {
                "main.jac": "import from jaclang.runtime.archetype { NodeAnchor }\n"
                "def check_iter(na: NodeAnchor) -> None {\n"
                "    for a in na.edges { aid = a.id; }\n"
                "}\n"
            },
            "Type is Unknown"
        ),
        # instance variables an impl annex defines
        (
            {
                "myclass.jac": "class Foo {\n    def init(val: int);\n    def get_val -> int { return self.value; }\n}\n",
                "myclass.impl.jac": "impl Foo.init(val: int) { self.value = val; }\n",
                "main.jac": "import from myclass { Foo }\nwith entry { print(Foo(10).get_val()); }\n"
            },
            "has no attribute"
        ),
        # the MRO, for subtype checks
        (
            {
                "types.jac": "obj Base { has x: int = 0; }\n"
                "obj Derived(Base) { has y: int = 0; }\n",
                "main.jac": "import from types { Base, Derived }\n"
                "def use_base(b: Base) -> int { return b.x; }\n"
                "with entry { print(use_base(Derived())); }\n"
            },
            "Cannot assign"
        ),
        # a plain field's accessors (None) next to a property's (a list)
        (
            {
                "lib.jac": "obj Box {\n"
                "    has data: int = 0,\n"
                "        _v: int = 0,\n"
                "        value: int {\n"
                "            getter { return self._v; }\n"
                "            setter(x: int) { self._v = x; }\n"
                "        }\n"
                "}\n",
                "main.jac": "import from lib { Box }\n"
                "with entry { b = Box(); b.data = 5; print(b.data); }\n"
            },
            "read-only property"
        )
    ];
    wrong: dict[str, any] = {};
    for (files, lost) in rows {
        with tempfile.TemporaryDirectory() as tmpdir {
            for (name, text) in files.items() {
                Path(tmpdir, name).write_text(text);
            }
            # The first check writes the cache, the second reads it.
            outputs: list[str] = [];
            raised = False;
            for _ in range(2) {
                JacRuntime.program = JacProgram();
                view = _capture(
                    analysis.check, [[os.path.join(tmpdir, "main.jac")]], {}
                );
                outputs.append(view["out"] + view["err"]);
                raised = raised or view["raised"];
            }
            if raised or lost in outputs[1] {
                wrong[lost] = outputs;
            }
        }
    }
    assert not wrong , wrong;
}

"""jac check on .impl.jac files should compile the base file and filter errors."""
test "jac check on impl file redirects to base and filters errors" {
    import from jaclang.compiler.driver.program { JacProgram }
    import from jaclang.runtime.runtime { JacRuntime }

    with tempfile.TemporaryDirectory() as tmpdir {
        # Create a base .jac file with a type error in the base
        with open(os.path.join(tmpdir, "mymod.jac"), "w") as f {
            f.write(
                "def greet(name: str) -> str;\n"
                "def bad_base -> int { return 'not_int'; }\n"
            );
        }
        # Create an impl file with its own type error
        impl_dir = os.path.join(tmpdir, "impl");
        os.makedirs(impl_dir);
        with open(os.path.join(impl_dir, "mymod.impl.jac"), "w") as f {
            f.write("impl greet(name: str) -> str { return 42; }\n");
        }
        impl_path = os.path.join(impl_dir, "mymod.impl.jac");
        JacRuntime.program = JacProgram();
        (cap_out, cap_err, old_out, old_err) = _capture_output();
        try {
            result = analysis.check([impl_path]);
            output = cap_out.getvalue() + cap_err.getvalue();
        } finally {
            _restore_output(old_out, old_err);
        }
        # The impl file has a type error (returning int instead of str),
        # so check should report failure
        assert result == 1 , (
            f"Expected exit code 1 for impl file with errors, got {result}. "
            f"Output:\n{output}"
        );
        # Errors from the base file (bad_base) should NOT appear in output
        assert "bad_base" not in output , (
            f"Base file errors should be filtered out when checking impl file. "
            f"Output:\n{output}"
        );
    }
}

test "compiler subprocess preserves imports from its working directory" {
    with tempfile.TemporaryDirectory() as tmp {
        (Path(tmp) / "cwd_probe.py").write_text("value = 42\n");
        result = subprocess.run(
            compiler_python_command("import cwd_probe; print(cwd_probe.value)"),
            cwd=tmp,
            capture_output=True,
            text=True,
            timeout=30
        );
        assert result.returncode == 0 , result.stderr;
        assert result.stdout.strip() == "42" , result.stdout;
    }
}
