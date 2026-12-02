def ord_low -> int {
    return ord((65).to_bytes(1, "big"));
}

def ord_high -> int {
    return ord((255).to_bytes(1, "big"));
}

def ord_literal -> int {
    return ord(bytes([200]));
}
