"""JavaScript primitive conversions retain callable rather than constructor semantics."""

import from jaclang.compiler.passes.execution { run_walker }

import from jaclang.compiler.backends.es { EsastGenPass }
import from jaclang.compiler.driver.compile_options { CompileOptions }
import from jaclang.compiler.driver.program { JacProgram }
import from jaclang.compiler.driver.pass_driver { run_pass }
import from jaclang.compiler.passes.type_checker_pass { TypeCheckPass }
import from tests.compiler.backends.es.codegen_helpers { run_js_module }
import json;
import shutil;
import subprocess;

def compile_client(source: str) -> str {
    program = JacProgram();
    module = program.compile(
        "js_coercions.jac",
        use_str=source,
        options=CompileOptions(force_codespace="client", no_cgen=True)
    );
    run_pass(TypeCheckPass, module, program);
    run_walker(EsastGenPass, module=module, prog=program);
    assert not program.errors_had , "\n".join(
        str(error) for error in program.errors_had
    );
    return module.gen.js;
}

def run_client(source: str, assertions: str) {
    js = compile_client(source);
    if not shutil.which("node") {
        testskip("node not on PATH");
    }
    result = subprocess.run(
        [
            "node",
            "--input-type=module",
            "-e",
            'import assert from "node:assert/strict";\n' + js + "\n" + assertions
        ],
        capture_output=True,
        text=True,
        timeout=30
    );
    assert result.returncode == 0 , result.stderr + "\n" + js;
}

test "JavaScript primitive conversions do not construct wrapper objects (#9096)" {
    js = compile_client(
        """
def boolean_value(value: any) -> bool { return Boolean(value) as bool; }
def number_value(value: any) -> float { return Number(value); }
def string_value(value: any) -> str { return String(value); }
"""
    );
    for name in ["Boolean", "Number", "String"] {
        assert "new " + name + "(" not in js , js;
        assert "return " + name + "(value);" in js , js;
    }
}

test "coercions and aliases return primitives and preserve JavaScript truthiness" {
    run_client(
        """
def boolean_value(value: any) -> bool { return Boolean(value) as bool; }
def boolean_alias(value: any) -> bool { convert = Boolean; return convert(value); }
def number_value(value: any) -> float { convert = Number; return convert(value); }
def string_value(value: any) -> str { convert = String; return convert(value); }
def defaults -> list[bool | float | str] { return [Boolean(), Number(), String()]; }
def helpers -> list[bool | float | str] {
    numeric = Number;
    text = String;
    return [numeric.isInteger(2), numeric.isFinite(0), numeric.parseInt("12", 10),
            text.fromCharCode(65), text.fromCodePoint(66)];
}
""",
        """
for (const value of [false, 0, "", null, undefined, NaN]) {
    assert.equal(boolean_value(value), false);
    assert.equal(boolean_alias(value), false);
}
for (const value of [true, 1, "x", [], {}, Object.create({endpoint: "push"})]) {
    assert.equal(boolean_value(value), true);
    assert.equal(boolean_alias(value), true);
}
assert.equal(number_value(0), 0);
assert.equal(number_value("12"), 12);
assert.equal(string_value(""), "");
assert.equal(string_value(12), "12");
assert.deepEqual(defaults(), [false, 0, ""]);
assert.deepEqual(helpers(), [true, true, 12, "A", "B"]);
"""
    );
}

test "classes shadowing coercion names remain constructors" {
    run_client(
        """
obj Boolean { has value: int; }
obj Number { has value: int; }
obj String { has value: int; }
def construct -> list[int] {
    boolean_class = Boolean;
    return [boolean_class(1).value, Number(2).value, String(3).value];
}
""",
        'assert.deepEqual(construct(), [1, 2, 3]);'
    );
}

"""A u64 literal past the signed 64-bit top becomes a BigInt spelled from its
source text: the compiler, which may run as the native kernel, holds no wider
int. JavaScript allows an underscore only between digits, so the one Jac allows
right after a radix prefix is dropped."""
test "a wide u64 literal is a BigInt JavaScript can parse" {
    js = compile_client(
        """
def top -> u64 { return 0x_FFFF_FFFF_FFFF_FFFF; }
def paren -> u64 { return (18446744073709551615); }
def small -> u64 { return 0x_10; }
"""
    );
    assert "0xFFFF_FFFF_FFFF_FFFFn" in js , js;
    assert "0x_" not in js , js;
    assert "18446744073709551615n" in js , js;
    if shutil.which("node") {
        run_client(
            """
def top -> u64 { return 0x_FFFF_FFFF_FFFF_FFFF; }
def paren -> u64 { return (18446744073709551615); }
""",
            "assert.equal(top(), 18446744073709551615n);\nassert.equal(paren(), 18446744073709551615n);"
        );
    }
}

"""Client f-string format specs follow Python's format-spec mini-language
(#11113): fill, sign, `#`, zero padding and grouping were dropped, so
f"{hour:02d}" showed " 9" in the browser."""
test "client f-string format specs match Python" {
    cases = [
        (9, "02d"),
        (5, "03d"),
        (-3, "05d"),
        (42, "+d"),
        (42, " d"),
        (5, "x<4"),
        (255, "#x"),
        (255, "#X"),
        (5, "#b"),
        (1234567, ",d"),
        (1234567, "_d"),
        (5, "08,d"),
        (255, "#010x"),
        (65, "c"),
        (3.14159, "06.2f"),
        (1234567.891, ",.2f"),
        (-2.5, "+.3f"),
        (2.5, ".0f"),
        (0.125, ".2f"),
        (1234567.891, "*>14,.2f"),
        (0.000123456, ".2e"),
        (3.14159, ".3g"),
        (100.0, "#.3g"),
        (12.0, ".3"),
        (0.5, ".1%"),
        (-0.0, ".1f"),
        ("ab", "5"),
        ("ab", ">5"),
        ("ab", "*^6"),
        ("hello", ".2"),
        ("ab", "05"),
        (1234.5, "n"),
        (1234, "n"),
        (1.0, "#.0f"),
        (1.0, "#.0e"),
        (1.0, "#.0%"),
        (5, "=08,d"),
        (5, "0=8,d"),
        (-5, "0=8,d"),
        (5, "0>8,d"),
        (1.5e-10, ".2g"),
        (1e-05, ">8"),
        (1.25e+22, ",.0f"),
        ("😀", ".1s"),
        ("😀", "5"),
        ("a", "😀>4"),
        (1e+307, "%"),
        (1e+307, ".17g"),
        (1e+23, ".17g"),
        (0.1, ".120f"),
        (5e-324, ".3e"),
        (True, ">5"),
        (False, ".1f"),
        (-0.001, "z.1f"),
        (-0.001, "z.1e")
    ];
    calls = [
        "format(" + repr(value) + ", " + repr(spec) + ")" for (value, spec) in cases
    ];
    (hour, minute, price) = (9, 0, 1234.5);
    if not shutil.which("node") {
        testskip("node not on PATH");
    }
    js = compile_client(
        "def probe -> list[str] { return ["
            + ", ".join(calls)
            + "]; }\n"
            + 'def clock -> str { (hour, minute, price) = (9, 0, 1234.5); '
            + 'return f"{hour:02d}:{minute:02d} {price:,.2f}"; }'
    );
    result = run_js_module(
        'import assert from "node:assert/strict";\n'
            + js
            + "\nassert.deepEqual(probe(), "
            + json.dumps([format(value, spec) for (value, spec) in cases])
            + ");\nassert.equal(clock(), "
            + json.dumps(f"{hour:02d}:{minute:02d} {price:,.2f}")
            + ");"
    );
    assert result.returncode == 0 , result.stderr;
}
