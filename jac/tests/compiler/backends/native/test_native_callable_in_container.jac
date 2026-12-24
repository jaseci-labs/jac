"""Behavioral tests for bare functions stored in containers (native).

Regression suite for the callable-in-list crash class: `list[Callable]`
lowers its element slots to raw i8*, while the Callable read/call
convention loads a {fn, env} closure pair — so a bare code pointer stored
via a list literal, `append`/`insert`, or `lst[i] = f` was read back as a
closure box, retained through its code bytes, and called through garbage
(SIGSEGV). Stores into list slots now wrap raw functions as owned
{fn, env=null} boxes (`_wrap_fn_as_closure_value`). Dicts were never
affected — their Callable value type lowers to the closure struct, so the
centralized `_coerce_type` wrap already fired — but they are pinned here
so a future lowering change cannot regress them silently.

Every fixture function routes around a decoy (`h_bad` returns -99), so a
wrong-target dispatch can never satisfy the asserts.
"""

import ctypes;
import os;
import tempfile;
import from pathlib { Path }
import from tests.support {
    compile_native,
    get_func,
    native_build,
    native_build_fails,
    native_run
}

glob FIXTURES = Path(__file__).resolve().parent / "fixtures";

test "callable-in-list: append then index-set then call" {
    (eng, _) = compile_native("callable_in_container.jac");
    f = get_func(eng, "list_append_dispatch", ctypes.c_int64, ctypes.c_int64);
    assert f(7) == 107;
}

test "callable-in-list: list literal elements dispatch" {
    (eng, _) = compile_native("callable_in_container.jac");
    f = get_func(eng, "list_literal_dispatch", ctypes.c_int64, ctypes.c_int64);
    # h_one(4) + h_two(4) = 104 + 204.
    assert f(4) == 308;
}

test "callable-in-list: insert wraps and releases exactly once" {
    (eng, _) = compile_native("callable_in_container.jac");
    f = get_func(eng, "list_insert_dispatch", ctypes.c_int64, ctypes.c_int64);
    assert f(5) == 105;
}

test "callable-in-list: global list element dispatch" {
    (eng, _) = compile_native("callable_in_container.jac");
    f = get_func(eng, "global_list_dispatch", ctypes.c_int64, ctypes.c_int64);
    assert f(6) == 206;
}

test "callable-in-list: list of funcs passed as a param" {
    (eng, _) = compile_native("callable_in_container.jac");
    f = get_func(eng, "list_as_param", ctypes.c_int64, ctypes.c_int64);
    # h_one(3) + h_two(3) = 103 + 203.
    assert f(3) == 306;
}

test "callable value: bare fn passed as a Callable param" {
    (eng, _) = compile_native("callable_in_container.jac");
    f = get_func(eng, "fn_as_param", ctypes.c_int64, ctypes.c_int64);
    assert f(2) == 102;
}

test "callable-in-dict: literal + index-set values dispatch" {
    (eng, _) = compile_native("callable_in_container.jac");
    f = get_func(eng, "dict_dispatch", ctypes.c_int64, ctypes.c_int64);
    # h_one(1) + h_two(1) = 101 + 201.
    assert f(1) == 302;
}

test "callable-in-dict: list of dicts passed as a param" {
    (eng, _) = compile_native("callable_in_container.jac");
    f = get_func(eng, "list_of_dicts_dispatch", ctypes.c_int64, ctypes.c_int64);
    assert f(9) == 209;
}

test "callable-in-list: two rebound slots chain through each other" {
    (eng, _) = compile_native("callable_in_container.jac");
    f = get_func(eng, "chained_dispatch", ctypes.c_int64, ctypes.c_int64);
    # h_two(h_one(1)) = 200 + 101.
    assert f(1) == 301;
}

test "callable-in-any: functions read out of dict and list of any dispatch" {
    (eng, _) = compile_native("callable_in_container.jac");
    f = get_func(eng, "any_dispatch", ctypes.c_int64, ctypes.c_int64);
    assert f(3) == 303;
}

test "untyped callables: function and class values with no call signature run natively and match Python" {
    out_bin = os.path.join(tempfile.mkdtemp(), "callable_untyped");
    native_build(str(FIXTURES / "callable_untyped.jac"), out_bin, extra=["--debug"]);
    out = native_run(out_bin);
    assert out.startswith(
        "870 4 11\nHI! u 5\n2 TypeError TypeError TypeError TypeError\n"
        "7 1 TypeError TypeError [7] 30\n"
        "101 30\n330\n"
    ) , out[:400];
    assert "RC LIVE OBJECTS at exit" in out , out[-400:];
    assert "<- LEAK" not in out , out[-1500:];
}

test "callable-in-any: a keyword call with no native signature is refused with a hint" {
    out = native_build_fails(str(FIXTURES / "call_through_value_refused.jac"));
    for fn_name in ["call_any", "call_bare_keyword"] {
        assert f"demoting {fn_name} to Python-only" in out , out[-1500:];
    }
    assert "E9003" not in out , out[-1500:];
    assert "help: The callee's native type carries no call signature" in out , out[-1500:];
    assert out.count("keywords or extra arguments would be lost") == 1 , out[-1500:];
}

test "callable-in-any: a class or instance raises TypeError through a typed Callable and a bare Callable constructs the class, a boxed function keeps its identity, and a boxed closure is released" {
    out_bin = os.path.join(tempfile.mkdtemp(), "any_callable");
    native_build(str(FIXTURES / "any_callable.jac"), out_bin, extra=["--debug"]);
    out = native_run(out_bin);
    err = "TypeError: only a function stored in `any` can be called natively through a Callable\n";
    assert out.startswith(
        err * 2
            + "b\nTypeError: object is not callable\n1275\nTrue False False\n"
            + "8 7 5 True 7\n7 3\n"
    ) , out[:400];
    assert "RC LIVE OBJECTS at exit" in out , out[-400:];
    assert "<- LEAK" not in out , out[-1500:];
}
