"""Names a with entry block binds in any form, not only by assignment.

A for target, a with alias, an except alias, a walrus target and a match
capture each bind a name in the block, so an assignment that reads one stays
in the block after that binding. `plain` reads none of them and is still
extracted, which splits the block.
"""

with entry {
    for i in [1, 2, 3] {
        print(i);
    }
    from_for = [i];
    with open("data.txt") as handle {
        print(handle.name);
    }
    from_with = [handle];
    try {
        print(1);
    } except ValueError as err {
        print(err);
    }
    from_except = [err];
    print((n := 5));
    from_walrus = [n];
    match [1, 2] {
        case [first, *rest]:
            print(first);
    }
    from_match = [first, rest];
    plain = [1];
    print(plain);
}
