def tuple_parameter(pair: tuple[int, int], seed: int) -> bool {
    return pair == (seed, seed + 1)
        and (seed, seed + 1) == pair
        and pair != (seed + 1, seed)
        and pair < (seed + 1, seed)
        and (seed + 1, seed) > pair;
}

def uneven_tuple_edges -> bool {
    big: u64 = u64(9223372036854775808);
    one: u64 = u64(1);
    return (big, ) > (one, one) and not ((big, ) < (one, one));
}

def comparison_layouts(seed: int) -> bool {
    pair: tuple[int, int] = (seed, seed + 1);
    other: tuple[int, int] = (seed + 1, seed);
    triple: tuple[int, int, int] = (seed, seed + 1, seed);
    small: set[int] = {seed};
    large: set[int] = {seed, seed + 1};
    return tuple_parameter(pair, seed)
        and pair != other
        and pair < other
        and pair < triple
        and triple >= pair
        and other > triple
        and pair != triple
        and not (triple == pair)
        and uneven_tuple_edges()
        and small < large
        and large > small
        and small != large
        and small == {seed}
        and nan_tuple_order();
}

def nan_tuple_order -> bool {
    a: float = float("nan");
    b: float = float("nan");
    na: tuple[tuple[float]] = ((a, ), );
    nb: tuple[tuple[float]] = ((b, ), );
    one: tuple[tuple[float]] = ((1.0, ), );
    also_one: tuple[tuple[float]] = ((1.0, ), );
    return not ((a, ) <= (b, ))
        and not ((a, 1.0) < (b, 2.0))
        and not (na <= nb)
        and (1.0, 2.0) < (1.0, 3.0)
        and one <= also_one;
}

def optional_arithmetic(value: int | None) -> int {
    if value is None {
        return 0;
    }
    return value + 1;
}

def optional_values(seed: int) -> bool {
    return optional_arithmetic(None) == 0 and optional_arithmetic(seed) == seed + 1;
}

def nested_literals(seed: int) -> bool {
    a: float = float("nan");
    b: float = float("nan");
    return ((seed, seed + 1), ) == ((seed, seed + 1), )
        and ((seed, seed + 1), ) < ((seed, seed + 2), )
        and ((seed, ), (seed + 1, )) >= ((seed, ), (seed, ))
        and not (((a, ), ) == ((b, ), ));
}
