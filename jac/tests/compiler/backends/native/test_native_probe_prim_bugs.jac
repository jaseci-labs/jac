import ctypes;
import from tests.support { compile_native, get_func }

test "native ord of a high byte" {
    (engine, _) = compile_native("probe_ord_high_byte.jac");
    assert get_func(engine, "ord_low", ctypes.c_int64)() == 65;
    assert get_func(engine, "ord_high", ctypes.c_int64)() == 255;
}

test "native slice attributes" {
    (engine, _) = compile_native("probe_slice_attrs.jac");
    assert get_func(engine, "slice_parts", ctypes.c_int64)() == 152;
}

test "native dict[any, any] return type" {
    (engine, _) = compile_native("probe_dict_any_return.jac");
    assert get_func(engine, "dict_any_len", ctypes.c_int64)() == 2;
}
