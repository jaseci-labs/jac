"""String forward refs in a Python library stub resolve to types, not Literal[...].

Covers a TypeVar bound given as a string (`bound="Client"`) and a string
annotation that is not a bare name (`"Box[int]"`, `"ChunkIter[V]"`).
"""

import from py_string_forward_refs {
    Builder,
    Client,
    box_str,
    chunks,
    maybe_box,
    maybe_int,
    described,
    pick,
    keep
}

with entry {
    # bound="Client" (httpx layout): members are found through the bound.
    a: int = Client().me().ping();
    wrong_a: str = Client().me().ping();  # E1001: int, so ping was found on Client
    # bound="Builder" declared after the class: me() is solved to Builder.
    wrong_b: str = Builder().me();  # E1001: Builder, not Literal["Builder"]
    with Client() as c {
        b: int = c.ping();
        wrong_c: str = c.ping();  # E1001: int, so c is Client
    }
    # "Box[int]": a subscripted string annotation resolves to Box[int].
    d: int = box_str().get();
    wrong_d: str = box_str().get();  # E1001: int, so Box[int] kept its argument
    # "ChunkIter[V]" on __iter__: the element type survives (bytes).
    for chunk in chunks() {
        e: bytes = chunk;
        wrong_e: str = chunk;  # E1001: bytes, so the element type survived
    }
    # "Box[int] | None" and "typing.Optional[int]": unions and dotted names parse.
    wrong_f: str = maybe_box();  # E1001: Box[int] | None
    wrong_g: str = maybe_int();  # E1001: int | None
    # "the result" is not a type expression: it stays a str literal.
    h: str = described();
    # TypeVar("S", "Client", "Builder"): string constraints resolve.
    wrong_s: str = pick(Client());  # E1001: Client
    pick(1);  # int is neither constraint, so the constraints were kept
    # bound="Missing" names nothing: Unknown bound, so no false error.
    k: int = keep(1);
}
