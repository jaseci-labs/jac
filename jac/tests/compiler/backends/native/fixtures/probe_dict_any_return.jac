def make_dict -> dict[any, any] {
    return {"a": 1, "b": 2};
}

def dict_any_len -> int {
    d = make_dict();
    return len(d);
}
