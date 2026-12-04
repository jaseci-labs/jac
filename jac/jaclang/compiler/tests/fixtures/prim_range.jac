"""Range emitter: constructor, loops, methods (count, index, eq, contains).

Cross-backend equivalence fixture.
"""

# --- Range constructor and methods ---
def range_py -> dict[any, any] {
    # range_builtin_py
    r1: list[any] = list(range(5));
    r2: list[any] = list(range(2, 7));
    r3: list[any] = list(range(0, 10, 2));
    r4: list[any] = list(range(10, 0, -2));
    r5: list[any] = list(range(5, 5));
    r6: list[any] = list(range(10, 5));
    r7: list[any] = list(range(3, 4));

    total: int = 0;
    for i in range(5) {
        total += i;
    }

    stepped: list[any] = [];
    for i in range(1, 10, 3) {
        stepped.append(i);
    }

    countdown: list[any] = [];
    for i in range(5, 0, -1) {
        countdown.append(i);
    }

    pairs: list[any] = [];
    for i in range(3) {
        for j in range(2) {
            pairs.append(i * 10 + j);
        }
    }

    # range_methods_py
    r_m: list[any] = list(range(0, 10, 2));
    count_hit: int = r_m.count(4);
    count_miss: int = r_m.count(3);
    idx_first: int = r_m.index(0);
    idx_mid: int = r_m.index(6);
    idx_last: int = r_m.index(8);
    eq_same: bool = list(range(5)) == list(range(5));
    eq_diff_step: bool = list(range(0, 6, 2)) == list(range(0, 6, 2));
    ne_diff: bool = list(range(5)) != list(range(6));
    ne_empty: bool = list(range(0)) != list(range(5));
    contains_yes: bool = 4 in r_m;
    contains_no: bool = 3 in r_m;
    contains_start: bool = 0 in r_m;
    contains_end: bool = 8 in r_m;
    contains_past: bool = 10 in r_m;

    return {
        "r_stop": r1,
        "r_start_stop": r2,
        "r_step": r3,
        "r_neg_step": r4,
        "r_empty_eq": r5,
        "r_empty_inv": r6,
        "r_single": r7,
        "loop_sum": total,
        "loop_stepped": stepped,
        "loop_countdown": countdown,
        "loop_nested": pairs,
        "count_hit": count_hit,
        "count_miss": count_miss,
        "idx_first": idx_first,
        "idx_mid": idx_mid,
        "idx_last": idx_last,
        "eq_same": eq_same,
        "eq_diff_step": eq_diff_step,
        "ne_diff": ne_diff,
        "ne_empty": ne_empty,
        "contains_yes": contains_yes,
        "contains_no": contains_no,
        "contains_start": contains_start,
        "contains_end": contains_end,
        "contains_past": contains_past
    };
}

def range_cl -> dict[any, any] {
    r1: list[any] = list(range(5));
    r2: list[any] = list(range(2, 7));
    r3: list[any] = list(range(0, 10, 2));
    r4: list[any] = list(range(10, 0, -2));
    r5: list[any] = list(range(5, 5));
    r6: list[any] = list(range(10, 5));
    r7: list[any] = list(range(3, 4));

    total: int = 0;
    for i in range(5) {
        total += i;
    }

    stepped: list[any] = [];
    for i in range(1, 10, 3) {
        stepped.append(i);
    }

    countdown: list[any] = [];
    for i in range(5, 0, -1) {
        countdown.append(i);
    }

    pairs: list[any] = [];
    for i in range(3) {
        for j in range(2) {
            pairs.append(i * 10 + j);
        }
    }

    r_m: list[any] = list(range(0, 10, 2));
    count_hit: int = r_m.count(4);
    count_miss: int = r_m.count(3);
    idx_first: int = r_m.index(0);
    idx_mid: int = r_m.index(6);
    idx_last: int = r_m.index(8);
    eq_same: bool = list(range(5)) == list(range(5));
    eq_diff_step: bool = list(range(0, 6, 2)) == list(range(0, 6, 2));
    ne_diff: bool = list(range(5)) != list(range(6));
    ne_empty: bool = list(range(0)) != list(range(5));
    contains_yes: bool = 4 in r_m;
    contains_no: bool = 3 in r_m;
    contains_start: bool = 0 in r_m;
    contains_end: bool = 8 in r_m;
    contains_past: bool = 10 in r_m;

    return {
        "r_stop": r1,
        "r_start_stop": r2,
        "r_step": r3,
        "r_neg_step": r4,
        "r_empty_eq": r5,
        "r_empty_inv": r6,
        "r_single": r7,
        "loop_sum": total,
        "loop_stepped": stepped,
        "loop_countdown": countdown,
        "loop_nested": pairs,
        "count_hit": count_hit,
        "count_miss": count_miss,
        "idx_first": idx_first,
        "idx_mid": idx_mid,
        "idx_last": idx_last,
        "eq_same": eq_same,
        "eq_diff_step": eq_diff_step,
        "ne_diff": ne_diff,
        "ne_empty": ne_empty,
        "contains_yes": contains_yes,
        "contains_no": contains_no,
        "contains_start": contains_start,
        "contains_end": contains_end,
        "contains_past": contains_past
    };
}


def range_na -> dict[str, any] {
    r1: list[int] = list(range(5));
    r2: list[int] = list(range(2, 7));
    r3: list[int] = list(range(0, 10, 2));
    r4: list[int] = list(range(10, 0, -2));
    r5: list[int] = list(range(5, 5));
    r6: list[int] = list(range(10, 5));
    r7: list[int] = list(range(3, 4));

    total: int = 0;
    for i in range(5) {
        total += i;
    }

    stepped: list[int] = [];
    for i in range(1, 10, 3) {
        stepped.append(i);
    }

    countdown: list[int] = [];
    for i in range(5, 0, -1) {
        countdown.append(i);
    }

    pairs: list[int] = [];
    for i in range(3) {
        for j in range(2) {
            pairs.append(i * 10 + j);
        }
    }

    r_m: list[int] = list(range(0, 10, 2));
    count_hit: int = r_m.count(4);
    count_miss: int = r_m.count(3);
    idx_first: int = r_m.index(0);
    idx_mid: int = r_m.index(6);
    idx_last: int = r_m.index(8);
    eq_same: int = list(range(5)) == list(range(5));
    eq_diff_step: int = list(range(0, 6, 2)) == list(range(0, 6, 2));
    ne_diff: int = list(range(5)) != list(range(6));
    ne_empty: int = list(range(0)) != list(range(5));
    contains_yes: int = 4 in r_m;
    contains_no: int = 3 in r_m;
    contains_start: int = 0 in r_m;
    contains_end: int = 8 in r_m;
    contains_past: int = 10 in r_m;

    return {
        "r_stop": r1,
        "r_start_stop": r2,
        "r_step": r3,
        "r_neg_step": r4,
        "r_empty_eq": r5,
        "r_empty_inv": r6,
        "r_single": r7,
        "loop_sum": total,
        "loop_stepped": stepped,
        "loop_countdown": countdown,
        "loop_nested": pairs,
        "count_hit": count_hit,
        "count_miss": count_miss,
        "idx_first": idx_first,
        "idx_mid": idx_mid,
        "idx_last": idx_last,
        "eq_same": eq_same,
        "eq_diff_step": eq_diff_step,
        "ne_diff": ne_diff,
        "ne_empty": ne_empty,
        "contains_yes": contains_yes,
        "contains_no": contains_no,
        "contains_start": contains_start,
        "contains_end": contains_end,
        "contains_past": contains_past
    };
}
