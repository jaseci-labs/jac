"""ord of a bytes value gives the byte, or a TypeError the caller can catch."""
def ord_of(data: &bytes) -> str {
    try {
        return str(ord(data));
    } except TypeError as err {
        return str(err);
    }
}

with entry {
    print(ord_of(b"A"), ord_of(b"\xff"));
    print(ord_of(b"ab"));
    print(ord_of(b""));
}
