"""A subscripted string annotation in Jac source resolves to the type it names."""

obj Box {
    has item: int = 0;

    def get -> int {
        return self.item;
    }
}

def boxes -> "list[Box]" {
    return [Box(item=1)];
}

with entry {
    n: int = boxes()[0].get();
    wrong_n: str = boxes();  # E1001: list[Box], not Literal["list[Box]"]
}
