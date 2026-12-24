import os;

impl NaIRGenPass._codegen_expr(nd: (uni.UniNode | None)) -> (ir.Value | None) {
    if nd is None {
        return None;
    }
    if self._bound_expr_node is not None and nd is self._bound_expr_node {
        return self._bound_expr_value;
    }
    _jac_loc: str = f"{os.path.basename(self.module.loc.mod_path)}:{nd.loc.first_line
        if nd.loc
        else 0}";
    _folded = self._ct_fold(nd);
    if _folded is not None {
        return _folded;
    }
    if isinstance(nd, uni.Int) {
        _bits = uni.int_literal_i64(nd.value);
        if _bits is None {
            _shape = self._scalar_shape_named(self._literal_destination(nd));
            if _shape is not None and _shape.is_float {
                _wide = ir.Constant(ir.DoubleType(), uni.int_literal_float(nd.value));
                return self._lower_coercion(nd, _wide)
                    if nd.coerce_to is not None
                    else _wide;
            }
            if _shape is not None and not _shape.signed and _shape.width >= 64 {
                _bits = uni.int_literal_u64_bits(nd.value);
            }
        }
        if _bits is None {
            self.emit(
                E5092,
                node_override=nd,
                kind="integer literal",
                name=nd.value,
                help_text="A native int is 64 bits and this literal does not fit one. Annotate it as u64 if it is an unsigned 64-bit value; any wider integer runs in the server codespace, where ints are unbounded."
            );
            return None;
        }
        _lit = ir.Constant(ir.IntType(64), _bits);
        return self._lower_coercion(nd, _lit) if nd.coerce_to is not None else _lit;
    }
    if isinstance(nd, uni.Float) {
        _flit = ir.Constant(ir.DoubleType(), float(nd.value));
        return self._lower_coercion(nd, _flit) if nd.coerce_to is not None else _flit;
    }
    if isinstance(nd, uni.Bool) {
        val = 1 if nd.value.lower() in ("true", "1") else 0;
        _blit = ir.Constant(ir.IntType(1), val);
        return self._lower_coercion(nd, _blit) if nd.coerce_to is not None else _blit;
    }
    if isinstance(nd, uni.Null) {
        return ir.Constant(ir.IntType(8).as_pointer(), None);
    }
    if isinstance(nd, uni.Ellipsis) {
        _ell = self._ellipsis_jacval();
        if _ell is not None {
            return _ell;
        }
    }

    if isinstance(nd, uni.CfgExpr) {
        return self._codegen_expr(nd.expr);
    }
    _result: (ir.Value | None) = None;
    if isinstance(nd, uni.Name) {
        _result = self._codegen_name(nd);
    } elif isinstance(nd, uni.BinaryExpr) {
        _result = self._codegen_binary(nd);
    } elif isinstance(nd, uni.CompareExpr) {
        _result = self._codegen_compare(nd);
    } elif isinstance(nd, uni.UnaryExpr) {
        _result = self._codegen_unary(nd);
    } elif isinstance(nd, uni.FuncCall) {
        _result = self._codegen_call(nd);
    } elif isinstance(nd, uni.AtomTrailer) {
        _result = self._codegen_atom_trailer(nd);
    } elif isinstance(nd, uni.BoolExpr) {
        _result = self._codegen_bool_expr(nd);
    } elif isinstance(nd, uni.IfElseExpr) {
        _result = self._codegen_if_else_expr(nd);
    } elif isinstance(nd, uni.MultiString) {
        _result = self._codegen_multistring(nd);
    } elif isinstance(nd, uni.String) {
        _result = self._codegen_string(nd);
    } elif isinstance(nd, uni.FString) {
        _result = self._codegen_fstring(nd);
    } elif isinstance(nd, uni.ListVal) {
        _result = self._codegen_list_val(nd);
    } elif isinstance(nd, uni.DictCompr) {
        _result = self._codegen_dict_compr(nd);
    } elif isinstance(nd, uni.SetCompr) {
        _result = self._codegen_set_compr(nd);
    } elif isinstance(nd, uni.ListCompr) {
        _result = self._codegen_list_compr(nd);
    } elif isinstance(nd, uni.TupleVal) {
        _result = self._codegen_tuple_val(nd);
    } elif isinstance(nd, uni.DictVal) {
        _result = self._codegen_dict_val(nd);
    } elif isinstance(nd, uni.SetVal) {
        _result = self._codegen_set_val(nd);
    } elif isinstance(nd, uni.AtomUnit) {
        _result = self._codegen_expr(nd.value);
    } elif isinstance(nd, uni.CastExpr) {
        _result = self._codegen_expr(nd.value);
    } elif isinstance(nd, uni.LambdaExpr) {
        _result = self._codegen_lambda(nd);
    } elif isinstance(nd, uni.YieldExpr) {
        _result = self._codegen_yield(nd);
    } elif isinstance(nd, uni.AwaitExpr) {
        _result = self._codegen_expr(nd.target);
    } elif isinstance(nd, uni.ConcurrentExpr) {
        _result = self._try_flow_future(nd);
        if _result is None {
            _result = self._codegen_expr(nd.target);
        }
    } elif isinstance(nd, uni.EdgeRefTrailer) {
        _result = self._codegen_edge_ref_trailer(nd);
    } elif (
        isinstance(nd, uni.Slice)
        or isinstance(nd, uni.IndexSlice)
        or isinstance(nd, uni.KVPair)
        or isinstance(nd, uni.KWPair)
        or isinstance(nd, uni.InnerCompr)
        or isinstance(nd, uni.FormattedValue)
    ) {} else {
        self.emit(E5092, node_override=nd, kind="expression", name=type(nd).__name__);
    }

    if _result is not None and isinstance(nd, uni.Expr) and nd.coerce_to is not None {
        _result = self._lower_coercion(nd, _result);
    }
    if _result is not None {
        _result.jac_loc = _jac_loc;
        if isinstance(_result.type, ir.IntType)
            and 1 < _result.type.width < 64
            and self._is_signed_sized_node(nd) {
            _result.jac_signed = True;
        }

        if self?.jacval_type
            and _result.type == self.jacval_type
            and isinstance(nd, uni.Expr)
            and nd.type is not None {
            _jv_want = self._lower_type(nd.type);
            if _jv_want is not None and self._opt_payload_of(_jv_want) is not None {
                _result = self._coerce_type(_result, _jv_want);
                _result.jac_loc = _jac_loc;
            }
        }

        if isinstance(nd, uni.Expr)
            and (
                self._elem_kind(_result.type) != "raw"
                or self._opt_payload_of(_result.type) is not None
            ) {
            import from jaclang.compiler.passes.rc_facts_pass {
                call_borrows_receiver,
                Ownership,
                result_ownership
            }
            if result_ownership(nd) == Ownership.OWNED
                and not (
                    self._nogc_headerless()
                    and isinstance(nd, uni.FuncCall)
                    and call_borrows_receiver(nd)
                ) {
                self._mark_owned(_result);
            }
        }

        _narrowed = self._apply_flow_narrowing(nd, _result);
        if _narrowed is not _result {
            if self._is_owned(_result) {
                self._mark_owned(_narrowed);
            }
            _narrowed.jac_loc = _jac_loc;
            _result = _narrowed;
        }
    }
    return _result;
}

impl NaIRGenPass._codegen_required(nd: (uni.UniNode | None)) -> (ir.Value | None) {
    if nd is None {
        return None;
    }
    _errs_before = len(self.ctx.errors_had);
    val = self._codegen_expr(nd);
    if val is None
        and len(self.ctx.errors_had) == _errs_before
        and not self._reads_unlowered_local(nd) {
        self.emit(E5092, node_override=nd, kind="expression", name=type(nd).__name__);
    }
    return val;
}

impl NaIRGenPass._current_fn_key -> (str | None) {
    _bb = self._builder.block if self._builder is not None else None;
    _fn = _bb.parent if _bb is not None else None;
    return _fn.name if _fn is not None else None;
}

impl NaIRGenPass._mark_targets_unlowered(targets: list[uni.UniNode]) -> None {
    pending = list(targets);
    while pending {
        target = pending.pop();
        if isinstance(target, uni.Name) {
            self._mark_local_unlowered(target.value);
        } elif isinstance(target, (uni.TupleVal, uni.ListVal)) {
            pending.extend(target.values or []);
        } elif isinstance(target, uni.UnaryExpr) {
            pending.append(target.operand);
        }
    }
}

impl NaIRGenPass._mark_local_unlowered(name: str) -> None {
    _key = self._current_fn_key();
    if _key is None {
        return;
    }
    _names = self._unlowered_locals.get(_key);
    if _names is None {
        _names = set();
        self._unlowered_locals[_key] = _names;
    }
    _names.add(name);
}

impl NaIRGenPass._reads_unlowered_local(nd: uni.UniNode) -> bool {
    if not self._unlowered_locals {
        return False;
    }
    _key = self._current_fn_key();
    _names = self._unlowered_locals.get(_key) if _key is not None else None;
    if not _names {
        return False;
    }
    _reads = [nd] if isinstance(nd, uni.Name) else nd.get_all_sub_nodes(uni.Name);
    for _sub in _reads {
        if _sub.value in _names
            and _sub.value not in self.local_vars
            and not self.scope.binds_function(_sub.value)
            and _sub.value not in self.global_vars {
            return True;
        }
    }
    return False;
}

impl NaIRGenPass._codegen_yield(nd: uni.YieldExpr) -> (ir.Value | None) {
    gc = self._gen_ctx;
    i64 = ir.IntType(64);
    if gc is None or self.builder.function is not gc.resume_fn {
        self.emit(
            E5092,
            node_override=nd,
            kind="expression",
            name="YieldExpr",
            help_text="yield lowers natively only directly inside a generator function (declared `-> Iterator[T]`); it is not supported in lambdas, nested functions, or non-generator bodies."
        );
        return None;
    }
    if nd.with_from {
        return self._codegen_yield_from(nd);
    }
    v: ir.Value | None;
    if nd.expr is None {
        elem_t = gc.elem_type;
        if isinstance(elem_t, ir.PointerType) {
            v = ir.Constant(elem_t, None);
        } elif isinstance(elem_t, (ir.IntType, ir.DoubleType, ir.FloatType)) {
            v = ir.Constant(elem_t, 0);
        } else {
            self.emit(
                E5092,
                node_override=nd,
                kind="expression",
                name="bare yield",
                help_text="A bare `yield` suspends with the element type's unit value; this element type has no native unit carrier."
            );
            return None;
        }
        self._emit_yield_suspend(v);
        return ir.Constant(i64, 0);
    }
    v = self._codegen_expr(nd.expr);
    if v is None {
        return None;
    }
    self._emit_yield_suspend(self._coerce_type(v, gc.elem_type));
    return ir.Constant(i64, 0);
}

impl NaIRGenPass._emit_yield_suspend(v: ir.Value) -> None {
    gc = self._gen_ctx;
    assert gc is not None;
    assert self.builder.function is gc.resume_fn;
    i1 = ir.IntType(1);
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    i8p = ir.IntType(8).as_pointer();
    out_typed = self.builder.bitcast(
        gc.out_i8, gc.elem_type.as_pointer(), name="yield.out"
    );
    self.builder.store(v, out_typed);
    for _entry in self._gen_try_stack {
        self._emit_exc_pop(self.builder);
    }
    k = len(gc.resume_blocks) + 1;
    ip_slot = self.builder.bitcast(gc.frame_i8, i64.as_pointer(), name="yield.ip");
    self.builder.store(ir.Constant(i64, k), ip_slot);
    self.builder.ret(ir.Constant(i1, 1));

    rbb = gc.resume_fn.append_basic_block(f"resume{k}");
    gc.resume_blocks.append(rbb);
    self.builder.position_at_end(rbb);
    for _entry in self._gen_try_stack {
        exc_state = _entry.state;
        self._emit_exc_push(self.builder, exc_state);
        if _entry.depth is not None {
            self.builder.store(self._region_depth(), _entry.depth);
        }
        env_ptr = self.builder.gep(
            exc_state, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name=f"rearm.env.{k}"
        );
        env_i8p = self.builder.bitcast(env_ptr, i8p, name=f"rearm.envp.{k}");
        sj = self._emit_exc_arm(self.builder, env_i8p, f"rearm.sj.{k}");
        is_exc = self.builder.icmp_signed(
            "!=", sj, ir.Constant(i32, 0), name=f"rearm.isexc.{k}"
        );
        cont_bb = gc.resume_fn.append_basic_block(f"resume{k}.armed");
        self.builder.cbranch(is_exc, _entry.dispatch, cont_bb);
        self.builder.position_at_end(cont_bb);
    }
    self._emit_gen_pending_raise();
}

impl NaIRGenPass._emit_gen_pending_raise -> None {
    gc = self._gen_ctx;
    if gc is None
        or self.builder.function is not gc.resume_fn
        or self._slot_lowering_active() {
        return;
    }
    if self._exc_raise_fn is None {
        self._declare_exception_runtime();
    }
    b = self.builder;
    i8p = ir.IntType(8).as_pointer();
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    def _field(off: int, ty: ir.Type, label: str) -> ir.Value {
        return b.bitcast(
            b.gep(
                gc.frame_i8, [ir.Constant(i64, off)], name=f"gen.pending.{label}.raw"
            ),
            ty.as_pointer(),
            name=f"gen.pending.{label}"
        );
    }
    flag_p = _field(GEN_PENDING_FLAG_OFF, i64, "flag");
    raise_bb = gc.resume_fn.append_basic_block("gen.throw");
    cont_bb = gc.resume_fn.append_basic_block("gen.resume");
    b.cbranch(
        b.icmp_unsigned(
            "!=",
            b.load(flag_p, name="gen.pending"),
            ir.Constant(i64, 0),
            name="gen.thrown"
        ),
        raise_bb,
        cont_bb
    );
    b.position_at_end(raise_bb);
    b.store(ir.Constant(i64, 0), flag_p);
    b.store(ir.Constant(i64, -1), b.bitcast(gc.frame_i8, i64.as_pointer()));
    _type = b.trunc(
        b.load(_field(GEN_PENDING_TYPE_OFF, i64, "type")), i32, name="gen.throw.type"
    );
    _obj = b.load(_field(GEN_PENDING_OBJ_OFF, i8p, "obj"), name="gen.throw.obj");
    _msg = b.load(_field(GEN_PENDING_MSG_OFF, i8p, "msg"), name="gen.throw.msg");
    b.call(self._exc_raise_fn, [_obj, _type, _msg]);
    b.unreachable();
    b.position_at_end(cont_bb);
}

impl NaIRGenPass._codegen_yield_from(nd: uni.YieldExpr) -> (ir.Value | None) {
    gc = self._gen_ctx;
    assert gc is not None;
    assert self.builder.function is gc.resume_fn;
    i64 = ir.IntType(64);
    i8p = ir.IntType(8).as_pointer();
    _errs0 = len(self.ctx.errors_had);
    built = self._build_iter_from_expr(nd.expr) if nd.expr is not None else None;
    if built is None {
        if len(self.ctx.errors_had) == _errs0 {
            self.emit(
                E5092,
                node_override=nd,
                kind="expression",
                name="yield from",
                help_text="The inner iterable of `yield from` could not lower natively; supported sources are generators, iterator values, lists, dicts, sets, strings, ranges, and the lazy adapters."
            );
        }
        return None;
    }
    (iter_val, _elem_name, elem_type) = built;

    it_spill = self._entry_alloca(iter_val.type, "yf.it");
    self.builder.store(iter_val, it_spill);
    _elem_is_ptr = isinstance(elem_type, ir.PointerType);
    elem_slot = self._entry_alloca(i64 if _elem_is_ptr else elem_type, "yf.elem");

    func = gc.resume_fn;
    cond_bb = func.append_basic_block("yf.cond");
    body_bb = func.append_basic_block("yf.body");
    end_bb = func.append_basic_block("yf.end");
    self.builder.branch(cond_bb);

    self.builder.position_at_end(cond_bb);
    it_cur = self.builder.load(it_spill, name="yf.it.cur");
    out_i8 = self.builder.bitcast(elem_slot, i8p, name="yf.out");
    got = self._emit_iter_advance(self.builder, it_cur, out_i8);
    self.builder.cbranch(got, body_bb, end_bb);

    self.builder.position_at_end(body_bb);
    v = self.builder.load(elem_slot, name="yf.v");
    if _elem_is_ptr {
        v = self.builder.inttoptr(v, elem_type, name="yf.v.ptr");
    }
    self._emit_yield_suspend(self._coerce_type(v, gc.elem_type));
    self.builder.branch(cond_bb);

    self.builder.position_at_end(end_bb);
    it_end = self.builder.load(it_spill, name="yf.it.end");
    self._emit_rc_release_simple(it_end, op="yf_end", loc="yield_from");
    self.builder.store(ir.Constant(it_end.type, None), it_spill);
    return ir.Constant(i64, 0);
}

impl NaIRGenPass._codegen_lambda(nd: uni.LambdaExpr) -> (ir.Value | None) {
    sig = nd.signature;
    param_types: list[ir.Type] = [];
    param_names: list[str] = [];
    if sig is not None and sig.params {
        for p in sig.params {
            p_name = p.name.value if p?.name and p.name else f"arg{len(param_names)}";

            p_type = self._resolve_jac_type(p);
            param_types.append(p_type);
            param_names.append(p_name);
        }
    }
    ret_type: ir.Type = ir.IntType(64);
    if isinstance(nd.type, SemanticFunctionType) and nd.type.return_type is not None {
        inferred = self._lower_type(nd.type.return_type);
        if inferred is not None {
            ret_type = self._byvalue_ret_type(inferred);
        }
    }
    if sig is not None and sig.return_type is not None {
        ret_type = self._byvalue_ret_type(self._resolve_jac_type(sig.return_type));
    }

    captures: list[tuple[str, ir.Value, ir.Type]] = [];
    free_var_names: list[str] = [];
    for cap_sym in nd.captures {
        if cap_sym.sym_name not in free_var_names {
            free_var_names.append(cap_sym.sym_name);
        }
    }
    for fv_name in free_var_names {
        if fv_name in self.local_vars {
            alloca = self.local_vars[fv_name];
            val = self.builder.load(alloca, name=f"cap.{fv_name}");
            captures.append((fv_name, val, val.type));
        }
    }

    all_param_types = list(param_types);
    all_param_names = list(param_names);
    for (cap_name, _cap_val, cap_type) in captures {
        all_param_types.append(cap_type);
        all_param_names.append(cap_name);
    }

    self._str_count += 1;
    anon_name = f"__jac_lambda_{self._str_count}";
    fn_type = ir.FunctionType(ret_type, all_param_types);
    anon_fn = ir.Function(self.llvm_module, fn_type, name=anon_name);
    anon_fn.linkage = "private";
    self._fresh_fn_values.add(anon_name);
    self._fn_def_nodes[anon_name] = nd;
    self._register_pass_links(nd, anon_fn);
    for (i, arg) in enumerate(anon_fn.args) {
        if i < len(all_param_names) {
            arg.name = all_param_names[i];
        }
    }

    state = self._enter_function(anon_fn);
    try {
        for (i, arg) in enumerate(anon_fn.args) {
            alloca = self._entry_alloca(arg.type, all_param_names[i]);
            self.builder.store(arg, alloca);
            self.local_vars[all_param_names[i]] = alloca;
            self.param_vars.add(all_param_names[i]);
        }

        body = nd.body;
        _lam_errs0 = len(self.ctx.errors_had);
        tail = body if isinstance(body, uni.Expr) else nd.tail_return_expr();
        if tail is None {
            if not isinstance(body, uni.Expr) {
                self._codegen_body(body);
            }
        } else {
            body_value = self._codegen_expr(tail);
            if isinstance(ret_type, ir.VoidType) {
                self.builder.ret_void();
            } elif body_value is not None {
                self.builder.ret(self._coerce_type(body_value, ret_type));
            } else {
                if len(self.ctx.errors_had) == _lam_errs0 {
                    self.emit(
                        E5092,
                        node_override=nd,
                        kind="expression",
                        name="lambda body",
                        help_text="An expression in this lambda body could not lower natively; an unresolvable name here usually means the lambda reads a variable its enclosing frame cannot expose (e.g. a module-entry local)."
                    );
                }
                self.builder.ret(self._zero_const(ret_type));
            }
        }

        for bb in anon_fn.basic_blocks {
            if not bb.is_terminated {
                term_builder = ir.IRBuilder(bb);
                if ret_type == ir.VoidType() {
                    term_builder.ret_void();
                } else {
                    term_builder.ret(self._zero_const(ret_type));
                }
            }
        }
    } finally {
        self._leave_function(state);
    }

    if captures {
        _all_cells = True;
        _rebinds = self.closure_rebinds.get(anon_fn.name, set());
        for (cap_name, _cap_val, _cap_type) in captures {
            if cap_name not in self.closure_cell_handles and cap_name not in _rebinds {
                _all_cells = False;
                break;
            }
        }
        if _all_cells {
            cap_info: list[tuple[str, str, ir.Type]] = [];
            for (cap_name, _cap_val, cap_type) in captures {
                cap_info.append((cap_name, "val", cap_type));
            }
            declared_fnty = ir.FunctionType(ret_type, param_types);
            _clos_val = self._emit_closure_pair(anon_fn, declared_fnty, cap_info);
            if _clos_val is not None {
                self._pending_lambda_captures = None;
                return _clos_val;
            }
        }
        capture_info: list[tuple[str, ir.Value]] = [];
        for (cap_name, _cap_val, _cap_type) in captures {
            capture_info.append((cap_name, self.local_vars[cap_name]));
        }
        self._pending_lambda_captures = capture_info;
    } else {
        self._pending_lambda_captures = None;
    }
    return anon_fn;
}

impl NaIRGenPass._binds_variable(nd: uni.Expr) -> bool {
    if not isinstance(nd, uni.Name) or nd.sym is None {
        return False;
    }
    sym = nd.sym;
    if sym.imported_from is not None
        or isinstance(sym.decl.parent, (uni.ModuleItem, uni.ModulePath)) {
        return False;
    }
    scope = sym.parent_tab;
    while scope is not None and not isinstance(scope, uni.Module) {
        scope = scope.parent_scope;
    }
    if scope is None
        or (
            scope is not self.module and scope is not nd.find_parent_of_type(uni.Module)
        ) {
        return False;
    }
    kind = sym.sym_type;
    return (kind == SymbolType.VAR or kind == SymbolType.MOD_VAR)
        and ability_of_symbol(sym) is None;
}

impl NaIRGenPass._codegen_name(nd: uni.Name) -> (ir.Value | None) {
    if isinstance(nd, uni.SpecialVarRef) and nd.value == "root" {
        self.emit(
            E5092,
            node_override=nd,
            kind="expression",
            name="root",
            help_text=(
                "The native tier has no root node yet. Build the graph from a "
                "node of your own, or keep this module on the server codespace."
            )
        );
        return None;
    }
    var_name = nd.value;
    _ct_owner = self._ct_type_param_owner(nd);
    if _ct_owner is not None {
        _self_val: (ir.Value | None) = None;
        if "self" in self.local_vars {
            _self_val = self.builder.load(self.local_vars["self"], name="self");
        } elif self.scope.binds_function("self") {
            _self_val = self.scope.function("self");
        }
        if _self_val is not None {
            return self._codegen_field_access(_self_val, var_name, _ct_owner, nd);
        }
    }
    _has_caps = self.scope.lambda_captures(var_name) is not None
        or self.scope.closure(var_name) is not None;
    if _has_caps {
        _np = nd.parent;
        _is_call_target = isinstance(_np, uni.FuncCall) and _np.target is nd;
        if not _is_call_target {
            _clos_val = self._emit_closure_value(var_name, nd);
            if _clos_val is not None {
                return _clos_val;
            }
            self._emit_closure_escape_error(var_name, nd);
            return None;
        }
    }
    self._guard_unbound_read(nd);
    if var_name in self.local_vars {
        alloca = self.local_vars[var_name];
        value = self.builder.load(alloca, name=var_name);

        if self._type_key_of(nd) == "str"
            and isinstance(value.type, ir.PointerType)
            and value.type != ir.IntType(8).as_pointer() {
            return self.builder.bitcast(
                value, ir.IntType(8).as_pointer(), name=f"{var_name}.str"
            );
        }
        return value;
    }
    if self.scope.binds_function(var_name)
        and not (
            var_name in self.global_vars
            and self.scope.function(var_name) is self.clib_extern_fns.get(var_name)
        )
        and not (
            isinstance(self.scope.function(var_name), ir.Function)
            and self._binds_variable(nd)
        ) {
        return self.scope.function(var_name);
    }

    c_global = self._clib_global_of(nd);
    if c_global is not None {
        if self._c_scalar_llvm(c_global[1]) is None {
            self.ctx.emit(E5092, node_override=nd, kind="read", name="C data object");
            return None;
        }
        return self._c_load_scalar(c_global[0], c_global[1], f"c.glob.{var_name}");
    }
    if var_name in self.global_vars {
        global_var = self.global_vars[var_name];
        global_type = global_var.type.pointee
            if isinstance(global_var.type, ir.PointerType)
            else None;
        if global_type is not None {
            folded = self._final_scalar_value(nd, global_type);
            if folded is not None {
                return folded;
            }
        }
        return self.builder.load(global_var, name=f"glob.{var_name}");
    }
    _stream = self._sys_stream_of(nd);
    if _stream is not None {
        return self._emit_sys_stream(_stream);
    }
    if var_name == "__file__" and self.module?.loc and self.module.loc.mod_path {
        import os;
        return self._make_global_string(real_path(self.module.loc.mod_path));
    }

    _np = nd.parent;
    _is_call_target = isinstance(_np, uni.FuncCall) and _np.target is nd;
    if JAC_TYPE_REGISTRY.is_sized(var_name) and not _is_call_target {
        return self._codegen_type_name_str(var_name);
    }
    return self._codegen_class_ref(nd);
}

impl NaIRGenPass._codegen_pipe_fwd(nd: uni.BinaryExpr) -> (ir.Value | None) {
    call_params: list[uni.Expr | uni.KWPair] = [];
    if isinstance(nd.left, uni.TupleVal) and nd.left.values {
        call_params = list(nd.left.values);
    } else {
        call_params = [nd.left];
    }
    return self._codegen_synthetic_call(nd.right, call_params, nd, nd.type);
}

impl NaIRGenPass._codegen_walrus(nd: uni.BinaryExpr) -> (ir.Value | None) {
    if not isinstance(nd.left, uni.Name) {
        return self._codegen_expr(nd.right);
    }
    var_name = self._get_name(nd.left);
    if var_name is None {
        self.emit(E5092, node_override=nd, kind="binary operator", name="WALRUS_EQ");
        return None;
    }
    value = self._codegen_expr(nd.right);
    if value is None {
        return None;
    }
    _loc = f"{os.path.basename(self.module.loc.mod_path)}:{nd.loc.first_line
        if nd.loc
        else 0}";
    if var_name in self.local_vars {
        alloca = self.local_vars[var_name];
        slot_type = alloca.pointee_type;
        value = self._coerce_container_element(value, slot_type)
            if slot_type == self.jacval_type
            else self._coerce_type(value, slot_type);
        if isinstance(slot_type, ir.PointerType) {
            if not self._is_owned(value) {
                self._emit_rc_retain(value, op="walrus", loc=_loc);
            }
            old_val = self.builder.load(alloca, name=f"{var_name}.old");
            self._emit_rc_release_typed(old_val, op="overwrite", loc=_loc);
        } elif self._is_reference_type(slot_type) {
            self._emit_slot_rebind(
                alloca, value, owned=self._is_owned(value), op="walrus", loc=_loc
            );
        }
        self.builder.store(value, alloca);
    } else {
        var_type = value.type;
        alloca = self._entry_alloca(var_type, var_name);
        if self._is_reference_type(var_type) {
            self._emit_slot_rebind(
                alloca, value, owned=self._is_owned(value), op="walrus", loc=_loc
            );
        }
        self.builder.store(value, alloca);
        self.local_vars[var_name] = alloca;
    }
    self._mark_bound(var_name, nd);
    return self.builder.load(alloca, name=var_name);
}

impl NaIRGenPass._codegen_binary(nd: uni.BinaryExpr) -> (ir.Value | None) {
    if isinstance(nd.op, uni.ConnectOp) {
        return self._codegen_connect(nd);
    }
    if isinstance(nd.op, uni.DisconnectOp) {
        return self._codegen_disconnect(nd);
    }
    op = nd.op.name if isinstance(nd.op, uni.Token) else str(nd.op);

    if op == Tok.WALRUS_EQ {
        return self._codegen_walrus(nd);
    }
    if op == Tok.PIPE_FWD {
        return self._codegen_pipe_fwd(nd);
    }
    if op == Tok.KW_SPAWN {
        return self._codegen_spawn(nd);
    }
    (is_ptr_arith, ptr_result) = self._codegen_c_ptr_arith(nd, op);
    if is_ptr_arith {
        return ptr_result;
    }
    left = self._codegen_expr(nd.left);
    right = self._codegen_expr(nd.right);
    if left is None or right is None {
        return None;
    }
    if op in (Tok.PLUS, Tok.STAR_MUL)
        and nd.type is not None
        and (
            self._tuple_struct_of_value(left) is not None
            or self._tuple_struct_of_value(right) is not None
        ) {
        _tseq_ty = self._lower_type(nd.type);
        if _tseq_ty is not None {
            left = self._tuple_seq_coerce(left, _tseq_ty) or left;
            right = self._tuple_seq_coerce(right, _tseq_ty) or right;
        }
    }
    result: (ir.Value | None);
    _unsigned = self._is_unsigned_node(nd) or self._is_unsigned_node(nd.left);
    if op == Tok.STAR_POW {
        result = self._codegen_pow(left, right, nd.right, unsigned=_unsigned);
    } else {
        result = self._emit_binary_op(
            op,
            left,
            right,
            unsigned=_unsigned,
            sized=(
                self._is_sized_node(nd)
                or self._is_sized_node(nd.left)
                or self._is_sized_node(nd.right)
            )
        );
    }

    if result is not None {
        i8p = ir.IntType(8).as_pointer();
        _sdt = self._str_desc_ty;
        _l_strish = left.type == i8p or (_sdt is not None and left.type == _sdt);
        _r_strish = right.type == i8p or (_sdt is not None and right.type == _sdt);
        if op == Tok.PLUS and _l_strish and _r_strish {
            if self._is_owned(left) {
                self._emit_rc_release_typed(left, op="binop_lhs", loc=left.jac_loc);
            }
            if self._is_owned(right) {
                self._emit_rc_release_typed(right, op="binop_rhs", loc=right.jac_loc);
            }
        } elif op == Tok.STAR_MUL
            and (_l_strish or _r_strish)
            and (result.type == i8p or (_sdt is not None and result.type == _sdt)) {
            if _l_strish and self._is_owned(left) {
                self._emit_rc_release_typed(left, op="binop_rep_lhs", loc=left.jac_loc);
            }
            if _r_strish and self._is_owned(right) {
                self._emit_rc_release_typed(
                    right, op="binop_rep_rhs", loc=right.jac_loc
                );
            }
        } elif op in (Tok.PLUS, Tok.STAR_MUL) and self._is_owned(result) {
            for _lt in self.list_types.values() {
                if result.type == _lt.as_pointer() {
                    self._release_owned_operands(left, right, op="binop_list");
                    break;
                }
            }
        }
    }
    return result;
}

impl NaIRGenPass._codegen_spawn(nd: uni.BinaryExpr) -> (ir.Value | None) {
    left_val = self._codegen_expr(nd.left);
    right_val = self._codegen_expr(nd.right);
    if left_val is None or right_val is None {
        return None;
    }

    left_name = self._spawn_operand_name(nd.left);
    right_name = self._spawn_operand_name(nd.right);
    left_is_walker = left_name is not None and self._is_walker_arch(left_name);
    right_is_walker = right_name is not None and self._is_walker_arch(right_name);
    walker_name: str;
    walker_val: ir.Value;
    loc_val: ir.Value;
    if left_name is not None and left_is_walker {
        (walker_name, walker_val, loc_val) = (left_name, left_val, right_val);
    } elif right_name is not None and right_is_walker {
        (walker_name, walker_val, loc_val) = (right_name, right_val, left_val);
    } elif self._is_root_walker_operand(nd.right)
        or self._is_root_walker_operand(nd.left) {
        _root_right = self._is_root_walker_operand(nd.right);
        walker_val = right_val if _root_right else left_val;
        loc_val = left_val if _root_right else right_val;
        _osp_ready = self._osp_rt_global is not None
            and self.scope.binds_function("osp_spawn");
        _tag = self._codegen_class_osp_tag(walker_val) if _osp_ready else None;
        if _tag is not None {
            return self._codegen_kernel_spawn("Walker", walker_val, loc_val, _tag);
        }
        self.ctx.emit(E5092, node_override=nd, kind="binary operator", name="KW_SPAWN");
        return walker_val;
    } else {
        self.emit(
            E5092,
            node_override=nd,
            kind="binary operator",
            name="KW_SPAWN",
            help_text=self._xmod_osp_help([left_name, right_name])
        );
        return left_val;
    }

    _loc_name = right_name if left_is_walker else left_name;
    _xhelp = self._xmod_osp_help([_loc_name]);
    if _xhelp is not None {
        self.emit(
            E5092,
            node_override=nd,
            kind="binary operator",
            name="KW_SPAWN",
            help_text=_xhelp
        );
        return walker_val;
    }

    _spawn_model = self.module.gen.native_osp_model;
    if (_spawn_model is not None)
        and (walker_name in _spawn_model.tags)
        and (self._osp_rt_global is not None)
        and self.scope.binds_function("osp_spawn") {
        return self._codegen_kernel_spawn(walker_name, walker_val, loc_val);
    }

    self.emit(E5092, node_override=nd, kind="binary operator", name="KW_SPAWN");
    return walker_val;
}

impl NaIRGenPass._codegen_kernel_spawn(
    walker_name: str,
    walker_val: ir.Value,
    loc_val: ir.Value,
    walker_tag: (ir.Value | None) = None
) -> (ir.Value | None) {
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);

    if self._osp_ensure_fn is not None {
        self.builder.call(self._osp_ensure_fn, []);
    }
    osp_spawn_fn = self.scope.function("osp_spawn");
    if osp_spawn_fn is None {
        return walker_val;
    }
    _argtys = osp_spawn_fn.function_type.args;

    _h = self.list_helpers.get("i64");
    _starts = self._rc_call_with_ctx(
        _h["new"], [], op="new", loc="", name="spawn.starts"
    );
    self._rc_call_with_ctx(
        _h["append"], [_starts, self._coerce_type(loc_val, i64)], op="append", loc=""
    );

    _wtag = walker_tag;
    if _wtag is None {
        _tag_slot = self.osp_type_tag_field.get(walker_name);
        if _tag_slot is None {
            return None;
        }
        _wtag = self.builder.load(
            self.builder.gep(
                walker_val, [ir.Constant(i32, 0), ir.Constant(i32, _tag_slot)]
            ),
            name="spawn.walker_tag"
        );
    }
    _nd_fn = self.scope.function("osp_node_desc");
    if _nd_fn is None {
        return walker_val;
    }
    _nd_args = _nd_fn.function_type.args;
    _descp = self.builder.call(
        _nd_fn, [self._coerce_type(_wtag, _nd_args[0])], name="spawn.descp"
    );
    _dead_fn = self.scope.function("osp_is_dead");
    if _dead_fn is not None {
        _d_argtys = _dead_fn.function_type.args;
        _dead = self.builder.call(
            _dead_fn, [self._coerce_type(loc_val, _d_argtys[0])], name="spawn.dead"
        );
        _is_dead = self.builder.icmp_signed(
            "!=", _dead, ir.Constant(_dead.type, 0), name="spawn.isdead"
        );
        self._emit_runtime_raise(
            _is_dead, "RuntimeError", "cannot spawn on a destroyed graph object"
        );
    }
    _rt = self.builder.load(self._osp_rt_global, name="spawn.rt");
    _spawn_result = self.builder.call(
        osp_spawn_fn,
        [
            self._coerce_type(_rt, _argtys[0]),
            self._coerce_type(walker_val, _argtys[1]),
            self._coerce_type(_descp, _argtys[2]),
            self._coerce_type(_starts, _argtys[3])
        ]
    );
    self._emit_elem_release(self.builder, _spawn_result.type, _spawn_result);
    self._osp_sync();
    self._emit_rc_release_simple(_starts, op="spawn_starts", loc="");
    self._release_owned_args([loc_val], op="spawn_location");
    return walker_val;
}

impl NaIRGenPass._spawn_operand_name(nd: uni.UniNode) -> (str | None) {
    if isinstance(nd, uni.FuncCall) {
        return self._class_value_ctor_bound(nd.target)
            or self._arch_ref_key(nd.target)
            or self._get_name(nd.target);
    }
    if isinstance(nd, uni.Name) {
        return self._struct_name_of(nd);
    }
    return None;
}

impl NaIRGenPass._is_root_walker_operand(nd: uni.UniNode) -> bool {
    typ = nd.type if isinstance(nd, uni.Expr) else None;
    return isinstance(typ, ClassType)
        and typ.is_instance()
        and typ.shared.class_name == "Walker";
}

impl NaIRGenPass._is_walker_arch(name: str) -> bool {
    _model = self.module.gen.native_osp_model;
    return (_model is not None) and (_model.arch_kind.get(name) == "walker");
}

impl NaIRGenPass._codegen_compare(nd: uni.CompareExpr) -> (ir.Value | None) {
    if not nd.rights or not nd.ops {
        return None;
    }
    _l_nd = nd.left.expr if isinstance(nd.left, uni.CfgExpr) else nd.left;
    _left_is_empty_lit = (
        isinstance(_l_nd, uni.ListVal) and not _l_nd.values and len(nd.rights) == 1
    );
    _cmp_peer_saved = self._peer_container_ty;
    if _left_is_empty_lit {
        right = self._codegen_expr(nd.rights[0]);
        if right is None {
            return None;
        }
        self._peer_container_ty = right.type;
        try {
            left = self._codegen_expr(nd.left);
        } finally {
            self._peer_container_ty = _cmp_peer_saved;
        }
        if left is None {
            return None;
        }
    } else {
        left = self._codegen_expr(nd.left);
        if left is None {
            return None;
        }
        if len(nd.ops) > 1 and len(nd.rights) == len(nd.ops) {
            return self._codegen_compare_chain(nd, left);
        }
        self._peer_container_ty = left.type;
        try {
            right = self._codegen_expr(nd.rights[0]);
        } finally {
            self._peer_container_ty = _cmp_peer_saved;
        }
        if right is None {
            return None;
        }
    }
    op = nd.ops[0].name if isinstance(nd.ops[0], uni.Token) else str(nd.ops[0]);
    result = self._codegen_compare_link(op, left, right, nd.left, nd.rights[0]);
    if result is not None and isinstance(result.type, ir.IntType) {
        return self._to_bool(result);
    }
    return result;
}

def _class_typed_operand(
    pass_ref: NaIRGenPass, value: ir.Value, origin: uni.UniNode
) -> ir.Value;

impl NaIRGenPass._codegen_compare_link(
    op: str,
    left: ir.Value,
    right: ir.Value,
    left_node: uni.UniNode,
    right_node: uni.UniNode,
    release_operands: bool = True
) -> (ir.Value | None) {
    _cmp_left_orig = left;
    _cmp_right_orig = right;
    if op in (Tok.KW_IS, Tok.KW_ISN, Tok.EE, Tok.NE)
        and (
            isinstance(left.type, ir.VoidType) or isinstance(right.type, ir.VoidType)
        ) {
        _void_left = isinstance(left.type, ir.VoidType);
        _other = right if _void_left else left;
        _other_node = right_node if _void_left else left_node;
        if isinstance(_other_node, uni.CfgExpr) {
            _other_node = _other_node.expr;
        }
        if not isinstance(_other_node, uni.Null)
            and not isinstance(_other.type, ir.VoidType) {
            return None;
        }
        return ir.Constant(ir.IntType(64), 1 if op in (Tok.KW_IS, Tok.EE) else 0);
    }
    if op in (Tok.EE, Tok.NE) {
        left = _class_typed_operand(self, left, left_node);
        right = _class_typed_operand(self, right, right_node);
    }

    if self?.jacval_type and op in (Tok.KW_IS, Tok.KW_ISN, Tok.EE, Tok.NE) {
        _none_negate = op in (Tok.KW_ISN, Tok.NE);
        _right_node = right_node;
        if isinstance(_right_node, uni.CfgExpr) {
            _right_node = _right_node.expr;
        }
        _left_node = left_node;
        if isinstance(_left_node, uni.CfgExpr) {
            _left_node = _left_node.expr;
        }
        if left.type == self.jacval_type and isinstance(_right_node, uni.Null) {
            return self._compare_result(
                self._jacval_is_none(left, _none_negate),
                _cmp_left_orig,
                _cmp_right_orig,
                release_operands,
                "cmp_is_none"
            );
        }
        if right.type == self.jacval_type and isinstance(_left_node, uni.Null) {
            return self._compare_result(
                self._jacval_is_none(right, _none_negate),
                _cmp_left_orig,
                _cmp_right_orig,
                release_operands,
                "cmp_is_none"
            );
        }
    }

    if op in (Tok.KW_IS, Tok.KW_ISN, Tok.EE, Tok.NE) {
        _on_negate = op in (Tok.KW_ISN, Tok.NE);
        _o_right = right_node.expr
            if isinstance(right_node, uni.CfgExpr)
            else right_node;
        _o_left = left_node.expr if isinstance(left_node, uni.CfgExpr) else left_node;
        _opt_side: (ir.Value | None) = None;
        if self._opt_payload_of(left.type) is not None
            and isinstance(_o_right, uni.Null) {
            _opt_side = left;
        } elif self._opt_payload_of(right.type) is not None
            and isinstance(_o_left, uni.Null) {
            _opt_side = right;
        }
        if _opt_side is not None {
            _otag = self.builder.extract_value(_opt_side, 0, name="opt.cmp.tag");
            _ocmp = self.builder.icmp_signed(
                "!=" if _on_negate else "==",
                _otag,
                ir.Constant(ir.IntType(8), 0),
                name="opt.cmp.none"
            );
            return self._compare_result(
                self.builder.zext(_ocmp, ir.IntType(64), name="opt.cmp.i64"),
                _cmp_left_orig,
                _cmp_right_orig,
                release_operands,
                "cmp_opt_none"
            );
        }
    }

    if op in (Tok.KW_IS, Tok.KW_ISN)
        and self?.jacval_type
        and left.type == self.jacval_type
        and right.type == self.jacval_type {
        _jv_same = self._value_identity(left, right);
        if _jv_same is not None {
            return self._compare_result(
                self.builder.not_(_jv_same, name="is.jv.diff")
                    if op == Tok.KW_ISN
                    else _jv_same,
                _cmp_left_orig,
                _cmp_right_orig,
                release_operands,
                "cmp_is_jacval"
            );
        }
    }

    if op == Tok.KW_IN or op == Tok.KW_NIN {
        result: ir.Value;
        is_not_in = op == Tok.KW_NIN;
        left = self._str_view(left);
        right = self._str_view(right);
        right = self._unwrap_opt_container(right);
        _in_key_nd = left_node.expr
            if isinstance(left_node, uni.CfgExpr)
            else left_node;
        _in_hay_nd = right_node.expr
            if isinstance(right_node, uni.CfgExpr)
            else right_node;
        _in_hay_tk = self._type_key_of(_in_hay_nd) or "";
        _in_hay_cont = (
            _in_hay_tk.startswith("list[")
            or _in_hay_tk.startswith("dict[")
            or _in_hay_tk.startswith("set[")
            or _in_hay_tk.startswith("frozenset[")
            or _in_hay_tk.startswith("tuple[")
        );

        for (dict_key, helpers) in self.dict_helpers.items() {
            dict_type = self.dict_types.get(dict_key);
            if dict_type is not None and right.type == dict_type.as_pointer() {
                key_type = helpers["key_type"];
                (left_coerced, _din_gate) = self._opt_membership_operand(
                    left, key_type
                );
                (_has_fn, _kh) = self._static_key_op(helpers, "contains", _in_key_nd);
                _has_args = [right, left_coerced];
                if _kh is not None {
                    _has_args.append(_kh);
                }
                result = self.builder.call(_has_fn, _has_args, name="dict.contains");

                result = self.builder.zext(result, ir.IntType(64), name="contains.i64");
                if _din_gate is not None {
                    result = self.builder.select(
                        _din_gate,
                        result,
                        ir.Constant(ir.IntType(64), 0),
                        name="dict.in.opt"
                    );
                }
                if is_not_in {
                    result = self.builder.icmp_signed(
                        "==", result, ir.Constant(ir.IntType(64), 0), name="not.in"
                    );
                    result = self.builder.zext(
                        result, ir.IntType(64), name="notin.i64"
                    );
                }

                return self._compare_result(
                    result,
                    _cmp_left_orig,
                    _cmp_right_orig,
                    release_operands,
                    "cmp_in_dict"
                );
            }
        }

        for (set_key, helpers) in self.set_helpers.items() {
            set_type = self.set_types.get(set_key);
            if set_type is not None and right.type == set_type.as_pointer() {
                elem_type = helpers["elem_type"];
                (left_coerced, _sin_gate) = self._opt_membership_operand(
                    left, elem_type
                );
                (_has_fn, _kh) = self._static_key_op(helpers, "contains", _in_key_nd);
                _has_args = [right, left_coerced];
                if _kh is not None {
                    _has_args.append(_kh);
                }
                result = self.builder.call(_has_fn, _has_args, name="set.contains");
                result = self.builder.zext(result, ir.IntType(64), name="contains.i64");
                if _sin_gate is not None {
                    result = self.builder.select(
                        _sin_gate,
                        result,
                        ir.Constant(ir.IntType(64), 0),
                        name="set.in.opt"
                    );
                }
                if is_not_in {
                    result = self.builder.icmp_signed(
                        "==", result, ir.Constant(ir.IntType(64), 0), name="not.in"
                    );
                    result = self.builder.zext(
                        result, ir.IntType(64), name="notin.i64"
                    );
                }

                return self._compare_result(
                    result,
                    _cmp_left_orig,
                    _cmp_right_orig,
                    release_operands,
                    "cmp_in_set"
                );
            }
        }

        for (list_key, helpers) in self.list_helpers.items() {
            list_type = self.list_types.get(list_key);
            if list_type is not None and right.type == list_type.as_pointer() {
                elem_type = helpers["elem_type"];
                (left_coerced, _lin_gate) = self._opt_membership_operand(
                    left, elem_type
                );
                list_len = self.builder.call(
                    helpers["len"], [right], name="list.in.len"
                );
                i64 = ir.IntType(64);
                func = self.builder.basic_block.function;
                entry_bb = self.builder.basic_block;
                loop_bb = func.append_basic_block(name="list.in.loop");
                check_bb = func.append_basic_block(name="list.in.check");
                found_bb = func.append_basic_block(name="list.in.found");
                done_bb = func.append_basic_block(name="list.in.done");
                self.builder.branch(loop_bb);
                self.builder.position_at_start(loop_bb);
                idx = self.builder.phi(i64, name="list.in.idx");
                idx.add_incoming(ir.Constant(i64, 0), entry_bb);
                at_end = self.builder.icmp_unsigned(
                    ">=", idx, list_len, name="list.in.atend"
                );
                self.builder.cbranch(at_end, done_bb, check_bb);
                self.builder.position_at_start(check_bb);
                elem: ir.Value = self.builder.call(
                    helpers["get"], [right, idx], name="list.in.elem"
                );
                _lin_left_tk = self._type_key_of(left_node);
                _lin_coll_tk = self._type_key_of(right_node) or "";

                _lin_str_elems = (
                    _lin_left_tk == "str"
                    or _lin_coll_tk.startswith("list[str")
                    or left.type == ir.IntType(8).as_pointer()
                );
                if (
                    _lin_str_elems
                    and isinstance(elem.type, ir.PointerType)
                    and isinstance(left_coerced.type, ir.PointerType)
                ) {
                    _lin_i8p = ir.IntType(8).as_pointer();
                    _lin_cmp = self._call_str_cmp(
                        self.builder,
                        self.builder.bitcast(
                            left_coerced, _lin_i8p, name="list.in.l.i8"
                        ),
                        self.builder.bitcast(elem, _lin_i8p, name="list.in.e.i8"),
                        name="list.in.strcmp"
                    );
                    eq = self.builder.icmp_signed(
                        "==",
                        _lin_cmp,
                        ir.Constant(ir.IntType(32), 0),
                        name="list.in.eq"
                    );
                } elif self?.jacval_type and elem.type == self.jacval_type {
                    eq = self._emit_jacval_eq(left_coerced, elem);
                } elif isinstance(elem.type, (ir.DoubleType, ir.FloatType)) {
                    eq = self.builder.fcmp_ordered(
                        "==", elem, left_coerced, name="list.in.eq"
                    );
                } else {
                    _lin_eq: (ir.Value | None) = None;
                    _lin_args = self._agg_key_args(_in_hay_nd.type, "list")
                        if isinstance(_in_hay_nd, uni.Expr)
                        else None;
                    _lin_key = _lin_args[0] if _lin_args else None;
                    if _lin_key is not None
                        and _lin_key.is_any_type()
                        and isinstance(left_node, uni.Expr)
                        and left_node.type is not None
                        and not left_node.type.is_any_type() {
                        _lin_key = left_node.type;
                    }
                    if isinstance(elem.type, ir.PointerType) and _lin_key is not None {
                        _lin_eq = self._emit_comparison(
                            Tok.EE, left_coerced, elem, False, key_ret=_lin_key
                        );
                    }
                    eq = self._to_bool(_lin_eq)
                        if _lin_eq is not None
                        else self.builder.icmp_signed(
                            "==", elem, left_coerced, name="list.in.eq"
                        );
                }
                _lin_end_bb = self.builder.basic_block;
                next_idx = self.builder.add(
                    idx, ir.Constant(i64, 1), name="list.in.next"
                );
                idx.add_incoming(next_idx, _lin_end_bb);
                self.builder.cbranch(eq, found_bb, loop_bb);
                self.builder.position_at_start(found_bb);
                self.builder.branch(done_bb);
                self.builder.position_at_start(done_bb);
                list_result = self.builder.phi(i64, name="list.in.result");
                list_result.add_incoming(ir.Constant(i64, 0), loop_bb);
                list_result.add_incoming(ir.Constant(i64, 1), found_bb);
                result = list_result;
                if _lin_gate is not None {
                    result = self.builder.select(
                        _lin_gate, result, ir.Constant(i64, 0), name="list.in.opt"
                    );
                }
                if is_not_in {
                    result = self.builder.icmp_signed(
                        "==", result, ir.Constant(i64, 0), name="not.in"
                    );
                    result = self.builder.zext(result, i64, name="notin.i64");
                }

                return self._compare_result(
                    result,
                    _cmp_left_orig,
                    _cmp_right_orig,
                    release_operands,
                    "cmp_in_list"
                );
            }
        }

        tin_struct: (ir.LiteralStructType | None) = None;
        tin_val: (ir.Value | None) = None;
        if isinstance(right.type, ir.LiteralStructType) {
            tin_struct = right.type;
            tin_val = right;
        } elif isinstance(right.type, ir.PointerType)
            and isinstance(right.type.pointee, ir.LiteralStructType) {
            tin_struct = right.type.pointee;
            tin_val = self.builder.load(right, name="tuple.in.val");
        }
        if tin_struct is not None and tin_val is not None {
            n = len(tin_struct.members());
            if n > 0 {
                i64 = ir.IntType(64);
                i1_t = ir.IntType(1);
                found: ir.Value = ir.Constant(i1_t, 0);
                _tin_args: list[TypeBase] = (
                    self._agg_key_args(_in_hay_nd.type, "tuple")
                        if isinstance(_in_hay_nd, uni.Expr)
                        else None
                )
                    or [];
                for i in range(n) {
                    elem = self.builder.extract_value(tin_val, i, name=f"tuple.in.{i}");
                    left_c = self._coerce_type(left, elem.type);
                    _tin_fty = _tin_args[i] if i < len(_tin_args) else None;
                    if isinstance(elem.type, ir.IntType) {
                        eq = self.builder.icmp_signed(
                            "==", left_c, elem, name=f"tuple.in.{i}.eq"
                        );
                    } elif isinstance(elem.type, ir.DoubleType) {
                        eq = self.builder.fcmp_ordered(
                            "==", left_c, elem, name=f"tuple.in.{i}.eq"
                        );
                    } elif elem.type != ir.IntType(8).as_pointer()
                        or (
                            _tin_fty is not None
                            and self._container_class_name(_tin_fty) != "str"
                        ) {
                        _tin_eq = self._emit_comparison(
                            Tok.EE, left_c, elem, False, key_ret=_tin_fty
                        );
                        if _tin_eq is None {
                            self.ctx.emit(
                                E5090,
                                kind="comparison",
                                name=f"tuple element {i}",
                                help_text="This tuple element does not lower to a comparable representation."
                            );
                            return None;
                        }
                        eq = self._to_bool(_tin_eq);
                    } else {
                        cmp = self._call_str_cmp(
                            self.builder, left_c, elem, name=f"tuple.in.{i}.cmp"
                        );
                        eq = self.builder.icmp_signed(
                            "==",
                            cmp,
                            ir.Constant(ir.IntType(32), 0),
                            name=f"tuple.in.{i}.eq"
                        );
                    }
                    found = self.builder.or_(found, eq, name=f"tuple.in.{i}.found");
                }
                result = self.builder.zext(found, i64, name="tuple.in.result");
                if is_not_in {
                    result = self.builder.icmp_signed(
                        "==", result, ir.Constant(i64, 0), name="tuple.notin"
                    );
                    result = self.builder.zext(result, i64, name="tuple.notin.i64");
                }
                return self._compare_result(
                    result,
                    _cmp_left_orig,
                    _cmp_right_orig,
                    release_operands,
                    "cmp_in_tuple"
                );
            }
        }

        if right.type == self.range_struct_type.as_pointer() {
            i64 = ir.IntType(64);
            i32 = ir.IntType(32);
            z0 = ir.Constant(i32, 0);
            val = self._coerce_type(left, i64);
            start = self.builder.load(
                self.builder.gep(right, [z0, ir.Constant(i32, 0)], name="rin.sp"),
                name="rin.start"
            );
            stop = self.builder.load(
                self.builder.gep(right, [z0, ir.Constant(i32, 1)], name="rin.ep"),
                name="rin.stop"
            );
            step = self.builder.load(
                self.builder.gep(right, [z0, ir.Constant(i32, 2)], name="rin.tp"),
                name="rin.step"
            );

            diff = self.builder.sub(val, start, name="rin.diff");
            rem = self.builder.srem(diff, step, name="rin.rem");
            rem_zero = self.builder.icmp_signed(
                "==", rem, ir.Constant(i64, 0), name="rin.remz"
            );

            step_pos = self.builder.icmp_signed(
                ">", step, ir.Constant(i64, 0), name="rin.spos"
            );
            ge_start = self.builder.icmp_signed(">=", val, start, name="rin.ges");
            lt_stop = self.builder.icmp_signed("<", val, stop, name="rin.lts");
            pos_ok = self.builder.and_(ge_start, lt_stop, name="rin.pok");
            le_start = self.builder.icmp_signed("<=", val, start, name="rin.les");
            gt_stop = self.builder.icmp_signed(">", val, stop, name="rin.gts");
            neg_ok = self.builder.and_(le_start, gt_stop, name="rin.nok");
            bounds = self.builder.select(step_pos, pos_ok, neg_ok, name="rin.bounds");
            found = self.builder.and_(rem_zero, bounds, name="rin.found");
            result = self.builder.zext(found, i64, name="rin.result");
            if is_not_in {
                result = self.builder.icmp_signed(
                    "==", result, ir.Constant(i64, 0), name="rin.notin"
                );
                result = self.builder.zext(result, i64, name="rin.notin.i64");
            }
            return self._compare_result(
                result,
                _cmp_left_orig,
                _cmp_right_orig,
                release_operands,
                "cmp_in_range"
            );
        }

        if self._is_bytes_value(right)
            and (self._is_bytes_value(left) or isinstance(left.type, ir.IntType)) {
            i64 = ir.IntType(64);
            byte_at = None
                if self._is_bytes_value(left)
                else self._emit_bytes_search(right, [left], "find");
            if byte_at is None {
                is_found = self._emit_bytes_contains(left, right);
            } else {
                is_found = self.builder.icmp_signed(
                    ">=", byte_at, ir.Constant(i64, 0), name="by.in.byte"
                );
            }
            result = self.builder.zext(is_found, i64, name="by.in.i64");
            if is_not_in {
                result = self.builder.icmp_signed(
                    "==", result, ir.Constant(i64, 0), name="by.notin"
                );
                result = self.builder.zext(result, i64, name="by.notin.i64");
            }
            return self._compare_result(
                result,
                _cmp_left_orig,
                _cmp_right_orig,
                release_operands,
                "cmp_in_bytes"
            );
        }

        if isinstance(right.type, ir.PointerType)
            and isinstance(left.type, ir.PointerType) {
            i8p = ir.IntType(8).as_pointer();
            i64 = ir.IntType(64);
            if right.type == i8p and left.type == i8p and not _in_hay_cont {
                memmem_fn = self._get_or_declare_extern(
                    "memmem", i8p, [i8p, i64, i8p, i64]
                );
                needle_parts = self._str_cmp_parts_of(_cmp_left_orig)
                    or self._str_cmp_parts_of(left);
                haystack_parts = self._str_cmp_parts_of(_cmp_right_orig)
                    or self._str_cmp_parts_of(right);
                assert needle_parts is not None and haystack_parts is not None;
                found = self.builder.call(
                    memmem_fn,
                    [
                        haystack_parts[0],
                        haystack_parts[1],
                        needle_parts[0],
                        needle_parts[1]
                    ],
                    name="str.in.ptr"
                );
                null_ptr = ir.Constant(i8p, None);
                is_found = self.builder.icmp_unsigned(
                    "!=", found, null_ptr, name="str.in.found"
                );
                is_found = self.builder.or_(
                    is_found,
                    self.builder.icmp_unsigned(
                        "==", needle_parts[1], ir.Constant(i64, 0)
                    ),
                    name="str.in.empty_or_found"
                );
                result = self.builder.zext(is_found, i64, name="str.in.i64");
                if is_not_in {
                    result = self.builder.icmp_signed(
                        "==", result, ir.Constant(i64, 0), name="not.in"
                    );
                    result = self.builder.zext(result, i64, name="notin.i64");
                }
                return self._compare_result(
                    result,
                    _cmp_left_orig,
                    _cmp_right_orig,
                    release_operands,
                    "cmp_in_str"
                );
            }
            self.emit(
                E5092,
                node_override=_in_hay_nd,
                kind="expression",
                name="membership over an element-erased collection",
                help_text="Every container the emitter registered answers "
                "membership from its own layout; the one pointer shape left "
                "is the substring test, and that needs a plain string on both "
                "sides. Neither holds here. The right-hand side's declared "
                f"type ({_in_hay_tk or 'unknown'}) either names a container "
                "whose layout never reached this comparison -- usually one "
                "read out of an enclosing container that stores its entries "
                "untyped -- or the needle is not a string. Running the "
                "substring test over them would answer from the header bytes "
                "instead. Bind the container to a directly-typed local, or "
                "annotate it, so its own layout reaches this comparison."
            );
            return None;
        }
        return None;
    }

    if op == Tok.KW_IS or op == Tok.KW_ISN {
        _opt_ident = self._identity_over_optional(left, right, op == Tok.KW_ISN);
        if _opt_ident is not None {
            if release_operands {
                self._release_owned_operands(
                    _cmp_left_orig, _cmp_right_orig, op="cmp_is_opt"
                );
            }
            return _opt_ident;
        }
        _val_ident = self._value_identity(left, right);
        if _val_ident is not None {
            return self._compare_result(
                self.builder.not_(_val_ident, name="isn.value")
                    if op == Tok.KW_ISN
                    else _val_ident,
                _cmp_left_orig,
                _cmp_right_orig,
                release_operands,
                "cmp_is_value"
            );
        }
    }

    if op == Tok.KW_IS {
        if isinstance(left.type, ir.PointerType)
            and isinstance(right.type, ir.PointerType) {
            if left.type != right.type {
                right = self.builder.bitcast(right, left.type);
            }
            _is_result = self.builder.icmp_unsigned("==", left, right, name="is.eq");
            if release_operands {
                self._release_owned_operands(
                    _cmp_left_orig, _cmp_right_orig, op="cmp_is"
                );
            }
            return _is_result;
        }

        if isinstance(left.type, ir.IntType)
            and isinstance(right.type, ir.PointerType) {
            return self._compare_result(
                ir.Constant(ir.IntType(1), 0),
                _cmp_left_orig,
                _cmp_right_orig,
                release_operands,
                "cmp_is"
            );
        }
        self.emit(
            E5092,
            node_override=left_node,
            kind="identity comparison",
            name=f"{left.type} is {right.type}",
            help_text=(
                "Native `is` answers identity for two references, for an "
                "option against a reference or `None`, and for by-value "
                "scalars and tuples (their bits, field by field); these two "
                "operand representations fit none of them."
            )
        );
        return None;
    }
    if op == Tok.KW_ISN {
        if isinstance(left.type, ir.PointerType)
            and isinstance(right.type, ir.PointerType) {
            if left.type != right.type {
                right = self.builder.bitcast(right, left.type);
            }
            _isn_result = self.builder.icmp_unsigned("!=", left, right, name="is.ne");
            if release_operands {
                self._release_owned_operands(
                    _cmp_left_orig, _cmp_right_orig, op="cmp_isn"
                );
            }
            return _isn_result;
        }

        if isinstance(left.type, ir.IntType)
            and isinstance(right.type, ir.PointerType) {
            return self._compare_result(
                ir.Constant(ir.IntType(1), 1),
                _cmp_left_orig,
                _cmp_right_orig,
                release_operands,
                "cmp_isn"
            );
        }
        self.emit(
            E5092,
            node_override=left_node,
            kind="identity comparison",
            name=f"{left.type} is not {right.type}",
            help_text=(
                "Native `is` answers identity for two references, for an "
                "option against a reference or `None`, and for by-value "
                "scalars and tuples (their bits, field by field); these two "
                "operand representations fit none of them."
            )
        );
        return None;
    }
    is_float = isinstance(left.type, (ir.DoubleType, ir.FloatType))
        or isinstance(right.type, (ir.DoubleType, ir.FloatType));
    _cmp_unsigned = self._is_unsigned_node(left_node)
        or self._is_unsigned_node(right_node)
        or self._is_c_ptr_node(left_node)
        or self._is_c_ptr_node(right_node);
    if is_float {
        (left, right) = self._promote_to_float(left, right, unsigned=_cmp_unsigned);
    }
    _view_eq = self._emit_view_eq(op, left, right, left_node, right_node);
    if _view_eq is not None {
        return self._compare_result(
            _view_eq, _cmp_left_orig, _cmp_right_orig, release_operands, "cmp_view"
        );
    }
    if op == Tok.EE or op == Tok.NE {
        _mixed_eq = self._emit_mixed_list_eq(
            left,
            right,
            self._flow_narrowed_type_of(
                left_node.expr if isinstance(left_node, uni.CfgExpr) else left_node
            ),
            self._flow_narrowed_type_of(
                right_node.expr if isinstance(right_node, uni.CfgExpr) else right_node
            )
        );
        if _mixed_eq is not None {
            return self._compare_result(
                self.builder.not_(_mixed_eq, name="lmix.ne")
                    if op == Tok.NE
                    else _mixed_eq,
                _cmp_left_orig,
                _cmp_right_orig,
                release_operands,
                "cmp_list_mixed"
            );
        }
    }
    _cmp_result = self._emit_comparison(
        op,
        left,
        right,
        is_float,
        unsigned=_cmp_unsigned,
        key_ret=self._cmp_static_type(left_node, right_node),
        tuple_elems=self._tuple_shared_elem_types(left_node, right_node)
    );
    if release_operands {
        self._release_owned_operands(_cmp_left_orig, _cmp_right_orig, op="cmp_op");
    }
    return _cmp_result;
}

impl NaIRGenPass._identity_over_optional(
    left: ir.Value, right: ir.Value, negate: bool
) -> (ir.Value | None) {
    _lp = self._opt_payload_of(left.type);
    _rp = self._opt_payload_of(right.type);
    if _lp is None and _rp is None {
        return None;
    }
    _zero_tag = ir.Constant(ir.IntType(8), 0);
    _l_set: ir.Value = ir.Constant(ir.IntType(1), 1);
    _l_val: ir.Value = left;
    if _lp is not None {
        _l_tag = self.builder.extract_value(left, 0, name="is.l.tag");
        _l_set = self.builder.icmp_signed("!=", _l_tag, _zero_tag, name="is.l.set");
        _l_val = self.builder.extract_value(left, 1, name="is.l.pv");
    }
    _r_set: ir.Value = ir.Constant(ir.IntType(1), 1);
    _r_val: ir.Value = right;
    if _rp is not None {
        _r_tag = self.builder.extract_value(right, 0, name="is.r.tag");
        _r_set = self.builder.icmp_signed("!=", _r_tag, _zero_tag, name="is.r.set");
        _r_val = self.builder.extract_value(right, 1, name="is.r.pv");
    }
    _l_ref = isinstance(_l_val.type, ir.PointerType);
    _r_ref = isinstance(_r_val.type, ir.PointerType);
    if _l_ref != _r_ref
        or self._opt_payload_of(_l_val.type) is not None
        or self._opt_payload_of(_r_val.type) is not None {
        return None;
    }

    _same_pv = self._word_identity(_l_val, _r_val);
    if _same_pv is None {
        return None;
    }
    _both_set = self.builder.and_(_l_set, _r_set, name="is.both.set");
    _hit = self.builder.and_(_both_set, _same_pv, name="is.opt.hit");
    _l_none = self.builder.not_(_l_set, name="is.l.none");
    _r_none = self.builder.not_(_r_set, name="is.r.none");
    _both_none = self.builder.and_(_l_none, _r_none, name="is.both.none");
    _res = self.builder.or_(_hit, _both_none, name="is.opt");
    if negate {
        _res = self.builder.not_(_res, name="isn.opt");
    }
    return _res;
}

impl NaIRGenPass._value_identity(left: ir.Value, right: ir.Value) -> (ir.Value | None) {
    if self?.jacval_type is not None
        and (left.type == self.jacval_type or right.type == self.jacval_type) {
        l_jv = self._box_to_jacval(left);
        r_jv = self._box_to_jacval(right);
        b = self.builder;
        l_tag = b.extract_value(l_jv, 0, name="is.jv.ltag");
        r_tag = b.extract_value(r_jv, 0, name="is.jv.rtag");
        l_bits = b.extract_value(l_jv, 1, name="is.jv.lbits");
        r_bits = b.extract_value(r_jv, 1, name="is.jv.rbits");
        same = b.and_(
            b.icmp_unsigned("==", l_tag, r_tag, name="is.jv.tag"),
            b.icmp_unsigned("==", l_bits, r_bits, name="is.jv.bits"),
            name="is.jv"
        );
        if self._nogc_headerless() {
            return same;
        }
        i1 = ir.IntType(1);
        i8p = ir.IntType(8).as_pointer();
        six = ir.Constant(l_tag.type, 6);
        fn = b.function;
        start_bb = b.block;
        tag_bb = fn.append_basic_block(name="is.jv.clos");
        env_bb = fn.append_basic_block(name="is.jv.env");
        done_bb = fn.append_basic_block(name="is.jv.done");
        b.cbranch(
            b.and_(
                b.not_(same),
                b.and_(
                    b.icmp_unsigned("==", l_tag, six), b.icmp_unsigned("==", r_tag, six)
                )
            ),
            tag_bb,
            done_bb
        );
        b.position_at_end(tag_bb);
        raws = [b.inttoptr(bits, i8p, name="is.jv.raw") for bits in (l_bits, r_bits)];
        both_clos = b.and_(
            self._emit_hdr_tag_is(b, raws[0], ["JacClosure"]),
            self._emit_hdr_tag_is(b, raws[1], ["JacClosure"])
        );
        tag_end = b.block;
        b.cbranch(both_clos, env_bb, done_bb);
        b.position_at_end(env_bb);
        clos_p = ir.LiteralStructType([ir.IntType(64), i8p]).as_pointer();
        envs = [
            b.load(
                b.gep(
                    b.bitcast(raw, clos_p),
                    [ir.Constant(ir.IntType(32), 0), ir.Constant(ir.IntType(32), 1)]
                ),
                name="is.jv.envv"
            ) for raw in raws
        ];
        fn_same = b.and_(
            b.icmp_unsigned("==", envs[0], envs[1], name="is.jv.enveq"),
            self._emit_hdr_tag_is(b, envs[0], [self._fn_identity_struct()]),
            name="is.jv.fnid"
        );
        env_end = b.block;
        b.branch(done_bb);
        b.position_at_end(done_bb);
        result = b.phi(i1, name="is.jv.same");
        result.add_incoming(same, start_bb);
        result.add_incoming(ir.Constant(i1, 0), tag_end);
        result.add_incoming(fn_same, env_end);
        return result;
    }
    for side in (left, right) {
        if self._opt_payload_of(side.type) is not None {
            return None;
        }
    }
    l_ref = isinstance(left.type, ir.PointerType);
    r_ref = isinstance(right.type, ir.PointerType);
    if l_ref and r_ref {
        return None;
    }
    if l_ref == r_ref {
        return self._word_identity(left, right);
    }
    held = right if l_ref else left;
    boxed = left if l_ref else right;
    boxed_ty = boxed.type;
    if not isinstance(held.type, ir.LiteralStructType)
        or not isinstance(boxed_ty, ir.PointerType)
        or boxed_ty.pointee != held.type {
        return ir.Constant(ir.IntType(1), 0);
    }
    i1 = ir.IntType(1);
    fn = self.builder.function;
    start_bb = self.builder.block;
    load_bb = fn.append_basic_block(name="is.box.load");
    done_bb = fn.append_basic_block(name="is.box.done");
    self.builder.cbranch(
        self.builder.icmp_unsigned(
            "==", boxed, ir.Constant(boxed.type, None), name="is.box.null"
        ),
        done_bb,
        load_bb
    );
    self.builder.position_at_end(load_bb);
    loaded_same = self._word_identity(
        held, self.builder.load(boxed, name="is.box.val")
    );
    if loaded_same is None {
        loaded_same = ir.Constant(i1, 0);
    }
    load_end = self.builder.block;
    self.builder.branch(done_bb);
    self.builder.position_at_end(done_bb);
    result = self.builder.phi(i1, name="is.box");
    result.add_incoming(ir.Constant(i1, 0), start_bb);
    result.add_incoming(loaded_same, load_end);
    return result;
}

impl NaIRGenPass._word_identity(left: ir.Value, right: ir.Value) -> (ir.Value | None) {
    i1 = ir.IntType(1);
    i64 = ir.IntType(64);
    lt = left.type;
    rt = right.type;
    if isinstance(lt, ir.PointerType) and isinstance(rt, ir.PointerType) {
        if lt != rt {
            right = self.builder.bitcast(right, lt, name="is.w.cast");
        }
        return self.builder.icmp_unsigned("==", left, right, name="is.w.ptr");
    }
    if isinstance(lt, ir.IntType) and isinstance(rt, ir.IntType) {
        if lt.width < rt.width {
            left = self.builder.zext(left, rt, name="is.w.lext")
                if lt.width == 1
                else self.builder.sext(left, rt, name="is.w.lext");
        } elif rt.width < lt.width {
            right = self.builder.zext(right, lt, name="is.w.rext")
                if rt.width == 1
                else self.builder.sext(right, lt, name="is.w.rext");
        }
        return self.builder.icmp_unsigned("==", left, right, name="is.w.int");
    }
    floats = (ir.DoubleType, ir.FloatType);
    if isinstance(lt, floats) and isinstance(rt, floats) {
        f64 = ir.DoubleType();
        if isinstance(lt, ir.FloatType) {
            left = self.builder.fpext(left, f64, name="is.w.lf64");
        }
        if isinstance(rt, ir.FloatType) {
            right = self.builder.fpext(right, f64, name="is.w.rf64");
        }
        return self.builder.icmp_unsigned(
            "==",
            self.builder.bitcast(left, i64, name="is.w.lbits"),
            self.builder.bitcast(right, i64, name="is.w.rbits"),
            name="is.w.float"
        );
    }
    structs = (ir.LiteralStructType, ir.IdentifiedStructType);
    if isinstance(lt, structs) and isinstance(rt, structs) {
        if lt != rt {
            return ir.Constant(i1, 0);
        }
        fields = lt.elements;
        if fields is None {
            return None;
        }
        same: ir.Value = ir.Constant(i1, 1);
        for index in range(len(fields)) {
            field_same = self._word_identity(
                self.builder.extract_value(left, index, name=f"is.w.l{index}"),
                self.builder.extract_value(right, index, name=f"is.w.r{index}")
            );
            if field_same is None {
                return None;
            }
            same = self.builder.and_(same, field_same, name=f"is.w.f{index}");
        }
        return same;
    }
    scalars = (ir.IntType, ir.DoubleType, ir.FloatType, ir.LiteralStructType);
    if isinstance(lt, scalars) and isinstance(rt, scalars) {
        return ir.Constant(i1, 0);
    }
    return None;
}

impl NaIRGenPass._codegen_compare_chain(
    nd: uni.CompareExpr, left: ir.Value
) -> (ir.Value | None) {
    op_names: list[str] = [];
    for _o in nd.ops {
        _name = _o.name if isinstance(_o, uni.Token) else str(_o);
        op_names.append(_name);
    }
    operands: list[ir.Value] = [left];
    result: (ir.Value | None) = None;
    cur = left;
    for (i, op_name) in enumerate(op_names) {
        _chain_peer_saved = self._peer_container_ty;
        self._peer_container_ty = cur.type;
        try {
            right = self._codegen_required(nd.rights[i]);
        } finally {
            self._peer_container_ty = _chain_peer_saved;
        }
        if right is None {
            return None;
        }
        operands.append(right);
        left_node = nd.left if i == 0 else nd.rights[i - 1];
        _errs_before = len(self.ctx.errors_had);
        link = self._codegen_compare_link(
            op_name, cur, right, left_node, nd.rights[i], release_operands=False
        );
        if link is None {
            if len(self.ctx.errors_had) == _errs_before {
                self.emit(
                    E5092,
                    node_override=nd,
                    kind="chained comparison operator",
                    name=op_name
                );
            }
            return None;
        }
        link = self._to_bool(link);
        result = link
            if result is None
            else self.builder.and_(result, link, name=f"chain.and.{i}");
        cur = right;
    }
    self._release_owned_args(operands, op="cmp_chain");
    return result;
}

impl NaIRGenPass._codegen_unary(nd: uni.UnaryExpr) -> (ir.Value | None) {
    lent = c_lent_arg_elem(nd);
    if lent is not None {
        return self._c_lent_address(nd, lent);
    }

    if is_borrow_kind(nd.ownership) {
        borrow_param = c_lent_param(nd, allow_borrow=True);
        if borrow_param is not None and nd.parent is not None {
            slot = self._clib_place_ptr(nd);
            want = self._c_scalar_llvm(c_param_type(nd.parent, borrow_param));
            if slot is not None
                and want is not None
                and isinstance(slot.type, ir.PointerType)
                and slot.type.pointee == want {
                return self.builder.ptrtoint(
                    slot, ir.IntType(64), name="c.lend.borrow"
                );
            }
        }
    }
    _magnitude: (uni.UniNode | None) = nd.operand;
    while isinstance(_magnitude, uni.AtomUnit) {
        _magnitude = _magnitude.value;
    }
    if isinstance(nd.op, uni.Token)
        and nd.op.name == Tok.MINUS
        and isinstance(_magnitude, uni.Int)
        and uni.int_literal_i64(_magnitude.value) is None
        and uni.int_literal_u64_bits(_magnitude.value) == -9223372036854775807 - 1 {
        _i64_min = ir.Constant(ir.IntType(64), -9223372036854775807 - 1);
        return self._lower_coercion(nd, _i64_min)
            if nd.coerce_to is not None
            else _i64_min;
    }
    operand = self._codegen_expr(nd.operand);
    if operand is None {
        return None;
    }

    if is_borrow_kind(nd.ownership) {
        return operand;
    }
    if nd.ownership == OwnershipKind.IMM {
        return operand;
    }
    if nd.ownership == OwnershipKind.OWN {
        if isinstance(operand.type, ir.PointerType)
            and operand.type == ir.IntType(8).as_pointer() {
            _rb = self._rc_strdup(operand, name="rebox.str");
            return self._mark_owned(_rb);
        }
        return operand;
    }
    op = nd.op.name if isinstance(nd.op, uni.Token) else str(nd.op);
    if op in (Tok.MINUS, Tok.PLUS) and self._is_jacval_ty(operand.type) {
        return self._emit_jacval_sign(op, operand);
    }
    if op in (Tok.MINUS, Tok.PLUS, Tok.BW_NOT) and operand.type == ir.IntType(1) {
        operand = self.builder.zext(operand, ir.IntType(64), name="bool.widen");
    }
    if op == Tok.MINUS {
        if isinstance(operand.type, (ir.DoubleType, ir.FloatType)) {
            return self.builder.fneg(operand, name="fneg");
        } elif isinstance(operand.type, ir.IntType) {
            if isinstance(operand, ir.Constant) and isinstance(operand.constant, int) {
                width = operand.type.width;
                negated = -operand.constant;
                if _int_min_bits(width) <= negated
                    and negated <= _int_max_bits(width) {
                    return ir.Constant(operand.type, negated);
                }
            }
            return self._emit_checked_neg(operand);
        } elif operand.type == self.complex_struct_type.as_pointer() {
            (r, im) = self._load_complex_parts(operand);
            nr = self.builder.fneg(r, name="cneg.nr");
            ni = self.builder.fneg(im, name="cneg.ni");
            return self._emit_complex_value(nr, ni);
        }
    } elif op == Tok.NOT {
        if isinstance(operand.type, ir.IntType) and operand.type.width == 1 {
            return self.builder.not_(operand, name="not");
        } elif isinstance(operand.type, ir.IntType) {
            zero = ir.Constant(operand.type, 0);
            return self.builder.icmp_signed("==", operand, zero, name="not");
        }
        return self.builder.not_(self._consume_bool(operand), name="not");
    } elif op == Tok.BW_NOT {
        if isinstance(operand.type, ir.IntType) {
            all_ones = ir.Constant(operand.type, -1);
            return self.builder.xor(operand, all_ones, name="bwnot");
        }
    } elif op == Tok.PLUS {
        if isinstance(operand.type, (ir.IntType, ir.DoubleType, ir.FloatType))
            or operand.type == self.complex_struct_type.as_pointer() {
            return operand;
        }
    }
    return None;
}

impl NaIRGenPass._bool_expr_unify_type(a: ir.Type, b: ir.Type) -> (ir.Type | None) {
    if a == b {
        return a;
    }
    _pa = self._opt_ptr_payload_of(a);
    if _pa is not None and _pa == b {
        return b;
    }
    _pb = self._opt_ptr_payload_of(b);
    if _pb is not None and _pb == a {
        return a;
    }

    _a_ptrish = isinstance(a, ir.PointerType)
        or (_pa is not None and isinstance(_pa, ir.PointerType));
    _b_ptrish = isinstance(b, ir.PointerType)
        or (_pb is not None and isinstance(_pb, ir.PointerType));
    if _a_ptrish and _b_ptrish and self?.jacval_type {
        _ka = self._ptr_box_kind(a if _pa is None else _pa);
        _kb = self._ptr_box_kind(b if _pb is None else _pb);
        if _ka != _kb and (_ka in (3, 4, 5) or _kb in (3, 4, 5)) {
            return self.jacval_type;
        }
    }
    if _a_ptrish and _b_ptrish and (_pa is not None or _pb is not None) {
        return ir.IntType(8).as_pointer();
    }
    if isinstance(a, ir.DoubleType) and isinstance(b, ir.IntType) {
        return a;
    }
    if isinstance(a, ir.IntType) and isinstance(b, ir.DoubleType) {
        return b;
    }
    if isinstance(a, ir.IntType) and isinstance(b, ir.IntType) {
        return ir.IntType(max(a.width, b.width));
    }
    if isinstance(a, ir.PointerType) and isinstance(b, ir.PointerType) {
        return a;
    }
    for t in [a, b] {
        if not (self._is_jacval_boxable(t) or self._opt_payload_of(t) is not None) {
            return None;
        }
    }
    return self.jacval_type;
}

impl NaIRGenPass._codegen_bool_expr(nd: uni.BoolExpr) -> (ir.Value | None) {
    if not nd.values {
        return None;
    }
    op_name = nd.op.name if isinstance(nd.op, uni.Token) else str(nd.op);
    is_and = op_name == Tok.KW_AND;

    first_value = self._str_norm_optional(self._codegen_expr(nd.values[0]));
    if first_value is None {
        return None;
    }
    result: ir.Value = first_value;

    for i in range(1, len(nd.values)) {
        cond = self._to_bool(result);
        func = self.builder.function;
        rhs_bb = func.append_basic_block(name=f"bool.rhs.{i}");
        take_bb = func.append_basic_block(name=f"bool.take.{i}");
        merge_bb = func.append_basic_block(name=f"bool.merge.{i}");
        if is_and {
            self.builder.cbranch(cond, rhs_bb, take_bb);
        } else {
            self.builder.cbranch(cond, take_bb, rhs_bb);
        }

        self.builder.position_at_end(rhs_bb);
        _l_owned = self._is_owned(result)
            and (
                self._elem_kind(result.type) != "raw"
                or self._opt_payload_of(result.type) is not None
            );
        if _l_owned {
            self._release_owned_args([result], op="bool_drop");
        }
        _bool_peer_saved = self._peer_container_ty;
        self._peer_container_ty = self._opt_ptr_payload_of(result.type);
        rhs_val = self._str_norm_optional(self._codegen_expr(nd.values[i]));
        self._peer_container_ty = _bool_peer_saved;
        if rhs_val is None {
            return None;
        }
        target_t = self._bool_expr_unify_type(result.type, rhs_val.type);
        if target_t is None {
            self.emit(
                E5092,
                node_override=nd,
                kind="expression",
                name=f"`{op_name}` over {result.type} and {rhs_val.type}"
            );
            return None;
        }

        rhs_owned = self._is_owned(rhs_val);
        if rhs_val.type != target_t {
            if self._opt_ptr_payload_of(rhs_val.type) == target_t {
                rhs_val = self.builder.extract_value(rhs_val, 1, name="bool.opt.rpv");
            } else {
                rhs_val = self._coerce_type(rhs_val, target_t);
            }
        }
        _managed = self._elem_kind(target_t) != "raw"
            or self._opt_payload_of(target_t) is not None;
        _r_owned = _managed and (rhs_owned or self._is_owned(rhs_val));
        _own = _managed and (_l_owned or _r_owned);
        if _own and not _r_owned and not self.builder.block.is_terminated {
            self._emit_take_ref(rhs_val, op="bool_keep");
        }
        rhs_end_bb = self.builder.block;
        if not self.builder.block.is_terminated {
            self.builder.branch(merge_bb);
        }

        self.builder.position_at_end(take_bb);
        if result.type != target_t {
            if self._opt_ptr_payload_of(result.type) == target_t {
                result = self.builder.extract_value(result, 1, name="bool.opt.lpv");
            } else {
                result = self._coerce_type(result, target_t);
            }
        }
        if _own and not _l_owned {
            self._emit_take_ref(result, op="bool_keep");
        }
        take_end_bb = self.builder.block;
        self.builder.branch(merge_bb);

        self.builder.position_at_end(merge_bb);
        phi = self.builder.phi(target_t, name="bool.result");
        phi.add_incoming(result, take_end_bb);
        phi.add_incoming(rhs_val, rhs_end_bb);
        result = phi;
        if _own {
            self._mark_owned(result);
        }
    }
    return result;
}

impl NaIRGenPass._is_bare_function_value(val: ir.Value) -> bool {
    return isinstance(val.type, ir.FunctionType)
        or (
            isinstance(val.type, ir.PointerType)
            and isinstance(val.type.pointee, ir.FunctionType)
        );
}

impl NaIRGenPass._closure_like_type(val_type: ir.Type) -> bool {
    if self._closure_struct_of(val_type) is not None {
        return True;
    }
    payload = self._opt_payload_of(val_type);
    return payload is not None and self._closure_struct_of(payload) is not None;
}

impl NaIRGenPass._codegen_if_else_expr(nd: uni.IfElseExpr) -> (ir.Value | None) {
    cond = self._codegen_expr(nd.condition);
    if cond is None {
        return None;
    }
    cond = self._consume_bool(cond);
    func = self.builder.function;
    then_bb = func.append_basic_block(name="ternary.then");
    else_bb = func.append_basic_block(name="ternary.else");
    merge_bb = func.append_basic_block(name="ternary.end");
    self.builder.cbranch(cond, then_bb, else_bb);

    self.builder.position_at_end(then_bb);
    then_val = self._codegen_expr(nd.value);
    then_end_bb = self.builder.block;
    then_open = not self.builder.block.is_terminated;

    self.builder.position_at_end(else_bb);
    _peer_saved = self._peer_container_ty;
    self._peer_container_ty = then_val.type if then_val is not None else None;
    else_val = self._codegen_expr(nd.else_value);
    self._peer_container_ty = _peer_saved;
    else_end_bb = self.builder.block;
    else_open = not self.builder.block.is_terminated;

    if then_val is not None and else_val is not None {
        if then_val.type != else_val.type {
            if then_open
                and self._is_bare_function_value(then_val)
                and self._closure_like_type(else_val.type) {
                self.builder.position_at_end(then_end_bb);
                then_val = self._wrap_fn_as_closure_value(then_val);
                if then_val.type != else_val.type
                    and self._opt_payload_of(else_val.type) is not None {
                    then_val = self._coerce_type(then_val, else_val.type);
                }
                then_end_bb = self.builder.block;
            } elif else_open
                and self._is_bare_function_value(else_val)
                and self._closure_like_type(then_val.type) {
                self.builder.position_at_end(else_end_bb);
                else_val = self._wrap_fn_as_closure_value(else_val);
                if else_val.type != then_val.type
                    and self._opt_payload_of(then_val.type) is not None {
                    else_val = self._coerce_type(else_val, then_val.type);
                }
                else_end_bb = self.builder.block;
            }
        }
        if then_val.type != else_val.type
            and self._str_desc_ty is not None
            and (
                then_val.type == self._str_desc_ty or else_val.type == self._str_desc_ty
            ) {
            if then_val.type != self._str_desc_ty and then_open {
                self.builder.position_at_end(then_end_bb);
                then_val = self._coerce_type(then_val, self._str_desc_ty);
                then_end_bb = self.builder.block;
            }
            if else_val.type != self._str_desc_ty and else_open {
                self.builder.position_at_end(else_end_bb);
                else_val = self._coerce_type(else_val, self._str_desc_ty);
                else_end_bb = self.builder.block;
            }
        }
        if then_val.type != else_val.type {
            if isinstance(then_val.type, ir.DoubleType)
                or isinstance(else_val.type, ir.DoubleType) {
                if isinstance(then_val.type, ir.IntType) and then_open {
                    self.builder.position_at_end(then_end_bb);
                    then_val = self.builder.sitofp(
                        then_val, ir.DoubleType(), name="ternary.cast"
                    );
                }
                if isinstance(else_val.type, ir.IntType) and else_open {
                    self.builder.position_at_end(else_end_bb);
                    else_val = self.builder.sitofp(
                        else_val, ir.DoubleType(), name="ternary.cast"
                    );
                }
            } elif isinstance(then_val.type, ir.IntType)
                and isinstance(else_val.type, ir.IntType) {
                if then_val.type.width > else_val.type.width and else_open {
                    self.builder.position_at_end(else_end_bb);
                    else_val = self.builder.zext(
                        else_val, then_val.type, name="ternary.widen"
                    );
                } elif then_val.type.width <= else_val.type.width and then_open {
                    self.builder.position_at_end(then_end_bb);
                    then_val = self.builder.zext(
                        then_val, else_val.type, name="ternary.widen"
                    );
                }
            }
        }
        if then_val.type != else_val.type {
            _obj_ty = self._object_meet_type(nd);
            if _obj_ty is not None
                and isinstance(then_val.type, ir.PointerType)
                and isinstance(else_val.type, ir.PointerType) {
                if then_val.type != _obj_ty and then_open {
                    self.builder.position_at_end(then_end_bb);
                    then_val = self._recast_object(then_val, _obj_ty);
                }
                if else_val.type != _obj_ty and else_open {
                    self.builder.position_at_end(else_end_bb);
                    else_val = self._recast_object(else_val, _obj_ty);
                }
            }
        }
        if then_val.type != else_val.type {
            if isinstance(else_val.type, ir.LiteralStructType)
                and isinstance(then_val.type, ir.PointerType)
                and isinstance(then_val.type.pointee, ir.LiteralStructType)
                and else_open {
                self.builder.position_at_end(else_end_bb);
                else_val = self._box_value_tuple(
                    self._coerce_tuple_to_struct(else_val, then_val.type.pointee)
                );
                else_end_bb = self.builder.block;
            } elif isinstance(then_val.type, ir.LiteralStructType)
                and isinstance(else_val.type, ir.PointerType)
                and isinstance(else_val.type.pointee, ir.LiteralStructType)
                and then_open {
                self.builder.position_at_end(then_end_bb);
                then_val = self._box_value_tuple(
                    self._coerce_tuple_to_struct(then_val, else_val.type.pointee)
                );
                then_end_bb = self.builder.block;
            }
        }
        if then_val.type != else_val.type {
            _opt_tup = self._optional_tuple_meet_type(nd, then_val, else_val);
            if _opt_tup is not None {
                if then_open {
                    self.builder.position_at_end(then_end_bb);
                    then_val = self._meet_optional_tuple_side(then_val, _opt_tup);
                    then_end_bb = self.builder.block;
                }
                if else_open {
                    self.builder.position_at_end(else_end_bb);
                    else_val = self._meet_optional_tuple_side(else_val, _opt_tup);
                    else_end_bb = self.builder.block;
                }
            }
        }
        if then_val.type != else_val.type {
            _uni_ty = self._unify_repr_lowering([then_val.type, else_val.type]);
            if _uni_ty is not None and then_val.type != _uni_ty and then_open {
                self.builder.position_at_end(then_end_bb);
                then_val = self._coerce_type(then_val, _uni_ty);
                then_end_bb = self.builder.block;
            }
            if _uni_ty is not None and else_val.type != _uni_ty and else_open {
                self.builder.position_at_end(else_end_bb);
                else_val = self._coerce_type(else_val, _uni_ty);
                else_end_bb = self.builder.block;
            }
        }
    }
    owns_result = (then_val is not None and self._is_owned(then_val))
        or (else_val is not None and self._is_owned(else_val));
    if then_open {
        self.builder.position_at_end(then_end_bb);
        if owns_result and then_val is not None {
            then_val = self._ternary_keep(then_val);
            then_end_bb = self.builder.block;
        }
        self.builder.branch(merge_bb);
    }
    if else_open {
        self.builder.position_at_end(else_end_bb);
        if owns_result and else_val is not None {
            else_val = self._ternary_keep(else_val);
            else_end_bb = self.builder.block;
        }
        self.builder.branch(merge_bb);
    }
    self.builder.position_at_end(merge_bb);
    if then_val is None or else_val is None {
        return None;
    }
    if isinstance(then_val.type, ir.VoidType)
        and isinstance(else_val.type, ir.VoidType) {
        return then_val;
    }
    phi = self.builder.phi(then_val.type, name="ternary.result");
    phi.add_incoming(then_val, then_end_bb);
    phi.add_incoming(else_val, else_end_bb);
    return self._mark_owned(phi) if owns_result else phi;
}

impl NaIRGenPass._ternary_keep(value: ir.Value) -> ir.Value {
    if self._is_owned(value) {
        return value;
    }
    if not self._nogc_headerless() {
        self._emit_take_ref(value, op="ternary_keep");
        return value;
    }
    if self._is_bytes_value(value) {
        return self._bytes_from_raw(
            self._bytes_data_ptr(value), self._bytes_len_val(value)
        );
    }
    if value.type == ir.IntType(8).as_pointer() {
        return self._mark_owned(
            self._call_str_dup(self.builder, value, name="ternary.copy")
        );
    }
    if self._str_desc_ty is not None and value.type == self._str_desc_ty {
        if self.str_new_fn is None {
            self._emit_str_len_helpers();
        }
        copied = self.builder.call(
            self.str_new_fn,
            [
                self.builder.extract_value(value, 0, name="ternary.data"),
                self.builder.extract_value(value, 1, name="ternary.len")
            ],
            name="ternary.copy"
        );
        return self._mark_owned(self._coerce_type(copied, self._str_desc_ty));
    }
    self._emit_take_ref(value, op="ternary_keep");
    return value;
}

impl NaIRGenPass._object_meet_type(nd: uni.Expr) -> (ir.Type | None) {
    if nd.type is None {
        return None;
    }
    _lowered = self._lower_type(nd.type);
    if not isinstance(_lowered, ir.PointerType)
        or not isinstance(_lowered.pointee, ir.IdentifiedStructType)
        or self._ptr_box_kind(_lowered) not in (2, 6) {
        return None;
    }
    return _lowered;
}

impl NaIRGenPass._optional_tuple_meet_type(
    nd: uni.Expr, then_val: ir.Value, else_val: ir.Value
) -> (ir.Type | None) {
    _tuple_and_none = (
        isinstance(then_val.type, ir.LiteralStructType)
        and self._is_null_ptr_const(else_val)
    )
        or (
            isinstance(else_val.type, ir.LiteralStructType)
            and self._is_null_ptr_const(then_val)
        );
    if not _tuple_and_none or nd.type is None {
        return None;
    }
    _lowered = self._lower_type(nd.type);
    _payload = self._opt_payload_of(_lowered) if _lowered is not None else None;
    if isinstance(_payload, ir.PointerType)
        and isinstance(_payload.pointee, ir.LiteralStructType) {
        return _payload;
    }
    return None;
}

impl NaIRGenPass._meet_optional_tuple_side(
    value: ir.Value, target: ir.Type
) -> ir.Value {
    if self._is_null_ptr_const(value) {
        return ir.Constant(target, None);
    }
    if isinstance(value.type, ir.LiteralStructType)
        and isinstance(target, ir.PointerType)
        and isinstance(target.pointee, ir.LiteralStructType) {
        return self._box_value_tuple(
            self._coerce_tuple_to_struct(value, target.pointee)
        );
    }
    return value;
}

impl NaIRGenPass._recast_object(value: ir.Value, target: ir.Type) -> ir.Value {
    _cast = self.builder.bitcast(value, target, name="obj.meet");
    return self._mark_owned(_cast) if self._is_owned(value) else _cast;
}

impl NaIRGenPass._codegen_atom_trailer(nd: uni.AtomTrailer) -> (ir.Value | None) {
    if nd.is_null_ok
        and not isinstance(nd.right, uni.FilterCompr)
        and self._null_safe_on_value(nd.target) {
        return self._codegen_null_safe_trailer(nd);
    }
    return self._codegen_plain_trailer(nd);
}

impl NaIRGenPass._null_safe_on_value(target: uni.Expr) -> bool {
    inner: uni.UniNode = target;
    if isinstance(inner, uni.CfgExpr) {
        inner = inner.expr;
    }
    if not isinstance(inner, uni.Name) or inner.sym is None {
        return True;
    }
    kind = inner.sym.sym_type;
    if kind == SymbolType.MODULE
        or kind == SymbolType.OBJECT_ARCH
        or kind == SymbolType.NODE_ARCH
        or kind == SymbolType.EDGE_ARCH
        or kind == SymbolType.WALKER_ARCH
        or kind == SymbolType.ENUM_ARCH
        or kind == SymbolType.TYPE {
        return False;
    }
    return True;
}

impl NaIRGenPass._codegen_null_safe_trailer(nd: uni.AtomTrailer) -> (ir.Value | None) {
    recv = self._codegen_expr(nd.target);
    if recv is None {
        return None;
    }
    b = self.builder;
    is_none: (ir.Value | None) = None;
    if self._opt_payload_of(recv.type) is not None {
        is_none = b.icmp_unsigned(
            "==",
            b.extract_value(recv, 0, name="nullsafe.tag"),
            ir.Constant(ir.IntType(8), 0),
            name="nullsafe.isnone"
        );
    } elif self._is_jacval_ty(recv.type) {
        is_none = self._jacval_is_none(recv, False);
    } elif isinstance(recv.type, ir.PointerType) {
        is_none = b.icmp_unsigned(
            "==", recv, ir.Constant(recv.type, None), name="nullsafe.isnone"
        );
    }
    saved_node = self._bound_expr_node;
    saved_value = self._bound_expr_value;
    saved_trailer = self._null_safe_trailer;
    some_bb: (ir.Block | None) = None;
    none_bb: (ir.Block | None) = None;
    if is_none is not None {
        fn = b.block.function;
        some_bb = fn.append_basic_block(name="nullsafe.some");
        none_bb = fn.append_basic_block(name="nullsafe.none");
        b.cbranch(is_none, none_bb, some_bb);
        b.position_at_end(some_bb);
    }
    self._bound_expr_node = nd.target;
    self._bound_expr_value = recv;
    self._null_safe_trailer = nd;
    found = self._codegen_plain_trailer(nd);
    self._bound_expr_node = saved_node;
    self._bound_expr_value = saved_value;
    self._null_safe_trailer = saved_trailer;
    if found is None or none_bb is None {
        return found;
    }
    result_type = self._null_safe_type(found.type);
    owned = self._is_owned(found);
    some_value = found
        if result_type == found.type
        else self._coerce_type(found, result_type);
    some_end = b.block;
    done_bb = some_end.function.append_basic_block(name="nullsafe.done");
    b.branch(done_bb);
    b.position_at_end(none_bb);
    none_value = self._null_safe_none(result_type);
    none_end = b.block;
    b.branch(done_bb);
    b.position_at_end(done_bb);
    result = b.phi(result_type, name="nullsafe.value");
    result.add_incoming(some_value, some_end);
    result.add_incoming(none_value, none_end);
    if owned {
        return self._mark_owned(result);
    }
    return result;
}

impl NaIRGenPass._null_safe_type(found: ir.Type) -> ir.Type {
    if self._opt_payload_of(found) is not None
        or self._is_jacval_ty(found)
        or isinstance(found, ir.PointerType) {
        return found;
    }
    return self._jac_optional_type(found);
}

impl NaIRGenPass._null_safe_none(result_type: ir.Type) -> ir.Value {
    if self._is_jacval_ty(result_type) {
        return self._box_to_jacval(ir.Constant(ir.IntType(8).as_pointer(), None));
    }
    return ir.Constant(result_type, None);
}

impl NaIRGenPass._null_safe_field_load(
    field_ptr: ir.Value, field_name: str
) -> ir.Value {
    b = self.builder;
    fn = b.block.function;
    hit_bb = fn.append_basic_block(name="nullsafe.field.hit");
    miss_bb = fn.append_basic_block(name="nullsafe.field.miss");
    done_bb = fn.append_basic_block(name="nullsafe.field.done");
    b.cbranch(
        b.icmp_unsigned(
            "==", field_ptr, ir.Constant(field_ptr.type, None), name="nullsafe.missing"
        ),
        miss_bb,
        hit_bb
    );
    b.position_at_end(hit_bb);
    loaded = b.load(field_ptr, name=f"field.{field_name}");
    result_type = self._null_safe_type(loaded.type);
    hit_value = loaded
        if result_type == loaded.type
        else self._coerce_type(loaded, result_type);
    hit_end = b.block;
    b.branch(done_bb);
    b.position_at_end(miss_bb);
    miss_value = self._null_safe_none(result_type);
    miss_end = b.block;
    b.branch(done_bb);
    b.position_at_end(done_bb);
    result = b.phi(result_type, name=f"nullsafe.field.{field_name}");
    result.add_incoming(hit_value, hit_end);
    result.add_incoming(miss_value, miss_end);
    return result;
}

impl NaIRGenPass._codegen_plain_trailer(nd: uni.AtomTrailer) -> (ir.Value | None) {
    if isinstance(nd.right, uni.FilterCompr) {
        return self._codegen_chained_filter(nd);
    }
    (_c_handled, _c_val) = self._codegen_c_interop_trailer(nd);
    if _c_handled {
        return _c_val;
    }
    if nd.is_attr {
        target_name = self._get_name(nd.target);
        right_name = self._get_name(nd.right);

        if target_name is not None
            and right_name is not None
            and target_name not in self.local_vars {
            _bound = self._codegen_sized_bound(target_name, right_name);
            if _bound is not None {
                return _bound;
            }
        }

        _cls_name = self._codegen_class_name(nd);
        if _cls_name is not None {
            return _cls_name;
        }
        if right_name == "__class__" {
            _cls_of = self._codegen_type_of(nd.target);
            if _cls_of is not None {
                return _cls_of;
            }
        }
        if self._module_class_name(nd) is not None {
            _cls_ref = self._codegen_class_ref(nd);
            if _cls_ref is not None {
                return _cls_ref;
            }
        }

        _cf_member = self._codegen_class_form_enum_member(nd);
        if _cf_member is not None {
            return _cf_member;
        }

        if right_name == "value" or right_name == "name" {
            import from jaclang.compiler.passes.layout_pass {
                class_form_enum_member,
                class_form_enum_scalar
            }
            _cf_owner = class_form_enum_member(
                nd.target.type if isinstance(nd.target, uni.Expr) else None
            );
            if _cf_owner is not None {
                if right_name == "value" {
                    return self._codegen_class_form_enum_member(nd.target);
                }
                return self._make_global_string(
                    _cf_owner[2], name_prefix=".cfenum.name"
                );
            }
            if right_name == "value"
                and isinstance(nd.target, uni.Expr)
                and class_form_enum_scalar(nd.target.type) is not None {
                return self._codegen_expr(nd.target);
            }
        }

        if (right_name == "value" or right_name == "name")
            and isinstance(nd.target, uni.AtomTrailer)
            and nd.target.is_attr {
            mem_enum = self._get_name(nd.target.target);
            mem_name = self._get_name(nd.target.right);

            if mem_enum is not None
                and mem_name is not None
                and f"{mem_enum}.{mem_name}" not in self.enum_values {
                _al_nd = nd.target.target;
                if isinstance(_al_nd, uni.Name)
                    and _al_nd.sym is not None
                    and _al_nd.sym.decl is not None {
                    _al_of = _al_nd.sym.decl.name_of;
                    if _al_of is not None
                        and isinstance(_al_of.parent, uni.ModuleItem)
                        and isinstance(_al_of.parent.name, uni.Name) {
                        _al_orig = _al_of.parent.name.value;
                        if f"{_al_orig}.{mem_name}" not in self.enum_values {
                            self._codegen_enum_layout(_al_orig, None);
                        }
                        if f"{_al_orig}.{mem_name}" in self.enum_values {
                            mem_enum = _al_orig;
                        }
                    }
                }
            }
            if mem_enum is not None
                and mem_name is not None
                and f"{mem_enum}.{mem_name}" in self.enum_values {
                member_val: ir.Value | None = self.enum_values[
                    f"{mem_enum}.{mem_name}"
                ];
                if mem_enum in self.enum_string_values {
                    return self._wrap_enum_str(
                        self._codegen_enum_value_lookup(
                            mem_enum, member_val, use_name=(right_name == "name")
                        )
                    );
                }

                if right_name == "value" {
                    return member_val;
                }

                ordinal = self.enum_member_ordinal.get(f"{mem_enum}.{mem_name}");
                if ordinal is not None {
                    return self._wrap_enum_str(
                        self._codegen_enum_value_lookup(
                            mem_enum,
                            ir.Constant(ir.IntType(64), ordinal),
                            use_name=True
                        )
                    );
                }
            }
        }
        if right_name is not None and (right_name == "value" or right_name == "name") {
            _re_tk = self._type_key_of(nd.target);
            if _re_tk is not None {
                _re_tk = _re_tk.replace(" ", "").split(".")[-1];
                if _re_tk in self.enum_string_values {
                    _re_ord = self._codegen_expr(nd.target);
                    if _re_ord is not None {
                        return self._wrap_enum_str(
                            self._codegen_enum_value_lookup(
                                _re_tk, _re_ord, use_name=(right_name == "name")
                            )
                        );
                    }
                } elif right_name == "value" and _re_tk in self.enum_name_arrays {
                    return self._codegen_expr(nd.target);
                }
            }
        }
        if right_name is not None and (right_name == "value" or right_name == "name") {
            _mt_tk = self._type_key_of(nd.target);
            if _mt_tk is not None {
                _mt_tk = _mt_tk.replace(" ", "");
            }
            if _mt_tk is not None and _mt_tk.startswith("type[") and "]." in _mt_tk {
                _mt_cls = _mt_tk[5:_mt_tk.index("]")];
                _mt_mem = _mt_tk.split("].", 1)[1];
                if right_name == "name" {
                    return self._make_global_string(_mt_mem);
                }
            }
        }
        import from jaclang.compiler.symbol_utils { imported_module_name }
        module_name = imported_module_name(nd.target);
        if module_name is not None {
            target_name = module_name;
        }
        if target_name is not None and right_name is not None {
            if (
                module_name == "sys"
                and self._native_stdlib_modules
                and "sys" in self._native_stdlib_modules
            ) {
                if right_name == "argv" {
                    return self._emit_sys_argv();
                }
                if right_name == "platform" {
                    return self._emit_platform_name();
                }
                if right_name == "maxsize" {
                    return ir.Constant(ir.IntType(64), 0x7FFFFFFFFFFFFFFF);
                }
                if right_name == "byteorder" {
                    layout = str(self.llvm_module.data_layout or "");
                    return self._make_global_string(
                        "big" if layout.startswith("E") else "little"
                    );
                }
                if right_name == "stdout" or right_name == "stderr" {
                    return self._emit_sys_stream(right_name);
                }
            }

            if (
                module_name == "os"
                and self._native_stdlib_modules
                and "os" in self._native_stdlib_modules
            ) {
                _oc = self._emit_os_const(right_name);
                if _oc is not None {
                    return _oc;
                }
            }

            if (
                module_name is not None
                and module_name in self._native_module_imports
                and right_name in self.global_vars
            ) {
                return self.builder.load(
                    self.global_vars[right_name], name=f"modglob.{right_name}"
                );
            }

            full_name = f"{target_name}.{right_name}";
            if full_name in self.enum_values {
                return self.enum_values[full_name];
            }
            if isinstance(nd.target, uni.Name)
                and nd.target.sym is not None
                and nd.target.sym.decl is not None {
                _mv_of = nd.target.sym.decl.name_of;
                if _mv_of is not None
                    and isinstance(_mv_of.parent, uni.ModuleItem)
                    and isinstance(_mv_of.parent.name, uni.Name) {
                    _mv_orig = _mv_of.parent.name.value;
                    _mv_full = f"{_mv_orig}.{right_name}";
                    if _mv_full not in self.enum_values {
                        self._codegen_enum_layout(_mv_orig, None);
                    }
                    if _mv_full in self.enum_values {
                        return self.enum_values[_mv_full];
                    }
                }
            }
            _tk_alias = self._type_key_of(nd.target);
            if _tk_alias is not None {
                _tk_alias = _tk_alias.replace(" ", "");
            }
            if _tk_alias is not None
                and _tk_alias.startswith("type[")
                and _tk_alias.endswith("]") {
                _real_cls = _tk_alias[5:-1];
                _real_full = f"{_real_cls}.{right_name}";
                if _real_full not in self.enum_values {
                    self._codegen_enum_layout(_real_cls, None);
                }
                if _real_full in self.enum_values {
                    return self.enum_values[_real_full];
                }
                if _real_cls in self.struct_types
                    and _real_cls not in self.local_vars {
                    if self._is_runtime_class_value(nd.target) {
                        _dyn_sf = self._codegen_class_value_static(
                            nd.target, _real_cls, right_name
                        );
                        if _dyn_sf is not None {
                            return _dyn_sf;
                        }
                    }
                    for _rcn in self._mro_of(_real_cls) {
                        _rsf = f"{_rcn}.{right_name}";
                        if _rsf in self.static_fields {
                            return self.builder.load(
                                self.static_fields[_rsf], name=f"sfld.{right_name}"
                            );
                        }
                    }
                }
            }

            _sf_cls = self._arch_ref_key(nd.target) or target_name;
            if (_sf_cls in self.struct_types and target_name not in self.local_vars) {
                for _cn in self._mro_of(_sf_cls) {
                    _sf = f"{_cn}.{right_name}";
                    if _sf in self.static_fields {
                        return self.builder.load(
                            self.static_fields[_sf], name=f"sfld.{right_name}"
                        );
                    }
                }
            }

            if (right_name == "value" or right_name == "name") {
                enum_name = self._enum_name_of(nd.target);
                if enum_name is not None and enum_name in self.enum_types {
                    member_val = self._codegen_expr(nd.target);
                    if member_val is not None {
                        return self._codegen_enum_attr_runtime(
                            enum_name, member_val, right_name == "name"
                        );
                    }
                }
            }
        }

        if right_name is not None {
            _property_parts = self._receiver_union_parts(nd);
            obj_val = self._codegen_expr(nd.target);
            if obj_val is None {
                return None;
            }
            if right_name in ("real", "imag")
                and obj_val.type == self.complex_struct_type.as_pointer() {
                i32 = ir.IntType(32);
                z0 = ir.Constant(i32, 0);
                fidx = ir.Constant(i32, 0 if right_name == "real" else 1);
                ptr = self.builder.gep(
                    obj_val, [z0, fidx], name=f"complex.{right_name}.ptr"
                );
                return self.builder.load(ptr, name=f"complex.{right_name}");
            }
            if _property_parts is not None
                and any(
                    self._accessor_slot_of(part, right_name, "property") is not None
                    for part in _property_parts
                )
                and all(
                    self._accessor_slot_of(part, right_name, "property") is not None
                        or right_name in self.struct_field_indices.get(part, {})
                    for part in _property_parts
                ) {
                return self._codegen_union_member(
                    obj_val, right_name, nd, _property_parts
                );
            }
            _fa_type_name = self._struct_name_of(nd.target);
            if _fa_type_name is not None {
                type_name: str | None = _fa_type_name;
                _fa_idx = self.struct_field_indices.get(type_name);
                _fa_get = self._accessor_slot_of(type_name, right_name, "property");
                if (
                    _fa_get is None
                    and (_fa_idx is None or right_name not in _fa_idx)
                    and self._pyb_base_of(type_name) is not None
                ) {
                    return self._codegen_pyb_field_load(
                        nd, self._opt_unwrap_attr(obj_val), right_name
                    );
                }
            } else {
                type_name = self._infer_type_name(obj_val);
            }
            if type_name is not None
                and right_name not in self.struct_field_indices.get(type_name, {})
                and self._accessor_slot_of(type_name, right_name, "property") is None
                and self._resolve_method(type_name, right_name) is not None {
                _recv = self._opt_unwrap_attr(obj_val);
                if self._is_owned(obj_val) {
                    self._mark_owned(_recv);
                }
                bound = self._emit_bound_method_value(_recv, type_name, right_name);
                if bound is not None {
                    return bound;
                }
            }
            if type_name is not None {
                value = self._read_field_or_refuse(nd, obj_val, right_name, type_name);

                if right_name not in self.struct_field_inline.get(type_name, set()) {
                    return self._finish_borrowed_read(obj_val, value);
                }
                return value;
            }
        }
    }

    if nd.is_attr and target_name is not None and right_name is not None {
        _slice_field_map: dict[(str, int)] = {"start": 0, "stop": 1, "step": 2};
        if (
            self._type_key_of(nd.target) == "slice" and right_name in _slice_field_map
        ) {
            obj_val = self._codegen_expr(nd.target);
            if obj_val is not None {
                i32 = ir.IntType(32);
                z0 = ir.Constant(i32, 0);
                fidx = ir.Constant(i32, _slice_field_map[right_name]);
                ptr = self.builder.gep(
                    obj_val, [z0, fidx], name=f"slice.{right_name}.ptr"
                );
                return self.builder.load(ptr, name=f"slice.{right_name}");
            }
        }
    }

    if not nd.is_attr
        and isinstance(nd.right, uni.IndexSlice)
        and nd.right.slices
        and nd.right.is_range {
        target_name = self._get_name(nd.target);
        slices: list[uni.Slice] = nd.right.slices or [];
        if slices {
            s = slices[0];

            _slice_list_spec = self._list_spec_of(nd.target);
            if _slice_list_spec is not None {
                target_val = self._codegen_expr(nd.target);
                target_val = self._opt_unwrap_subscript(
                    self._str_norm_optional(target_val)
                );
                if target_val is not None {
                    _shape = self._infer_list_elem_type(target_val);
                    elem_type_name: str | None = _shape
                        if _shape is not None
                        else _slice_list_spec;
                    result = self._codegen_list_slice(target_val, s, elem_type_name);
                    if result is not None {
                        return self._finish_borrowed_read(target_val, result);
                    }
                }
            } else {
                target_val = self._opt_unwrap_subscript(self._codegen_expr(nd.target));
                if target_val is not None
                    and self._str_desc_ty is not None
                    and target_val.type == self._str_desc_ty {
                    result = self._codegen_string_slice(target_val, s, nd.target);
                    if result is not None {
                        return self._finish_borrowed_read(target_val, result);
                    }
                }
                target_val = self._str_norm_optional(target_val);
                if target_val is not None {
                    i8p = ir.IntType(8).as_pointer();
                    if self._is_bytes_value(target_val) {
                        result = self._codegen_bytes_slice(target_val, s);
                        if result is not None {
                            return self._finish_borrowed_read(target_val, result);
                        }
                    } elif target_val.type == i8p {
                        result = self._codegen_string_slice(target_val, s, nd.target);
                        if result is not None {
                            return self._finish_borrowed_read(target_val, result);
                        }
                    } else {
                        elem_type_name = self._infer_list_elem_type(target_val);
                        if elem_type_name is not None {
                            result = self._codegen_list_slice(
                                target_val, s, elem_type_name
                            );
                            if result is not None {
                                return self._finish_borrowed_read(target_val, result);
                            }
                        }
                    }
                }
            }
        }
        self.emit(
            E5092,
            node_override=nd,
            kind="slice",
            name=self._get_name(nd.target) or "<expr>",
            help_text="Only lists, strings and bytes slice natively; a slice of any other receiver (a tuple, an untyped value, an object) has no native lowering. Convert the receiver to a list first, or move this code to a @sv/Python context."
        );
        return None;
    }

    if not nd.is_attr and isinstance(nd.right, uni.IndexSlice) and nd.right.slices {
        _sub_enum = self._enum_class_target(nd.target);
        if _sub_enum is not None {
            return self._codegen_enum_subscript(nd, _sub_enum);
        }
        target_name = self._get_name(nd.target);

        _idx_list_spec = self._list_spec_of(nd.target)
            if target_name is not None
            else None;
        if _idx_list_spec is not None {
            target_val = self._codegen_expr(nd.target);
            target_val = self._opt_unwrap_subscript(
                self._str_norm_optional(target_val)
            );
            if target_val is not None {
                _shape = self._infer_list_elem_type(target_val);
                elem_type_name = _shape if _shape is not None else _idx_list_spec;
                slices: list[uni.Slice] = nd.right.slices or [];
                if slices {
                    idx_node = slices[0];
                    idx_val = self._codegen_expr(idx_node);
                    if idx_val is None and idx_node?.start {
                        idx_val = self._codegen_expr(idx_node.start);
                    }
                    if idx_val is not None {
                        result = self._codegen_index(
                            target_val, idx_val, elem_type_name
                        );

                        result = self._restore_list_read(result, nd.target);
                        return self._finish_borrowed_read(target_val, result);
                    }
                }
            }
        } else {
            target_val = self._codegen_expr(nd.target);
            if target_val is not None
                and self._str_desc_ty is not None
                and target_val.type == self._str_desc_ty {
                _dslices: list[uni.Slice] = nd.right.slices or [];
                if _dslices {
                    _didx_node = _dslices[0];
                    _didx_val = self._codegen_expr(_didx_node);
                    if _didx_val is None and _didx_node?.start {
                        _didx_val = self._codegen_expr(_didx_node.start);
                    }
                    if _didx_val is not None {
                        _ddata = self.builder.extract_value(
                            target_val,
                            0 if self._nogc_headerless() else 1,
                            name="chr.data"
                        );
                        _dlen = self.builder.extract_value(
                            target_val,
                            1 if self._nogc_headerless() else 2,
                            name="chr.len"
                        );
                        result = self._codegen_string_index(
                            _ddata,
                            _didx_val,
                            len_val=_dlen,
                            root_val=_ddata
                                if self._nogc_headerless()
                                else self.builder.extract_value(
                                    target_val, 0, name="chr.root"
                                )
                        );
                        return self._finish_borrowed_read(target_val, result);
                    }
                }
            }
            target_val = self._opt_unwrap_subscript(
                self._str_norm_optional(target_val)
            );
            if target_val is not None {
                if self?.jacval_type and target_val.type == self.jacval_type {
                    _any_slices: list[uni.Slice] = nd.right.slices or [];
                    if _any_slices {
                        _any_idx_node = _any_slices[0];
                        _any_key = self._codegen_expr(_any_idx_node);
                        if _any_key is None and _any_idx_node?.start {
                            _any_key = self._codegen_expr(_any_idx_node.start);
                        }
                        if _any_key is not None {
                            _any_res = self._codegen_any_subscript(
                                target_val, _any_key
                            );
                            if _any_res is not None {
                                return _any_res;
                            }
                        }
                    }
                }

                if self._is_bytes_value(target_val) {
                    slices: list[uni.Slice] = nd.right.slices or [];
                    if slices {
                        idx_node = slices[0];
                        idx_val = self._codegen_expr(idx_node);
                        if idx_val is None and idx_node?.start {
                            idx_val = self._codegen_expr(idx_node.start);
                        }
                        if idx_val is not None {
                            return self._codegen_bytes_index(target_val, idx_val);
                        }
                    }
                }

                i8p = ir.IntType(8).as_pointer();
                if target_val.type == i8p {
                    is_known_list = self._list_spec_of(nd.target) is not None;
                    if not is_known_list {
                        slices: list[uni.Slice] = nd.right.slices or [];
                        if slices {
                            idx_node = slices[0];
                            idx_val = self._codegen_expr(idx_node);
                            if idx_val is None and idx_node?.start {
                                idx_val = self._codegen_expr(idx_node.start);
                            }
                            if idx_val is not None
                                and isinstance(idx_val.type, ir.IntType) {
                                return self._codegen_string_index(
                                    target_val,
                                    idx_val,
                                    len_val=self._call_str_len(
                                        self.builder, target_val, name="chr.len"
                                    )
                                );
                            }
                            if idx_val is not None {
                                _sub_tk = self._type_key_of(nd.target) or "unknown";
                                self.emit(
                                    E5092,
                                    node_override=nd.target,
                                    kind="expression",
                                    name="subscript of an element-erased collection",
                                    help_text="An untyped pointer is subscripted "
                                    "with a non-integer key. The only layout the "
                                    "emitter can read out of a bare pointer is a "
                                    "string, and a string is indexed by integers, "
                                    "so this target is a container whose declared "
                                    f"type ({_sub_tk}) never reached its own "
                                    "layout -- usually one read out of an "
                                    "enclosing container that stores its entries "
                                    "untyped. Indexing it as a string would read "
                                    "the header bytes. Bind the container to a "
                                    "directly-typed local, or annotate it, so its "
                                    "own layout reaches this subscript."
                                );
                                return None;
                            }
                        }
                    }
                }

                elem_type_name = self._infer_list_elem_type(target_val);
                if elem_type_name is not None {
                    slices: list[uni.Slice] = nd.right.slices or [];
                    if slices {
                        idx_node = slices[0];
                        idx_val = self._codegen_expr(idx_node);
                        if idx_val is None and idx_node?.start {
                            idx_val = self._codegen_expr(idx_node.start);
                        }
                        if idx_val is not None {
                            result = self._codegen_index(
                                target_val, idx_val, elem_type_name
                            );

                            result = self._restore_list_read(result, nd.target);
                            return self._finish_borrowed_read(target_val, result);
                        }
                    }
                }

                _rd_sname: (str | None) = self._struct_ptr_pointee_name(target_val);
                if _rd_sname is not None {
                    slices: list[uni.Slice] = nd.right.slices or [];
                    if slices {
                        idx_node = slices[0];
                        idx_val = self._codegen_expr(idx_node);
                        if idx_val is None and idx_node?.start {
                            idx_val = self._codegen_expr(idx_node.start);
                        }
                        if idx_val is not None {
                            return self._struct_array_elem_ptr(target_val, idx_val);
                        }
                    }
                }

                tsub_struct: (ir.LiteralStructType | None) = None;
                if isinstance(target_val.type, ir.LiteralStructType) {
                    tsub_struct = target_val.type;
                } elif isinstance(target_val.type, ir.PointerType)
                    and isinstance(target_val.type.pointee, ir.LiteralStructType) {
                    tsub_struct = target_val.type.pointee;
                }
                if tsub_struct is not None {
                    slices: list[uni.Slice] = nd.right.slices or [];
                    if slices {
                        idx_node = slices[0];
                        idx_val = self._codegen_expr(idx_node);
                        if idx_val is None and idx_node?.start {
                            idx_val = self._codegen_expr(idx_node.start);
                        }
                        if idx_val is not None {
                            _tup_item = self._codegen_tuple_index(
                                target_val, idx_val, tsub_struct
                            );

                            if _tup_item is not None
                                and isinstance(target_val.type, ir.PointerType) {
                                return self._finish_borrowed_read(
                                    target_val, _tup_item
                                );
                            }
                            return _tup_item;
                        }
                    }
                }

                dict_type_info = self._infer_dict_type(target_val);
                if dict_type_info is not None {
                    (key_type_name, val_type_name) = dict_type_info;
                    slices: list[uni.Slice] = nd.right.slices or [];
                    if slices {
                        idx_node = slices[0];
                        key_val = self._codegen_expr(idx_node);
                        if key_val is None and idx_node?.start {
                            key_val = self._codegen_expr(idx_node.start);
                        }
                        if key_val is not None {
                            _dk_nd = idx_node.start if idx_node?.start else idx_node;
                            return self._codegen_dict_access(
                                target_val,
                                key_val,
                                key_type_name,
                                val_type_name,
                                key_node=_dk_nd,
                                collection=nd.target
                            );
                        }
                    }
                }
            }
        }

        dict_type_key = self._dict_key_of(nd.target);
        if dict_type_key is not None {
            parts = dict_type_key.split(":");
            if len(parts) == 2 {
                (key_type_name, val_type_name) = (parts[0], parts[1]);
                target_val = self._codegen_expr(nd.target);
                target_val = self._str_norm_optional(target_val);
                if target_val is not None {
                    slices: list[uni.Slice] = nd.right.slices or [];
                    if slices {
                        idx_node = slices[0];
                        key_val = self._codegen_expr(idx_node);
                        if key_val is None and idx_node?.start {
                            key_val = self._codegen_expr(idx_node.start);
                        }
                        if key_val is not None {
                            _dk_nd = idx_node.start if idx_node?.start else idx_node;
                            return self._codegen_dict_access(
                                target_val,
                                key_val,
                                key_type_name,
                                val_type_name,
                                key_node=_dk_nd,
                                collection=nd.target
                            );
                        }
                    }
                }
            }
        }
    }

    self.emit(
        E5092,
        node_override=nd,
        kind="attribute access" if nd.is_attr else "subscript/index access",
        name=(self._get_name(nd.right) or "<expr>")
            if nd.is_attr
            else (self._get_name(nd.target) or "<expr>"),
        help_text="The receiver's type could not be resolved to a native struct/container layout, so the access lowered to no code. Give the value a concrete native type, or move this code to a @sv/Python context."
    );
    return None;
}

impl NaIRGenPass._infer_dict_type(val: ir.Value) -> (tuple[str, str] | None) {
    if not isinstance(val.type, ir.PointerType) {
        return None;
    }
    for (dict_key, dtype) in self.dict_types.items() {
        if val.type == dtype.as_pointer() {
            parts = dict_key.split(":");
            if len(parts) == 2 {
                return (parts[0], parts[1]);
            }
        }
    }
    return None;
}

impl NaIRGenPass._ct_type_param_owner(nd: uni.Name) -> (str | None) {
    sym = nd.sym;
    if sym is None {
        return None;
    }
    owner = sym.decl.name_of;
    if not (isinstance(owner, uni.TypeParam) and owner.is_comptime) {
        return None;
    }
    arch = owner.enclosing_decl(uni.Archetype);
    return self._arch_key(arch) if arch is not None else None;
}

impl NaIRGenPass._final_variant_value(
    nd: uni.Name, value: uni.Expr
) -> (uni.Expr | None) {
    import os;

    mod = value.find_parent_of_type(uni.Module);
    if mod is None or mod.loc is None or not mod.loc.mod_path {
        return value;
    }
    variant = real_path(native_variant_of(mod.loc.mod_path));
    if variant == real_path(mod.loc.mod_path) {
        return value;
    }
    variant_mod = self.prog.mod.hub.get(variant);
    if variant_mod is None {
        return None;
    }
    for gv in variant_mod.get_all_sub_nodes(uni.GlobalVars) {
        for assign in gv.assignments {
            target = assign.target[0] if len(assign.target) == 1 else None;
            if isinstance(target, uni.Name) and target.sym_name == nd.sym_name {
                return final_glob_value(target);
            }
        }
    }
    return None;
}

impl NaIRGenPass._final_scalar_value(
    nd: uni.Name, value_type: ir.Type
) -> (ir.Value | None) {
    value = final_glob_value(nd);
    if value is None {
        return None;
    }
    value = self._final_variant_value(nd, value);
    if value is None {
        return None;
    }
    (ok, folded) = c_scalar_constant(value);
    if not ok {
        return None;
    }
    if isinstance(value_type, ir.IntType)
        and value_type.width > 1
        and isinstance(folded, int)
        and not isinstance(folded, bool) {
        return ir.Constant(value_type, _signed_repr(value_type.width, folded));
    }
    if isinstance(value_type, (ir.DoubleType, ir.FloatType)) {
        if isinstance(folded, float) {
            return ir.Constant(value_type, folded);
        }
        if isinstance(folded, int) and not isinstance(folded, bool) {
            return ir.Constant(value_type, float(int(folded)));
        }
    }
    return None;
}

impl _class_typed_operand(
    pass_ref: NaIRGenPass, value: ir.Value, origin: uni.UniNode
) -> ir.Value {
    if value.type != ir.IntType(8).as_pointer() or isinstance(value, ir.Constant) {
        return value;
    }
    class_name = pass_ref._struct_name_of(origin);
    if class_name is None {
        return value;
    }
    class_type = pass_ref.struct_types.get(class_name);
    if class_type is None {
        return value;
    }
    typed = pass_ref.builder.bitcast(value, class_type.as_pointer(), name="cmp.typed");
    return typed;
}

impl NaIRGenPass._literal_destination(nd: uni.Int) -> (str | None) {
    dest = nd.coerce_to;
    up: (uni.UniNode | None) = nd.parent;
    while dest is None
        and (
            isinstance(up, uni.AtomUnit)
            or (
                isinstance(up, uni.UnaryExpr)
                and isinstance(up.op, uni.Token)
                and up.op.name in (Tok.PLUS, Tok.MINUS)
            )
        ) {
        dest = up.coerce_to;
        up = up.parent;
    }
    return dest;
}
