"""Test suite for all missing diagnostics identified in the gap analysis.

Covers 145 new diagnostic codes across 8 categories:
  - Phase 1: Lexer (E0110-E0117)
  - Phase 2: Parser / Syntax (E0052-E0078)
  - Phase 3: Name Resolution / Scope (E/W 2020-2037)
  - Phase 4: Type System (E/W 1100-1183)
  - Phase 5: Semantic Analysis (E/W 2040-2087)
  - Phase 6: Lint (W3020-W3037)
  - Phase 7: Import (E/W 4001-4010)
  - Phase 8: Codegen (E/W 5080-5083)

Tests are organized to match the implementation milestones in
_planning/diagnostics_implementation_progress.md.
"""

import os;
import from tests.support { JAC_ROOT }
import jaclang;

import from jaclang.compiler.passes.ast_validation_pass { ASTValidationPass }
import from jaclang.compiler.driver.program { JacProgram }
import from jaclang.compiler.frontend.parser.frontend { parse }
import from jaclang.compiler.driver.pass_driver { run_pass }

glob FIXTURES = os.path.join(JAC_ROOT, "tests", "compiler", "passes", "fixtures"),
     CHECKER_FIXTURES = os.path.join(
         JAC_ROOT, "tests", "compiler", "passes", "fixtures", "checker"
     ),
     NEW_DIAG_FIXTURES = os.path.join(
         JAC_ROOT, "tests", "compiler", "passes", "fixtures", "new_diagnostics"
     );

# ──────────────────────────────────────────────────────────────────
# Helpers
# ──────────────────────────────────────────────────────────────────
"""Compile a fixture with type checking and static analysis. Returns (program, module)."""
def compile_and_check(fixture_name: str) -> tuple[any, ...] {
    import from jaclang.compiler.driver.compile_options { CompileOptions }
    path = os.path.join(NEW_DIAG_FIXTURES, fixture_name);
    program = JacProgram();
    mod = program.compile(path, options=CompileOptions(default_codespace='server'));
    return (program, mod);
}

"""Compile a fixture without type checking. Returns (program, module)."""
def compile_only(fixture_name: str) -> tuple[any, ...] {
    path = os.path.join(NEW_DIAG_FIXTURES, fixture_name);
    program = JacProgram();
    mod = program.compile(path);
    return (program, mod);
}

"""Parse source string with diagnostic capture: returns (program, had_error)."""
def parse_with_prog(source: str) -> tuple[JacProgram, bool] {
    prog = JacProgram();
    try {
        (_, had_error) = parse(source, "/tmp/test.jac", prog=prog);
        return (prog, had_error);
    } except Exception {
        return (prog, True);
    }
}

"""Parse source string, return (has_errors: bool, program: JacProgram)."""
def parse_and_validate(source: str) -> tuple[any, ...] {
    try {
        (module, had_error) = parse(source, "/tmp/test.jac");
        if had_error or module is None {
            return (True, None);
        }
        prog = JacProgram();
        run_pass(ASTValidationPass, module, prog);
        return (len(prog.errors_had) > 0, prog);
    } except Exception {
        return (True, None);
    }
}

"""Check that a diagnostic with a specific code was emitted."""
def has_diagnostic_code(
    program: JacProgram, code: str, in_warnings: bool = False
) -> bool {
    alerts = program.warnings_had if in_warnings else program.errors_had;
    for alert in alerts {
        if alert.code is not None and alert.code.code == code {
            return True;
        }
    }
    return False;
}

"""Count diagnostics with a specific code."""
def count_diagnostic_code(
    program: JacProgram, code: str, in_warnings: bool = False
) -> int {
    alerts = program.warnings_had if in_warnings else program.errors_had;
    count = 0;
    for alert in alerts {
        if alert.code is not None and alert.code.code == code {
            count += 1;
        }
    }
    return count;
}

"""How many times `code` fired in `prog`; W codes are warnings, the rest errors."""
def fired(prog: JacProgram, code: str) -> int {
    return count_diagnostic_code(prog, code, in_warnings=code.startswith("W"));
}

"""The code a fixture is named for: parser_E0065_duplicate_kwarg.jac -> E0065."""
def code_of(fixture: str) -> str {
    return fixture.split("_")[1];
}

"""Compile a source string as test.jac."""
def compile_str(source: str) -> JacProgram {
    prog = JacProgram();
    prog.compile(use_str=source, file_path="test.jac");
    return prog;
}

"""The sources that do not parse cleanly: a parse error or any diagnostic."""
def unclean(sources: list[str]) -> list[str] {
    bad: list[str] = [];
    for src in sources {
        (prog, had_error) = parse_with_prog(src);
        if had_error or prog.errors_had {
            bad.append(src);
        }
    }
    return bad;
}

"""The entries of `want` whose count came out different, as
{key: (got, expected)}. `count` computes the count for a key."""
def wrong_counts(
    count: Callable[[str], int], want: dict[str, int]
) -> dict[str, tuple[int, int]] {
    got = {key: count(key) for key in want};
    return {
        key: (got[key], want[key])
        for key in want
        if got[key] != want[key]
    };
}

"""The error codes ASTValidationPass reports for `source`, or None when it
does not parse."""
def validation_errors(source: str) -> (list[str] | None) {
    (_, prog) = parse_and_validate(source);
    if prog is None {
        return None;
    }
    return [a.code.code if a.code is not None else a.msg for a in prog.errors_had];
}

test "W0100: an invalid escape warns once each; valid escapes and raw strings do not" {
    wrong = wrong_counts(
        lambda (src: str) { fired(compile_str(src), "W0100"); },
        {
            'with entry { x = "press \\q now"; }': 1,
            'with entry { x = "\\q then \\e"; }': 2,
            'with entry { x = "tab\\there\\nline\\x41"; }': 0,
            'with entry { x = r"press \\q"; }': 0
        }
    );
    assert not wrong , wrong;
}

# ══════════════════════════════════════════════════════════════════
#  PHASE 2: PARSER / SYNTAX DIAGNOSTICS (E0052-E0078)
#  Infrastructure: INFRA-8 for E0055-E0058
#  Milestone: 1 (Context Validity) + 4 (Parser/Lexer Hardening)
# ══════════════════════════════════════════════════════════════════

"""Whether `source` failed to parse, and the error codes the parser reported."""
def parse_errors(source: str) -> tuple[bool, list[str]] {
    (prog, had_error) = parse_with_prog(source);
    return (
        had_error,
        [a.code.code if a.code is not None else a.msg for a in prog.errors_had]
    );
}

test "E0013/E0014: a keyword names something only with the backtick prefix" {
    want = {
        "obj X { has match: int = 1; }": (True, ["E0013"]),
        "with entry { exit = 1; }": (True, ["E0013"]),
        "def f(match: int) {}": (True, ["E0013"]),
        "obj X { has entry: int = 1; }": (True, ["E0013"]),
        "def g(own: int, mut: int, imm: int, awaiting: int) {}": (
            True,
            ["E0013", "E0013", "E0013", "E0013"]
        ),
        # a backtick on a non-keyword still errors
        "obj X { has `total: int = 1; }": (True, ["E0014"]),
        "obj X { has `match: int = 1; }": (False, []),
        # #8982 item 9: a keyword after a dot is an attribute; `sys.exit(0)` ends every CLI
        "import sys; with entry { sys.exit(0); }": (False, []),
        "with entry { m = re.match; x = obj_.entry; y = cfg.default; }": (False, []),
        "with entry { z = a.b.node.edge.walker; }": (False, []),
        # E2028: a set and a dict in a slot body are collections, not redundant slot wraps
        'def:pub C(a: int) -> JsxElement { return <ul>{for x in [a] { {1, 2}; {a: 1}; }}</ul>; }': (
            False,
            []
        )
    };
    got = {src: parse_errors(src) for src in want};
    assert got == want , {
        src: (got[src], want[src])
        for src in want
        if got[src] != want[src]
    };
    # the help names the prefix form and the message no longer shows a closing backtick
    (prog, _) = parse_with_prog("obj X { has match: int = 1; }");
    alert = [
        a
        for a in prog.errors_had
        if a.code is not None and a.code.code == "E0013"
    ][0];
    assert "prefix" in alert.help_text and "{" not in alert.help_text , alert.help_text;
    assert "`match)" not in alert.msg , alert.msg;
}

# ── E0025: JS arrow function syntax (=>) ───────────────────────────
test "E0025: each js-style arrow is one error; >= and lambda are not arrows" {
    wrong = wrong_counts(
        lambda (src: str) { fired(parse_with_prog(src)[0], "E0025"); },
        {
            # jsx attribute and child slots
            'cl { def:pub Foo() -> JsxElement { return <button onClick={e => doThing(e)}>Click</button>; } }': 1,
            'cl { def:pub Foo() -> JsxElement { return <div>{e => fn(e)}</div>; } }': 1,
            'glob f = x => x + 1;': 1,
            'with entry { f = x => { print(x); }; }': 1,
            'with entry { f = a => b => c; }': 2,
            'with entry { s = f"{x => y}"; }': 1,
            # an empty body recovers without a crash
            'with entry { f = x =>; }': 1,
            # '=' and '>' apart are not an arrow; the source is invalid for other reasons
            'with entry { x = a = > b; }': 0
        }
    );
    assert not wrong , wrong;
    bad = unclean(
        [
            'with entry { x = (a >= b); }',
            'with entry { f = lambda (x: int) { x + 1; }; }'
        ]
    );
    assert not bad , bad;
}

# ── E0027/E0028: typed connection missing its closer ─────────────────
test "E0027/E0028: an edge connect missing its closer errors; the full form parses clean" {
    wrong = wrong_counts(
        lambda (fx: str) { fired(compile_only(fx)[0], code_of(fx)); },
        {
            "parser_E0027_forward_missing_close.jac": 1,
            "parser_E0028_backward_missing_close.jac": 1
        }
    );
    assert not wrong , wrong;
    bad = unclean(
        [
            'node N {} edge F {} with entry { n1=N(); n2=N(); n1 +>: F :+> n2; }',
            'node N {} edge F {} with entry { n1=N(); n2=N(); n1 <+: F :<+ n2; }'
        ]
    );
    assert not bad , bad;
}

test "ASTValidationPass: each source gets exactly these errors" {
    # None: the source does not parse.
    want = {
        # E0052: parameters need a type; lambda params do not
        'def foo(x) { }': ["E0052"],
        'def foo(x, y) { }': ["E0052", "E0052"],
        'def foo(x: int) -> int { return x; }': [],
        'with entry { f = lambda (x) { x + 1; }; }': [],
        'obj Foo { def bar(self: Foo, x: int) -> int { return x; } }': [],
        # E0058: a loop's else belongs to the enclosing loop
        'with entry { for i in [1,2] { } else { continue; } }': ["E0058"],
        'with entry { for i in [1,2] { } else { break; } }': ["E0058"],
        'with entry { for r in [1] { for i in [1,2] { } else { continue; } } }': [],
        'with entry { while True { for i in [1,2] { } else { break; } } }': [],
        'with entry { for i in [1,2] { break; } }': [],
        'with entry { for i in [1,2,3] { if i == 2 { break; } } }': [],
        'with entry { for i in [1,2,3] { if i == 2 { continue; } } }': [],
        'with entry { for i in [1,2] { if i == 1 { } else { continue; } } }': [],
        # the removed nonlocal directive
        'with entry { nonlocal x; }': None,
        # valid code is not flagged
        'glob x: int = 5;': [],
        'def foo() -> int { return 42; }': [],
        'def foo(x: int) -> int { if x > 0 { return x; } else { return -x; } }': [],
        'def foo(a: int, b: int) -> int { return a + b; }\nwith entry { foo(a=1, b=2); }': [],
        'obj Base { }\nobj Child(Base) { }': [],
        'with entry { try { x = 1; } except ValueError as e { print(e); } }': [],
        'with entry { name = "world"; x = f"hello {name}"; }': [],
        # E0057: return inside any function body is valid
        'def f -> int { return 1; }': [],
        'obj A { has n: int = 0; def get -> int { return self.n; } }': [],
        'obj A { has n: int = 0; def get -> int; }\nimpl A.get -> int { return self.n; }': [],
        'walker W { can go with Root entry { if True { return; } } }': [],
        'test "early exit" { if True { return; } }': [],
        'with entry { def g -> int { return 2; } f = lambda -> int { return 3; }; }': [],
        # E0057: but not in a with entry block
        'with entry { return; }': ["E0057"],
        'with entry { x = 1; if x { return; } }': ["E0057"],
        'with entry { for i in [1] { return i; } }': ["E0057"],
        'obj Holder { with entry { return; } }': ["E0057"],
        # E0055/E0058: yield, break and continue outside a function or loop
        'with entry { yield 5; }': ["E0055"],
        'with entry { break; }': ["E0058"],
        'with entry { continue; }': ["E0058"],
        # E0063: glob in statement position is always rejected
        'with entry { glob a = 90; }': ["E0063"],
        'def foo() -> int { glob a = 1; return a; }': ["E0063"],
        'test "t" { glob sneaky = 1; assert True; }': ["E0063"],
        'with entry { glob a = 90 }': None,
        'with entry { glob a = }': None,
        'with entry { glob a }': None,
        'with entry { glob }': None,
        # cl/sv/na blocks were removed with #7772; the parser points at 'jac fix placement'
        'cl { glob counter: int = 0; }': None,
        'sv { glob token = "x"; }': None,
        # two *args or two **kwargs
        'def foo(*a: int, *b: str) { }': ["E0050"],
        'def foo(**a: int, **b: str) { }': ["E0050"],
        # a bare except before a typed one, a duplicate base and an empty f-string slot
        'with entry { try { x=1; } except { } except ValueError as e { } }': None,
        'obj A { }\nobj B(A, A) { }': ["E0075"],
        'with entry { x = f"{}"; }': None
    };
    got = {src: validation_errors(src) for src in want};
    assert got == want , {
        src: (got[src], want[src])
        for src in want
        if got[src] != want[src]
    };
}

test "checker fixtures fire their code the expected number of times" {
    wrong = wrong_counts(
        lambda (fx: str) { fired(compile_and_check(fx)[0], code_of(fx)); },
        {
            "parser_E0065_duplicate_kwarg.jac": 2,
            # foo(a=1, 2, 3) has two positionals after the keyword
            "parser_E0066_pos_after_kw.jac": 3,
            "parser_E0076_duplicate_method.jac": 1,
            # the method 'grow', the ability 'rise' and the impl-block 'grow'
            "parser_E0078_field_method_clash.jac": 3,
            # property accessors and init/postinit beside same-named fields
            "parser_E0078_distinct_members.jac": 0,
            "context_E2055_return_in_finally.jac": 1,
            "context_E2083_disengage_outside_walker.jac": 1,
            # one per decorator; the @property in the Python-compat class is exempt
            "semantic_W2029_property_decorators.jac": 4,
            "semantic_W2058_none_eq.jac": 2,
            "semantic_W2063_self_assignment.jac": 1,
            "semantic_W2070_div_by_zero.jac": 3,
            "semantic_W2074_fstring_no_expr.jac": 1,
            "semantic_W2075_redundant_bool.jac": 2,
            # identity/equality against True over any-typed operands discriminates
            "semantic_W2075_any_identity_ok.jac": 0,
            # #6556: a Python class with both `__init__` and a plain `init` (PIL's PyCodec)
            "parser_E0076_py_init_distinct.py": 0,
            # the second 'foo' and the second 'Bar'
            "scope_E2036_duplicate_def.jac": 2,
            # an impl, overloads, a self-import and a glob assignment are not duplicates
            "scope_E2036_allowed_redefinitions.jac": 0,
            # an async def call is a coroutine: the two un-awaited calls
            "type_E1042_missing_await.jac": 2,
            # #6236: a server function bridged into client context is an async RPC stub
            "type_E1042_sv_missing_await.jac": 1,
            # a same-app server->server import is local and synchronous; the cross-app
            # case is in tests/compiler/test_cross_app_import.jac
            "type_E1042_sv_sync_call_server.jac": 0,
            # #8998: the plain 'can' that awaits, not the 'async can'
            "context_E2085_await_outside_async.jac": 1
        }
    );
    assert not wrong , wrong;
}

test "compiled sources report exactly these errors" {
    want = {
        # E0078: a Python class is not checked
        "clash.py": (
            "class Box:\n    grow: int = 3\n\n    def grow(self) -> int:\n        return 7\n",
            []
        ),
        # E2036: a Python module may redefine a name
        "redefine.py": (
            "from os.path import join\nfrom shlex import join\n\n\n"
                + "def pick() -> int:\n    return 1\n\n\ndef pick() -> int:\n    return 2\n",
            []
        ),
        # E2036: the later def wins at run time, so `resolve("edit")` used to check
        # clean and then fail with "takes 0 positional arguments but 1 was given"
        "dup.jac": (
            'def resolve(capability: str = "") -> str { return "first:" + capability; }\n'
                + 'def resolve() -> str { return "second"; }\n'
                + 'with entry { print(resolve("edit")); }',
            ["E2036", "E3012"]
        ),
        # E2085: async client functions and implicit async client tests may await
        "await_client.jac": (
            'import from "@jac/runtime" { jacLogin }\n'
                + 'async def app -> JsxElement { await jacLogin("a", "b"); return <div/>; }\n'
                + 'test "login" { await jacLogin("a", "b"); }\n',
            []
        ),
        # E2085: plain client functions and lambdas inside async tests may not
        "invalid_await_client.jac": (
            'import from "@jac/runtime" { jacLogin }\n'
                + 'def app -> JsxElement { await jacLogin("a", "b"); return <div/>; }\n'
                + 'test "login" { callback = lambda { await jacLogin("a", "b"); }; }\n',
            ["E2085", "E2085"]
        )
    };
    got: dict[str, list[str]] = {};
    for (path, (source, _)) in want.items() {
        prog = JacProgram();
        prog.compile(use_str=source, file_path=path, no_cgen=True);
        got[path] = [
            a.code.code if a.code is not None else a.msg for a in prog.errors_had
        ];
    }
    assert got == {path: codes for (path, (_, codes)) in want.items()} , got;
}

test "E2036: a name is bound once per scope" {
    # Imports of one name in one scope must agree; one inside a branch is checked,
    # not recorded. An include does not collide: a module's own definition shadows it.
    wrong = wrong_counts(
        lambda (src: str) { count_diagnostic_code(
            parse_and_validate(src)[1], "E2036"
        ); },
        {
            "import from os.path { join } import from os.path { join }": 0,
            "import os; import os.path; import os as os;": 0,
            "import os.path as p; import from os { path as p }": 0,
            "include b; import from c { b }": 0,
            "import from b { A } def f -> None { import from c { A } }": 0,
            "obj C { with entry { import from os.path { join } } } import from shlex { join }": 0,
            "def f(x: bool) -> None { if x { import from b { A } } else { import from c { A } } }": 0,
            "with entry { try { import from b { A } } except ImportError { import from c { A } } }": 0,
            "include rec;\nimport from rec { Thing as Widget }\n\nobj Thing {}\n\ndef Widget2 -> int {\n    return 1;\n}\n": 0,
            "def Thing -> int {\n    return 7;\n}\n\nimport from rec { Thing }\n": 1,
            "import from os.path { join } import from shlex { join }": 1,
            "import from b { A } import from b { A } import from c { A }": 1,
            "import from b { A as X } import from b { C as X }": 1,
            "import from .b { A } import from pkg.b { A }": 1,
            "import os.path as p; import shlex as p;": 1,
            "import from os.path { join } with entry { import from shlex { join } }": 1,
            "with entry { import from b { A } } import from c { A }": 1,
            "def f(x: bool) -> None { import from b { A } if x { import from c { A } } }": 1,
            "def f(x: bool) -> None { if x { import from c { A } } import from b { A } }": 1,
            "def join -> int { return 1; } def f(x: bool) -> None { import from .test { join } if x { import from shlex { join } } }": 1,
            "def join -> int { return 1; } with entry { if True { import from shlex { join } } }": 1,
            # the self-import is the local join, so it clashes with shlex as the def does
            "def join -> int { return 1; } with entry { if True { import from .test { join } } import from shlex { join } }": 2,
            # a module import, an enum and a type alias collide too
            "import os;\nimport from rec { Kind, Alias }\n\nenum Kind { A, B }\n\ntype Alias = int;\n\ndef os -> int {\n    return 0;\n}\n": 3
        }
    );
    assert not wrong , wrong;
    # `def Thing -> int;` used to lose to the imported record: the checker typed
    # `Thing()` as the record and the program constructed it instead of calling the def.
    (prog, _) = compile_and_check("scope_E2036_import_shadow.jac");
    messages = [
        e.msg
        for e in prog.errors_had
        if e.code is not None and e.code.code == "E2036"
    ];
    assert len(messages) == 3 , messages;
    assert "Duplicate definition of 'Thing': the import on line 2 binds it too."
        in messages , messages;
    assert any("'Other'" in m for m in messages) , messages;
    assert any("'Knob'" in m for m in messages) , messages;
}

test "E0063: glob inside a function blocks codegen and points at the rebinding idiom" {
    # Detected by ASTValidationPass (not the parser), and the structural
    # error must block codegen so the invalid module cannot silently execute.
    prog = JacProgram();
    mod = prog.compile(
        file_path="/tmp/test_e0063_gate.jac",
        use_str="def foo() -> int { glob a = 1; return a; }"
    );
    assert has_diagnostic_code(prog, "E0063");
    assert not mod.gen.py_bytecode;
    # Jac has no `global` statement; a function rebinds a module glob by
    # plain assignment, so a hint that says "global" leads to a parse error (#8612).
    alert = [
        a
        for a in prog.errors_had
        if a.code is not None and a.code.code == "E0063"
    ][0];
    assert "global" not in alert.msg;
    assert alert.help_text is not None;
    assert "assignment" in alert.help_text and "no global statement" in alert.help_text;
}

# ══════════════════════════════════════════════════════════════════
#  PHASE 6: LINT DIAGNOSTICS (W3020-W3037)
#  Infrastructure: None required (pure AST patterns)
#  Milestone: 3 (Lint Pass Extensions)
# ══════════════════════════════════════════════════════════════════
test "lint fixtures fire their code the expected number of times" {
    wrong = wrong_counts(
        lambda (fx: str) { fired(
            JacProgram.jac_file_formatter(
                os.path.join(NEW_DIAG_FIXTURES, fx), auto_lint=True
            ),
            code_of(fx)
        ); },
        {
            "lint_W3020_unnecessary_pass.jac": 1,
            "lint_W3021_unnecessary_else.jac": 1,
            "lint_W3022_nested_if_to_elif.jac": 1,
            "lint_W3023_return_bool.jac": 1,
            "lint_W3024_repeated_condition.jac": 1,
            "lint_W3025_identical_branches.jac": 1,
            # 3 if/else pairs: 2 differ, 1 truly matches with a subscript target
            "lint_W3025_identical_branches_false_positive.jac": 1,
            "lint_W3030_too_many_params.jac": 1,
            "lint_W3035_is_with_literal.jac": 1,
            "lint_W3036_mutable_default.jac": 2,
            "lint_W3040_filter_tautology.jac": 1
        }
    );
    assert not wrong , wrong;
}

# ══════════════════════════════════════════════════════════════════
#  REMOVED PAREN FILTER SYNTAX (E0048)
# ══════════════════════════════════════════════════════════════════
test "E0048: each removed (?:...) filter errors; the [?:...] form does not" {
    wrong = wrong_counts(
        lambda (fx: str) { fired(compile_only(fx)[0], code_of(fx)); },
        {
            "parser_E0048_removed_paren_filter.jac": 1,
            "parser_E0048_bracket_filter_ok.jac": 0
        }
    );
    wrong.update(
        wrong_counts(
            lambda (src: str) { fired(compile_str(src), "E0048"); },
            {
                'with entry { x = [1,2](?a<1); y = [3,4](?a>2); }': 2,
                # after an edge ref, and inside an edge chain
                'walker W { can go with entry { visit [-->](?:Foo); } }': 1,
                'walker W { can go with entry { visit [-->][?:Foo]; } }': 0,
                'walker W { can go with entry { visit [-->(?:Foo)]; } }': 1,
                'walker W { can go with entry { visit [-->[?:Foo]]; } }': 0
            }
        )
    );
    assert not wrong , wrong;
}

# ══════════════════════════════════════════════════════════════════
#  view declarator body rules (ViewLowerPass) and implicit returns
# ══════════════════════════════════════════════════════════════════
test "view and implicit-return fixtures fire each code exactly this many times" {
    want = {
        "view_body_rules.jac": {
            # a `return <value>;` in a view body
            "E2019": 1,
            # a bare `return;` anywhere in a slot body: in a loop, at the top and under a match
            "E2020": 3,
            # `break;` in a template loop, shallow and nested under a try
            "E2021": 2,
            # the two redundant control-flow `{...}` slot wraps
            "E2023": 2,
            # #6733: redundant `{expr}` wraps of a string, an arithmetic expr and a JSX element
            "E2028": 3,
            # a keyless while: shallow, try-wrapped and switch-wrapped
            "W2019": 3,
            # the slot-wrap recovery replaces the E0002 parse cascade
            "E0002": 0
        },
        "implicit_return_rules.jac": {
            # the if-body tail and the module-level with-entry tail, not function tails
            "E2084": 2,
            # an implicit return is type-checked like an explicit one
            "E1002": 1,
            # a tail implicit return counts as returning on all paths
            "E1004": 0,
            "E0002": 0
        }
    };
    got: dict[str, dict[str, int]] = {};
    for (fx, counts) in want.items() {
        prog = compile_and_check(fx)[0];
        got[fx] = {code: fired(prog, code) for code in counts};
    }
    assert got == want , got;
}
