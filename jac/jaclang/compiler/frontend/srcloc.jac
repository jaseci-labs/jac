obj Span {
    has mod_path: str = '',
        first_line: int = 0,
        last_line: int = 0,
        col_start: int = 0,
        col_end: int = 0,
        pos_start: int = 0,
        pos_end: int = 0,
        src_window: str = '',
        window_offset: int = 0,
        window_line: int = 0;

    static def make(
        mod_path: str,
        code: str,
        lines: tuple[int, int],
        cols: tuple[int, int],
        poss: tuple[int, int]
    ) -> Span;

    static def _capture_window(
        code: str, first_line: int, pos_start: int
    ) -> tuple[str, int, int];

    def __str__ -> str;
}
