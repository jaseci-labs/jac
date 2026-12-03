"""bytes methods natively and in Python: hex, fromhex, case, strip, affix removal,
split, rsplit, splitlines, replace and join, including the optional-argument shapes."""
def hexed(data: bytes) -> str {
    return data.hex();
}

def checks(data: bytes) -> str {
    out = "";
    for flag in [
        data.isalnum(),
        data.isalpha(),
        data.isdigit(),
        data.isspace(),
        data.isascii(),
        data.islower(),
        data.isupper(),
        data.istitle()
    ] {
        out += "1" if flag else "0";
    }
    return out;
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

def expanded(data: bytes) -> str {
    return data.expandtabs(4).hex()
        + " "
        + data.expandtabs().hex()
        + " "
        + data.expandtabs(0).hex();
}

def big_tabs(data: bytes, size: int) -> str {
    try {
        return data.expandtabs(size).hex();
    } except OverflowError as err {
        return str(err);
    }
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

def padded(data: bytes, width: int, fill: bytes) -> str {
    try {
        return data.ljust(width, fill).hex()
            + " "
            + data.rjust(width, fill).hex()
            + " "
            + data.center(width, fill).hex();
    } except TypeError as err {
        return str(err);
    }
}

def split_by(data: bytes, sep: (bytes | None), maxsplit: int) -> str {
    return shown(data.split(sep, maxsplit)) + " " + shown(data.rsplit(sep, maxsplit));
}

def pick_limit(log: list[str]) -> int {
    log.append("maxsplit");
    return 1;
}

def pick_sep(log: list[str]) -> bytes {
    log.append("sep");
    return b",";
}

def split_order(data: bytes) -> str {
    log: list[str] = [];
    parts = data.rsplit(maxsplit=pick_limit(log), sep=pick_sep(log));
    return shown(parts) + " " + ",".join(log);
}

def split_named(data: bytes) -> str {
    return shown(data.split(maxsplit=1))
        + " "
        + shown(data.rsplit(maxsplit=1))
        + " "
        + shown(data.rsplit(sep=b",", maxsplit=1))
        + " "
        + shown(data.split(b",", maxsplit=1));
}

def parted(data: bytes, sep: bytes) -> str {
    try {
        (head, found, tail) = data.partition(sep);
        last = data.rpartition(sep);
        return shown([head, found, tail]) + " " + shown([last[0], last[1], last[2]]);
    } except ValueError as err {
        return str(err);
    }
}

with entry {
    print(hexed(b"\x00\x7f\xffabc"));
    print(len(hexed(b"")));
    print(expanded(b"a\tbc\td\n\tx\r\ty"), b"a\tb".expandtabs(tabsize=3).hex());
    print(b"a\tb".expandtabs(-1).hex());
    print(big_tabs(b"", 2147483648), big_tabs(b"a\tb", -2147483649));
    print(big_tabs(b"a\tb", -2147483648), big_tabs(b"", 2147483647));
    back = unhexed("00 7f FF\t61");
    print(len(back), back[0], back[1], back[2], back[3]);
    print(checks(b""), checks(b"a1"), checks(b"abc"), checks(b"ABC"), checks(b"123"));
    print(checks(b" \t\x0b"), checks(b"Hi Yo"), checks(b"HEllo"), checks(b"A1B"));
    print(checks(b"They'Re"), checks(b"a\x80"), checks(b"abc1"), checks(b"a b"));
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
    print(
        b"hELLO wORLD\xe9".capitalize().hex(),
        b"".capitalize().hex(),
        b"1aB".capitalize().hex()
    );
    print(b"they're bill's a1b\xe9x".title().hex(), b"Hi wORLD\xc9".swapcase().hex());
    print(b"abZ\xe9".upper().hex(), b"ABz\xc9".lower().hex());
    print(
        b"hello".removeprefix(b"he").hex(),
        b"hello".removeprefix(b"lo").hex(),
        b"hello".removesuffix(b"lo").hex(),
        b"hello".removesuffix(b"").hex()
    );
    print(stripped(b"  a b \n", None), stripped(b"xxaxx", b"x"));
    print(padded(b"ab", 5, b"*"), padded(b"abc", 6, b"*"), padded(b"abc", 2, b"*"));
    print(
        padded(b"ab", -9223372036854775807 - 1, b"*"),
        b"-4".zfill(-9223372036854775807 - 1).hex()
    );
    print(padded(b"ab", 5, b"**"), b"ab".center(5).hex(), b"ab".ljust(4).hex());
    print(
        b"-42".zfill(6).hex(),
        b"+x".zfill(4).hex(),
        b"42".zfill(1).hex(),
        b"".zfill(3).hex()
    );
    print(shown(b"  a  b c  ".split()), split_by(b"  a  b c  ", None, 1));
    print(split_by(b"a,b,,c", b",", -1), split_by(b"a,b,,c", b",", 2));
    print(split_by(b"aaa", b"aa", -1), split_by(b"aaaaa", b"aa", 1));
    print(shown(b" a b ".rsplit()), split_by(b"  a  b c  ", None, 0));
    print(split_named(b"a b,c d"), split_named(b"x,y,z"));
    print(split_order(b"x,y,z"));
    print(b"aXbXc".replace(b"X", b"--").hex(), b"ab".replace(b"", b"-", 2).hex());
    print(
        shown(b"a\nb\r\nc\rd\n\n".splitlines()),
        shown(b"a\r\nb".splitlines(True)),
        shown(b"x\ny".splitlines(keepends=True))
    );
    print(parted(b"a,b,c", b","), parted(b"abc", b","), parted(b",ab,", b","));
    print(parted(b"a::b::c", b"::"), parted(b"ab", b""));
}

glob empty: list[bytes] = [];

with entry {
    print(b", ".join([b"a", b"b"]).hex(), len(b"x".join(empty)));
}
