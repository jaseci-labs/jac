"""String affixes share bounded comparison and tuple overload semantics."""
import ctypes;
import from tests.support { compile_native, native_str_func as get_sfunc }

test "string affixes support literal, held and variadic tuple candidates and bounds" {
    (eng, _) = compile_native("string_affixes.jac");
    suffix = get_sfunc(eng, "suffix", ctypes.c_bool, ctypes.c_char_p);
    prefix = get_sfunc(eng, "prefix", ctypes.c_bool, ctypes.c_char_p);
    bounds = get_sfunc(
        eng, "bounds", ctypes.c_bool, ctypes.c_char_p, ctypes.c_int64, ctypes.c_int64
    );
    empty = get_sfunc(eng, "empty", ctypes.c_bool, ctypes.c_char_p, ctypes.c_int64);
    long_suffix = get_sfunc(eng, "long_suffix", ctypes.c_bool, ctypes.c_char_p);
    named = get_sfunc(eng, "named", ctypes.c_bool, ctypes.c_char_p);
    named_bounds = get_sfunc(
        eng,
        "named_bounds",
        ctypes.c_bool,
        ctypes.c_char_p,
        ctypes.c_int64,
        ctypes.c_int64
    );
    held = get_sfunc(eng, "held", ctypes.c_bool, ctypes.c_char_p);
    for value in ["", "a.jac", "module.py", "stub.pyi", "a.p", "jaclang", "python"] {
        assert suffix(value.encode()) == value.endswith((".jac", ".py", ".pyi"));
        assert prefix(value.encode()) == value.startswith(("jac", "python"));
        assert named(value.encode()) == suffix(value.encode());
        assert held(value.encode()) == prefix(value.encode());
        assert not long_suffix(value.encode());
    }
    for start in [-20, -3, 0, 2, 6, 10] {
        for end in [-20, -1, 0, 5, 6, 10] {
            value = "xxjac!";
            assert bounds(value.encode(), start, end)
                == value.endswith(("jac", "py"), start, end);
            assert named_bounds(value.encode(), start, end)
                == bounds(value.encode(), start, end);
        }
        assert empty(b"jac", start) == "jac".endswith("", start);
    }
}
