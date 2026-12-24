"""Test: Python-congruent str.find usage must not produce W6002."""

def scan(src: str, needle: str) -> int {
    return src.find(needle);
}

def scan_from(src: str, needle: str, start: int) -> int {
    return src.find(needle, start);
}

def use_str_find {
    s = "hello world";
    i = s.find("world");
    pat = "wor";
    j = s.find(pat);
    k = s.find(pat, 2);
    print(i, j, k);
}

# an untyped receiver: the pass cannot resolve .find, so the string-argument
# rule is what keeps it quiet
def scan_untyped(src: any, needle: str) -> int {
    return src.find(needle) + src.find("x");
}
