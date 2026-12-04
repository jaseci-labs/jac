"""Errors raised inside formatting-kernel helpers, caught by the caller."""
def split_empty(data: &bytes) -> str {
    try {
        return str(len(data.split(b"")));
    } except ValueError {
        return "caught ValueError";
    }
}

def parse_int(text: &str) -> str {
    try {
        return str(int(text));
    } except ValueError {
        return "caught ValueError";
    }
}

with entry {
    print(split_empty(b"abc"));
    print(parse_int("x1"));
    print(parse_int("42"));
}
