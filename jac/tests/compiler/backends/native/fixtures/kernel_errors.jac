"""Errors raised inside formatting-kernel helpers reach the caller's except."""
def split_empty(data: &bytes) -> str {
    try {
        return str(len(data.split(b"")));
    } except ValueError {
        return "split: ValueError";
    }
}

def parse_int(text: &str) -> str {
    try {
        return str(int(text));
    } except ValueError {
        return "int: ValueError";
    }
}

def formatted(spec: &str) -> str {
    try {
        return f"{5:{spec}}";
    } except ValueError {
        return "format: ValueError";
    }
}

with entry {
    print(split_empty(b"abc"), parse_int("x1"), formatted("q"));
    print(split_empty(b""), parse_int("42"), formatted(">3"));
}
