"""Tests requiring Python-only infrastructure.

Covers py2jac conversion (PyastBuildPass), tempfile, subprocess,
sys.stderr redirect, os.chdir, xfail, etc.  All simple "run fixture
and check stdout" tests live in test_language.jac.
"""

import ast as py_ast;
import io;
import os;
import subprocess;
import sys;
import tempfile;
import shutil;
import importlib;
import from contextlib { redirect_stderr, redirect_stdout }
import from pathlib { Path }
import from tests.support { JAC_ROOT }
import from unittest.mock { patch }
import jaclang;
import jaclang.compiler.frontend.unitree as uni;
import from jaclang { JacRuntime as Jac }
import from jaclang.cli.commands { execution, transform }
import from jaclang.compiler.driver.jir { get_jir_cache_dir, get_module_cache_path }
import from jaclang.compiler.driver.program { JacProgram }
import from jaclang.compiler.passes.pyast_load_pass { build_python_module }
import from jaclang.compiler.tools.jac_formatter_pass { unparse_module }
import from jaclang.project.textio { read_file_with_encoding }
import from jaclang.project.tomlio { MalformedJacTomlError, read_toml_with_encoding }
import tomllib;

glob FIXTURES = os.path.join(JAC_ROOT, "tests", "language", "fixtures"),
     EXAMPLES = os.path.join(JAC_ROOT, "examples");

# Helper function to create files within tests
"""Create a temporary Jac file in a specific directory."""
def create_temp_jac_file(
    content: str, dir_path: str, filename: str = "test_mod.jac"
) -> str {
    full_path = os.path.join(dir_path, filename);
    os.makedirs(os.path.dirname(full_path), exist_ok=True);
    with open(full_path, "w") as f {
        f.write(content);
    }
    return full_path;
}

"""Convert a Python fixture to Jac, returning the module and its source."""
def py_to_jac(name: str) -> tuple[uni.Module, str] {
    Jac.attach_program(JacProgram());
    path = os.path.join(FIXTURES, name);
    with open(path) as f {
        source = f.read();
    }
    mod = build_python_module(
        uni.PythonModuleAst(py_ast.parse(source), orig_src=uni.Source(source, path))
    );
    return (mod, unparse_module(mod));
}

# -- PyastBuildPass / py2jac tests --
test "py2jac renders each fixture's constructs" {
    rows: list[tuple[str, list[str]]] = [
        (
            "pyfunc_1.py",
            [
                "def greet2(**kwargs: any) -> None {",
                'assert (x == 5) , "x should be equal to 5";',
                "if not (x == y) {",
                "squares_dict = {x: (x ** 2) for x in numbers};",
                '\n"""Say hello"""\n@my_decorator\n\ndef say_hello() -> object {'
            ]
        ),
        (
            "pyfunc_2.py",
            [
                "class X {\n    with entry {\n        a_b = 67;",
                "br = b'Hello\\\\\\\\nWorld'",
                "class Circle {\n    def init(self: Circle, radius: float",
                "`node = 90;\n    print(`node);\n"
            ]
        ),
        (
            "pyfunc_3.py",
            [
                "if (0 <= x <= 5) {",
                "  case _:\n",
                " case Point(x = int(a), y = 0):\n",
                "class Sample {\n    def init"
            ]
        ),
        (
            "py2jac.py",
            [
                "match Container(inner=Inner(x=a, y=b)) {\n",
                "case Container(inner = Inner(x = a, y = 0)):\n",
                "case Container(inner = Inner(x = a, y = b)):\n",
                "case _:\n"
            ]
        ),
        ("py2jac_metaclass.py", ["class Foo(Base, metaclass=Meta)"]),
        (
            "py2jac_params.py",
            [
                "def isinstance(`obj: object, class_or_tuple: _ClassInfo, /) -> bool {",
                "def len(`obj: Sized, astt: object, /, z: int, j: str, a: int = 90) -> int {"
            ]
        ),
        ("py2jac_empty.py", []),
        ("py2jac_augassign_doc.py", ["x += 2;", '"""inner doc"""; def inner()']),
        ("py_namedexpr.py", ["(x := 10)"]),
        (
            "py_bool_expr.py",
            [
                "(prev_token_index is None)",
                "(next_token_index is None)",
                "(tok[0] > change_end_line)",
                "(tok[0] == change_end_line)",
                "(tok[1] > change_end_char)"
            ]
        )
    ];
    missing: dict[str, list[str]] = {};
    outputs: dict[str, str] = {};
    for (name, wants) in rows {
        (mod, output) = py_to_jac(name);
        assert isinstance(mod, uni.Module) , name;
        outputs[name] = output;
        lost = [
            w
            for w in wants
            if w not in output
        ];
        if lost {
            missing[name] = lost;
        }
    }
    assert missing == {};
    assert outputs["pyfunc_1.py"].count("with entry {") == 14;
}

test "py2jac output runs with the Python program's results" {
    (_, binop) = py_to_jac("pyfunc_binop.py");
    with tempfile.NamedTemporaryFile(mode="w", suffix=".jac", delete=False) as tmp {
        tmp.write(binop);
        tmp_path = tmp.name;
    }
    out = io.StringIO();
    try {
        with redirect_stdout(out) {
            Jac.attach_program(JacProgram());
            execution.run(tmp_path);
        }
    } finally {
        os.unlink(tmp_path);
    }
    for line in ["2 7 75 80 -15", "0 0 0 0", "-2 -25 2", "False False True True"] {
        assert line in out.getvalue() , line;
    }

    # Reassignments must not become `let` shadows, or the loop and branch
    # results below are lost.
    (_, reassign) = py_to_jac("py2jac_reassign.py");
    assert "let found = True" not in reassign;
    assert (
        "let status = " not in reassign.split("let status = ")[2]
            if reassign.count("let status = ") > 1
            else True
    );
    out = io.StringIO();
    with redirect_stdout(out) {
        Jac.jac_import(target="py2jac_reassign", base_path=FIXTURES);
    }
    assert "All tests passed!" in out.getvalue() , out.getvalue();

    out = io.StringIO();
    with redirect_stdout(out) {
        Jac.attach_program(JacProgram());
        transform.py2jac(os.path.join(FIXTURES, "funccall_genexpr.py"));
    }
    assert "result = total((x * x) for x in range(5));" in out.getvalue();
}

# -- Tests requiring special Python infrastructure --
test "deep imports interp mode" {
    Jac.set_base_path(FIXTURES);
    Jac.attach_program(JacProgram());
    # Clear any cached module from previous test runs
    for mod_name in list(sys.modules.keys()) {
        if "deep_import_interp" in mod_name {
            del sys.modules[mod_name];
        }
    }
    # Delete JIR cache files to force recompilation
    cache_dir = get_jir_cache_dir() / "modules";
    if cache_dir.exists() {
        for cache_file in cache_dir.rglob("*deep_import*") {
            cache_file.unlink();
        }
    }
    # Also clear project-local cache (used when jac.toml is present)
    cp = get_module_cache_path(os.path.join(FIXTURES, "deep_import_interp.jac"));
    if cp.exists() {
        cp.unlink();
    }

    captured = io.StringIO();
    with redirect_stdout(captured) {
        Jac.jac_import("deep_import_interp", base_path=FIXTURES);
    }
    stdout_value = captured.getvalue();
    # An import compiled by the kernel leaves no tree in the host's hub, so
    # the import is checked by what it ran.
    assert "one level deeperslHello World!" in stdout_value;

    Jac.set_base_path(FIXTURES);
    Jac.attach_program((prog := JacProgram()));
    prog.compile(os.path.join(FIXTURES, "deep_import_interp.jac"));
    # Main module must be in the hub. Typed-tree inference resolves imports
    # during analysis, so transitive imports may also appear; assert
    # presence rather than exact count (same contract as jac_import above).
    assert os.path.join(FIXTURES, "deep_import_interp.jac")
        in Jac.get_program().mod.hub;
}

test "deep outer imports from loc" {
    Jac.attach_program(JacProgram());
    captured = io.StringIO();
    with redirect_stdout(captured) {
        original_cwd = os.getcwd();
        os.chdir(os.path.join(FIXTURES, "deep", "deeper"));
        try {
            execution.run("deep_outer_import.jac");
        } finally {
            os.chdir(original_cwd);
        }
    }
    stdout_value = captured.getvalue();
    assert "one level deeperslHello World!" in stdout_value;
    assert "module 'pyfunc' from " in stdout_value;
}

test "list methods" {
    Jac.set_base_path(FIXTURES);
    Jac.attach_program(JacProgram());
    sys.modules.pop("foo", None);
    sys.modules.pop("bar", None);
    captured = io.StringIO();
    with redirect_stdout(captured) {
        Jac.jac_import("foo", base_path=FIXTURES);
    }
    stdout_value = captured.getvalue();

    assert "Module: foo" in stdout_value;
    assert "Module: bar" in stdout_value;
    assert "Walkers in bar:\n  - Walker: bar_walk" in stdout_value;
    assert "Nodes in bar:\n  - Node: Item" in stdout_value;
    assert "Edges in bar:\n  - Edge: Link" in stdout_value;
    assert "Item value: 0" in stdout_value;
    assert "Created 5 items." in stdout_value;
}

test "introspection lists archetypes" {
    # Guards JacIntrospection._list_members_of, which calls inspect.getmembers:
    # runtime.jac must keep `import inspect` (a bare `from inspect import getfile`
    # does not bind the module) or list_walkers/nodes/edges raise NameError.
    import from jaclang.runtime.archetype {
        WalkerArchetype,
        NodeArchetype,
        EdgeArchetype
    }
    import types;

    mod = types.ModuleType("_introspect_probe");
    class ProbeWalk(WalkerArchetype) {}
    class ProbeNode(NodeArchetype) {}
    class ProbeEdge(EdgeArchetype) {}
    for cls in [ProbeWalk, ProbeNode, ProbeEdge] {
        cls.__module__ = "_introspect_probe";
        setattr(mod, cls.__name__, cls);
    }
    Jac.loaded_modules["_introspect_probe"] = mod;
    try {
        assert Jac.list_walkers("_introspect_probe") == ["ProbeWalk"];
        assert Jac.list_nodes("_introspect_probe") == ["ProbeNode"];
        assert Jac.list_edges("_introspect_probe") == ["ProbeEdge"];
    } finally {
        Jac.loaded_modules.pop("_introspect_probe", None);
    }
}

test "walker dynamic update" {
    _tmpdir = tempfile.mkdtemp();
    Jac.set_base_path(_tmpdir);
    Jac.attach_program(JacProgram());
    sys.modules.pop("bar", None);
    bar_file_path = os.path.join(FIXTURES, "bar.jac");
    update_file_path = os.path.join(FIXTURES, "walker_update.jac");
    captured = io.StringIO();
    with redirect_stdout(captured) {
        execution.run(target=bar_file_path, entry_name="bar_walk", args=[]);
    }
    stdout_value = captured.getvalue();
    expected_output = "Created 5 items.";
    assert expected_output in stdout_value.split("\n");
    # Define the new behavior to be added (using entry since exits are deferred
    # and won't run when disengage is called during child traversal)
    new_behavior = """
    # New behavior added during runtime
    can announce with Root entry {
        "bar_walk has been updated with new behavior!" |> print;
        }
    }
    """;

    # Backup the original file content
    with open(bar_file_path) as bar_file {
        original_content = bar_file.read();
    }

    # Update the bar.jac file with new behavior
    with open(bar_file_path, "r+") as bar_file {
        content = bar_file.read();
        last_brace_index = content.rfind("}");
        if last_brace_index != -1 {
            updated_content = content[:last_brace_index] + new_behavior;
            bar_file.seek(0);
            bar_file.write(updated_content);
            bar_file.truncate();
        }
    }

    captured2 = io.StringIO();
    old_stdout2 = sys.stdout;
    sys.stdout = captured2;
    try {
        # Reset state for dynamic update test
        Jac.loaded_modules.clear();
        Jac.attach_program(JacProgram());
        execution.run(target=update_file_path);
        stdout_value2 = captured2.getvalue();
        expected_output2 = "bar_walk has been updated with new behavior!";
        assert expected_output2 in stdout_value2.split("\n");
    } finally {
        sys.stdout = old_stdout2;
        # Restore the original content of bar.jac
        with open(bar_file_path, "w") as bar_file {
            bar_file.write(original_content);
        }
        shutil.rmtree(_tmpdir, ignore_errors=True);
    }
}

test "import jac module from a site-packages dir on sys.path" {
    # A project's .jac/venv site-packages is placed on sys.path (as _jac_finder
    # does), so a .jac module installed there must be importable. This is the
    # hermetic replacement for the old site.getsitepackages() lookup.
    Jac.attach_program(JacProgram());
    with tempfile.TemporaryDirectory() as tmpdir {
        mock_site_dir = os.path.join(tmpdir, "site-packages");
        os.makedirs(mock_site_dir);
        site_mod_content = 'with entry { "Site package module loaded!" |> print; }';
        create_temp_jac_file(site_mod_content, mock_site_dir, "site_pkg_mod.jac");
        importer_content = "import site_pkg_mod;";
        _ = create_temp_jac_file(importer_content, tmpdir, "importer_site.jac");
        sys.path.insert(0, mock_site_dir);
        captured = io.StringIO();
        old_stdout = sys.stdout;
        sys.stdout = captured;
        original_cwd = os.getcwd();
        try {
            Jac.jac_import("importer_site", base_path=tmpdir);
        } finally {
            os.chdir(original_cwd);
            sys.stdout = old_stdout;
            if mock_site_dir in sys.path {
                sys.path.remove(mock_site_dir);
            }
        }
        stdout_value = captured.getvalue();
        assert "Site package module loaded!" in stdout_value;
    }
}

test "host site-packages are NOT consulted for jac imports" {
    # Hermeticity: a .jac module reachable only via the host's system/user
    # site-packages (and NOT on sys.path) must be unresolvable -- third-party
    # code lives only in the project venv.
    Jac.attach_program(JacProgram());
    with tempfile.TemporaryDirectory() as tmpdir {
        host_site = os.path.join(tmpdir, "host-site-packages");
        os.makedirs(host_site);
        create_temp_jac_file(
            'with entry { "LEAKED!" |> print; }', host_site, "host_only_mod.jac"
        );
        importer_content = "import host_only_mod;";
        _ = create_temp_jac_file(importer_content, tmpdir, "importer_host.jac");
        original_cwd = os.getcwd();
        raised = False;
        with patch("site.getsitepackages", return_value=[host_site]), patch(
            "site.getusersitepackages", return_value=host_site
        ) {
            try {
                Jac.jac_import("importer_host", base_path=tmpdir);
            } except Exception {
                raised = True;
            } finally {
                os.chdir(original_cwd);
            }
        }
        assert raised , "Module in host site-packages should NOT be importable";
    }
}

test "import from jacpath" {
    Jac.attach_program(JacProgram());
    with tempfile.TemporaryDirectory() as tmpdir {
        # Simulate JACPATH directory
        jacpath_dir = os.path.join(tmpdir, "jaclibs");
        os.makedirs(jacpath_dir);
        # Create a module in the JACPATH directory
        jacpath_mod_content = 'with entry { "JACPATH module loaded!" |> print; }';
        create_temp_jac_file(jacpath_mod_content, jacpath_dir, "jacpath_mod.jac");
        # Create the importing script in a different location
        script_dir = os.path.join(tmpdir, "scripts");
        os.makedirs(script_dir);
        importer_content = "import jacpath_mod;";
        _ = create_temp_jac_file(importer_content, script_dir, "importer.jac");
        # Set JACPATH environment variable and run
        original_jacpath = os.environ.get("JACPATH");
        os.environ["JACPATH"] = jacpath_dir;
        captured = io.StringIO();
        old_stdout = sys.stdout;
        sys.stdout = captured;
        original_cwd = os.getcwd();
        os.chdir(script_dir);
        try {
            execution.run("importer.jac");
        } finally {
            os.chdir(original_cwd);
            sys.stdout = old_stdout;
            # Clean up environment variable
            if original_jacpath is None {
                if "JACPATH" in os.environ {
                    del os.environ["JACPATH"];
                }
            } else {
                os.environ["JACPATH"] = original_jacpath;
            }
        }
        stdout_value = captured.getvalue();
        assert "JACPATH module loaded!" in stdout_value;
    }
}

test "import jac from py" {
    Jac.attach_program(JacProgram());
    captured = io.StringIO();
    with redirect_stdout(captured) {
        jac_from_py_mod = importlib.import_module(
            "tests.language.fixtures.jac_from_py"
        );
        jac_from_py_mod.main();
    }

    stdout_value = captured.getvalue();
    assert (
        stdout_value
        == "Value: -1\nValue: 0\nValue: 1\nValue: 2\nValue: 3\nValue: 4"
        "\nValue: 5\nValue: 6\nValue: 7\nFinal Value: 8\nDone walking.\n"
    );
}

test "a fixture with a runtime misuse exits 1 and says why" {
    rows: list[tuple[str, list[str]]] = [
        ("here_usage_error.jac", ["'here' is not defined"]),
        ("by_operator.jac", ["by", "requires", "visitable"])
    ];
    for (name, wants) in rows {
        Jac.attach_program(JacProgram());
        out = io.StringIO();
        with redirect_stdout(out), redirect_stderr(out) {
            result = execution.run(os.path.join(FIXTURES, name));
        }
        assert result == 1 , name;
        lost = [
            w
            for w in wants
            if w not in out.getvalue().lower()
        ];
        assert lost == [] , (name, lost, out.getvalue());
    }
}

# -- read_file_with_encoding / read_toml_with_encoding tests --
"""Write bytes to a temp file and return its path."""
def temp_file(data: bytes, suffix: str = "") -> str {
    with tempfile.NamedTemporaryFile(suffix=suffix, delete=False) as f {
        f.write(data);
        return f.name;
    }
}

test "read file with encoding decodes each encoding and falls back to utf-16" {
    texts: list[tuple[str, str]] = [
        ("Hello, \u4e16\u754c! \U0001f30d Testing UTF-8 encoding.", "utf-8"),
        ("Hello, \u4e16\u754c! UTF-16 encoding test.", "utf-16"),
        ("Hello, UTF-8 BOM test! \U0001f680", "utf-8-sig"),
        (
            "Special chars: \u00e5\u00e4\u00f6 \u00f1 \u00fc \u00e7 \u00e9\nSymbols: \u00a9\u00ae\u2122 \u00a7\u00b6\u2020\u2021\u2022\nMath: \u2211\u220f\u222b\u221a\u00b1\u2264\u2265\u2260\nArrows: \u2190\u2192\u2191\u2193\u2194\nEmoji: \U0001f600\U0001f60d\U0001f389\U0001f525\U0001f4af\n",
            "utf-8"
        )
    ];
    rows: list[tuple[bytes, str]] = [(text.encode(enc), text) for (text, enc) in texts];
    # Not valid UTF-8; the FF FE mark makes it decode as UTF-16 LE.
    rows.append(
        (bytes([0xFF, 0xFE, 0x00, 0x48, 0x65, 0x6C, 0x6C, 0x6F]), "\u4800\u6c65\u6f6c")
    );
    wrong: dict[int, tuple[str, str]] = {};
    for (i, (data, want)) in enumerate(rows) {
        path = temp_file(data);
        try {
            got = read_file_with_encoding(path);
        } finally {
            os.unlink(path);
        }
        if got != want {
            wrong[i] = (got, want);
        }
    }
    assert wrong == {};
}

test "read toml with encoding parses each encoding and names a malformed file" {
    rows: list[tuple[str, str, dict[str, object]]] = [
        (
            'name = "demo"\nversion = "1.0.0"\n\n[deps]\npkg = "^1.0"\n',
            "utf-8",
            {"name": "demo", "version": "1.0.0", "deps": {"pkg": "^1.0"}}
        ),
        (
            'description = "hello \u2013 world"\n',
            "utf-8-sig",
            {"description": "hello \u2013 world"}
        ),
        ('name = "utf16-encoded"\n', "utf-16", {"name": "utf16-encoded"})
    ];
    wrong: dict[int, tuple[object, object]] = {};
    for (i, (text, encoding, want)) in enumerate(rows) {
        path = temp_file(text.encode(encoding), ".toml");
        try {
            got = read_toml_with_encoding(path);
        } finally {
            os.unlink(path);
        }
        if got != want {
            wrong[i] = (got, want);
        }
    }
    assert wrong == {};

    path = temp_file(b"this is not valid toml [[[\n", ".toml");
    raised: MalformedJacTomlError | None = None;
    try {
        read_toml_with_encoding(path);
    } except MalformedJacTomlError as exc {
        raised = exc;
    } finally {
        os.unlink(path);
    }
    assert isinstance(raised, tomllib.TOMLDecodeError);
    assert raised.file_path == path;
}
