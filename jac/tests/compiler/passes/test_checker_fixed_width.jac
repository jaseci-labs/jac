"""Check-time contract for the fixed-width numeric types (#8532).

`i8 u8 i16 u16 i32 u32 i64 u64 f32 f64` are real types with one lattice:
widening is implicit only when it is value-preserving, everything else is a
checked cast. The checker enforces that contract and reports it with four
codes, each pinned here with its line and column:

  E1126  an int literal outside the target's range
  E1127  a narrowing (or sign-changing) implicit conversion
  E1128  a binary operator whose operands have no common fixed-width type
  E1129  unary minus on an unsigned operand

The same program must check identically on the server and native lanes.
"""

import os;
import from tests.support { TESTS_DIR }
import from jaclang.compiler.driver.program { JacProgram }
import from jaclang.compiler.driver.compile_options { CompileOptions }

glob VIRTUAL_PATH: str = os.path.join(
         TESTS_DIR, "compiler", "passes", "fixtures", "checker", "_fw_inline.jac"
     );

"""Type-check `source` on one lane; return (code, line, col) per diagnostic."""
def check(source: str, space: str = "server") -> list[tuple[any, ...]] {
    prog = JacProgram();
    prog.compile(
        file_path=VIRTUAL_PATH,
        use_str=source,
        options=CompileOptions(no_cgen=True, force_codespace=space)
    );
    out: list[tuple[any, ...]] = [];
    for alrt in prog.errors_had {
        if alrt.code is None {
            continue;
        }
        out.append((alrt.code.code, alrt.loc.first_line, alrt.loc.col_start));
    }
    return out;
}

"""The rows whose diagnostics differ from what they expect, as
{"row <index> <lane>": (got, want)}; every row is checked on each lane."""
def wrong_rows(
    rows: list[tuple[str, list[tuple[any, ...]]]], lanes: tuple[str, ...] = ("server", )
) -> dict[str, any] {
    wrong: dict[str, any] = {};
    for (i, (src, want)) in enumerate(rows) {
        for space in lanes {
            got = check(src, space);
            if got != want {
                wrong[f"row {i} {space}"] = (got, want);
            }
        }
    }
    return wrong;
}

# ── literal range (E1126, E1130) ──────────────────────────────────
test "E1126/E1130: a literal must fit the range of the type it lands in" {
    rows: list[tuple[str, list[tuple[any, ...]]]] = [
        # above and below the range of u8, reported at the literal
        ("with entry {\n    x: u8 = 300;\n}\n", [("E1126", 2, 13)]),
        ("with entry {\n    x: u8 = -1;\n}\n", [("E1126", 2, 13)]),
        # the boundaries fit; one past them does not
        (
            "with entry {\n"
            "    a: i8 = -128;\n"
            "    b: i8 = 127;\n"
            "    c: u16 = 65535;\n"
            "    d: u64 = 18446744073709551615;\n"
            "    e: i64 = -9223372036854775808;\n"
            "}\n",
            []
        ),
        (
            "with entry {\n"
            "    a: i8 = 128;\n"
            "    b: i8 = -129;\n"
            "    c: u64 = 18446744073709551616;\n"
            "}\n",
            [("E1126", 2, 13), ("E1126", 3, 13), ("E1126", 4, 14)]
        ),
        # call arguments, returns and has defaults
        (
            "def takes_u8(x: u8) -> u8 {\n"
            "    return 256;\n"
            "}\n"
            "obj Pixel {\n"
            "    has r: u8 = 999;\n"
            "}\n"
            "with entry {\n"
            "    takes_u8(300);\n"
            "}\n",
            [("E1126", 2, 12), ("E1126", 5, 17), ("E1126", 8, 14)]
        ),
        # a literal cast argument
        (
            "with entry {\n    x: u8 = u8(300);\n    y: i8 = i8(-129);\n}\n",
            [("E1126", 2, 16), ("E1126", 3, 16)]
        ),
        # a float literal the type can hold, precision loss included
        ("with entry {\n    a: f32 = 0.1;\n    b: f64 = 1e300;\n}\n", []),
        ("with entry {\n    a: f32 = 3.4e38;\n    b: f32 = -3.4e38;\n}\n", []),
        # a float literal past the range becomes inf at run time: E1130, not silence
        (
            "with entry {\n"
            "    a: f32 = 1e60;\n"
            "    b: f64 = 1e400;\n"
            "    c: f32 = 340282400000000000000000000000000000000000.0;\n"
            "}\n",
            [("E1130", 2, 14), ("E1130", 3, 14), ("E1130", 4, 14)]
        ),
        # an int literal past 64 bits is judged by the target's own range: a float
        # holds it, a u64 holds it up to 2**64 - 1, parentheses change nothing
        (
            "with entry {\n"
            "    a: f64 = 9223372036854775808;\n"
            "    b: f32 = 123456789012345678901234567890;\n"
            "    c: f64 = -0x_FFFF_FFFF_FFFF_FFFF_FFFF;\n"
            "    d: u64 = (18446744073709551615);\n"
            "    e: u64 = +0xFFFF_FFFF_FFFF_FFFF;\n"
            "    g: f64 = -18446744073709551615;\n"
            "}\n",
            []
        ),
        # and a float the literal overflows is still E1130
        ("with entry {\n    f: f32 = " + "1" + "0" * 39 + ";\n}\n", [("E1130", 2, 14)])
    ];
    wrong = wrong_rows(rows);
    assert not wrong , wrong;
}

# The literal readers the native compiler uses never form an int past 64 bits,
# so each is pinned to the exact value. A float conversion rounds once: a radix
# literal whose 53-bit prefix sits halfway between two floats still rounds by
# its full value (`0x10000000000000801` is 2**64 + 2049, nearest 2**64 + 4096).
test "literal readers give exact 64-bit values and a once-rounded float" {
    import from jaclang.compiler.frontend.unitree {
        int_literal_float,
        int_literal_i64,
        int_literal_u64_bits
    }
    for text in [
        "0x10000000000000801",
        "0x1FFFFFFFFFFFFF",
        "0x20000000000001",
        "0x20000000000003",
        "0o7777777777777777777777777",
        "0b" + "1" * 80,
        "0x_FFFF_FFFF_FFFF_FFFF",
        "123456789012345678901234567890",
        "0x" + "F" * 300
    ] {
        exact = int(text.replace("_", ""), 0);
        want = float(exact) if exact.bit_length() <= 1024 else float("inf");
        assert int_literal_float(text) == want , text;
    }
    assert int_literal_i64("9223372036854775807") == 9223372036854775807;
    assert int_literal_i64("9223372036854775808") is None;
    assert int_literal_u64_bits("18446744073709551615") == -1;
    assert int_literal_u64_bits("18446744073709551616") is None;
}

# ── narrowing (E1127) ─────────────────────────────────────────────
test "E1127: an implicit conversion may only widen" {
    rows: list[tuple[str, list[tuple[any, ...]]]] = [
        # a sized value into a narrower parameter
        (
            "def takes_u8(x: u8) -> int {\n    return 0;\n}\n"
            "def takes_i8(x: i8) -> int {\n    return 0;\n}\n"
            "with entry {\n"
            "    a: i8 = 1;\n"
            "    b: i64 = 1;\n"
            "    n: int = 1;\n"
            "    takes_u8(a);\n"
            "    takes_i8(b);\n"
            "    takes_i8(n);\n"
            "}\n",
            [("E1127", 11, 14), ("E1127", 12, 14), ("E1127", 13, 14)]
        ),
        # int into a sized annotation narrows; sized into int is fine
        (
            "with entry {\n"
            "    n: int = 5;\n"
            "    w: i32 = n;\n"
            "    m: int = w;\n"
            "}\n",
            [("E1127", 3, 14)]
        ),
        # a unified result wider than the annotation
        (
            "with entry {\n"
            "    a: i8 = 1;\n"
            "    b: i64 = 2;\n"
            "    s: i8 = a + b;\n"
            "}\n",
            [("E1127", 4, 13)]
        ),
        # T op int yields int, so w = w + n narrows while w = w + 1 is fine
        (
            "with entry {\n"
            "    w: i32 = 1;\n"
            "    n: int = 2;\n"
            "    w = w + 1;\n"
            "    w = w + n;\n"
            "    w += 1;\n"
            "    w += n;\n"
            "}\n",
            [("E1127", 5, 9), ("E1127", 7, 10)]
        ),
        # the widening lattice is implicit
        (
            "def takes_i64(x: i64) -> int {\n    return 0;\n}\n"
            "def takes_int(x: int) -> int {\n    return 0;\n}\n"
            "def takes_f64(x: f64) -> int {\n    return 0;\n}\n"
            "def takes_i16(x: i16) -> int {\n    return 0;\n}\n"
            "def takes_float(x: float) -> int {\n    return 0;\n}\n"
            "def takes_f32(x: f32) -> int {\n    return 0;\n}\n"
            "with entry {\n"
            "    a: i8 = 1;\n"
            "    b: u64 = 1;\n"
            "    c: f32 = 1.0;\n"
            "    d: u8 = 1;\n"
            "    e: u16 = 1;\n"
            "    f: float = 1.0;\n"
            "    g: i32 = 1;\n"
            "    ok: bool = True;\n"
            "    takes_i64(a);\n"
            "    takes_f64(c);\n"
            "    takes_i16(d);\n"
            "    takes_f32(e);\n"
            "    takes_f64(g);\n"
            "    takes_float(c);\n"
            "    takes_f64(f);\n"
            "    takes_i16(ok);\n"
            "    takes_float(a);\n"
            "    h: f64 = c;\n"
            "}\n",
            []
        ),
        # u64 into int narrows: the native lane lowers int as i64, so a u64 past
        # 2^63 would arrive negative there and positive on the server
        (
            "def takes_int(x: int) -> int {\n    return 0;\n}\n"
            "with entry {\n"
            "    b: u64 = 1;\n"
            "    takes_int(b);\n"
            "    n: int = b;\n"
            "}\n",
            [("E1127", 6, 15), ("E1127", 7, 14)]
        ),
        # int and i64 are interchangeable, as are float and f64
        (
            "def takes_i64(x: i64) -> int {\n    return 0;\n}\n"
            "def takes_f64(x: f64) -> int {\n    return 0;\n}\n"
            "def takes_float(x: float) -> int {\n    return 0;\n}\n"
            "with entry {\n"
            "    n: int = 1;\n"
            "    w: i64 = 1;\n"
            "    takes_i64(n);\n"
            "    takes_f64(n);\n"
            "    takes_float(n);\n"
            "    takes_f64(w);\n"
            "    takes_float(w);\n"
            "}\n",
            []
        ),
        # a same-width sign change and the lossy float rows
        (
            "def takes_i8(x: i8) -> int {\n    return 0;\n}\n"
            "def takes_f32(x: f32) -> int {\n    return 0;\n}\n"
            "def takes_i32(x: i32) -> int {\n    return 0;\n}\n"
            "with entry {\n"
            "    a: u8 = 1;\n"
            "    b: i64 = 1;\n"
            "    c: f64 = 1.0;\n"
            "    d: float = 1.0;\n"
            "    e: i32 = 1;\n"
            "    f: u32 = 1;\n"
            "    takes_i8(a);\n"
            "    takes_f32(b);\n"
            "    takes_f32(c);\n"
            "    takes_f32(d);\n"
            "    takes_f32(e);\n"
            "    takes_i32(f);\n"
            "}\n",
            [
                ("E1127", 17, 14),
                ("E1127", 18, 15),
                ("E1127", 19, 15),
                ("E1127", 20, 15),
                ("E1127", 21, 15),
                ("E1127", 22, 15)
            ]
        ),
        # a float-kind into an int-kind stays the generic parameter error
        (
            "def takes_i8(x: i8) -> int {\n    return 0;\n}\n"
            "def takes_str(x: str) -> int {\n    return 0;\n}\n"
            "with entry {\n"
            "    f: float = 1.0;\n"
            "    a: i8 = 1;\n"
            "    takes_i8(f);\n"
            "    takes_str(a);\n"
            "}\n",
            [("E1053", 10, 14), ("E1053", 11, 15)]
        ),
        # explicit casts and wrap are accepted everywhere narrowing is refused
        (
            "def takes_u8(x: u8) -> int {\n    return 0;\n}\n"
            "with entry {\n"
            "    n: int = 300;\n"
            "    a: i8 = 1;\n"
            "    b: u8 = u8(n);\n"
            "    c: u8 = u8.wrap(n);\n"
            "    d: i8 = i8(a);\n"
            "    takes_u8(u8(a));\n"
            "    e: f32 = f32(1.5);\n"
            "    f: i32 = i32(e);\n"
            "    g: int = int(b);\n"
            "    h: float = float(c);\n"
            "}\n",
            []
        )
    ];
    wrong = wrong_rows(rows);
    assert not wrong , wrong;
}

# ── operands (E1128), unsigned negation (E1129) and bool operands ──
test "E1128/E1129: operators need a common fixed-width type" {
    rows: list[tuple[str, list[tuple[any, ...]]]] = [
        # mixed signedness at one width in arithmetic or comparison
        (
            "with entry {\n"
            "    a: u8 = 1;\n"
            "    b: i8 = 1;\n"
            "    c: u64 = 1;\n"
            "    d: i64 = 1;\n"
            "    e: i32 = 1;\n"
            "    f: u32 = 1;\n"
            "    x = a + b;\n"
            "    y = c < d;\n"
            "    z = e == f;\n"
            "}\n",
            [("E1128", 8, 9), ("E1128", 9, 9), ("E1128", 10, 9)]
        ),
        # a 64-bit int with f32 needs a cast; i16 + f32 unifies to f32
        (
            "with entry {\n"
            "    a: i64 = 1;\n"
            "    b: f32 = 1.0;\n"
            "    c: i16 = 1;\n"
            "    x = a + b;\n"
            "    y: f32 = c + b;\n"
            "    z: f32 = f32(a) + b;\n"
            "}\n",
            [("E1128", 5, 9)]
        ),
        # an in-range literal adopts the sized operand; out of range is E1126
        (
            "with entry {\n"
            "    a: u8 = 1;\n"
            "    b: i32 = 1;\n"
            "    x: u8 = a + 1;\n"
            "    y: i32 = 1 + b;\n"
            "    z = a + 300;\n"
            "    w: u8 = a & 255;\n"
            "    v: u8 = a >> 1;\n"
            "    u: i32 = b << 3;\n"
            "    q: bool = a == 0;\n"
            "}\n",
            [("E1126", 6, 13)]
        ),
        # division on any int-kind yields float; floor-div, mod and pow keep the type
        (
            "with entry {\n"
            "    a: u32 = 7;\n"
            "    b: u32 = 2;\n"
            "    x: float = a / b;\n"
            "    y: u32 = a // b;\n"
            "    z: u32 = a % b;\n"
            "    p: u32 = a ** 2;\n"
            "    q: float = a ** -1;\n"
            "}\n",
            []
        ),
        # augmented assignment on a sized target unifies like the binary form
        (
            "with entry {\n"
            "    a: u8 = 1;\n"
            "    b: i8 = 1;\n"
            "    a += 1;\n"
            "    a += b;\n"
            "}\n",
            [("E1128", 5, 5)]
        ),
        # unary minus on an unsigned operand; ~ is fine
        (
            "with entry {\n    a: u32 = 1;\n    b = -a;\n    c: u32 = ~a;\n}\n",
            [("E1129", 3, 9)]
        ),
        # bool arithmetic yields int; & | ^ between two bools stay bool
        (
            "with entry {\n"
            "    n = 2;\n"
            "    b = n > 1;\n"
            "    c = n > 5;\n"
            "    s: int = b + c;\n"
            "    d: int = b - c;\n"
            "    m: int = b * c;\n"
            "    q: int = b // c;\n"
            "    r: int = b % c;\n"
            "    h: int = b << c;\n"
            "    neg: int = -b;\n"
            "    pos: int = +b;\n"
            "    inv: int = ~b;\n"
            "    both: bool = b & c;\n"
            "    either: bool = b | c;\n"
            "    one: bool = b ^ c;\n"
            "    w: u8 = 1;\n"
            "    sized: u8 = w + b;\n"
            "}\n",
            []
        ),
        (
            "with entry {\n"
            "    n = 2;\n"
            "    b = n > 1;\n"
            "    s: bool = b + b;\n"
            "    neg: bool = -b;\n"
            "    h: bool = b << b;\n"
            "}\n",
            [("E1001", 4, 5), ("E1001", 5, 5), ("E1001", 6, 5)]
        ),
        # MIN, MAX, wrap and the wrapping_* builtins type-check with precise types
        (
            "with entry {\n"
            "    lo: i8 = i8.MIN;\n"
            "    hi: u16 = u16.MAX;\n"
            "    w: u8 = u8.wrap(300);\n"
            "    a: i8 = 100;\n"
            "    s: i8 = wrapping_add(a, a);\n"
            "    d: i8 = wrapping_sub(a, a);\n"
            "    m: i8 = wrapping_mul(a, 2);\n"
            "    n: i8 = wrapping_neg(a);\n"
            "    l: i8 = wrapping_shl(a, 1);\n"
            "    t: type = i8;\n"
            "}\n",
            []
        ),
        # wrapping_* over mismatched operands
        (
            "with entry {\n    a: i8 = 1;\n    b: u8 = 1;\n    s = wrapping_add(a, b);\n}\n",
            [("E1128", 4, 9)]
        )
    ];
    wrong = wrong_rows(rows);
    assert not wrong , wrong;
}

# ── lane parity and extern (clib) structs ─────────────────────────
test "the native lane reports exactly what the server lane reports, extern structs included" {
    rows: list[tuple[str, list[tuple[any, ...]]]] = [
        # one program with every code
        (
            "def takes_i8(x: i8) -> i8 {\n    return x;\n}\n"
            "with entry {\n"
            "    a: u8 = 300;\n"
            "    b: u8 = 1;\n"
            "    c: i8 = 1;\n"
            "    n: int = 1;\n"
            "    d = b + c;\n"
            "    e = -b;\n"
            "    takes_i8(n);\n"
            "    w: i32 = 2147483647;\n"
            "    w = w + 1;\n"
            "    ok: i8 = takes_i8(c);\n"
            "}\n",
            [("E1126", 5, 13), ("E1128", 9, 9), ("E1129", 10, 9), ("E1127", 11, 14)]
        ),
        # sized fields of an extern struct are enforced at construction
        (
            'import from m {\n'
            '    obj Color { has r: u8, g: u8, b: u8, a: u8; }\n'
            '}\n'
            'def paint(x: int) -> Color {\n'
            '    c = Color(r=x, g=3, b=300, a=u8(x));\n'
            '    return Color(x, 1, 2, 3);\n'
            '}\n',
            [("E1127", 5, 17), ("E1126", 5, 27), ("E1127", 6, 18)]
        ),
        # overloaded extern signatures resolve with literal adoption and casts
        (
            'import from "libc.so.6" {\n'
            '    def memset(s: int, c: i32, n: int) -> int;\n'
            '}\n'
            'import from "libSystem.B.dylib" {\n'
            '    def memset(s: int, c: i32, n: int) -> int;\n'
            '}\n'
            'def clear(buf: int, fill: int) -> int {\n'
            '    memset(buf, 0, 1);\n'
            '    memset(buf, i32(fill), 4);\n'
            '    return memset(buf, -1, 2);\n'
            '}\n',
            []
        ),
        # sized fields and Callable members of an extern struct are typed
        (
            'import from m {\n'
            '    obj Api { has depth: u8 = 0, get_error: Callable[[int, int], i32] = 0, free: Callable[[int], None] = 0; }\n'
            '}\n'
            'def drive(api: Api, h: int, n: int) -> int {\n'
            '    rc = api.get_error(h, h);\n'
            '    if rc != 0 {\n'
            '        api.depth = n;\n'
            '    }\n'
            '    api.depth = u8(n);\n'
            '    api.free(h);\n'
            '    d: int = api.depth;\n'
            '    return d + rc;\n'
            '}\n',
            [("E1127", 7, 21)]
        ),
        # a foreign int return keeps its declared scalar for the lattice
        (
            'import from "libc.so.6" {\n'
            '    def strlen(s: str) -> int;\n'
            '    def take(n: i32) -> i32;\n'
            '}\n'
            'def f(title: str) -> int {\n'
            '    take(strlen(title));\n'
            '    w: i32 = strlen(title);\n'
            '    n: int = strlen(title);\n'
            '    if strlen(title) == 0 {\n'
            '        return n;\n'
            '    }\n'
            '    return take(i32(strlen(title)));\n'
            '}\n',
            [("E1127", 6, 10), ("E1127", 7, 14)]
        ),
        # a Callable member of an extern struct is enforced at construction
        (
            'import from m {\n'
            '    obj VT { has size: int = 0, on_event: Callable[[i32, i32], i32] = 0; }\n'
            '}\n'
            'def cb_int(a: int, b: int) -> int {\n'
            '    return a + b;\n'
            '}\n'
            'def cb_i32(a: i32, b: i32) -> i32 {\n'
            '    return a + b;\n'
            '}\n'
            'def build -> int {\n'
            '    bad = VT(size=1, on_event=cb_int);\n'
            '    good = VT(size=1, on_event=cb_i32);\n'
            '    return 0;\n'
            '}\n',
            [("E1053", 11, 31)]
        )
    ];
    wrong = wrong_rows(rows, ("server", "native"));
    assert not wrong , wrong;
}
