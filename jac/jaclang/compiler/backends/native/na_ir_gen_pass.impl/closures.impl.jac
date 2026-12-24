impl NaIRGenPass._scan_closure_escapes(
    nd: uni.UniNode, body: Sequence[uni.UniNode]
) -> None {
    if not body {
        return;
    }
    direct_names: list[uni.Name] = [];
    for nm in nd.element_sub_nodes(uni.Name) {
        if nm.enclosing_frame is nd {
            direct_names.append(nm);
        }
    }
    for sub in nd.element_sub_nodes(uni.Ability) {
        if sub.enclosing_frame is not nd or self._ability_is_generator(sub) {
            continue;
        }
        sname = sub.name_ref.sym_name if sub.name_ref else None;
        if sname is None {
            continue;
        }
        escapes = False;
        for nm in direct_names {
            if nm.value != sname {
                continue;
            }
            _np = nm.parent;
            if not (isinstance(_np, uni.FuncCall) and _np.target is nm) {
                escapes = True;
                break;
            }
        }
        if not escapes {
            continue;
        }
        for cap_sym in sub.get_enclosing_captures() {
            if frame_owns(nd, cap_sym) {
                self.closure_cell_vars.add(cap_sym.sym_name);
            }
        }
    }
    for lam in nd.element_sub_nodes(uni.LambdaExpr) {
        if lam.enclosing_frame is not nd {
            continue;
        }
        for cap_sym in lam.captures {
            if frame_owns(nd, cap_sym) {
                self.closure_cell_vars.add(cap_sym.sym_name);
            }
        }
    }
}

impl NaIRGenPass._closure_sig_struct(
    fnty: ir.FunctionType
) -> tuple[str, ir.IdentifiedStructType, ir.FunctionType] {
    key = str(fnty);
    _existing = self._closure_sig_keys.get(key);
    if _existing is not None {
        (st, fnty_env) = self.closure_sig_registry[_existing];
        return (_existing, st, fnty_env);
    }
    self._closure_uid += 1;
    name = f"JacClosure.{self._closure_uid}";
    i64 = ir.IntType(64);
    i8p: any = ir.IntType(8).as_pointer();
    self._register_iter_struct(name, ["fn", "env", "boxed"], [i64, i8p, i64]);
    fnty_env = ir.FunctionType(fnty.return_type, list(fnty.args) + [i8p]);
    st = self.struct_types[name];
    self.closure_sig_registry[name] = (st, fnty_env);
    self._closure_sig_keys[key] = name;
    return (name, st, fnty_env);
}

impl NaIRGenPass._wrap_fn_as_closure_value(val: ir.Value) -> ir.Value {
    fnty: (ir.FunctionType | None) = None;
    if isinstance(val.type, ir.FunctionType) {
        fnty = val.type;
    } elif isinstance(val.type, ir.PointerType)
        and isinstance(val.type.pointee, ir.FunctionType) {
        fnty = val.type.pointee;
    }
    if fnty is None {
        return val;
    }
    (_, sig_st, _) = self._closure_sig_struct(fnty);
    return self._coerce_type(val, sig_st.as_pointer());
}

impl NaIRGenPass._closure_struct_of(val_type: ir.Type) -> (str | None) {
    if not isinstance(val_type, ir.PointerType) {
        return None;
    }
    pname: any = val_type.pointee?.name;
    if pname is not None and pname in self.closure_sig_registry {
        return pname;
    }
    return None;
}

impl NaIRGenPass._static_fn_closure(
    closure_name: str, fn: ir.Function, boxed_sig: str = ""
) -> ir.Value {
    i8p = ir.IntType(8).as_pointer();
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    st = self.struct_types[closure_name];
    key = f"__jac_fnclos.{closure_name}.{fn.name}";
    if key in self.llvm_module.globals {
        holder = self.llvm_module.get_global(key);
    } else {
        holder_ty = ir.LiteralStructType([i64, i8p, i64, i64, st]);
        holder = ir.GlobalVariable(self.llvm_module, holder_ty, name=key);
        self._static_closure_fns[holder.name] = fn;
        holder.linkage = "private";
        holder.initializer = ir.Constant(
            holder_ty,
            [
                ir.Constant(i64, 0),
                ir.Constant(i8p, None),
                ir.Constant(i64, RC_SENTINEL),
                ir.Constant(i64, 0),
                ir.Constant(
                    st,
                    [
                        fn.ptrtoint(i64),
                        ir.Constant(i8p, None),
                        self._closure_boxed_slot_value(
                            boxed_sig or closure_name, fn.name
                        )
                    ]
                )
            ]
        );
    }
    return self.builder.gep(
        holder, [ir.Constant(i32, 0), ir.Constant(i32, 4)], name="clos.static"
    );
}

impl NaIRGenPass._adapt_closure(
    val: ir.Value, src_name: str, dst_name: str
) -> ir.Value {
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    i8p = ir.IntType(8).as_pointer();
    (src_st, src_fnty) = self.closure_sig_registry[src_name];
    (dst_st, dst_fnty) = self.closure_sig_registry[dst_name];
    src_args = list(src_fnty.args)[:-1];
    dst_args = list(dst_fnty.args)[:-1];
    if len(src_args) != len(dst_args) {
        self.emit(
            E5092,
            kind="Callable value",
            name=f"function of {len(src_args)} arguments as a Callable of {len(
                dst_args
            )}",
            help_text="A function stored in a `Callable` is called with the arguments the `Callable` declares, and a bare `Callable` declares none. Give the `Callable` the function's parameter list, for example `Callable[[int], int]`."
        );
        return ir.Constant(dst_st.as_pointer(), None);
    }
    key = f"__jac_adapt.{src_name}.{dst_name}";
    adapter: (ir.Function | None) = self.closure_thunks.get(key);
    if adapter is None {
        adapter = ir.Function(self.llvm_module, dst_fnty, name=key);
        adapter.linkage = "private";
        saved_builder = self._builder;
        self._builder = ir.IRBuilder(adapter.append_basic_block("entry"));
        inner = self.builder.bitcast(
            adapter.args[-1], src_st.as_pointer(), name="adapt.src"
        );
        fn_i64 = self.builder.load(
            self.builder.gep(inner, [ir.Constant(i32, 0), ir.Constant(i32, 0)]),
            name="adapt.fn.i64"
        );
        env = self.builder.load(
            self.builder.gep(inner, [ir.Constant(i32, 0), ir.Constant(i32, 1)]),
            name="adapt.env"
        );
        given = list(adapter.args)[:-1];
        call_args = [
            self._coerce_type(arg, src_args[i]) for (i, arg) in enumerate(given)
        ];
        temps = [
            conv
            for (conv, arg) in zip(call_args, given)
            if conv is not arg
        ];
        call_args.append(env);
        fn_ptr = self.builder.inttoptr(fn_i64, src_fnty.as_pointer(), name="adapt.fn");
        ret_ty = dst_fnty.return_type;
        res: (ir.Value | None) = None;
        if isinstance(src_fnty.return_type, ir.VoidType) {
            self.builder.call(fn_ptr, call_args);
        } else {
            res = self._mark_reference_owned(
                self.builder.call(fn_ptr, call_args, name="adapt.call")
            );
        }
        self._release_owned_args(temps, op="adapt_arg");
        if isinstance(ret_ty, ir.VoidType) {
            if res is not None {
                self._release_owned_args([res], op="adapt_result");
            }
            self.builder.ret_void();
        } elif res is None {
            none_val: ir.Value = ir.Constant(ret_ty, None);
            if self.jacval_type is not None and ret_ty == self.jacval_type {
                none_val = self.builder.insert_value(
                    none_val, ir.Constant(ir.IntType(8), 8), 0, name="adapt.none"
                );
            }
            self.builder.ret(none_val);
        } else {
            self.builder.ret(self._coerce_type(res, ret_ty));
        }
        self._builder = saved_builder;
        self.closure_thunks[key] = adapter;
    }
    if self.rc_alloc_fn is None {
        self._emit_rc_helpers();
    }
    clos = self._alloc_iter_struct(dst_name);
    self.builder.store(
        self.builder.ptrtoint(adapter, i64, name="adapt.fn.i64"),
        self.builder.gep(clos, [ir.Constant(i32, 0), ir.Constant(i32, 0)])
    );
    if not self._is_owned(val) {
        self._emit_take_ref(val, op="adapt_closure");
    }
    self.builder.store(
        self.builder.bitcast(val, i8p, name="adapt.env"),
        self.builder.gep(clos, [ir.Constant(i32, 0), ir.Constant(i32, 1)])
    );
    self.builder.store(
        self._closure_boxed_slot_value(dst_name),
        self.builder.gep(clos, [ir.Constant(i32, 0), ir.Constant(i32, 2)])
    );
    return self._mark_owned(clos);
}

impl NaIRGenPass._fn_identity_struct -> str {
    name = "JacFnIdentity";
    if name not in self.struct_types {
        self._register_iter_struct(name, ["id"], [ir.IntType(64)]);
    }
    return name;
}

impl NaIRGenPass._fn_identity_slot(fn: ir.Function) -> (str | None) {
    if self._nogc_headerless()
        or self._nested_fn_frames.get(fn.name) is not self.builder.function {
        return None;
    }
    _gen = self._gen_ctx;
    if _gen is not None and self.builder.function is _gen.resume_fn {
        return None;
    }
    name = f"fn.identity.{fn.name}";
    if name not in self.local_vars {
        self.local_vars[name] = self._entry_alloca(
            self.struct_types[self._fn_identity_struct()].as_pointer(), name
        );
    }
    return name;
}

impl NaIRGenPass._fn_value_env(fn: ir.Function) -> (ir.Value | None) {
    if fn.name not in self._fresh_fn_values {
        return None;
    }
    i8p = ir.IntType(8).as_pointer();
    if fn.name not in self._nested_fn_frames {
        return self.builder.bitcast(
            self._alloc_iter_struct(self._fn_identity_struct()),
            i8p,
            name="clos.wrap.id"
        );
    }
    slot_name = self._fn_identity_slot(fn);
    if slot_name is None {
        return None;
    }
    slot = self.local_vars[slot_name];
    func = self.builder.function;
    open_bb = func.append_basic_block(name="fn.id.open");
    ready_bb = func.append_basic_block(name="fn.id.ready");
    self.builder.cbranch(
        self.builder.icmp_unsigned(
            "==",
            self.builder.load(slot, name="fn.id.cur"),
            ir.Constant(slot.pointee_type, None),
            name="fn.id.unset"
        ),
        open_bb,
        ready_bb
    );
    self.builder.position_at_end(open_bb);
    self.builder.store(self._alloc_iter_struct(self._fn_identity_struct()), slot);
    self.builder.branch(ready_bb);
    self.builder.position_at_end(ready_bb);
    env = self.builder.load(slot, name="fn.id");
    self._emit_rc_retain(env, op="fn_identity", loc="");
    return self.builder.bitcast(env, i8p, name="clos.wrap.id");
}

impl NaIRGenPass._callable_signature_of(val_type: ir.Type) -> (ir.FunctionType | None) {
    closure_name = self._closure_struct_of(val_type);
    if closure_name is not None {
        (_, signature) = self.closure_sig_registry[closure_name];
        return ir.FunctionType(signature.return_type, list(signature.args)[:-1]);
    }
    if isinstance(val_type, ir.PointerType)
        and isinstance(val_type.pointee, ir.FunctionType) {
        return val_type.pointee;
    }
    return None;
}

impl NaIRGenPass._closure_cell_struct(slot_type: ir.Type) -> str {
    key = str(slot_type);
    _existing = self._closure_cell_structs.get(key);
    if _existing is not None {
        return _existing;
    }
    self._closure_uid += 1;
    name = f"JacCell.{self._closure_uid}";
    self._register_iter_struct(name, ["val"], [slot_type]);
    self._closure_cell_structs[key] = name;
    return name;
}

impl NaIRGenPass._emit_closure_cell(var_name: str, slot_type: ir.Type) -> ir.Value {
    if self.rc_alloc_fn is None {
        self._emit_rc_helpers();
    }
    cell_name = self._closure_cell_struct(slot_type);
    i32 = ir.IntType(32);
    func = self.builder.function;
    _gc = self._gen_ctx;
    if _gc is not None and func is _gc.resume_fn {
        _cell_st = self.struct_types[cell_name];
        cell_ptr_ty: ir.Type = _cell_st.as_pointer();
        handle_slot = self._entry_alloca(cell_ptr_ty, f"__cell_{var_name}");
        (_sn, _soff, _st) = _gc.slots[-1];
        _gc.cell_inits.append(
            NativeGeneratorCellInit(
                name=var_name, cell_name=cell_name, slot_off=_soff, val_type=slot_type
            )
        );
        entry_block = func.entry_basic_block;
        cur_block = self.builder.block;
        self.builder.position_at_end(entry_block);
        _gen_cell = self.builder.load(handle_slot, name=f"cellh.{var_name}");
        _gen_slot = self.builder.gep(
            _gen_cell,
            [ir.Constant(i32, 0), ir.Constant(i32, 0)],
            name=f"cell.{var_name}"
        );
        self.builder.position_at_end(cur_block);
        self.closure_cell_handles[var_name] = _gen_cell;
        return _gen_slot;
    }
    entry_block = func.entry_basic_block;
    cur_block = self.builder.block;
    if entry_block.instructions {
        self.builder.position_before(entry_block.instructions[0]);
    } else {
        self.builder.position_at_start(entry_block);
    }
    cell = self._alloc_iter_struct(cell_name);
    slot = self.builder.gep(
        cell, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name=f"cell.{var_name}"
    );
    if isinstance(slot_type, ir.IntType) {
        self.builder.store(ir.Constant(slot_type, 0), slot);
    } elif isinstance(slot_type, (ir.DoubleType, ir.FloatType)) {
        self.builder.store(ir.Constant(slot_type, 0.0), slot);
    } else {
        self.builder.store(ir.Constant(slot_type, None), slot);
    }
    self.builder.position_at_end(cur_block);
    self.closure_cell_handles[var_name] = cell;
    return slot;
}

impl NaIRGenPass._emit_closure_thunk(
    target_fn: ir.Function,
    declared_count: int,
    cap_info: list[tuple[str, str, ir.Type]]
) -> ir.Function {
    i8p = ir.IntType(8).as_pointer();
    i32 = ir.IntType(32);
    self._closure_uid += 1;
    env_name = f"JacClosureEnv.{self._closure_uid}";
    field_names: list[str] = [];
    field_types: list[ir.Type] = [];
    links = self.closure_pass_links.get(target_fn.name, {});
    for (cname, cmode, hidden_ty) in cap_info {
        slot_ty: ir.Type = hidden_ty;
        if cmode == "ptr" {
            assert isinstance(hidden_ty, ir.PointerType);
            _cap_pointee = hidden_ty.pointee;
            assert _cap_pointee is not None;
            slot_ty = _cap_pointee;
        }
        cell_name = self._closure_cell_struct(slot_ty);
        if cname in links {
            cell_name = self._pass_link_struct(cell_name);
        }
        field_names.append(cname);
        field_types.append(self.struct_types[cell_name].as_pointer());
    }
    self._register_iter_struct(env_name, field_names, field_types);

    fnty = target_fn.function_type;
    declared = list(fnty.args)[:declared_count];
    thunk_ty = ir.FunctionType(fnty.return_type, declared + [i8p]);
    thunk: ir.Function = ir.Function(
        self.llvm_module, thunk_ty, name=f"__jac_closure_{target_fn.name}"
    );
    thunk.linkage = "private";
    thunk.args[-1].name = "env";

    saved_builder = self._builder;
    self._builder = ir.IRBuilder(thunk.append_basic_block("entry"));
    _env_st = self.struct_types[env_name];
    envp = self.builder.bitcast(thunk.args[-1], _env_st.as_pointer(), name="env.typed");
    call_args: list[ir.Value] = [];
    for _declared_arg in list(thunk.args)[:-1] {
        call_args.append(_declared_arg);
    }
    for (i, _cap) in enumerate(cap_info) {
        (cname, cmode, _hidden_ty) = _cap;
        fslot = self.builder.gep(
            envp, [ir.Constant(i32, 0), ir.Constant(i32, i)], name=f"env.{cname}"
        );
        cell = self.builder.load(fslot, name=f"cell.{cname}");
        if cname in links {
            cell = self.builder.load(
                self.builder.gep(
                    cell,
                    [ir.Constant(i32, 0), ir.Constant(i32, 0)],
                    name=f"pass.{cname}.cell"
                ),
                name=f"pass.{cname}"
            );
        }
        vslot = self.builder.gep(
            cell, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name=f"cellv.{cname}"
        );
        if cmode == "ptr" {
            call_args.append(vslot);
        } else {
            call_args.append(self.builder.load(vslot, name=f"capv.{cname}"));
        }
    }
    if isinstance(thunk_ty.return_type, ir.VoidType) {
        self.builder.call(target_fn, call_args);
        self.builder.ret_void();
    } else {
        res = self.builder.call(target_fn, call_args, name="clos.inner");
        self.builder.ret(res);
    }
    self._builder = saved_builder;
    thunk.jac_env_struct = env_name;
    return thunk;
}

impl NaIRGenPass._emit_closure_pair(
    target_fn: ir.Function,
    declared_fnty: ir.FunctionType,
    cap_info: list[tuple[str, str, ir.Type]]
) -> (ir.Value | None) {
    rebinds = self.closure_rebinds.get(target_fn.name, set());
    for (cname, _cmode, _ht) in cap_info {
        if cname not in self.closure_cell_handles
            and (cname not in rebinds or cname not in self.local_vars) {
            return None;
        }
    }
    if self.rc_alloc_fn is None {
        self._emit_rc_helpers();
    }
    i8p = ir.IntType(8).as_pointer();
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    (sig_name, _sig_st, _fnty_env) = self._closure_sig_struct(declared_fnty);
    _tname = target_fn.name;
    _cached_thunk = self.closure_thunks.get(_tname);
    if _cached_thunk is None {
        _cached_thunk = self._emit_closure_thunk(
            target_fn, len(declared_fnty.args), cap_info
        );
        self.closure_thunks[_tname] = _cached_thunk;
    }
    thunk: ir.Function = _cached_thunk;
    env_name = thunk.jac_env_struct;
    assert env_name is not None;
    env_field_types = self.struct_field_types[env_name];
    links = self.closure_pass_links.get(target_fn.name, {});
    env = self._alloc_iter_struct(env_name);
    for (i, _cap) in enumerate(cap_info) {
        cname = _cap[0];
        if cname in rebinds and cname not in self.closure_cell_handles {
            fresh_ty = env_field_types[cname];
            assert isinstance(fresh_ty, ir.PointerType);
            fresh_struct = fresh_ty.pointee;
            assert isinstance(fresh_struct, ir.IdentifiedStructType);
            fresh = self._alloc_iter_struct(fresh_struct.name);
            current = self.builder.load(self.local_vars[cname], name=f"rebind.{cname}");
            self.builder.store(
                current,
                self.builder.gep(
                    fresh,
                    [ir.Constant(i32, 0), ir.Constant(i32, 0)],
                    name=f"rebind.{cname}.slot"
                )
            );
            self._emit_take_ref(current, op="closure_rebind", loc="");
            self.builder.store(
                fresh,
                self.builder.gep(
                    env,
                    [ir.Constant(i32, 0), ir.Constant(i32, i)],
                    name=f"envf.{cname}"
                )
            );
            continue;
        }
        cell = self.closure_cell_handles[cname];
        if cname in links {
            held = self._current_pass_link(links[cname]);
            if held is not None {
                cell = held;
            }
        }
        fty: ir.Type = env_field_types[cname];
        cellv = cell
            if cell.type == fty
            else self.builder.bitcast(cell, fty, name=f"cellc.{cname}");
        fslot = self.builder.gep(
            env, [ir.Constant(i32, 0), ir.Constant(i32, i)], name=f"envf.{cname}"
        );
        self.builder.store(cellv, fslot);
        self._emit_rc_retain(cell, op="closure_env", loc="");
    }
    clos = self._alloc_iter_struct(sig_name);
    fn_slot = self.builder.gep(
        clos, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="clos.fn.slot"
    );
    self.builder.store(self.builder.ptrtoint(thunk, i64, name="clos.fn"), fn_slot);
    env_slot = self.builder.gep(
        clos, [ir.Constant(i32, 0), ir.Constant(i32, 1)], name="clos.env.slot"
    );
    self.builder.store(self.builder.bitcast(env, i8p, name="clos.env.i8"), env_slot);
    self.builder.store(
        self._closure_boxed_slot_value(sig_name, target_fn.name),
        self.builder.gep(
            clos, [ir.Constant(i32, 0), ir.Constant(i32, 2)], name="clos.boxed.slot"
        )
    );
    self._mark_owned(clos);
    return clos;
}

impl NaIRGenPass._emit_closure_value(
    var_name: str, nd: uni.UniNode
) -> (ir.Value | None) {
    cap_entry = self.scope.closure(var_name);
    if cap_entry is None {
        return None;
    }
    (fn, caps) = cap_entry;
    declared_count = len(fn.args) - len(caps);
    if declared_count < 0 {
        return None;
    }
    fnty = fn.function_type;
    declared_fnty = ir.FunctionType(fnty.return_type, list(fnty.args)[:declared_count]);
    cap_info: list[tuple[str, str, ir.Type]] = [];
    for (i, _cap) in enumerate(caps) {
        (cname, cmode) = _cap;
        cap_info.append((cname, cmode, fnty.args[declared_count + i]));
    }
    return self._emit_closure_pair(fn, declared_fnty, cap_info);
}

impl NaIRGenPass._emit_closure_escape_error(var_name: str, nd: uni.UniNode) -> None {
    self.emit(
        E5092,
        node_override=nd,
        kind="expression",
        name=f"'{var_name}' (capturing closure used as a value)",
        help_text="This closure's captured variables could not be promoted to shared heap cells in this frame (e.g. the capture is itself borrowed from an outer function, or the closure is a generator), so it can only be called directly here. Move the captured state into this frame, or use an object holding the state."
    );
}

impl NaIRGenPass._codegen_closure_call(
    nd: uni.FuncCall,
    clos_val: ir.Value,
    struct_name: str,
    none_guard: (ir.Value | None) = None
) -> (ir.Value | None) {
    (_st, fnty_env) = self.closure_sig_registry[struct_name];
    i32 = ir.IntType(32);
    declared = list(fnty_env.args)[:-1];
    _passed0 = list(nd.params or []);
    if (len(_passed0) > len(declared) or struct_name in self._gradual_closure_sigs)
        and not any(isinstance(p, uni.KWPair) for p in _passed0) {
        _boxed = self._codegen_boxed_call(nd, clos_val);
        if _boxed is not None {
            return _boxed;
        }
    }
    held: (str | None) = None;
    _gen = self._gen_ctx;
    if isinstance(clos_val.type, ir.PointerType)
        and self._is_owned(clos_val)
        and not self._nogc_headerless()
        and not (_gen is not None and self.builder.function is _gen.resume_fn) {
        held = f"ccall.held.{self._loop_coll_seq}";
        self._loop_coll_seq += 1;
        held_slot = self._entry_alloca(clos_val.type, held);
        self.local_vars[held] = held_slot;
        self._emit_rc_release_simple(
            self._mark_owned(self.builder.load(held_slot, name="ccall.held.old")),
            op="ccall_target"
        );
        self.builder.store(clos_val, held_slot);
    }
    passed = list(nd.params or []);
    if any(isinstance(p, uni.KWPair) for p in passed) or len(passed) > len(declared) {
        self.emit(
            E5092,
            node_override=nd,
            kind="call through a value",
            name=self._get_name(nd.target) or "callable",
            help_text="A `Callable` value is called natively with its declared "
            "positional arguments only; keywords or extra arguments would be lost."
        );
        return None;
    }
    raw_args: list[ir.Value] = [];
    for p in passed {
        v = self._codegen_expr(p);
        if v is not None {
            raw_args.append(v);
        }
    }
    coerced: list[ir.Value] = [];
    for (i, a) in enumerate(raw_args) {
        if i < len(declared) {
            conv = self._coerce_type(a, declared[i]);
            coerced.append(conv);
            if conv is not a
                and self._is_owned(conv)
                and self._closure_struct_of(conv.type) is not None {
                raw_args[i] = conv;
            }
        } else {
            coerced.append(a);
        }
    }
    while len(coerced) < len(declared) {
        coerced.append(self._default_arg_fallback(declared[len(coerced)]));
    }
    if none_guard is not None {
        self._emit_runtime_raise(
            none_guard,
            "TypeError",
            "'NoneType' object is not callable",
            release_on_error=raw_args
        );
    }
    fn_slot = self.builder.gep(
        clos_val, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="ccall.fn.slot"
    );
    fn_i64 = self.builder.load(fn_slot, name="ccall.fn.i64");
    fn_ptr = self.builder.inttoptr(fn_i64, fnty_env.as_pointer(), name="ccall.fn");
    env_slot = self.builder.gep(
        clos_val, [ir.Constant(i32, 0), ir.Constant(i32, 1)], name="ccall.env.slot"
    );
    env = self.builder.load(env_slot, name="ccall.env");
    result: any = None;
    if isinstance(fnty_env.return_type, ir.VoidType) {
        result = self.builder.call(fn_ptr, coerced + [env]);
    } else {
        result = self.builder.call(fn_ptr, coerced + [env], name="ccall");
    }
    for a in raw_args {
        if isinstance(a.type, ir.PointerType) and self._is_owned(a) {
            self._emit_rc_release_simple(a, op="ccall_arg", loc="");
        }
    }
    if held is not None {
        self._release_loop_coll_slot(held, op="ccall_target");
    } elif isinstance(clos_val.type, ir.PointerType) and self._is_owned(clos_val) {
        self._emit_rc_release_simple(clos_val, op="ccall_target", loc="");
    }
    return result;
}

impl NaIRGenPass._bound_method_owner(
    type_name: str, method_name: str, fnty: ir.FunctionType
) -> str {
    owner = type_name;
    guard = 0;
    while guard < 64 and self._arch_has_vtable(owner) {
        guard += 1;
        lay = self._arch_layout(owner);
        if lay is None {
            break;
        }
        if not lay.parents {
            break;
        }
        up = lay.parents[0];
        up_lay = self._arch_layout(up);
        if up_lay is None {
            break;
        }
        up_fn = self._resolve_method(up, method_name);
        if up_fn is None {
            break;
        }
        if up not in self.struct_types
            or not up_lay.has_vtable
            or method_name not in up_lay.method_index {
            break;
        }
        up_ty = up_fn.function_type;
        if self._is_static_method_func(up_fn)
            or up_ty.return_type != fnty.return_type
            or list(up_ty.args)[1:] != list(fnty.args)[1:] {
            break;
        }
        owner = up;
    }
    return owner;
}

impl NaIRGenPass._emit_bound_method_value(
    receiver: ir.Value, type_name: str, method_name: str
) -> (ir.Value | None) {
    func = self._resolve_method(type_name, method_name);
    struct_t = self.struct_types.get(type_name);
    if func is None or struct_t is None {
        return None;
    }
    if self._is_static_method_func(func) {
        self._release_owned_args([receiver], op="bound_static_recv");
        return self._wrap_fn_as_closure_value(func);
    }
    if not isinstance(receiver.type, ir.PointerType) {
        return None;
    }
    self._emit_runtime_raise(
        self.builder.icmp_unsigned(
            "==", receiver, ir.Constant(receiver.type, None), name="bound.recv.null"
        ),
        "AttributeError",
        f"'NoneType' object has no attribute '{method_name}'"
    );
    if self.rc_alloc_fn is None {
        self._emit_rc_helpers();
    }
    i8p = ir.IntType(8).as_pointer();
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    fnty = func.function_type;
    declared_fnty = ir.FunctionType(fnty.return_type, list(fnty.args)[1:]);
    (sig_name, _sig_st, fnty_env) = self._closure_sig_struct(declared_fnty);
    owner = self._bound_method_owner(type_name, method_name, fnty);
    owner_fn = self._resolve_method(owner, method_name);
    owner_st = self.struct_types.get(owner);
    if owner_fn is not None and owner_st is not None {
        type_name = owner;
        func = owner_fn;
        struct_t = owner_st;
    }
    thunk_key = f"__jac_bound.{type_name}.{method_name}";
    thunk: (ir.Function | None) = self.closure_thunks.get(thunk_key);
    if thunk is None {
        thunk = ir.Function(self.llvm_module, fnty_env, name=thunk_key);
        thunk.linkage = "private";
        thunk.args[-1].name = "self_env";
        saved_builder = self._builder;
        self._builder = ir.IRBuilder(thunk.append_basic_block("entry"));
        recv = self.builder.bitcast(
            thunk.args[-1], struct_t.as_pointer(), name="bound.self"
        );
        call_args: list[ir.Value] = [recv] + list(thunk.args)[:-1];
        result: (ir.Value | None) = None;
        if self._arch_has_vtable(type_name) {
            result = self._codegen_virtual_call(
                recv, method_name, call_args, type_name
            );
        }
        if result is None {
            coerced = [
                self._coerce_type(a, func.args[i].type)
                for (i, a) in enumerate(call_args)
            ];
            result = self.builder.call(func, coerced, name="bound.call");
        }
        if isinstance(fnty_env.return_type, ir.VoidType) {
            self.builder.ret_void();
        } else {
            self.builder.ret(self._coerce_type(result, fnty_env.return_type));
        }
        self._builder = saved_builder;
        self.closure_thunks[thunk_key] = thunk;
    }
    clos = self._alloc_iter_struct(sig_name);
    fn_slot = self.builder.gep(
        clos, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="bound.fn.slot"
    );
    self.builder.store(self.builder.ptrtoint(thunk, i64, name="bound.fn"), fn_slot);
    env_slot = self.builder.gep(
        clos, [ir.Constant(i32, 0), ir.Constant(i32, 1)], name="bound.env.slot"
    );
    self._emit_take_ref(receiver, op="bound_method");
    self.builder.store(self.builder.bitcast(receiver, i8p, name="bound.env"), env_slot);
    self.builder.store(
        self._closure_boxed_slot_value(sig_name, func.name),
        self.builder.gep(
            clos, [ir.Constant(i32, 0), ir.Constant(i32, 2)], name="bound.boxed.slot"
        )
    );
    self._mark_owned(clos);
    return clos;
}

impl NaIRGenPass._register_pass_links(
    closure: uni.UniNode, target_fn: ir.Function
) -> None {
    links = self.loop_links.of_closure(closure);
    if links {
        by_name: dict[str, PassLink] = {};
        for link in links {
            by_name[link.sym.sym_name] = link;
        }
        self.closure_pass_links[target_fn.name] = by_name;
    }
    rebinds = self.loop_links.rebinds_of(closure);
    if rebinds {
        names: set[str] = set();
        for sym in rebinds {
            names.add(sym.sym_name);
        }
        self.closure_rebinds[target_fn.name] = names;
    }
}

impl NaIRGenPass._pass_link_struct(cell_name: str) -> str {
    existing = self._pass_link_structs.get(cell_name);
    if existing is not None {
        return existing;
    }
    self._closure_uid += 1;
    name = f"JacPassLink.{self._closure_uid}";
    self._register_iter_struct(
        name, ["cell"], [self.struct_types[cell_name].as_pointer()]
    );
    self._pass_link_structs[cell_name] = name;
    return name;
}

impl NaIRGenPass._current_pass_link(link: PassLink) -> (ir.Value | None) {
    var_name = link.sym.sym_name;
    cell = self.closure_cell_handles.get(var_name);
    if cell is None or not isinstance(cell.type, ir.PointerType) {
        return None;
    }
    cell_struct = cell.type.pointee;
    if not isinstance(cell_struct, ir.IdentifiedStructType) {
        return None;
    }
    if self.rc_alloc_fn is None {
        self._emit_rc_helpers();
    }
    link_name = self._pass_link_struct(cell_struct.name);
    link_ty = self.struct_types[link_name].as_pointer();
    func = self.builder.function;
    slot_key = f"{func.name}.pass.{link.index}";
    made_slot = self._pass_link_slots.get(slot_key);
    slot: ir.Value;
    if made_slot is None {
        slot = self._entry_alloca(link_ty, f".pass.{link.index}");
        self.local_vars[f".pass.{link.index}"] = slot;
        self._pass_link_slots[slot_key] = (slot, link_name, cell_struct.name);
    } else {
        slot = made_slot[0];
    }
    i32 = ir.IntType(32);
    current = self.builder.load(slot, name=f"pass.{var_name}");
    missing = self.builder.icmp_unsigned(
        "==", current, ir.Constant(link_ty, None), name=f"pass.{var_name}.missing"
    );
    open_bb = func.append_basic_block(name="pass.open");
    ready_bb = func.append_basic_block(name="pass.ready");
    self.builder.cbranch(missing, open_bb, ready_bb);
    self.builder.position_at_end(open_bb);
    made = self._alloc_iter_struct(link_name);
    self.builder.store(
        cell,
        self.builder.gep(
            made, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="pass.cell.slot"
        )
    );
    self._emit_rc_retain(cell, op="pass_link", loc="");
    self.builder.store(made, slot);
    self.builder.branch(ready_bb);
    self.builder.position_at_end(ready_bb);
    return self.builder.load(slot, name=f"pass.{var_name}.held");
}

impl NaIRGenPass._emit_pass_link_detaches(loop: (LoopStmt | None)) -> None {
    if loop is None or self._builder is None or self.builder.block.is_terminated {
        return;
    }
    i32 = ir.IntType(32);
    for link in self.loop_links.of_loop(loop) {
        func = self.builder.function;
        made = self._pass_link_slots.get(f"{func.name}.pass.{link.index}");
        if made is None {
            continue;
        }
        (slot, link_name, cell_name) = made;
        link_ty = self.struct_types[link_name].as_pointer();
        current = self.builder.load(slot, name="pass.current");
        present = self.builder.icmp_unsigned(
            "!=", current, ir.Constant(link_ty, None), name="pass.present"
        );
        detach_bb = func.append_basic_block(name="pass.detach");
        done_bb = func.append_basic_block(name="pass.detached");
        self.builder.cbranch(present, detach_bb, done_bb);
        self.builder.position_at_end(detach_bb);
        cell_slot = self.builder.gep(
            current, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="pass.cell.slot"
        );
        shared = self.builder.load(cell_slot, name="pass.shared");
        kept = self._alloc_iter_struct(cell_name);
        value = self.builder.load(
            self.builder.gep(
                shared, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="pass.val.slot"
            ),
            name="pass.val"
        );
        self.builder.store(
            value,
            self.builder.gep(
                kept, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="pass.kept.slot"
            )
        );
        self._emit_take_ref(value, op="pass_detach", loc="");
        self.builder.store(kept, cell_slot);
        self._emit_rc_release_typed(shared, op="pass_detach", loc="");
        self._emit_rc_release_typed(current, op="pass_detach", loc="");
        self.builder.store(ir.Constant(link_ty, None), slot);
        self.builder.branch(done_bb);
        self.builder.position_at_end(done_bb);
    }
}

impl NaIRGenPass._codegen_pass_body(loop: LoopStmt) -> None {
    if isinstance(loop.body, (list, tuple)) {
        self._codegen_body(loop.body);
    }
    self._emit_pass_link_detaches(loop);
}

impl NaIRGenPass._binding_slot(var_type: ir.Type, var_name: str) -> ir.Value {
    if var_name in self.closure_cell_vars
        and var_name not in self.closure_cell_handles {
        return self._emit_closure_cell(var_name, var_type);
    }
    return self._entry_alloca(var_type, var_name);
}

impl NaIRGenPass._closure_boxed_fn(
    sig_name: str, target: str = ""
) -> (ir.Function | None) {
    if self?.jacval_type is None {
        return None;
    }
    per_fn = bool(target) and self._fn_param_defaults(target) is not None;
    key = f"{sig_name}@{target}" if per_fn else sig_name;
    found = self._closure_boxed_fns.get(key);
    if found is not None {
        return found;
    }
    jv = self.jacval_type;
    fnty = ir.FunctionType(
        jv, [ir.IntType(8).as_pointer(), jv.as_pointer(), ir.IntType(64)]
    );
    adapter = ir.Function(
        self.llvm_module,
        fnty,
        name=f"__jac_clos_boxed.{sig_name}.{target}"
            if per_fn
            else f"__jac_clos_boxed.{sig_name}"
    );
    adapter.linkage = "private";
    self._closure_boxed_fns[key] = adapter;
    self._closure_boxed_specs[key] = (sig_name, target if per_fn else "");
    return adapter;
}

impl NaIRGenPass._closure_boxed_slot_value(
    sig_name: str, target: str = ""
) -> ir.Value {
    adapter = self._closure_boxed_fn(sig_name, target);
    if adapter is None {
        return ir.Constant(ir.IntType(64), 0);
    }
    return adapter.ptrtoint(ir.IntType(64));
}

impl NaIRGenPass._fn_param_defaults(fn_name: str) -> (list[(uni.Expr | None)] | None) {
    nd = self._fn_def_nodes.get(fn_name);
    sig: any = nd.signature if isinstance(nd, (uni.Ability, uni.LambdaExpr)) else None;
    if not isinstance(sig, uni.FuncSignature)
        or sig.varargs is not None
        or sig.kwargs is not None {
        return None;
    }
    defaults: list[(uni.Expr | None)] = [];
    for p in list(sig.posonly_params or []) + list(sig.params or []) {
        if p.unpack is not None {
            return None;
        }
        if p.name.sym_name == "self" and not defaults {
            continue;
        }
        defaults.append(p.value);
    }
    return defaults if any(d is not None for d in defaults) else None;
}

impl NaIRGenPass._jacval_crosses(t: ir.Type) -> bool {
    if self?.jacval_type is not None and t == self.jacval_type {
        return True;
    }
    if self._str_desc_ty is not None and t == self._str_desc_ty {
        return True;
    }
    return isinstance(t, (ir.IntType, ir.DoubleType, ir.FloatType, ir.PointerType));
}

impl NaIRGenPass._emit_closure_boxed_adapters -> None {
    pending = [
        key
        for (key, adapter) in self._closure_boxed_fns.items()
        if adapter.is_declaration
    ];
    while pending {
        for key in pending {
            (sig_name, target) = self._closure_boxed_specs[key];
            self._emit_closure_boxed_body(
                sig_name, target, self._closure_boxed_fns[key]
            );
        }
        pending = [
            key
            for (key, adapter) in self._closure_boxed_fns.items()
            if adapter.is_declaration
        ];
    }
}

impl NaIRGenPass._emit_closure_boxed_body(
    sig_name: str, target: str, adapter: ir.Function
) -> None {
    (st, fnty_env) = self.closure_sig_registry[sig_name];
    params = list(fnty_env.args)[:-1];
    ret_ty = fnty_env.return_type;
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    defaults: list[(uni.Expr | None)] = (
        self._fn_param_defaults(target) if target else None
    )
        or [];
    if len(defaults) != len(params) {
        defaults = [None for _ in params];
    }
    required = 0;
    while required < len(defaults) and defaults[required] is None {
        required += 1;
    }
    none_jv = ir.Constant(
        self.jacval_type, [ir.Constant(ir.IntType(8), 8), ir.Constant(i64, 0)]
    );
    state = self._enter_function(adapter);
    try {
        n = adapter.args[2];
        crosses = all(self._jacval_crosses(p) for p in params)
            and (isinstance(ret_ty, ir.VoidType) or self._jacval_crosses(ret_ty));
        if not crosses {
            self._emit_runtime_raise(
                ir.Constant(ir.IntType(1), 1),
                "TypeError",
                "this function's signature cannot be called through an untyped reference"
            );
            self.builder.ret(none_jv);
            return;
        }
        self._emit_runtime_raise(
            self.builder.or_(
                self.builder.icmp_signed("<", n, ir.Constant(i64, required)),
                self.builder.icmp_signed(">", n, ir.Constant(i64, len(params))),
                name="boxed.arity"
            ),
            "TypeError",
            f"function takes {len(params)} positional argument{''
                if len(params) == 1
                else 's'} but a different number were given"
        );
        clos = self.builder.bitcast(
            adapter.args[0], st.as_pointer(), name="boxed.clos"
        );
        fn_i64 = self.builder.load(
            self.builder.gep(clos, [ir.Constant(i32, 0), ir.Constant(i32, 0)]),
            name="boxed.fn.i64"
        );
        env = self.builder.load(
            self.builder.gep(clos, [ir.Constant(i32, 0), ir.Constant(i32, 1)]),
            name="boxed.env"
        );
        call_args: list[ir.Value] = [];
        held_defaults: list[str] = [];
        for (i, pt) in enumerate(params) {
            if i < required {
                jv = self.builder.load(
                    self.builder.gep(adapter.args[1], [ir.Constant(i64, i)]),
                    name=f"boxed.a{i}"
                );
                call_args.append(
                    jv if pt == self.jacval_type else self._coerce_type(jv, pt)
                );
                continue;
            }
            fallback = self._default_arg_fallback(pt);
            pre = self.builder.block;
            given_bb = self.builder.append_basic_block(f"boxed.a{i}.given");
            dflt_bb = self.builder.append_basic_block(f"boxed.a{i}.default");
            done_bb = self.builder.append_basic_block(f"boxed.a{i}.done");
            self.builder.cbranch(
                self.builder.icmp_signed("<", ir.Constant(i64, i), n), given_bb, dflt_bb
            );
            self.builder.position_at_end(given_bb);
            jv = self.builder.load(
                self.builder.gep(adapter.args[1], [ir.Constant(i64, i)]),
                name=f"boxed.a{i}"
            );
            given_v = jv if pt == self.jacval_type else self._coerce_type(jv, pt);
            given_end = self.builder.block;
            self.builder.branch(done_bb);
            self.builder.position_at_end(dflt_bb);
            mark = len(self.ctx.errors_had);
            dv: (ir.Value | None) = None;
            try {
                dv = self._codegen_expr(defaults[i]);
            } except Exception {
                dv = None;
            }
            if dv is None or len(self.ctx.errors_had) > mark {
                del self.ctx.errors_had[mark:];
                self._emit_runtime_raise(
                    ir.Constant(ir.IntType(1), 1),
                    "TypeError",
                    "a default argument cannot be evaluated through an untyped reference"
                );
                dv = fallback;
            } else {
                dv = self._coerce_type(dv, pt);
                dflt_held = self._hold_owned_temp(dv, f"boxed.d{i}");
                if dflt_held is not None {
                    held_defaults.append(dflt_held);
                }
            }
            dflt_end = self.builder.block;
            self.builder.branch(done_bb);
            self.builder.position_at_end(done_bb);
            merged = self.builder.phi(pt, name=f"boxed.v{i}");
            merged.add_incoming(given_v, given_end);
            merged.add_incoming(dv, dflt_end);
            call_args.append(merged);
        }
        fn_ptr = self.builder.inttoptr(fn_i64, fnty_env.as_pointer(), name="boxed.fn");
        res: any = None;
        if isinstance(ret_ty, ir.VoidType) {
            self.builder.call(fn_ptr, call_args + [env]);
        } else {
            res = self.builder.call(fn_ptr, call_args + [env], name="boxed.res");
        }
        for name in held_defaults {
            self._drop_held_temp(name);
        }
        self.builder.ret(none_jv if res is None else self._box_to_jacval(res));
    } finally {
        self._leave_function(state);
    }
}
