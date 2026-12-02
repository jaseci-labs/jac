def replaced_first -> int {
    b = bytes([104, 105]);
    r = b.replace(bytes([104]), bytes([72]));
    return r[0];
}
