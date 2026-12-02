def slice_parts -> int {
    sl = slice(1, 5, 2);
    start: int = sl.start;
    stop: int = sl.stop;
    step: int = sl.step;
    return start * 100 + stop * 10 + step;
}
