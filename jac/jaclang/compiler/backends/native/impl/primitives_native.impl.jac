glob SORT_KEY_MSG: str = "comparison requires orderable key values (int, float, bool, str, bytes, tuple, list, set, or frozenset)";

impl NativeIntEmitter.emit_to_bytes(
    self: NativeIntEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if len(args) < 2 {
        return None;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    i8 = ir.IntType(8);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    zero64 = ir.Constant(i64, 0);
    one64 = ir.Constant(i64, 1);
    eight64 = ir.Constant(i64, 8);
    mask_ff = ir.Constant(i64, 0xFF);
    length = p._coerce_type(args[0], i64);
    byteorder = args[1];

    bv = p._bytes_alloc(length);
    buf = p._bytes_data_ptr(bv);

    big_str = p._make_global_string("big");
    cmp_res = p._call_str_cmp(b, byteorder, big_str, name="tb.cmp");
    is_big = b.icmp_signed("==", cmp_res, ir.Constant(i32, 0), name="tb.isbig");

    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="tb.loop");
    body_bb = func.append_basic_block(name="tb.body");
    done_bb = func.append_basic_block(name="tb.done");
    b.branch(loop_bb);
    b.position_at_start(loop_bb);
    idx = b.phi(i64, name="tb.idx");
    idx.add_incoming(zero64, entry_bb);
    at_end = b.icmp_unsigned(">=", idx, length, name="tb.atend");
    b.cbranch(at_end, done_bb, body_bb);
    b.position_at_start(body_bb);

    shift_amt = b.mul(idx, eight64, name="tb.shift");
    shifted = b.lshr(target, shift_amt, name="tb.shifted");
    byte_val = b.and_(shifted, mask_ff, name="tb.byte");
    byte_i8 = b.trunc(byte_val, i8, name="tb.i8");

    big_pos = b.sub(b.sub(length, one64, name="tb.lm1"), idx, name="tb.bigpos");
    store_pos = b.select(is_big, big_pos, idx, name="tb.pos");
    byte_ptr = b.gep(buf, [store_pos], name="tb.ptr");
    b.store(byte_i8, byte_ptr);
    next_idx = b.add(idx, one64, name="tb.next");
    idx.add_incoming(next_idx, body_bb);
    b.branch(loop_bb);
    b.position_at_start(done_bb);
    return bv;
}

impl NativeIntEmitter.emit_as_integer_ratio(
    self: NativeIntEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    b = get_builder(p);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    one = ir.Constant(i64, 1);
    tuple_type = ir.LiteralStructType([i64, i64]);
    null_ptr = ir.Constant(tuple_type.as_pointer(), None);
    size_gep = b.gep(null_ptr, [ir.Constant(i32, 1)], name="iair.sizeof.gep");
    size = b.ptrtoint(size_gep, i64, name="iair.sizeof");
    p._set_rc_ctx("as_integer_ratio", "");
    raw_ptr = b.call(p.rc_alloc_fn, [size], name="iair.alloc");
    p._clear_rc_ctx();
    tuple_ptr = b.bitcast(raw_ptr, tuple_type.as_pointer(), name="iair.ptr");
    n_ptr = b.gep(
        tuple_ptr, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="iair.n.ptr"
    );
    d_ptr = b.gep(
        tuple_ptr, [ir.Constant(i32, 0), ir.Constant(i32, 1)], name="iair.d.ptr"
    );
    b.store(target, n_ptr);
    b.store(one, d_ptr);
    tkey = "i64.i64";
    if tkey not in p.tuple_types {
        p.tuple_types[tkey] = tuple_type;
    }
    return tuple_ptr;
}

impl NativeIntEmitter.emit_bit_length(
    self: NativeIntEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    b = get_builder(p);
    i64 = ir.IntType(64);
    zero = ir.Constant(i64, 0);
    one = ir.Constant(i64, 1);

    is_neg = b.icmp_signed("<", target, zero, name="bitlen.neg");
    neg_val = b.sub(zero, target, name="bitlen.abs");
    abs_val = b.select(is_neg, neg_val, target, name="bitlen.absv");
    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="bitlen.loop");
    body_bb = func.append_basic_block(name="bitlen.body");
    done_bb = func.append_basic_block(name="bitlen.done");
    b.branch(loop_bb);
    b.position_at_start(loop_bb);
    val = b.phi(i64, name="bitlen.val");
    count = b.phi(i64, name="bitlen.count");
    val.add_incoming(abs_val, entry_bb);
    count.add_incoming(zero, entry_bb);
    is_zero = b.icmp_unsigned("==", val, zero, name="bitlen.iszero");
    b.cbranch(is_zero, done_bb, body_bb);
    b.position_at_start(body_bb);
    new_val = b.lshr(val, one, name="bitlen.shr");
    new_count = b.add(count, one, name="bitlen.inc");
    val.add_incoming(new_val, body_bb);
    count.add_incoming(new_count, body_bb);
    b.branch(loop_bb);
    b.position_at_start(done_bb);
    return count;
}

impl NativeIntEmitter.emit_bit_count(
    self: NativeIntEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    b = get_builder(p);
    i64 = ir.IntType(64);
    zero = ir.Constant(i64, 0);
    one = ir.Constant(i64, 1);

    is_neg = b.icmp_signed("<", target, zero, name="bitcnt.neg");
    neg_val = b.sub(zero, target, name="bitcnt.abs");
    abs_val = b.select(is_neg, neg_val, target, name="bitcnt.absv");
    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="bitcnt.loop");
    body_bb = func.append_basic_block(name="bitcnt.body");
    done_bb = func.append_basic_block(name="bitcnt.done");
    b.branch(loop_bb);
    b.position_at_start(loop_bb);
    val = b.phi(i64, name="bitcnt.val");
    count = b.phi(i64, name="bitcnt.count");
    val.add_incoming(abs_val, entry_bb);
    count.add_incoming(zero, entry_bb);
    is_zero = b.icmp_unsigned("==", val, zero, name="bitcnt.iszero");
    b.cbranch(is_zero, done_bb, body_bb);
    b.position_at_start(body_bb);
    bit = b.and_(val, one, name="bitcnt.bit");
    new_count = b.add(count, bit, name="bitcnt.inc");
    new_val = b.lshr(val, one, name="bitcnt.shr");
    val.add_incoming(new_val, body_bb);
    count.add_incoming(new_count, body_bb);
    b.branch(loop_bb);
    b.position_at_start(done_bb);
    return count;
}

impl NativeIntEmitter.emit_conjugate(
    self: NativeIntEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return target;
}

impl NativeIntEmitter.emit_from_bytes(
    self: NativeIntEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    if len(args) < 2 {
        return None;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    zero64 = ir.Constant(i64, 0);
    one64 = ir.Constant(i64, 1);
    eight64 = ir.Constant(i64, 8);
    bytes_obj = args[0];
    byteorder = args[1];

    if p._is_bytes_value(bytes_obj) {
        length = p._bytes_len_val(bytes_obj);
        bytes_ptr = p._bytes_data_ptr(bytes_obj);
    } else {
        length = p._call_str_len(b, bytes_obj, name="fb.len");
        bytes_ptr = bytes_obj;
    }

    big_str = p._make_global_string("big");
    cmp_res = p._call_str_cmp(b, byteorder, big_str, name="fb.cmp");
    is_big = b.icmp_signed("==", cmp_res, ir.Constant(i32, 0), name="fb.isbig");

    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="fb.loop");
    body_bb = func.append_basic_block(name="fb.body");
    done_bb = func.append_basic_block(name="fb.done");
    b.branch(loop_bb);
    b.position_at_start(loop_bb);
    idx = b.phi(i64, name="fb.idx");
    result = b.phi(i64, name="fb.result");
    idx.add_incoming(zero64, entry_bb);
    result.add_incoming(zero64, entry_bb);
    at_end = b.icmp_unsigned(">=", idx, length, name="fb.atend");
    b.cbranch(at_end, done_bb, body_bb);
    b.position_at_start(body_bb);

    byte_ptr = b.gep(bytes_ptr, [idx], name="fb.bptr");
    byte_val = b.load(byte_ptr, name="fb.byte");
    byte_i64 = b.zext(byte_val, i64, name="fb.ext");

    big_shift_idx = b.sub(b.sub(length, one64, name="fb.lm1"), idx, name="fb.bidx");
    shift_idx = b.select(is_big, big_shift_idx, idx, name="fb.sidx");
    shift_amt = b.mul(shift_idx, eight64, name="fb.shift");
    shifted = b.shl(byte_i64, shift_amt, name="fb.shifted");
    new_result = b.or_(result, shifted, name="fb.accum");
    next_idx = b.add(idx, one64, name="fb.next");
    idx.add_incoming(next_idx, body_bb);
    result.add_incoming(new_result, body_bb);
    b.branch(loop_bb);
    b.position_at_start(done_bb);
    return result;
}

impl NativeFloatEmitter.emit_is_integer(
    self: NativeFloatEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    b = get_builder(p);
    i64 = ir.IntType(64);
    assert b is not None , "Builder should be set in pass_ref";

    truncated = b.fptosi(target, i64, name="isint.trunc");
    roundtripped = b.sitofp(truncated, ir.DoubleType(), name="isint.rt");
    is_eq = b.fcmp_ordered("==", target, roundtripped, name="isint.eq");
    return b.zext(is_eq, i64, name="isint.result");
}

impl NativeFloatEmitter.emit_as_integer_ratio(
    self: NativeFloatEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    b = get_builder(p);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    f64 = ir.DoubleType();
    func = b.basic_block.function;

    floor_fn = p._get_or_declare_extern("floor", f64, [f64]);

    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="fair.loop");
    body_bb = func.append_basic_block(name="fair.body");
    done_bb = func.append_basic_block(name="fair.done");
    two = ir.Constant(f64, 2.0);
    b.branch(loop_bb);
    b.position_at_start(loop_bb);
    num_phi = b.phi(f64, name="fair.num");
    den_phi = b.phi(i64, name="fair.den");
    num_phi.add_incoming(target, entry_bb);
    den_phi.add_incoming(ir.Constant(i64, 1), entry_bb);
    floored = b.call(floor_fn, [num_phi], name="fair.floor");
    is_int = b.fcmp_ordered("==", num_phi, floored, name="fair.isint");
    b.cbranch(is_int, done_bb, body_bb);
    b.position_at_start(body_bb);
    new_num = b.fmul(num_phi, two, name="fair.num2");
    new_den = b.mul(den_phi, ir.Constant(i64, 2), name="fair.den2");
    num_phi.add_incoming(new_num, body_bb);
    den_phi.add_incoming(new_den, body_bb);
    b.branch(loop_bb);

    b.position_at_start(done_bb);
    numer = b.fptosi(num_phi, i64, name="fair.numer");
    tuple_type = ir.LiteralStructType([i64, i64]);
    null_ptr = ir.Constant(tuple_type.as_pointer(), None);
    size_gep = b.gep(null_ptr, [ir.Constant(i32, 1)], name="fair.sizeof.gep");
    size = b.ptrtoint(size_gep, i64, name="fair.sizeof");
    p._set_rc_ctx("as_integer_ratio", "");
    raw_ptr = b.call(p.rc_alloc_fn, [size], name="fair.alloc");
    p._clear_rc_ctx();
    tuple_ptr = b.bitcast(raw_ptr, tuple_type.as_pointer(), name="fair.ptr");
    n_ptr = b.gep(
        tuple_ptr, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="fair.n.ptr"
    );
    d_ptr = b.gep(
        tuple_ptr, [ir.Constant(i32, 0), ir.Constant(i32, 1)], name="fair.d.ptr"
    );
    b.store(numer, n_ptr);
    b.store(den_phi, d_ptr);
    tkey = "i64.i64";
    if tkey not in p.tuple_types {
        p.tuple_types[tkey] = tuple_type;
    }
    return tuple_ptr;
}

impl NativeFloatEmitter.emit_conjugate(
    self: NativeFloatEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return target;
}

impl NativeFloatEmitter.emit_hex(
    self: NativeFloatEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    b = get_builder(p);
    i8 = ir.IntType(8);
    i8p = i8.as_pointer();
    i64 = ir.IntType(64);
    i32 = ir.IntType(32);
    buf_size = ir.Constant(i64, 64);
    p._set_rc_ctx("float_hex", "");
    buf = p._str_alloc(b, buf_size, name="fhex.buf");
    p._clear_rc_ctx();
    fmt = p._make_global_string("%a");
    snprintf = p._get_or_declare_extern("snprintf", i32, [i8p, i64, i8p], var_arg=True);
    fhex_n32 = b.call(snprintf, [buf, buf_size, fmt, target], name="fhex.len");
    p._str_finish(b, buf, b.sext(fhex_n32, i64, name="fhex.len64"));
    return buf;
}

impl NativeFloatEmitter.emit_fromhex(
    self: NativeFloatEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    f64 = ir.DoubleType();
    i8p = ir.IntType(8).as_pointer();
    strtod_fn = p._get_or_declare_extern("strtod", f64, [i8p, i8p.as_pointer()]);
    null_ptr = ir.Constant(i8p.as_pointer(), None);
    result = b.call(strtod_fn, [args[0], null_ptr], name="fhex.result");
    return result;
}

impl NativeBoolEmitter.emit_op_and(
    self: NativeBoolEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    b = get_builder(p);
    i1 = ir.IntType(1);
    lhs = p._coerce_type(target, i1) if target.type != i1 else target;
    rhs = p._coerce_type(args[0], i1) if args[0].type != i1 else args[0];
    return b.and_(lhs, rhs, name="bool.and");
}

impl NativeBoolEmitter.emit_op_or(
    self: NativeBoolEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    b = get_builder(p);
    i1 = ir.IntType(1);
    lhs = p._coerce_type(target, i1) if target.type != i1 else target;
    rhs = p._coerce_type(args[0], i1) if args[0].type != i1 else args[0];
    return b.or_(lhs, rhs, name="bool.or");
}

impl NativeBoolEmitter.emit_op_xor(
    self: NativeBoolEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    b = get_builder(p);
    i1 = ir.IntType(1);
    lhs = p._coerce_type(target, i1) if target.type != i1 else target;
    rhs = p._coerce_type(args[0], i1) if args[0].type != i1 else args[0];
    return b.xor(lhs, rhs, name="bool.xor");
}

impl NativeComplexEmitter._load_parts(
    self: NativeComplexEmitter, ctx: NativeEmitCtx, val: ir.Value
) -> (tuple[ir.Value, ir.Value] | None) {
    return ctx.pass_ref._load_complex_parts(val);
}

impl NativeComplexEmitter._make_complex(
    self: NativeComplexEmitter, ctx: NativeEmitCtx, real: ir.Value, imag: ir.Value
) -> ir.Value {
    p = ctx.pass_ref;
    p._set_rc_ctx("complex_new", "");
    ptr = p._emit_complex_value(real, imag);
    p._clear_rc_ctx();
    return ptr;
}

impl NativeComplexEmitter.emit_conjugate(
    self: NativeComplexEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    args: list[ir.Value]
) -> (ir.Value | None) {
    parts = self._load_parts(ctx, target);
    if parts is None {
        return None;
    }
    (r, im) = parts;
    ni = ctx.pass_ref.builder.fneg(im, name="conj.ni");
    return self._make_complex(ctx, r, ni);
}

impl NativeComplexEmitter.emit_op_add(
    self: NativeComplexEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeComplexEmitter.emit_op_sub(
    self: NativeComplexEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeComplexEmitter.emit_op_mul(
    self: NativeComplexEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeComplexEmitter.emit_op_truediv(
    self: NativeComplexEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeComplexEmitter.emit_op_pow(
    self: NativeComplexEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeComplexEmitter.emit_op_eq(
    self: NativeComplexEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeComplexEmitter.emit_op_ne(
    self: NativeComplexEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeComplexEmitter.emit_op_neg(
    self: NativeComplexEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeComplexEmitter.emit_op_pos(
    self: NativeComplexEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeStrEmitter.emit_capitalize(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    b = get_builder(p);
    i8 = ir.IntType(8);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    toupper_fn = p._get_or_declare_extern("toupper", i32, [i32]);
    tolower_fn = p._get_or_declare_extern("tolower", i32, [i32]);
    slen = p._call_str_len(b, target, name="cap.len");
    alloc_size = b.add(slen, ir.Constant(i64, 1), name="cap.alloc.sz");
    p._set_rc_ctx("capitalize", "");
    result = p._str_alloc(b, alloc_size, name="cap.buf");
    p._clear_rc_ctx();
    is_empty = b.icmp_unsigned("==", slen, ir.Constant(i64, 0), name="cap.empty");
    func = b.basic_block.function;
    entry_bb = b.basic_block;
    first_bb = func.append_basic_block(name="cap.first");
    loop_bb = func.append_basic_block(name="cap.loop");
    body_bb = func.append_basic_block(name="cap.body");
    done_bb = func.append_basic_block(name="cap.done");
    b.cbranch(is_empty, done_bb, first_bb);

    b.position_at_start(first_bb);
    first_ch = b.load(target, name="cap.first.ch");
    first_i32 = b.zext(first_ch, i32, name="cap.first.i32");
    upper_ch = b.call(toupper_fn, [first_i32], name="cap.first.upper");
    upper_i8 = b.trunc(upper_ch, i8, name="cap.first.i8");
    b.store(upper_i8, result);
    b.branch(loop_bb);

    b.position_at_start(loop_bb);
    idx = b.phi(i64, name="cap.idx");
    idx.add_incoming(ir.Constant(i64, 1), first_bb);
    cond = b.icmp_unsigned("<", idx, slen, name="cap.cond");
    b.cbranch(cond, body_bb, done_bb);
    b.position_at_start(body_bb);
    src_ptr = b.gep(target, [idx], name="cap.src.ptr");
    ch = b.load(src_ptr, name="cap.ch");
    ch_i32 = b.zext(ch, i32, name="cap.ch.i32");
    lower_ch = b.call(tolower_fn, [ch_i32], name="cap.lower");
    lower_i8 = b.trunc(lower_ch, i8, name="cap.lower.i8");
    dst_ptr = b.gep(result, [idx], name="cap.dst.ptr");
    b.store(lower_i8, dst_ptr);
    next_idx = b.add(idx, ir.Constant(i64, 1), name="cap.next");
    idx.add_incoming(next_idx, body_bb);
    b.branch(loop_bb);
    b.position_at_start(done_bb);
    p._str_finish(b, result, slen);
    return result;
}

impl NativeStrEmitter.emit_casefold(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_case_transform(ctx, target, "tolower");
}

impl NativeStrEmitter.emit_lower(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_case_transform(ctx, target, "tolower");
}

impl NativeStrEmitter.emit_upper(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_case_transform(ctx, target, "toupper");
}

impl NativeStrEmitter._emit_case_transform(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, cfunc_name: str
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    b = get_builder(p);
    i8 = ir.IntType(8);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    slen = p._call_str_len(b, target, name="case.len");
    alloc_size = b.add(slen, ir.Constant(i64, 1), name="case.alloc.sz");
    p._set_rc_ctx("upper_lower", "");
    result = p._str_alloc(b, alloc_size, name="case.buf");
    p._clear_rc_ctx();
    func = b.basic_block.function;
    scalar = func.append_basic_block("case.scalar");
    long = func.append_basic_block("case.long");
    done = func.append_basic_block("case.done");
    b.cbranch(b.icmp_unsigned("<", slen, ir.Constant(i64, 1024)), scalar, long);
    b.position_at_end(scalar);
    transform_fn = p._get_or_declare_extern(cfunc_name, i32, [i32]);
    loop = func.append_basic_block("case.scalar.loop");
    body = func.append_basic_block("case.scalar.body");
    finish = func.append_basic_block("case.scalar.finish");
    b.branch(loop);
    b.position_at_end(loop);
    index = b.phi(i64, name="case.idx");
    index.add_incoming(ir.Constant(i64, 0), scalar);
    b.cbranch(b.icmp_unsigned("<", index, slen), body, finish);
    b.position_at_end(body);
    point = b.zext(b.load(b.gep(target, [index])), i32);
    mapped = b.trunc(b.call(transform_fn, [point]), i8);
    b.store(mapped, b.gep(result, [index]));
    index.add_incoming(b.add(index, ir.Constant(i64, 1)), body);
    b.branch(loop);
    b.position_at_end(finish);
    p._str_finish(b, result, slen);
    b.branch(done);
    b.position_at_end(long);
    helper = self._emit_case_transform_helper(ctx, cfunc_name);
    converted = b.call(helper, [target, result, slen], name="case.converted");
    fast_finish = func.append_basic_block("case.ascii.finish");
    b.cbranch(converted, fast_finish, scalar);
    b.position_at_end(fast_finish);
    p._str_finish(b, result, slen, ir.Constant(ir.IntType(1), 1));
    b.branch(done);
    b.position_at_end(done);
    return result;
}

impl NativeStrEmitter._emit_case_transform_helper(
    self: NativeStrEmitter, ctx: NativeEmitCtx, cfunc_name: str
) -> ir.Function {
    p = ctx.pass_ref;
    name = "__jac_str_case_" + cfunc_name;
    existing = p.llvm_module.globals.get(name);
    if isinstance(existing, ir.Function) {
        return existing;
    }
    i1 = ir.IntType(1);
    i8 = ir.IntType(8);
    i8p = i8.as_pointer();
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    fn = ir.Function(p.llvm_module, ir.FunctionType(i1, [i8p, i8p, i64]), name=name);
    fn.linkage = "private";
    fn.attributes.add("noinline");
    fn.args[0].add_attribute("readonly");
    fn.args[1].add_attribute("noalias");
    (source, result, size) = fn.args;
    transform_fn = p._get_or_declare_extern(cfunc_name, i32, [i32]);
    lo = 65 if cfunc_name == "tolower" else 97;
    shift = 32 if cfunc_name == "tolower" else -32;
    head = fn.append_basic_block("entry");
    inspect = fn.append_basic_block("inspect");
    guard = fn.append_basic_block("guard");
    advance = fn.append_basic_block("guard.next");
    fast = fn.append_basic_block("ascii");
    reject = fn.append_basic_block("reject");
    b = ir.IRBuilder(head);
    b.cbranch(b.icmp_unsigned(">=", size, ir.Constant(i64, 1024)), inspect, reject);
    b.position_at_end(inspect);
    ascii = p._call_str_isascii(b, source, source, size, name="case.input.ascii");
    b.cbranch(ascii, guard, reject);
    b.position_at_end(guard);
    point = b.phi(i32, name="case.point");
    point.add_incoming(ir.Constant(i32, 0), inspect);
    actual = b.call(transform_fn, [point]);
    in_range = b.icmp_unsigned(
        "<=", b.sub(point, ir.Constant(i32, lo)), ir.Constant(i32, 25)
    );
    expected = b.select(in_range, b.add(point, ir.Constant(i32, shift)), point);
    b.cbranch(b.icmp_signed("==", actual, expected), advance, reject);
    b.position_at_end(advance);
    following = b.add(point, ir.Constant(i32, 1));
    point.add_incoming(following, advance);
    b.cbranch(b.icmp_unsigned("<", following, ir.Constant(i32, 128)), guard, fast);
    loop = fn.append_basic_block("ascii.loop");
    body = fn.append_basic_block("ascii.body");
    done = fn.append_basic_block("ascii.done");
    b.position_at_end(fast);
    b.branch(loop);
    b.position_at_end(loop);
    index = b.phi(i64, name="case.index");
    index.add_incoming(ir.Constant(i64, 0), fast);
    b.cbranch(b.icmp_unsigned("<", index, size), body, done);
    b.position_at_end(body);
    ch = b.load(b.gep(source, [index]));
    letter = b.icmp_unsigned("<=", b.sub(ch, ir.Constant(i8, lo)), ir.Constant(i8, 25));
    mapped = b.select(letter, b.add(ch, ir.Constant(i8, shift)), ch);
    b.store(mapped, b.gep(result, [index]));
    index.add_incoming(b.add(index, ir.Constant(i64, 1)), body);
    b.branch(loop);
    b.position_at_end(done);
    b.ret(ir.Constant(i1, 1));
    b.position_at_end(reject);
    b.ret(ir.Constant(i1, 0));
    return fn;
}

impl NativeStrEmitter.emit_title(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    b = get_builder(p);
    i8 = ir.IntType(8);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    toupper_fn = p._get_or_declare_extern("toupper", i32, [i32]);
    tolower_fn = p._get_or_declare_extern("tolower", i32, [i32]);
    isalpha_fn = p._get_or_declare_extern("isalpha", i32, [i32]);
    slen = p._call_str_len(b, target, name="title.len");
    alloc_size = b.add(slen, ir.Constant(i64, 1), name="title.alloc");
    p._set_rc_ctx("title", "");
    result = p._str_alloc(b, alloc_size, name="title.buf");
    p._clear_rc_ctx();
    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="title.loop");
    body_bb = func.append_basic_block(name="title.body");
    done_bb = func.append_basic_block(name="title.done");
    b.branch(loop_bb);
    b.position_at_start(loop_bb);
    idx = b.phi(i64, name="title.idx");
    at_boundary = b.phi(i64, name="title.boundary");
    idx.add_incoming(ir.Constant(i64, 0), entry_bb);
    at_boundary.add_incoming(ir.Constant(i64, 1), entry_bb);
    at_end = b.icmp_unsigned(">=", idx, slen, name="title.atend");
    b.cbranch(at_end, done_bb, body_bb);
    b.position_at_start(body_bb);
    src_ptr = b.gep(target, [idx], name="title.src.ptr");
    ch = b.load(src_ptr, name="title.ch");
    ch_i32 = b.zext(ch, i32, name="title.ch.i32");
    is_alpha = b.call(isalpha_fn, [ch_i32], name="title.isalpha");
    is_alpha_bool = b.icmp_signed(
        "!=", is_alpha, ir.Constant(i32, 0), name="title.isalp"
    );
    is_boundary = b.icmp_unsigned(
        "!=", at_boundary, ir.Constant(i64, 0), name="title.isbnd"
    );
    upper_ch = b.call(toupper_fn, [ch_i32], name="title.upper");
    lower_ch = b.call(tolower_fn, [ch_i32], name="title.lower");
    should_upper = b.and_(is_boundary, is_alpha_bool, name="title.shup");
    pick1 = b.select(should_upper, upper_ch, ch_i32, name="title.pick1");
    should_lower = b.and_(
        b.not_(is_boundary, name="title.notbnd"), is_alpha_bool, name="title.shlo"
    );
    pick2 = b.select(should_lower, lower_ch, pick1, name="title.pick2");
    out_i8 = b.trunc(pick2, i8, name="title.out");
    dst_ptr = b.gep(result, [idx], name="title.dst.ptr");
    b.store(out_i8, dst_ptr);
    new_boundary = b.select(
        is_alpha_bool, ir.Constant(i64, 0), ir.Constant(i64, 1), name="title.newbnd"
    );
    next_idx = b.add(idx, ir.Constant(i64, 1), name="title.next");
    idx.add_incoming(next_idx, body_bb);
    at_boundary.add_incoming(new_boundary, body_bb);
    b.branch(loop_bb);
    b.position_at_start(done_bb);
    p._str_finish(b, result, slen);
    return result;
}

impl NativeStrEmitter.emit_swapcase(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    b = get_builder(p);
    i8 = ir.IntType(8);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    toupper_fn = p._get_or_declare_extern("toupper", i32, [i32]);
    tolower_fn = p._get_or_declare_extern("tolower", i32, [i32]);
    islower_fn = p._get_or_declare_extern("islower", i32, [i32]);
    isupper_fn = p._get_or_declare_extern("isupper", i32, [i32]);
    slen = p._call_str_len(b, target, name="swap.len");
    alloc_size = b.add(slen, ir.Constant(i64, 1), name="swap.alloc.sz");
    p._set_rc_ctx("swapcase", "");
    result = p._str_alloc(b, alloc_size, name="swap.buf");
    p._clear_rc_ctx();
    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="swap.loop");
    body_bb = func.append_basic_block(name="swap.body");
    done_bb = func.append_basic_block(name="swap.done");
    b.branch(loop_bb);
    b.position_at_start(loop_bb);
    idx = b.phi(i64, name="swap.idx");
    idx.add_incoming(ir.Constant(i64, 0), entry_bb);
    cond = b.icmp_unsigned("<", idx, slen, name="swap.cond");
    b.cbranch(cond, body_bb, done_bb);
    b.position_at_start(body_bb);
    src_ptr = b.gep(target, [idx], name="swap.src.ptr");
    ch = b.load(src_ptr, name="swap.ch");
    ch_i32 = b.zext(ch, i32, name="swap.ch.i32");
    is_low = b.call(islower_fn, [ch_i32], name="swap.islow");
    is_low_bool = b.icmp_signed("!=", is_low, ir.Constant(i32, 0), name="swap.islo");
    upper_ch = b.call(toupper_fn, [ch_i32], name="swap.upper");
    is_up = b.call(isupper_fn, [ch_i32], name="swap.isup");
    is_up_bool = b.icmp_signed("!=", is_up, ir.Constant(i32, 0), name="swap.isup.b");
    lower_ch = b.call(tolower_fn, [ch_i32], name="swap.lower");

    pick1 = b.select(is_up_bool, lower_ch, ch_i32, name="swap.pick1");
    pick2 = b.select(is_low_bool, upper_ch, pick1, name="swap.pick2");
    out_i8 = b.trunc(pick2, i8, name="swap.out");
    dst_ptr = b.gep(result, [idx], name="swap.dst.ptr");
    b.store(out_i8, dst_ptr);
    next_idx = b.add(idx, ir.Constant(i64, 1), name="swap.next");
    idx.add_incoming(next_idx, body_bb);
    b.branch(loop_bb);
    b.position_at_start(done_bb);
    p._str_finish(b, result, slen);
    return result;
}

def _str_cp_region(
    p: NaIRGenPass, b: ir.IRBuilder, target: ir.Value, bounds: list[ir.Value]
) -> tuple[ir.Value, ir.Value, ir.Value, ir.Value, ir.Value, ir.Value, ir.Value];

def _emit_str_search(
    p: NaIRGenPass, target: ir.Value, args: list[ir.Value], mode: str, missing: str = ""
) -> (ir.Value | None);

impl NativeStrEmitter.emit_count(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return _emit_str_search(ctx.pass_ref, target, args, "count");
}

impl NativeStrEmitter.emit_find(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return _emit_str_search(ctx.pass_ref, target, args, "find");
}

impl NativeStrEmitter.emit_rfind(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return _emit_str_search(ctx.pass_ref, target, args, "rfind");
}

impl NativeStrEmitter.emit_index(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return _emit_str_search(ctx.pass_ref, target, args, "find", "substring not found");
}

impl NativeStrEmitter.emit_rindex(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return _emit_str_search(ctx.pass_ref, target, args, "rfind", "substring not found");
}

impl NativeStrEmitter.emit_startswith(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_affix(ctx, target, args, suffix=False);
}

impl NativeStrEmitter.emit_endswith(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_affix(ctx, target, args, suffix=True);
}

impl NativeStrEmitter._emit_affix(
    self: NativeStrEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    args: list[ir.Value],
    suffix: bool
) -> (ir.Value | None) {
    if not args or len(args) > 3 {
        return None;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    i8p = ir.IntType(8).as_pointer();
    candidates: list[ir.Value] = [];
    affixes = args[0];
    if isinstance(affixes.type, ir.PointerType)
        and isinstance(affixes.type.pointee, ir.LiteralStructType) {
        affixes = b.load(affixes, name="affix.tuple");
    }
    seq_helpers: (dict[str, any] | None) = None;
    if isinstance(affixes.type, ir.LiteralStructType) {
        for (index, typ) in enumerate(affixes.type.members()) {
            if typ != i8p {
                return None;
            }
            candidates.append(b.extract_value(affixes, index, name="affix.item"));
        }
    } elif affixes.type == i8p {
        candidates.append(affixes);
    } else {
        for (lk, lt) in p.list_types.items() {
            if affixes.type == lt.as_pointer() {
                seq_helpers = p.list_helpers.get(lk);
                break;
            }
        }
        if seq_helpers is None or seq_helpers["get"].function_type.return_type != i8p {
            return None;
        }
    }
    for bound in args[1:] {
        if not isinstance(bound.type, ir.IntType) {
            return None;
        }
    }
    (_, _, _, _, lo_off, hi_off, inverted) = _str_cp_region(p, b, target, args[1:]);
    if seq_helpers is not None {
        i64 = ir.IntType(64);
        i1 = ir.IntType(1);
        count = b.call(seq_helpers["len"], [affixes], name="affix.count");
        func = b.basic_block.function;
        entry_bb = b.basic_block;
        loop_bb = func.append_basic_block(name="affix.seq.loop");
        body_bb = func.append_basic_block(name="affix.seq.body");
        found_bb = func.append_basic_block(name="affix.seq.found");
        done_bb = func.append_basic_block(name="affix.seq.done");
        b.branch(loop_bb);
        b.position_at_start(loop_bb);
        idx = b.phi(i64, name="affix.seq.idx");
        idx.add_incoming(ir.Constant(i64, 0), entry_bb);
        b.cbranch(
            b.icmp_unsigned(">=", idx, count, name="affix.seq.atend"), done_bb, body_bb
        );
        b.position_at_start(body_bb);
        item = b.call(seq_helpers["get"], [affixes, idx], name="affix.seq.item");
        hit = _emit_affix_window_match(
            p,
            b,
            target,
            lo_off,
            hi_off,
            [(item, p._call_str_len(b, item, name="affix.size"))],
            suffix
        );
        idx.add_incoming(
            b.add(idx, ir.Constant(i64, 1), name="affix.seq.next"), b.basic_block
        );
        b.cbranch(hit, found_bb, loop_bb);
        b.position_at_start(found_bb);
        b.branch(done_bb);
        b.position_at_start(done_bb);
        any_hit = b.phi(i1, name="affix.seq.result");
        any_hit.add_incoming(ir.Constant(i1, 0), loop_bb);
        any_hit.add_incoming(ir.Constant(i1, 1), found_bb);
        return b.and_(
            any_hit, b.not_(inverted, name="affix.ninv"), name="affix.region"
        );
    }
    matched = _emit_affix_window_match(
        p,
        b,
        target,
        lo_off,
        hi_off,
        [
            (candidate, p._call_str_len(b, candidate, name="affix.size"))
            for candidate in candidates
        ],
        suffix
    );
    return b.and_(matched, b.not_(inverted, name="affix.ninv"), name="affix.region");
}

def _emit_affix_match(
    p: NaIRGenPass,
    b: ir.IRBuilder,
    data: ir.Value,
    length: ir.Value,
    candidates: list[tuple[ir.Value, ir.Value]],
    bounds: list[ir.Value],
    suffix: bool
) -> ir.Value;

impl NativeStrEmitter.emit_replace(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if len(args) < 2 {
        return None;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    i8 = ir.IntType(8);
    i8p = i8.as_pointer();
    i64 = ir.IntType(64);
    strstr_fn = p._get_or_declare_extern("strstr", i8p, [i8p, i8p]);
    memcpy_fn = p._get_or_declare_extern("memcpy", i8p, [i8p, i8p, i64]);
    old_str = args[0];
    new_str = args[1];

    count_val: ir.Value = ir.Constant(i64, -1) if len(args) < 3 else args[2];
    target_len = p._call_str_len(b, target, name="repl.tgt.len");
    old_len = p._call_str_len(b, old_str, name="repl.old.len");
    new_len = p._call_str_len(b, new_str, name="repl.new.len");

    generous_factor = b.add(new_len, ir.Constant(i64, 1), name="repl.factor");
    generous_size = b.mul(target_len, generous_factor, name="repl.generous");
    alloc_size = b.add(generous_size, ir.Constant(i64, 1), name="repl.alloc");
    p._set_rc_ctx("replace", "");
    result = p._str_alloc(b, alloc_size, name="repl.buf");
    p._clear_rc_ctx();
    null_ptr = ir.Constant(i8p, None);
    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="repl.loop");
    found_bb = func.append_basic_block(name="repl.found");
    notfound_bb = func.append_basic_block(name="repl.notfound");
    done_bb = func.append_basic_block(name="repl.done");
    b.branch(loop_bb);
    b.position_at_start(loop_bb);
    src = b.phi(i8p, name="repl.src");
    dst_off = b.phi(i64, name="repl.dst.off");
    remaining = b.phi(i64, name="repl.remaining");
    src.add_incoming(target, entry_bb);
    dst_off.add_incoming(ir.Constant(i64, 0), entry_bb);
    remaining.add_incoming(count_val, entry_bb);

    count_exhausted = b.icmp_signed(
        "==", remaining, ir.Constant(i64, 0), name="repl.exhausted"
    );
    found = b.call(strstr_fn, [src, old_str], name="repl.found.ptr");
    is_null = b.icmp_unsigned("==", found, null_ptr, name="repl.null");
    no_replace = b.or_(count_exhausted, is_null, name="repl.no.repl");
    b.cbranch(no_replace, notfound_bb, found_bb);
    b.position_at_start(found_bb);
    src_int = b.ptrtoint(src, i64, name="repl.src.int");
    found_int = b.ptrtoint(found, i64, name="repl.fnd.int");
    prefix_len = b.sub(found_int, src_int, name="repl.pfx.len");
    dst_ptr = b.gep(result, [dst_off], name="repl.dst.ptr");
    b.call(memcpy_fn, [dst_ptr, src, prefix_len]);
    dst_off2 = b.add(dst_off, prefix_len, name="repl.off2");
    dst_ptr2 = b.gep(result, [dst_off2], name="repl.dst.ptr2");
    b.call(memcpy_fn, [dst_ptr2, new_str, new_len]);
    dst_off3 = b.add(dst_off2, new_len, name="repl.off3");
    next_src_int = b.add(found_int, old_len, name="repl.next.int");
    next_src = b.inttoptr(next_src_int, i8p, name="repl.next.src");

    next_remaining = b.sub(remaining, ir.Constant(i64, 1), name="repl.next.rem");
    src.add_incoming(next_src, found_bb);
    dst_off.add_incoming(dst_off3, found_bb);
    remaining.add_incoming(next_remaining, found_bb);
    b.branch(loop_bb);
    b.position_at_start(notfound_bb);
    remain_len = p._call_str_len_raw(b, src, name="repl.remain.len");
    dst_ptr3 = b.gep(result, [dst_off], name="repl.dst.ptr3");
    b.call(memcpy_fn, [dst_ptr3, src, remain_len]);
    final_len = b.add(dst_off, remain_len, name="repl.final.len");
    p._str_finish(b, result, final_len);
    b.branch(done_bb);
    b.position_at_start(done_bb);
    return result;
}

impl NativeStrEmitter.emit_strip(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    charset = args[0] if args else None;
    return ctx.pass_ref._codegen_str_strip_chars(target, charset, True, True);
}

impl NativeStrEmitter.emit_lstrip(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    charset = args[0] if args else None;
    return ctx.pass_ref._codegen_str_strip_chars(target, charset, True, False);
}

impl NativeStrEmitter.emit_rstrip(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    charset = args[0] if args else None;
    return ctx.pass_ref._codegen_str_strip_chars(target, charset, False, True);
}

impl NativeStrEmitter.emit_removeprefix(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    i8 = ir.IntType(8);
    i8p = i8.as_pointer();
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    strncmp_fn = p._get_or_declare_extern("strncmp", i32, [i8p, i8p, i64]);
    strcpy_fn = p._get_or_declare_extern("strcpy", i8p, [i8p, i8p]);
    prefix_len = p._call_str_len(b, args[0], name="rmpfx.pfx.len");
    target_len = p._call_str_len(b, target, name="rmpfx.tgt.len");
    too_long = b.icmp_unsigned(">", prefix_len, target_len, name="rmpfx.toolong");
    func = b.basic_block.function;
    check_bb = func.append_basic_block(name="rmpfx.check");
    match_bb = func.append_basic_block(name="rmpfx.match");
    nomatch_bb = func.append_basic_block(name="rmpfx.nomatch");
    done_bb = func.append_basic_block(name="rmpfx.done");
    b.cbranch(too_long, nomatch_bb, check_bb);
    b.position_at_start(check_bb);
    cmp = b.call(strncmp_fn, [target, args[0], prefix_len], name="rmpfx.cmp");
    is_match = b.icmp_signed("==", cmp, ir.Constant(i32, 0), name="rmpfx.eq");
    b.cbranch(is_match, match_bb, nomatch_bb);

    b.position_at_start(match_bb);
    rest_len = b.sub(target_len, prefix_len, name="rmpfx.rest.len");
    alloc_m = b.add(rest_len, ir.Constant(i64, 1), name="rmpfx.alloc.m");
    p._set_rc_ctx("removeprefix", "");
    result_m = p._str_alloc(b, alloc_m, name="rmpfx.buf.m");
    p._clear_rc_ctx();
    rest_ptr = b.gep(target, [prefix_len], name="rmpfx.rest.ptr");
    b.call(strcpy_fn, [result_m, rest_ptr]);
    p._str_finish(b, result_m, rest_len);
    b.branch(done_bb);

    b.position_at_start(nomatch_bb);
    alloc_n = b.add(target_len, ir.Constant(i64, 1), name="rmpfx.alloc.n");
    p._set_rc_ctx("removeprefix", "");
    result_n = p._str_alloc(b, alloc_n, name="rmpfx.buf.n");
    p._clear_rc_ctx();
    b.call(strcpy_fn, [result_n, target]);
    p._str_finish(b, result_n, target_len);
    b.branch(done_bb);
    b.position_at_start(done_bb);
    result_phi = b.phi(i8p, name="rmpfx.result");
    result_phi.add_incoming(result_m, match_bb);
    result_phi.add_incoming(result_n, nomatch_bb);
    return result_phi;
}

impl NativeStrEmitter.emit_removesuffix(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    i8 = ir.IntType(8);
    i8p = i8.as_pointer();
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    memcpy_fn = p._get_or_declare_extern("memcpy", i8p, [i8p, i8p, i64]);
    suffix_len = p._call_str_len(b, args[0], name="rmsfx.sfx.len");
    target_len = p._call_str_len(b, target, name="rmsfx.tgt.len");
    too_long = b.icmp_unsigned(">", suffix_len, target_len, name="rmsfx.toolong");
    func = b.basic_block.function;
    check_bb = func.append_basic_block(name="rmsfx.check");
    match_bb = func.append_basic_block(name="rmsfx.match");
    nomatch_bb = func.append_basic_block(name="rmsfx.nomatch");
    done_bb = func.append_basic_block(name="rmsfx.done");
    b.cbranch(too_long, nomatch_bb, check_bb);
    b.position_at_start(check_bb);
    offset = b.sub(target_len, suffix_len, name="rmsfx.offset");
    end_ptr = b.gep(target, [offset], name="rmsfx.end.ptr");
    cmp = p._call_str_cmp(b, end_ptr, args[0], name="rmsfx.cmp");
    is_match = b.icmp_signed("==", cmp, ir.Constant(i32, 0), name="rmsfx.eq");
    b.cbranch(is_match, match_bb, nomatch_bb);

    b.position_at_start(match_bb);
    new_len = b.sub(target_len, suffix_len, name="rmsfx.newlen");
    alloc_m = b.add(new_len, ir.Constant(i64, 1), name="rmsfx.alloc.m");
    p._set_rc_ctx("removesuffix", "");
    result_m = p._str_alloc(b, alloc_m, name="rmsfx.buf.m");
    p._clear_rc_ctx();
    b.call(memcpy_fn, [result_m, target, new_len]);
    p._str_finish(b, result_m, new_len);
    b.branch(done_bb);

    b.position_at_start(nomatch_bb);
    alloc_n = b.add(target_len, ir.Constant(i64, 1), name="rmsfx.alloc.n");
    p._set_rc_ctx("removesuffix", "");
    result_n = p._str_alloc(b, alloc_n, name="rmsfx.buf.n");
    p._clear_rc_ctx();
    b.call(memcpy_fn, [result_n, target, target_len]);
    p._str_finish(b, result_n, target_len);
    b.branch(done_bb);
    b.position_at_start(done_bb);
    result_phi = b.phi(i8p, name="rmsfx.result");
    result_phi.add_incoming(result_m, match_bb);
    result_phi.add_incoming(result_n, nomatch_bb);
    return result_phi;
}

impl NativeStrEmitter.emit_split(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args or (isinstance(args[0], ir.Constant) and args[0].constant is None) {
        return ctx.pass_ref._codegen_str_split_whitespace(
            target, args[1] if len(args) > 1 else None
        );
    }
    return ctx.pass_ref._codegen_str_split(
        target, args[0], args[1] if len(args) > 1 else None
    );
}

impl NativeStrEmitter.emit_rsplit(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args or (isinstance(args[0], ir.Constant) and args[0].constant is None) {
        return ctx.pass_ref._codegen_str_split_whitespace(
            target, args[1] if len(args) > 1 else None, True
        );
    }
    return ctx.pass_ref._codegen_str_split(
        target, args[0], args[1] if len(args) > 1 else None, True
    );
}

impl NativeStrEmitter.emit_splitlines(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    kwargs = ctx?.call_kwargs or {};
    if len(args) > 1
        or any(k != "keepends" for k in kwargs)
        or (args and "keepends" in kwargs) {
        return None;
    }
    keepends = args[0] if args else None;
    if "keepends" in kwargs {
        keepends = ctx.pass_ref._codegen_expr(kwargs["keepends"]);
    }
    return ctx.pass_ref._codegen_str_splitlines(target, keepends);
}

impl NativeStrEmitter.emit_join(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    i8 = ir.IntType(8);
    i8p = i8.as_pointer();
    i64 = ir.IntType(64);
    zero = ir.Constant(i64, 0);
    one = ir.Constant(i64, 1);
    memcpy_fn = p._get_or_declare_extern("memcpy", i8p, [i8p, i8p, i64]);

    p._emit_list_helpers("ptr", i8p);
    lhelpers = p.list_helpers.get("ptr");
    if lhelpers is None {
        return None;
    }
    the_list = args[0];
    sep_len = p._call_str_len(b, target, name="jn.seplen");
    list_len = b.call(lhelpers["len"], [the_list], name="jn.listlen");
    func = b.basic_block.function;

    is_empty = b.icmp_unsigned("==", list_len, zero, name="jn.isempty");
    empty_bb = func.append_basic_block(name="jn.empty");
    pass1_bb = func.append_basic_block(name="jn.pass1");
    done_bb = func.append_basic_block(name="jn.done");
    b.cbranch(is_empty, empty_bb, pass1_bb);

    b.position_at_start(empty_bb);
    p._set_rc_ctx("join", "");
    empty_buf = p._str_alloc(b, one, name="jn.empty.buf");
    p._clear_rc_ctx();
    p._str_finish(b, empty_buf, zero);
    b.branch(done_bb);

    b.position_at_start(pass1_bb);
    entry_p1 = b.basic_block;
    loop1_bb = func.append_basic_block(name="jn.len.loop");
    body1_bb = func.append_basic_block(name="jn.len.body");
    pass2_start = func.append_basic_block(name="jn.p2start");
    b.branch(loop1_bb);
    b.position_at_start(loop1_bb);
    p1_idx = b.phi(i64, name="jn.p1.idx");
    p1_total = b.phi(i64, name="jn.p1.total");
    p1_idx.add_incoming(zero, entry_p1);
    p1_total.add_incoming(zero, entry_p1);
    p1_end = b.icmp_unsigned(">=", p1_idx, list_len, name="jn.p1.end");
    b.cbranch(p1_end, pass2_start, body1_bb);
    b.position_at_start(body1_bb);
    elem = b.call(lhelpers["get"], [the_list, p1_idx], name="jn.p1.elem");
    elen = p._call_str_len(b, elem, name="jn.p1.elen");
    new_total = b.add(p1_total, elen, name="jn.p1.ntot");
    next_p1 = b.add(p1_idx, one, name="jn.p1.next");
    p1_idx.add_incoming(next_p1, body1_bb);
    p1_total.add_incoming(new_total, body1_bb);
    b.branch(loop1_bb);

    b.position_at_start(pass2_start);
    total_phi = b.phi(i64, name="jn.total");
    total_phi.add_incoming(p1_total, loop1_bb);
    sep_count = b.sub(list_len, one, name="jn.sepcount");
    sep_total = b.mul(sep_len, sep_count, name="jn.septotal");
    grand_total = b.add(total_phi, sep_total, name="jn.grand");
    alloc_sz = b.add(grand_total, one, name="jn.alloc");
    p._set_rc_ctx("join", "");
    buf = p._str_alloc(b, alloc_sz, name="jn.buf");
    p._clear_rc_ctx();

    entry_p2 = b.basic_block;
    loop2_bb = func.append_basic_block(name="jn.cp.loop");
    body2_bb = func.append_basic_block(name="jn.cp.body");
    sep_check = func.append_basic_block(name="jn.cp.sep");
    sep_copy = func.append_basic_block(name="jn.cp.sepcopy");
    next_iter = func.append_basic_block(name="jn.cp.next");
    copy_done = func.append_basic_block(name="jn.cp.done");
    b.branch(loop2_bb);
    b.position_at_start(loop2_bb);
    p2_idx = b.phi(i64, name="jn.p2.idx");
    p2_off = b.phi(i64, name="jn.p2.off");
    p2_idx.add_incoming(zero, entry_p2);
    p2_off.add_incoming(zero, entry_p2);
    p2_end = b.icmp_unsigned(">=", p2_idx, list_len, name="jn.p2.end");
    b.cbranch(p2_end, copy_done, body2_bb);
    b.position_at_start(body2_bb);
    elem2 = b.call(lhelpers["get"], [the_list, p2_idx], name="jn.p2.elem");
    elen2 = p._call_str_len(b, elem2, name="jn.p2.elen");
    dst2 = b.gep(buf, [p2_off], name="jn.p2.dst");
    b.call(memcpy_fn, [dst2, elem2, elen2]);
    off_after_elem = b.add(p2_off, elen2, name="jn.p2.off2");
    b.branch(sep_check);

    b.position_at_start(sep_check);
    next_p2 = b.add(p2_idx, one, name="jn.p2.next");
    is_last = b.icmp_unsigned(">=", next_p2, list_len, name="jn.p2.islast");
    b.cbranch(is_last, next_iter, sep_copy);
    b.position_at_start(sep_copy);
    sep_dst = b.gep(buf, [off_after_elem], name="jn.p2.sepdst");
    b.call(memcpy_fn, [sep_dst, target, sep_len]);
    off_after_sep = b.add(off_after_elem, sep_len, name="jn.p2.off3");
    b.branch(next_iter);

    b.position_at_start(next_iter);
    merged_off = b.phi(i64, name="jn.p2.moff");
    merged_off.add_incoming(off_after_elem, sep_check);
    merged_off.add_incoming(off_after_sep, sep_copy);
    p2_idx.add_incoming(next_p2, next_iter);
    p2_off.add_incoming(merged_off, next_iter);
    b.branch(loop2_bb);

    b.position_at_start(copy_done);
    final_off = b.phi(i64, name="jn.final.off");
    final_off.add_incoming(p2_off, loop2_bb);
    p._str_finish(b, buf, final_off);
    b.branch(done_bb);

    b.position_at_start(done_bb);
    result = b.phi(i8p, name="jn.result");
    result.add_incoming(empty_buf, empty_bb);
    result.add_incoming(buf, copy_done);
    return result;
}

impl NativeStrEmitter.emit_partition(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    i8 = ir.IntType(8);
    i8p = i8.as_pointer();
    i64 = ir.IntType(64);
    i32 = ir.IntType(32);
    sep_val = args[0];
    strstr_fn = p._get_or_declare_extern("strstr", i8p, [i8p, i8p]);
    memcpy_fn = p._get_or_declare_extern("memcpy", i8p, [i8p, i8p, i64]);
    p._emit_list_helpers("ptr", i8p);
    lh = p.list_helpers.get("ptr");
    if lh is None {
        return None;
    }
    result_list = b.call(lh["new"], [], name="part.list");
    sep_len = p._call_str_len(b, sep_val, name="part.seplen");
    str_len = p._call_str_len(b, target, name="part.strlen");
    found_ptr = b.call(strstr_fn, [target, sep_val], name="part.found");
    null_i8p = ir.Constant(i8p, None);
    is_found = b.icmp_unsigned("!=", found_ptr, null_i8p, name="part.isfound");
    func = b.basic_block.function;
    found_bb = func.append_basic_block(name="part.yes");
    notfound_bb = func.append_basic_block(name="part.no");
    merge_bb = func.append_basic_block(name="part.merge");
    b.cbranch(is_found, found_bb, notfound_bb);

    b.position_at_start(found_bb);
    base_int = b.ptrtoint(target, i64, name="part.base");
    found_int = b.ptrtoint(found_ptr, i64, name="part.fint");
    before_len = b.sub(found_int, base_int, name="part.blen");
    before_alloc = b.add(before_len, ir.Constant(i64, 1), name="part.balloc");
    before_ptr = p._str_alloc(b, before_alloc, name="part.before");
    b.call(memcpy_fn, [before_ptr, target, before_len]);
    p._str_finish(b, before_ptr, before_len);
    after_off = b.add(before_len, sep_len, name="part.aoff");
    after_len = b.sub(str_len, after_off, name="part.alen");
    after_alloc = b.add(after_len, ir.Constant(i64, 1), name="part.aalloc");
    after_ptr = p._str_alloc(b, after_alloc, name="part.after");
    after_src = b.gep(target, [after_off], name="part.asrc");
    b.call(memcpy_fn, [after_ptr, after_src, after_len]);
    p._str_finish(b, after_ptr, after_len);
    b.call(lh["append"], [result_list, before_ptr]);
    b.call(lh["append"], [result_list, sep_val]);
    b.call(lh["append"], [result_list, after_ptr]);
    b.branch(merge_bb);

    b.position_at_start(notfound_bb);
    empty1 = p._str_alloc(b, ir.Constant(i64, 1), name="part.e1");
    p._str_finish(b, empty1, ir.Constant(i64, 0));
    empty2 = p._str_alloc(b, ir.Constant(i64, 1), name="part.e2");
    p._str_finish(b, empty2, ir.Constant(i64, 0));
    b.call(lh["append"], [result_list, target]);
    b.call(lh["append"], [result_list, empty1]);
    b.call(lh["append"], [result_list, empty2]);
    b.branch(merge_bb);
    b.position_at_start(merge_bb);
    return result_list;
}

impl NativeStrEmitter.emit_rpartition(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    i8 = ir.IntType(8);
    i8p = i8.as_pointer();
    i64 = ir.IntType(64);
    sep_val = args[0];
    strstr_fn = p._get_or_declare_extern("strstr", i8p, [i8p, i8p]);
    memcpy_fn = p._get_or_declare_extern("memcpy", i8p, [i8p, i8p, i64]);
    p._emit_list_helpers("ptr", i8p);
    lh = p.list_helpers.get("ptr");
    if lh is None {
        return None;
    }
    result_list = b.call(lh["new"], [], name="rpart.list");
    sep_len = p._call_str_len(b, sep_val, name="rpart.seplen");
    str_len = p._call_str_len(b, target, name="rpart.strlen");

    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="rpart.loop");
    body_bb = func.append_basic_block(name="rpart.body");
    done_bb = func.append_basic_block(name="rpart.done");
    found_bb = func.append_basic_block(name="rpart.yes");
    notfound_bb = func.append_basic_block(name="rpart.no");
    merge_bb = func.append_basic_block(name="rpart.merge");

    last_match_alloca = p._stack_entry_alloca(i8p, "rpart.last");
    b.store(ir.Constant(i8p, None), last_match_alloca);
    cur_alloca = p._stack_entry_alloca(i8p, "rpart.cur");
    b.store(target, cur_alloca);
    b.branch(loop_bb);
    b.position_at_start(loop_bb);
    cur_ptr = b.load(cur_alloca, name="rpart.curp");
    found_ptr = b.call(strstr_fn, [cur_ptr, sep_val], name="rpart.found");
    null_i8p = ir.Constant(i8p, None);
    is_found = b.icmp_unsigned("!=", found_ptr, null_i8p, name="rpart.isf");
    b.cbranch(is_found, body_bb, done_bb);
    b.position_at_start(body_bb);
    b.store(found_ptr, last_match_alloca);
    next_ptr = b.gep(found_ptr, [ir.Constant(i64, 1)], name="rpart.next");
    b.store(next_ptr, cur_alloca);
    b.branch(loop_bb);
    b.position_at_start(done_bb);
    last_match = b.load(last_match_alloca, name="rpart.last.v");
    is_any = b.icmp_unsigned("!=", last_match, null_i8p, name="rpart.isany");
    b.cbranch(is_any, found_bb, notfound_bb);

    b.position_at_start(found_bb);
    base_int = b.ptrtoint(target, i64, name="rpart.base");
    last_int = b.ptrtoint(last_match, i64, name="rpart.lint");
    before_len = b.sub(last_int, base_int, name="rpart.blen");
    before_alloc = b.add(before_len, ir.Constant(i64, 1), name="rpart.balloc");
    before_ptr = p._str_alloc(b, before_alloc, name="rpart.before");
    b.call(memcpy_fn, [before_ptr, target, before_len]);
    p._str_finish(b, before_ptr, before_len);
    after_off = b.add(before_len, sep_len, name="rpart.aoff");
    after_len = b.sub(str_len, after_off, name="rpart.alen");
    after_alloc = b.add(after_len, ir.Constant(i64, 1), name="rpart.aalloc");
    after_ptr = p._str_alloc(b, after_alloc, name="rpart.after");
    after_src = b.gep(target, [after_off], name="rpart.asrc");
    b.call(memcpy_fn, [after_ptr, after_src, after_len]);
    p._str_finish(b, after_ptr, after_len);
    b.call(lh["append"], [result_list, before_ptr]);
    b.call(lh["append"], [result_list, sep_val]);
    b.call(lh["append"], [result_list, after_ptr]);
    b.branch(merge_bb);

    b.position_at_start(notfound_bb);
    empty1 = p._str_alloc(b, ir.Constant(i64, 1), name="rpart.e1");
    p._str_finish(b, empty1, ir.Constant(i64, 0));
    empty2 = p._str_alloc(b, ir.Constant(i64, 1), name="rpart.e2");
    p._str_finish(b, empty2, ir.Constant(i64, 0));
    b.call(lh["append"], [result_list, empty1]);
    b.call(lh["append"], [result_list, empty2]);
    b.call(lh["append"], [result_list, target]);
    b.branch(merge_bb);
    b.position_at_start(merge_bb);
    return result_list;
}

impl NativeStrEmitter.emit_format(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return target;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    i8 = ir.IntType(8);
    i8p = i8.as_pointer();
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    strstr_fn = p._get_or_declare_extern("strstr", i8p, [i8p, i8p]);
    memcpy_fn = p._get_or_declare_extern("memcpy", i8p, [i8p, i8p, i64]);
    snprintf_fn = p._get_or_declare_extern(
        "snprintf", i32, [i8p, i64, i8p], var_arg=True
    );
    placeholder = p._make_global_string("{}");
    ph_len = ir.Constant(i64, 2);
    null_ptr = ir.Constant(i8p, None);

    str_args: list[ir.Value] = [];
    scratch: list[ir.Value] = [];
    for arg in args {
        if isinstance(arg.type, ir.IntType) and arg.type.width > 1 {
            buf = p._str_alloc(b, ir.Constant(i64, 32), name="fmt.ibuf");
            fmt_s = p._make_global_string("%ld");
            ibuf_n32 = b.call(
                snprintf_fn, [buf, ir.Constant(i64, 32), fmt_s, arg], name="fmt.ibuf.n"
            );
            p._str_finish(b, buf, b.sext(ibuf_n32, i64, name="fmt.ibuf.n64"));
            scratch.append(buf);
            str_args.append(buf);
        } elif isinstance(arg.type, ir.DoubleType) {
            float_text = p._emit_float_repr(arg);
            scratch.append(float_text);
            str_args.append(float_text);
        } else {
            str_args.append(arg);
        }
    }

    current = target;
    for i in range(len(str_args)) {
        arg_str = str_args[i];
        arg_len = p._call_str_len(b, arg_str, name=f"fmt.a{i}.len");
        cur_len = p._call_str_len(b, current, name=f"fmt.c{i}.len");

        alloc_sz = b.add(
            b.sub(cur_len, ph_len, name=f"fmt.sub{i}"),
            b.add(arg_len, ir.Constant(i64, 1), name=f"fmt.aln{i}"),
            name=f"fmt.alloc{i}"
        );
        result = p._str_alloc(b, alloc_sz, name=f"fmt.res{i}");

        found = b.call(strstr_fn, [current, placeholder], name=f"fmt.fnd{i}");
        is_null = b.icmp_unsigned("==", found, null_ptr, name=f"fmt.null{i}");
        func = b.basic_block.function;
        replace_bb = func.append_basic_block(name=f"fmt.repl{i}");
        skip_bb = func.append_basic_block(name=f"fmt.skip{i}");
        merge_bb = func.append_basic_block(name=f"fmt.merge{i}");
        b.cbranch(is_null, skip_bb, replace_bb);

        b.position_at_start(replace_bb);
        cur_int = b.ptrtoint(current, i64, name=f"fmt.ci{i}");
        fnd_int = b.ptrtoint(found, i64, name=f"fmt.fi{i}");
        pfx_len = b.sub(fnd_int, cur_int, name=f"fmt.pfx{i}");
        b.call(memcpy_fn, [result, current, pfx_len]);
        dst2 = b.gep(result, [pfx_len], name=f"fmt.d2.{i}");
        b.call(memcpy_fn, [dst2, arg_str, arg_len]);
        dst3_off = b.add(pfx_len, arg_len, name=f"fmt.d3o{i}");
        dst3 = b.gep(result, [dst3_off], name=f"fmt.d3.{i}");
        sfx_start_int = b.add(fnd_int, ph_len, name=f"fmt.sfxi{i}");
        sfx_start = b.inttoptr(sfx_start_int, i8p, name=f"fmt.sfx{i}");
        sfx_len = p._call_str_len_raw(b, sfx_start, name=f"fmt.slen{i}");
        b.call(memcpy_fn, [dst3, sfx_start, sfx_len]);
        total_len = b.add(dst3_off, sfx_len, name=f"fmt.tlen{i}");
        p._str_finish(b, result, total_len);
        b.branch(merge_bb);

        b.position_at_start(skip_bb);

        b.call(memcpy_fn, [result, current, cur_len]);
        p._str_finish(b, result, cur_len);
        b.branch(merge_bb);
        b.position_at_start(merge_bb);
        if i > 0 {
            scratch.append(current);
        }
        current = result;
    }
    for text in scratch {
        p._emit_rc_release_typed(text, op="fstr_obj_tmp", loc="");
    }
    return current;
}

impl NativeStrEmitter.emit_format_map(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeStrEmitter.emit_center(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    i8 = ir.IntType(8);
    i8p = i8.as_pointer();
    i64 = ir.IntType(64);
    memcpy_fn = p._get_or_declare_extern("memcpy", i8p, [i8p, i8p, i64]);
    memset_fn = p._get_or_declare_extern("memset", i8p, [i8p, ir.IntType(32), i64]);
    slen = p._call_str_len(b, target, name="center.len");
    cplen = p._call_utf8_cplen(
        b,
        target,
        slen,
        p._call_str_isascii(b, target, target, slen, name="center.isa"),
        name="center.cplen"
    );
    width = args[0];
    needs_pad = b.icmp_signed("<", cplen, width, name="center.needspad");
    func = b.basic_block.function;
    pad_bb = func.append_basic_block(name="center.pad");
    nopad_bb = func.append_basic_block(name="center.nopad");
    done_bb = func.append_basic_block(name="center.done");
    b.cbranch(needs_pad, pad_bb, nopad_bb);

    b.position_at_start(pad_bb);
    total_pad = b.sub(width, cplen, name="center.totalpad");
    half = b.udiv(total_pad, ir.Constant(i64, 2), name="center.half");
    tp_and_w = b.and_(total_pad, width, name="center.tpw");
    adj = b.and_(tp_and_w, ir.Constant(i64, 1), name="center.adj");
    left_pad = b.add(half, adj, name="center.lpad");
    right_pad = b.sub(total_pad, left_pad, name="center.rpad");
    out_len = b.add(slen, total_pad, name="center.outlen");
    alloc_pad = b.add(out_len, ir.Constant(i64, 1), name="center.alloc");
    buf_pad = p._str_alloc(b, alloc_pad, name="center.buf");

    b.call(memset_fn, [buf_pad, ir.Constant(ir.IntType(32), 32), left_pad]);

    str_ptr = b.gep(buf_pad, [left_pad], name="center.str.ptr");
    b.call(memcpy_fn, [str_ptr, target, slen]);

    right_ptr = b.gep(str_ptr, [slen], name="center.rpad.ptr");
    b.call(memset_fn, [right_ptr, ir.Constant(ir.IntType(32), 32), right_pad]);

    p._str_finish(b, buf_pad, out_len);
    b.branch(done_bb);

    b.position_at_start(nopad_bb);
    alloc_nopad = b.add(slen, ir.Constant(i64, 1), name="center.alloc.np");
    buf_nopad = p._str_alloc(b, alloc_nopad, name="center.buf.np");
    b.call(memcpy_fn, [buf_nopad, target, slen]);
    p._str_finish(b, buf_nopad, slen);
    b.branch(done_bb);
    b.position_at_start(done_bb);
    result = b.phi(i8p, name="center.result");
    result.add_incoming(buf_pad, pad_bb);
    result.add_incoming(buf_nopad, nopad_bb);
    return result;
}

impl NativeStrEmitter.emit_ljust(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    i8 = ir.IntType(8);
    i8p = i8.as_pointer();
    i64 = ir.IntType(64);
    memcpy_fn = p._get_or_declare_extern("memcpy", i8p, [i8p, i8p, i64]);
    memset_fn = p._get_or_declare_extern("memset", i8p, [i8p, ir.IntType(32), i64]);
    slen = p._call_str_len(b, target, name="ljust.len");
    cplen = p._call_utf8_cplen(
        b,
        target,
        slen,
        p._call_str_isascii(b, target, target, slen, name="ljust.isa"),
        name="ljust.cplen"
    );
    width = args[0];
    needs_pad = b.icmp_signed("<", cplen, width, name="ljust.needspad");
    func = b.basic_block.function;
    pad_bb = func.append_basic_block(name="ljust.pad");
    nopad_bb = func.append_basic_block(name="ljust.nopad");
    done_bb = func.append_basic_block(name="ljust.done");
    b.cbranch(needs_pad, pad_bb, nopad_bb);

    b.position_at_start(pad_bb);
    pad_len = b.sub(width, cplen, name="ljust.pad.len");
    out_len = b.add(slen, pad_len, name="ljust.outlen");
    alloc_pad = b.add(out_len, ir.Constant(i64, 1), name="ljust.alloc");
    buf_pad = p._str_alloc(b, alloc_pad, name="ljust.buf");
    b.call(memcpy_fn, [buf_pad, target, slen]);
    pad_ptr = b.gep(buf_pad, [slen], name="ljust.pad.ptr");
    b.call(memset_fn, [pad_ptr, ir.Constant(ir.IntType(32), 32), pad_len]);
    p._str_finish(b, buf_pad, out_len);
    b.branch(done_bb);

    b.position_at_start(nopad_bb);
    alloc_nopad = b.add(slen, ir.Constant(i64, 1), name="ljust.alloc.np");
    buf_nopad = p._str_alloc(b, alloc_nopad, name="ljust.buf.np");
    b.call(memcpy_fn, [buf_nopad, target, slen]);
    p._str_finish(b, buf_nopad, slen);
    b.branch(done_bb);
    b.position_at_start(done_bb);
    result = b.phi(i8p, name="ljust.result");
    result.add_incoming(buf_pad, pad_bb);
    result.add_incoming(buf_nopad, nopad_bb);
    return result;
}

impl NativeStrEmitter.emit_rjust(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    i8 = ir.IntType(8);
    i8p = i8.as_pointer();
    i64 = ir.IntType(64);
    memcpy_fn = p._get_or_declare_extern("memcpy", i8p, [i8p, i8p, i64]);
    memset_fn = p._get_or_declare_extern("memset", i8p, [i8p, ir.IntType(32), i64]);
    slen = p._call_str_len(b, target, name="rjust.len");
    cplen = p._call_utf8_cplen(
        b,
        target,
        slen,
        p._call_str_isascii(b, target, target, slen, name="rjust.isa"),
        name="rjust.cplen"
    );
    width = args[0];
    needs_pad = b.icmp_signed("<", cplen, width, name="rjust.needspad");
    func = b.basic_block.function;
    pad_bb = func.append_basic_block(name="rjust.pad");
    nopad_bb = func.append_basic_block(name="rjust.nopad");
    done_bb = func.append_basic_block(name="rjust.done");
    b.cbranch(needs_pad, pad_bb, nopad_bb);
    b.position_at_start(pad_bb);
    pad_len = b.sub(width, cplen, name="rjust.pad.len");
    out_len = b.add(slen, pad_len, name="rjust.outlen");
    alloc_pad = b.add(out_len, ir.Constant(i64, 1), name="rjust.alloc");
    buf_pad = p._str_alloc(b, alloc_pad, name="rjust.buf");
    b.call(memset_fn, [buf_pad, ir.Constant(ir.IntType(32), 32), pad_len]);
    str_dst = b.gep(buf_pad, [pad_len], name="rjust.str.dst");
    b.call(memcpy_fn, [str_dst, target, slen]);
    p._str_finish(b, buf_pad, out_len);
    b.branch(done_bb);
    b.position_at_start(nopad_bb);
    alloc_nopad = b.add(slen, ir.Constant(i64, 1), name="rjust.alloc.np");
    buf_nopad = p._str_alloc(b, alloc_nopad, name="rjust.buf.np");
    b.call(memcpy_fn, [buf_nopad, target, slen]);
    p._str_finish(b, buf_nopad, slen);
    b.branch(done_bb);
    b.position_at_start(done_bb);
    result = b.phi(i8p, name="rjust.result");
    result.add_incoming(buf_pad, pad_bb);
    result.add_incoming(buf_nopad, nopad_bb);
    return result;
}

impl NativeStrEmitter.emit_zfill(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    i8 = ir.IntType(8);
    i8p = i8.as_pointer();
    i64 = ir.IntType(64);
    memcpy_fn = p._get_or_declare_extern("memcpy", i8p, [i8p, i8p, i64]);
    memset_fn = p._get_or_declare_extern("memset", i8p, [i8p, ir.IntType(32), i64]);
    slen = p._call_str_len(b, target, name="zfill.len");
    cplen = p._call_utf8_cplen(
        b,
        target,
        slen,
        p._call_str_isascii(b, target, target, slen, name="zfill.isa"),
        name="zfill.cplen"
    );
    width = args[0];
    needs_pad = b.icmp_signed("<", cplen, width, name="zfill.needspad");
    func = b.basic_block.function;
    pad_bb = func.append_basic_block(name="zfill.pad");
    nopad_bb = func.append_basic_block(name="zfill.nopad");
    done_bb = func.append_basic_block(name="zfill.done");
    b.cbranch(needs_pad, pad_bb, nopad_bb);

    b.position_at_start(pad_bb);
    pad_len = b.sub(width, cplen, name="zfill.pad.len");
    out_len = b.add(slen, pad_len, name="zfill.outlen");
    alloc_pad = b.add(out_len, ir.Constant(i64, 1), name="zfill.alloc");
    buf_pad = p._str_alloc(b, alloc_pad, name="zfill.buf");
    first_ch = b.load(target, name="zfill.first");
    is_plus = b.icmp_unsigned("==", first_ch, ir.Constant(i8, 43), name="zfill.plus");
    is_minus = b.icmp_unsigned("==", first_ch, ir.Constant(i8, 45), name="zfill.minus");
    has_sign = b.or_(is_plus, is_minus, name="zfill.hassign");

    sign_off = b.select(
        has_sign, ir.Constant(i64, 1), ir.Constant(i64, 0), name="zfill.soff"
    );

    sign_bb = func.append_basic_block(name="zfill.sign");
    nosign_bb = func.append_basic_block(name="zfill.nosign");
    merge_bb = func.append_basic_block(name="zfill.merge");
    b.cbranch(has_sign, sign_bb, nosign_bb);
    b.position_at_start(sign_bb);
    b.store(first_ch, buf_pad);
    b.call(
        memset_fn,
        [
            b.gep(buf_pad, [ir.Constant(i64, 1)], name="zfill.z1"),
            ir.Constant(ir.IntType(32), 48),
            pad_len
        ]
    );
    src_rest = b.gep(target, [ir.Constant(i64, 1)], name="zfill.src.rest");
    rest_len = b.sub(slen, ir.Constant(i64, 1), name="zfill.rest.len");
    dst_rest = b.gep(
        buf_pad,
        [b.add(pad_len, ir.Constant(i64, 1), name="zfill.doff")],
        name="zfill.dst.rest"
    );
    b.call(memcpy_fn, [dst_rest, src_rest, rest_len]);
    b.branch(merge_bb);
    b.position_at_start(nosign_bb);
    b.call(memset_fn, [buf_pad, ir.Constant(ir.IntType(32), 48), pad_len]);
    dst_nosign = b.gep(buf_pad, [pad_len], name="zfill.dst.ns");
    b.call(memcpy_fn, [dst_nosign, target, slen]);
    b.branch(merge_bb);
    b.position_at_start(merge_bb);
    p._str_finish(b, buf_pad, out_len);
    b.branch(done_bb);

    b.position_at_start(nopad_bb);
    alloc_nopad = b.add(slen, ir.Constant(i64, 1), name="zfill.alloc.np");
    buf_nopad = p._str_alloc(b, alloc_nopad, name="zfill.buf.np");
    b.call(memcpy_fn, [buf_nopad, target, slen]);
    p._str_finish(b, buf_nopad, slen);
    b.branch(done_bb);
    b.position_at_start(done_bb);
    result = b.phi(i8p, name="zfill.result");
    result.add_incoming(buf_pad, merge_bb);
    result.add_incoming(buf_nopad, nopad_bb);
    return result;
}

impl NativeStrEmitter.emit_expandtabs(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    b = get_builder(p);
    i8 = ir.IntType(8);
    i64 = ir.IntType(64);
    zero = ir.Constant(i64, 0);
    one = ir.Constant(i64, 1);
    slen = p._call_str_len(b, target, name="et.len");

    if args {
        tabsize = args[0];
    } else {
        tabsize = ir.Constant(i64, 8);
    }

    ts_or_one = b.select(
        b.icmp_signed("<=", tabsize, zero), one, tabsize, name="et.ts1"
    );
    worst = b.mul(slen, ts_or_one, name="et.worst");
    alloc_sz = b.add(worst, one, name="et.alloc");
    buf = p._str_alloc(b, alloc_sz, name="et.buf");
    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="et.loop");
    check_tab = func.append_basic_block(name="et.check.tab");
    do_tab = func.append_basic_block(name="et.do.tab");
    tab_loop = func.append_basic_block(name="et.tab.loop");
    tab_write = func.append_basic_block(name="et.tab.write");
    tab_done = func.append_basic_block(name="et.tab.done");
    check_nl = func.append_basic_block(name="et.check.nl");
    do_nl = func.append_basic_block(name="et.do.nl");
    do_char = func.append_basic_block(name="et.do.char");
    next_bb = func.append_basic_block(name="et.next");
    done_bb = func.append_basic_block(name="et.done");
    b.branch(loop_bb);

    b.position_at_start(loop_bb);
    si = b.phi(i64, name="et.si");
    di = b.phi(i64, name="et.di");
    col = b.phi(i64, name="et.col");
    si.add_incoming(zero, entry_bb);
    di.add_incoming(zero, entry_bb);
    col.add_incoming(zero, entry_bb);

    cp = b.gep(target, [si], name="et.cp");
    ch = b.load(cp, name="et.ch");
    is_end = b.icmp_unsigned("==", ch, ir.Constant(i8, 0), name="et.end");
    b.cbranch(is_end, done_bb, check_tab);

    b.position_at_start(check_tab);
    is_tab = b.icmp_unsigned("==", ch, ir.Constant(i8, 9), name="et.istab");
    b.cbranch(is_tab, do_tab, check_nl);

    b.position_at_start(do_tab);
    is_ts_nonpos = b.icmp_signed("<=", tabsize, zero, name="et.ts0");

    col_mod = b.urem(col, ts_or_one, name="et.colmod");
    spaces_calc = b.sub(tabsize, col_mod, name="et.spcalc");
    spaces = b.select(is_ts_nonpos, zero, spaces_calc, name="et.spaces");
    b.branch(tab_loop);

    b.position_at_start(tab_loop);
    ti = b.phi(i64, name="et.ti");
    di_t = b.phi(i64, name="et.di.t");
    ti.add_incoming(zero, do_tab);
    di_t.add_incoming(di, do_tab);
    ti_done = b.icmp_unsigned(">=", ti, spaces, name="et.tidone");
    b.cbranch(ti_done, tab_done, tab_write);

    b.position_at_start(tab_write);
    dp = b.gep(buf, [di_t], name="et.dp.tw");
    b.store(ir.Constant(i8, 32), dp);
    next_ti = b.add(ti, one, name="et.nti");
    next_di_t = b.add(di_t, one, name="et.ndi.t");
    ti.add_incoming(next_ti, tab_write);
    di_t.add_incoming(next_di_t, tab_write);
    b.branch(tab_loop);

    b.position_at_start(tab_done);
    new_col_tab = b.add(col, spaces, name="et.col.tab");
    next_si_tab = b.add(si, one, name="et.si.tab");
    b.branch(next_bb);

    b.position_at_start(check_nl);
    is_nl = b.icmp_unsigned("==", ch, ir.Constant(i8, 10), name="et.isnl");
    is_cr = b.icmp_unsigned("==", ch, ir.Constant(i8, 13), name="et.iscr");
    is_line_end = b.or_(is_nl, is_cr, name="et.isle");
    b.cbranch(is_line_end, do_nl, do_char);

    b.position_at_start(do_nl);
    dp_nl = b.gep(buf, [di], name="et.dp.nl");
    b.store(ch, dp_nl);
    next_di_nl = b.add(di, one, name="et.ndi.nl");
    next_si_nl = b.add(si, one, name="et.si.nl");
    b.branch(next_bb);

    b.position_at_start(do_char);

    memcpy_fn = p._get_or_declare_extern(
        "memcpy", i8.as_pointer(), [i8.as_pointer(), i8.as_pointer(), i64]
    );
    cp_len = p._call_utf8_cp_len_at(b, target, slen, si, name="et.cplen");
    dp_ch = b.gep(buf, [di], name="et.dp.ch");
    b.call(memcpy_fn, [dp_ch, cp, cp_len]);
    next_di_ch = b.add(di, cp_len, name="et.ndi.ch");
    next_col_ch = b.add(col, one, name="et.col.ch");
    next_si_ch = b.add(si, cp_len, name="et.si.ch");
    b.branch(next_bb);

    b.position_at_start(next_bb);
    new_si = b.phi(i64, name="et.new.si");
    new_di = b.phi(i64, name="et.new.di");
    new_col = b.phi(i64, name="et.new.col");
    new_si.add_incoming(next_si_tab, tab_done);
    new_si.add_incoming(next_si_nl, do_nl);
    new_si.add_incoming(next_si_ch, do_char);
    new_di.add_incoming(di_t, tab_done);
    new_di.add_incoming(next_di_nl, do_nl);
    new_di.add_incoming(next_di_ch, do_char);
    new_col.add_incoming(new_col_tab, tab_done);
    new_col.add_incoming(zero, do_nl);
    new_col.add_incoming(next_col_ch, do_char);
    b.branch(loop_bb);
    si.add_incoming(new_si, next_bb);
    di.add_incoming(new_di, next_bb);
    col.add_incoming(new_col, next_bb);

    b.position_at_start(done_bb);
    done_di = b.phi(i64, name="et.done.di");
    done_di.add_incoming(di, loop_bb);
    p._str_finish(b, buf, done_di);
    return buf;
}

impl NativeStrEmitter._emit_char_test(
    self: NativeStrEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    cfunc_name: str,
    prefix: str,
    empty_is_true: bool = False
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    b = get_builder(p);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    test_fn = p._get_or_declare_extern(cfunc_name, i32, [i32]);
    slen = p._call_str_len(b, target, name=f"{prefix}.len");
    is_empty = b.icmp_unsigned("==", slen, ir.Constant(i64, 0), name=f"{prefix}.empty");
    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name=f"{prefix}.loop");
    body_bb = func.append_basic_block(name=f"{prefix}.body");
    fail_bb = func.append_basic_block(name=f"{prefix}.fail");
    pass_bb = func.append_basic_block(name=f"{prefix}.pass");
    done_bb = func.append_basic_block(name=f"{prefix}.done");
    if empty_is_true {
        b.cbranch(is_empty, pass_bb, loop_bb);
    } else {
        b.cbranch(is_empty, fail_bb, loop_bb);
    }
    b.position_at_start(loop_bb);
    idx = b.phi(i64, name=f"{prefix}.idx");
    idx.add_incoming(ir.Constant(i64, 0), entry_bb);
    at_end = b.icmp_unsigned(">=", idx, slen, name=f"{prefix}.atend");
    b.cbranch(at_end, pass_bb, body_bb);
    b.position_at_start(body_bb);
    ch_ptr = b.gep(target, [idx], name=f"{prefix}.ch.ptr");
    ch = b.load(ch_ptr, name=f"{prefix}.ch");
    ch_i32 = b.zext(ch, i32, name=f"{prefix}.ch.i32");
    result = b.call(test_fn, [ch_i32], name=f"{prefix}.test");
    is_ok = b.icmp_signed("!=", result, ir.Constant(i32, 0), name=f"{prefix}.ok");
    next_idx = b.add(idx, ir.Constant(i64, 1), name=f"{prefix}.next");
    idx.add_incoming(next_idx, body_bb);
    b.cbranch(is_ok, loop_bb, fail_bb);
    b.position_at_start(fail_bb);
    b.branch(done_bb);
    b.position_at_start(pass_bb);
    b.branch(done_bb);
    b.position_at_start(done_bb);
    i1 = ir.IntType(1);
    result_phi = b.phi(i1, name=f"{prefix}.final");
    result_phi.add_incoming(ir.Constant(i1, 0), fail_bb);
    result_phi.add_incoming(ir.Constant(i1, 1), pass_bb);
    return result_phi;
}

impl NativeStrEmitter.emit_isalnum(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_char_test(ctx, target, "isalnum", "isalnum");
}

impl NativeStrEmitter.emit_isalpha(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_char_test(ctx, target, "isalpha", "isalpha");
}

impl NativeStrEmitter.emit_isascii(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    b = get_builder(p);
    slen = p._call_str_len(b, target, name="isascii.len");

    return p._call_str_isascii(b, target, target, slen, name="isascii.ok");
}

impl NativeStrEmitter.emit_isdecimal(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_char_test(ctx, target, "isdigit", "isdecimal");
}

impl NativeStrEmitter.emit_isdigit(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_char_test(ctx, target, "isdigit", "isdigit");
}

impl NativeStrEmitter.emit_isidentifier(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    b = get_builder(p);
    i8 = ir.IntType(8);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    isalpha_fn = p._get_or_declare_extern("isalpha", i32, [i32]);
    isalnum_fn = p._get_or_declare_extern("isalnum", i32, [i32]);
    slen = p._call_str_len(b, target, name="isid.len");
    is_empty = b.icmp_unsigned("==", slen, ir.Constant(i64, 0), name="isid.empty");
    func = b.basic_block.function;
    entry_bb = b.basic_block;
    first_bb = func.append_basic_block(name="isid.first");
    loop_bb = func.append_basic_block(name="isid.loop");
    body_bb = func.append_basic_block(name="isid.body");
    fail_bb = func.append_basic_block(name="isid.fail");
    pass_bb = func.append_basic_block(name="isid.pass");
    done_bb = func.append_basic_block(name="isid.done");
    b.cbranch(is_empty, fail_bb, first_bb);

    b.position_at_start(first_bb);
    first_ch = b.load(target, name="isid.first.ch");
    first_i32 = b.zext(first_ch, i32, name="isid.first.i32");
    is_alpha = b.call(isalpha_fn, [first_i32], name="isid.first.alpha");
    is_alpha_ok = b.icmp_signed(
        "!=", is_alpha, ir.Constant(i32, 0), name="isid.first.aok"
    );
    is_underscore = b.icmp_unsigned(
        "==", first_ch, ir.Constant(i8, 95), name="isid.first.under"
    );
    first_ok = b.or_(is_alpha_ok, is_underscore, name="isid.first.ok");
    b.cbranch(first_ok, loop_bb, fail_bb);

    b.position_at_start(loop_bb);
    idx = b.phi(i64, name="isid.idx");
    idx.add_incoming(ir.Constant(i64, 1), first_bb);
    at_end = b.icmp_unsigned(">=", idx, slen, name="isid.atend");
    b.cbranch(at_end, pass_bb, body_bb);
    b.position_at_start(body_bb);
    ch_ptr = b.gep(target, [idx], name="isid.ch.ptr");
    ch = b.load(ch_ptr, name="isid.ch");
    ch_i32 = b.zext(ch, i32, name="isid.ch.i32");
    is_an = b.call(isalnum_fn, [ch_i32], name="isid.isalnum");
    is_an_ok = b.icmp_signed("!=", is_an, ir.Constant(i32, 0), name="isid.an.ok");
    is_under = b.icmp_unsigned("==", ch, ir.Constant(i8, 95), name="isid.under");
    ch_ok = b.or_(is_an_ok, is_under, name="isid.ch.ok");
    next_idx = b.add(idx, ir.Constant(i64, 1), name="isid.next");
    idx.add_incoming(next_idx, body_bb);
    b.cbranch(ch_ok, loop_bb, fail_bb);
    b.position_at_start(fail_bb);
    b.branch(done_bb);
    b.position_at_start(pass_bb);
    b.branch(done_bb);
    b.position_at_start(done_bb);
    i1 = ir.IntType(1);
    result_phi = b.phi(i1, name="isid.final");
    result_phi.add_incoming(ir.Constant(i1, 0), fail_bb);
    result_phi.add_incoming(ir.Constant(i1, 1), pass_bb);
    return result_phi;
}

impl NativeStrEmitter.emit_islower(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    b = get_builder(p);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    isupper_fn = p._get_or_declare_extern("isupper", i32, [i32]);
    isalpha_fn = p._get_or_declare_extern("isalpha", i32, [i32]);
    slen = p._call_str_len(b, target, name="islower.len");
    is_empty = b.icmp_unsigned("==", slen, ir.Constant(i64, 0), name="islower.empty");
    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="islower.loop");
    body_bb = func.append_basic_block(name="islower.body");
    fail_bb = func.append_basic_block(name="islower.fail");
    check_bb = func.append_basic_block(name="islower.check");
    done_bb = func.append_basic_block(name="islower.done");
    b.cbranch(is_empty, fail_bb, loop_bb);
    b.position_at_start(loop_bb);
    idx = b.phi(i64, name="islower.idx");
    has_cased = b.phi(i64, name="islower.hascased");
    idx.add_incoming(ir.Constant(i64, 0), entry_bb);
    has_cased.add_incoming(ir.Constant(i64, 0), entry_bb);
    at_end = b.icmp_unsigned(">=", idx, slen, name="islower.atend");
    b.cbranch(at_end, check_bb, body_bb);
    b.position_at_start(body_bb);
    ch_ptr = b.gep(target, [idx], name="islower.ch.ptr");
    ch = b.load(ch_ptr, name="islower.ch");
    ch_i32 = b.zext(ch, i32, name="islower.ch.i32");
    is_upper = b.call(isupper_fn, [ch_i32], name="islower.isupper");
    is_upper_bool = b.icmp_signed(
        "!=", is_upper, ir.Constant(i32, 0), name="islower.isup"
    );
    next_idx = b.add(idx, ir.Constant(i64, 1), name="islower.next");
    is_alpha = b.call(isalpha_fn, [ch_i32], name="islower.isalpha");
    is_alpha_bool = b.icmp_signed(
        "!=", is_alpha, ir.Constant(i32, 0), name="islower.isalp"
    );
    new_cased = b.select(
        is_alpha_bool, ir.Constant(i64, 1), has_cased, name="islower.newcased"
    );
    idx.add_incoming(next_idx, body_bb);
    has_cased.add_incoming(new_cased, body_bb);
    b.cbranch(is_upper_bool, fail_bb, loop_bb);
    b.position_at_start(check_bb);
    has_any = b.icmp_unsigned(
        "!=", has_cased, ir.Constant(i64, 0), name="islower.hasany"
    );
    b.cbranch(has_any, done_bb, fail_bb);
    b.position_at_start(fail_bb);
    b.branch(done_bb);
    b.position_at_start(done_bb);
    i1 = ir.IntType(1);
    result_phi = b.phi(i1, name="islower.final");
    result_phi.add_incoming(ir.Constant(i1, 1), check_bb);
    result_phi.add_incoming(ir.Constant(i1, 0), fail_bb);
    return result_phi;
}

impl NativeStrEmitter.emit_isnumeric(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_char_test(ctx, target, "isdigit", "isnumeric");
}

impl NativeStrEmitter.emit_isprintable(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_char_test(
        ctx, target, "isprint", "isprintable", empty_is_true=True
    );
}

impl NativeStrEmitter.emit_isspace(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_char_test(ctx, target, "isspace", "isspace");
}

impl NativeStrEmitter.emit_istitle(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    b = get_builder(p);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    isupper_fn = p._get_or_declare_extern("isupper", i32, [i32]);
    islower_fn = p._get_or_declare_extern("islower", i32, [i32]);
    isalpha_fn = p._get_or_declare_extern("isalpha", i32, [i32]);
    slen = p._call_str_len(b, target, name="istitle.len");
    is_empty = b.icmp_unsigned("==", slen, ir.Constant(i64, 0), name="istitle.empty");
    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="istitle.loop");
    body_bb = func.append_basic_block(name="istitle.body");
    fail_bb = func.append_basic_block(name="istitle.fail");
    check_bb = func.append_basic_block(name="istitle.check");
    done_bb = func.append_basic_block(name="istitle.done");
    b.cbranch(is_empty, fail_bb, loop_bb);
    b.position_at_start(loop_bb);
    idx = b.phi(i64, name="istitle.idx");
    prev_cased = b.phi(i64, name="istitle.prevcased");
    has_cased = b.phi(i64, name="istitle.hascased");
    idx.add_incoming(ir.Constant(i64, 0), entry_bb);
    prev_cased.add_incoming(ir.Constant(i64, 0), entry_bb);
    has_cased.add_incoming(ir.Constant(i64, 0), entry_bb);
    at_end = b.icmp_unsigned(">=", idx, slen, name="istitle.atend");
    b.cbranch(at_end, check_bb, body_bb);
    b.position_at_start(body_bb);
    ch_ptr = b.gep(target, [idx], name="istitle.ch.ptr");
    ch = b.load(ch_ptr, name="istitle.ch");
    ch_i32 = b.zext(ch, i32, name="istitle.ch.i32");
    is_up = b.call(isupper_fn, [ch_i32], name="istitle.isup");
    is_up_bool = b.icmp_signed("!=", is_up, ir.Constant(i32, 0), name="istitle.upbool");
    is_lo = b.call(islower_fn, [ch_i32], name="istitle.islo");
    is_lo_bool = b.icmp_signed("!=", is_lo, ir.Constant(i32, 0), name="istitle.lobool");
    is_al = b.call(isalpha_fn, [ch_i32], name="istitle.isal");
    is_al_bool = b.icmp_signed("!=", is_al, ir.Constant(i32, 0), name="istitle.albool");
    prev_was_cased = b.icmp_unsigned(
        "!=", prev_cased, ir.Constant(i64, 0), name="istitle.pwc"
    );
    upper_after_cased = b.and_(is_up_bool, prev_was_cased, name="istitle.uac");
    not_prev_cased = b.not_(prev_was_cased, name="istitle.npc");
    lower_after_noncased = b.and_(is_lo_bool, not_prev_cased, name="istitle.lanc");
    bad = b.or_(upper_after_cased, lower_after_noncased, name="istitle.bad");
    next_idx = b.add(idx, ir.Constant(i64, 1), name="istitle.next");
    new_prev = b.select(
        is_al_bool, ir.Constant(i64, 1), ir.Constant(i64, 0), name="istitle.newprev"
    );
    new_has = b.select(
        is_al_bool, ir.Constant(i64, 1), has_cased, name="istitle.newhas"
    );
    idx.add_incoming(next_idx, body_bb);
    prev_cased.add_incoming(new_prev, body_bb);
    has_cased.add_incoming(new_has, body_bb);
    b.cbranch(bad, fail_bb, loop_bb);
    b.position_at_start(check_bb);
    has_any = b.icmp_unsigned(
        "!=", has_cased, ir.Constant(i64, 0), name="istitle.hasany"
    );
    b.cbranch(has_any, done_bb, fail_bb);
    b.position_at_start(fail_bb);
    b.branch(done_bb);
    b.position_at_start(done_bb);
    i1 = ir.IntType(1);
    result_phi = b.phi(i1, name="istitle.final");
    result_phi.add_incoming(ir.Constant(i1, 1), check_bb);
    result_phi.add_incoming(ir.Constant(i1, 0), fail_bb);
    return result_phi;
}

impl NativeStrEmitter.emit_isupper(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    b = get_builder(p);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    islower_fn = p._get_or_declare_extern("islower", i32, [i32]);
    isalpha_fn = p._get_or_declare_extern("isalpha", i32, [i32]);
    slen = p._call_str_len(b, target, name="isupper.len");
    is_empty = b.icmp_unsigned("==", slen, ir.Constant(i64, 0), name="isupper.empty");
    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="isupper.loop");
    body_bb = func.append_basic_block(name="isupper.body");
    fail_bb = func.append_basic_block(name="isupper.fail");
    check_bb = func.append_basic_block(name="isupper.check");
    done_bb = func.append_basic_block(name="isupper.done");
    b.cbranch(is_empty, fail_bb, loop_bb);
    b.position_at_start(loop_bb);
    idx = b.phi(i64, name="isupper.idx");
    has_cased = b.phi(i64, name="isupper.hascased");
    idx.add_incoming(ir.Constant(i64, 0), entry_bb);
    has_cased.add_incoming(ir.Constant(i64, 0), entry_bb);
    at_end = b.icmp_unsigned(">=", idx, slen, name="isupper.atend");
    b.cbranch(at_end, check_bb, body_bb);
    b.position_at_start(body_bb);
    ch_ptr = b.gep(target, [idx], name="isupper.ch.ptr");
    ch = b.load(ch_ptr, name="isupper.ch");
    ch_i32 = b.zext(ch, i32, name="isupper.ch.i32");
    is_low = b.call(islower_fn, [ch_i32], name="isupper.islow");
    is_low_bool = b.icmp_signed("!=", is_low, ir.Constant(i32, 0), name="isupper.islo");
    next_idx = b.add(idx, ir.Constant(i64, 1), name="isupper.next");
    is_alpha = b.call(isalpha_fn, [ch_i32], name="isupper.isalpha");
    is_alpha_bool = b.icmp_signed(
        "!=", is_alpha, ir.Constant(i32, 0), name="isupper.isalp"
    );
    new_cased = b.select(
        is_alpha_bool, ir.Constant(i64, 1), has_cased, name="isupper.newcased"
    );
    idx.add_incoming(next_idx, body_bb);
    has_cased.add_incoming(new_cased, body_bb);
    b.cbranch(is_low_bool, fail_bb, loop_bb);
    b.position_at_start(check_bb);
    has_any = b.icmp_unsigned(
        "!=", has_cased, ir.Constant(i64, 0), name="isupper.hasany"
    );
    b.cbranch(has_any, done_bb, fail_bb);
    b.position_at_start(fail_bb);
    b.branch(done_bb);
    b.position_at_start(done_bb);
    i1 = ir.IntType(1);
    result_phi = b.phi(i1, name="isupper.final");
    result_phi.add_incoming(ir.Constant(i1, 1), check_bb);
    result_phi.add_incoming(ir.Constant(i1, 0), fail_bb);
    return result_phi;
}

impl NativeStrEmitter.emit_encode(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    b = get_builder(p);
    n = p._call_str_len(b, target, name="enc.len");
    return p._bytes_from_raw(target, n);
}

impl NativeStrEmitter.emit_decode(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return target;
}

impl NativeStrEmitter.emit_translate(
    self: NativeStrEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeStrEmitter.emit_maketrans(
    self: NativeStrEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeBytesEmitter.emit_decode(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    call_node = ctx.receiver_node?.parent?.parent if ctx.receiver_node else None;
    return ctx.pass_ref._emit_bytes_decode(
        target, args, ctx.call_kwargs or {}, call_node
    );
}

impl NativeBytesEmitter.emit_hex(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if args {
        return None;
    }
    return self._kernel_call(ctx, "jac_bytes_hex", [target]);
}

impl NativeBytesEmitter._kernel_call(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, name: str, values: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    fn = p._get_fmt_kernel_fn(name);
    if fn is None or len(fn.args) != len(values) {
        return None;
    }
    coerced: list[ir.Value] = [];
    for (index, value) in enumerate(values) {
        coerced.append(p._coerce_type(value, fn.args[index].type));
    }
    result = get_builder(p).call(fn, coerced, name=f"bytes.{name}");
    p._emit_pending_error_check();
    return result;
}

impl NativeBytesEmitter._optional_bytes(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, arg: ir.Value, target: ir.Value
) -> (tuple[ir.Value, ir.Value] | None) {
    b = get_builder(ctx.pass_ref);
    null = ir.Constant(target.type, None);
    if arg.type == target.type {
        return (arg, b.icmp_unsigned("!=", arg, null, name="bytes.arg.given"));
    }
    if isinstance(arg, ir.Constant)
        and arg.constant is None
        and isinstance(arg.type, ir.PointerType) {
        return (null, ir.Constant(ir.IntType(1), 0));
    }
    if ctx.pass_ref._opt_payload_of(arg.type) != target.type {
        return None;
    }
    tag = b.extract_value(arg, 0, name="bytes.arg.tag");
    given = b.icmp_signed("!=", tag, ir.Constant(tag.type, 0), name="bytes.arg.given");
    payload = b.extract_value(arg, 1, name="bytes.arg.val");
    return (b.select(given, payload, null, name="bytes.arg"), given);
}

impl NativeBytesEmitter._emit_strip(
    self: NativeBytesEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    args: list[ir.Value],
    which: int
) -> (ir.Value | None) {
    if len(args) > 1 {
        return None;
    }
    chars = target;
    has_chars: ir.Value = ir.Constant(ir.IntType(1), 0);
    if args {
        given = self._optional_bytes(ctx, args[0], target);
        if given is None {
            return None;
        }
        (chars, has_chars) = given;
    }
    return self._kernel_call(
        ctx,
        "jac_bytes_strip",
        [target, chars, has_chars, ir.Constant(ir.IntType(64), which)]
    );
}

impl NativeBytesEmitter.emit_fromhex(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    if len(args) != 1 {
        return None;
    }
    return self._kernel_call(ctx, "jac_bytes_fromhex", [args[0]]);
}

impl NativeBytesEmitter.emit_count(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return ctx.pass_ref._emit_bytes_search(target, args, "count");
}

impl NativeBytesEmitter.emit_find(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return ctx.pass_ref._emit_bytes_search(target, args, "find");
}

impl NativeBytesEmitter.emit_rfind(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return ctx.pass_ref._emit_bytes_search(target, args, "rfind");
}

impl NativeBytesEmitter.emit_index(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return ctx.pass_ref._emit_bytes_search(
        target, args, "find", missing="subsection not found"
    );
}

impl NativeBytesEmitter.emit_rindex(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return ctx.pass_ref._emit_bytes_search(
        target, args, "rfind", missing="subsection not found"
    );
}

impl NativeBytesEmitter.emit_startswith(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_affix(ctx, target, args, suffix=False);
}

impl NativeBytesEmitter.emit_endswith(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_affix(ctx, target, args, suffix=True);
}

impl NativeBytesEmitter._emit_affix(
    self: NativeBytesEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    args: list[ir.Value],
    suffix: bool
) -> (ir.Value | None) {
    if not args or len(args) > 3 {
        return None;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    candidates: list[ir.Value] = [];
    if isinstance(args[0].type, ir.LiteralStructType) {
        bytes_ptr = p._get_bytes_struct_type().as_pointer();
        if any(typ != bytes_ptr for typ in args[0].type.elements) {
            return None;
        }
        for index in range(len(args[0].type.members())) {
            candidates.append(b.extract_value(args[0], index, name="affix.item"));
        }
    } elif p._is_bytes_value(args[0]) {
        candidates.append(args[0]);
    } else {
        return None;
    }
    for bound in args[1:] {
        if not isinstance(bound.type, ir.IntType) {
            return None;
        }
    }
    return _emit_affix_match(
        p,
        b,
        p._bytes_data_ptr(target),
        p._bytes_len_val(target),
        [
            (p._bytes_data_ptr(candidate), p._bytes_len_val(candidate))
            for candidate in candidates
        ],
        args[1:],
        suffix
    );
}

impl NativeBytesEmitter.emit_replace(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if len(args) < 2 or len(args) > 3 {
        return None;
    }
    if args[0].type != target.type or args[1].type != target.type {
        return None;
    }
    count: ir.Value = ir.Constant(ir.IntType(64), -1);
    if len(args) == 3 {
        if not isinstance(args[2].type, ir.IntType) {
            return None;
        }
        count = args[2];
    }
    return self._kernel_call(
        ctx, "jac_bytes_replace", [target, args[0], args[1], count]
    );
}

impl NativeBytesEmitter.emit_strip(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_strip(ctx, target, args, 0);
}

impl NativeBytesEmitter.emit_lstrip(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_strip(ctx, target, args, 1);
}

impl NativeBytesEmitter.emit_rstrip(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_strip(ctx, target, args, 2);
}

impl NativeBytesEmitter.emit_removeprefix(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if len(args) != 1 or args[0].type != target.type {
        return None;
    }
    return self._kernel_call(
        ctx, "jac_bytes_remove_affix", [target, args[0], ir.Constant(ir.IntType(1), 0)]
    );
}

impl NativeBytesEmitter.emit_removesuffix(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if len(args) != 1 or args[0].type != target.type {
        return None;
    }
    return self._kernel_call(
        ctx, "jac_bytes_remove_affix", [target, args[0], ir.Constant(ir.IntType(1), 1)]
    );
}

impl NativeBytesEmitter.emit_split(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_split(ctx, target, args, "jac_bytes_split");
}

impl NativeBytesEmitter._emit_split(
    self: NativeBytesEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    args: list[ir.Value],
    helper: str
) -> (ir.Value | None) {
    kwargs = ctx?.call_kwargs or {};
    if len(args) > 2
        or any(k not in ("sep", "maxsplit") for k in kwargs)
        or (args and "sep" in kwargs)
        or (len(args) == 2 and "maxsplit" in kwargs) {
        return None;
    }
    p = ctx.pass_ref;
    named: dict[str, ir.Value] = {};
    for (key, expr) in kwargs.items() {
        value = p._codegen_expr(expr);
        if value is None {
            return None;
        }
        named[key] = value;
    }
    sep_arg: (ir.Value | None) = named.get("sep", args[0] if args else None);
    max_arg: (ir.Value | None) = named.get(
        "maxsplit", args[1] if len(args) == 2 else None
    );
    i64 = ir.IntType(64);
    sep = target;
    has_sep: ir.Value = ir.Constant(ir.IntType(1), 0);
    if sep_arg is not None {
        given = self._optional_bytes(ctx, sep_arg, target);
        if given is None {
            return None;
        }
        (sep, has_sep) = given;
    }
    maxsplit: ir.Value = ir.Constant(i64, -1);
    if max_arg is not None {
        if not isinstance(max_arg.type, ir.IntType) {
            return None;
        }
        maxsplit = max_arg;
    }
    result = self._kernel_call(ctx, helper, [target, sep, has_sep, maxsplit]);
    if "sep" in kwargs and sep_arg is not None {
        p._release_owned_args([sep_arg], op="bytes_split_sep");
    }
    return result;
}

impl NativeBytesEmitter.emit_rsplit(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_split(ctx, target, args, "jac_bytes_rsplit");
}

impl NativeBytesEmitter.emit_splitlines(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    kwargs = ctx?.call_kwargs or {};
    if len(args) > 1
        or any(k != "keepends" for k in kwargs)
        or (args and "keepends" in kwargs) {
        return None;
    }
    keepends: ir.Value = args[0] if args else ir.Constant(ir.IntType(1), 0);
    if "keepends" in kwargs {
        given = ctx.pass_ref._codegen_expr(kwargs["keepends"]);
        if given is None {
            return None;
        }
        keepends = given;
    }
    return self._kernel_call(ctx, "jac_bytes_splitlines", [target, keepends]);
}

impl NativeBytesEmitter.emit_join(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if len(args) != 1 {
        return None;
    }
    fn = ctx.pass_ref._get_fmt_kernel_fn("jac_bytes_join");
    if fn is None or args[0].type != fn.args[1].type {
        return None;
    }
    return self._kernel_call(ctx, "jac_bytes_join", [target, args[0]]);
}

impl NativeBytesEmitter.emit_partition(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if len(args) != 1 or args[0].type != target.type {
        return None;
    }
    return self._kernel_call(
        ctx, "jac_bytes_partition", [target, args[0], ir.Constant(ir.IntType(1), 0)]
    );
}

impl NativeBytesEmitter.emit_rpartition(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if len(args) != 1 or args[0].type != target.type {
        return None;
    }
    return self._kernel_call(
        ctx, "jac_bytes_partition", [target, args[0], ir.Constant(ir.IntType(1), 1)]
    );
}

impl NativeBytesEmitter.emit_capitalize(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if args {
        return None;
    }
    return self._kernel_call(ctx, "jac_bytes_capitalize", [target]);
}

impl NativeBytesEmitter.emit_lower(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if args {
        return None;
    }
    return self._kernel_call(ctx, "jac_bytes_lower", [target]);
}

impl NativeBytesEmitter.emit_upper(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if args {
        return None;
    }
    return self._kernel_call(ctx, "jac_bytes_upper", [target]);
}

impl NativeBytesEmitter.emit_title(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if args {
        return None;
    }
    return self._kernel_call(ctx, "jac_bytes_title", [target]);
}

impl NativeBytesEmitter.emit_swapcase(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if args {
        return None;
    }
    return self._kernel_call(ctx, "jac_bytes_swapcase", [target]);
}

impl NativeBytesEmitter._emit_check(
    self: NativeBytesEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    args: list[ir.Value],
    kind: int
) -> (ir.Value | None) {
    if args {
        return None;
    }
    return self._kernel_call(
        ctx, "jac_bytes_check", [target, ir.Constant(ir.IntType(64), kind)]
    );
}

impl NativeBytesEmitter.emit_isalnum(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_check(ctx, target, args, 0);
}

impl NativeBytesEmitter.emit_isalpha(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_check(ctx, target, args, 1);
}

impl NativeBytesEmitter.emit_isascii(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_check(ctx, target, args, 4);
}

impl NativeBytesEmitter.emit_isdigit(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_check(ctx, target, args, 2);
}

impl NativeBytesEmitter.emit_islower(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_check(ctx, target, args, 5);
}

impl NativeBytesEmitter.emit_isspace(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_check(ctx, target, args, 3);
}

impl NativeBytesEmitter.emit_istitle(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_check(ctx, target, args, 7);
}

impl NativeBytesEmitter.emit_isupper(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_check(ctx, target, args, 6);
}

impl NativeBytesEmitter._emit_pad(
    self: NativeBytesEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    args: list[ir.Value],
    which: int
) -> (ir.Value | None) {
    if not args or len(args) > 2 or not isinstance(args[0].type, ir.IntType) {
        return None;
    }
    fill = target;
    has_fill: ir.Value = ir.Constant(ir.IntType(1), 0);
    if len(args) == 2 {
        if args[1].type != target.type {
            return None;
        }
        fill = args[1];
        has_fill = ir.Constant(ir.IntType(1), 1);
    }
    return self._kernel_call(
        ctx,
        "jac_bytes_pad",
        [target, args[0], fill, has_fill, ir.Constant(ir.IntType(64), which)]
    );
}

impl NativeBytesEmitter.emit_center(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_pad(ctx, target, args, 2);
}

impl NativeBytesEmitter.emit_ljust(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_pad(ctx, target, args, 0);
}

impl NativeBytesEmitter.emit_rjust(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_pad(ctx, target, args, 1);
}

impl NativeBytesEmitter.emit_zfill(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if len(args) != 1 or not isinstance(args[0].type, ir.IntType) {
        return None;
    }
    return self._kernel_call(ctx, "jac_bytes_zfill", [target, args[0]]);
}

impl NativeBytesEmitter.emit_expandtabs(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    kwargs = ctx?.call_kwargs or {};
    if len(args) > 1
        or any(k != "tabsize" for k in kwargs)
        or (args and "tabsize" in kwargs) {
        return None;
    }
    tabsize: ir.Value = args[0] if args else ir.Constant(ir.IntType(64), 8);
    if "tabsize" in kwargs {
        given = ctx.pass_ref._codegen_expr(kwargs["tabsize"]);
        if given is None {
            return None;
        }
        tabsize = given;
    }
    if not isinstance(tabsize.type, ir.IntType) {
        return None;
    }
    return self._kernel_call(ctx, "jac_bytes_expandtabs", [target, tabsize]);
}

impl NativeBytesEmitter.emit_translate(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    kwargs = ctx?.call_kwargs or {};
    if not args
        or len(args) > 2
        or any(k != "delete" for k in kwargs)
        or (len(args) == 2 and "delete" in kwargs) {
        return None;
    }
    given = self._optional_bytes(ctx, args[0], target);
    if given is None {
        return None;
    }
    (table, has_table) = given;
    delete: ir.Value = target;
    has_delete: ir.Value = ir.Constant(ir.IntType(1), 0);
    if len(args) == 2 or "delete" in kwargs {
        chosen = args[1]
            if len(args) == 2
            else ctx.pass_ref._codegen_expr(kwargs["delete"]);
        if chosen is None or chosen.type != target.type {
            return None;
        }
        delete = chosen;
        has_delete = ir.Constant(ir.IntType(1), 1);
    }
    result = self._kernel_call(
        ctx, "jac_bytes_translate", [target, table, has_table, delete, has_delete]
    );
    if "delete" in kwargs {
        ctx.pass_ref._release_owned_args([delete], op="bytes_translate_delete");
    }
    return result;
}

impl NativeBytesEmitter.emit_maketrans(
    self: NativeBytesEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    if len(args) != 2 {
        return None;
    }
    return self._kernel_call(ctx, "jac_bytes_maketrans", [args[0], args[1]]);
}

impl NativeListEmitter.emit_append(
    self: NativeListEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    helpers = p.list_helpers.get(ctx.type_key);
    if helpers is None or not args {
        return None;
    }

    _boxed_val = p._variadic_elem_coerce(
        p._box_value_tuple(p._wrap_fn_as_closure_value(args[0])), ctx.receiver_node
    );
    if p._reject_ptr_into_raw_slot(
        None, _boxed_val, helpers["elem_type"], "list append"
    ) {
        return ir.Constant(ir.IntType(64), 0);
    }
    val = p._coerce_container_element(_boxed_val, helpers["elem_type"]);
    p._rc_call_with_ctx(
        helpers["append"],
        [target, p._coerce_type(val, helpers["elem_type"])],
        op="append",
        loc=args[0].jac_loc
    );
    p._release_after_store(val, op="append");
    return ir.Constant(ir.IntType(64), 0);
}

impl NativeListEmitter.emit_extend(
    self: NativeListEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    helpers = p.list_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    b = get_builder(p);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    src = args[0];
    if p._opt_payload_of(src.type) is not None {
        src = p._coerce_type(src, target.type);
    }
    if not isinstance(src.type, ir.PointerType) or src.type.is_opaque {
        return None;
    }
    if not isinstance(src.type.pointee, ir.BaseStructType) {
        src = p._coerce_type(src, target.type);
        if not isinstance(src.type, ir.PointerType)
            or src.type.is_opaque
            or not isinstance(src.type.pointee, ir.BaseStructType) {
            return None;
        }
    }
    src_len_ptr = b.gep(
        src, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="ext.src.len.ptr"
    );
    src_len = b.load(src_len_ptr, name="ext.src.len");
    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="ext.loop");
    body_bb = func.append_basic_block(name="ext.body");
    done_bb = func.append_basic_block(name="ext.done");
    b.branch(loop_bb);
    b.position_at_start(loop_bb);
    idx = b.phi(i64, name="ext.idx");
    idx.add_incoming(ir.Constant(i64, 0), entry_bb);
    at_end = b.icmp_unsigned(">=", idx, src_len, name="ext.atend");
    b.cbranch(at_end, done_bb, body_bb);
    b.position_at_start(body_bb);
    src_helpers = helpers;
    if src.type != target.type {
        for (_sk, _sty) in p.list_types.items() {
            if src.type == _sty.as_pointer() {
                _sh = p.list_helpers.get(_sk);
                if _sh is not None {
                    src_helpers = _sh;
                }
                break;
            }
        }
    }
    elem: ir.Value = b.call(src_helpers["get"], [src, idx], name="ext.elem");
    if elem.type != helpers["elem_type"] {
        elem = p._coerce_type(elem, helpers["elem_type"]);
    }
    _aos_struct = p._aos_elem_struct(ctx.type_key);
    b.call(
        helpers["push"] if _aos_struct is not None else helpers["append"],
        [target, elem]
    );
    next_idx = b.add(idx, ir.Constant(i64, 1), name="ext.next");
    idx.add_incoming(next_idx, body_bb);
    b.branch(loop_bb);
    b.position_at_start(done_bb);
    if _aos_struct is not None and src_helpers is helpers {
        b.store(ir.Constant(i64, 0), src_len_ptr);
    }
    p._release_owned_args(args, op="extend_arg");
    return ir.Constant(i64, 0);
}

impl NativeListEmitter.emit_insert(
    self: NativeListEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if len(args) < 2 {
        return None;
    }
    p = ctx.pass_ref;
    helpers = p.list_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    b = get_builder(p);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    insert_idx = args[0];
    _ins_wrapped = p._wrap_fn_as_closure_value(args[1]);
    insert_arg = p._variadic_elem_coerce(_ins_wrapped, ctx.receiver_node);
    if p._reject_ptr_into_raw_slot(
        None, insert_arg, helpers["elem_type"], "list insert"
    ) {
        return ir.Constant(i64, 0);
    }
    insert_val = p._coerce_type(insert_arg, helpers["elem_type"]);
    _aos_struct = p._aos_elem_struct(ctx.type_key);
    if _aos_struct is not None {
        return self._emit_aos_insert(
            ctx, target, p._coerce_type(insert_idx, i64), insert_val, _aos_struct
        );
    }

    b.call(helpers["append"], [target, insert_val]);

    len_ptr = b.gep(
        target, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="ins.len.ptr"
    );
    new_len = b.load(len_ptr, name="ins.newlen");
    last_idx = b.sub(new_len, ir.Constant(i64, 1), name="ins.last");

    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="ins.loop");
    body_bb = func.append_basic_block(name="ins.body");
    done_bb = func.append_basic_block(name="ins.done");
    b.branch(loop_bb);
    b.position_at_start(loop_bb);
    si = b.phi(i64, name="ins.si");
    si.add_incoming(last_idx, entry_bb);
    at_pos = b.icmp_signed("<=", si, insert_idx, name="ins.atpos");
    b.cbranch(at_pos, done_bb, body_bb);
    b.position_at_start(body_bb);
    prev = b.sub(si, ir.Constant(i64, 1), name="ins.prev");
    prev_val = b.call(helpers["get"], [target, prev], name="ins.pval");
    b.call(helpers["set"], [target, si, prev_val]);
    si.add_incoming(prev, body_bb);
    b.branch(loop_bb);
    b.position_at_start(done_bb);

    b.call(helpers["set"], [target, insert_idx, insert_val]);

    if _ins_wrapped is not args[1] {
        p._release_owned_args([_ins_wrapped], op="list_insert_wrap");
    }
    return ir.Constant(i64, 0);
}

impl NativeListEmitter.emit_remove(
    self: NativeListEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    helpers = p.list_helpers.get(ctx.type_key);
    if helpers is None or p._elem_kind(helpers["elem_type"]) == "jacval" {
        return None;
    }
    if p._aos_elem_struct(ctx.type_key) is not None {
        return None;
    }
    b = get_builder(p);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    search_val = p._coerce_type(args[0], helpers["elem_type"]);
    len_ptr = b.gep(
        target, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="rem.len.ptr"
    );
    list_len = b.load(len_ptr, name="rem.len");
    func = b.basic_block.function;
    entry_bb = b.basic_block;
    find_bb = func.append_basic_block(name="rem.find");
    find_body = func.append_basic_block(name="rem.find.body");
    found_bb = func.append_basic_block(name="rem.found");
    shift_bb = func.append_basic_block(name="rem.shift");
    shift_body = func.append_basic_block(name="rem.shift.body");
    done_bb = func.append_basic_block(name="rem.done");
    b.branch(find_bb);

    b.position_at_start(find_bb);
    fi = b.phi(i64, name="rem.fi");
    fi.add_incoming(ir.Constant(i64, 0), entry_bb);
    at_end = b.icmp_unsigned(">=", fi, list_len, name="rem.atend");
    b.cbranch(at_end, done_bb, find_body);
    b.position_at_start(find_body);
    elem: ir.Value = b.call(helpers["get"], [target, fi], name="rem.elem");
    if ctx.receiver_node is not None {
        restored_elem = p._restore_list_read(elem, ctx.receiver_node);
        restored_search = p._restore_list_read(search_val, ctx.receiver_node);
        if restored_elem is None or restored_search is None {
            return None;
        }
        elem = restored_elem;
        search_val = restored_search;
    }
    eq = p._emit_comparison(
        Tok.EE, elem, search_val, isinstance(elem.type, (ir.DoubleType, ir.FloatType))
    );
    if eq is None {
        return None;
    }
    compare_end = b.basic_block;
    next_fi = b.add(fi, ir.Constant(i64, 1), name="rem.nextfi");
    fi.add_incoming(next_fi, compare_end);
    b.cbranch(eq, found_bb, find_bb);

    b.position_at_start(found_bb);

    if isinstance(helpers["elem_type"], ir.PointerType) {
        if p.rc_release_simple_fn is None {
            p._emit_rc_helpers();
        }
        _i8p_lr = ir.IntType(8).as_pointer();
        _lr_elem = b.call(helpers["get"], [target, fi], name="rem_rel_elem");
        _lr_cast = b.bitcast(_lr_elem, _i8p_lr, name="rem_rel_cast");
        b.call(p.rc_release_simple_fn, [_lr_cast]);
    }
    shift_start = b.add(fi, ir.Constant(i64, 1), name="rem.shstart");
    b.branch(shift_bb);
    b.position_at_start(shift_bb);
    si = b.phi(i64, name="rem.si");
    si.add_incoming(shift_start, found_bb);
    shift_end = b.icmp_unsigned(">=", si, list_len, name="rem.shend");
    b.cbranch(shift_end, done_bb, shift_body);
    b.position_at_start(shift_body);
    prev = b.sub(si, ir.Constant(i64, 1), name="rem.prev");
    if isinstance(helpers["elem_type"], ir.PointerType) {
        _sh_dpp = b.gep(
            target, [ir.Constant(i32, 0), ir.Constant(i32, 2)], name="sh_dpp"
        );
        _sh_da = b.load(_sh_dpp, name="sh_da");
        _sh_src = b.gep(_sh_da, [si], name="sh_src");
        _sh_val = b.load(_sh_src, name="sh_val");
        _sh_dst = b.gep(_sh_da, [prev], name="sh_dst");
        b.store(_sh_val, _sh_dst);
    } else {
        val = b.call(helpers["get"], [target, si], name="rem.val");
        b.call(helpers["set"], [target, prev, val]);
    }
    next_si = b.add(si, ir.Constant(i64, 1), name="rem.nextsi");
    si.add_incoming(next_si, shift_body);
    b.branch(shift_bb);

    b.position_at_start(done_bb);

    found_phi = b.phi(i64, name="rem.found");
    found_phi.add_incoming(ir.Constant(i64, 0), find_bb);
    found_phi.add_incoming(ir.Constant(i64, 1), shift_bb);
    was_found = b.icmp_unsigned(
        "!=", found_phi, ir.Constant(i64, 0), name="rem.wasfound"
    );
    new_len = b.sub(list_len, ir.Constant(i64, 1), name="rem.newlen");
    final_len = b.select(was_found, new_len, list_len, name="rem.finallen");
    b.store(final_len, len_ptr);
    return ir.Constant(i64, 0);
}

impl NativeListEmitter.emit_pop(
    self: NativeListEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    helpers = p.list_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    b = get_builder(p);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    len_ptr = b.gep(
        target, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="pop.len.ptr"
    );
    cur_len = b.load(len_ptr, name="pop.len");
    new_len = b.sub(cur_len, ir.Constant(i64, 1), name="pop.newlen");

    pop_idx = new_len;
    if args {
        raw_idx = p._coerce_type(args[0], i64);
        is_neg = b.icmp_signed("<", raw_idx, ir.Constant(i64, 0), name="pop.idx.neg");
        adj_idx = b.add(raw_idx, cur_len, name="pop.idx.adj");
        pop_idx = b.select(is_neg, adj_idx, raw_idx, name="pop.idx");
    }
    _aos_struct = p._aos_elem_struct(ctx.type_key);
    if _aos_struct is not None {
        return self._emit_aos_pop(ctx, target, args, _aos_struct);
    }
    popped = b.call(helpers["get"], [target, pop_idx], name="pop.val");

    is_ptr = p._elem_kind(helpers["elem_type"]) != "raw";
    func = b.basic_block.function;
    shift_start = b.add(pop_idx, ir.Constant(i64, 1), name="pop.shstart");
    shift_bb = func.append_basic_block(name="pop.shift");
    shift_body = func.append_basic_block(name="pop.shift.body");
    done_bb = func.append_basic_block(name="pop.shift.done");
    entry_bb = b.basic_block;
    b.branch(shift_bb);
    b.position_at_start(shift_bb);
    si = b.phi(i64, name="pop.si");
    si.add_incoming(shift_start, entry_bb);
    at_end = b.icmp_unsigned(">=", si, cur_len, name="pop.shend");
    b.cbranch(at_end, done_bb, shift_body);
    b.position_at_start(shift_body);
    prev = b.sub(si, ir.Constant(i64, 1), name="pop.prev");
    if is_ptr {
        _dpp = b.gep(
            target, [ir.Constant(i32, 0), ir.Constant(i32, 2)], name="pop.dpp"
        );
        _da = b.load(_dpp, name="pop.da");
        _src = b.gep(_da, [si], name="pop.src");
        _val = b.load(_src, name="pop.shval");
        _dst = b.gep(_da, [prev], name="pop.dst");
        b.store(_val, _dst);
    } else {
        _v = b.call(helpers["get"], [target, si], name="pop.shval");
        b.call(helpers["set"], [target, prev, _v]);
    }
    next_si = b.add(si, ir.Constant(i64, 1), name="pop.nextsi");
    si.add_incoming(next_si, shift_body);
    b.branch(shift_bb);
    b.position_at_start(done_bb);
    b.store(new_len, len_ptr);
    result: ir.Value = popped;
    if ctx.receiver_node is not None {
        restored = p._restore_list_read(popped, ctx.receiver_node);
        if restored is not None {
            result = restored;
        }
    }
    if is_ptr {
        p._mark_owned(result);
    }
    return result;
}

impl NativeListEmitter.emit_clear(
    self: NativeListEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    b = get_builder(p);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    helpers = p.list_helpers.get(ctx.type_key);
    len_ptr = b.gep(
        target, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="clear.len.ptr"
    );

    if helpers is not None
        and p._elem_kind(helpers["elem_type"]) != "raw"
        and not p._nogc_headerless() {
        _cur_len_c = b.load(len_ptr, name="clr_len");
        _data_pp_c = b.gep(
            target, [ir.Constant(i32, 0), ir.Constant(i32, 2)], name="clr_data_pp"
        );
        _data_arr_c = b.load(_data_pp_c, name="clr_data");
        _func_c = b.basic_block.function;
        _clr_loop_bb = _func_c.append_basic_block("clr_loop");
        _clr_body_bb = _func_c.append_basic_block("clr_body");
        _clr_end_bb = _func_c.append_basic_block("clr_end");
        _clr_i_a = p._entry_alloca(i64, "clr_i");
        b.store(ir.Constant(i64, 0), _clr_i_a);
        b.branch(_clr_loop_bb);

        p.builder.position_at_end(_clr_loop_bb);
        b = p.builder;
        _li_c = b.load(_clr_i_a, name="clr_li");
        _clr_cmp = b.icmp_unsigned(">=", _li_c, _cur_len_c, name="clr_done");
        b.cbranch(_clr_cmp, _clr_end_bb, _clr_body_bb);

        p.builder.position_at_end(_clr_body_bb);
        b = p.builder;
        _li2_c = b.load(_clr_i_a, name="clr_li2");
        _ep_c = b.gep(_data_arr_c, [_li2_c], name="clr_ep");
        _ev_c = b.load(_ep_c, name="clr_ev");
        p._emit_elem_release(b, helpers["elem_type"], _ev_c);
        _li3_c = b.load(_clr_i_a, name="clr_li3");
        _ni_c = b.add(_li3_c, ir.Constant(i64, 1), name="clr_ni");
        b.store(_ni_c, _clr_i_a);
        b.branch(_clr_loop_bb);

        p.builder.position_at_end(_clr_end_bb);
        b = p.builder;
    }
    b.store(ir.Constant(i64, 0), len_ptr);
    return ir.Constant(i64, 0);
}

impl NativeListEmitter.emit_index(
    self: NativeListEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    helpers = p.list_helpers.get(ctx.type_key);
    if helpers is None or p._elem_kind(helpers["elem_type"]) == "jacval" {
        return None;
    }
    b = get_builder(p);
    i64 = ir.IntType(64);
    i32 = ir.IntType(32);
    search_val = p._coerce_type(args[0], helpers["elem_type"]);
    len_ptr = b.gep(
        target, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="idx.len.ptr"
    );
    list_len = b.load(len_ptr, name="idx.len");
    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="idx.loop");
    check_bb = func.append_basic_block(name="idx.check");
    found_bb = func.append_basic_block(name="idx.found");
    done_bb = func.append_basic_block(name="idx.done");
    b.branch(loop_bb);
    b.position_at_start(loop_bb);
    idx = b.phi(i64, name="idx.i");
    idx.add_incoming(ir.Constant(i64, 0), entry_bb);
    at_end = b.icmp_unsigned(">=", idx, list_len, name="idx.atend");
    b.cbranch(at_end, done_bb, check_bb);
    b.position_at_start(check_bb);
    elem: ir.Value = b.call(helpers["get"], [target, idx], name="idx.elem");
    if ctx.receiver_node is not None {
        restored_elem = p._restore_list_read(elem, ctx.receiver_node);
        restored_search = p._restore_list_read(search_val, ctx.receiver_node);
        if restored_elem is None or restored_search is None {
            return None;
        }
        elem = restored_elem;
        search_val = restored_search;
    }
    eq = p._emit_comparison(
        Tok.EE, elem, search_val, isinstance(elem.type, (ir.DoubleType, ir.FloatType))
    );
    if eq is None {
        return None;
    }
    compare_end = b.basic_block;
    next_idx = b.add(idx, ir.Constant(i64, 1), name="idx.next");
    b.cbranch(eq, found_bb, loop_bb);
    idx.add_incoming(next_idx, compare_end);
    b.position_at_start(found_bb);
    b.branch(done_bb);
    b.position_at_start(done_bb);
    result = b.phi(i64, name="idx.result");
    result.add_incoming(ir.Constant(i64, -1), loop_bb);
    result.add_incoming(idx, found_bb);

    miss = b.icmp_signed("==", result, ir.Constant(i64, -1), name="idx.miss");
    p._emit_runtime_raise(miss, "ValueError", "list.index(x): x not in list");
    return result;
}

impl NativeListEmitter.emit_count(
    self: NativeListEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    helpers = p.list_helpers.get(ctx.type_key);
    if helpers is None or p._elem_kind(helpers["elem_type"]) == "jacval" {
        return None;
    }
    b = get_builder(p);
    i64 = ir.IntType(64);
    i32 = ir.IntType(32);
    search_val = p._coerce_type(args[0], helpers["elem_type"]);
    len_ptr = b.gep(
        target, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="cnt.len.ptr"
    );
    list_len = b.load(len_ptr, name="cnt.len");
    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="cnt.loop");
    body_bb = func.append_basic_block(name="cnt.body");
    inc_bb = func.append_basic_block(name="cnt.inc");
    done_bb = func.append_basic_block(name="cnt.done");
    b.branch(loop_bb);
    b.position_at_start(loop_bb);
    idx = b.phi(i64, name="cnt.idx");
    count = b.phi(i64, name="cnt.count");
    idx.add_incoming(ir.Constant(i64, 0), entry_bb);
    count.add_incoming(ir.Constant(i64, 0), entry_bb);
    at_end = b.icmp_unsigned(">=", idx, list_len, name="cnt.atend");
    b.cbranch(at_end, done_bb, body_bb);
    b.position_at_start(body_bb);
    elem: ir.Value = b.call(helpers["get"], [target, idx], name="cnt.elem");
    if ctx.receiver_node is not None {
        restored_elem = p._restore_list_read(elem, ctx.receiver_node);
        restored_search = p._restore_list_read(search_val, ctx.receiver_node);
        if restored_elem is None or restored_search is None {
            return None;
        }
        elem = restored_elem;
        search_val = restored_search;
    }
    eq = p._emit_comparison(
        Tok.EE, elem, search_val, isinstance(elem.type, (ir.DoubleType, ir.FloatType))
    );
    if eq is None {
        return None;
    }
    compare_end = b.basic_block;
    next_idx = b.add(idx, ir.Constant(i64, 1), name="cnt.next");
    b.cbranch(eq, inc_bb, loop_bb);
    idx.add_incoming(next_idx, compare_end);
    count.add_incoming(count, compare_end);
    b.position_at_start(inc_bb);
    new_count = b.add(count, ir.Constant(i64, 1), name="cnt.inc");
    next_idx2 = b.add(idx, ir.Constant(i64, 1), name="cnt.next2");
    idx.add_incoming(next_idx2, inc_bb);
    count.add_incoming(new_count, inc_bb);
    b.branch(loop_bb);
    b.position_at_start(done_bb);
    return count;
}

impl NativeListEmitter.emit_sort(
    self: NativeListEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    helpers = p.list_helpers.get(ctx.type_key);
    if helpers is None or p._elem_kind(helpers["elem_type"]) == "jacval" {
        return None;
    }
    b = get_builder(p);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    zero = ir.Constant(i64, 0);
    one = ir.Constant(i64, 1);
    elem_type = helpers["elem_type"];

    _kw: dict[str, UniNode] = ctx?.call_kwargs or {};
    _key_node = _kw.get("key");
    _rev_node = _kw.get("reverse");
    _unknown_kw = [
        k
        for k in _kw.keys()
        if k not in ("key", "reverse")
    ];
    if _unknown_kw {
        p.ctx.emit(
            E5092,
            node_override=_key_node or _rev_node,
            kind="sort keyword argument",
            name=", ".join(_unknown_kw)
        );
        return None;
    }
    key_fn: (ir.Value | None) = None;
    key_signature: (ir.FunctionType | None) = None;
    key_extra: list[ir.Value] = [];
    key_owner: (ir.Value | None) = None;
    if _key_node is not None {
        p._pending_lambda_captures = None;
        _key_val = p._codegen_expr(_key_node);
        _key_caps = p._pending_lambda_captures
            or p.scope.lambda_captures(p._get_name(_key_node) or "")
            or [];
        p._pending_lambda_captures = None;
        _closure = p._closure_struct_of(_key_val.type)
            if _key_val is not None
            else None;
        if _closure is not None {
            (_struct, key_signature) = p.closure_sig_registry[_closure];
            fn_slot = b.gep(_key_val, [ir.Constant(i32, 0), ir.Constant(i32, 0)]);
            key_fn = b.inttoptr(b.load(fn_slot), key_signature.as_pointer());
            env_slot = b.gep(_key_val, [ir.Constant(i32, 0), ir.Constant(i32, 1)]);
            key_extra.append(b.load(env_slot));
            key_owner = _key_val;
        } elif isinstance(_key_val, ir.Function) {
            key_fn = _key_val;
            key_signature = _key_val.function_type;
            for (capture_name, slot) in _key_caps {
                key_extra.append(b.load(slot, name=f"sort.cap.{capture_name}"));
            }
        }
        if key_signature is None or len(key_signature.args) != 1 + len(key_extra) {
            p.ctx.emit(
                E5092,
                node_override=_key_node,
                kind="sort key",
                name="key= (expected a single-parameter callable with a native signature)"
            );
            return None;
        }
    }
    rev_i1: (ir.Value | None) = None;
    if _rev_node is not None {
        _rev_val = p._codegen_expr(_rev_node);
        if _rev_val is not None {
            rev_i1 = p._to_bool(_rev_val);
        }
    }
    if key_fn is None or key_signature is None or _key_node is None {
        return self._emit_value_sort(ctx, target, rev_i1);
    }
    return self._emit_key_sort(
        ctx, target, key_fn, key_signature, key_extra, key_owner, rev_i1, _key_node
    );
}

impl NativeListEmitter._emit_key_sort(
    self: NativeListEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    key_fn: ir.Value,
    key_signature: ir.FunctionType,
    key_extra: list[ir.Value],
    key_owner: (ir.Value | None),
    reverse: (ir.Value | None),
    key_node: UniNode
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    helpers = p.list_helpers.get(ctx.type_key);
    b = get_builder(p);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    i8p = ir.IntType(8).as_pointer();
    zero = ir.Constant(i64, 0);
    one = ir.Constant(i64, 1);
    key_type = key_signature.return_type;
    key_ret = p._sort_key_return_type(key_node);
    key_orderable = p._sort_key_orderable(key_ret);
    if (key_orderable is not None and not key_orderable)
        or (key_orderable is None and not p._sort_key_supported(key_type)) {
        p.ctx.emit(E5092, node_override=key_node, kind="sort key", name=SORT_KEY_MSG);
        return None;
    }
    owner_drop: list[ir.Value] = [];
    if key_owner is not None and p._is_owned(key_owner) {
        owner_drop.append(key_owner);
    }
    cmp_float = isinstance(key_type, (ir.DoubleType, ir.FloatType));
    cmp_unsigned = p._sort_key_unsigned(key_node);
    length = b.load(
        b.gep(target, [ir.Constant(i32, 0), ir.Constant(i32, 0)]), name="ksort.len"
    );
    elem_type = helpers["elem_type"];
    assert isinstance(elem_type, ir.Type);
    data_type = elem_type.as_pointer();
    itemsize = p._abi_sizeof(elem_type);
    keysize = p._abi_sizeof(key_type);
    fn = b.basic_block.function;
    allocate = fn.append_basic_block("ksort.allocate");
    key_loop = fn.append_basic_block("ksort.keys");
    key_body = fn.append_basic_block("ksort.keys.body");
    outer = fn.append_basic_block("ksort.merge.pass");
    pass_start = fn.append_basic_block("ksort.merge.start");
    pair = fn.append_basic_block("ksort.merge.pair");
    pair_start = fn.append_basic_block("ksort.merge.pair.start");
    merge = fn.append_basic_block("ksort.merge.item");
    left_check = fn.append_basic_block("ksort.merge.left.check");
    right_check = fn.append_basic_block("ksort.merge.right.check");
    compare = fn.append_basic_block("ksort.merge.compare");
    take_left = fn.append_basic_block("ksort.merge.left");
    take_right = fn.append_basic_block("ksort.merge.right");
    advance = fn.append_basic_block("ksort.merge.advance");
    pair_done = fn.append_basic_block("ksort.merge.pair.done");
    pass_done = fn.append_basic_block("ksort.merge.pass.done");
    publish = fn.append_basic_block("ksort.publish");
    place = fn.append_basic_block("ksort.place");
    place_body = fn.append_basic_block("ksort.place.body");
    drop_keys = fn.append_basic_block("ksort.drop");
    drop_body = fn.append_basic_block("ksort.drop.body");
    finish = fn.append_basic_block("ksort.finish");
    done = fn.append_basic_block("ksort.done");
    index_slot = p._entry_alloca(i64, "ksort.index");
    width_slot = p._entry_alloca(i64, "ksort.width");
    base_slot = p._entry_alloca(i64, "ksort.base");
    left_slot = p._entry_alloca(i64, "ksort.left");
    right_slot = p._entry_alloca(i64, "ksort.right");
    output_slot = p._entry_alloca(i64, "ksort.output");
    source_slot = p._entry_alloca(i64.as_pointer(), "ksort.source");
    target_slot = p._entry_alloca(i64.as_pointer(), "ksort.target");
    failed_slot = p._entry_alloca(ir.IntType(1), "ksort.failed");
    b.cbranch(b.icmp_unsigned("<=", length, one), done, allocate);

    b.position_at_start(allocate);
    widest = max(keysize, itemsize, 16);
    p._emit_runtime_raise(
        b.icmp_unsigned(">", length, ir.Constant(i64, 9223372036854775807 // widest)),
        "MemoryError",
        "sort workspace is too large",
        release_on_error=owner_drop
    );
    malloc = p._get_or_declare_extern("malloc", i8p, [i64]);
    free = p._get_or_declare_extern("free", ir.VoidType(), [i8p]);
    memcpy = p._get_or_declare_extern("memcpy", i8p, [i8p, i8p, i64]);
    keys_raw = b.call(
        malloc, [b.mul(length, ir.Constant(i64, keysize))], name="ksort.keys.raw"
    );
    perm_raw = b.call(
        malloc, [b.mul(length, ir.Constant(i64, 16))], name="ksort.perm.raw"
    );
    alloc_fail = fn.append_basic_block("ksort.alloc.fail");
    alloc_ok = fn.append_basic_block("ksort.alloc.ok");
    b.cbranch(
        b.or_(
            b.icmp_unsigned("==", keys_raw, ir.Constant(i8p, None)),
            b.icmp_unsigned("==", perm_raw, ir.Constant(i8p, None)),
            name="ksort.alloc.failed"
        ),
        alloc_fail,
        alloc_ok
    );
    b.position_at_start(alloc_fail);
    b.call(free, [keys_raw]);
    b.call(free, [perm_raw]);
    p._emit_runtime_raise(
        ir.Constant(ir.IntType(1), 1),
        "MemoryError",
        "cannot allocate sort workspace",
        release_on_error=owner_drop
    );
    b.branch(alloc_ok);
    b.position_at_start(alloc_ok);
    b.store(ir.Constant(ir.IntType(1), 0), failed_slot);
    keys = b.bitcast(keys_raw, key_type.as_pointer(), name="ksort.keys");
    first = b.bitcast(perm_raw, i64.as_pointer(), name="ksort.perm");
    second = b.gep(first, [length], name="ksort.perm.second");
    b.store(zero, index_slot);
    b.branch(key_loop);

    b.position_at_start(key_loop);
    i = b.load(index_slot, name="ksort.i");
    b.cbranch(b.icmp_unsigned("<", i, length), key_body, outer);
    b.position_at_start(key_body);
    elem = b.call(helpers["get"], [target, i], name="ksort.elem");

    key = p._mark_reference_owned(
        b.call(
            key_fn,
            [p._coerce_type(elem, key_signature.args[0])] + key_extra,
            name="ksort.key"
        )
    );
    key_owned = p._is_owned(key);
    key_tuple_owned = key.na_tuple_owned;
    b.store(key, b.gep(keys, [i]));
    b.store(i, b.gep(first, [i]));
    b.store(b.add(i, one), index_slot);
    b.branch(key_loop);

    b.position_at_start(outer);
    b.store(first, source_slot);
    b.store(second, target_slot);
    b.store(one, width_slot);
    merge_pass = fn.append_basic_block("ksort.merge.width");
    b.branch(merge_pass);
    b.position_at_start(merge_pass);
    width = b.load(width_slot);
    b.cbranch(b.icmp_unsigned("<", width, length), pass_start, publish);
    b.position_at_start(pass_start);
    b.store(zero, base_slot);
    b.branch(pair);
    b.position_at_start(pair);
    base = b.load(base_slot);
    b.cbranch(b.icmp_unsigned("<", base, length), pair_start, pass_done);
    b.position_at_start(pair_start);
    middle_raw = b.add(base, width);
    middle = b.select(b.icmp_unsigned("<", middle_raw, length), middle_raw, length);
    end_raw = b.add(middle, width);
    end = b.select(b.icmp_unsigned("<", end_raw, length), end_raw, length);
    source = b.load(source_slot);
    destination = b.load(target_slot);
    b.store(base, left_slot);
    b.store(middle, right_slot);
    b.store(base, output_slot);
    b.branch(merge);
    b.position_at_start(merge);
    output = b.load(output_slot);
    b.cbranch(b.icmp_unsigned("<", output, end), left_check, pair_done);
    b.position_at_start(left_check);
    left = b.load(left_slot);
    right = b.load(right_slot);
    b.cbranch(b.icmp_unsigned(">=", left, middle), take_right, right_check);
    b.position_at_start(right_check);
    b.cbranch(b.icmp_unsigned(">=", right, end), take_left, compare);
    b.position_at_start(compare);
    left_key = b.load(b.gep(keys, [b.load(b.gep(source, [left]))]), name="ksort.lk");
    right_key = b.load(b.gep(keys, [b.load(b.gep(source, [right]))]), name="ksort.rk");
    if cmp_float {
        (left_key, right_key) = p._promote_to_float(
            left_key, right_key, unsigned=cmp_unsigned
        );
    }
    sort_errs = len(p.ctx.errors_had);
    before = p._emit_comparison(
        Tok.LT, right_key, left_key, cmp_float, unsigned=cmp_unsigned, key_ret=key_ret
    );
    after: (ir.Value | None) = None;
    if before is not None and reverse is not None {
        after = p._emit_comparison(
            Tok.LT,
            left_key,
            right_key,
            cmp_float,
            unsigned=cmp_unsigned,
            key_ret=key_ret
        );
    }
    if before is None or (reverse is not None and after is None) {
        if len(p.ctx.errors_had) == sort_errs {
            p.ctx.emit(
                E5092, node_override=key_node, kind="sort key", name=SORT_KEY_MSG
            );
        }
        return None;
    }
    choose_right = before if reverse is None else b.select(reverse, after, before);
    b.cbranch(choose_right, take_right, take_left);
    b.position_at_start(take_left);
    b.store(b.load(b.gep(source, [left])), b.gep(destination, [output]));
    b.store(b.add(left, one), left_slot);
    b.branch(advance);
    b.position_at_start(take_right);
    b.store(b.load(b.gep(source, [right])), b.gep(destination, [output]));
    b.store(b.add(right, one), right_slot);
    b.branch(advance);
    b.position_at_start(advance);
    b.store(b.add(output, one), output_slot);
    b.branch(merge);
    b.position_at_start(pair_done);
    b.store(end, base_slot);
    b.branch(pair);
    b.position_at_start(pass_done);
    previous = b.load(source_slot);
    b.store(b.load(target_slot), source_slot);
    b.store(previous, target_slot);
    b.store(b.mul(width, ir.Constant(i64, 2)), width_slot);
    b.branch(merge_pass);

    b.position_at_start(publish);
    data = b.load(
        b.gep(target, [ir.Constant(i32, 0), ir.Constant(i32, 2)]), name="ksort.data"
    );
    data = b.bitcast(data, data_type, name="ksort.data.typed");
    nbytes = b.mul(length, ir.Constant(i64, itemsize));
    copy_raw = b.call(malloc, [nbytes], name="ksort.copy.raw");
    copy_failed = b.icmp_unsigned(
        "==", copy_raw, ir.Constant(i8p, None), name="ksort.copy.failed"
    );
    b.store(copy_failed, failed_slot);
    copy_ok = fn.append_basic_block("ksort.copy.ok");
    b.cbranch(copy_failed, drop_keys, copy_ok);
    b.position_at_start(copy_ok);
    b.call(memcpy, [copy_raw, b.bitcast(data, i8p), nbytes]);
    copy = b.bitcast(copy_raw, data_type, name="ksort.copy");
    order = b.load(source_slot, name="ksort.order");
    b.store(zero, index_slot);
    b.branch(place);
    b.position_at_start(place);
    j = b.load(index_slot, name="ksort.j");
    b.cbranch(b.icmp_unsigned("<", j, length), place_body, drop_keys);
    b.position_at_start(place_body);
    b.store(b.load(b.gep(copy, [b.load(b.gep(order, [j]))])), b.gep(data, [j]));
    b.store(b.add(j, one), index_slot);
    b.branch(place);

    b.position_at_start(drop_keys);
    b.call(free, [copy_raw]);
    b.store(zero, index_slot);
    drop_loop = fn.append_basic_block("ksort.drop.loop");
    b.branch(drop_loop if key_owned or key_tuple_owned is not None else finish);
    b.position_at_start(drop_loop);
    k = b.load(index_slot, name="ksort.k");
    b.cbranch(b.icmp_unsigned("<", k, length), drop_body, finish);
    b.position_at_start(drop_body);
    held = b.load(b.gep(keys, [k]), name="ksort.held");
    if key_owned {
        p._mark_owned(held);
    }
    held.na_tuple_owned = key_tuple_owned;
    p._release_owned_args([held], op="sort_key");
    b.store(b.add(k, one), index_slot);
    b.branch(drop_loop);

    b.position_at_start(finish);
    b.call(free, [keys_raw]);
    b.call(free, [perm_raw]);
    p._emit_runtime_raise(
        b.load(failed_slot, name="ksort.failed.now"),
        "MemoryError",
        "cannot allocate sort workspace",
        release_on_error=owner_drop
    );
    b.branch(done);
    b.position_at_start(done);
    for owner in owner_drop {
        p._emit_rc_release_simple(owner, op="sort_key", loc="target");
    }
    return ir.Constant(i64, 0);
}

impl NativeListEmitter._emit_value_sort(
    self: NativeListEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    reverse: (ir.Value | None)
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    b = get_builder(p);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    i8p = ir.IntType(8).as_pointer();
    zero = ir.Constant(i64, 0);
    one = ir.Constant(i64, 1);
    length = b.load(b.gep(target, [ir.Constant(i32, 0), ir.Constant(i32, 0)]));
    data = b.load(b.gep(target, [ir.Constant(i32, 0), ir.Constant(i32, 2)]));
    assert isinstance(data.type, ir.PointerType) and not data.type.is_opaque;
    elem_type = data.type.pointee_type;
    itemsize = p._abi_sizeof(elem_type);
    checked_elem: (TypeBase | None) = None;
    _sort_sources: list[UniNode | None] = [ctx.receiver_node, ctx.call_node];
    for source_node in _sort_sources {
        elem_args = (
            p._agg_key_args(p._flow_narrowed_type_of(source_node), "list")
                if source_node is not None
                else None
        );
        if elem_args {
            checked_elem = elem_args[0];
            break;
        }
    }
    orderable = p._sort_key_orderable(checked_elem);
    compare_as_str = isinstance(elem_type, ir.PointerType)
        and (orderable is None or p._container_class_name(checked_elem) == "str");
    if isinstance(elem_type, ir.PointerType)
        and orderable is not None
        and not orderable {
        p.ctx.emit(
            E5092,
            node_override=ctx.call_node or ctx.receiver_node,
            kind="sort",
            name=SORT_KEY_MSG
        );
        return None;
    }
    fn = b.basic_block.function;
    allocate = fn.append_basic_block("sort.allocate");
    outer = fn.append_basic_block("sort.merge.pass");
    pass_start = fn.append_basic_block("sort.merge.start");
    pair = fn.append_basic_block("sort.merge.pair");
    pair_start = fn.append_basic_block("sort.merge.pair.start");
    merge = fn.append_basic_block("sort.merge.item");
    left_check = fn.append_basic_block("sort.merge.left.check");
    right_check = fn.append_basic_block("sort.merge.right.check");
    compare = fn.append_basic_block("sort.merge.compare");
    take_left = fn.append_basic_block("sort.merge.left");
    take_right = fn.append_basic_block("sort.merge.right");
    advance = fn.append_basic_block("sort.merge.advance");
    pair_done = fn.append_basic_block("sort.merge.pair.done");
    pass_done = fn.append_basic_block("sort.merge.pass.done");
    publish = fn.append_basic_block("sort.publish");
    done = fn.append_basic_block("sort.done");
    width_slot = p._entry_alloca(i64, "sort.width");
    base_slot = p._entry_alloca(i64, "sort.base");
    left_slot = p._entry_alloca(i64, "sort.left");
    right_slot = p._entry_alloca(i64, "sort.right");
    output_slot = p._entry_alloca(i64, "sort.output");
    source_slot = p._entry_alloca(data.type, "sort.source");
    target_slot = p._entry_alloca(data.type, "sort.target");
    b.cbranch(b.icmp_unsigned("<=", length, one), done, allocate);
    b.position_at_start(allocate);
    too_large = b.icmp_unsigned(
        ">", length, ir.Constant(i64, 9223372036854775807 // (itemsize * 2))
    );
    p._emit_runtime_raise(too_large, "MemoryError", "sort workspace is too large");
    nbytes = b.mul(length, ir.Constant(i64, itemsize));
    malloc = p._heap_extern("malloc");
    free = p._heap_extern("free");
    memcpy = p._get_or_declare_extern("memcpy", i8p, [i8p, i8p, i64]);
    raw = b.call(malloc, [b.mul(nbytes, ir.Constant(i64, 2))], name="sort.workspace");
    p._emit_runtime_raise(
        b.icmp_unsigned("==", raw, ir.Constant(i8p, None)),
        "MemoryError",
        "cannot allocate sort workspace"
    );
    first = b.bitcast(raw, data.type);
    second = b.gep(first, [length]);
    b.call(memcpy, [raw, b.bitcast(data, i8p), nbytes]);
    b.store(first, source_slot);
    b.store(second, target_slot);
    b.store(one, width_slot);
    b.branch(outer);
    b.position_at_start(outer);
    width = b.load(width_slot);
    b.cbranch(b.icmp_unsigned("<", width, length), pass_start, publish);
    b.position_at_start(pass_start);
    b.store(zero, base_slot);
    b.branch(pair);
    b.position_at_start(pair);
    base = b.load(base_slot);
    b.cbranch(b.icmp_unsigned("<", base, length), pair_start, pass_done);
    b.position_at_start(pair_start);
    middle_raw = b.add(base, width);
    middle = b.select(b.icmp_unsigned("<", middle_raw, length), middle_raw, length);
    end_raw = b.add(middle, width);
    end = b.select(b.icmp_unsigned("<", end_raw, length), end_raw, length);
    source = b.load(source_slot);
    destination = b.load(target_slot);
    b.store(base, left_slot);
    b.store(middle, right_slot);
    b.store(base, output_slot);
    b.branch(merge);
    b.position_at_start(merge);
    output = b.load(output_slot);
    b.cbranch(b.icmp_unsigned("<", output, end), left_check, pair_done);
    b.position_at_start(left_check);
    left = b.load(left_slot);
    right = b.load(right_slot);
    b.cbranch(b.icmp_unsigned(">=", left, middle), take_right, right_check);
    b.position_at_start(right_check);
    b.cbranch(b.icmp_unsigned(">=", right, end), take_left, compare);
    b.position_at_start(compare);
    a = b.load(b.gep(source, [left]));
    c = b.load(b.gep(source, [right]));
    if isinstance(elem_type, (ir.DoubleType, ir.FloatType)) {
        before = b.fcmp_ordered("<", c, a);
        after = b.fcmp_ordered("<", a, c);
    } elif compare_as_str {
        result = p._call_str_cmp(
            b, b.bitcast(a, i8p), b.bitcast(c, i8p), name="sort.compare"
        );
        before = b.icmp_signed(">", result, ir.Constant(i32, 0));
        after = b.icmp_signed("<", result, ir.Constant(i32, 0));
    } elif isinstance(elem_type, ir.PointerType) {
        sort_errs = len(p.ctx.errors_had);
        ordered_before = p._emit_comparison(Tok.LT, c, a, False, key_ret=checked_elem);
        ordered_after = (
            p._emit_comparison(Tok.LT, a, c, False, key_ret=checked_elem)
                if ordered_before is not None and reverse is not None
                else None
        );
        if ordered_before is None or (reverse is not None and ordered_after is None) {
            if len(p.ctx.errors_had) == sort_errs {
                p.ctx.emit(
                    E5092,
                    node_override=ctx.call_node or ctx.receiver_node,
                    kind="sort",
                    name=SORT_KEY_MSG
                );
            }
            return None;
        }
        before = ordered_before;
        after = ordered_after if ordered_after is not None else ordered_before;
    } else {
        collection = ctx.receiver_node;
        if collection is None and ctx.arg_nodes {
            collection = ctx.arg_nodes[0];
        }
        elements = p._nogc_type_arg_mangles(collection);
        shape = p._scalar_shape_named(elements[0] if elements else ctx.type_key);
        unsigned = (elements and elements[0] == "bool")
            or (shape is not None and not shape.signed);
        before = b.icmp_unsigned("<", c, a) if unsigned else b.icmp_signed("<", c, a);
        after = b.icmp_unsigned("<", a, c) if unsigned else b.icmp_signed("<", a, c);
    }
    choose_right = before if reverse is None else b.select(reverse, after, before);
    b.cbranch(choose_right, take_right, take_left);
    b.position_at_start(take_left);
    b.store(b.load(b.gep(source, [left])), b.gep(destination, [output]));
    b.store(b.add(left, one), left_slot);
    b.branch(advance);
    b.position_at_start(take_right);
    b.store(b.load(b.gep(source, [right])), b.gep(destination, [output]));
    b.store(b.add(right, one), right_slot);
    b.branch(advance);
    b.position_at_start(advance);
    b.store(b.add(output, one), output_slot);
    b.branch(merge);
    b.position_at_start(pair_done);
    b.store(end, base_slot);
    b.branch(pair);
    b.position_at_start(pass_done);
    previous = b.load(source_slot);
    b.store(b.load(target_slot), source_slot);
    b.store(previous, target_slot);
    b.store(b.mul(width, ir.Constant(i64, 2)), width_slot);
    b.branch(outer);
    b.position_at_start(publish);
    b.call(memcpy, [b.bitcast(data, i8p), b.bitcast(b.load(source_slot), i8p), nbytes]);
    b.call(free, [raw]);
    b.branch(done);
    b.position_at_start(done);
    return ir.Constant(i64, 0);
}

impl NativeListEmitter.emit_reverse(
    self: NativeListEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    helpers = p.list_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    b = get_builder(p);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    len_ptr = b.gep(
        target, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="rev.len.ptr"
    );
    list_len = b.load(len_ptr, name="rev.len");
    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="rev.loop");
    body_bb = func.append_basic_block(name="rev.body");
    done_bb = func.append_basic_block(name="rev.done");
    j_init = b.sub(list_len, ir.Constant(i64, 1), name="rev.j.init");
    b.branch(loop_bb);
    b.position_at_start(loop_bb);
    i_phi = b.phi(i64, name="rev.i");
    j_phi = b.phi(i64, name="rev.j");
    i_phi.add_incoming(ir.Constant(i64, 0), entry_bb);
    j_phi.add_incoming(j_init, entry_bb);
    cond = b.icmp_signed("<", i_phi, j_phi, name="rev.cond");
    b.cbranch(cond, body_bb, done_bb);
    b.position_at_start(body_bb);
    val_i = b.call(helpers["get"], [target, i_phi], name="rev.val.i");
    val_j = b.call(helpers["get"], [target, j_phi], name="rev.val.j");

    _rev_dpp = b.gep(
        target, [ir.Constant(i32, 0), ir.Constant(i32, 2)], name="rev.dpp"
    );
    _rev_da = b.load(_rev_dpp, name="rev.da");
    b.store(val_j, b.gep(_rev_da, [i_phi], name="rev.slot.i"));
    b.store(val_i, b.gep(_rev_da, [j_phi], name="rev.slot.j"));
    next_i = b.add(i_phi, ir.Constant(i64, 1), name="rev.next.i");
    next_j = b.sub(j_phi, ir.Constant(i64, 1), name="rev.next.j");
    i_phi.add_incoming(next_i, body_bb);
    j_phi.add_incoming(next_j, body_bb);
    b.branch(loop_bb);
    b.position_at_start(done_bb);
    return ir.Constant(i64, 0);
}

impl NativeListEmitter.emit_copy(
    self: NativeListEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    helpers = p.list_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    b = get_builder(p);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    new_list = b.call(helpers["new"], [], name="copy.new");
    len_ptr = b.gep(
        target, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="copy.len.ptr"
    );
    src_len = b.load(len_ptr, name="copy.len");
    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="copy.loop");
    body_bb = func.append_basic_block(name="copy.body");
    done_bb = func.append_basic_block(name="copy.done");
    b.branch(loop_bb);
    b.position_at_start(loop_bb);
    idx = b.phi(i64, name="copy.idx");
    idx.add_incoming(ir.Constant(i64, 0), entry_bb);
    at_end = b.icmp_unsigned(">=", idx, src_len, name="copy.atend");
    b.cbranch(at_end, done_bb, body_bb);
    b.position_at_start(body_bb);
    elem = b.call(helpers["get"], [target, idx], name="copy.elem");
    b.call(helpers["append"], [new_list, elem]);
    next_idx = b.add(idx, ir.Constant(i64, 1), name="copy.next");
    idx.add_incoming(next_idx, body_bb);
    b.branch(loop_bb);
    b.position_at_start(done_bb);
    return new_list;
}

impl NativeDictEmitter.emit_get(
    self: NativeDictEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    helpers = p.dict_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    b = get_builder(p);
    i64 = ir.IntType(64);
    key = p._coerce_type(args[0], helpers["key_type"]);
    value_slot = b.call(helpers["lookup"], [target, key], name="dget.slot");
    found_i1 = b.icmp_unsigned(
        "!=", value_slot, ir.Constant(value_slot.type, None), name="dget.found"
    );
    func = b.basic_block.function;
    found_bb = func.append_basic_block(name="dget.yes");
    notfound_bb = func.append_basic_block(name="dget.no");
    done_bb = func.append_basic_block(name="dget.done");
    b.cbranch(found_i1, found_bb, notfound_bb);

    val_type = helpers["val_type"];

    wrap_optional = (len(args) < 2 or p._is_null_ptr_const(args[1]))
        and (not isinstance(val_type, ir.PointerType));
    result_type = p._jac_optional_type(val_type) if wrap_optional else val_type;

    b.position_at_start(found_bb);
    val: ir.Value = b.load(value_slot, name="dget.val");
    if wrap_optional {
        _tagged = b.insert_value(
            ir.Constant(result_type, None),
            ir.Constant(ir.IntType(8), 1),
            0,
            name="dget.some.tag"
        );
        val = b.insert_value(_tagged, val, 1, name="dget.some");
    }
    b.branch(done_bb);

    b.position_at_start(notfound_bb);
    if wrap_optional {
        default_val: ir.Value = ir.Constant(result_type, None);
    } elif len(args) >= 2 {
        default_val = p._coerce_type(args[1], val_type);
    } else {
        default_val = ir.Constant(val_type, None);
    }
    b.branch(done_bb);

    b.position_at_start(done_bb);
    result = b.phi(result_type, name="dget.result");
    result.add_incoming(val, found_bb);
    result.add_incoming(default_val, notfound_bb);
    retained = b.extract_value(result, 1, name="dget.payload")
        if wrap_optional
        else result;
    p._emit_elem_retain(b, val_type, retained);
    p._release_owned_args([key, *args[1:]], op="dict_get_arg");
    p._release_owned_args([target], op="dict_get_receiver");
    restored = p._restore_dict_read(result, ctx.receiver_node);
    if p._elem_kind(val_type) != "raw" {
        p._mark_owned(restored);
    }
    return restored;
}

impl NativeDictEmitter.emit_keys(
    self: NativeDictEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    helpers = p.dict_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    b = get_builder(p);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);

    key_type = helpers["key_type"];
    if isinstance(key_type, ir.PointerType) {
        kt_name = "ptr";
        key_type = ir.IntType(8).as_pointer();
    } elif isinstance(key_type, ir.DoubleType) {
        kt_name = "f64";
    } else {
        kt_name = "i64";
    }
    p._emit_list_helpers(kt_name, key_type);
    lhelpers = p.list_helpers.get(kt_name);
    if lhelpers is None {
        return None;
    }
    new_list = b.call(lhelpers["new"], [], name="dkeys.list");
    len_ptr = b.gep(
        target, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="dkeys.len.ptr"
    );
    dict_len = b.load(len_ptr, name="dkeys.len");
    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="dkeys.loop");
    body_bb = func.append_basic_block(name="dkeys.body");
    done_bb = func.append_basic_block(name="dkeys.done");
    b.branch(loop_bb);
    b.position_at_start(loop_bb);
    idx = b.phi(i64, name="dkeys.idx");
    idx.add_incoming(ir.Constant(i64, 0), entry_bb);
    at_end = b.icmp_unsigned(">=", idx, dict_len, name="dkeys.atend");
    b.cbranch(at_end, done_bb, body_bb);
    b.position_at_start(body_bb);
    key: ir.Value = b.call(helpers["get_key"], [target, idx], name="dkeys.key");
    key = p._cast_to_list_elem(b, key, lhelpers["elem_type"], "dkeys.key");
    b.call(lhelpers["append"], [new_list, key]);
    next_idx = b.add(idx, ir.Constant(i64, 1), name="dkeys.next");
    idx.add_incoming(next_idx, body_bb);
    b.branch(loop_bb);
    b.position_at_start(done_bb);
    return new_list;
}

impl NativeDictEmitter.emit_values(
    self: NativeDictEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    helpers = p.dict_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    b = get_builder(p);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);

    val_type = helpers["val_type"];
    if isinstance(val_type, ir.PointerType) {
        vt_name = "ptr";
        val_type = ir.IntType(8).as_pointer();
    } elif isinstance(val_type, ir.DoubleType) {
        vt_name = "f64";
    } else {
        vt_name = "i64";
    }
    p._emit_list_helpers(vt_name, val_type);
    lhelpers = p.list_helpers.get(vt_name);
    if lhelpers is None {
        return None;
    }
    new_list = b.call(lhelpers["new"], [], name="dvals.list");
    len_ptr = b.gep(
        target, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="dvals.len.ptr"
    );
    dict_len = b.load(len_ptr, name="dvals.len");
    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="dvals.loop");
    body_bb = func.append_basic_block(name="dvals.body");
    done_bb = func.append_basic_block(name="dvals.done");
    b.branch(loop_bb);
    b.position_at_start(loop_bb);
    idx = b.phi(i64, name="dvals.idx");
    idx.add_incoming(ir.Constant(i64, 0), entry_bb);
    at_end = b.icmp_unsigned(">=", idx, dict_len, name="dvals.atend");
    b.cbranch(at_end, done_bb, body_bb);
    b.position_at_start(body_bb);
    key = b.call(helpers["get_key"], [target, idx], name="dvals.key");
    val: ir.Value = b.call(helpers["get"], [target, key], name="dvals.val");
    val = p._cast_to_list_elem(b, val, lhelpers["elem_type"], "dvals.val");
    b.call(lhelpers["append"], [new_list, val]);
    next_idx = b.add(idx, ir.Constant(i64, 1), name="dvals.next");
    idx.add_incoming(next_idx, body_bb);
    b.branch(loop_bb);
    b.position_at_start(done_bb);
    return new_list;
}

impl NativeDictEmitter.emit_items(
    self: NativeDictEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    helpers = p.dict_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    b = get_builder(p);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    i8p = ir.IntType(8).as_pointer();
    key_type = helpers["key_type"];
    val_type = helpers["val_type"];

    tuple_type = ir.LiteralStructType([key_type, val_type]);

    p._emit_list_helpers("ptr", i8p);
    lhelpers = p.list_helpers.get("ptr");
    if lhelpers is None {
        return None;
    }
    new_list = b.call(lhelpers["new"], [], name="ditems.list");

    len_ptr = b.gep(
        target, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="ditems.len.ptr"
    );
    dict_len = b.load(len_ptr, name="ditems.len");

    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="ditems.loop");
    body_bb = func.append_basic_block(name="ditems.body");
    done_bb = func.append_basic_block(name="ditems.done");
    b.branch(loop_bb);
    b.position_at_start(loop_bb);
    idx = b.phi(i64, name="ditems.idx");
    idx.add_incoming(ir.Constant(i64, 0), entry_bb);
    at_end = b.icmp_unsigned(">=", idx, dict_len, name="ditems.atend");
    b.cbranch(at_end, done_bb, body_bb);
    b.position_at_start(body_bb);

    key = b.call(helpers["get_key"], [target, idx], name="ditems.key");
    val = b.call(helpers["get"], [target, key], name="ditems.val");

    pair: ir.Value = ir.Constant(tuple_type, ir.Undefined);
    pair = b.insert_value(pair, key, 0, name="ditems.key.field");
    pair = b.insert_value(pair, val, 1, name="ditems.val.field");
    boxed = p._box_value_tuple(pair);
    tup_i8p = b.bitcast(boxed, i8p, name="ditems.i8p");
    b.call(lhelpers["append"], [new_list, tup_i8p]);
    p._emit_rc_release_simple(boxed, op="dict_items", loc="");
    next_idx = b.add(idx, ir.Constant(i64, 1), name="ditems.next");
    idx.add_incoming(next_idx, b.basic_block);
    b.branch(loop_bb);
    b.position_at_start(done_bb);
    return new_list;
}

impl NativeDictEmitter.emit_pop(
    self: NativeDictEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    helpers = p.dict_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    b = get_builder(p);
    key = p._coerce_type(args[0], helpers["key_type"]);
    val_type = helpers["val_type"];
    has_default = len(args) >= 2;
    none_default = has_default
        and p._is_null_ptr_const(args[1])
        and not isinstance(val_type, ir.PointerType);
    result_type = p._jac_optional_type(val_type) if none_default else val_type;

    func = b.basic_block.function;
    found_bb = func.append_basic_block(name="dpop.yes");
    notfound_bb = func.append_basic_block(name="dpop.no");
    done_bb = func.append_basic_block(name="dpop.done");

    found_i1 = b.call(helpers["contains"], [target, key], name="dpop.found");
    b.cbranch(found_i1, found_bb, notfound_bb);

    b.position_at_start(found_bb);
    popped_val: ir.Value = b.call(helpers["pop"], [target, key], name="dpop.val");
    if none_default {
        _tagged = b.insert_value(
            ir.Constant(result_type, None),
            ir.Constant(ir.IntType(8), 1),
            0,
            name="dpop.some.tag"
        );
        popped_val = b.insert_value(_tagged, popped_val, 1, name="dpop.some");
    }
    _found_pred = b.basic_block;
    b.branch(done_bb);

    b.position_at_start(notfound_bb);
    if none_default {
        default_val: ir.Value = ir.Constant(result_type, None);
    } elif has_default {
        default_val = p._coerce_type(args[1], val_type);
    } else {
        p._emit_runtime_raise(
            ir.Constant(ir.IntType(1), 1), "KeyError", "key not found"
        );
        if p._elem_kind(val_type) != "raw" {
            default_val = ir.Constant(val_type, None);
        } else {
            default_val = ir.Constant(val_type, 0);
        }
    }
    _notfound_pred = b.basic_block;
    b.branch(done_bb);

    b.position_at_start(done_bb);
    result = b.phi(result_type, name="dpop.result");
    result.add_incoming(popped_val, _found_pred);
    result.add_incoming(default_val, _notfound_pred);
    p._release_owned_args([key], op="dict_method_key");
    return p._restore_dict_read(result, ctx.receiver_node);
}

impl NativeDictEmitter.emit_remove(
    self: NativeDictEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    helpers = p.dict_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    b = get_builder(p);
    key = p._coerce_type(args[0], helpers["key_type"]);
    found_i1 = b.call(helpers["contains"], [target, key], name="drem.has");
    _not_found = b.not_(found_i1, name="drem.miss");
    p._emit_runtime_raise(_not_found, "KeyError", "key not found");
    b.call(helpers["remove"], [target, key]);
    p._release_owned_args([key], op="dict_method_key");
    return None;
}

impl NativeDictEmitter.emit_popitem(
    self: NativeDictEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    helpers = p.dict_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    b = get_builder(p);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    key_type = helpers["key_type"];
    val_type = helpers["val_type"];

    len_ptr = b.gep(
        target, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="dpi.len.ptr"
    );
    dict_len = b.load(len_ptr, name="dpi.len");

    is_empty = b.icmp_signed("==", dict_len, ir.Constant(i64, 0), name="dpi.empty");
    p._emit_runtime_raise(is_empty, "KeyError", "popitem(): dictionary is empty");

    last_idx = b.sub(dict_len, ir.Constant(i64, 1), name="dpi.last");
    last_key = b.call(helpers["get_key"], [target, last_idx], name="dpi.key");

    last_key_out: ir.Value = last_key;
    if isinstance(key_type, ir.PointerType) {
        _i8p_pi = ir.IntType(8).as_pointer();
        if p._nogc_headerless() {
            if (
                isinstance(key_type.pointee, ir.IntType) and key_type.pointee.width == 8
            ) {
                _key_copy = p._call_str_dup(
                    b, b.bitcast(last_key, _i8p_pi, name="dpi.k.src"), name="dpi.k.copy"
                );
                last_key_out = b.bitcast(_key_copy, key_type, name="dpi.k.out");
            }
        } else {
            if p.rc_retain_fn is None {
                p._emit_rc_helpers();
            }
            b.call(p.rc_retain_fn, [b.bitcast(last_key, _i8p_pi, name="dpi.k.ret")]);
        }
    }

    last_val = b.call(helpers["pop"], [target, last_key], name="dpi.val");

    tuple_type = ir.LiteralStructType([key_type, val_type]);
    null_ptr = ir.Constant(tuple_type.as_pointer(), None);
    size_gep = b.gep(null_ptr, [ir.Constant(i32, 1)], name="dpi.sizeof.gep");
    size = b.ptrtoint(size_gep, i64, name="dpi.sizeof");
    raw_ptr = b.call(p.rc_alloc_fn, [size], name="dpi.alloc");
    tuple_ptr = b.bitcast(raw_ptr, tuple_type.as_pointer(), name="dpi.ptr");
    k_ptr = b.gep(
        tuple_ptr, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="dpi.k.ptr"
    );
    v_ptr = b.gep(
        tuple_ptr, [ir.Constant(i32, 0), ir.Constant(i32, 1)], name="dpi.v.ptr"
    );
    b.store(last_key_out, k_ptr);
    b.store(last_val, v_ptr);

    kt_str = "i8p"
        if isinstance(key_type, ir.PointerType)
        else ("f64" if isinstance(key_type, ir.DoubleType) else "i64");
    vt_str = "i8p"
        if isinstance(val_type, ir.PointerType)
        else ("f64" if isinstance(val_type, ir.DoubleType) else "i64");
    tkey = f"{kt_str}.{vt_str}";
    if tkey not in p.tuple_types {
        p.tuple_types[tkey] = tuple_type;
    }
    return tuple_ptr;
}

impl NativeDictEmitter.emit_setdefault(
    self: NativeDictEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    helpers = p.dict_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    b = get_builder(p);
    i64 = ir.IntType(64);
    key = p._coerce_type(args[0], helpers["key_type"]);
    val_type = helpers["val_type"];
    if len(args) >= 2 {
        default_val = p._coerce_type(args[1], val_type);
    } elif p._elem_kind(val_type) != "raw" {
        default_val = ir.Constant(val_type, None);
    } else {
        return None;
    }

    found = b.call(helpers["contains"], [target, key], name="sdef.found");
    func = b.basic_block.function;
    found_bb = func.append_basic_block(name="sdef.yes");
    notfound_bb = func.append_basic_block(name="sdef.no");
    done_bb = func.append_basic_block(name="sdef.done");
    b.cbranch(found, found_bb, notfound_bb);

    b.position_at_start(found_bb);
    existing = b.call(helpers["get"], [target, key], name="sdef.existing");
    b.branch(done_bb);

    b.position_at_start(notfound_bb);
    b.call(helpers["set"], [target, key, default_val]);
    b.branch(done_bb);

    b.position_at_start(done_bb);
    result = b.phi(val_type, name="sdef.result");
    result.add_incoming(existing, found_bb);
    result.add_incoming(default_val, notfound_bb);
    p._emit_take_ref(result, op="dict_setdefault_result");
    p._release_owned_args(
        [key, default_val] if len(args) >= 2 else [key], op="dict_setdefault_arg"
    );
    return p._restore_dict_read(result, ctx.receiver_node);
}

impl NativeDictEmitter.emit_update(
    self: NativeDictEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    helpers = p.dict_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    b = get_builder(p);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    other = args[0];
    len_ptr = b.gep(
        other, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="dupd.len.ptr"
    );
    other_len = b.load(len_ptr, name="dupd.len");
    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="dupd.loop");
    body_bb = func.append_basic_block(name="dupd.body");
    done_bb = func.append_basic_block(name="dupd.done");
    b.branch(loop_bb);
    b.position_at_start(loop_bb);
    idx = b.phi(i64, name="dupd.idx");
    idx.add_incoming(ir.Constant(i64, 0), entry_bb);
    at_end = b.icmp_unsigned(">=", idx, other_len, name="dupd.atend");
    b.cbranch(at_end, done_bb, body_bb);
    b.position_at_start(body_bb);
    key = b.call(helpers["get_key"], [other, idx], name="dupd.key");
    val = b.call(helpers["get"], [other, key], name="dupd.val");
    b.call(helpers["set"], [target, key, val]);
    next_idx = b.add(idx, ir.Constant(i64, 1), name="dupd.next");
    idx.add_incoming(next_idx, body_bb);
    b.branch(loop_bb);
    b.position_at_start(done_bb);
    return ir.Constant(i64, 0);
}

impl NativeDictEmitter.emit_clear(
    self: NativeDictEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    helpers = p.dict_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    b = get_builder(p);

    b.call(helpers["clear"], [target]);
    return ir.Constant(ir.IntType(64), 0);
}

impl NativeDictEmitter.emit_copy(
    self: NativeDictEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    helpers = p.dict_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    b = get_builder(p);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    new_dict = b.call(helpers["new"], [], name="dcopy.new");
    len_ptr = b.gep(
        target, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="dcopy.len.ptr"
    );
    dict_len = b.load(len_ptr, name="dcopy.len");
    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="dcopy.loop");
    body_bb = func.append_basic_block(name="dcopy.body");
    done_bb = func.append_basic_block(name="dcopy.done");
    b.branch(loop_bb);
    b.position_at_start(loop_bb);
    idx = b.phi(i64, name="dcopy.idx");
    idx.add_incoming(ir.Constant(i64, 0), entry_bb);
    at_end = b.icmp_unsigned(">=", idx, dict_len, name="dcopy.atend");
    b.cbranch(at_end, done_bb, body_bb);
    b.position_at_start(body_bb);
    key = b.call(helpers["get_key"], [target, idx], name="dcopy.key");
    val = b.call(helpers["get"], [target, key], name="dcopy.val");
    b.call(helpers["set"], [new_dict, key, val]);
    next_idx = b.add(idx, ir.Constant(i64, 1), name="dcopy.next");
    idx.add_incoming(next_idx, body_bb);
    b.branch(loop_bb);
    b.position_at_start(done_bb);
    return new_dict;
}

impl NativeDictEmitter.emit_fromkeys(
    self: NativeDictEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeSetEmitter.emit_add(
    self: NativeSetEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    helpers = p.set_helpers.get(ctx.type_key);
    if helpers is None or not args {
        return None;
    }
    if p._reject_ptr_into_raw_slot(None, args[0], helpers["elem_type"], "set add") {
        return ir.Constant(ir.IntType(64), 0);
    }
    val = p._coerce_type(args[0], helpers["elem_type"]);
    get_builder(p).call(helpers["add"], [target, val]);

    if isinstance(val.type, ir.PointerType)
        and p._is_owned(val)
        and not p._nogc_headerless() {
        _b_sa = get_builder(p);
        _i8p_sa = ir.IntType(8).as_pointer();
        _rc_sa = _b_sa.bitcast(val, _i8p_sa, name="sadd_own_rel_cast");
        if p.rc_release_simple_fn is None {
            p._emit_rc_helpers();
        }
        _b_sa.call(p.rc_release_simple_fn, [_rc_sa]);
    }
    return ir.Constant(ir.IntType(64), 0);
}

impl NativeSetEmitter._emit_set_elem_loop(
    self: NativeSetEmitter,
    ctx: NativeEmitCtx,
    src_set: ir.Value,
    prefix: str,
    body_cb: Callable[[ir.IRBuilder, ir.Value], None]
) -> None {
    p = ctx.pass_ref;
    helpers = p.set_helpers.get(ctx.type_key);
    if helpers is None {
        return;
    }
    b = get_builder(p);
    i64 = ir.IntType(64);
    src_helpers = helpers;
    elem_cast: (ir.Type | None) = None;
    set_type = p.set_types.get(ctx.type_key);
    if set_type is not None and src_set.type != set_type.as_pointer() {
        for (list_key, list_helpers) in p.list_helpers.items() {
            list_type = p.list_types.get(list_key);
            if list_type is not None and src_set.type == list_type.as_pointer() {
                src_helpers = list_helpers;
                elem_cast = helpers["elem_type"];
                break;
            }
        }
    }
    n = b.call(src_helpers["len"], [src_set], name=f"{prefix}.len");
    iv = p._stack_entry_alloca(i64, f"{prefix}.i");
    b.store(ir.Constant(i64, 0), iv);
    func = b.basic_block.function;
    loop_bb = func.append_basic_block(name=f"{prefix}.loop");
    body_bb = func.append_basic_block(name=f"{prefix}.body");
    done_bb = func.append_basic_block(name=f"{prefix}.done");
    b.branch(loop_bb);
    b.position_at_start(loop_bb);
    idx = b.load(iv, name=f"{prefix}.idx");
    at_end = b.icmp_unsigned(">=", idx, n, name=f"{prefix}.atend");
    b.cbranch(at_end, done_bb, body_bb);
    b.position_at_start(body_bb);
    idx_b = b.load(iv, name=f"{prefix}.idx.b");
    ev: ir.Value = b.call(src_helpers["get"], [src_set, idx_b], name=f"{prefix}.ev");
    if elem_cast is not None {
        ev = p._cast_to_list_elem(b, ev, elem_cast, f"{prefix}.key");
    }
    body_cb(b, ev);
    b.store(b.add(idx_b, ir.Constant(i64, 1), name=f"{prefix}.next"), iv);
    b.branch(loop_bb);
    b.position_at_start(done_bb);
}

impl NativeSetEmitter.emit_remove(
    self: NativeSetEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    helpers = p.set_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    b = get_builder(p);
    search_val = p._coerce_type(args[0], helpers["elem_type"]);
    _has_e = b.call(helpers["contains"], [target, search_val], name="srem.has");
    miss = b.not_(_has_e, name="srem.miss");
    p._emit_runtime_raise(miss, "KeyError", "element not in set");
    b = get_builder(p);
    b.call(helpers["remove"], [target, search_val]);
    return ir.Constant(ir.IntType(64), 0);
}

impl NativeSetEmitter.emit_discard(
    self: NativeSetEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    helpers = p.set_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    b = get_builder(p);
    search_val = p._coerce_type(args[0], helpers["elem_type"]);
    b.call(helpers["remove"], [target, search_val]);
    return ir.Constant(ir.IntType(64), 0);
}

impl NativeSetEmitter.emit_pop(
    self: NativeSetEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    helpers = p.set_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    b = get_builder(p);
    i64 = ir.IntType(64);
    i8p = ir.IntType(8).as_pointer();
    elem_type = helpers["elem_type"];
    set_len = b.call(helpers["len"], [target], name="spop.len");
    is_empty = b.icmp_unsigned("==", set_len, ir.Constant(i64, 0), name="spop.empty");
    p._emit_runtime_raise(is_empty, "KeyError", "pop from an empty set");
    b = get_builder(p);
    last_idx = b.sub(set_len, ir.Constant(i64, 1), name="spop.last");
    last_val = b.call(helpers["get"], [target, last_idx], name="spop.val");
    out_val: ir.Value = last_val;
    if isinstance(elem_type, ir.PointerType) {
        if p._nogc_headerless() {
            if isinstance(elem_type.pointee, ir.IntType)
                and elem_type.pointee.width == 8 {
                _sdup = p._get_or_declare_extern("strdup", i8p, [i8p]);
                out_val = b.call(
                    _sdup, [b.bitcast(last_val, i8p, name="spop.src")], name="spop.dup"
                );
                out_val = b.bitcast(out_val, elem_type, name="spop.copy");
            }
        } else {
            if p.rc_retain_fn is None {
                p._emit_rc_helpers();
            }
            b.call(p.rc_retain_fn, [b.bitcast(last_val, i8p, name="spop.keep")]);
        }
    }
    b.call(helpers["remove"], [target, last_val]);
    return out_val;
}

impl NativeSetEmitter.emit_clear(
    self: NativeSetEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    helpers = p.set_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    b = get_builder(p);
    b.call(helpers["clear"], [target]);
    return ir.Constant(ir.IntType(64), 0);
}

impl NativeSetEmitter.emit_union(
    self: NativeSetEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    helpers = p.set_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    b = get_builder(p);
    new_set = b.call(helpers["new"], [], name="sunion.new");

    def _add_elem(b2: ir.IRBuilder, ev: ir.Value) {
        b2.call(helpers["add"], [new_set, ev]);
    }
    self._emit_set_elem_loop(ctx, target, "su.a", _add_elem);
    self._emit_set_elem_loop(ctx, args[0], "su.b", _add_elem);
    return new_set;
}

impl NativeSetEmitter.emit_intersection(
    self: NativeSetEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    helpers = p.set_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    b = get_builder(p);
    new_set = b.call(helpers["new"], [], name="sinter.new");
    other = args[0];

    def _keep_common(b2: ir.IRBuilder, ev: ir.Value) {
        func = b2.basic_block.function;
        hit = b2.call(helpers["contains"], [other, ev], name="si.inother");
        add_bb = func.append_basic_block(name="si.add");
        skip_bb = func.append_basic_block(name="si.skip");
        b2.cbranch(hit, add_bb, skip_bb);
        b2.position_at_start(add_bb);
        b2.call(helpers["add"], [new_set, ev]);
        b2.branch(skip_bb);
        b2.position_at_start(skip_bb);
    }
    self._emit_set_elem_loop(ctx, target, "si", _keep_common);
    return new_set;
}

impl NativeSetEmitter.emit_difference(
    self: NativeSetEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    helpers = p.set_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    b = get_builder(p);
    new_set = b.call(helpers["new"], [], name="sdiff.new");
    other = args[0];

    def _keep_missing(b2: ir.IRBuilder, ev: ir.Value) {
        func = b2.basic_block.function;
        hit = b2.call(helpers["contains"], [other, ev], name="sd.inother");
        add_bb = func.append_basic_block(name="sd.add");
        skip_bb = func.append_basic_block(name="sd.skip");
        b2.cbranch(hit, skip_bb, add_bb);
        b2.position_at_start(add_bb);
        b2.call(helpers["add"], [new_set, ev]);
        b2.branch(skip_bb);
        b2.position_at_start(skip_bb);
    }
    self._emit_set_elem_loop(ctx, target, "sd", _keep_missing);
    return new_set;
}

impl NativeSetEmitter.emit_symmetric_difference(
    self: NativeSetEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    helpers = p.set_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    b = get_builder(p);
    new_set = b.call(helpers["new"], [], name="ssymd.new");
    other = args[0];

    def _only_in_target(b2: ir.IRBuilder, ev: ir.Value) {
        _emit_set_add_missing(b2, ev, helpers, other, new_set, "ssymd.a");
    }

    def _only_in_other(b2: ir.IRBuilder, ev: ir.Value) {
        _emit_set_add_missing(b2, ev, helpers, target, new_set, "ssymd.b");
    }
    self._emit_set_elem_loop(ctx, target, "ssymd.a", _only_in_target);
    self._emit_set_elem_loop(ctx, other, "ssymd.b", _only_in_other);
    return new_set;
}

def _emit_set_add_missing(
    b2: ir.IRBuilder,
    ev: ir.Value,
    helpers: dict[str, any],
    probe: ir.Value,
    new_set: ir.Value,
    prefix: str
);

impl NativeSetEmitter.emit_update(
    self: NativeSetEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    helpers = p.set_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }

    def _add_elem(b2: ir.IRBuilder, ev: ir.Value) {
        b2.call(helpers["add"], [target, ev]);
    }
    self._emit_set_elem_loop(ctx, args[0], "supd", _add_elem);
    return ir.Constant(ir.IntType(64), 0);
}

impl NativeSetEmitter.emit_intersection_update(
    self: NativeSetEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    helpers = p.set_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    kept = self.emit_intersection(ctx, target, [args[0]]);
    if kept is None {
        return None;
    }
    b = get_builder(p);
    b.call(helpers["clear"], [target]);

    def _re_add(b2: ir.IRBuilder, ev: ir.Value) {
        b2.call(helpers["add"], [target, ev]);
    }
    self._emit_set_elem_loop(ctx, kept, "siupd", _re_add);
    return ir.Constant(ir.IntType(64), 0);
}

impl NativeSetEmitter.emit_difference_update(
    self: NativeSetEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    helpers = p.set_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    kept = self.emit_difference(ctx, target, [args[0]]);
    if kept is None {
        return None;
    }
    b = get_builder(p);
    b.call(helpers["clear"], [target]);

    def _re_add(b2: ir.IRBuilder, ev: ir.Value) {
        b2.call(helpers["add"], [target, ev]);
    }
    self._emit_set_elem_loop(ctx, kept, "sdupd", _re_add);
    return ir.Constant(ir.IntType(64), 0);
}

impl NativeSetEmitter.emit_symmetric_difference_update(
    self: NativeSetEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    helpers = p.set_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    result = self.emit_symmetric_difference(ctx, target, [args[0]]);
    if result is None {
        return None;
    }
    b = get_builder(p);
    b.call(helpers["clear"], [target]);

    def _re_add(b2: ir.IRBuilder, ev: ir.Value) {
        b2.call(helpers["add"], [target, ev]);
    }
    self._emit_set_elem_loop(ctx, result, "ssdupd", _re_add);
    return ir.Constant(ir.IntType(64), 0);
}

impl NativeSetEmitter._emit_set_relation(
    self: NativeSetEmitter,
    ctx: NativeEmitCtx,
    iter_set: ir.Value,
    probe_set: ir.Value,
    prefix: str,
    chk: str,
    exit_on_hit: bool
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    helpers = p.set_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    b = get_builder(p);
    i64 = ir.IntType(64);
    res_a = p._stack_entry_alloca(i64, f"{prefix}.res");
    b.store(ir.Constant(i64, 1), res_a);

    def _probe(b2: ir.IRBuilder, ev: ir.Value) {
        func = b2.basic_block.function;
        hit = b2.call(helpers["contains"], [probe_set, ev], name=f"{prefix}.{chk}");
        fail_bb = func.append_basic_block(name=f"{prefix}.fail");
        keep_bb = func.append_basic_block(name=f"{prefix}.keep");
        if exit_on_hit {
            b2.cbranch(hit, fail_bb, keep_bb);
        } else {
            b2.cbranch(hit, keep_bb, fail_bb);
        }
        b2.position_at_start(fail_bb);
        b2.store(ir.Constant(i64, 0), res_a);
        b2.branch(keep_bb);
        b2.position_at_start(keep_bb);
    }
    self._emit_set_elem_loop(ctx, iter_set, prefix, _probe);
    b = get_builder(p);
    return b.load(res_a, name=f"{prefix}.result");
}

impl NativeSetEmitter.emit_issubset(
    self: NativeSetEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    return self._emit_set_relation(ctx, target, args[0], "ssub", "inother", False);
}

impl NativeSetEmitter.emit_issuperset(
    self: NativeSetEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    return self._emit_set_relation(ctx, args[0], target, "ssup", "inself", False);
}

impl NativeSetEmitter.emit_isdisjoint(
    self: NativeSetEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    return self._emit_set_relation(ctx, target, args[0], "sdisj", "inother", True);
}

impl NativeSetEmitter.emit_copy(
    self: NativeSetEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    helpers = p.set_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    b = get_builder(p);
    new_set = b.call(helpers["new"], [], name="scopy.new");

    def _add_elem(b2: ir.IRBuilder, ev: ir.Value) {
        b2.call(helpers["add"], [new_set, ev]);
    }
    self._emit_set_elem_loop(ctx, target, "scopy", _add_elem);
    return new_set;
}

impl NativeFrozensetEmitter._get_set_emitter(
    self: NativeFrozensetEmitter, ctx: NativeEmitCtx
) -> (NativeSetEmitter | None) {
    regs = ctx.pass_ref._native_emitters;
    se = regs.get("set") if regs is not None else None;
    return se if isinstance(se, NativeSetEmitter) else None;
}

impl NativeFrozensetEmitter.emit_union(
    self: NativeFrozensetEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    args: list[ir.Value]
) -> (ir.Value | None) {
    se = self._get_set_emitter(ctx);
    return se.emit_union(ctx, target, args) if se is not None else None;
}

impl NativeFrozensetEmitter.emit_intersection(
    self: NativeFrozensetEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    args: list[ir.Value]
) -> (ir.Value | None) {
    se = self._get_set_emitter(ctx);
    return se.emit_intersection(ctx, target, args) if se is not None else None;
}

impl NativeFrozensetEmitter.emit_difference(
    self: NativeFrozensetEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    args: list[ir.Value]
) -> (ir.Value | None) {
    se = self._get_set_emitter(ctx);
    return se.emit_difference(ctx, target, args) if se is not None else None;
}

impl NativeFrozensetEmitter.emit_symmetric_difference(
    self: NativeFrozensetEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    args: list[ir.Value]
) -> (ir.Value | None) {
    se = self._get_set_emitter(ctx);
    return se.emit_symmetric_difference(ctx, target, args) if se is not None else None;
}

impl NativeFrozensetEmitter.emit_issubset(
    self: NativeFrozensetEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    args: list[ir.Value]
) -> (ir.Value | None) {
    se = self._get_set_emitter(ctx);
    return se.emit_issubset(ctx, target, args) if se is not None else None;
}

impl NativeFrozensetEmitter.emit_issuperset(
    self: NativeFrozensetEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    args: list[ir.Value]
) -> (ir.Value | None) {
    se = self._get_set_emitter(ctx);
    return se.emit_issuperset(ctx, target, args) if se is not None else None;
}

impl NativeFrozensetEmitter.emit_isdisjoint(
    self: NativeFrozensetEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    args: list[ir.Value]
) -> (ir.Value | None) {
    se = self._get_set_emitter(ctx);
    return se.emit_isdisjoint(ctx, target, args) if se is not None else None;
}

impl NativeFrozensetEmitter.emit_copy(
    self: NativeFrozensetEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    args: list[ir.Value]
) -> (ir.Value | None) {
    se = self._get_set_emitter(ctx);
    return se.emit_copy(ctx, target, args) if se is not None else None;
}

impl NativeTupleEmitter._get_struct_info(
    self: NativeTupleEmitter, ctx: NativeEmitCtx, target: ir.Value
) -> (ir.LiteralStructType | None) {
    if isinstance(target.type, ir.PointerType)
        and isinstance(target.type.pointee, ir.LiteralStructType) {
        return target.type.pointee;
    }

    p = ctx.pass_ref;
    st = p.tuple_types.get(ctx.type_key);
    return st;
}

impl NativeTupleEmitter.emit_count(
    self: NativeTupleEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    st = self._get_struct_info(ctx, target);
    if st is None or not args {
        return None;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    i64 = ir.IntType(64);
    n = len(st.members());
    count: ir.Value = ir.Constant(i64, 0);
    val = args[0];
    for i in range(n) {
        ep = b.gep(
            target,
            [ir.Constant(ir.IntType(32), 0), ir.Constant(ir.IntType(32), i)],
            name=f"tc.{i}.ptr"
        );
        elem = b.load(ep, name=f"tc.{i}");
        val_c = p._coerce_type(val, elem.type);
        if isinstance(elem.type, ir.IntType) {
            eq = b.icmp_signed("==", val_c, elem, name=f"tc.{i}.eq");
        } elif isinstance(elem.type, ir.DoubleType) {
            eq = b.fcmp_ordered("==", val_c, elem, name=f"tc.{i}.eq");
        } else {
            return None;
        }
        inc = b.zext(eq, i64, name=f"tc.{i}.inc");
        count = b.add(count, inc, name=f"tc.{i}.cnt");
    }
    return count;
}

impl NativeTupleEmitter.emit_index(
    self: NativeTupleEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    st = self._get_struct_info(ctx, target);
    if st is None or not args {
        return None;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    i64 = ir.IntType(64);
    n = len(st.members());
    val = args[0];

    result: ir.Value = ir.Constant(i64, -1);
    for i in range(n - 1, -1, -1) {
        ep = b.gep(
            target,
            [ir.Constant(ir.IntType(32), 0), ir.Constant(ir.IntType(32), i)],
            name=f"ti.{i}.ptr"
        );
        elem = b.load(ep, name=f"ti.{i}");
        val_c = p._coerce_type(val, elem.type);
        if isinstance(elem.type, ir.IntType) {
            eq = b.icmp_signed("==", val_c, elem, name=f"ti.{i}.eq");
        } elif isinstance(elem.type, ir.DoubleType) {
            eq = b.fcmp_ordered("==", val_c, elem, name=f"ti.{i}.eq");
        } else {
            return None;
        }
        result = b.select(eq, ir.Constant(i64, i), result, name=f"ti.{i}.sel");
    }
    return result;
}

impl NativeTupleEmitter.emit_op_add(
    self: NativeTupleEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeTupleEmitter.emit_op_mul(
    self: NativeTupleEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeTupleEmitter.emit_op_eq(
    self: NativeTupleEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeTupleEmitter.emit_op_ne(
    self: NativeTupleEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeTupleEmitter.emit_op_lt(
    self: NativeTupleEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeTupleEmitter.emit_op_gt(
    self: NativeTupleEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeTupleEmitter.emit_op_le(
    self: NativeTupleEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeTupleEmitter.emit_op_ge(
    self: NativeTupleEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeTupleEmitter.emit_op_contains(
    self: NativeTupleEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeRangeEmitter._load_range(
    self: NativeRangeEmitter, ctx: NativeEmitCtx, target: ir.Value
) -> (tuple[ir.Value, ir.Value, ir.Value] | None) {
    p = ctx.pass_ref;
    b = get_builder(p);
    i32 = ir.IntType(32);
    z0 = ir.Constant(i32, 0);
    start = b.load(
        b.gep(target, [z0, ir.Constant(i32, 0)], name="rng.sp"), name="rng.start"
    );
    stop = b.load(
        b.gep(target, [z0, ir.Constant(i32, 1)], name="rng.ep"), name="rng.stop"
    );
    step = b.load(
        b.gep(target, [z0, ir.Constant(i32, 2)], name="rng.tp"), name="rng.step"
    );
    return (start, stop, step);
}

impl NativeRangeEmitter._in_range(
    self: NativeRangeEmitter,
    ctx: NativeEmitCtx,
    val: ir.Value,
    start: ir.Value,
    stop: ir.Value,
    step: ir.Value
) -> ir.Value {
    b = ctx.pass_ref.builder;
    i64 = ir.IntType(64);
    i1 = ir.IntType(1);
    diff = b.sub(val, start, name="rin.diff");
    rem = b.srem(diff, step, name="rin.rem");
    rem_zero = b.icmp_signed("==", rem, ir.Constant(i64, 0), name="rin.remz");
    step_pos = b.icmp_signed(">", step, ir.Constant(i64, 0), name="rin.spos");
    ge_start = b.icmp_signed(">=", val, start, name="rin.ges");
    lt_stop = b.icmp_signed("<", val, stop, name="rin.lts");
    pos_ok = b.and_(ge_start, lt_stop, name="rin.pok");
    le_start = b.icmp_signed("<=", val, start, name="rin.les");
    gt_stop = b.icmp_signed(">", val, stop, name="rin.gts");
    neg_ok = b.and_(le_start, gt_stop, name="rin.nok");
    bounds = b.select(step_pos, pos_ok, neg_ok, name="rin.bounds");
    return b.and_(rem_zero, bounds, name="rin.found");
}

impl NativeRangeEmitter.emit_count(
    self: NativeRangeEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    parts = self._load_range(ctx, target);
    if parts is None or not args {
        return None;
    }
    (start, stop, step) = parts;
    p = ctx.pass_ref;
    b = get_builder(p);
    i64 = ir.IntType(64);
    val = p._coerce_type(args[0], i64);
    found = self._in_range(ctx, val, start, stop, step);
    return b.zext(found, i64, name="rng.count");
}

impl NativeRangeEmitter.emit_index(
    self: NativeRangeEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    parts = self._load_range(ctx, target);
    if parts is None or not args {
        return None;
    }
    (start, stop, step) = parts;
    p = ctx.pass_ref;
    b = get_builder(p);
    i64 = ir.IntType(64);
    val = p._coerce_type(args[0], i64);
    diff = b.sub(val, start, name="ri.diff");
    idx = b.sdiv(diff, step, name="ri.idx");
    return idx;
}

impl NativeRangeEmitter.emit_op_eq(
    self: NativeRangeEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeRangeEmitter.emit_op_ne(
    self: NativeRangeEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeRangeEmitter.emit_op_contains(
    self: NativeRangeEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeBuiltinEmitter.emit_print(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeBuiltinEmitter.emit_input(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeBuiltinEmitter.emit_len(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeBuiltinEmitter.emit_abs(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    arg_val = args[0];
    b = ctx.pass_ref.builder;
    if isinstance(arg_val.type, ir.IntType) {
        if arg_val.type.width == 1 {
            return b.zext(arg_val, ir.IntType(64), name="abs.bool");
        }
        return ctx.pass_ref._emit_checked_abs(arg_val);
    }
    if isinstance(arg_val.type, ir.DoubleType) {
        fabs_fn = ctx.pass_ref._get_or_declare_extern(
            "fabs", ir.DoubleType(), [ir.DoubleType()]
        );
        return b.call(fabs_fn, [arg_val], name="abs.fresult");
    }
    if isinstance(arg_val.type, ir.FloatType) {
        fabsf_fn = ctx.pass_ref._get_or_declare_extern(
            "fabsf", ir.FloatType(), [ir.FloatType()]
        );
        return b.call(fabsf_fn, [arg_val], name="abs.f32result");
    }
    return None;
}

impl NativeBuiltinEmitter.emit_round(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    if len(args) > 2 {
        return None;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    arg_val = args[0];
    i64 = ir.IntType(64);
    f64 = ir.DoubleType();

    rint_fn = p._get_or_declare_extern("rint", f64, [f64]);
    if len(args) == 1 {
        if isinstance(arg_val.type, ir.DoubleType) {
            rounded = b.call(rint_fn, [arg_val], name="round.f");
            return b.fptosi(rounded, i64, name="round.result");
        }
        if isinstance(arg_val.type, ir.IntType) {
            return p._coerce_type(arg_val, i64);
        }
        return None;
    }
    digits = args[1];
    if not isinstance(digits.type, ir.IntType) {
        return None;
    }
    if isinstance(arg_val.type, ir.IntType) {
        if isinstance(digits, ir.Constant) and int(digits.constant) >= 0 {
            return p._coerce_type(arg_val, i64);
        }
        return None;
    }
    if not isinstance(arg_val.type, ir.DoubleType) {
        return None;
    }

    i8 = ir.IntType(8);
    i32 = ir.IntType(32);
    i8p = i8.as_pointer();
    pow_fn = p._get_or_declare_extern("pow", f64, [f64, f64]);
    snprintf_fn = p._get_or_declare_extern(
        "snprintf", i32, [i8p, i64, i8p], var_arg=True
    );
    strtod_fn = p._get_or_declare_extern("strtod", f64, [i8p, i8p.as_pointer()]);
    wide = b.sext(digits, i64, name="round.n") if digits.type.width < 64 else digits;
    buffer = p._entry_alloca(ir.ArrayType(i8, 720), "round.buf");
    text = b.bitcast(buffer, i8p, name="round.text");
    places = b.select(
        b.icmp_signed(">", wide, ir.Constant(i64, 330), name="round.big"),
        ir.Constant(i64, 330),
        wide,
        name="round.places"
    );
    fmt = b.bitcast(p._get_snprintf_fmt("%.*f"), i8p, name="round.fmt");
    b.call(
        snprintf_fn,
        [
            text,
            ir.Constant(i64, 720),
            fmt,
            b.trunc(places, i32, name="round.prec"),
            arg_val
        ],
        name="round.format"
    );
    exact = b.call(
        strtod_fn, [text, ir.Constant(i8p.as_pointer(), None)], name="round.parse"
    );
    negative = b.icmp_signed("<", wide, ir.Constant(i64, 0), name="round.neg");
    magnitude = b.select(
        negative, b.neg(wide, name="round.abs"), wide, name="round.mag"
    );
    scale = b.call(
        pow_fn,
        [ir.Constant(f64, 10.0), b.sitofp(magnitude, f64, name="round.magf")],
        name="round.scale"
    );
    down = b.fdiv(arg_val, scale, name="round.down");
    rounded = b.call(rint_fn, [down], name="round.rint");
    restored_down = b.fmul(rounded, scale, name="round.restore.down");
    return b.select(negative, restored_down, exact, name="round.value");
}

impl NativeBuiltinEmitter.emit_min(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_extreme(ctx, args, "<", "min");
}

impl NativeBuiltinEmitter.emit_max(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    return self._emit_extreme(ctx, args, ">", "max");
}

impl NativeBuiltinEmitter._emit_extreme(
    self: NativeBuiltinEmitter,
    ctx: NativeEmitCtx,
    args: list[ir.Value],
    op: str,
    name: str
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    b = get_builder(p);
    kwargs = ctx?.call_kwargs or {};
    if not args or any(k != "default" for k in kwargs) {
        return None;
    }
    helpers: (dict[str, any] | None) = None;
    if len(args) == 1 {
        for (key, ty) in p.list_types.items() {
            if args[0].type == ty.as_pointer() {
                helpers = p.list_helpers.get(key);
                break;
            }
        }
        if helpers is None {
            return None;
        }
        ty = helpers["elem_type"];
    } else {
        if kwargs {
            return None;
        }
        ty = args[0].type;
        if any(value.type != ty for value in args) {
            return None;
        }
    }
    if not isinstance(ty, (ir.IntType, ir.DoubleType, ir.FloatType)) {
        return None;
    }
    unsigned = ty == ir.IntType(1);
    if ctx.arg_nodes {
        if helpers is not None {
            elements = p._nogc_type_arg_mangles(ctx.arg_nodes[0]);
            unsigned = unsigned or bool(elements and elements[0].startswith("u"));
        } else {
            signs = [p._is_unsigned_node(nd) for nd in ctx.arg_nodes];
            if any(signs) and not all(signs) {
                return None;
            }
            unsigned = unsigned or all(signs);
        }
    }
    if helpers is None {
        best = args[0];
        for candidate in args[1:] {
            if isinstance(ty, (ir.DoubleType, ir.FloatType)) {
                better = b.fcmp_ordered(op, candidate, best);
            } elif unsigned {
                better = b.icmp_unsigned(op, candidate, best);
            } else {
                better = b.icmp_signed(op, candidate, best);
            }
            best = b.select(better, candidate, best, name=name + ".best");
        }
        return best;
    }
    fallback: (ir.Value | None) = None;
    if "default" in kwargs {
        fallback = p._codegen_expr(kwargs["default"]);
        if fallback is None or fallback.type != ty {
            return None;
        }
    }
    i64 = ir.IntType(64);
    zero = ir.Constant(i64, 0);
    one = ir.Constant(i64, 1);
    length = b.call(helpers["len"], [args[0]], name=name + ".len");
    empty = b.icmp_unsigned("==", length, zero);
    fn = b.basic_block.function;
    start = fn.append_basic_block(name + ".start");
    loop = fn.append_basic_block(name + ".loop");
    body = fn.append_basic_block(name + ".body");
    done = fn.append_basic_block(name + ".done");
    if fallback is None {
        p._emit_runtime_raise(
            empty, "ValueError", name + "() arg is an empty sequence"
        );
        b.branch(start);
    } else {
        empty_block = b.basic_block;
        b.cbranch(empty, done, start);
    }
    b.position_at_end(start);
    first = b.call(helpers["get"], [args[0], zero]);
    b.branch(loop);
    b.position_at_end(loop);
    idx = b.phi(i64, name=name + ".index");
    best = b.phi(ty, name=name + ".best");
    idx.add_incoming(one, start);
    best.add_incoming(first, start);
    b.cbranch(b.icmp_unsigned("<", idx, length), body, done);
    b.position_at_end(body);
    candidate = b.call(helpers["get"], [args[0], idx]);
    if isinstance(ty, (ir.DoubleType, ir.FloatType)) {
        better = b.fcmp_ordered(op, candidate, best);
    } elif unsigned {
        better = b.icmp_unsigned(op, candidate, best);
    } else {
        better = b.icmp_signed(op, candidate, best);
    }
    selected = b.select(better, candidate, best);
    next_index = b.add(idx, one);
    best.add_incoming(selected, b.basic_block);
    idx.add_incoming(next_index, b.basic_block);
    b.branch(loop);
    b.position_at_end(done);
    result = b.phi(ty, name=name + ".result");
    result.add_incoming(best, loop);
    if fallback is not None {
        result.add_incoming(fallback, empty_block);
    }
    return result;
}

impl NativeBuiltinEmitter.emit_sum(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args or len(args) > 2 {
        return None;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    i64 = ir.IntType(64);
    f64 = ir.DoubleType();
    list_val = args[0];

    byte_src = p._bytearray_src_of(list_val);
    if byte_src is not None {
        (data, count) = byte_src;
        return _sum_bytes(p, data, count, args);
    }

    helpers: (dict[str, any] | None) = None;
    for (lk, lt) in p.list_types.items() {
        if list_val.type == lt.as_pointer() {
            helpers = p.list_helpers.get(lk);
            break;
        }
    }
    if helpers is None {
        return None;
    }

    sum_get = helpers["get"];
    if not isinstance(sum_get, ir.Function) {
        return None;
    }
    elem_ty = sum_get.function_type.return_type;
    elem_float = isinstance(elem_ty, (ir.DoubleType, ir.FloatType));
    if not elem_float and not isinstance(elem_ty, ir.IntType) {
        return None;
    }
    start = args[1] if len(args) == 2 else None;
    start_float = start is not None
        and isinstance(start.type, (ir.DoubleType, ir.FloatType));
    if start is not None
        and not start_float
        and not isinstance(start.type, ir.IntType) {
        return None;
    }
    use_float = elem_float or start_float;
    acc_ty = f64 if use_float else i64;
    initial: ir.Value = ir.Constant(acc_ty, 0.0)
        if use_float
        else ir.Constant(acc_ty, 0);
    if start is not None {
        initial = _sum_operand(b, start, use_float);
    }
    list_len = b.call(helpers["len"], [list_val], name="sum.len");
    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="sum.loop");
    body_bb = func.append_basic_block(name="sum.body");
    done_bb = func.append_basic_block(name="sum.done");
    b.branch(loop_bb);
    b.position_at_start(loop_bb);
    idx = b.phi(i64, name="sum.idx");
    acc = b.phi(acc_ty, name="sum.acc");
    comp = b.phi(f64, name="sum.comp") if use_float else None;
    idx.add_incoming(ir.Constant(i64, 0), entry_bb);
    acc.add_incoming(initial, entry_bb);
    if comp is not None {
        comp.add_incoming(ir.Constant(f64, 0.0), entry_bb);
    }
    at_end = b.icmp_unsigned(">=", idx, list_len, name="sum.atend");
    b.cbranch(at_end, done_bb, body_bb);
    b.position_at_start(body_bb);
    elem = b.call(helpers["get"], [list_val, idx], name="sum.elem");
    value = _sum_operand(b, elem, use_float);
    new_acc: ir.Value;
    if comp is None {
        new_acc = b.add(acc, value, name="sum.add");
    } else {
        (new_acc, lost) = _sum_compensated_add(p, acc, value);
        if not start_float {
            lost = b.select(
                b.icmp_unsigned("==", idx, ir.Constant(i64, 0), name="sum.first"),
                ir.Constant(f64, 0.0),
                lost,
                name="sum.lost.kept"
            );
        }
        comp.add_incoming(b.fadd(comp, lost, name="sum.comp.next"), b.basic_block);
    }
    next_idx = b.add(idx, ir.Constant(i64, 1), name="sum.next");
    body_end = b.basic_block;
    idx.add_incoming(next_idx, body_end);
    acc.add_incoming(new_acc, body_end);
    b.branch(loop_bb);
    b.position_at_start(done_bb);
    if comp is not None {
        return _sum_compensated_result(p, acc, comp);
    }
    return acc;
}

def _sum_compensated_add(
    p: NaIRGenPass, acc: ir.Value, value: ir.Value
) -> tuple[ir.Value, ir.Value];

def _sum_compensated_result(p: NaIRGenPass, acc: ir.Value, comp: ir.Value) -> ir.Value;

def _sum_bytes(
    p: NaIRGenPass, data: ir.Value, count: ir.Value, args: list[ir.Value]
) -> (ir.Value | None);

def _sum_operand(b: ir.IRBuilder, value: ir.Value, to_float: bool) -> ir.Value;

impl NativeBuiltinEmitter.emit_sorted(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    items = self.emit_list(ctx, args);
    elem_key = p._infer_list_elem_type(items) if items is not None else None;
    _le = p._native_emitters.get("list") if p?._native_emitters else None;
    if items is None or elem_key is None or not isinstance(_le, NativeListEmitter) {
        return None;
    }
    _ctx2 = ctx.__class__(
        pass_ref=p,
        type_key=elem_key,
        call_kwargs=(ctx?.call_kwargs or {}),
        arg_nodes=ctx.arg_nodes,
        call_node=ctx.call_node
    );
    if _le.emit_sort(_ctx2, items, []) is None {
        return None;
    }
    return items;
}

impl NativeBuiltinEmitter.emit_reversed(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    list_val = args[0];

    helpers: (dict[str, any] | None) = None;
    elem_key: (str | None) = None;
    for (lk, lt) in p.list_types.items() {
        if list_val.type == lt.as_pointer() {
            helpers = p.list_helpers.get(lk);
            elem_key = lk;
            break;
        }
    }
    if helpers is None {
        return None;
    }
    _le = p._native_emitters.get("list") if p?._native_emitters else None;
    if not isinstance(_le, NativeListEmitter) {
        return None;
    }
    _ctx2 = ctx.__class__(pass_ref=p, type_key=elem_key or "");

    rev_copy = _le.emit_copy(_ctx2, list_val, []);
    if rev_copy is None {
        return None;
    }
    _le.emit_reverse(_ctx2, rev_copy, []);
    return rev_copy;
}

impl NativeBuiltinEmitter.emit_enumerate(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeBuiltinEmitter.emit_zip(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeBuiltinEmitter.emit_map(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeBuiltinEmitter.emit_filter(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeBuiltinEmitter.emit_any(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    i64 = ir.IntType(64);
    list_val = args[0];
    helpers: (dict[str, any] | None) = None;
    for (lk, lt) in p.list_types.items() {
        if list_val.type == lt.as_pointer() {
            helpers = p.list_helpers.get(lk);
            break;
        }
    }
    if helpers is None {
        return None;
    }
    list_len = b.call(helpers["len"], [list_val], name="any.len");
    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="any.loop");
    body_bb = func.append_basic_block(name="any.body");
    found_bb = func.append_basic_block(name="any.found");
    done_bb = func.append_basic_block(name="any.done");
    b.branch(loop_bb);
    b.position_at_start(loop_bb);
    idx = b.phi(i64, name="any.idx");
    idx.add_incoming(ir.Constant(i64, 0), entry_bb);
    at_end = b.icmp_unsigned(">=", idx, list_len, name="any.atend");
    b.cbranch(at_end, done_bb, body_bb);
    b.position_at_start(body_bb);
    elem = b.call(helpers["get"], [list_val, idx], name="any.elem");
    is_true = p._to_bool(elem);
    if not (isinstance(is_true.type, ir.IntType) and is_true.type.width == 1) {
        return None;
    }
    body_end = b.basic_block;
    next_idx = b.add(idx, ir.Constant(i64, 1), name="any.next");
    idx.add_incoming(next_idx, body_end);
    b.cbranch(is_true, found_bb, loop_bb);
    b.position_at_start(found_bb);
    b.branch(done_bb);
    b.position_at_start(done_bb);
    i1 = ir.IntType(1);
    result = b.phi(i1, name="any.result");
    result.add_incoming(ir.Constant(i1, 0), loop_bb);
    result.add_incoming(ir.Constant(i1, 1), found_bb);
    return result;
}

impl NativeBuiltinEmitter.emit_all(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    i64 = ir.IntType(64);
    list_val = args[0];
    helpers: (dict[str, any] | None) = None;
    for (lk, lt) in p.list_types.items() {
        if list_val.type == lt.as_pointer() {
            helpers = p.list_helpers.get(lk);
            break;
        }
    }
    if helpers is None {
        return None;
    }
    list_len = b.call(helpers["len"], [list_val], name="all.len");
    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="all.loop");
    body_bb = func.append_basic_block(name="all.body");
    false_bb = func.append_basic_block(name="all.false");
    done_bb = func.append_basic_block(name="all.done");
    b.branch(loop_bb);
    b.position_at_start(loop_bb);
    idx = b.phi(i64, name="all.idx");
    idx.add_incoming(ir.Constant(i64, 0), entry_bb);
    at_end = b.icmp_unsigned(">=", idx, list_len, name="all.atend");
    b.cbranch(at_end, done_bb, body_bb);
    b.position_at_start(body_bb);
    elem = b.call(helpers["get"], [list_val, idx], name="all.elem");
    is_true = p._to_bool(elem);
    if not (isinstance(is_true.type, ir.IntType) and is_true.type.width == 1) {
        return None;
    }
    body_end = b.basic_block;
    next_idx = b.add(idx, ir.Constant(i64, 1), name="all.next");
    idx.add_incoming(next_idx, body_end);
    b.cbranch(is_true, loop_bb, false_bb);
    b.position_at_start(false_bb);
    b.branch(done_bb);
    b.position_at_start(done_bb);
    i1 = ir.IntType(1);
    result = b.phi(i1, name="all.result");
    result.add_incoming(ir.Constant(i1, 1), loop_bb);
    result.add_incoming(ir.Constant(i1, 0), false_bb);
    return result;
}

impl NativeBuiltinEmitter.emit_isinstance(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeBuiltinEmitter.emit_divmod(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    if len(args) < 2 {
        return None;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    i64 = ir.IntType(64);
    a = args[0];
    v = args[1];
    if isinstance(a.type, ir.IntType) and isinstance(v.type, ir.IntType) {
        a = p._coerce_type(a, i64);
        v = p._coerce_type(v, i64);
        izero = ir.Constant(i64, 0);
        is_zero = b.icmp_signed("==", v, izero, name="divmod.zero.chk");
        p._emit_runtime_raise(
            is_zero, "ZeroDivisionError", "integer division or modulo by zero"
        );
        (quot, rem) = p._codegen_int_floor_divmod(a, v);

        tuple_type = ir.LiteralStructType([i64, i64]);
        null_ptr = ir.Constant(tuple_type.as_pointer(), None);
        size_gep = b.gep(
            null_ptr, [ir.Constant(ir.IntType(32), 1)], name="divmod.sizeof.gep"
        );
        size = b.ptrtoint(size_gep, i64, name="divmod.sizeof");
        raw_ptr = b.call(p.rc_alloc_fn, [size], name="divmod.alloc");
        tuple_ptr = b.bitcast(raw_ptr, tuple_type.as_pointer(), name="divmod.ptr");

        q_ptr = b.gep(
            tuple_ptr,
            [ir.Constant(ir.IntType(32), 0), ir.Constant(ir.IntType(32), 0)],
            name="divmod.q.ptr"
        );
        r_ptr = b.gep(
            tuple_ptr,
            [ir.Constant(ir.IntType(32), 0), ir.Constant(ir.IntType(32), 1)],
            name="divmod.r.ptr"
        );
        b.store(quot, q_ptr);
        b.store(rem, r_ptr);

        tkey = f"Tuple.2.i64.i64";
        if tkey not in p.tuple_types {
            p.tuple_types[tkey] = tuple_type;
        }
        return tuple_ptr;
    }
    return None;
}

impl NativeBuiltinEmitter.emit_iter(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeBuiltinEmitter.emit_next(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeBuiltinEmitter.emit_callable(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeBuiltinEmitter.emit_getattr(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeBuiltinEmitter.emit_setattr(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeBuiltinEmitter.emit_hasattr(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeBuiltinEmitter.emit_delattr(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeBuiltinEmitter.emit_vars(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeBuiltinEmitter.emit_dir(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeBuiltinEmitter.emit_open(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeBuiltinEmitter.emit_format(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    if len(args) < 2 {
        return None;
    }
    arg_val = args[0];
    spec_val = args[1];
    p = ctx.pass_ref;
    b = get_builder(p);
    i8p = ir.IntType(8).as_pointer();
    i64 = ir.IntType(64);
    rc_alloc_fn = p.rc_alloc_fn;
    snprintf = p._get_or_declare_extern(
        "snprintf", ir.IntType(32), [i8p, i64, i8p], var_arg=True
    );

    memcpy_fn = p._get_or_declare_extern("memcpy", i8p, [i8p, i8p, i64]);
    spec_len = p._call_str_len(b, spec_val, name="fmt.speclen");

    fmt_size = b.add(spec_len, ir.Constant(i64, 2), name="fmt.fmtsz");
    fmt_buf = b.call(rc_alloc_fn, [fmt_size], name="fmt.fmtbuf");

    b.store(ir.Constant(ir.IntType(8), 37), fmt_buf);

    fmt_rest = b.gep(fmt_buf, [ir.Constant(i64, 1)], name="fmt.rest");
    copy_len = b.add(spec_len, ir.Constant(i64, 1), name="fmt.copylen");
    b.call(memcpy_fn, [fmt_rest, spec_val, copy_len]);

    if isinstance(arg_val.type, ir.IntType) and arg_val.type.width == 1 {
        arg_val = b.zext(arg_val, i64, name="fmt.arg.zext");
    } elif isinstance(arg_val.type, ir.IntType) and arg_val.type.width != 64 {
        arg_val = b.sext(arg_val, i64, name="fmt.arg.sext");
    }
    need32 = b.call(
        snprintf,
        [ir.Constant(i8p, None), ir.Constant(i64, 0), fmt_buf, arg_val],
        name="fmt.need"
    );
    need = b.sext(need32, i64, name="fmt.need64");
    buf_size = b.add(need, ir.Constant(i64, 1), name="fmt.size");
    buf_ptr = p._str_alloc(b, buf_size, name="fmt.buf");
    b.call(snprintf, [buf_ptr, buf_size, fmt_buf, arg_val]);
    p._str_finish(b, buf_ptr, need);
    p._emit_rc_release_simple(fmt_buf, op="fmt_tmp", loc="");
    return buf_ptr;
}

impl NativeBuiltinEmitter.emit_ascii(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    return self.emit_repr(ctx, args);
}

impl NativeBuiltinEmitter.emit_str(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    arg_val = args[0];
    p = ctx.pass_ref;
    b = get_builder(p);
    i8p = ir.IntType(8).as_pointer();

    if p._is_bytes_value(arg_val) {
        return p._emit_bytes_repr(arg_val);
    }

    if isinstance(arg_val.type, ir.IntType) and arg_val.type.width == 1 {
        _str_flag = p._bool_text(b, arg_val, "str.bool");
        if p._nogc_headerless() {
            return p._mark_owned(p._call_str_dup(b, _str_flag, name="str.bool.own"));
        }
        return _str_flag;
    }

    if isinstance(arg_val.type, ir.PointerType) {
        if arg_val.type != i8p {
            obj_s = p._emit_obj_str(arg_val);
            if obj_s is not None {
                return obj_s;
            }
            cont_s = p._emit_container_repr(arg_val, ctx.type_key or None);
            if cont_s is not None {
                return cont_s;
            }
            identity = b.bitcast(arg_val, i8p, name="str.identity");
            p._emit_rc_retain(identity, op="builtin_str_id");
            return identity;
        }

        none_s = p._make_global_string("None", name_prefix=".str.none");
        is_null = b.icmp_unsigned(
            "==", arg_val, ir.Constant(i8p, None), name="str.isnone"
        );
        result = b.select(is_null, none_s, arg_val, name="str.ornone");
        if p._nogc_headerless() {
            if p._is_owned(arg_val) {
                return p._mark_owned(result);
            }
            return p._rc_strdup(result, name="str.copy");
        }
        p._emit_rc_retain(result, op="builtin_str_id");
        return result;
    }

    if isinstance(arg_val.type, ir.DoubleType) {
        return p._emit_float_repr(arg_val);
    }

    if p?.jacval_type and arg_val.type == p.jacval_type {
        _jv_fn = p._str_jacval_fn();
        if _jv_fn is not None {
            return b.call(_jv_fn, [arg_val], name="str.jacval");
        }
    }
    if isinstance(arg_val.type, ir.LiteralStructType) {
        cont_s = p._emit_container_repr(arg_val, ctx.type_key or None);
        if cont_s is not None {
            return cont_s;
        }
    }
    buf_ptr = p._str_alloc(b, ir.Constant(ir.IntType(64), 32), name="str.buf");
    snprintf = p._get_or_declare_extern(
        "snprintf", ir.IntType(32), [i8p, ir.IntType(64), i8p], var_arg=True
    );

    unsigned = bool(ctx.arg_nodes) and p._is_unsigned_node(ctx.arg_nodes[0]);
    if isinstance(arg_val.type, ir.IntType) and arg_val.type.width < 64 {
        arg_val = b.zext(arg_val, ir.IntType(64))
            if unsigned
            else b.sext(arg_val, ir.IntType(64));
    }
    if isinstance(arg_val.type, ir.IntType) and arg_val.type.width == 64 {
        p._str_finish(b, buf_ptr, p._emit_fmt_int(b, arg_val, buf_ptr, unsigned));
        return buf_ptr;
    }
    fmt = p._get_snprintf_fmt("%llu" if unsigned else "%lld");
    fmt_ptr = b.bitcast(fmt, i8p, name="str.fmt.ptr");
    str_n32 = b.call(
        snprintf,
        [buf_ptr, ir.Constant(ir.IntType(64), 32), fmt_ptr, arg_val],
        name="str.snprintf"
    );
    p._str_finish(b, buf_ptr, b.sext(str_n32, ir.IntType(64), name="str.len64"));
    return buf_ptr;
}

impl NativeBuiltinEmitter.emit_int(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    arg_val = p._opt_unwrap_guarded(
        args[0],
        "int",
        "int() argument must be a string, a bytes-like object or a real number, not 'NoneType'"
    );
    if arg_val is None {
        return None;
    }
    b = get_builder(p);
    i64 = ir.IntType(64);

    if isinstance(arg_val.type, ir.IntType) {
        if arg_val.type.width == 64 {
            return arg_val;
        }
        _src_node = ctx.arg_nodes[0] if ctx.arg_nodes else None;
        if arg_val.type.width > 1 and not p._is_unsigned_node(_src_node) {
            return b.sext(arg_val, i64, name="int.from.int");
        }
        return b.zext(arg_val, i64, name="int.from.int");
    }

    if isinstance(arg_val.type, ir.FloatType) {
        arg_val = b.fpext(arg_val, ir.DoubleType(), name="int.from.f32");
    }
    if isinstance(arg_val.type, ir.DoubleType) {
        return b.fptosi(arg_val, i64, name="int.from.float");
    }

    if p._is_jacval_ty(arg_val.type) {
        return self._int_from_boxed(ctx, arg_val);
    }
    decoded: (ir.Value | None) = None;
    held: (ir.Value | None) = None;
    held_ty: ir.Type = ir.IntType(64);
    if p._is_bytes_type(arg_val.type) {
        decoded = p._emit_bytes_decode(arg_val, [], {}, None);
        if decoded is None {
            return None;
        }
        arg_val = decoded;
        if p._is_owned(decoded) {
            held = self._hold_until_unwind(p, b, decoded);
            held_ty = decoded.type;
        }
    }
    base: (ir.Value | None) = None;
    if len(args) >= 2 and isinstance(args[1].type, ir.IntType) {
        base = b.trunc(args[1], ir.IntType(32), name="int.base")
            if args[1].type.width > 32
            else args[1];
    }
    parsed = self._int_from_c_string(ctx, arg_val, base);
    if decoded is not None {
        p._release_owned_args([decoded], op="int_bytes");
    }
    if held is not None {
        b.store(ir.Constant(held_ty, None), held);
    }
    return parsed;
}

impl NativeBuiltinEmitter._hold_until_unwind(
    self: NativeBuiltinEmitter, p: any, b: ir.IRBuilder, value: ir.Value
) -> ir.Value {
    func = b.function;
    entry_block = func.entry_basic_block;
    cur_block = b.block;
    if entry_block.instructions {
        b.position_before(entry_block.instructions[0]);
    } else {
        b.position_at_start(entry_block);
    }
    slot = b.alloca(value.type, name="int.bytes.held");
    b.store(ir.Constant(value.type, None), slot);
    b.position_at_end(cur_block);
    p.local_vars[f"int.bytes.{id(slot)}"] = slot;
    b.store(value, slot);
    return slot;
}

impl NativeBuiltinEmitter._int_from_c_string(
    self: NativeBuiltinEmitter,
    ctx: NativeEmitCtx,
    text: ir.Value,
    base: (ir.Value | None) = None
) -> ir.Value {
    p = ctx.pass_ref;
    b = get_builder(p);
    i64 = ir.IntType(64);
    i8p = ir.IntType(8).as_pointer();
    i32 = ir.IntType(32);
    parse_fn = p._get_fmt_kernel_fn("jac_int_parse");
    if parse_fn is not None and len(parse_fn.args) == 2 {
        base_val = base if base is not None else ir.Constant(i32, 10);
        parsed = b.call(
            parse_fn,
            [
                p._coerce_type(text, parse_fn.args[0].type),
                p._coerce_type(base_val, parse_fn.args[1].type)
            ],
            name="int.parse"
        );
        p._emit_pending_error_check();
        return parsed;
    }
    strtol_fn = p._get_or_declare_extern("strtol", i64, [i8p, i8p.as_pointer(), i32]);
    endptr_alloca = p._stack_entry_alloca(i8p, "endptr");
    result_val = b.call(
        strtol_fn,
        [text, endptr_alloca, base if base is not None else ir.Constant(i32, 10)],
        name="strtol.result"
    );
    endptr_val = b.load(endptr_alloca, name="endptr.val");
    no_parse = b.icmp_unsigned("==", endptr_val, text, name="int.noparse");
    p._emit_runtime_raise(no_parse, "ValueError", "invalid literal for int()");
    end_char = b.load(endptr_val, name="end.char");
    has_trail = b.icmp_unsigned(
        "!=", end_char, ir.Constant(ir.IntType(8), 0), name="int.trail"
    );
    p._emit_runtime_raise(has_trail, "ValueError", "invalid literal for int()");
    return result_val;
}

impl NativeBuiltinEmitter._int_from_boxed(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, boxed: ir.Value
) -> ir.Value {
    p = ctx.pass_ref;
    b = get_builder(p);
    i8 = ir.IntType(8);
    i64 = ir.IntType(64);
    tag = b.extract_value(boxed, 0, name="int.box.tag");
    payload = b.extract_value(boxed, 1, name="int.box.payload");
    func = b.function;
    str_bb = func.append_basic_block(name="int.box.str");
    num_bb = func.append_basic_block(name="int.box.num");
    done_bb = func.append_basic_block(name="int.box.done");
    is_str = b.icmp_unsigned("==", tag, ir.Constant(i8, 2), name="int.box.isstr");
    b.cbranch(is_str, str_bb, num_bb);

    b.position_at_end(str_bb);
    parsed = self._int_from_c_string(
        ctx, b.inttoptr(payload, ir.IntType(8).as_pointer(), name="int.box.strp")
    );
    str_end = b.block;
    b.branch(done_bb);

    b.position_at_end(num_bb);
    is_float = b.icmp_unsigned("==", tag, ir.Constant(i8, 1), name="int.box.isflt");
    is_int = b.icmp_unsigned("==", tag, ir.Constant(i8, 0), name="int.box.isint");
    is_bool = b.icmp_unsigned("==", tag, ir.Constant(i8, 7), name="int.box.isbool");
    numeric = b.or_(
        is_float, b.or_(is_int, is_bool, name="int.box.intish"), name="int.box.numeric"
    );
    p._emit_runtime_raise(
        b.not_(numeric, name="int.box.bad"),
        "TypeError",
        "int() argument must be a string, a bytes-like object or a real number"
    );
    truncated = b.fptosi(
        b.bitcast(payload, ir.DoubleType(), name="int.box.fbits"),
        i64,
        name="int.box.ftrunc"
    );
    number = b.select(is_float, truncated, payload, name="int.box.number");
    num_end = b.block;
    b.branch(done_bb);

    b.position_at_end(done_bb);
    result = b.phi(i64, name="int.box.result");
    result.add_incoming(parsed, str_end);
    result.add_incoming(number, num_end);
    return result;
}

impl NativeBuiltinEmitter.emit_float(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    arg_val = args[0];
    p = ctx.pass_ref;
    b = get_builder(p);
    i8p = ir.IntType(8).as_pointer();
    i32 = ir.IntType(32);

    if isinstance(arg_val.type, ir.PointerType) {
        strtod_fn = p._get_or_declare_extern(
            "strtod", ir.DoubleType(), [i8p, i8p.as_pointer()]
        );
        endptr_alloca = p._stack_entry_alloca(i8p, "float.endptr");
        result = b.call(strtod_fn, [arg_val, endptr_alloca], name="float.result");
        endptr_val = b.load(endptr_alloca, name="float.endptr.val");
        no_parse = b.icmp_unsigned("==", endptr_val, arg_val, name="float.noparse");
        p._emit_runtime_raise(
            no_parse, "ValueError", "could not convert string to float"
        );
        return result;
    }

    if isinstance(arg_val.type, ir.IntType) {
        _src_node = ctx.arg_nodes[0] if ctx.arg_nodes else None;
        if arg_val.type.width == 1 or p._is_unsigned_node(_src_node) {
            return b.uitofp(arg_val, ir.DoubleType(), name="float.from.uint");
        }
        return b.sitofp(arg_val, ir.DoubleType(), name="float.from.int");
    }
    if isinstance(arg_val.type, ir.DoubleType) {
        return arg_val;
    }
    if isinstance(arg_val.type, ir.FloatType) {
        return b.fpext(arg_val, ir.DoubleType(), name="float.from.f32");
    }
    return None;
}

impl NativeBuiltinEmitter.emit_bool(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    arg_val = args[0];
    p = ctx.pass_ref;
    if arg_val.type == ir.IntType(8).as_pointer() {
        b = get_builder(p);
        slen = p._call_str_len(b, arg_val, name="bool.slen");
        return b.icmp_unsigned(
            "!=", slen, ir.Constant(ir.IntType(64), 0), name="bool.nonempty"
        );
    }
    return p._to_bool(arg_val);
}

impl NativeBuiltinEmitter.emit_list(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    val = args[0];
    _opt_pl = p._opt_payload_of(val.type);
    if _opt_pl is not None {
        val = b.extract_value(val, 1, name="l.opt.payload");
    }

    source = ctx.arg_nodes[0] if ctx.arg_nodes else None;
    if p._tuple_iter_shape(source, val) {
        sequence = p._tuple_iter_seq(
            source,
            val,
            consume_source=False,
            element_type=p._list_elem_llvm_of(ctx.call_node),
            own_elements=True
        );
        if sequence is None {
            return None;
        }
        result = sequence[0];
        if ctx.call_node is not None and not p._container_is_view(ctx.call_node) {
            p._nogc_stamp_elem_drops(result, p._nogc_type_arg_mangles(ctx.call_node));
        }
        return result;
    }

    if p._jac_iter_type is not None
        and val.type == p._jac_iter_type.as_pointer()
        and ctx.arg_nodes {
        elem_type = p._iter_elem_llvm_of(ctx.arg_nodes[0]);
        if elem_type is None {
            return None;
        }
        return p._list_from_iter(val, elem_type, elem_type);
    }

    _byte_src = p._bytearray_src_of(val);
    if _byte_src is not None {
        p._emit_list_helpers("i64", i64);
        helpers = p.list_helpers.get("i64");
        if helpers is None {
            return None;
        }
        (data, count) = _byte_src;
        result = b.call(helpers["new"], [], name="b2l.new");
        func = b.basic_block.function;
        entry_bb = b.basic_block;
        loop_bb = func.append_basic_block(name="b2l.loop");
        body_bb = func.append_basic_block(name="b2l.body");
        done_bb = func.append_basic_block(name="b2l.done");
        b.branch(loop_bb);
        b.position_at_start(loop_bb);
        index = b.phi(i64, name="b2l.idx");
        index.add_incoming(ir.Constant(i64, 0), entry_bb);
        b.cbranch(b.icmp_signed(">=", index, count, name="b2l.end"), done_bb, body_bb);
        b.position_at_start(body_bb);
        byte = b.load(b.gep(data, [index], name="b2l.slot"), name="b2l.byte");
        b.call(helpers["append"], [result, b.zext(byte, i64, name="b2l.value")]);
        next_index = b.add(index, ir.Constant(i64, 1), name="b2l.next");
        index.add_incoming(next_index, body_bb);
        b.branch(loop_bb);
        b.position_at_start(done_bb);
        return result;
    }

    for (sk, shelpers) in p.set_helpers.items() {
        stype = p.set_types.get(sk);
        if stype is not None and val.type == stype.as_pointer() {
            p._emit_list_helpers(sk, shelpers["elem_type"]);
            lhelpers = p.list_helpers.get(sk);
            if lhelpers is None {
                return None;
            }
            new_list = b.call(lhelpers["new"], [], name="l2l.new");
            set_len = b.call(shelpers["len"], [val], name="l2l.slen");
            func = b.basic_block.function;
            entry_bb = b.basic_block;
            loop_bb = func.append_basic_block(name="l2l.loop");
            body_bb = func.append_basic_block(name="l2l.body");
            done_bb = func.append_basic_block(name="l2l.done");
            b.branch(loop_bb);
            b.position_at_start(loop_bb);
            idx = b.phi(i64, name="l2l.idx");
            idx.add_incoming(ir.Constant(i64, 0), entry_bb);
            at_end = b.icmp_unsigned(">=", idx, set_len, name="l2l.end");
            b.cbranch(at_end, done_bb, body_bb);
            b.position_at_start(body_bb);
            elem = b.call(shelpers["get"], [val, idx], name="l2l.elem");
            b.call(lhelpers["append"], [new_list, elem]);
            nidx = b.add(idx, ir.Constant(i64, 1), name="l2l.nidx");
            idx.add_incoming(nidx, body_bb);
            b.branch(loop_bb);
            b.position_at_start(done_bb);
            return new_list;
        }
    }

    for (lk, lhelpers) in p.list_helpers.items() {
        ltype = p.list_types.get(lk);
        if ltype is not None and val.type == ltype.as_pointer() {
            _le = p?._native_emitters?.get("list");
            if not isinstance(_le, NativeListEmitter) {
                return None;
            }
            _ctx2 = ctx.__class__(pass_ref=p, type_key=lk);
            return _le.emit_copy(_ctx2, val, []);
        }
    }
    _vp_nm = "";
    _vp_ty = val.type;
    if isinstance(_vp_ty, ir.PointerType) {
        _vp_target = _vp_ty.pointee;
        if isinstance(_vp_target, ir.IdentifiedStructType) {
            _vp_nm = _vp_target.name;
        }
    }
    if _vp_nm.startswith("List.") {
        p._emit_list_helpers("ptr", ir.IntType(8).as_pointer());
        _lt_ptr = p.list_types.get("ptr");
        _le3 = p?._native_emitters?.get("list");
        if _lt_ptr is not None and isinstance(_le3, NativeListEmitter) {
            _lv = b.bitcast(val, _lt_ptr.as_pointer(), name="l.union.cast");
            _ctx3 = ctx.__class__(pass_ref=p, type_key="ptr");
            return _le3.emit_copy(_ctx3, _lv, []);
        }
    }
    if source is None {
        return None;
    }
    built = p._make_iter_from_value(p._str_norm(val), source);
    if built is None {
        return None;
    }
    (iter_val, _elem_name, elem_type) = built;
    drained = p._list_from_iter(
        iter_val, elem_type, p._list_elem_llvm_of(ctx.call_node) or elem_type
    );
    p._emit_rc_release_simple(iter_val, op="list_iter", loc="");
    return drained;
}

impl NativeBuiltinEmitter.emit_dict(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    b = get_builder(p);
    if not args {
        p._emit_dict_helpers(
            "ptr", "i64", ir.IntType(8).as_pointer(), ir.IntType(64), 0
        );
        helpers = p.dict_helpers.get("ptr:i64");
        if helpers is None {
            return None;
        }
        return b.call(helpers["new"], [], name="dctor.new");
    }

    val = args[0];
    for (dk, dhelpers) in p.dict_helpers.items() {
        dtype = p.dict_types.get(dk);
        if dtype is not None and val.type == dtype.as_pointer() {
            _de = p?._native_emitters?.get("dict");
            if not isinstance(_de, NativeDictEmitter) {
                return None;
            }
            _ctx2 = ctx.__class__(pass_ref=p, type_key=dk);
            return _de.emit_copy(_ctx2, val, []);
        }
    }
    return None;
}

impl NativeBuiltinEmitter.emit_set(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    i64 = ir.IntType(64);
    val = args[0];

    if p._is_bytes_value(val) {
        (key_spec, key_size) = p._hash_key_spec(i64);
        p._emit_set_helpers(key_spec, i64, key_size);
        helpers = p.set_helpers.get(key_spec);
        if helpers is None {
            return None;
        }
        count = p._bytes_len_val(val);
        data = p._bytes_data_ptr(val);
        result = b.call(helpers["new"], [], name="b2s.new");
        func = b.basic_block.function;
        entry_bb = b.basic_block;
        loop_bb = func.append_basic_block(name="b2s.loop");
        body_bb = func.append_basic_block(name="b2s.body");
        done_bb = func.append_basic_block(name="b2s.done");
        b.branch(loop_bb);
        b.position_at_start(loop_bb);
        index = b.phi(i64, name="b2s.idx");
        index.add_incoming(ir.Constant(i64, 0), entry_bb);
        b.cbranch(b.icmp_unsigned(">=", index, count), done_bb, body_bb);
        b.position_at_start(body_bb);
        byte = b.load(b.gep(data, [index]), name="b2s.byte");
        b.call(helpers["add"], [result, b.zext(byte, i64, name="b2s.value")]);
        next_index = b.add(index, ir.Constant(i64, 1));
        index.add_incoming(next_index, body_bb);
        b.branch(loop_bb);
        b.position_at_start(done_bb);
        return result;
    }

    for (lk, lhelpers) in p.list_helpers.items() {
        ltype = p.list_types.get(lk);
        if ltype is not None and val.type == ltype.as_pointer() {
            _elem_hint = p._list_elem_llvm_of(ctx.arg_nodes[0])
                if ctx.arg_nodes
                else None;
            elem_type: ir.Type = _elem_hint
                if _elem_hint is not None
                else lhelpers["elem_type"];
            if p._str_desc_ty is not None and elem_type == p._str_desc_ty {
                elem_type = ir.IntType(8).as_pointer();
            }
            if p.jacval_type is not None and elem_type == p.jacval_type {
                return None;
            }
            (key_spec, key_size) = p._hash_key_spec(elem_type);
            p._emit_set_helpers(key_spec, elem_type, key_size);
            shelpers = p.set_helpers.get(key_spec);
            if shelpers is None {
                return None;
            }
            new_set = b.call(shelpers["new"], [], name="l2s.new");
            list_len = b.call(lhelpers["len"], [val], name="l2s.llen");
            func = b.basic_block.function;
            entry_bb = b.basic_block;
            loop_bb = func.append_basic_block(name="l2s.loop");
            body_bb = func.append_basic_block(name="l2s.body");
            done_bb = func.append_basic_block(name="l2s.done");
            b.branch(loop_bb);
            b.position_at_start(loop_bb);
            idx = b.phi(i64, name="l2s.idx");
            idx.add_incoming(ir.Constant(i64, 0), entry_bb);
            at_end = b.icmp_unsigned(">=", idx, list_len, name="l2s.end");
            b.cbranch(at_end, done_bb, body_bb);
            b.position_at_start(body_bb);
            elem: ir.Value = b.call(lhelpers["get"], [val, idx], name="l2s.elem");
            elem = p._cast_to_list_elem(b, elem, elem_type, "l2s.key");
            b.call(shelpers["add"], [new_set, elem]);
            nidx = b.add(idx, ir.Constant(i64, 1), name="l2s.nidx");
            idx.add_incoming(nidx, body_bb);
            b.branch(loop_bb);
            b.position_at_start(done_bb);
            return new_set;
        }
    }

    for (sk, shelpers) in p.set_helpers.items() {
        stype = p.set_types.get(sk);
        if stype is not None and val.type == stype.as_pointer() {
            _se = p?._native_emitters?.get("set");
            if not isinstance(_se, NativeSetEmitter) {
                return None;
            }
            _ctx2 = ctx.__class__(pass_ref=p, type_key=sk);
            return _se.emit_copy(_ctx2, val, []);
        }
    }
    if not ctx.arg_nodes {
        return None;
    }
    listed = self.emit_list(ctx, args);
    if listed is None {
        return None;
    }
    scalar = False;
    for (lk, lhelpers) in p.list_helpers.items() {
        ltype = p.list_types.get(lk);
        if ltype is not None and listed.type == ltype.as_pointer() {
            scalar = isinstance(
                lhelpers["elem_type"], (ir.IntType, ir.DoubleType, ir.FloatType)
            );
            break;
        }
    }
    if not scalar {
        return None;
    }
    _ctx3 = ctx.__class__(pass_ref=p, type_key=ctx.type_key);
    drained = self.emit_set(_ctx3, [listed]);
    p._release_owned_args([p._mark_owned(listed)]);
    return drained;
}

impl NativeBuiltinEmitter.emit_tuple(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeBuiltinEmitter.emit_frozenset(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    return self.emit_set(ctx, args);
}

impl NativeBuiltinEmitter.emit_bytes(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    i64 = ir.IntType(64);
    if not args {
        return p._bytes_alloc(ir.Constant(i64, 0));
    }
    val = args[0];
    if isinstance(val.type, ir.IntType) {
        return _emit_zeroed_bytes(p, val);
    }
    _src = p._bytearray_src_of(val);
    if _src is not None {
        return p._bytes_from_raw(_src[0], _src[1]);
    }
    listed = _emit_bytes_from_int_list(p, val, "bytes must be in range(0, 256)", []);
    if listed is not None or not ctx.arg_nodes {
        return listed;
    }
    return _emit_bytes_drained(self, ctx, args, "bytes must be in range(0, 256)", []);
}

def _emit_bytes_drained(
    emitter: NativeBuiltinEmitter,
    ctx: NativeEmitCtx,
    args: list[ir.Value],
    message: str,
    release_on_error: list[ir.Value]
) -> (ir.Value | None);

def _emit_zeroed_bytes(p: NaIRGenPass, count: ir.Value) -> ir.Value;

def _emit_bytes_from_int_list(
    p: NaIRGenPass, val: ir.Value, message: str, release_on_error: list[ir.Value]
) -> (ir.Value | None);

impl NativeBuiltinEmitter.emit_bytearray(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    b = get_builder(p);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    p._ensure_bytearray_type();
    fns = p._bytearray_runtime_fns();
    n: (ir.Value | None) = None;
    if args and isinstance(args[0].type, ir.IntType) {
        n = p._coerce_type(args[0], i64);
        p._emit_runtime_raise(
            b.icmp_signed("<", n, ir.Constant(i64, 0), name="ba.neg"),
            "ValueError",
            "negative count"
        );
    }
    buf = p._rc_call_with_ctx(
        p.list_helpers["u8"]["new"], [], op="new", loc="", name="ba.new"
    );
    if not args {
        return buf;
    }
    a0 = args[0];
    if n is not None {
        b.call(fns["reserve"], [buf, n], name="");
        data_p = b.gep(
            buf, [ir.Constant(i32, 0), ir.Constant(i32, 2)], name="ba.z.data.p"
        );
        data = b.load(data_p, name="ba.z.data");
        b.call(fns["memset"], [data, ir.Constant(i32, 0), n], name="");
        len_p = b.gep(
            buf, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="ba.z.len.p"
        );
        b.store(n, len_p);
        return buf;
    }
    src = p._bytearray_src_of(a0);
    if src is not None {
        b.call(fns["extend_raw"], [buf, src[0], src[1]], name="");
        return buf;
    }

    p._mark_owned(buf);
    _bv = _emit_bytes_from_int_list(p, a0, "byte must be in range(0, 256)", [buf]);
    if _bv is None and ctx.arg_nodes {
        _bv = _emit_bytes_drained(
            self, ctx, args, "byte must be in range(0, 256)", [buf]
        );
    }
    if _bv is not None and p._is_bytes_value(_bv) {
        _bsrc = p._bytearray_src_of(_bv);
        if _bsrc is not None {
            b.call(fns["extend_raw"], [buf, _bsrc[0], _bsrc[1]], name="");
            p._emit_rc_release_simple(_bv, op="ba_ctor_list", loc="");
            return buf;
        }
    }
    return None;
}

impl NativeBuiltinEmitter.emit_complex(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}


def _aos_size_of(b: ir.IRBuilder, elem_struct: ir.Type, tag: str) -> ir.Value;

def _aos_data_ptr(b: ir.IRBuilder, target: ir.Value, tag: str) -> ir.Value;

def _aos_memmove(
    p: NaIRGenPass,
    b: ir.IRBuilder,
    data: ir.Value,
    dst_idx: ir.Value,
    src_idx: ir.Value,
    count: ir.Value,
    sz: ir.Value,
    tag: str
);

impl NativeListEmitter._emit_aos_pop(
    self: NativeListEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    args: list[ir.Value],
    elem_struct: ir.Type
) -> ir.Value {
    p = ctx.pass_ref;
    b = get_builder(p);
    i8p = ir.IntType(8).as_pointer();
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    helpers = p.list_helpers[ctx.type_key];
    len_ptr = b.gep(
        target, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="pop.len.ptr"
    );
    cur_len = b.load(len_ptr, name="pop.len");
    new_len = b.sub(cur_len, ir.Constant(i64, 1), name="pop.newlen");
    pop_idx = new_len;
    if args {
        raw_idx = p._coerce_type(args[0], i64);
        is_neg = b.icmp_signed("<", raw_idx, ir.Constant(i64, 0), name="pop.idx.neg");
        pop_idx = b.select(
            is_neg, b.add(raw_idx, cur_len, name="pop.idx.adj"), raw_idx, name="pop.idx"
        );
    }
    sz = _aos_size_of(b, elem_struct, "pop");
    _malloc = p._get_or_declare_extern("malloc", i8p, [i64]);
    _memcpy = p._get_or_declare_extern("memcpy", i8p, [i8p, i8p, i64]);
    shell8 = b.call(_malloc, [sz], name="pop.shell8");
    elem_ptr = b.call(helpers["get"], [target, pop_idx], name="pop.elem");
    b.call(_memcpy, [shell8, b.bitcast(elem_ptr, i8p, name="pop.elem8"), sz]);
    data = _aos_data_ptr(b, target, "pop");
    tail = b.sub(new_len, pop_idx, name="pop.tail");
    _aos_memmove(
        p,
        b,
        data,
        pop_idx,
        b.add(pop_idx, ir.Constant(i64, 1), name="pop.from"),
        tail,
        sz,
        "pop.sh"
    );
    b.store(new_len, len_ptr);
    popped = b.bitcast(shell8, elem_struct.as_pointer(), name="pop.val");
    p._mark_owned(popped);
    return popped;
}

impl NativeListEmitter._emit_aos_del_at(
    self: NativeListEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    del_idx: ir.Value,
    elem_struct: ir.Type
) -> ir.Value {
    p = ctx.pass_ref;
    b = get_builder(p);
    i8p = ir.IntType(8).as_pointer();
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    helpers = p.list_helpers[ctx.type_key];
    len_ptr = b.gep(
        target, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="delat.len.ptr"
    );
    cur_len = b.load(len_ptr, name="delat.len");
    new_len = b.sub(cur_len, ir.Constant(i64, 1), name="delat.newlen");
    _fields_fn = helpers.get("drop_fields");
    if _fields_fn is not None {
        elem_ptr = b.call(helpers["get"], [target, del_idx], name="delat.elem");
        b.call(_fields_fn, [b.bitcast(elem_ptr, i8p, name="delat.elem8")]);
    }
    sz = _aos_size_of(b, elem_struct, "delat");
    data = _aos_data_ptr(b, target, "delat");
    tail = b.sub(new_len, del_idx, name="delat.tail");
    _aos_memmove(
        p,
        b,
        data,
        del_idx,
        b.add(del_idx, ir.Constant(i64, 1), name="delat.from"),
        tail,
        sz,
        "delat.sh"
    );
    b.store(new_len, len_ptr);
    return ir.Constant(i64, 0);
}

impl NativeListEmitter._emit_aos_insert(
    self: NativeListEmitter,
    ctx: NativeEmitCtx,
    target: ir.Value,
    insert_idx: ir.Value,
    insert_val: ir.Value,
    elem_struct: ir.Type
) -> ir.Value {
    p = ctx.pass_ref;
    b = get_builder(p);
    i8p = ir.IntType(8).as_pointer();
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    helpers = p.list_helpers[ctx.type_key];
    b.call(helpers["push"], [target, insert_val]);
    len_ptr = b.gep(
        target, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="ins.len.ptr"
    );
    new_len = b.load(len_ptr, name="ins.newlen");
    last_idx = b.sub(new_len, ir.Constant(i64, 1), name="ins.last");
    sz = _aos_size_of(b, elem_struct, "ins");
    data = _aos_data_ptr(b, target, "ins");
    tail = b.sub(last_idx, insert_idx, name="ins.tail");
    _aos_memmove(
        p,
        b,
        data,
        b.add(insert_idx, ir.Constant(i64, 1), name="ins.to"),
        insert_idx,
        tail,
        sz,
        "ins.sh"
    );
    _memcpy = p._get_or_declare_extern("memcpy", i8p, [i8p, i8p, i64]);
    slot = b.gep(data, [insert_idx], name="ins.slot");
    b.call(
        _memcpy,
        [
            b.bitcast(slot, i8p, name="ins.slot8"),
            b.bitcast(insert_val, i8p, name="ins.src8"),
            sz
        ]
    );
    _free = p._get_or_declare_extern("free", ir.VoidType(), [i8p]);
    b.call(_free, [b.bitcast(insert_val, i8p, name="ins.shell8")]);
    return ir.Constant(i64, 0);
}

impl _emit_affix_match(
    p: NaIRGenPass,
    b: ir.IRBuilder,
    data: ir.Value,
    length: ir.Value,
    candidates: list[tuple[ir.Value, ir.Value]],
    bounds: list[ir.Value],
    suffix: bool
) -> ir.Value {
    i64 = ir.IntType(64);
    zero = ir.Constant(i64, 0);
    start = p._emit_wrap_clamp(
        b,
        bounds[0],
        length,
        zero,
        ir.Constant(i64, 0x7FFFFFFFFFFFFFFF),
        name="affix.lo"
    )
        if len(bounds) > 0
        else zero;
    end = p._emit_wrap_clamp(b, bounds[1], length, zero, length, name="affix.hi")
        if len(bounds) > 1
        else length;
    return b.and_(
        _emit_affix_window_match(p, b, data, start, end, candidates, suffix),
        b.icmp_signed("<=", start, end, name="affix.ordered"),
        name="affix.inregion"
    );
}

def _emit_affix_window_match(
    p: NaIRGenPass,
    b: ir.IRBuilder,
    data: ir.Value,
    start: ir.Value,
    end: ir.Value,
    candidates: list[tuple[ir.Value, ir.Value]],
    suffix: bool
) -> ir.Value;

impl _emit_set_add_missing(
    b2: ir.IRBuilder,
    ev: ir.Value,
    helpers: dict[str, any],
    probe: ir.Value,
    new_set: ir.Value,
    prefix: str
) {
    func = b2.basic_block.function;
    hit = b2.call(helpers["contains"], [probe, ev], name=f"{prefix}.in");
    add_bb = func.append_basic_block(name=f"{prefix}.add");
    skip_bb = func.append_basic_block(name=f"{prefix}.skip");
    b2.cbranch(hit, skip_bb, add_bb);
    b2.position_at_start(add_bb);
    b2.call(helpers["add"], [new_set, ev]);
    b2.branch(skip_bb);
    b2.position_at_start(skip_bb);
}

impl _sum_compensated_add(
    p: NaIRGenPass, acc: ir.Value, value: ir.Value
) -> tuple[ir.Value, ir.Value] {
    b = get_builder(p);
    total = b.fadd(acc, value, name="sum.add");
    acc_larger = b.fcmp_ordered(
        ">=", p._fp_fabs(acc), p._fp_fabs(value), name="sum.acc.larger"
    );
    lost = b.select(
        acc_larger,
        b.fadd(b.fsub(acc, total, name="sum.lost.acc"), value, name="sum.lost.a"),
        b.fadd(b.fsub(value, total, name="sum.lost.value"), acc, name="sum.lost.b"),
        name="sum.lost"
    );
    return (total, lost);
}

impl _sum_compensated_result(
    p: NaIRGenPass, acc: ir.Value, comp: ir.Value
) -> ir.Value {
    b = get_builder(p);
    usable = b.and_(
        b.fcmp_unordered(
            "!=", comp, ir.Constant(ir.DoubleType(), 0.0), name="sum.comp.nonzero"
        ),
        p._fp_isfinite(comp),
        name="sum.comp.usable"
    );
    return b.select(
        usable, b.fadd(acc, comp, name="sum.comp.add"), acc, name="sum.result"
    );
}

impl _sum_bytes(
    p: NaIRGenPass, data: ir.Value, count: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    b = get_builder(p);
    i64 = ir.IntType(64);
    f64 = ir.DoubleType();
    start = args[1] if len(args) == 2 else None;
    use_float = start is not None
        and isinstance(start.type, (ir.DoubleType, ir.FloatType));
    if start is not None and not use_float and not isinstance(start.type, ir.IntType) {
        return None;
    }
    acc_ty = f64 if use_float else i64;
    initial: ir.Value = ir.Constant(acc_ty, 0.0)
        if use_float
        else ir.Constant(acc_ty, 0);
    if start is not None {
        initial = _sum_operand(b, start, use_float);
    }
    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="sumb.loop");
    body_bb = func.append_basic_block(name="sumb.body");
    done_bb = func.append_basic_block(name="sumb.done");
    b.branch(loop_bb);
    b.position_at_start(loop_bb);
    idx = b.phi(i64, name="sumb.idx");
    acc = b.phi(acc_ty, name="sumb.acc");
    comp = b.phi(f64, name="sumb.comp") if use_float else None;
    idx.add_incoming(ir.Constant(i64, 0), entry_bb);
    acc.add_incoming(initial, entry_bb);
    if comp is not None {
        comp.add_incoming(ir.Constant(f64, 0.0), entry_bb);
    }
    at_end = b.icmp_unsigned(">=", idx, count, name="sumb.atend");
    b.cbranch(at_end, done_bb, body_bb);
    b.position_at_start(body_bb);
    byte = b.load(b.gep(data, [idx], name="sumb.at"), name="sumb.byte");
    value = _sum_operand(b, b.zext(byte, i64, name="sumb.wide"), use_float);
    new_acc: ir.Value;
    if comp is None {
        new_acc = b.add(acc, value, name="sumb.add");
    } else {
        (new_acc, lost) = _sum_compensated_add(p, acc, value);
        comp.add_incoming(b.fadd(comp, lost, name="sumb.comp.next"), b.basic_block);
    }
    next_idx = b.add(idx, ir.Constant(i64, 1), name="sumb.next");
    body_end = b.basic_block;
    idx.add_incoming(next_idx, body_end);
    acc.add_incoming(new_acc, body_end);
    b.branch(loop_bb);
    b.position_at_start(done_bb);
    if comp is not None {
        return _sum_compensated_result(p, acc, comp);
    }
    return acc;
}

impl _sum_operand(b: ir.IRBuilder, value: ir.Value, to_float: bool) -> ir.Value {
    i64 = ir.IntType(64);
    f64 = ir.DoubleType();
    if isinstance(value.type, ir.DoubleType) {
        return value;
    }
    if isinstance(value.type, ir.FloatType) {
        return b.fpext(value, f64, name="sum.fpext");
    }
    wide: ir.Value = value;
    if isinstance(value.type, ir.IntType) and value.type.width < 64 {
        wide = b.zext(value, i64, name="sum.zext")
            if value.type.width == 1
            else b.sext(value, i64, name="sum.sext");
    }
    if to_float {
        return b.sitofp(wide, f64, name="sum.itof");
    }
    return wide;
}

impl _emit_zeroed_bytes(p: NaIRGenPass, count: ir.Value) -> ir.Value {
    b = get_builder(p);
    i8p = ir.IntType(8).as_pointer();
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    n = p._coerce_type(count, i64);
    p._emit_runtime_raise(
        b.icmp_signed("<", n, ir.Constant(i64, 0), name="bytes.neg"),
        "ValueError",
        "negative count"
    );
    bv = p._bytes_alloc(n);
    memset_fn = p._get_or_declare_extern("memset", i8p, [i8p, i32, i64]);
    b.call(memset_fn, [p._bytes_data_ptr(bv), ir.Constant(i32, 0), n]);
    return bv;
}

impl _emit_bytes_from_int_list(
    p: NaIRGenPass, val: ir.Value, message: str, release_on_error: list[ir.Value]
) -> (ir.Value | None) {
    b = get_builder(p);
    i8 = ir.IntType(8);
    i64 = ir.IntType(64);
    for (lk, lhelpers) in p.list_helpers.items() {
        ltype = p.list_types.get(lk);
        if ltype is None or val.type != ltype.as_pointer() {
            continue;
        }
        elem_type = lhelpers["elem_type"];
        if not isinstance(elem_type, ir.IntType) or elem_type.width > 64 {
            return None;
        }
        list_len = b.call(lhelpers["len"], [val], name="bytes.len");
        bv: (ir.Value | None) = None;
        for phase in ("check", "copy") {
            if phase == "copy" {
                bv = p._bytes_alloc(list_len);
            }
            func = b.basic_block.function;
            entry_bb = b.basic_block;
            loop_bb = func.append_basic_block(name=f"bytes.{phase}.loop");
            body_bb = func.append_basic_block(name=f"bytes.{phase}.body");
            done_bb = func.append_basic_block(name=f"bytes.{phase}.done");
            b.branch(loop_bb);
            b.position_at_start(loop_bb);
            idx = b.phi(i64, name="bytes.idx");
            idx.add_incoming(ir.Constant(i64, 0), entry_bb);
            at_end = b.icmp_unsigned(">=", idx, list_len, name="bytes.end");
            b.cbranch(at_end, done_bb, body_bb);
            b.position_at_start(body_bb);
            elem = b.call(lhelpers["get"], [val, idx], name="bytes.elem");
            if phase == "check" {
                p._emit_runtime_raise(
                    b.icmp_unsigned(
                        ">",
                        p._coerce_type(elem, i64),
                        ir.Constant(i64, 255),
                        name="bytes.range"
                    ),
                    "ValueError",
                    message,
                    release_on_error=[val, *release_on_error]
                );
            } else {
                assert bv is not None , "the copy phase allocates the result";
                bp = b.gep(p._bytes_data_ptr(bv), [idx], name="bytes.bp");
                b.store(b.trunc(p._coerce_type(elem, i64), i8, name="bytes.trunc"), bp);
            }
            nidx = b.add(idx, ir.Constant(i64, 1), name="bytes.nidx");
            idx.add_incoming(nidx, b.basic_block);
            b.branch(loop_bb);
            b.position_at_start(done_bb);
        }
        return bv;
    }
    return None;
}


impl _aos_size_of(b: ir.IRBuilder, elem_struct: ir.Type, tag: str) -> ir.Value {
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    return b.ptrtoint(
        b.gep(
            ir.Constant(elem_struct.as_pointer(), None),
            [ir.Constant(i32, 1)],
            name=f"{tag}.szT.p"
        ),
        i64,
        name=f"{tag}.szT"
    );
}

impl _aos_data_ptr(b: ir.IRBuilder, target: ir.Value, tag: str) -> ir.Value {
    i32 = ir.IntType(32);
    return b.load(
        b.gep(target, [ir.Constant(i32, 0), ir.Constant(i32, 2)], name=f"{tag}.data.p"),
        name=f"{tag}.data"
    );
}

impl _aos_memmove(
    p: NaIRGenPass,
    b: ir.IRBuilder,
    data: ir.Value,
    dst_idx: ir.Value,
    src_idx: ir.Value,
    count: ir.Value,
    sz: ir.Value,
    tag: str
) {
    i8p = ir.IntType(8).as_pointer();
    i64 = ir.IntType(64);
    _memmove = p._get_or_declare_extern("memmove", i8p, [i8p, i8p, i64]);
    b.call(
        _memmove,
        [
            b.bitcast(
                b.gep(data, [dst_idx], name=f"{tag}.dst"), i8p, name=f"{tag}.dst8"
            ),
            b.bitcast(
                b.gep(data, [src_idx], name=f"{tag}.src"), i8p, name=f"{tag}.src8"
            ),
            b.mul(count, sz, name=f"{tag}.bytes")
        ]
    );
}

impl get_builder(p: NaIRGenPass) -> ir.IRBuilder {
    b = p.builder;
    assert b is not None , "Builder should be set in pass_ref";
    return b;
}

impl NativeListEmitter.emit_del_at(
    self: NativeListEmitter, ctx: NativeEmitCtx, target: ir.Value, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    helpers = p.list_helpers.get(ctx.type_key);
    if helpers is None {
        return None;
    }
    b = get_builder(p);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    del_idx = args[0];
    _aos_struct = p._aos_elem_struct(ctx.type_key);
    if _aos_struct is not None {
        return self._emit_aos_del_at(
            ctx, target, p._coerce_type(del_idx, i64), _aos_struct
        );
    }

    if p._elem_kind(helpers["elem_type"]) != "raw" and not p._nogc_headerless() {
        _da_elem = b.call(helpers["get"], [target, del_idx], name="delat_rel_elem");
        p._emit_elem_release(b, helpers["elem_type"], _da_elem);
    }
    len_ptr = b.gep(
        target, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="delat.len.ptr"
    );
    cur_len = b.load(len_ptr, name="delat.len");
    func = b.basic_block.function;
    entry_bb = b.basic_block;

    shift_start = b.add(del_idx, ir.Constant(i64, 1), name="delat.start");
    loop_bb = func.append_basic_block(name="delat.loop");
    body_bb = func.append_basic_block(name="delat.body");
    done_bb = func.append_basic_block(name="delat.done");
    b.branch(loop_bb);
    b.position_at_start(loop_bb);
    si = b.phi(i64, name="delat.si");
    si.add_incoming(shift_start, entry_bb);
    at_end = b.icmp_unsigned(">=", si, cur_len, name="delat.end");
    b.cbranch(at_end, done_bb, body_bb);
    b.position_at_start(body_bb);
    prev = b.sub(si, ir.Constant(i64, 1), name="delat.prev");
    if isinstance(helpers["elem_type"], ir.PointerType) {
        _sh_dpp = b.gep(
            target, [ir.Constant(i32, 0), ir.Constant(i32, 2)], name="sh_dpp"
        );
        _sh_da = b.load(_sh_dpp, name="sh_da");
        _sh_src = b.gep(_sh_da, [si], name="sh_src");
        _sh_val = b.load(_sh_src, name="sh_val");
        _sh_dst = b.gep(_sh_da, [prev], name="sh_dst");
        b.store(_sh_val, _sh_dst);
    } else {
        val = b.call(helpers["get"], [target, si], name="delat.val");
        b.call(helpers["set"], [target, prev, val]);
    }
    next_si = b.add(si, ir.Constant(i64, 1), name="delat.next");
    si.add_incoming(next_si, body_bb);
    b.branch(loop_bb);
    b.position_at_start(done_bb);
    new_len = b.sub(cur_len, ir.Constant(i64, 1), name="delat.newlen");
    b.store(new_len, len_ptr);
    return ir.Constant(i64, 0);
}

impl NativeBuiltinEmitter.emit_issubclass(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeBuiltinEmitter.emit_type(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    return None;
}

impl NativeBuiltinEmitter.emit_id(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    arg_val = args[0];
    p = ctx.pass_ref;
    b = get_builder(p);
    i64 = ir.IntType(64);
    if p._opt_ptr_payload_of(arg_val.type) is not None {
        arg_val = b.extract_value(arg_val, 1, name="id.opt");
    }
    if isinstance(arg_val.type, ir.PointerType) {
        return b.ptrtoint(arg_val, i64, name="id.ptr");
    }
    if isinstance(arg_val.type, ir.IntType) {
        return p._coerce_type(arg_val, i64);
    }
    if isinstance(arg_val.type, ir.DoubleType) {
        return b.bitcast(arg_val, i64, name="id.f64");
    }
    if isinstance(arg_val.type, ir.FloatType) {
        return b.zext(
            b.bitcast(arg_val, ir.IntType(32), name="id.f32"), i64, name="id.f32.w"
        );
    }
    return None;
}

impl NativeBuiltinEmitter.emit_hash(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    arg_val = args[0];
    p = ctx.pass_ref;
    b = get_builder(p);
    i64 = ir.IntType(64);

    if isinstance(arg_val.type, ir.IntType) {
        return p._coerce_type(arg_val, i64);
    }

    i8p = ir.IntType(8).as_pointer();
    if isinstance(arg_val.type, ir.PointerType) and arg_val.type == i8p {
        i8 = ir.IntType(8);
        func = b.basic_block.function;
        entry_bb = b.basic_block;
        loop_bb = func.append_basic_block(name="hash.loop");
        body_bb = func.append_basic_block(name="hash.body");
        done_bb = func.append_basic_block(name="hash.done");
        b.branch(loop_bb);
        b.position_at_start(loop_bb);
        h = b.phi(i64, name="hash.h");
        h.add_incoming(ir.Constant(i64, 5381), entry_bb);
        idx = b.phi(i64, name="hash.idx");
        idx.add_incoming(ir.Constant(i64, 0), entry_bb);
        cp = b.gep(arg_val, [idx], name="hash.cp");
        ch = b.load(cp, name="hash.ch");
        is_zero = b.icmp_unsigned("==", ch, ir.Constant(i8, 0), name="hash.end");
        b.cbranch(is_zero, done_bb, body_bb);
        b.position_at_start(body_bb);
        ch_ext = b.zext(ch, i64, name="hash.chext");
        h_shl5 = b.shl(h, ir.Constant(i64, 5), name="hash.shl5");
        h_plus_h = b.add(h_shl5, h, name="hash.mul33");
        h_next = b.add(h_plus_h, ch_ext, name="hash.next");
        next_idx = b.add(idx, ir.Constant(i64, 1), name="hash.nextidx");
        h.add_incoming(h_next, body_bb);
        idx.add_incoming(next_idx, body_bb);
        b.branch(loop_bb);
        b.position_at_start(done_bb);
        return h;
    }
    return None;
}

impl NativeBuiltinEmitter.emit_repr(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    arg_val = args[0];
    p = ctx.pass_ref;
    b = get_builder(p);
    i8p = ir.IntType(8).as_pointer();
    i64 = ir.IntType(64);
    if p._is_bytes_value(arg_val) {
        return p._mark_owned(p._emit_bytes_repr(arg_val));
    }
    if isinstance(arg_val.type, ir.IntType) and arg_val.type.width == 1 {
        _repr_flag = p._bool_text(b, arg_val, "repr.bool");
        if p._nogc_headerless() {
            return p._mark_owned(p._call_str_dup(b, _repr_flag, name="repr.bool.own"));
        }
        return _repr_flag;
    }
    if isinstance(arg_val.type, ir.IntType) {
        buf_ptr = b.call(p.rc_alloc_fn, [ir.Constant(i64, 64)], name="repr.buf");
        snprintf = p._get_or_declare_extern(
            "snprintf", ir.IntType(32), [i8p, i64, i8p], var_arg=True
        );
        fmt = p._get_snprintf_fmt("%ld");
        fmt_ptr = b.bitcast(fmt, i8p, name="repr.fmt.ptr");
        coerced = p._coerce_type(arg_val, i64);
        b.call(snprintf, [buf_ptr, ir.Constant(i64, 64), fmt_ptr, coerced]);
        return p._mark_owned(buf_ptr);
    }
    if isinstance(arg_val.type, ir.DoubleType) {
        return p._emit_float_repr(arg_val);
    }
    if isinstance(arg_val.type, ir.PointerType) and arg_val.type == i8p {
        str_repr = b.call(p._repr_str_fn(), [arg_val], name="repr.str");
        return p._mark_owned(str_repr);
    }
    if p?.jacval_type and arg_val.type == p.jacval_type {
        _jv_fn = p._repr_jacval_fn();
        if _jv_fn is not None {
            return p._mark_owned(b.call(_jv_fn, [arg_val], name="repr.jacval"));
        }
    }
    if isinstance(arg_val.type, (ir.PointerType, ir.LiteralStructType)) {
        cont_s = p._emit_container_repr(arg_val, ctx.type_key or None);
        if cont_s is not None {
            return cont_s;
        }
    }
    return None;
}

impl NativeBuiltinEmitter.emit_chr(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    i8 = ir.IntType(8);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    point = p._coerce_type(args[0], i64);
    b = get_builder(p);
    p._emit_runtime_raise(
        b.icmp_unsigned(">=", point, ir.Constant(i64, 1114112), name="chr.range"),
        "ValueError",
        "chr() arg not in range(0x110000)"
    );
    b = get_builder(p);
    func = b.basic_block.function;
    ascii_bb = func.append_basic_block("chr.ascii");
    wide_bb = func.append_basic_block("chr.wide");
    done_bb = func.append_basic_block("chr.done");
    b.cbranch(
        b.icmp_unsigned("<", point, ir.Constant(i64, 128), name="chr.is.ascii"),
        ascii_bb,
        wide_bb
    );
    b.position_at_end(ascii_bb);
    cached = b.bitcast(
        b.gep(
            p._get_char_cache_gv(),
            [ir.Constant(i32, 0), point, ir.Constant(i32, 2), ir.Constant(i32, 0)],
            name="chr.cached"
        ),
        i8.as_pointer(),
        name="chr.cached.str"
    );
    if p._nogc_headerless() {
        cached = p._call_str_dup(b, cached, name="chr.cached.own");
    }
    ascii_end = b.basic_block;
    b.branch(done_bb);
    b.position_at_end(wide_bb);
    p._set_rc_ctx("chr", "");
    buf = p._str_alloc(b, ir.Constant(i64, 5), name="chr.buf");
    p._clear_rc_ctx();
    width = b.select(
        b.icmp_unsigned("<", point, ir.Constant(i64, 2048), name="chr.two"),
        ir.Constant(i64, 2),
        b.select(
            b.icmp_unsigned("<", point, ir.Constant(i64, 65536), name="chr.three"),
            ir.Constant(i64, 3),
            ir.Constant(i64, 4),
            name="chr.width.wide"
        ),
        name="chr.width"
    );
    lead_prefix = b.select(
        b.icmp_unsigned("==", width, ir.Constant(i64, 2), name="chr.lead.two"),
        ir.Constant(i64, 192),
        b.select(
            b.icmp_unsigned("==", width, ir.Constant(i64, 3), name="chr.lead.three"),
            ir.Constant(i64, 224),
            ir.Constant(i64, 240),
            name="chr.lead.wide"
        ),
        name="chr.lead.prefix"
    );
    continuation = b.sub(width, ir.Constant(i64, 1), name="chr.cont");
    lead = b.or_(
        lead_prefix,
        b.lshr(
            point,
            b.mul(continuation, ir.Constant(i64, 6), name="chr.lead.shift"),
            name="chr.lead.bits"
        ),
        name="chr.lead"
    );
    b.store(b.trunc(lead, i8, name="chr.lead.byte"), buf);
    for offset in range(1, 4) {
        position = ir.Constant(i64, offset);
        shift = b.select(
            b.icmp_unsigned("<", position, width, name=f"chr.in.{offset}"),
            b.mul(
                b.sub(continuation, position, name=f"chr.rest.{offset}"),
                ir.Constant(i64, 6),
                name=f"chr.shift.{offset}"
            ),
            ir.Constant(i64, 0),
            name=f"chr.bits.{offset}"
        );
        payload = b.and_(
            b.lshr(point, shift, name=f"chr.part.{offset}"),
            ir.Constant(i64, 63),
            name=f"chr.low.{offset}"
        );
        b.store(
            b.trunc(
                b.or_(payload, ir.Constant(i64, 128), name=f"chr.byte.{offset}"),
                i8,
                name=f"chr.cont.{offset}"
            ),
            b.gep(buf, [position], name=f"chr.slot.{offset}")
        );
    }
    p._str_finish(b, buf, width);
    wide_end = b.basic_block;
    b.branch(done_bb);
    b.position_at_end(done_bb);
    result = b.phi(i8.as_pointer(), name="chr.result");
    result.add_incoming(cached, ascii_end);
    result.add_incoming(buf, wide_end);
    return p._mark_owned(result);
}

impl NativeBuiltinEmitter.emit_ord(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    text = b.bitcast(args[0], ir.IntType(8).as_pointer(), name="ord.text");
    return b.call(self.code_point_fn(p), [text], name="ord.val");
}

impl NativeBuiltinEmitter.code_point_fn(
    self: NativeBuiltinEmitter, p: NaIRGenPass
) -> ir.Function {
    name = "__jac_str_code_point";
    if name in p.llvm_module.globals {
        existing = p.llvm_module.globals[name];
        assert isinstance(existing, ir.Function);
        return existing;
    }
    i8 = ir.IntType(8);
    i64 = ir.IntType(64);
    fn = p._define_function(name, ir.FunctionType(i64, [i8.as_pointer()]));
    fn.linkage = "private";
    text = fn.args[0];
    head = ir.IRBuilder(fn.append_basic_block("entry"));
    lead = head.zext(head.load(text, name="lead.byte"), i64, name="lead");
    ascii_bb = fn.append_basic_block("ascii");
    wide_bb = fn.append_basic_block("wide");
    zero_lead = head.icmp_unsigned("==", lead, ir.Constant(i64, 0), name="lead.nul");
    follow = head.zext(
        head.load(
            head.gep(
                text,
                [
                    head.select(
                        zero_lead,
                        ir.Constant(i64, 0),
                        ir.Constant(i64, 1),
                        name="follow.at"
                    )
                ],
                name="follow.p"
            ),
            name="follow.byte"
        ),
        i64,
        name="follow"
    );
    head.cbranch(
        head.and_(
            head.icmp_unsigned("<", lead, ir.Constant(i64, 128), name="is.low"),
            head.icmp_unsigned(
                "!=",
                head.and_(follow, ir.Constant(i64, 0xC0), name="follow.top"),
                ir.Constant(i64, 0x80),
                name="follow.lead"
            ),
            name="is.ascii"
        ),
        ascii_bb,
        wide_bb
    );
    ir.IRBuilder(ascii_bb).ret(lead);
    wide = ir.IRBuilder(wide_bb);
    point = p._call_utf8_decode(
        wide, text, p._call_str_len(wide, text, name="text.len"), name="point"
    );
    wide.ret(
        wide.select(
            wide.icmp_signed("<", point, ir.Constant(i64, 0), name="malformed"),
            ir.Constant(i64, 0xFFFD),
            point,
            name="point.or.replacement"
        )
    );
    return fn;
}

impl NativeBuiltinEmitter.emit_hex(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    i8p = ir.IntType(8).as_pointer();
    i64 = ir.IntType(64);
    rc_alloc_fn = p.rc_alloc_fn;
    snprintf = p._get_or_declare_extern(
        "snprintf", ir.IntType(32), [i8p, i64, i8p], var_arg=True
    );
    buf = b.call(rc_alloc_fn, [ir.Constant(i64, 32)], name="hex.buf");

    arg_val = args[0];
    zero = ir.Constant(i64, 0);
    is_neg = b.icmp_signed("<", arg_val, zero, name="hex.neg");
    abs_val = b.sub(zero, arg_val, name="hex.abs");
    pos_val = b.select(is_neg, abs_val, arg_val, name="hex.pos");
    fmt_pos = p._get_snprintf_fmt("0x%lx");
    fmt_neg = p._get_snprintf_fmt("-0x%lx");
    fmt_pos_ptr = b.bitcast(fmt_pos, i8p, name="hex.fmt.pos");
    fmt_neg_ptr = b.bitcast(fmt_neg, i8p, name="hex.fmt.neg");
    fmt = b.select(is_neg, fmt_neg_ptr, fmt_pos_ptr, name="hex.fmt");
    b.call(snprintf, [buf, ir.Constant(i64, 32), fmt, pos_val], name="hex.snprintf");
    return buf;
}

impl NativeBuiltinEmitter.emit_oct(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    i8p = ir.IntType(8).as_pointer();
    i64 = ir.IntType(64);
    rc_alloc_fn = p.rc_alloc_fn;
    snprintf = p._get_or_declare_extern(
        "snprintf", ir.IntType(32), [i8p, i64, i8p], var_arg=True
    );
    buf = b.call(rc_alloc_fn, [ir.Constant(i64, 32)], name="oct.buf");
    arg_val = args[0];
    zero = ir.Constant(i64, 0);
    is_neg = b.icmp_signed("<", arg_val, zero, name="oct.neg");
    abs_val = b.sub(zero, arg_val, name="oct.abs");
    pos_val = b.select(is_neg, abs_val, arg_val, name="oct.pos");
    fmt_pos = p._get_snprintf_fmt("0o%lo");
    fmt_neg = p._get_snprintf_fmt("-0o%lo");
    fmt_pos_ptr = b.bitcast(fmt_pos, i8p, name="oct.fmt.pos");
    fmt_neg_ptr = b.bitcast(fmt_neg, i8p, name="oct.fmt.neg");
    fmt = b.select(is_neg, fmt_neg_ptr, fmt_pos_ptr, name="oct.fmt");
    b.call(snprintf, [buf, ir.Constant(i64, 32), fmt, pos_val], name="oct.snprintf");
    return buf;
}

impl NativeBuiltinEmitter.emit_bin(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    if not args {
        return None;
    }
    p = ctx.pass_ref;
    b = get_builder(p);
    i8 = ir.IntType(8);
    i8p = i8.as_pointer();
    i64 = ir.IntType(64);
    rc_alloc_fn = p.rc_alloc_fn;
    snprintf = p._get_or_declare_extern(
        "snprintf", ir.IntType(32), [i8p, i64, i8p], var_arg=True
    );

    buf = b.call(rc_alloc_fn, [ir.Constant(i64, 68)], name="bin.buf");
    arg_val = args[0];
    zero = ir.Constant(i64, 0);
    is_neg = b.icmp_signed("<", arg_val, zero, name="bin.neg");
    abs_val = b.sub(zero, arg_val, name="bin.abs");
    pos_val = b.select(is_neg, abs_val, arg_val, name="bin.pos");
    is_zero = b.icmp_signed("==", arg_val, zero, name="bin.iszero");
    func = b.basic_block.function;
    entry_bb = b.basic_block;
    zero_bb = func.append_basic_block(name="bin.zero");
    prefix_bb = func.append_basic_block(name="bin.prefix");
    loop_bb = func.append_basic_block(name="bin.loop");
    body_bb = func.append_basic_block(name="bin.body");
    reverse_bb = func.append_basic_block(name="bin.reverse");
    done_bb = func.append_basic_block(name="bin.done");
    b.cbranch(is_zero, zero_bb, prefix_bb);

    b.position_at_start(zero_bb);
    fmt_zero = p._get_snprintf_fmt("0b0");
    fmt_zero_ptr = b.bitcast(fmt_zero, i8p, name="bin.fmt.zero");
    b.call(snprintf, [buf, ir.Constant(i64, 68), fmt_zero_ptr], name="bin.zero.snp");
    b.branch(done_bb);

    b.position_at_start(prefix_bb);
    neg_ch = ir.Constant(i8, 45);
    zero_ch = ir.Constant(i8, 48);
    b_ch = ir.Constant(i8, 98);

    start_off_val = b.select(
        is_neg, ir.Constant(i64, 1), ir.Constant(i64, 0), name="bin.start"
    );
    neg_ptr = b.gep(buf, [ir.Constant(i64, 0)], name="bin.neg.ptr");
    b.store(b.select(is_neg, neg_ch, zero_ch, name="bin.first.ch"), neg_ptr);
    zero_ptr = b.gep(buf, [start_off_val], name="bin.zero.ptr");
    b.store(zero_ch, zero_ptr);
    b_off = b.add(start_off_val, ir.Constant(i64, 1), name="bin.b.off");
    b_ptr = b.gep(buf, [b_off], name="bin.b.ptr");
    b.store(b_ch, b_ptr);
    digit_start = b.add(b_off, ir.Constant(i64, 1), name="bin.digit.start");
    b.branch(loop_bb);

    b.position_at_start(loop_bb);
    val = b.phi(i64, name="bin.val");
    off = b.phi(i64, name="bin.off");
    val.add_incoming(pos_val, prefix_bb);
    off.add_incoming(digit_start, prefix_bb);
    is_done = b.icmp_unsigned("==", val, ir.Constant(i64, 0), name="bin.done.chk");
    b.cbranch(is_done, reverse_bb, body_bb);
    b.position_at_start(body_bb);
    bit = b.and_(val, ir.Constant(i64, 1), name="bin.bit");
    digit = b.trunc(
        b.add(bit, ir.Constant(i64, 48), name="bin.digit.val"), i8, name="bin.digit"
    );
    digit_ptr = b.gep(buf, [off], name="bin.digit.ptr");
    b.store(digit, digit_ptr);
    new_val = b.lshr(val, ir.Constant(i64, 1), name="bin.new.val");
    new_off = b.add(off, ir.Constant(i64, 1), name="bin.new.off");
    val.add_incoming(new_val, body_bb);
    off.add_incoming(new_off, body_bb);
    b.branch(loop_bb);

    b.position_at_start(reverse_bb);
    null_ptr = b.gep(buf, [off], name="bin.null.ptr");
    b.store(ir.Constant(i8, 0), null_ptr);

    rev_entry = b.basic_block;
    rev_loop = func.append_basic_block(name="bin.rev.loop");
    rev_body = func.append_basic_block(name="bin.rev.body");
    rev_done = func.append_basic_block(name="bin.rev.done");
    end_idx = b.sub(off, ir.Constant(i64, 1), name="bin.end.idx");
    b.branch(rev_loop);
    b.position_at_start(rev_loop);
    lo = b.phi(i64, name="bin.rev.lo");
    hi = b.phi(i64, name="bin.rev.hi");
    lo.add_incoming(digit_start, rev_entry);
    hi.add_incoming(end_idx, rev_entry);
    need_swap = b.icmp_signed("<", lo, hi, name="bin.rev.need");
    b.cbranch(need_swap, rev_body, rev_done);
    b.position_at_start(rev_body);
    lo_ptr = b.gep(buf, [lo], name="bin.rev.lo.ptr");
    hi_ptr = b.gep(buf, [hi], name="bin.rev.hi.ptr");
    lo_ch = b.load(lo_ptr, name="bin.rev.lo.ch");
    hi_ch = b.load(hi_ptr, name="bin.rev.hi.ch");
    b.store(hi_ch, lo_ptr);
    b.store(lo_ch, hi_ptr);
    next_lo = b.add(lo, ir.Constant(i64, 1), name="bin.rev.next.lo");
    next_hi = b.sub(hi, ir.Constant(i64, 1), name="bin.rev.next.hi");
    lo.add_incoming(next_lo, rev_body);
    hi.add_incoming(next_hi, rev_body);
    b.branch(rev_loop);
    b.position_at_start(rev_done);
    b.branch(done_bb);
    b.position_at_start(done_bb);
    return buf;
}

impl NativeBuiltinEmitter.emit_pow(
    self: NativeBuiltinEmitter, ctx: NativeEmitCtx, args: list[ir.Value]
) -> (ir.Value | None) {
    if len(args) < 2 {
        return None;
    }
    p = ctx.pass_ref;
    base = args[0];
    exp = args[1];
    if len(args) >= 3
        and isinstance(base.type, ir.IntType)
        and isinstance(exp.type, ir.IntType)
        and isinstance(args[2].type, ir.IntType) {
        return self.emit_pow_mod(ctx, base, exp, args[2]);
    }
    exp_node: Expr | None = None;
    if len(ctx.arg_nodes) >= 2 {
        exponent = ctx.arg_nodes[1];
        if isinstance(exponent, Expr) {
            exp_node = exponent;
        }
    }
    return p._codegen_pow(base, exp, exp_node);
}

impl NativeBuiltinEmitter.emit_pow_mod(
    self: NativeBuiltinEmitter,
    ctx: NativeEmitCtx,
    base: ir.Value,
    exp: ir.Value,
    mod: ir.Value
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    b = get_builder(p);
    i64 = ir.IntType(64);
    one = ir.Constant(i64, 1);
    zero = ir.Constant(i64, 0);
    base64 = p._coerce_type(base, i64);
    exp64 = p._coerce_type(exp, i64);
    mod64 = p._coerce_type(mod, i64);
    mod_is_zero = b.icmp_signed("==", mod64, zero, name="powm.mod.zero");
    p._emit_runtime_raise(mod_is_zero, "ValueError", "pow() 3rd argument cannot be 0");
    base0 = b.srem(base64, mod64, name="powm.base0");
    func = b.basic_block.function;
    entry_bb = b.basic_block;
    loop_bb = func.append_basic_block(name="powm.loop");
    body_bb = func.append_basic_block(name="powm.body");
    odd_bb = func.append_basic_block(name="powm.odd");
    even_bb = func.append_basic_block(name="powm.even");
    done_bb = func.append_basic_block(name="powm.done");
    b.branch(loop_bb);
    b.position_at_start(loop_bb);
    acc = b.phi(i64, name="powm.acc");
    cur = b.phi(i64, name="powm.cur");
    left = b.phi(i64, name="powm.left");
    acc.add_incoming(one, entry_bb);
    cur.add_incoming(base0, entry_bb);
    left.add_incoming(exp64, entry_bb);
    alive = b.icmp_signed(">", left, zero, name="powm.alive");
    b.cbranch(alive, body_bb, done_bb);
    b.position_at_start(body_bb);
    bit = b.and_(left, one, name="powm.bit");
    is_odd = b.icmp_signed("==", bit, one, name="powm.isodd");
    b.cbranch(is_odd, odd_bb, even_bb);
    b.position_at_start(odd_bb);
    acc_mul = b.mul(acc, cur, name="powm.acc.mul");
    acc_new = b.srem(acc_mul, mod64, name="powm.acc.new");
    b.branch(even_bb);
    b.position_at_start(even_bb);
    acc_next = b.phi(i64, name="powm.acc.next");
    acc_next.add_incoming(acc, body_bb);
    acc_next.add_incoming(acc_new, odd_bb);
    cur_sq = b.mul(cur, cur, name="powm.cur.sq");
    cur_next = b.srem(cur_sq, mod64, name="powm.cur.next");
    left_next = b.ashr(left, one, name="powm.left.next");
    acc.add_incoming(acc_next, even_bb);
    cur.add_incoming(cur_next, even_bb);
    left.add_incoming(left_next, even_bb);
    b.branch(loop_bb);
    b.position_at_start(done_bb);

    fixed = b.add(acc, mod64, name="powm.fix");
    fixed = b.srem(fixed, mod64, name="powm.fix.rem");
    return fixed;
}

impl _str_cp_region(
    p: NaIRGenPass, b: ir.IRBuilder, target: ir.Value, bounds: list[ir.Value]
) -> tuple[ir.Value, ir.Value, ir.Value, ir.Value, ir.Value, ir.Value, ir.Value] {
    i64 = ir.IntType(64);
    zero = ir.Constant(i64, 0);
    blen = p._call_str_len(b, target, name="rg.blen");
    ascii = p._call_str_isascii(b, target, target, blen, name="rg.isa");
    cplen = p._call_utf8_cplen(b, target, blen, ascii, name="rg.cplen", base=target);
    lo = p._emit_wrap_clamp(
        b, bounds[0], cplen, zero, ir.Constant(i64, 0x7FFFFFFFFFFFFFFF), name="rg.lo"
    )
        if len(bounds) > 0
        else zero;
    hi = p._emit_wrap_clamp(b, bounds[1], cplen, zero, cplen, name="rg.hi")
        if len(bounds) > 1
        else cplen;
    inverted = b.icmp_signed(">", lo, hi, name="rg.inv");
    lo_safe = b.select(inverted, hi, lo, name="rg.lo.safe");
    lo_off = p._call_utf8_cp_off(
        b, target, blen, lo_safe, ascii, name="rg.lo.off", base=target
    );
    hi_off = p._call_utf8_cp_off(
        b, target, blen, hi, ascii, name="rg.hi.off", base=target
    );
    return (blen, ascii, lo, hi, lo_off, hi_off, inverted);
}

impl _emit_str_search(
    p: NaIRGenPass, target: ir.Value, args: list[ir.Value], mode: str, missing: str = ""
) -> (ir.Value | None) {
    i8p = ir.IntType(8).as_pointer();
    i64 = ir.IntType(64);
    modes = {"find": 0, "rfind": 1, "count": 2};
    if not args or len(args) > 3 or mode not in modes or args[0].type != i8p {
        return None;
    }
    for bound in args[1:] {
        if not isinstance(bound.type, ir.IntType) {
            return None;
        }
    }
    b = get_builder(p);
    zero = ir.Constant(i64, 0);
    minus_one = ir.Constant(i64, -1);
    (blen, ascii, lo_cp, hi_cp, lo_off, hi_off, inverted) = _str_cp_region(
        p, b, target, args[1:]
    );

    start = b.select(
        inverted,
        b.add(hi_off, ir.Constant(i64, 1), name="ss.past"),
        lo_off,
        name="ss.start"
    );
    sub_len = p._call_str_len(b, args[0], name="ss.sub.len");
    found = b.call(
        p._bytes_search_fn(),
        [
            target,
            blen,
            args[0],
            sub_len,
            zero,
            start,
            hi_off,
            ir.Constant(i64, modes[mode])
        ],
        name=f"ss.{mode}"
    );
    if mode == "count" {
        slots = b.add(
            b.sub(hi_cp, lo_cp, name="ss.span"), ir.Constant(i64, 1), name="ss.slots"
        );
        empty = b.and_(
            b.icmp_unsigned("==", sub_len, zero, name="ss.empty"),
            b.not_(inverted, name="ss.ninv"),
            name="ss.empty.ok"
        );
        return b.select(empty, slots, found, name="ss.count");
    }
    hit = b.icmp_signed(">=", found, zero, name="ss.hit");
    cp_pos = p._call_utf8_cp_count(
        b,
        target,
        blen,
        b.select(hit, found, zero, name="ss.safe"),
        ascii,
        name="ss.cppos",
        base=target
    );
    if missing {
        p._emit_runtime_raise(b.not_(hit, name="ss.miss"), "ValueError", missing);
    }
    return b.select(hit, cp_pos, minus_one, name="ss.result");
}


impl _emit_affix_window_match(
    p: NaIRGenPass,
    b: ir.IRBuilder,
    data: ir.Value,
    start: ir.Value,
    end: ir.Value,
    candidates: list[tuple[ir.Value, ir.Value]],
    suffix: bool
) -> ir.Value {
    i8p = ir.IntType(8).as_pointer();
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    available = b.sub(end, start, name="affix.avail");
    fn = b.basic_block.function;
    match_bb = fn.append_basic_block("affix.match");
    miss = fn.append_basic_block("affix.miss");
    done = fn.append_basic_block("affix.done");
    memcmp = p._get_or_declare_extern("memcmp", i32, [i8p, i8p, i64]);
    for (candidate, size) in candidates {
        compare = fn.append_basic_block("affix.compare");
        next_candidate = fn.append_basic_block("affix.next");
        b.cbranch(b.icmp_signed("<=", size, available), compare, next_candidate);
        b.position_at_end(compare);
        offset = b.sub(end, size) if suffix else start;
        window = b.gep(data, [offset], name="affix.data");
        compared = b.call(memcmp, [window, candidate, size]);
        b.cbranch(
            b.icmp_signed("==", compared, ir.Constant(i32, 0)), match_bb, next_candidate
        );
        b.position_at_end(next_candidate);
    }
    b.branch(miss);
    b.position_at_end(match_bb);
    b.branch(done);
    b.position_at_end(miss);
    b.branch(done);
    b.position_at_end(done);
    result = b.phi(ir.IntType(1), name="affix.result");
    result.add_incoming(ir.Constant(ir.IntType(1), 1), match_bb);
    result.add_incoming(ir.Constant(ir.IntType(1), 0), miss);
    return result;
}

impl _emit_bytes_drained(
    emitter: NativeBuiltinEmitter,
    ctx: NativeEmitCtx,
    args: list[ir.Value],
    message: str,
    release_on_error: list[ir.Value]
) -> (ir.Value | None) {
    p = ctx.pass_ref;
    drained = emitter.emit_list(ctx, args);
    if drained is None {
        return None;
    }
    p._mark_owned(drained);
    made = _emit_bytes_from_int_list(p, drained, message, [*release_on_error, *args]);
    if made is None {
        return None;
    }
    p._release_owned_args([drained]);
    return made;
}
