"""bytes methods natively and in Python: hex, fromhex, case, strip, split,
replace and join, including the optional-argument shapes."""
def hexed(data: bytes) -> str {
    return data.hex();
}

def unhexed(text: str) -> bytes {
    return bytes.fromhex(text);
}

def unhex_error(text: str) -> str {
    try {
        unhexed(text);
    } except ValueError as e {
        return str(e);
    }
    return "no error";
}

def shown(parts: list[bytes]) -> str {
    out = "";
    for part in parts {
        out += "[" + part.hex() + "]";
    }
    return out;
}

def translated(data: bytes, table: (bytes | None), delete: bytes) -> str {
    try {
        return data.translate(table).hex()
            + " "
            + data.translate(table, delete).hex()
            + " "
            + data.translate(table, delete=delete).hex();
    } except ValueError as err {
        return str(err);
    }
}

def made(src: bytes, dst: bytes) -> str {
    try {
        table = bytes.maketrans(src, dst);
        return str(len(table)) + " " + table[96:100].hex();
    } except ValueError as err {
        return str(err);
    }
}

def stripped(data: bytes, chars: (bytes | None)) -> str {
    return data.strip(chars).hex()
        + " "
        + data.lstrip(chars).hex()
        + " "
        + data.rstrip(chars).hex();
}

def split_by(data: bytes, sep: (bytes | None), maxsplit: int) -> str {
    return shown(data.split(sep, maxsplit));
}

with entry {
    print(hexed(b"\x00\x7f\xffabc"));
    print(len(hexed(b"")));
    back = unhexed("00 7f FF\t61");
    print(len(back), back[0], back[1], back[2], back[3]);
    print(unhex_error("0g"));
    print(made(b"ab", b"xy"), made(b"", b""), made(b"a", b"xy"));
    print(
        translated(b"aabbc", bytes.maketrans(b"ab", b"xy"), b"b"),
        translated(b"abc", None, b"b")
    );
    print(translated(b"abc", b"x", b""), translated(b"\x00a\xff", None, b"\xff"));
    print(
        b"xaxbx".translate(None, b"x").hex(),
        b"a\x00".translate(None, delete=bytes(1)).hex()
    );
    print(b" a ".strip(None).hex(), shown(b" a b ".split(None)));
    print(unhex_error("abc"));
    print(b"abZ\xe9".upper().hex(), b"ABz\xc9".lower().hex());
    print(stripped(b"  a b \n", None), stripped(b"xxaxx", b"x"));
    print(shown(b"  a  b c  ".split()), split_by(b"  a  b c  ", None, 1));
    print(split_by(b"a,b,,c", b",", -1), split_by(b"a,b,,c", b",", 2));
    print(b"aXbXc".replace(b"X", b"--").hex(), b"ab".replace(b"", b"-", 2).hex());
}

glob empty: list[bytes] = [];

with entry {
    print(b", ".join([b"a", b"b"]).hex(), len(b"x".join(empty)));
}
