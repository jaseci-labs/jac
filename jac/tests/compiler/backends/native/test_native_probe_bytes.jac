import ctypes;
import from tests.support { compile_native, get_func }

test "native bytes of an empty list" {
    (engine, _) = compile_native("probe_bytes_empty.jac");
    got = get_func(engine, "empty_len", ctypes.c_int64)();
    assert got == 0 , got;
}

test "native bytes replace with no other kernel method in the file" {
    (engine, _) = compile_native("probe_bytes_replace_only.jac");
    got = get_func(engine, "replaced_first", ctypes.c_int64)();
    assert got == 72 , got;
}

test "native ord of one byte" {
    (engine, _) = compile_native("probe_ord_bytes.jac");
    got = [
        get_func(engine, "ord_low", ctypes.c_int64)(),
        get_func(engine, "ord_high", ctypes.c_int64)(),
        get_func(engine, "ord_literal", ctypes.c_int64)()
    ];
    assert got == [65, 255, 200] , got;
}

test "native dict[any, any] stub return" {
    (engine, _) = compile_native("probe_dict_any_stub.jac");
    got = get_func(engine, "stub_len", ctypes.c_int64)();
    assert got == 0 , got;
}
