glob BOXED_CALL_UNKNOWN: int = 0,
     BOXED_CALL_STR: int = 1,
     BOXED_CALL_OBJ: int = 2,
     BOXED_CALL_CLOSURE: int = 3;

glob _RC_THREAD_SPAWN_FNS: frozenset[str] = frozenset(
         {"pthread_create", "thrd_create", "CreateThread", "_beginthreadex"}
     );

glob _NA_ABC_REDUCTIONS: dict[str, tuple[str, ...]] = {
         "Sequence": ("list", "tuple", "str", "bytes", "bytearray"),
         "MutableSequence": ("list", "bytearray"),
         "Mapping": ("dict", ),
         "MutableMapping": ("dict", ),
         "Set": ("set", "frozenset"),
         "AbstractSet": ("set", "frozenset"),
         "MutableSet": ("set", ),
         "ByteString": ("bytes", "bytearray")
     },
     _NA_ABC_OPAQUE: tuple[str, ...] = (
         "Iterable",
         "Iterator",
         "Reversible",
         "Generator",
         "Container",
         "Collection",
         "Sized",
         "Hashable",
         "Callable",
         "Awaitable",
         "Coroutine",
         "AsyncIterable",
         "AsyncIterator",
         "AsyncGenerator",
         "MappingView",
         "KeysView",
         "ItemsView",
         "ValuesView",
         "Buffer"
     );

impl NaIRGenPass._arch_alias_target(nd: (uni.UniNode | None)) -> (str | None) {
    if not isinstance(nd, uni.NameAtom) {
        return None;
    }
    _arch_key = self._arch_ref_key(nd);
    if _arch_key is not None {
        return _arch_key;
    }
    sym = nd.sym;
    if sym is None {
        return None;
    }
    d = sym.decl;
    if d is None {
        return None;
    }
    nof = d.name_of;
    if isinstance(nof, uni.Archetype) and nof.name.value != self._get_name(nd) {
        return nof.name.value;
    }
    par = d.parent;
    if isinstance(par, uni.ModuleItem) and par.alias is d {
        return self._get_name(par.name);
    }
    return None;
}

impl NaIRGenPass._erased_generic_ctor(nd: uni.FuncCall) -> (str | None) {
    _tgt = nd.target;
    if not isinstance(_tgt, uni.AtomTrailer)
        or _tgt.is_attr
        or not isinstance(_tgt.right, uni.IndexSlice) {
        return None;
    }
    if self._ct_ctor_slots(_tgt) {
        return self._arch_ref_key(_tgt.target) or self._get_name(_tgt.target);
    }
    _base_tk = self._type_key_of(_tgt.target);
    if _base_tk is None or not _base_tk.startswith("type[") {
        return None;
    }
    _tk = self._type_key_of(_tgt);
    if _tk is None or not _tk.startswith("type[") or not _tk.endswith("]") {
        return None;
    }
    return self._erased_arch_base(_tk[5:-1]);
}

impl NaIRGenPass._transfer_own_args(
    nd: uni.FuncCall,
    func: (ir.Function | None),
    args: list[ir.Value],
    release_args: list[ir.Value],
    offset: int = 0
) -> list[ir.Value] {
    _hl = self._nogc_headerless();
    if _hl and not self._nogc_owned_world() {
        return release_args;
    }
    _is_ctor = isinstance(nd.target, uni.Name)
        and (
            nd.target.sym_name in self.arch_ast_map
            or self._arch_alias_target(nd.target) in self.arch_ast_map
        );
    if _is_ctor and not _hl {
        return release_args;
    }
    _sig = None if _is_ctor else self._callee_sig_of(nd, func);
    _sig_params = _sig.get_parameters() if _sig is not None else [];
    _own_idx: set = set();
    if _is_ctor {
        for _oi in range(len(release_args)) {
            _own_idx.add(_oi);
        }
    } elif _sig is not None and len(_sig_params) + offset == len(release_args) {
        for (_oi, _op) in enumerate(_sig_params) {
            if _op.type_tag is not None
                and _op.type_tag.ownership == OwnershipKind.OWN {
                _own_idx.add(_oi + offset);
            }
        }
    }
    if not _own_idx {
        return release_args;
    }
    _param_idx: dict[str, int] = {};
    for (_pi2, _p2) in enumerate(_sig_params) {
        _param_idx[_p2.name.sym_name] = _pi2 + offset;
    }
    _pos = offset;
    for _pa in (nd.params or []) {
        _aidx = -1;
        _anode: (uni.Expr | None) = None;
        if isinstance(_pa, uni.KWPair) {
            _anode = _pa.value;
            _k = _pa.key.sym_name if _pa.key is not None else None;
            if _k is not None and _k in _param_idx {
                _aidx = _param_idx[_k];
            }
        } else {
            _anode = _pa;
            _aidx = _pos;
            _pos += 1;
        }
        if not (_is_ctor or _aidx in _own_idx) or not isinstance(_anode, uni.Name) {
            continue;
        }
        if (not _hl and not self._is_move_site(_anode))
            or _anode.sym_name in self.borrowed_vars {
            continue;
        }
        _salloca = self.local_vars.get(_anode.sym_name);
        if _salloca is None
            or not isinstance(_salloca.type, ir.PointerType)
            or not isinstance(_salloca.type.pointee, ir.PointerType) {
            continue;
        }
        self.builder.store(ir.Constant(_salloca.type.pointee, None), _salloca);
        if not _hl and 0 <= _aidx < len(args) {
            self._mark_owned(args[_aidx]);
        }
    }
    if not _hl {
        return release_args;
    }
    return [
        _rv
        for (_ri, _rv) in enumerate(release_args)
        if _ri not in _own_idx
    ];
}

impl NaIRGenPass._callee_ability_of(nd: uni.FuncCall) -> (uni.Ability | None) {
    decl = resolved_callee(nd);
    return self._native_variant_decl(decl) if decl is not None else None;
}

impl NaIRGenPass._native_variant_decl(decl: uni.Ability) -> uni.Ability {
    import os;

    mod = decl.find_parent_of_type(uni.Module);
    if mod is None
        or mod.loc is None
        or not mod.loc.mod_path
        or decl.name_ref is None {
        return decl;
    }
    variant = real_path(native_variant_of(mod.loc.mod_path));
    if variant == real_path(mod.loc.mod_path) {
        return decl;
    }
    variant_mod = self.prog.mod.hub.get(variant);
    if variant_mod is None {
        for imported in self._foreign_modules {
            if imported.loc is not None
                and real_path(imported.loc.mod_path) == variant {
                variant_mod = imported;
                break;
            }
        }
    }
    if variant_mod is None {
        return decl;
    }
    return NaIRGenPass._module_ability(variant_mod, decl.name_ref.sym_name) or decl;
}

impl NaIRGenPass._linked_callee_decl(
    func: (ir.Function | None)
) -> (uni.Ability | None) {
    if func is None {
        return None;
    }
    rec = self._linked_fn_decls.get(id(func));
    if rec is None or rec[0] is not func {
        return None;
    }
    return rec[1];
}

impl NaIRGenPass._callee_sig_of(
    nd: uni.FuncCall, func: (ir.Function | None) = None
) -> (uni.FuncSignature | None) {
    linked = self._linked_callee_decl(func);
    if linked is not None and isinstance(linked.signature, uni.FuncSignature) {
        return linked.signature;
    }
    decl = nd.callee_decl;
    sig = decl.signature if decl is not None else None;
    return sig if isinstance(sig, uni.FuncSignature) else None;
}

impl NaIRGenPass._arch_init_sig_of(type_name: str) -> (uni.FuncSignature | None) {
    for cls in self._mro_of(type_name) {
        arch = self.arch_ast_map.get(cls);
        if not isinstance(arch, uni.Archetype) or arch.body is None {
            continue;
        }
        for stmt in (ModuleFacts.unwrap_body(arch) or []) {
            if isinstance(stmt, uni.Ability)
                and stmt.name_ref is not None
                and stmt.name_ref.sym_name in ("init", "__init__")
                and isinstance(stmt.signature, uni.FuncSignature) {
                return stmt.signature;
            }
        }
    }
    return None;
}

impl NaIRGenPass._arch_init_params_of(type_name: str) -> (list[uni.ParamVar] | None) {
    sig = self._arch_init_sig_of(type_name);
    if sig is None {
        return None;
    }
    params = sig.get_parameters();
    if params and params[0].name is not None and params[0].name.sym_name == "self" {
        return params[1:];
    }
    return params;
}

impl NaIRGenPass._default_arg_fallback(t: ir.Type) -> ir.Value {
    if isinstance(t, ir.PointerType) {
        if t.pointee == self._get_bytes_struct_type() {
            return self._make_global_bytes(b"");
        }
        return ir.Constant(t, None);
    }
    if isinstance(t, (ir.IntType, ir.DoubleType)) {
        return ir.Constant(t, 0);
    }
    return ir.Constant(t, None);
}

impl NaIRGenPass._codegen_bound_args(
    nd: uni.FuncCall, func: ir.Function, self_offset: int = 0
) -> list[ir.Value] {
    raw: list[uni.Expr | uni.KWPair] = list(nd.params or []);
    positional: list[uni.Expr | NativeSpreadArg] = [];
    kw_map: dict[str, uni.Expr] = {};
    kw_spreads: list[uni.Expr] = [];
    kw_order: list[str | uni.Expr] = [];
    _unpack_names: list[str] = [];
    for param in raw {
        if isinstance(param, uni.KWPair) {
            key = param.key.sym_name if param.key is not None else None;
            if key is not None {
                kw_map[key] = param.value;
                kw_order.append(key);
            } else {
                kw_spreads.append(param.value);
                kw_order.append(param.value);
            }
        } elif (
            isinstance(param, uni.UnaryExpr)
            and isinstance(param.op, uni.Token)
            and param.op.name in (Tok.STAR_MUL, Tok.STAR_POW)
        ) {
            if param.op.name == Tok.STAR_POW {
                kw_spreads.append(param.operand);
                kw_order.append(param.operand);
                continue;
            }
            _tv = self._codegen_expr(param.operand);
            _tt = _tv.type if _tv is not None else None;
            _tup_ptr = (
                _tv is not None
                and isinstance(_tt, ir.PointerType)
                and isinstance(_tt.pointee, ir.LiteralStructType)
            );
            _tup_val = _tv is not None and isinstance(_tt, ir.LiteralStructType);
            _is_list_sp = False;
            if _tv is not None and not _tup_ptr and isinstance(_tt, ir.PointerType) {
                for (_sln, _slt) in self.list_types.items() {
                    if _slt.as_pointer() == _tt {
                        _is_list_sp = True;
                        break;
                    }
                }
            }
            if (_tup_ptr or _tup_val) and _tv is not None {
                _sp32 = ir.IntType(32);
                _tup_elems: list[ir.Type] = [];
                if _tup_ptr and isinstance(_tt, ir.PointerType) {
                    _tup_struct = _tt.pointee;
                    if not isinstance(_tup_struct, ir.Aggregate) {
                        raise TypeError(f"spread source {_tt} is not a tuple");
                    }
                    _tup_elems = _tup_struct.members();
                } elif isinstance(_tt, ir.LiteralStructType) {
                    _tup_elems = _tt.members();
                }
                for (_ei, _et) in enumerate(_tup_elems) {
                    if _tup_ptr {
                        _ep = self.builder.gep(
                            _tv,
                            [ir.Constant(_sp32, 0), ir.Constant(_sp32, _ei)],
                            name=f"spread.{_ei}"
                        );
                        _ev = self.builder.load(_ep, name=f"spread.v.{_ei}");
                    } else {
                        _ev = self.builder.extract_value(
                            _tv, _ei, name=f"spread.v.{_ei}"
                        );
                    }
                    if isinstance(_ev.type, ir.PointerType) {
                        self._emit_rc_retain(_ev, op="spread_elem", loc="");
                        self._mark_owned(_ev);
                    }
                    positional.append(NativeSpreadArg(value=_ev));
                }
                if _tup_ptr and _tv is not None and self._is_owned(_tv) {
                    self._emit_rc_release_simple(_tv, op="spread_tuple", loc="");
                }
            } elif _is_list_sp and _tv is not None {
                positional.append(NativeSpreadArg(value=_tv, is_list=True));
            } else {
                _unpack_names.append(param.op.value);
            }
        } else {
            positional.append(param);
        }
    }
    if _unpack_names {
        self.emit(
            E5092,
            node_override=nd,
            kind="call argument unpacking",
            name=", ".join(_unpack_names),
            help_text="Only tuple spreads (static arity) and list spreads into a variadic callee lower natively; `**` unpacking and spreads of other types are not lowered - pass the elements explicitly or move the call to a @sv/Python context."
        );
    }

    callee_sig = self._callee_sig_of(nd, func);
    if kw_spreads and callee_sig is None {
        self._emit_kw_spread_refusal(nd);
        kw_spreads = [];
        kw_order = [];
    }
    args: list[ir.Value] = [];

    if callee_sig is None {
        for p in positional {
            if isinstance(p, NativeSpreadArg) and not p.is_list {
                args.append(p.value);
                continue;
            }
            if isinstance(p, NativeSpreadArg) {
                self.emit(
                    E5092,
                    node_override=nd,
                    kind="call argument unpacking",
                    name="*",
                    help_text="A list spread has no static arity, so it cannot fill fixed parameters; spread a tuple instead, or make the callee variadic."
                );
                continue;
            }
            v = self._codegen_expr(p);
            if v is not None {
                args.append(v);
            }
        }
        slot = self_offset + len(args);
        while slot < len(func.args) {
            args.append(self._default_arg_fallback(func.args[slot].type));
            slot += 1;
        }
        return args;
    }

    sig_params = callee_sig.get_parameters();
    _self_skip = 0;
    if (
        self_offset > 0
        and sig_params
        and sig_params[0].name
        and sig_params[0].name.value == "self"
    ) {
        sig_params = sig_params[1:];
        _self_skip = 1;
    }
    _has_pack = (callee_sig.varargs is not None) or (callee_sig.kwargs is not None);
    if _has_pack and func.function_type.var_arg {
        _has_pack = False;
    }
    _sig_is_callees = (self_offset - _self_skip + len(callee_sig.get_parameters()))
        == len(func.args);
    if _has_pack {
        _chk = self_offset - _self_skip
            + len(callee_sig.posonly_params or [])
            + len(callee_sig.params or []);
        if callee_sig.varargs is not None {
            _vt_ok = False;
            if _chk < len(func.args)
                and isinstance(func.args[_chk].type, ir.PointerType) {
                for (_, _lt) in self.list_types.items() {
                    if _lt.as_pointer() == func.args[_chk].type {
                        _vt_ok = True;
                        break;
                    }
                }
            }
            if not _vt_ok {
                if _sig_is_callees {
                    self._emit_pack_slot_refusal(nd, "*");
                }
                _has_pack = False;
            }
            _chk += 1;
        }
        _chk += len(callee_sig.kwonlyargs or []);
        if _has_pack and callee_sig.kwargs is not None {
            _dt_ok = False;
            if _chk < len(func.args)
                and isinstance(func.args[_chk].type, ir.PointerType) {
                for (_dk, _dt) in self.dict_types.items() {
                    if _dk.startswith("ptr:")
                        and _dt.as_pointer() == func.args[_chk].type {
                        _dt_ok = True;
                        break;
                    }
                }
            }
            if not _dt_ok {
                if _sig_is_callees {
                    self._emit_pack_slot_refusal(nd, "**");
                }
                _has_pack = False;
            }
        }
    }
    _bind_path = _has_pack
        or (
            bool(kw_spreads)
            and callee_sig.varargs is None
            and callee_sig.kwargs is None
        );
    if kw_spreads and not _bind_path {
        self._emit_kw_spread_refusal(nd);
    }
    if not _bind_path {
        for (pix, sp) in enumerate(sig_params) {
            slot = self_offset + pix;
            if (
                slot >= len(func.args)
                and not func.function_type.var_arg
                and pix >= len(positional)
            ) {
                break;
            }
            expected_type = func.args[slot].type
                if slot < len(func.args)
                else ir.IntType(64);
            chosen: (uni.Expr | NativeSpreadArg | None) = None;
            if pix < len(positional) {
                chosen = positional[pix];
            } elif sp.name.sym_name in kw_map {
                chosen = kw_map[sp.name.sym_name];
            } elif sp.value is not None {
                chosen = sp.value;
                if isinstance(chosen, (uni.Null, uni.Ellipsis))
                    and str(chosen.loc.mod_path).endswith(".pyi") {
                    chosen = None;
                }
            }
            val: (ir.Value | None) = None;
            if isinstance(chosen, NativeSpreadArg) and not chosen.is_list {
                val = chosen.value;
            } elif isinstance(chosen, NativeSpreadArg) {
                self.emit(
                    E5092,
                    node_override=nd,
                    kind="call argument unpacking",
                    name="*",
                    help_text="A list spread has no static arity, so it cannot fill fixed parameters; spread a tuple instead, or make the callee variadic."
                );
                val = None;
            } else {
                val = self._codegen_expr(chosen)
                    if isinstance(chosen, uni.UniNode)
                    else None;
            }
            if val is not None {
                args.append(self._box_erased_arg(nd, sp, val, expected_type));
            } else {
                args.append(self._default_arg_fallback(expected_type));
            }
        }

        for pix in range(len(sig_params), len(positional)) {
            _extra_p = positional[pix];
            if isinstance(_extra_p, NativeSpreadArg) {
                if not _extra_p.is_list {
                    args.append(_extra_p.value);
                }
                continue;
            }
            v = self._codegen_expr(_extra_p);
            if v is not None {
                args.append(v);
            }
        }
    } else {
        _fixed: list[uni.ParamVar] = list(callee_sig.posonly_params or [])
            + list(callee_sig.params or []);
        _n_posonly = len(callee_sig.posonly_params or []);
        if _self_skip and _fixed {
            _fixed = _fixed[1:];
            _n_posonly = _n_posonly - 1 if _n_posonly > 0 else 0;
        }
        _bind_records: list[dict[str, any]] = [];
        for (pix, sp) in enumerate(_fixed) {
            slot = self_offset + pix;
            expected_type = func.args[slot].type
                if slot < len(func.args)
                else ir.IntType(64);
            chosen = None;
            _from_pos = False;
            _from_kw = False;
            if pix < len(positional) {
                chosen = positional[pix];
                _from_pos = True;
            } elif sp.name.sym_name in kw_map {
                chosen = kw_map.pop(sp.name.sym_name);
                _from_kw = True;
            } elif sp.value is not None {
                chosen = sp.value;
                if isinstance(chosen, (uni.Null, uni.Ellipsis))
                    and str(chosen.loc.mod_path).endswith(".pyi") {
                    chosen = None;
                }
            }
            val = None;
            if isinstance(chosen, NativeSpreadArg) and not chosen.is_list {
                val = chosen.value;
            } elif isinstance(chosen, NativeSpreadArg) {
                self.emit(
                    E5092,
                    node_override=nd,
                    kind="call argument unpacking",
                    name="*",
                    help_text="A list spread has no static arity, so it cannot fill fixed parameters; spread a tuple instead, or make the callee variadic."
                );
                val = None;
            } else {
                val = self._codegen_expr(chosen)
                    if isinstance(chosen, uni.UniNode)
                    else None;
            }
            if val is not None {
                args.append(self._box_erased_arg(nd, sp, val, expected_type));
            } else {
                args.append(self._default_arg_fallback(expected_type));
            }
            if kw_spreads and pix >= _n_posonly {
                _bind_records.append(
                    self._prep_kwbind_record(
                        sp.name.sym_name,
                        expected_type,
                        len(args) - 1,
                        args[-1],
                        "pos" if _from_pos else ("kw" if _from_kw else None),
                        "positional" if sp.value is None else None,
                        erased=self._erased_slot(sp, expected_type),
                        erased_want=self._erased_arg_want(nd, sp)
                    )
                );
            }
        }
        _slot = self_offset + len(_fixed);
        if callee_sig.varargs is not None {
            _pack_t = func.args[_slot].type if _slot < len(func.args) else None;
            _lv = self._codegen_varargs_list(nd, positional[len(_fixed):], _pack_t);
            if _lv is not None {
                args.append(_lv);
            } elif _pack_t is not None {
                args.append(self._default_arg_fallback(_pack_t));
            }
            _slot += 1;
        }
        for sp in (callee_sig.kwonlyargs or []) {
            expected_type = func.args[_slot].type
                if _slot < len(func.args)
                else ir.IntType(64);
            chosen = None;
            _from_kw = False;
            if sp.name.sym_name in kw_map {
                chosen = kw_map.pop(sp.name.sym_name);
                _from_kw = True;
            } elif sp.value is not None {
                chosen = sp.value;
                if isinstance(chosen, (uni.Null, uni.Ellipsis))
                    and str(chosen.loc.mod_path).endswith(".pyi") {
                    chosen = None;
                }
            }
            val = None;
            if isinstance(chosen, NativeSpreadArg) and not chosen.is_list {
                val = chosen.value;
            } elif isinstance(chosen, NativeSpreadArg) {
                self.emit(
                    E5092,
                    node_override=nd,
                    kind="call argument unpacking",
                    name="*",
                    help_text="A list spread has no static arity, so it cannot fill fixed parameters; spread a tuple instead, or make the callee variadic."
                );
                val = None;
            } else {
                val = self._codegen_expr(chosen)
                    if isinstance(chosen, uni.UniNode)
                    else None;
            }
            if val is not None {
                args.append(self._box_erased_arg(nd, sp, val, expected_type));
            } else {
                args.append(self._default_arg_fallback(expected_type));
            }
            if kw_spreads {
                _bind_records.append(
                    self._prep_kwbind_record(
                        sp.name.sym_name,
                        expected_type,
                        len(args) - 1,
                        args[-1],
                        "kw" if _from_kw else None,
                        "keyword-only" if sp.value is None else None,
                        erased=self._erased_slot(sp, expected_type),
                        erased_want=self._erased_arg_want(nd, sp)
                    )
                );
            }
            _slot += 1;
        }
        if callee_sig.kwargs is not None {
            _kw_t = func.args[_slot].type if _slot < len(func.args) else None;
            _dv = self._codegen_kwargs_dict(nd, kw_map, _kw_t, kw_order, _bind_records);
            if _dv is not None {
                args.append(_dv);
            } elif _kw_t is not None {
                args.append(self._default_arg_fallback(_kw_t));
            }
        } elif kw_spreads {
            self._consume_kw_spreads(nd, kw_order, _bind_records);
        }
        for _rec in _bind_records {
            if _rec["alloca"] is None {
                continue;
            }
            if _rec["missing_msg"] is not None {
                _flv = self.builder.load(_rec["flag"], name="kwbind.flag");
                self._emit_runtime_raise(
                    self.builder.not_(_flv, name="kwbind.unbound"),
                    "TypeError",
                    _rec["missing_msg"]
                );
            }
            _bv = self.builder.load(_rec["alloca"], name="kwbind.final");
            if self._elem_kind(_bv.type) != "raw" {
                self._mark_owned(_bv);
            }
            args[_rec["args_idx"]] = _bv;
        }
    }

    _nc_name = nd.target.sym_name if isinstance(nd.target, uni.Name) else None;
    _nc_entry = self.scope.closure(_nc_name) if _nc_name is not None else None;
    if _nc_entry is not None and _nc_entry[0] is func {
        for (_cname, _cmode) in _nc_entry[1] {
            _c_slot = self.local_vars.get(_cname);
            if _c_slot is None {
                self.emit(
                    E5092,
                    node_override=nd,
                    kind="function",
                    name=f"{_nc_name} (captured '{_cname}' not in the calling frame)",
                    help_text="A capturing nested function can only be called from a frame that defines or forwards its captures. Pass the value as an explicit parameter instead."
                );

                while len(args) < len(func.args) {
                    args.append(self._default_arg_fallback(func.args[len(args)].type));
                }
                return args;
            }
            if _cmode == "ptr" {
                args.append(_c_slot);
            } else {
                args.append(self.builder.load(_c_slot, name=f"cap.{_cname}"));
            }
        }
    }

    if func.function_type.var_arg {
        return args;
    }
    expected_argc = len(func.args) - self_offset;
    if len(args) > expected_argc {
        if len(args) > len(sig_params) {
            self.emit(
                E5092,
                node_override=nd,
                kind="expression",
                name=f"call with {len(args)} arguments (native accepts {expected_argc})",
                help_text="The resolved (frontend) signature allows more arguments than the native implementation declares (a variadic stub over a bounded native function). Pass fewer arguments or fold the extras before the call."
            );
            return args[:expected_argc];
        }

        return args;
    }
    while len(args) < expected_argc {
        slot = self_offset + len(args);
        args.append(self._default_arg_fallback(func.args[slot].type));
    }
    return args;
}

impl NaIRGenPass._emit_pack_slot_refusal(nd: uni.FuncCall, star: str) -> None {
    _sink = "*args" if star == "*" else "**kwargs";
    self.emit(
        E5092,
        node_override=nd,
        kind="variadic call",
        name=star,
        help_text=(
            f"The callee declares a `{star}` pack, but its `{_sink}` slot did "
            f"not lay out as a native list or dict, so the arguments this "
            f"site would pack have nowhere to go. Annotate the pack with an "
            f"element type that lowers, or move the call to a @sv/Python "
            f"context."
        )
    );
}

impl NaIRGenPass._codegen_varargs_list(
    nd: uni.FuncCall,
    extras: list[uni.Expr | NativeSpreadArg],
    expected: (ir.Type | None)
) -> (ir.Value | None) {
    spec: (str | None) = None;
    if expected is not None and isinstance(expected, ir.PointerType) {
        for (tn, lt) in self.list_types.items() {
            if lt.as_pointer() == expected {
                spec = tn;
                break;
            }
        }
    }
    helpers = self.list_helpers.get(spec) if spec is not None else None;
    if helpers is None {
        self.emit(
            E5092,
            node_override=nd,
            kind="variadic parameter",
            name="*",
            help_text="The callee's *args slot did not resolve to a registered native list type; annotate the variadic parameter with a lowerable element type."
        );
        return None;
    }
    _loc = f"{os.path.basename(self.module.loc.mod_path)}:{nd.loc.first_line
        if nd.loc
        else 0}";
    lv = self._rc_call_with_ctx(
        helpers["new"], [], op="new", loc=_loc, name="varargs.new"
    );
    for e in extras {
        if isinstance(e, NativeSpreadArg) and e.is_list {
            _src = e.value;
            _src_h = None;
            for (_sn, _slt) in self.list_types.items() {
                if _slt.as_pointer() == _src.type {
                    _src_h = self.list_helpers.get(_sn);
                    break;
                }
            }
            if _src_h is None {
                self.emit(
                    E5092,
                    node_override=nd,
                    kind="call argument unpacking",
                    name="*",
                    help_text="The spread list's element type did not resolve to a registered native list; annotate it with a lowerable element type."
                );
                continue;
            }
            i64 = ir.IntType(64);
            _cp_fn = self.builder.function;
            _cp_loop = _cp_fn.append_basic_block("spread.loop");
            _cp_body = _cp_fn.append_basic_block("spread.body");
            _cp_done = _cp_fn.append_basic_block("spread.done");
            _cp_len = self.builder.call(_src_h["len"], [_src], name="spread.len");
            _cp_pre = self.builder.block;
            self.builder.branch(_cp_loop);
            self._builder = ir.IRBuilder(_cp_loop);
            _cp_i = self.builder.phi(i64, name="spread.i");
            _cp_i.add_incoming(ir.Constant(i64, 0), _cp_pre);
            self.builder.cbranch(
                self.builder.icmp_unsigned(">=", _cp_i, _cp_len, name="spread.atend"),
                _cp_done,
                _cp_body
            );
            self._builder = ir.IRBuilder(_cp_body);
            _cp_e = self.builder.call(_src_h["get"], [_src, _cp_i], name="spread.elem");
            _cp_e2 = self._coerce_type(_cp_e, helpers["elem_type"]);
            self._rc_call_with_ctx(
                helpers["append"], [lv, _cp_e2], op="list_init", loc=_loc
            );
            _cp_i1 = self.builder.add(_cp_i, ir.Constant(i64, 1), name="spread.i1");
            _cp_i.add_incoming(_cp_i1, self.builder.block);
            self.builder.branch(_cp_loop);
            self._builder = ir.IRBuilder(_cp_done);
            if isinstance(_src.type, ir.PointerType) and self._is_owned(_src) {
                self._emit_rc_release_simple(_src, op="spread_list", loc=_loc);
            }
            continue;
        }
        if isinstance(e, NativeSpreadArg) {
            v = e.value;
        } else {
            lowered = self._codegen_expr(e);
            if lowered is None {
                self.emit(
                    E5092, node_override=e, kind="expression", name="variadic argument"
                );
                continue;
            }
            v = lowered;
        }
        stored = self._coerce_container_element(v, helpers["elem_type"]);
        self._rc_call_with_ctx(
            helpers["append"],
            [lv, self._coerce_type(stored, helpers["elem_type"])],
            op="list_init",
            loc=_loc
        );
        self._release_after_store(stored, op="list_init");
    }
    return self._mark_owned(lv);
}

impl NaIRGenPass._codegen_kwargs_dict(
    nd: uni.FuncCall,
    leftover: dict[str, uni.Expr],
    expected: (ir.Type | None),
    order: (list[str | uni.Expr] | None) = None,
    bind_records: (list[dict[str, any]] | None) = None
) -> (ir.Value | None) {
    dict_key: (str | None) = None;
    if expected is not None and isinstance(expected, ir.PointerType) {
        for (dk, dt) in self.dict_types.items() {
            if dt.as_pointer() == expected {
                dict_key = dk;
                break;
            }
        }
    }
    if dict_key is not None and not dict_key.startswith("ptr:") {
        dict_key = None;
    }
    helpers = self.dict_helpers.get(dict_key) if dict_key is not None else None;
    if helpers is None {
        self.emit(
            E5092,
            node_override=nd,
            kind="variadic parameter",
            name="**",
            help_text="The callee's **kwargs slot did not resolve to a registered str-keyed native dict type; annotate the variadic parameter with a lowerable value type."
        );
        return None;
    }
    _loc = f"{os.path.basename(self.module.loc.mod_path)}:{nd.loc.first_line
        if nd.loc
        else 0}";
    dv = self._rc_call_with_ctx(
        helpers["new"], [], op="new", loc=_loc, name="kwargs.new"
    );

    _skip_dv: (ir.Value | None) = None;
    _unbound: list[dict[str, any]] = [];
    for _br in (bind_records or []) {
        if _br["alloca"] is not None {
            _unbound.append(_br);
        }
    }
    if _unbound {
        _skip_dv = self._rc_call_with_ctx(
            helpers["new"], [], op="new", loc=_loc, name="kwbind.names"
        );
        for _br in _unbound {
            self._rc_call_with_ctx(
                helpers["set_ph"],
                [
                    _skip_dv,
                    self._make_global_string(_br["name"], name_prefix=".kwname"),
                    self._default_arg_fallback(helpers["val_type"]),
                    ir.Constant(ir.IntType(64), self._static_str_hash(_br["name"]))
                ],
                op="dict_init",
                loc=_loc
            );
        }
    }
    _seen_spread = False;
    for _entry in (order or []) {
        if isinstance(_entry, str) {
            kname = _entry;
            if kname not in leftover {
                continue;
            }
            v = self._codegen_expr(leftover[kname]);
            if v is None {
                self.emit(
                    E5092,
                    node_override=nd,
                    kind="expression",
                    name=f"keyword argument '{kname}'"
                );
                continue;
            }
            k = self._make_global_string(kname, name_prefix=".kwname");
            _lkh = ir.Constant(ir.IntType(64), self._static_str_hash(kname));
            if _seen_spread {
                self._emit_runtime_raise(
                    self.builder.call(
                        helpers["contains_ph"], [dv, k, _lkh], name="kwargs.dup"
                    ),
                    "TypeError",
                    f"got multiple values for keyword argument '{kname}'"
                );
            }
            stored = self._coerce_container_element(v, helpers["val_type"]);
            self._rc_call_with_ctx(
                helpers["set_ph"],
                [dv, k, self._coerce_type(stored, helpers["val_type"]), _lkh],
                op="dict_init",
                loc=_loc
            );
            self._release_after_store(stored, op="dict_init");
            continue;
        }
        _seen_spread = True;
        sp_expr = _entry;
        sv = self._codegen_expr(sp_expr);
        if sv is None {
            self.emit(
                E5092,
                node_override=nd,
                kind="call argument unpacking",
                name="**",
                help_text="The spread operand did not lower to a value."
            );
            continue;
        }

        self._bind_kw_spread(sv, helpers, bind_records or [], _loc);
        assert dict_key is not None , "the helper lookup above needs a key";
        if not self._merge_dict_into(
            dv, sv, helpers, dict_key, _loc, skip_keys=_skip_dv
        ) {
            self.emit(
                E5092,
                node_override=nd,
                kind="call argument unpacking",
                name="**",
                help_text="A `**` spread must be a dict of the same key/value types as the callee's `**kwargs` sink."
            );
            continue;
        }
        if isinstance(sv.type, ir.PointerType) and self._is_owned(sv) {
            self._emit_rc_release_simple(sv, op="dict_init", loc=_loc);
        }
    }
    if _skip_dv is not None {
        self._emit_rc_release_simple(_skip_dv, op="dict_init", loc=_loc);
    }
    return self._mark_owned(dv);
}

impl NaIRGenPass._merge_dict_into(
    dst: ir.Value,
    src: ir.Value,
    helpers: dict[str, any],
    dict_key: str,
    loc: str,
    skip_keys: (ir.Value | None) = None
) -> bool {
    src_t = self.dict_types.get(dict_key);
    if src_t is None
        or not isinstance(src.type, ir.PointerType)
        or src.type != src_t.as_pointer() {
        return False;
    }
    i64 = ir.IntType(64);
    fn = self.builder.block.function;
    head_bb = fn.append_basic_block("kwsp.head");
    body_bb = fn.append_basic_block("kwsp.body");
    step_bb = fn.append_basic_block("kwsp.step");
    end_bb = fn.append_basic_block("kwsp.end");
    idx_slot = self._entry_alloca(i64, "kwsp.idx");
    self.builder.store(ir.Constant(i64, 0), idx_slot);
    self.builder.branch(head_bb);

    self.builder.position_at_end(head_bb);
    idx = self.builder.load(idx_slot, name="kwsp.i");
    n = self.builder.call(helpers["len"], [src], name="kwsp.n");
    self.builder.cbranch(
        self.builder.icmp_signed("<", idx, n, name="kwsp.ok"), body_bb, end_bb
    );

    self.builder.position_at_end(body_bb);
    k = self.builder.call(helpers["get_key"], [src, idx], name="kwsp.k");
    if skip_keys is not None {
        merge_bb = fn.append_basic_block("kwsp.merge");
        self.builder.cbranch(
            self.builder.call(helpers["contains"], [skip_keys, k], name="kwsp.bound"),
            step_bb,
            merge_bb
        );
        self.builder.position_at_end(merge_bb);
    }
    v = self.builder.call(helpers["get_val"], [src, idx], name="kwsp.v");
    self._emit_runtime_raise(
        self.builder.call(helpers["contains"], [dst, k], name="kwsp.dup"),
        "TypeError",
        "got multiple values for a keyword argument"
    );
    self._rc_call_with_ctx(
        helpers["set"],
        [
            dst,
            self._coerce_type(k, helpers["key_type"]),
            self._coerce_type(v, helpers["val_type"])
        ],
        op="dict_init",
        loc=loc
    );
    self.builder.branch(step_bb);

    self.builder.position_at_end(step_bb);
    self.builder.store(
        self.builder.add(idx, ir.Constant(i64, 1), name="kwsp.i.next"), idx_slot
    );
    self.builder.branch(head_bb);

    self.builder.position_at_end(end_bb);
    return True;
}

impl NaIRGenPass._codegen_call_args(nd: uni.FuncCall) -> list[ir.Value] {
    arg_vals: list[ir.Value] = [];
    for param in (nd.params or []) {
        v = self._coerce_narrowed_arg(param, self._codegen_expr(param));
        if v is not None {
            arg_vals.append(v);
        }
    }
    return arg_vals;
}

impl NaIRGenPass._coerce_narrowed_arg(
    nd: (uni.UniNode | None), val: (ir.Value | None)
) -> (ir.Value | None) {
    if val is None or self._opt_payload_of(val.type) is None {
        return val;
    }
    _arg_nd = nd.value if isinstance(nd, uni.KWPair) else nd;
    if not isinstance(_arg_nd, uni.Expr) or _arg_nd.type is None {
        return val;
    }
    _want = self._lower_type(_arg_nd.type);
    if _want is None
        or isinstance(_want, ir.VoidType)
        or self._opt_payload_of(_want) is not None {
        return val;
    }
    return self._coerce_type(val, _want);
}

impl NaIRGenPass._codegen_receiver(nd: (uni.UniNode | None)) -> (ir.Value | None) {
    _rv = self._codegen_expr(nd);
    if _rv is None {
        return None;
    }
    receiver = self._opt_unwrap_attr(_rv);
    if receiver is not _rv and self._is_owned(_rv) {
        self._mark_owned(receiver);
    }
    return receiver;
}

impl NaIRGenPass._emit_take_ref(value: ir.Value, op: str, loc: str = "") -> None {
    if self._elem_kind(value.type) in ("rc_ptr", "str") and not self._is_owned(value) {
        self._emit_rc_retain(value, op=op, loc=loc);
        return;
    }
    if self._opt_payload_of(value.type) is not None and not self._is_owned(value) {
        _tr_pv = self.builder.extract_value(value, 1, name="takeref.opt.pv");
        self._emit_take_ref(_tr_pv, op=op, loc=loc);
    }
    if self.jacval_type is not None
        and value.type == self.jacval_type
        and not self._is_owned(value)
        and self._gc_mode() != "none" {
        self.builder.call(self._emit_jacval_retain_fn(), [value]);
    }
}

impl NaIRGenPass._codegen_decorated_call(
    nd: uni.FuncCall, func_name: str
) -> (ir.Value | None) {
    (raw_fn, slot_gv, _dec_names, fnty) = self.decorated_fns[func_name];
    args: list[ir.Value] = self._codegen_bound_args(nd, raw_fn, self_offset=0);
    coerced: list[ir.Value] = [];
    for (i, arg) in enumerate(args) {
        if i < len(fnty.args) {
            coerced.append(self._coerce_type(arg, fnty.args[i]));
        } else {
            coerced.append(arg);
        }
    }
    fptr = self.builder.load(slot_gv, name=f"decslot.{func_name}");
    result = self.builder.call(fptr, coerced, name=f"call.{func_name}");
    self._release_owned_args(coerced, op="call_arg");
    return result;
}

impl NaIRGenPass._emit_unsupported_builtin_call(
    nd: uni.FuncCall, func_name: str
) -> None {
    self.emit(
        E5092,
        node_override=nd,
        kind="builtin call",
        name=func_name,
        help_text="This builtin is implemented for some argument types but could not be lowered for the argument(s) at this call site (for example `sum`/`min`/`max` over a `range` rather than a list). Restructure to a supported form, or move the code to a @sv/Python context."
    );
}

impl NaIRGenPass._emit_new(nd: uni.FuncCall) -> (ir.Value | None) {
    params_l: list[uni.Expr | uni.KWPair] = list(nd.params or []);
    if not params_l or any([isinstance(p, uni.KWPair) for p in params_l]) {
        self.emit(
            E5092,
            node_override=nd,
            kind="builtin call",
            name="new",
            help_text="new() takes a class followed by positional constructor arguments only."
        );
        return None;
    }
    _class_arg = params_l[0];
    _class_bound = self._class_value_ctor_bound(_class_arg);
    if _class_bound is not None and isinstance(_class_arg, uni.Expr) {
        return self._codegen_class_value_call(
            nd, _class_arg, list(params_l[1:]), _class_bound
        );
    }
    cls_name = self._arch_ref_key(_class_arg) or self._get_name(_class_arg);
    if cls_name is None or cls_name not in self.struct_types {
        cls_name = self._struct_name_of(nd);
    }
    if cls_name is None or cls_name not in self.struct_types {
        self.emit(
            E5092,
            node_override=nd,
            kind="builtin call",
            name="new",
            help_text="new() lowers natively only when the first argument names an archetype, or is a class value bounded by one, whose native layout is visible to this module."
        );
        return None;
    }
    return self._codegen_instantiation(
        nd, type_name_override=cls_name, ctor_params=list(params_l[1:])
    );
}

impl NaIRGenPass._skip_is_other_module(
    nd: uni.FuncCall, func_name: str, mod_qual: (str | None)
) -> bool {
    origins = self._native_skipped_import_origin.get(func_name);
    if origins is None {
        return False;
    }
    callee_path: (str | None) = None;
    declaration = self._callee_ability_of(nd);
    if declaration is not None and isinstance(declaration.parent_scope, uni.Module) {
        callee_path = real_path(declaration.parent_scope.source.file_path);
    } elif mod_qual is not None {
        import from jaclang.compiler.frontend.codeinfo { resolve_native_module }
        (_, source) = resolve_native_module(mod_qual, os.path.dirname(nd.loc.mod_path));
        if source is not None {
            callee_path = real_path(source);
        }
    }
    if callee_path is None {
        return False;
    }
    own_path = real_path(self.module.loc.mod_path) if self.module?.loc else None;
    return callee_path != own_path and callee_path not in origins;
}

impl NaIRGenPass._native_getattr_alias_for_symbol(
    sym: uni.Symbol
) -> tuple[str, str] | None {
    if len(sym.defn) != 1 or not sym.uses {
        return None;
    }
    definition = sym.defn[0];
    assignment = definition.find_parent_of_type(uni.Assignment);
    if assignment is None
        or assignment.aug_op is not None
        or len(assignment.target) != 1
        or not isinstance(assignment.target[0], uni.Name)
        or assignment.target[0].sym is not sym
        or not isinstance(assignment.value, uni.FuncCall)
        or not self._builtin_getattr_call(assignment.value) {
        return None;
    }
    _module_member = self._native_module_call_target(assignment.value);
    if _module_member is None {
        return None;
    }
    (module_name, member_name) = _module_member;

    owner = self._native_getattr_alias_scope(assignment);
    if owner is None {
        return None;
    }
    valid_scope = False;
    match sym.storage {
        case uni.SymbolStorage.MODULE_GLOBAL:
            valid_scope = isinstance(owner, uni.ModuleCode);

        case uni.SymbolStorage.LOCAL:
            valid_scope = True;

        case _:
            return None;

    }
    if not valid_scope {
        return None;
    }
    for use in sym.uses {
        call = use.find_parent_of_type(uni.FuncCall);
        if call is None
            or use is not call.target
            or not isinstance(call.target, uni.Name)
            or call.target.sym is not sym
            or self._native_getattr_alias_scope(call) is not owner
            or call.loc.first_line <= assignment.loc.first_line {
            return None;
        }
    }

    return (module_name, member_name);
}

impl NaIRGenPass._native_getattr_alias_scope(nd: uni.UniNode) -> (uni.UniNode | None) {
    current = nd.parent;
    while current is not None {
        if isinstance(
            current,
            (
                uni.IfStmt,
                uni.IfElseExpr,
                uni.WhileStmt,
                uni.ForeverStmt,
                uni.InForStmt,
                uni.IterForStmt,
                uni.MatchStmt,
                uni.SwitchStmt,
                uni.TryStmt
            )
        ) {
            return None;
        }
        if isinstance(
            current, (uni.WithStmt, uni.Ability, uni.ModuleCode, uni.Module)
        ) {
            return current;
        }
        current = current.parent;
    }
    return None;
}

impl NaIRGenPass._native_getattr_alias_target(
    nd: uni.FuncCall
) -> tuple[str, str] | None {
    if not isinstance(nd.target, uni.Name) or nd.target.sym is None {
        return None;
    }
    alias = self._native_getattr_alias_for_symbol(nd.target.sym);
    if alias is None {
        return None;
    }
    return alias;
}

impl NaIRGenPass._native_module_member_ability(
    module_name: str, member_name: str, nd: uni.FuncCall
) -> (uni.Ability | None) {
    import os;
    (_, source) = resolve_native_module(module_name, os.path.dirname(nd.loc.mod_path));
    if source is None {
        return None;
    }
    imported = self.prog.mod.hub.get(source);
    if imported is None {
        imported = self.prog.mod.hub.get(real_path(source));
    }
    if imported is None {
        for candidate in self._foreign_modules {
            if candidate.loc is not None
                and real_path(candidate.loc.mod_path) == real_path(source) {
                imported = candidate;
                break;
            }
        }
    }
    if imported is None {
        return None;
    }
    declaration = NaIRGenPass._module_ability(imported, member_name);
    if declaration is None
        or not isinstance(declaration.signature, uni.FuncSignature) {
        return None;
    }
    return declaration;
}

impl NaIRGenPass._builtin_getattr_call(nd: uni.FuncCall) -> bool {
    if self._get_name(nd.target) != "getattr" or nd.call_kind != "builtin" {
        return False;
    }
    decl = self._callee_ability_of(nd);
    if decl is None {
        return True;
    }
    mod = decl.find_parent_of_type(uni.Module);
    return mod is not None
        and (
            mod.stub_only
            or (mod.source is not None and mod.source.file_path.endswith(".pyi"))
        );
}

impl NaIRGenPass._native_module_call_target(
    nd: uni.FuncCall
) -> tuple[str, str] | None {
    if self._builtin_getattr_call(nd) {
        args = nd.params or [];
        if len(args) != 2
            or isinstance(args[0], uni.KWPair)
            or isinstance(args[1], uni.KWPair)
            or not isinstance(args[1], (uni.String, uni.MultiString))
            or not isinstance(args[1].lit_value, str) {
            return None;
        }
        if isinstance(args[1], uni.MultiString) {
            for part in args[1].strings {
                if not isinstance(part, uni.String) {
                    return None;
                }
            }
        }
        module_name = imported_module_name(args[0]);
        member_name = args[1].lit_value;
        if module_name is None
            or module_name not in self._native_module_imports
            or not member_name
            or (module_name == "os" and member_name in NATIVE_OS_FUNCS)
            or (module_name == "os.path" and member_name in NATIVE_OSPATH_FUNCS) {
            return None;
        }
        return (module_name, member_name);
    }
    if isinstance(nd.target, uni.Name) and nd.target.sym is not None {
        import from jaclang.compiler.frontend.codeinfo {
            NATIVE_STDLIB_EXTENSIONS,
            bundled_stdlib_module_of
        }
        scope = nd.target.sym.parent_tab;
        if isinstance(scope, uni.Module) and scope.stub_only {
            stub_module = bundled_stdlib_module_of(scope.loc.mod_path);
            if stub_module is not None and stub_module in NATIVE_STDLIB_EXTENSIONS {
                return (stub_module, nd.target.sym.name);
            }
        }
    }
    trailer = nd.target;
    if not isinstance(trailer, uni.AtomTrailer) or not trailer.is_attr {
        return None;
    }

    mod_name = imported_module_name(trailer.target);
    method_name = self._get_name(trailer.right);
    if mod_name is None or method_name is None {
        return None;
    }

    if (mod_name == "os.path" and method_name in NATIVE_OSPATH_FUNCS)
        or (mod_name == "os" and method_name in NATIVE_OS_FUNCS) {
        return None;
    }

    if mod_name == "os.path" and "os" in self._native_module_imports {
        return (mod_name, method_name);
    }

    if mod_name in self._native_module_imports {
        return (mod_name, method_name);
    }
    return None;
}

impl NaIRGenPass._stdlib_intercept_covers(module_name: str, func_name: str) -> bool {
    return module_name in self._native_stdlib_modules
        and stdlib_intercepted(module_name, func_name);
}

impl NaIRGenPass._emit_stdlib_intercept(
    module_name: str, func_name: str, nd: uni.FuncCall
) -> (ir.Value | None) {
    if module_name == "os" {
        return self._emit_os_call(func_name, nd);
    }
    if module_name == "random" {
        return self._emit_random_call(func_name, nd);
    }
    return self._emit_struct_call(func_name, nd);
}

impl NaIRGenPass._from_imported_intercept(nd: uni.FuncCall) -> tuple[str, str] | None {
    if not isinstance(nd.target, uni.Name) or nd.target.sym is None {
        return None;
    }
    scope = nd.target.sym.parent_tab;
    if not isinstance(scope, uni.Module) or not scope.stub_only {
        return None;
    }
    module_name = bundled_stdlib_module_of(scope.loc.mod_path);
    if module_name is None
        or not self._stdlib_intercept_covers(module_name, nd.target.sym.name) {
        return None;
    }
    return (module_name, nd.target.sym.name);
}

impl NaIRGenPass._codegen_intrinsic(
    nd: uni.FuncCall, intr: IntrinsicEntry
) -> (ir.Value | None) {
    positional: list[uni.Expr] = [];
    _has_kw = False;
    for p in (nd.params or []) {
        if isinstance(p, uni.KWPair) {
            _has_kw = True;
        } else {
            positional.append(p);
        }
    }
    if _has_kw {
        self._emit_intrinsic_misuse(nd, intr, "keyword arguments are not accepted");
        return None;
    }
    if len(positional) != intr.arity() {
        self._emit_intrinsic_misuse(
            nd, intr, f"expected {intr.arity()} argument(s), got {len(positional)}"
        );
        return None;
    }
    _dispatch = intr.dispatch;
    if _dispatch == IntrinsicDispatch.RC_RUNTIME {
        return self._emit_intrinsic_rc_runtime(nd, intr, positional);
    }
    if _dispatch == IntrinsicDispatch.FLOAT_BITS {
        return self._emit_intrinsic_float_bits(nd, intr, positional);
    }
    if _dispatch == IntrinsicDispatch.BITS_FLOAT {
        return self._emit_intrinsic_bits_float(nd, intr, positional);
    }
    if _dispatch == IntrinsicDispatch.MEM_LOAD {
        return self._emit_intrinsic_mem_load(nd, intr, positional);
    }
    if _dispatch == IntrinsicDispatch.MEM_STORE {
        return self._emit_intrinsic_mem_store(nd, intr, positional);
    }
    if _dispatch == IntrinsicDispatch.ATOMIC_XCHG {
        return self._emit_intrinsic_atomic_xchg(nd, intr, positional);
    }
    if _dispatch == IntrinsicDispatch.C_THREAD_LOCAL {
        return self._emit_intrinsic_c_thread_local(nd, intr, positional);
    }
    if _dispatch
        in (
            IntrinsicDispatch.ATOMIC_LOAD,
            IntrinsicDispatch.ATOMIC_STORE,
            IntrinsicDispatch.ATOMIC_CAS,
            IntrinsicDispatch.ATOMIC_RMW,
            IntrinsicDispatch.ATOMIC_FENCE
        ) {
        return self._emit_intrinsic_atomic(nd, intr, positional);
    }
    if _dispatch == IntrinsicDispatch.CALL_DTOR {
        return self._emit_intrinsic_call_dtor(nd, intr, positional);
    }
    if _dispatch == IntrinsicDispatch.REGION_TLS {
        return self._emit_intrinsic_region_tls(nd, intr, positional);
    }
    if _dispatch == IntrinsicDispatch.ALLOCA {
        return self._emit_intrinsic_alloca(nd, intr, positional);
    }
    if _dispatch == IntrinsicDispatch.BUFFER_DATA {
        return self._emit_intrinsic_buffer_data(nd, intr, positional);
    }
    if _dispatch == IntrinsicDispatch.REF_ADDR {
        return self._emit_intrinsic_ref_addr(nd, intr, positional);
    }
    if _dispatch == IntrinsicDispatch.STR_DATA {
        return self._emit_intrinsic_str_data(nd, intr, positional);
    }
    if _dispatch == IntrinsicDispatch.LIST_DATA {
        return self._emit_intrinsic_list_data(nd, intr, positional);
    }
    self.emit(
        E9001,
        node_override=nd,
        pass_name="NaIRGenPass",
        details=f"intrinsic '{intr.name}' registers dispatch key {intr.dispatch.value} with no mapped emitter"
    );
    return None;
}

impl NaIRGenPass._emit_intrinsic_misuse(
    nd: uni.FuncCall, intr: IntrinsicEntry, reason: str
) -> None {
    for e in self.ctx.errors_had {
        if (
            e.code is E5095
            and e.loc.mod_path == nd.loc.mod_path
            and e.loc.first_line == nd.loc.first_line
            and e.loc.col_start == nd.loc.col_start
        ) {
            return;
        }
    }
    self.emit(E5095, node_override=nd, name=intr.name, reason=reason);
}

impl NaIRGenPass._intrinsic_operand(
    nd: uni.FuncCall, intr: IntrinsicEntry, arg: uni.Expr, spec: str
) -> (ir.Value | None) {
    arg_val = self._codegen_expr(arg);
    if arg_val is None {
        self._emit_intrinsic_misuse(nd, intr, "operand did not lower to a value");
        return None;
    }
    if spec == "ref" {
        return arg_val;
    }
    if spec == "i64" and isinstance(arg_val.type, ir.PointerType) {
        arg_val = self.builder.ptrtoint(arg_val, ir.IntType(64), name="intr.addr");
    }
    if not isinstance(arg_val.type, (ir.IntType, ir.FloatType, ir.DoubleType)) {
        self._emit_intrinsic_misuse(
            nd,
            intr,
            f"operand of type {arg_val.type} does not fit registered parameter type {spec}"
        );
        return None;
    }
    if spec == "f64" {
        if not isinstance(arg_val.type, ir.DoubleType) {
            arg_val = self._coerce_type(arg_val, ir.DoubleType());
        }
        return arg_val;
    }
    width = int(spec[1:]);
    if not isinstance(arg_val.type, ir.IntType) or arg_val.type.width != width {
        arg_val = self._coerce_type(arg_val, ir.IntType(width));
    }
    return arg_val;
}

impl NaIRGenPass._emit_intrinsic_rc_runtime(
    nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
) -> (ir.Value | None) {
    if intr.gc_mode_gate is not None and self._gc_mode() != intr.gc_mode_gate {
        return None;
    }
    if self.rc_alloc_fn is None {
        self._emit_rc_helpers();
    }
    self.builder.call(self.llvm_module.get_global(intr.name), []);
    return None;
}

impl NaIRGenPass._emit_intrinsic_float_bits(
    nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
) -> (ir.Value | None) {
    arg_val = self._intrinsic_operand(nd, intr, args[0], intr.param_specs[0]);
    if arg_val is None {
        return None;
    }
    return self.builder.bitcast(arg_val, ir.IntType(64), name="float_bits");
}

impl NaIRGenPass._emit_intrinsic_bits_float(
    nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
) -> (ir.Value | None) {
    arg_val = self._intrinsic_operand(nd, intr, args[0], intr.param_specs[0]);
    if arg_val is None {
        return None;
    }
    return self.builder.bitcast(arg_val, ir.DoubleType(), name="bits_float");
}

impl NaIRGenPass._emit_intrinsic_mem_load(
    nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
) -> (ir.Value | None) {
    addr = self._intrinsic_operand(nd, intr, args[0], intr.param_specs[0]);
    if addr is None {
        return None;
    }
    value_type = ir.IntType(int(intr.result_spec[1:]));
    slot = self.builder.inttoptr(addr, value_type.as_pointer(), name="mem.p");
    return self.builder.load(slot, name="mem.ld");
}

impl NaIRGenPass._emit_intrinsic_mem_store(
    nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
) -> (ir.Value | None) {
    addr = self._intrinsic_operand(nd, intr, args[0], intr.param_specs[0]);
    val = self._intrinsic_operand(nd, intr, args[1], intr.param_specs[1]);
    if addr is None or val is None {
        return None;
    }
    slot = self.builder.inttoptr(addr, val.type.as_pointer(), name="mem.p");
    self.builder.store(val, slot);
    return None;
}

impl NaIRGenPass._emit_intrinsic_buffer_data(
    nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
) -> (ir.Value | None) {
    arg_val = self._intrinsic_operand(nd, intr, args[0], intr.param_specs[0]);
    if arg_val is None {
        return None;
    }
    if self._opt_ptr_payload_of(arg_val.type) is not None {
        arg_val = self.builder.extract_value(arg_val, 1, name="buf.opt");
    }
    src = self._bytearray_src_of(arg_val);
    if src is None {
        self._emit_intrinsic_misuse(nd, intr, "operand is not a bytes/bytearray value");
        return None;
    }
    return self.builder.ptrtoint(src[0], ir.IntType(64), name="buf.data.i64");
}

impl NaIRGenPass._emit_intrinsic_str_data(
    nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
) -> (ir.Value | None) {
    arg_val = self._intrinsic_operand(nd, intr, args[0], intr.param_specs[0]);
    if arg_val is None {
        return None;
    }
    i8p = ir.IntType(8).as_pointer();
    if self._opt_ptr_payload_of(arg_val.type) is not None {
        arg_val = self.builder.extract_value(arg_val, 1, name="sd.opt");
    }
    if self._str_desc_ty is not None and arg_val.type == self._str_desc_ty {
        _di: int = 1 if self._str_desc_kind() == "jacstr3" else 0;
        arg_val = self.builder.extract_value(arg_val, _di, name="sd.data");
    }
    if arg_val.type != i8p {
        self._emit_intrinsic_misuse(nd, intr, "operand is not a str value");
        return None;
    }
    return self.builder.ptrtoint(arg_val, ir.IntType(64), name="str.data.i64");
}

impl NaIRGenPass._emit_intrinsic_ref_addr(
    nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
) -> (ir.Value | None) {
    arg_val = self._intrinsic_operand(nd, intr, args[0], intr.param_specs[0]);
    if arg_val is None {
        return None;
    }
    if self._opt_ptr_payload_of(arg_val.type) is not None {
        arg_val = self.builder.extract_value(arg_val, 1, name="ref.opt");
    }
    if not isinstance(arg_val.type, ir.PointerType) {
        self._emit_intrinsic_misuse(nd, intr, "operand is not a reference value");
        return None;
    }
    return self.builder.ptrtoint(arg_val, ir.IntType(64), name="ref.addr");
}

impl NaIRGenPass._emit_intrinsic_atomic_xchg(
    nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
) -> (ir.Value | None) {
    addr = self._intrinsic_operand(nd, intr, args[0], intr.param_specs[0]);
    val = self._intrinsic_operand(nd, intr, args[1], intr.param_specs[1]);
    if addr is None or val is None {
        return None;
    }
    i64 = ir.IntType(64);
    slot = self.builder.inttoptr(addr, i64.as_pointer(), name="mem.p");
    return self.builder.atomic_rmw(
        "xchg", slot, val, ordering="acq_rel", name="mem.xchg"
    );
}

impl NaIRGenPass._emit_intrinsic_call_dtor(
    nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
) -> (ir.Value | None) {
    fn_val = self._intrinsic_operand(nd, intr, args[0], intr.param_specs[0]);
    obj_val = self._intrinsic_operand(nd, intr, args[1], intr.param_specs[1]);
    if fn_val is None or obj_val is None {
        return None;
    }
    i8p = ir.IntType(8).as_pointer();
    dtor_ty = ir.FunctionType(ir.VoidType(), [i8p]).as_pointer();
    fn_ptr = self.builder.inttoptr(fn_val, dtor_ty, name="dtor.fn");
    obj_ptr = self.builder.inttoptr(obj_val, i8p, name="dtor.obj");
    self.builder.call(fn_ptr, [obj_ptr]);
    return None;
}

impl NaIRGenPass._emit_intrinsic_region_tls(
    nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
) -> (ir.Value | None) {
    self._emit_region_tls_slot();
    operands: list[ir.Value] = [];
    for (arg, spec) in zip(args, intr.param_specs) {
        val = self._intrinsic_operand(nd, intr, arg, spec);
        if val is None {
            return None;
        }
        operands.append(val);
    }
    result = self.builder.call(self.extern_funcs[intr.name], operands);
    return None if intr.result_spec == "none" else result;
}

impl NaIRGenPass._emit_intrinsic_list_data(
    nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
) -> (ir.Value | None) {
    if not isinstance(args[0], (uni.Name, uni.AtomTrailer)) {
        self._emit_intrinsic_misuse(
            nd,
            intr,
            "operand must be a variable, a field or an element (a temporary list is freed with the statement)"
        );
        return None;
    }
    lst = self._codegen_expr(args[0]);
    if lst is None {
        self._emit_intrinsic_misuse(nd, intr, "operand did not lower to a value");
        return None;
    }
    _ld_pointee = lst.type?.pointee;
    _ld_name = str(getattr(_ld_pointee, "name", "") or "");
    if not isinstance(lst.type, ir.PointerType) or not _ld_name.startswith("List.") {
        self._emit_intrinsic_misuse(
            nd, intr, f"operand of type {lst.type} is not a list"
        );
        return None;
    }
    if _ld_name not in ("List.i64", "List.f64") {
        self._emit_intrinsic_misuse(
            nd,
            intr,
            f"{_ld_name} holds managed elements; only scalar lists expose their buffer"
        );
        return None;
    }
    i32 = ir.IntType(32);
    _ld_pp = self.builder.gep(
        lst, [ir.Constant(i32, 0), ir.Constant(i32, 2)], name="list.data.pp"
    );
    _ld_p = self.builder.load(_ld_pp, name="list.data.p");
    return self.builder.ptrtoint(_ld_p, ir.IntType(64), name="list.data.i64");
}

impl NaIRGenPass._emit_intrinsic_alloca(
    nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
) -> (ir.Value | None) {
    n = self._intrinsic_operand(nd, intr, args[0], intr.param_specs[0]);
    if n is None {
        return None;
    }
    i64 = ir.IntType(64);
    if isinstance(n, ir.Constant) {
        words = (n.constant + 7) // 8;
        slot = self._stack_entry_alloca(ir.ArrayType(i64, words), "alloca.buf");
    } else {
        words_dyn = self.builder.sdiv(
            self.builder.add(n, ir.Constant(i64, 7), name="alloca.pad"),
            ir.Constant(i64, 8),
            name="alloca.words"
        );
        slot = self.builder.alloca(i64, size=words_dyn, name="alloca.buf");
    }
    return self.builder.ptrtoint(slot, i64, name="alloca.i64");
}

impl NaIRGenPass._codegen_synthetic_call(
    target: uni.Expr,
    params: list[uni.Expr | uni.KWPair],
    origin: uni.Expr,
    result_type: TypeBase | None
) -> (ir.Value | None) {
    call = uni.FuncCall(
        target=target, params=params, genai_call=None, kid=[target, *params]
    );

    call.call_kind = classify_call(call).value;
    call.callee_decl = ability_of_symbol(resolve_expr_symbol(target));
    owner = origin.parent;
    if owner is not None {
        call.set_parent(owner);
    }
    call.type = result_type;
    try {
        return self._codegen_expr(call);
    } finally {
        del [edge call-->];
    }
}

impl NaIRGenPass._codegen_call(nd: uni.FuncCall) -> (ir.Value | None) {
    _identity_arg = erased_identity_call_arg(nd);
    if _identity_arg is not None {
        return self._codegen_expr(_identity_arg);
    }

    if id(nd) != self._ctxmgr_call_ok {
        import from jaclang.compiler.erased_imports { contextmanager_ability }
        _cm_callee = self._callee_ability_of(nd);
        if contextmanager_ability(_cm_callee) {
            _cm_name = _cm_callee.name_ref.sym_name
                if _cm_callee is not None and _cm_callee.name_ref
                else "contextmanager";
            self.emit(
                E5092,
                node_override=nd,
                kind="context manager call",
                name=f"@contextmanager {_cm_name}",
                help_text="A @contextlib.contextmanager function lowers natively as a generator driven by the `with` statement that calls it, so it can only be called as a `with` item (`with f(...) as x { ... }`). Other uses need the Python context-manager object; call it from a @sv/Python context."
            );
            return None;
        }
    }

    (_c_handled, _c_val) = self._codegen_c_interop_call(nd);
    if _c_handled {
        return _c_val;
    }

    if is_field_marker(nd) {
        owner = nd.parent;
        assert isinstance(owner, uni.HasVar);
        initialization = field_initialization(owner);
        factory = initialization.factory_expr;
        if factory is not None {
            return self._codegen_synthetic_call(factory, [], nd, owner.type);
        }
        default_expr = initialization.default_expr;
        return self._codegen_expr(default_expr) if default_expr is not None else None;
    }

    _copy_kind = self._copy_call_kind(nd);
    if _copy_kind is not None {
        return self._emit_copy_call(_copy_kind, nd);
    }

    _class_bound = self._class_value_ctor_bound(
        nd.target, direct=self._has_kw_spread(nd)
    );
    if _class_bound is not None and isinstance(nd.target, uni.Expr) {
        return self._codegen_class_value_call(
            nd, nd.target, list(nd.params or []), _class_bound
        );
    }

    _call_kind = nd.call_kind or "";

    _sized_call = self._codegen_sized_builtin_call(
        nd, self._get_name(nd.target), _call_kind
    );
    if _sized_call is not None {
        return _sized_call;
    }

    _bare_intercept = self._from_imported_intercept(nd);
    if _bare_intercept is not None {
        return self._emit_stdlib_intercept(_bare_intercept[0], _bare_intercept[1], nd);
    }

    func_name: str | None = None;
    _mod_qual: (str | None) = None;
    _getattr_alias = self._native_getattr_alias_target(nd);
    _mod_fn = self._native_module_call_target(nd);
    if _getattr_alias is not None {
        (_mod_qual, func_name) = _getattr_alias;
    } elif _mod_fn is not None {
        (_mod_qual, func_name) = _mod_fn;
    } elif _call_kind == "method" {
        return self._codegen_method_call(nd);
    } else {
        func_name = self._get_name(nd.target);
        if func_name is None {
            _erased_ctor = self._erased_generic_ctor(nd);
            if _erased_ctor is not None {
                return self._codegen_instantiation(nd, type_name_override=_erased_ctor);
            }
            self._pending_lambda_captures = None;
            callable_value = self._codegen_expr(nd.target);
            captures = self._pending_lambda_captures or [];
            self._pending_lambda_captures = None;
            if callable_value is not None {
                return self._codegen_callable_value(nd, callable_value, captures);
            }
            return None;
        }
    }

    _intrinsic_entry = INTRINSIC_REGISTRY.get(func_name);
    if _intrinsic_entry is not None {
        return self._codegen_intrinsic(nd, _intrinsic_entry);
    }

    if _call_kind != "method" and func_name not in self.local_vars {
        _ec_name = self._enum_class_target(nd.target);
        if _ec_name is not None {
            return self._codegen_enum_ctor(nd, _ec_name);
        }
    }

    _callee_t = nd.target?.type;
    if isinstance(_callee_t, ClassType)
        and _callee_t.private.distinct_key is not None {
        _cast_params: list[uni.Expr | uni.KWPair] = list(nd.params or []);
        if len(_cast_params) == 1 {
            _cast_arg = self._codegen_expr(_cast_params[0]);
            if _cast_arg is not None {
                _cast_res = self._dispatch_builtin(
                    _callee_t.shared.class_name,
                    [_cast_arg],
                    kwargs=self._split_call_kwargs(nd),
                    kw_node=nd,
                    type_key=(self._type_key_of(_cast_params[0]) or "")
                );
                if isinstance(_cast_arg.type, ir.PointerType)
                    and self._is_owned(_cast_arg) {
                    self._emit_rc_release_simple(
                        _cast_arg, op="distinct_cast_arg", loc=""
                    );
                }
                if _cast_res is not None {
                    return _cast_res;
                }
            }
        }
        self.emit(
            E5092,
            node_override=nd,
            kind="distinct cast",
            name=func_name or _callee_t.shared.class_name
        );
        return None;
    }

    if _call_kind == "builtin" {
        if func_name == "print" {
            return self._emit_print(nd);
        }

        if func_name == "jid" {
            return self._emit_jid(nd);
        }

        if func_name == "managed" {
            params_l: list[uni.Expr | uni.KWPair] = list(nd.params or []);
            if not params_l {
                return None;
            }
            _managed_arg = params_l[0];
            if not isinstance(_managed_arg, uni.FuncCall) {
                return self._codegen_expr(_managed_arg);
            }
            _saved_managed_ctor = self._managed_ctor_node;
            self._managed_ctor_node = id(_managed_arg);
            try {
                return self._codegen_expr(_managed_arg);
            } finally {
                self._managed_ctor_node = _saved_managed_ctor;
            }
        }

        if func_name == "new" {
            return self._emit_new(nd);
        }

        if func_name == "take" {
            return self._emit_take(nd);
        }

        if func_name == "swap" {
            return self._emit_swap(nd);
        }

        if func_name == "Region" {
            import from jaclang.compiler.types.type_utils { is_builtin_region_type }
            if is_builtin_region_type(nd.type) or "Region" not in self.struct_types {
                return self._region_new_handle();
            }
            return self._codegen_instantiation(nd);
        }

        if func_name == "region_of" {
            params_l: list[uni.Expr | uni.KWPair] = list(nd.params or []);
            if not params_l {
                return None;
            }
            _rof_val = self._codegen_expr(params_l[0]);
            if _rof_val is None {
                return None;
            }
            return self._region_of_value(_rof_val);
        }

        if func_name == "isinstance" {
            return self._emit_isinstance(nd);
        }

        if func_name == "type" {
            _cid_params: list[uni.Expr | uni.KWPair] = list(nd.params or []);
            if len(_cid_params) == 1 {
                _cid = self._codegen_type_of(_cid_params[0]);
                if _cid is not None {
                    return _cid;
                }
            }
        }

        if func_name == "id" {
            _id_params: list[uni.Expr | uni.KWPair] = list(nd.params or []);
            if len(_id_params) == 1 {
                _id_val = self._codegen_expr(_id_params[0]);
                if _id_val is not None {
                    payload_type = self._opt_payload_of(_id_val.type);
                    if payload_type is not None {
                        _id_val = self._coerce_type(_id_val, payload_type);
                    }
                }
                if (_id_val is not None and isinstance(_id_val.type, ir.PointerType)) {
                    return self.builder.ptrtoint(
                        _id_val, ir.IntType(64), name="id.p2i"
                    );
                }
                if (
                    _id_val is not None
                    and self?.jacval_type
                    and _id_val.type == self.jacval_type
                ) {
                    return self.builder.extract_value(_id_val, 1, name="id.jv.payload");
                }
            }
        }

        if func_name == "len" {
            params_l: list[uni.Expr | uni.KWPair] = list(nd.params or []);
            if params_l {
                elem_type_name: (str | None) = None;
                arg_val = self._codegen_expr(params_l[0]);
                if arg_val is not None {
                    payload_type = self._opt_payload_of(arg_val.type);
                    if payload_type is not None {
                        arg_val = self._coerce_type(arg_val, payload_type);
                    }
                }
                if arg_val is not None {
                    _len_result: (ir.Value | None) = None;

                    _len_tup = self._tuple_struct_of_value(arg_val);
                    if _len_tup is not None and _len_tup in self.tuple_types.values() {
                        _len_result = ir.Constant(
                            ir.IntType(64), len(_len_tup.members())
                        );
                    }

                    if _len_result is None
                        and self._str_desc_ty is not None
                        and arg_val.type == self._str_desc_ty {
                        _dlen = self.builder.extract_value(
                            arg_val,
                            len(list(self._str_desc_ty.elements)) - 1,
                            name="s.len.o1"
                        );
                        _ddata = self.builder.extract_value(
                            arg_val,
                            len(list(self._str_desc_ty.elements)) - 2,
                            name="s.len.data"
                        );
                        _droot = _ddata
                            if self._nogc_headerless()
                            else self.builder.extract_value(
                                arg_val, 0, name="s.len.root"
                            );
                        _len_result = self._call_utf8_cplen(
                            self.builder,
                            _ddata,
                            _dlen,
                            self._call_str_isascii(
                                self.builder, _droot, _ddata, _dlen, name="str.isa"
                            ),
                            name="str.cplen",
                            base=_droot
                        );
                    }

                    if _len_result is None
                        and self?.jacval_type
                        and arg_val.type == self.jacval_type {
                        _len_result = self._codegen_any_len(arg_val);
                    }

                    if _len_result is None and self._is_bytes_value(arg_val) {
                        _len_result = self._bytes_len_val(arg_val);
                    }

                    if _len_result is None
                        and self?.range_struct_type
                        and arg_val.type == self.range_struct_type.as_pointer() {
                        _len_result = self._emit_range_len(arg_val);
                    }

                    if _len_result is None {
                        for (dict_key, helpers) in self.dict_helpers.items() {
                            dict_type = self.dict_types.get(dict_key);
                            if dict_type is not None
                                and arg_val.type == dict_type.as_pointer() {
                                _len_result = self.builder.call(
                                    helpers["len"], [arg_val], name="dict.len"
                                );
                                break;
                            }
                        }
                    }

                    if _len_result is None {
                        for (set_key, helpers) in self.set_helpers.items() {
                            set_type = self.set_types.get(set_key);
                            if set_type is not None
                                and arg_val.type == set_type.as_pointer() {
                                _len_result = self.builder.call(
                                    helpers["len"], [arg_val], name="set.len"
                                );
                                break;
                            }
                        }
                    }

                    if _len_result is None {
                        if elem_type_name is None {
                            elem_type_name = self._infer_list_elem_type(arg_val);
                        }
                        if elem_type_name is not None {
                            helpers = self.list_helpers.get(elem_type_name);
                            if helpers is not None {
                                _len_result = self.builder.call(
                                    helpers["len"], [arg_val], name="list.len"
                                );
                            }
                        }
                    }

                    if _len_result is None
                        and arg_val.type == ir.IntType(8).as_pointer() {
                        _sblen = self._call_str_len(
                            self.builder, arg_val, name="str.blen"
                        );
                        _len_result = self._call_utf8_cplen(
                            self.builder,
                            arg_val,
                            _sblen,
                            self._call_str_isascii(
                                self.builder, arg_val, arg_val, _sblen, name="str.isa"
                            ),
                            name="str.len",
                            base=arg_val
                        );
                    }
                    if _len_result is not None {
                        self._release_owned_args([arg_val], op="len_arg");
                        return _len_result;
                    }
                }
            }
        }

        if func_name == "iter" {
            built = self._build_iter_from_expr(nd);
            if built is not None {
                (iter_val, _ename, _etype) = built;
                return iter_val;
            }
            self._emit_unsupported_builtin_call(nd, "iter");
            return None;
        }
        if func_name == "next" {
            return self._codegen_next(nd);
        }

        if func_name == "complex" {
            params_l: list[uni.Expr | uni.KWPair] = list(nd.params or []);
            if len(params_l) >= 2 {
                real_val = self._codegen_expr(params_l[0]);
                imag_val = self._codegen_expr(params_l[1]);
                if real_val is not None and imag_val is not None {
                    f64 = ir.DoubleType();
                    real_f = self._coerce_type(real_val, f64)
                        if not isinstance(real_val.type, ir.DoubleType)
                        else real_val;
                    imag_f = self._coerce_type(imag_val, f64)
                        if not isinstance(imag_val.type, ir.DoubleType)
                        else imag_val;
                    return self._emit_complex_value(real_f, imag_f);
                }
            }
        }

        if func_name == "range" {
            params_l: list[uni.Expr | uni.KWPair] = list(nd.params or []);
            i64 = ir.IntType(64);
            i32 = ir.IntType(32);
            start_v: (ir.Value | None) = None;
            stop_v: (ir.Value | None) = None;
            step_v: (ir.Value | None) = None;
            if len(params_l) == 1 {
                start_v = ir.Constant(i64, 0);
                stop_v = self._codegen_expr(params_l[0]);
                step_v = ir.Constant(i64, 1);
            } elif len(params_l) == 2 {
                start_v = self._codegen_expr(params_l[0]);
                stop_v = self._codegen_expr(params_l[1]);
                step_v = ir.Constant(i64, 1);
            } elif len(params_l) >= 3 {
                start_v = self._codegen_expr(params_l[0]);
                stop_v = self._codegen_expr(params_l[1]);
                step_v = self._codegen_expr(params_l[2]);
            }
            if start_v is not None and stop_v is not None and step_v is not None {
                start_v = self._coerce_type(start_v, i64);
                stop_v = self._coerce_type(stop_v, i64);
                step_v = self._coerce_type(step_v, i64);
                rtype = self.range_struct_type;
                raw = self.builder.call(
                    self.rc_alloc_fn, [ir.Constant(i64, 24)], name="range.raw"
                );
                ptr = self.builder.bitcast(raw, rtype.as_pointer(), name="range.ptr");
                z0 = ir.Constant(i32, 0);
                self.builder.store(
                    start_v,
                    self.builder.gep(ptr, [z0, ir.Constant(i32, 0)], name="range.sp")
                );
                self.builder.store(
                    stop_v,
                    self.builder.gep(ptr, [z0, ir.Constant(i32, 1)], name="range.ep")
                );
                self.builder.store(
                    step_v,
                    self.builder.gep(ptr, [z0, ir.Constant(i32, 2)], name="range.tp")
                );
                return ptr;
            }
        }

        if func_name == "slice" {
            params_l: list[uni.Expr | uni.KWPair] = list(nd.params or []);
            i64 = ir.IntType(64);
            i32 = ir.IntType(32);
            start_v: (ir.Value | None) = None;
            stop_v: (ir.Value | None) = None;
            step_v: (ir.Value | None) = None;
            if len(params_l) == 1 {
                start_v = ir.Constant(i64, 0);
                stop_v = self._codegen_expr(params_l[0]);
                step_v = ir.Constant(i64, 1);
            } elif len(params_l) == 2 {
                start_v = self._codegen_expr(params_l[0]);
                stop_v = self._codegen_expr(params_l[1]);
                step_v = ir.Constant(i64, 1);
            } elif len(params_l) >= 3 {
                start_v = self._codegen_expr(params_l[0]);
                stop_v = self._codegen_expr(params_l[1]);
                step_v = self._codegen_expr(params_l[2]);
            }
            if start_v is not None and stop_v is not None and step_v is not None {
                start_v = self._coerce_type(start_v, i64);
                stop_v = self._coerce_type(stop_v, i64);
                step_v = self._coerce_type(step_v, i64);
                stype = self.slice_struct_type;
                raw = self.builder.call(
                    self.rc_alloc_fn, [ir.Constant(i64, 24)], name="slice.raw"
                );
                ptr = self.builder.bitcast(raw, stype.as_pointer(), name="slice.ptr");
                z0 = ir.Constant(i32, 0);
                self.builder.store(
                    start_v,
                    self.builder.gep(ptr, [z0, ir.Constant(i32, 0)], name="slice.sp")
                );
                self.builder.store(
                    stop_v,
                    self.builder.gep(ptr, [z0, ir.Constant(i32, 1)], name="slice.ep")
                );
                self.builder.store(
                    step_v,
                    self.builder.gep(ptr, [z0, ir.Constant(i32, 2)], name="slice.tp")
                );
                return ptr;
            }
        }

        if func_name
            in (
                "abs",
                "min",
                "max",
                "pow",
                "divmod",
                "sum",
                "any",
                "all",
                "format",
                "round"
            ) {
            params_l: list[uni.Expr | uni.KWPair] = list(nd.params or []);
            arg_vals: list[ir.Value] = [];
            arg_nodes: list[uni.UniNode] = [];
            for param in params_l {
                if isinstance(param, uni.KWPair) {
                    continue;
                }
                v = self._codegen_expr(param);
                if v is not None {
                    arg_vals.append(v);
                    arg_nodes.append(param);
                }
            }
            if arg_vals {
                result = self._dispatch_builtin(
                    func_name,
                    arg_vals,
                    arg_nodes=arg_nodes,
                    kwargs=self._split_call_kwargs(nd),
                    kw_node=nd
                );

                self._release_owned_args(arg_vals, op="builtin_arg");
                if result is not None {
                    return result;
                }

                self._emit_unsupported_builtin_call(nd, func_name);
                return None;
            }
        }

        if func_name in ("bytes", "bytearray") and not (nd.params or []) {
            _ba_empty = self._dispatch_builtin(
                func_name, [], kwargs=self._split_call_kwargs(nd), kw_node=nd
            );
            if _ba_empty is not None {
                return _ba_empty;
            }
            self._emit_unsupported_builtin_call(nd, func_name);
            return None;
        }

        if func_name == "ord" {
            _ord_const = self._folded_ord(nd);
            if _ord_const is not None {
                return _ord_const;
            }
        }

        if func_name
            in (
                "ord",
                "int",
                "chr",
                "str",
                "hex",
                "oct",
                "bin",
                "float",
                "bool",
                "sorted",
                "reversed",
                "list",
                "set",
                "frozenset",
                "dict",
                "bytes",
                "bytearray",
                "id",
                "hash",
                "repr",
                "ascii"
            ) {
            params_l: list[uni.Expr | uni.KWPair] = list(nd.params or []);
            _ez_setlike = func_name in ("set", "frozenset");
            _ez_peer = self._spec_from_container_ptr(self._peer_container_ty)
                if not params_l and (func_name == "list" or _ez_setlike)
                else None;
            if not params_l
                and (func_name == "list" or _ez_setlike)
                and (self._empty_ctor_args_of(nd) or _ez_peer is not None) {
                _ez_args = self._empty_ctor_args_of(nd);
                _ez_elem: ir.Type = ir.IntType(8).as_pointer();
                _ez_spec = "ptr";
                if not _ez_args and _ez_peer is not None {
                    _ez_pt = self.set_helpers if _ez_setlike else self.list_helpers;
                    _ez_ph = _ez_pt.get(_ez_peer);
                    if _ez_ph is not None {
                        _ez_peer_new = self.builder.call(
                            _ez_ph["new"], [], name=f"{func_name}.empty"
                        );
                        self._nogc_stamp_elem_drops(
                            _ez_peer_new, self._nogc_type_arg_mangles(nd)
                        );
                        return _ez_peer_new;
                    }
                }
                if _ez_args {
                    _ez_low = self._elem_storage_llvm(_ez_args[0]);
                    if _ez_low is not None {
                        if self._str_desc_ty is not None
                            and _ez_low == self._str_desc_ty {
                            _ez_low = ir.IntType(8).as_pointer();
                        }
                        _ez_elem = _ez_low;
                        if isinstance(_ez_low, ir.DoubleType) {
                            _ez_spec = "f64";
                        } elif isinstance(_ez_low, ir.PointerType) {
                            _ez_spec = "ptr";
                        } else {
                            _ez_spec = "i64";
                        }
                    }
                }
                if _ez_setlike {
                    (_ez_spec, _ez_size) = self._hash_key_spec(_ez_elem);
                    self._emit_set_helpers(_ez_spec, _ez_elem, _ez_size);
                    _ez_h = self.set_helpers.get(_ez_spec);
                } else {
                    self._emit_list_helpers(_ez_spec, _ez_elem);
                    _ez_h = self.list_helpers.get(_ez_spec);
                }
                if _ez_h is not None {
                    _ez_new = self.builder.call(
                        _ez_h["new"], [], name=f"{func_name}.empty"
                    );
                    self._nogc_stamp_elem_drops(
                        _ez_new, self._nogc_type_arg_mangles(nd)
                    );
                    return _ez_new;
                }
                self._emit_unsupported_builtin_call(nd, func_name);
                return None;
            }
            if params_l {
                arg_val = self._codegen_expr(params_l[0]);
                call_args: list[ir.Value] = [arg_val] if arg_val is not None else [];
                if func_name == "int"
                    and arg_val is not None
                    and len(params_l) == 2
                    and not isinstance(params_l[1], uni.KWPair) {
                    base_val = self._codegen_expr(params_l[1]);
                    if base_val is not None {
                        call_args.append(base_val);
                    }
                }
                if arg_val is not None {
                    result = self._dispatch_builtin(
                        func_name,
                        call_args,
                        kwargs=self._split_call_kwargs(nd),
                        kw_node=nd,
                        type_key=(self._type_key_of(params_l[0]) or ""),
                        arg_nodes=[params_l[0]]
                    );

                    self._release_owned_args([arg_val], op="builtin1_arg");
                    if result is not None {
                        return result;
                    }

                    if not self._split_call_kwargs(nd) {
                        self._emit_unsupported_builtin_call(nd, func_name);
                    }
                    return None;
                }
            }
        }

        if func_name == "input" {
            i8p = ir.IntType(8).as_pointer();
            params_l: list[uni.Expr | uni.KWPair] = list(nd.params or []);

            if params_l {
                prompt_val = self._codegen_expr(params_l[0]);
                if prompt_val is not None {
                    _prompt_orig = prompt_val;
                    printf = self._get_printf();
                    fmt = self._get_fmt_string("%s");
                    fmt_ptr = self.builder.bitcast(fmt, i8p, name="fmt.ptr");

                    if isinstance(prompt_val.type, ir.PointerType)
                        and prompt_val.type != i8p {
                        prompt_val = self.builder.bitcast(
                            prompt_val, i8p, name="prompt.cast"
                        );
                    }
                    self.builder.call(printf, [fmt_ptr, prompt_val]);

                    if isinstance(_prompt_orig.type, ir.PointerType)
                        and self._is_owned(_prompt_orig) {
                        self._emit_rc_release_simple(
                            _prompt_orig, op="input_prompt", loc=""
                        );
                    }
                }
            }

            buf_size = 256;
            buf_type = ir.ArrayType(ir.IntType(8), buf_size);
            buf = self._stack_entry_alloca(buf_type, "input.buf");
            buf_ptr = self.builder.bitcast(buf, i8p, name="input.ptr");

            stdin_val = self._emit_stdio_handle(0, "stdin.val");
            fgets = self._get_or_declare_extern(
                "fgets", i8p, [i8p, ir.IntType(32), i8p]
            );
            size_val = ir.Constant(ir.IntType(32), buf_size);
            fgets_ret = self.builder.call(
                fgets, [buf_ptr, size_val, stdin_val], name="fgets.result"
            );

            input_fn = self.builder.function;
            eof_bb = input_fn.append_basic_block(name="input.eof");
            ok_bb = input_fn.append_basic_block(name="input.ok");
            merge_bb = input_fn.append_basic_block(name="input.merge");
            null_ptr = ir.Constant(i8p, None);
            is_eof = self.builder.icmp_signed("==", fgets_ret, null_ptr, name="is.eof");
            self.builder.cbranch(is_eof, eof_bb, ok_bb);

            self.builder.position_at_start(eof_bb);
            eof_str = self._str_alloc(
                self.builder, ir.Constant(ir.IntType(64), 1), name="eof.str"
            );
            self._str_finish(self.builder, eof_str, ir.Constant(ir.IntType(64), 0));
            self.builder.branch(merge_bb);
            eof_bb_end = self.builder.block;

            self.builder.position_at_start(ok_bb);

            slen = self._call_str_len_raw(self.builder, buf_ptr, name="input.len");

            alloc_size = self.builder.add(
                slen, ir.Constant(ir.IntType(64), 1), name="alloc.size"
            );
            result_ptr = self._str_alloc(self.builder, alloc_size, name="input.result");
            memcpy = self._get_or_declare_extern(
                "memcpy", i8p, [i8p, i8p, ir.IntType(64)]
            );
            self.builder.call(memcpy, [result_ptr, buf_ptr, alloc_size]);

            has_len = self.builder.icmp_signed(
                ">", slen, ir.Constant(ir.IntType(64), 0), name="has.len"
            );
            strip_bb = input_fn.append_basic_block(name="input.strip");
            nostrip_bb = input_fn.append_basic_block(name="input.nostrip");
            self.builder.cbranch(has_len, strip_bb, nostrip_bb);
            self.builder.position_at_start(strip_bb);
            last_idx = self.builder.sub(
                slen, ir.Constant(ir.IntType(64), 1), name="last.idx"
            );
            last_ptr = self.builder.gep(result_ptr, [last_idx], name="last.ptr");
            last_byte = self.builder.load(last_ptr, name="last.byte");
            is_newline = self.builder.icmp_signed(
                "==", last_byte, ir.Constant(ir.IntType(8), 10), name="is.nl"
            );

            null_byte = ir.Constant(ir.IntType(8), 0);
            store_val = self.builder.select(
                is_newline, null_byte, last_byte, name="strip.nl"
            );
            self.builder.store(store_val, last_ptr);

            strip_cr_bb = input_fn.append_basic_block(name="input.strip.cr");
            self.builder.cbranch(is_newline, strip_cr_bb, nostrip_bb);
            self.builder.position_at_start(strip_cr_bb);

            has_cr_len = self.builder.icmp_signed(
                ">=", slen, ir.Constant(ir.IntType(64), 2), name="has.cr.len"
            );
            strip_cr_check_bb = input_fn.append_basic_block(
                name="input.strip.cr.check"
            );
            self.builder.cbranch(has_cr_len, strip_cr_check_bb, nostrip_bb);
            self.builder.position_at_start(strip_cr_check_bb);

            cr_idx = self.builder.sub(
                slen, ir.Constant(ir.IntType(64), 2), name="cr.idx"
            );
            cr_ptr = self.builder.gep(result_ptr, [cr_idx], name="cr.ptr");
            cr_byte = self.builder.load(cr_ptr, name="cr.byte");
            is_cr = self.builder.icmp_signed(
                "==", cr_byte, ir.Constant(ir.IntType(8), 13), name="is.cr"
            );

            store_cr_val = self.builder.select(
                is_cr, null_byte, cr_byte, name="strip.cr"
            );
            self.builder.store(store_cr_val, cr_ptr);
            self.builder.branch(nostrip_bb);
            self.builder.position_at_start(nostrip_bb);
            final_len = self._call_str_len(
                self.builder, result_ptr, name="input.final.len"
            );
            self._str_finish(self.builder, result_ptr, final_len);
            self.builder.branch(merge_bb);
            ok_bb_end = self.builder.block;

            self.builder.position_at_start(merge_bb);
            phi = self.builder.phi(i8p, name="input.phi");
            phi.add_incoming(eof_str, eof_bb_end);
            phi.add_incoming(result_ptr, ok_bb_end);
            return phi;
        }

        if func_name == "open" {
            _open_result = self._emit_open(nd);
            if _open_result is not None {
                return _open_result;
            }
            self.emit(E5092, node_override=nd, kind="function", name=func_name);
            return None;
        }
    }

    _alias_arch = self._arch_alias_target(nd.target) or self._arch_ref_key(nd.target);
    if _alias_arch is not None and _alias_arch in self.struct_types {
        return self._codegen_instantiation(nd, type_name_override=_alias_arch);
    }
    if func_name in self.struct_types {
        return self._codegen_instantiation(nd, type_name_override=func_name);
    }
    _skipped_key = f"{_mod_qual}.{func_name}" if _mod_qual is not None else func_name;
    declaration = self._callee_ability_of(nd);
    if declaration is None and _getattr_alias is not None {
        declaration = self._native_module_member_ability(
            _getattr_alias[0], _getattr_alias[1], nd
        );
    }
    _var_callee = (
        declaration is None
        and self._binds_variable(nd.target)
        and _getattr_alias is None
    );
    if (
        _skipped_key in self._native_skipped_methods
        and func_name not in self.generic_fns
        and not _var_callee
        and not self._skip_is_other_module(nd, func_name, _mod_qual)
    ) {
        self.emit(
            E5092,
            node_override=nd,
            kind="function",
            name=func_name,
            help_text=f"'{func_name}' demoted to its Python-only implementation "
            f"(native seam), so a native caller cannot reach it; hoist the "
            f"blocking construct out of '{func_name}' or move this caller off "
            f"the native pathway."
        );
        return None;
    }
    if func_name in self.decorated_fns and not _var_callee {
        return self._codegen_decorated_call(nd, func_name);
    }
    func: ir.Function | None = None if _var_callee else self.scope.function(func_name);
    if declaration is not None and declaration.name_ref is not None {
        declaring_module = declaration.parent_scope;
        if isinstance(declaring_module, uni.Module) {
            declared_function = self._module_function(
                (
                    real_path(declaring_module.source.file_path),
                    declaration.name_ref.sym_name
                )
            );
            if declared_function is not None {
                func = declared_function;
            }
        }
    }
    if func is not None
        and declaration is not None
        and func is self.clib_extern_fns.get(func_name)
        and ModuleFacts.unwrap_body(declaration)
        and clib_import_of(declaration) is None {
        func = None;
    }
    if _mod_qual is not None {
        import from jaclang.compiler.frontend.codeinfo { resolve_native_module }
        (_, source) = resolve_native_module(
            _mod_qual, os.path.dirname(nd.loc.mod_path)
        );
        func = self._module_function((real_path(source), func_name))
            if source is not None
            else None;
        if func is None and _mod_qual == "os" and func_name not in self.generic_fns {
            self.emit(
                E5092,
                node_override=nd,
                kind="function",
                name=f"{_mod_qual}.{func_name}",
                help_text=f"'{_mod_qual}' has no native implementation of '{func_name}', "
                "so the native pathway cannot call it; call it from a server (@sv) "
                "context instead."
            );
            return None;
        }
    }
    if func is None and not _var_callee {
        manifest = self.module.gen.interop_manifest;
        binding = manifest.bindings.get(func_name);
        _src_ab: (uni.Ability | None) = None;
        if binding is not None
            and binding.source_module is not None
            and func_name not in self.generic_fns {
            _src_ab = self._find_source_ability(binding.source_module, func_name);
            if _src_ab is not None and _src_ab.type_params {
                self.generic_fns[func_name] = _src_ab;
            }
        }
        if binding is not None
            and func_name not in self.generic_fns
            and (
                binding.native_callable
                or (
                    binding.source_context.value == "native"
                    and binding.source_module is not None
                )
            ) {
            sig = _src_ab.signature
                if _src_ab is not None
                    and isinstance(_src_ab.signature, uni.FuncSignature)
                else None;
            if sig is None {
                sig = self._callee_sig_of(nd);
            }
            if sig is None
                and isinstance(binding.ast_node, uni.Ability)
                and isinstance(binding.ast_node.signature, uni.FuncSignature) {
                sig = binding.ast_node.signature;
            }
            if sig is None {
                self.emit(
                    E5092, node_override=nd, kind="function signature", name=func_name
                );
                return None;
            }
            if sig.varargs is not None or sig.kwargs is not None {
                self.emit(
                    E5092,
                    node_override=nd,
                    kind="function",
                    name=func_name,
                    help_text="A variadic function cannot be called across the native interop boundary yet; wrap it in a fixed-arity function on the defining side."
                );
                return None;
            }
            param_ir_types: list[ir.Type] = [];
            for p in sig.get_parameters() {
                param_ir_types.append(self._resolve_jac_type(p));
            }
            ret_ir_type = self._resolve_return_type(sig.return_type);
            if binding.source_context.value == "native" {
                ret_ir_type = self._byvalue_ret_type(ret_ir_type);
            }
            _extern_sym = binding.symbol if binding.native_callable else func_name;
            if binding.source_context.value == "native" and _src_ab is not None {
                _extern_sym = self._symbol_for(
                    func_name,
                    _src_ab.find_parent_of_type(uni.Module),
                    bool(_src_ab.access and _src_ab.access.tag.name == Tok.KW_PUB)
                );
            }
            func = self._get_or_declare_extern(
                _extern_sym, ret_ir_type, param_ir_types
            );
        }
    }
    if func is None and func_name in self.generic_fns and not _var_callee {
        func = self._instantiate_generic(nd, func_name);
        if func is None {
            return None;
        }
    }
    if func is None {
        if isinstance(nd.target, uni.Name) {
            self._guard_unbound_read(nd.target);
        }
        if func_name in self.local_vars {
            _alloca = self.local_vars[func_name];
            _loaded = self.builder.load(_alloca, name=f"fptr.{func_name}");
            return self._codegen_callable_value(
                nd, _loaded, self.scope.lambda_captures(func_name) or []
            );
        }

        if func_name in self.global_vars {
            _gvar = self.global_vars[func_name];
            _gloaded = self.builder.load(_gvar, name=f"fptr.{func_name}");
            _gclos_name = self._closure_struct_of(_gloaded.type);
            if _gclos_name is not None {
                return self._codegen_closure_call(nd, _gloaded, _gclos_name);
            }
            return self._codegen_callable_value(nd, _gloaded, []);
        }

        if _call_kind != "builtin" {
            self.emit(E5092, node_override=nd, kind="function", name=func_name);
        }
        return None;
    }

    _is_foreign = self.clib_extern_fns.get(func_name) is func;
    if _is_foreign and func_name in _RC_THREAD_SPAWN_FNS {
        self._emit_rc_mark_threaded();
    }
    if _is_foreign and func_name in self.clib_fn_abi {
        _copybacks: list[tuple[ir.Value, ir.Value, any]] = [];
        _clib_args = self._codegen_clib_args(nd, func_name, _copybacks);
        if _clib_args is None {
            _clib_args = self._codegen_bound_args(nd, func, self_offset=0);
        }
        return self._codegen_clib_call(func, func_name, _clib_args, _copybacks);
    }

    args: list[ir.Value] = self._codegen_bound_args(nd, func, self_offset=0);

    coerced: list[ir.Value] = [];

    _clib_str_args: set = set();
    _clib_str_ret = False;
    _clib_managed_ret = False;
    if _is_foreign {
        import from jaclang.compiler.backends.native.foreign { declared_type_name }
        _clib_sig = self._callee_sig_of(nd);
        if _clib_sig is not None {
            for (_ci, _cp) in enumerate(_clib_sig.get_parameters()) {
                if _cp.type_tag is not None
                    and declared_type_name(_cp.type_tag.tag) == "str" {
                    _clib_str_args.add(_ci);
                }
            }
            _clib_ret_name = declared_type_name(_clib_sig.return_type) or "";
            _clib_str_ret = _clib_ret_name == "str";
            _clib_managed_ret = _clib_ret_name.split("[")[0] in ("list", "dict", "set")
                or (
                    _clib_ret_name in self.struct_types
                    and _clib_ret_name not in self.clib_struct_names
                );
        }
    }
    release_args: list[ir.Value] = [];
    _i8ptr = ir.IntType(8).as_pointer();
    for (i, arg) in enumerate(args) {
        target_type = func.args[i].type if i < len(func.args) else None;
        if (
            _is_foreign
            and self._is_bytes_value(arg)
            and i < len(func.args)
            and (func.args[i].type == _i8ptr or self._is_bytes_type(func.args[i].type))
        ) {
            coerced.append(
                self._bytes_data_ptr(arg) if func.args[i].type == _i8ptr else arg
            );
            release_args.append(arg);
        } elif (
            _is_foreign
            and i in _clib_str_args
            and i < len(func.args)
            and func.args[i].type == _i8ptr
            and isinstance(arg.type, ir.PointerType)
        ) {
            coerced.append(self._membrane_str_out(self.builder, arg));
            release_args.append(arg);
        } elif (
            _is_foreign
            and isinstance(target_type, ir.PointerType)
            and not target_type.is_opaque
            and isinstance(target_type.pointee, ir.FunctionType)
        ) {
            _c = self._clib_coerce_callback(arg, target_type);
            coerced.append(_c);
            release_args.append(_c);
        } elif i < len(func.args) {
            _c = self._coerce_type(arg, func.args[i].type);
            coerced.append(_c);
            release_args.append(_c);
        } elif func.function_type.var_arg {
            _va_node = (nd.params or [])[i] if i < len(nd.params or []) else None;
            _va = self._c_vararg_value(arg, _va_node)
                if isinstance(_va_node, uni.Expr)
                else None;
            if _va is None {
                return None;
            }
            coerced.append(_va);
            release_args.append(arg);
        } else {
            coerced.append(arg);
            release_args.append(arg);
        }
    }
    release_args = self._transfer_own_args(nd, func, coerced, release_args);
    if _is_foreign {
        _actual_params = func.function_type.args;
        for (_ai, _av) in enumerate(coerced) {
            if _ai < len(_actual_params) and _av.type != _actual_params[_ai] {
                coerced[_ai] = self._clib_reinterpret(
                    _av, _actual_params[_ai], name=f"clib.arg.{_ai}"
                );
            }
        }
    }
    if not self._call_args_lowered(nd, func, func_name, coerced) {
        return None;
    }
    call_result: ir.Value = self.builder.call(func, coerced, name=f"call.{func_name}");
    if _is_foreign {
        _declared = self.clib_declared_sigs.get(func_name);
        _declared_ret = _declared[0] if _declared is not None else None;
        if (
            isinstance(_declared_ret, ir.Type)
            and not isinstance(_declared_ret, ir.VoidType)
            and call_result.type != _declared_ret
            and not _clib_str_ret
            and not _clib_managed_ret
        ) {
            call_result = self._clib_reinterpret(
                call_result, _declared_ret, name="clib.ret"
            );
        } elif _clib_str_ret and isinstance(call_result.type, ir.PointerType) {
            call_result = self._membrane_str_in(self.builder, call_result);
        } elif _clib_managed_ret and isinstance(call_result.type, ir.PointerType) {
            call_result = self._mark_owned(call_result);
        }
    }

    self._release_owned_args(release_args, op="call_arg");
    self._emit_err_check(
        self._callee_ability_of(nd) or self._linked_callee_decl(func), site=nd
    );

    if _is_foreign {
        foreign_decl = self._foreign_fns().get(func_name);
        result_name = foreign_decl["ret"] if foreign_decl is not None else None;
        if isinstance(result_name, str) and result_name in self.clib_struct_names {
            result_struct = self.struct_types.get(result_name);
            abi_type = self.clib_struct_abi_types.get(result_name);
            if result_struct is not None
                and (
                    call_result.type == result_struct or call_result.type == abi_type
                ) {
                call_result = self._coerce_type(
                    call_result, result_struct.as_pointer()
                );
            }
        }
    }

    return call_result;
}

impl NaIRGenPass._jacval_tags_for_type(name: str) -> list[int] {
    if name == "int" {
        return [0, 7];
    }
    if name == "bool" {
        return [7];
    }
    if name == "float" {
        return [1];
    }
    if name == "str" {
        return [2];
    }
    if name == "list" {
        return [3];
    }
    if name == "dict" {
        return [4];
    }
    if name == "set" or name == "frozenset" {
        return [5];
    }
    if name == "NoneType" {
        return [8];
    }
    if name in ("ellipsis", "EllipsisType") {
        return [JACVAL_ELLIPSIS_TAG];
    }
    return [];
}

impl NaIRGenPass._isinstance_static_verdict(
    name: str, operand: ir.Value
) -> (bool | None) {
    if name == "tuple" {
        return self._tuple_struct_of_value(operand) is not None;
    }
    if name == "bytes" {
        return self._is_bytes_value(operand);
    }
    if name == "bytearray" {
        _ba = self.list_types.get("u8");
        return _ba is not None and operand.type == _ba.as_pointer();
    }
    return None;
}

impl NaIRGenPass._isinstance_abc_reduction(
    type_expr: uni.UniNode, name: str
) -> (list[str] | None) {
    if name in self.struct_types or name in self.enum_types {
        return None;
    }
    try {
        import from jaclang.compiler.types.types { ClassType as _AbcClassType }
    } except ImportError {
        return None;
    }
    t = type_expr.type if isinstance(type_expr, uni.Expr) else None;
    if not isinstance(t, _AbcClassType) or t._shared is None {
        return None;
    }
    if not t.shared.is_from_stdlib_stub {
        return None;
    }
    cn = t.shared.class_name;
    if cn in _NA_ABC_REDUCTIONS {
        return list(_NA_ABC_REDUCTIONS[cn]);
    }
    if cn in _NA_ABC_OPAQUE {
        return [];
    }
    return None;
}

impl NaIRGenPass._isinstance_target_names(
    nd: uni.FuncCall, operand: ir.Value, type_arg: uni.UniNode
) -> (list[str] | None) {
    raw: list[uni.UniNode] = list(type_arg.values or [])
        if isinstance(type_arg, uni.TupleVal)
        else [type_arg];
    pyb_operand = self._isinstance_operand_is_pyb(nd, operand);
    names: list[str] = [];
    for v in raw {
        nm = self._isinstance_type_name(v);
        if nm is None {
            continue;
        }
        reduced = self._isinstance_abc_reduction(v, nm);
        if reduced is None {
            if nm not in names {
                names.append(nm);
            }
            continue;
        }
        if not reduced or pyb_operand {
            self.emit(
                E5092,
                node_override=nd,
                kind="builtin call",
                name=f"isinstance against `{nm}`",
                help_text=(
                    "This operand's class inherits a Python-side base, so which abstract base classes it inhabits is decided by an MRO this native unit only holds a shadow handle to. Test the concrete type instead (`list`, `dict`, an archetype), or move the code to a @sv/Python context."
                        if pyb_operand
                        else "This abstract base class has no exact answer over native values -- an archetype can inhabit it without naming it, so a native check would have to guess. Test the concrete type instead (`list`, `dict`, an archetype), or move the code to a @sv/Python context."
                )
            );
            return None;
        }
        for _b in reduced {
            if _b not in names {
                names.append(_b);
            }
        }
        if nm not in names and self._vtable_candidates([nm]) {
            names.append(nm);
        }
    }
    return names;
}

impl NaIRGenPass._isinstance_operand_is_pyb(
    nd: uni.FuncCall, operand: ir.Value
) -> bool {
    arch = self._isinstance_operand_arch(nd, operand);
    if arch is None {
        return False;
    }
    for cand in self._mro_of(arch) {
        if self._pyb_base_of(cand) is not None {
            return True;
        }
    }
    return False;
}

impl NaIRGenPass._isinstance_type_name(nd: uni.UniNode) -> (str | None) {
    if (
        isinstance(nd, uni.FuncCall)
        and self._get_name(nd.target) == "type"
        and nd.params
        and len(nd.params) == 1
        and isinstance(nd.params[0], (uni.Null, uni.Ellipsis))
    ) {
        import from jaclang.compiler.symbol_utils { classify_call, CallKind }
        if classify_call(nd) == CallKind.BUILTIN {
            return "NoneType" if isinstance(nd.params[0], uni.Null) else "ellipsis";
        }
        return None;
    }
    _mn_nd = nd;
    while isinstance(_mn_nd, uni.AtomUnit) and _mn_nd.value is not None {
        _mn_nd = _mn_nd.value;
    }
    if self._mono_mangle_map
        and isinstance(_mn_nd, uni.Name)
        and _mn_nd.sym is not None {
        nd = _mn_nd;
        _mn_sym = _mn_nd.sym;
        assert _mn_sym is not None;
        _mn_decl = _mn_sym.decl.name_of if _mn_sym.decl is not None else None;
        if isinstance(_mn_decl, uni.ParamVar) and _mn_decl.type_tag is not None {
            _mn_tag: uni.UniNode = _mn_decl.type_tag.tag;
            while isinstance(_mn_tag, uni.AtomUnit) and _mn_tag.value is not None {
                _mn_tag = _mn_tag.value;
            }
            if (
                isinstance(_mn_tag, uni.AtomTrailer)
                and isinstance(_mn_tag.target, uni.Name)
                and _mn_tag.target.value == "type"
                and isinstance(_mn_tag.right, uni.IndexSlice)
                and len(_mn_tag.right.slices) == 1
            ) {
                _mn_inner = _mn_tag.right.slices[0].start;
                if isinstance(_mn_inner, uni.Name)
                    and _mn_inner.value in self._mono_mangle_map {
                    return self._mono_mangle_map[_mn_inner.value];
                }
            }
        }
    }
    _alias_nm = self._arch_alias_target(nd);
    if _alias_nm is not None {
        return _alias_nm;
    }
    return self._get_name(nd) or self._module_class_name(nd);
}

impl NaIRGenPass._enum_union_tags(
    operand_expr: uni.UniNode, names: list[str]
) -> tuple[list[int], list[str]] {
    try {
        import from jaclang.compiler.types.types {
            ClassType as _EnClassType,
            EnumMemberType as _EnMemberType,
            UnionType as _EnUnionType
        }
    } except ImportError {
        return ([], names, );
    }
    t = operand_expr.type if isinstance(operand_expr, uni.Expr) else None;
    members: list[TypeBase] = [];
    if isinstance(t, _EnUnionType) {
        members = list(t.types or []);
    } elif t is not None {
        members = [t];
    }
    if not members {
        return ([], names, );
    }
    member_rows: list[tuple[str, bool, list[int]]] = [];
    for m in members {
        cls = m.enum_class if isinstance(m, _EnMemberType) else m;
        if not isinstance(cls, _EnClassType) or cls._shared is None {
            return ([], names, );
        }
        cn = cls.shared.class_name;
        if cls.is_enum_class() {
            member_rows.append((cn, True, [0], ));
        } elif cn in ("NoneType", "None") {
            member_rows.append((cn, False, [8], ));
        } elif cn == "bool" {
            member_rows.append((cn, False, [7], ));
        } elif cn == "int" {
            member_rows.append((cn, False, [0, 7], ));
        } elif cn == "float" {
            member_rows.append((cn, False, [1], ));
        } elif cn == "str" {
            member_rows.append((cn, False, [2], ));
        } elif cn in ("list", "dict", "set", "tuple") {
            member_rows.append((cn, False, [3, 4, 5], ));
        } else {
            member_rows.append((cn, False, [6], ));
        }
    }
    resolved: list[int] = [];
    still: list[str] = [];
    for nm in names {
        hit = False;
        for row in member_rows {
            if row[0] == nm and row[1] {
                clash = False;
                for other in member_rows {
                    if other[0] != nm and (0 in other[2]) {
                        clash = True;
                        break;
                    }
                }
                hit = not clash;
                break;
            }
        }
        if hit {
            if 0 not in resolved {
                resolved.append(0);
            }
        } else {
            still.append(nm);
        }
    }
    return (resolved, still, );
}

impl NaIRGenPass._emit_isinstance(nd: uni.FuncCall) -> (ir.Value | None) {
    i1 = ir.IntType(1);
    i8 = ir.IntType(8);
    params: list[uni.Expr | uni.KWPair] = list(nd.params or []);
    if len(params) < 2 {
        self._emit_unsupported_builtin_call(nd, "isinstance");
        return None;
    }
    operand = self._codegen_expr(params[0]);
    if operand is None {
        return None;
    }
    if self._opt_payload_of(operand.type) is None {
        if not isinstance(operand.type, ir.PointerType) {
            return self._emit_isinstance_core(nd, operand);
        }

        _nn_fn = self.builder.block.function;
        _nn_bb = _nn_fn.append_basic_block("isinst.nn");
        _nn_done_bb = _nn_fn.append_basic_block("isinst.nn.done");
        _nn_ok = self.builder.icmp_unsigned(
            "!=", operand, ir.Constant(operand.type, None), name="isinst.nonnull"
        );
        _nn_entry = self.builder.block;
        self.builder.cbranch(_nn_ok, _nn_bb, _nn_done_bb);
        self.builder.position_at_end(_nn_bb);
        _nn_inner = self._emit_isinstance_core(nd, operand);
        _nn_inner_bb = self.builder.block;
        self.builder.branch(_nn_done_bb);
        self.builder.position_at_end(_nn_done_bb);
        if _nn_inner is None {
            return None;
        }
        _nn_res = self.builder.phi(i1, name="isinst.nn.res");
        _nn_res.add_incoming(ir.Constant(i1, 0), _nn_entry);
        _nn_res.add_incoming(_nn_inner, _nn_inner_bb);
        return _nn_res;
    }
    fn = self.builder.block.function;
    some_bb = fn.append_basic_block("isinst.opt.some");
    done_bb = fn.append_basic_block("isinst.opt.done");
    opt_tag = self.builder.extract_value(operand, 0, name="isinst.opt.tag");
    opt_set = self.builder.icmp_signed(
        "!=", opt_tag, ir.Constant(i8, 0), name="isinst.opt.set"
    );
    payload = self.builder.extract_value(operand, 1, name="isinst.opt.val");
    entry_bb = self.builder.block;
    self.builder.cbranch(opt_set, some_bb, done_bb);
    self.builder.position_at_end(some_bb);
    inner = self._emit_isinstance_core(nd, payload);
    inner_bb = self.builder.block;
    self.builder.branch(done_bb);
    self.builder.position_at_end(done_bb);
    if inner is None {
        return None;
    }
    res = self.builder.phi(i1, name="isinst.opt.res");
    res.add_incoming(ir.Constant(i1, 0), entry_bb);
    res.add_incoming(inner, inner_bb);
    return res;
}

impl NaIRGenPass._emit_isinstance_core(
    nd: uni.FuncCall, operand: ir.Value
) -> (ir.Value | None) {
    i1 = ir.IntType(1);
    i8 = ir.IntType(8);
    params: list[uni.Expr | uni.KWPair] = list(nd.params or []);

    type_arg = params[1];
    if not isinstance(type_arg, uni.TupleVal) {
        _rt_res = self._emit_isinstance_runtime(nd, operand, type_arg);
        if _rt_res is not None {
            return _rt_res;
        }
    }
    names = self._isinstance_target_names(nd, operand, type_arg);
    if names is None {
        return None;
    }
    _short = self._isinstance_unprovable_class(
        names, self._isinstance_operand_arch(nd, operand)
    );
    if _short is not None {
        self.emit(
            E5092,
            node_override=nd,
            kind="builtin call",
            name=f"isinstance against `{'`, `'.join(names)}`",
            help_text=(
                f"`{_short}` subclasses a class another module defines, so this unit linearized it from a base whose own bases it could not see yet -- its ancestor chain stops one link short of the classes named here, and answering from it is how a check reports `False` for a base the operand genuinely derives from. Test the concrete class instead, or declare `{_short}` in the module that defines its base."
            )
        );
        return None;
    }
    tags: list[int] = [];
    unresolved: list[str] = [];
    static_seen = False;
    static_hit = False;
    subject = params[0];
    source_type = subject.type if isinstance(subject, uni.Expr) else None;

    if self?.jacval_type
        and operand.type == self.jacval_type
        and names
        and all(name in ("bytes", "bytearray") for name in names) {
        if self._nogc_headerless() {
            self._emit_unsupported_builtin_call(nd, "isinstance");
            return None;
        }
        buffer_match = self._emit_buffer_isinstance(
            self.builder.extract_value(operand, 0, name="buffer.tag"),
            self.builder.extract_value(operand, 1, name="buffer.payload"),
            names
        );
        if buffer_match is None {
            self._emit_unsupported_builtin_call(nd, "isinstance");
        }
        return buffer_match;
    }
    if operand.type == i8.as_pointer()
        and names
        and all(name in ("str", "bytes") for name in names)
        and self._source_may_hold_bytes(source_type) {
        if self._nogc_headerless() {
            self._emit_unsupported_builtin_call(nd, "isinstance");
            return None;
        }
        payload = self.builder.ptrtoint(operand, ir.IntType(64), name="sb.payload");
        is_bytes = self._emit_buffer_isinstance(ir.Constant(i8, 2), payload, ["bytes"]);
        if is_bytes is None {
            self._emit_unsupported_builtin_call(nd, "isinstance");
            return None;
        }
        present = self.builder.icmp_unsigned(
            "!=", payload, ir.Constant(payload.type, 0), name="sb.present"
        );
        is_str = self.builder.and_(
            present, self.builder.not_(is_bytes, name="sb.notbytes"), name="sb.str"
        );
        sb_hit: (ir.Value | None) = None;
        for name in names {
            one = is_bytes if name == "bytes" else is_str;
            sb_hit = one
                if sb_hit is None
                else self.builder.or_(sb_hit, one, name="sb.or");
        }
        if self._is_owned(operand) {
            self._emit_rc_release_simple(operand, op="isinstance_arg", loc="");
        }
        return sb_hit;
    }
    source_members = source_type.types
        if isinstance(source_type, UnionType)
        else [source_type];
    present_members = [
        member
        for member in source_members
        if not (
            isinstance(member, ClassType)
            and member.shared.class_name in ("None", "NoneType")
        )
    ];
    known_string = len(present_members) == 1
        and isinstance(present_members[0], ClassType)
        and present_members[0].shared.class_name == "str";
    for nm in names {
        verdict = True
            if nm == "str" and known_string
            else self._isinstance_static_verdict(nm, operand);
        if verdict is not None {
            static_seen = True;
            static_hit = static_hit or verdict;
            continue;
        }
        nm_tags = self._jacval_tags_for_type(nm);
        if not nm_tags {
            unresolved.append(nm);
        }
        for t in nm_tags {
            if t not in tags {
                tags.append(t);
            }
        }
    }
    if static_hit {
        if isinstance(operand.type, ir.PointerType) and self._is_owned(operand) {
            self._emit_rc_release_simple(operand, op="isinstance_arg", loc="");
        }
        return ir.Constant(i1, 1);
    }
    if unresolved {
        (_enum_tags, unresolved) = self._enum_union_tags(params[0], unresolved);
        for _et in _enum_tags {
            if _et not in tags {
                tags.append(_et);
            }
        }
    }
    if unresolved {
        if not tags {
            return self._emit_isinstance_user(nd, operand, unresolved);
        }
        return self._emit_isinstance_mixed(nd, operand, tags, unresolved);
    }
    if not tags {
        if static_seen {
            if isinstance(operand.type, ir.PointerType) and self._is_owned(operand) {
                self._emit_rc_release_simple(operand, op="isinstance_arg", loc="");
            }
            return ir.Constant(i1, 0);
        }
        self._emit_unsupported_builtin_call(nd, "isinstance");
        return None;
    }
    if isinstance(operand.type, ir.PointerType) {
        _pt_res = self._emit_isinstance_ptr_tags(operand, tags);
        if self._is_owned(operand) {
            self._emit_rc_release_simple(operand, op="isinstance_arg", loc="");
        }
        return _pt_res;
    }
    boxed = self._box_to_jacval(operand);
    tag = self.builder.extract_value(boxed, 0, name="isinst.tag");
    result: (ir.Value | None) = None;
    for t in sorted(tags) {
        cmp = self.builder.icmp_unsigned(
            "==", tag, ir.Constant(i8, t), name="isinst.cmp"
        );
        if t == 2
            and "str" in names
            and operand.type == self.jacval_type
            and self._source_may_hold_bytes(source_type)
            and not self._nogc_headerless() {
            is_bytes = self._emit_buffer_isinstance(
                tag,
                self.builder.extract_value(boxed, 1, name="isinst.payload"),
                ["bytes"]
            );
            if is_bytes is not None {
                cmp = self.builder.and_(
                    cmp,
                    self.builder.not_(is_bytes, name="isinst.notbytes"),
                    name="isinst.str"
                );
            }
        }
        result = cmp
            if result is None
            else self.builder.or_(result, cmp, name="isinst.or");
    }

    if isinstance(operand.type, ir.PointerType) and self._is_owned(operand) {
        self._emit_rc_release_simple(operand, op="isinstance_arg", loc="");
    }
    return result;
}

impl NaIRGenPass._emit_buffer_isinstance(
    tag: ir.Value, payload: ir.Value, names: list[str]
) -> (ir.Value | None) {
    i1 = ir.IntType(1);
    i8 = ir.IntType(8);
    heap = self.builder.or_(
        self.builder.icmp_unsigned("==", tag, ir.Constant(i8, 2)),
        self.builder.or_(
            self.builder.icmp_unsigned("==", tag, ir.Constant(i8, 3)),
            self.builder.icmp_unsigned("==", tag, ir.Constant(i8, 6))
        )
    );
    safe_payload = self.builder.select(heap, payload, ir.Constant(payload.type, 0));
    pointer = self.builder.inttoptr(safe_payload, i8.as_pointer(), name="buffer.ptr");
    buffer_names = ["list_u8" if name == "bytearray" else "bytes" for name in names];
    b = self.builder;
    i64 = ir.IntType(64);
    buffer_entry = b.block;
    inspect = b.append_basic_block("buffer.inspect");
    literal = b.append_basic_block("buffer.literal");
    allocated = b.append_basic_block("buffer.allocated");
    done = b.append_basic_block("buffer.done");
    b.cbranch(
        b.icmp_unsigned("!=", safe_payload, ir.Constant(payload.type, 0)), inspect, done
    );
    b.position_at_end(inspect);
    rc = b.load(
        b.bitcast(b.gep(pointer, [ir.Constant(i64, HDR_RC_OFF)]), i64.as_pointer())
    );
    compact = b.and_(
        b.icmp_unsigned("==", tag, ir.Constant(i8, 2)),
        b.icmp_unsigned("==", rc, ir.Constant(i64, RC_SENTINEL))
    );
    b.cbranch(compact, literal, allocated);

    b.position_at_end(literal);
    marker = b.load(
        b.bitcast(b.gep(pointer, [ir.Constant(i64, HDR_DTOR_OFF)]), i64.as_pointer())
    );
    literal_hit = b.and_(
        ir.Constant(i1, 1 if "bytes" in names else 0),
        b.icmp_unsigned("==", marker, ir.Constant(i64, 0))
    );
    b.branch(done);
    b.position_at_end(allocated);
    hit = self._isinstance_class_name_hit(pointer, buffer_names);
    if hit is None {
        return None;
    }
    allocated_end = b.block;
    b.branch(done);
    b.position_at_end(done);
    buffer_match = b.phi(i1, name="buffer.match");
    buffer_match.add_incoming(ir.Constant(i1, 0), buffer_entry);
    buffer_match.add_incoming(literal_hit, literal);
    buffer_match.add_incoming(hit, allocated_end);
    return buffer_match;
}

impl NaIRGenPass._source_may_hold_bytes(source_type: (TypeBase | None)) -> bool {
    members = source_type.types
        if isinstance(source_type, UnionType)
        else [source_type];
    for member in members {
        if not isinstance(member, ClassType) {
            return True;
        }
        if member.shared.class_name in ("bytes", "object", "any", "Any") {
            return True;
        }
    }
    return False;
}

impl NaIRGenPass._emit_isinstance_ptr_tags(
    operand: ir.Value, tags: list[int]
) -> ir.Value {
    i1 = ir.IntType(1);
    _prefixes: dict[int, str] = {3: "list_", 4: "dict_", 5: "set_"};
    if 6 in tags {
        return ir.Constant(i1, 1);
    }
    _want = [
        _prefixes[t]
        for t in sorted(tags)
        if t in _prefixes
    ];
    if not _want {
        return ir.Constant(i1, 0);
    }
    raw = self.builder.bitcast(
        operand, ir.IntType(8).as_pointer(), name="isinst.hdr.raw"
    );
    return self._emit_hdr_tag_is(self.builder, raw, _want, exact=False);
}

impl NaIRGenPass._emit_isinstance_mixed(
    nd: uni.FuncCall, operand: ir.Value, tags: list[int], names: list[str]
) -> (ir.Value | None) {
    i1 = ir.IntType(1);
    i8 = ir.IntType(8);
    i32 = ir.IntType(32);

    _by_name = self._isinstance_needs_class_name(names);
    if _by_name and self._nogc_headerless() {
        self._emit_unsupported_builtin_call(nd, "isinstance");
        return None;
    }
    target_vtables = [] if _by_name else self._vtable_candidates(names);
    if not _by_name and not target_vtables {
        self._emit_unsupported_builtin_call(nd, "isinstance");
        return None;
    }

    boxed = self._box_to_jacval(operand);
    tag = self.builder.extract_value(boxed, 0, name="isinst.tag");
    payload = self.builder.extract_value(boxed, 1, name="isinst.payload");

    prim: (ir.Value | None) = None;
    for t in sorted(tags) {
        cmp = self.builder.icmp_unsigned(
            "==", tag, ir.Constant(i8, t), name="isinst.cmp"
        );
        prim = cmp if prim is None else self.builder.or_(prim, cmp, name="isinst.or");
    }
    if prim is None {
        prim = ir.Constant(i1, 0);
    }

    pre_bb = self.builder.block;
    obj_bb = self.builder.append_basic_block(name="isinst.mix.obj");
    load_bb = self.builder.append_basic_block(name="isinst.mix.load");
    merge_bb = self.builder.append_basic_block(name="isinst.mix.merge");
    is_obj = self.builder.icmp_unsigned(
        "==", tag, ir.Constant(i8, 6), name="isinst.isobj"
    );
    self.builder.cbranch(is_obj, obj_bb, merge_bb);

    self.builder.position_at_end(obj_bb);
    is_null = self.builder.icmp_signed(
        "==", payload, ir.Constant(payload.type, 0), name="isinst.mix.null"
    );
    self.builder.cbranch(is_null, merge_bb, load_bb);

    self.builder.position_at_end(load_bb);
    user_or: (ir.Value | None) = None;
    if _by_name {
        user_or = self._isinstance_class_name_hit(
            self.builder.inttoptr(payload, i8.as_pointer(), name="isinst.mix.obj"),
            names
        );
        if user_or is None {
            self._emit_unsupported_builtin_call(nd, "isinstance");
            return None;
        }
    } else {
        i8_pp = i8.as_pointer().as_pointer();
        slot_pp = self.builder.inttoptr(
            payload, i8_pp.as_pointer(), name="isinst.mix.slot"
        );
        vptr = self.builder.load(slot_pp, name="isinst.mix.vptr");
        for vt in target_vtables {
            vt_base = self.builder.gep(
                vt, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="isinst.mix.vt"
            );
            eq = self.builder.icmp_unsigned("==", vptr, vt_base, name="isinst.mix.eq");
            user_or = eq
                if user_or is None
                else self.builder.or_(user_or, eq, name="isinst.mix.uor");
        }
        if user_or is not None {
            user_or = self._isinstance_name_fallback(
                user_or,
                self.builder.inttoptr(payload, i8.as_pointer(), name="isinst.mix.o"),
                names,
                "isinst.mix"
            );
        }
    }
    end_load = self.builder.block;
    self.builder.branch(merge_bb);

    self.builder.position_at_end(merge_bb);
    result = self.builder.phi(i1, name="isinst.mix.result");
    result.add_incoming(prim, pre_bb);
    result.add_incoming(ir.Constant(i1, 0), obj_bb);
    result.add_incoming(user_or, end_load);

    if isinstance(operand.type, ir.PointerType) and self._is_owned(operand) {
        self._emit_rc_release_simple(operand, op="isinstance_arg", loc="");
    }
    return result;
}

impl NaIRGenPass._emit_isinstance_user(
    nd: uni.FuncCall, operand: ir.Value, names: list[str]
) -> (ir.Value | None) {
    i1 = ir.IntType(1);
    i8 = ir.IntType(8);
    i32 = ir.IntType(32);

    if not isinstance(operand.type, ir.PointerType) {
        if self?.jacval_type and operand.type == self.jacval_type {
            return self._emit_isinstance_mixed(nd, operand, [], names);
        }
        self._emit_unsupported_builtin_call(nd, "isinstance");
        return None;
    }

    if self._isinstance_needs_class_name(names) {
        _nm_hit = (
            None
                if self._nogc_headerless()
                else self._isinstance_class_name_hit(operand, names)
        );
        if _nm_hit is None {
            self._emit_unsupported_builtin_call(nd, "isinstance");
            return None;
        }
        if self._is_owned(operand) {
            self._emit_rc_release_simple(operand, op="isinstance_arg", loc="");
        }
        return _nm_hit;
    }

    target_vtables = self._vtable_candidates(names);
    if not target_vtables {
        self._emit_unsupported_builtin_call(nd, "isinstance");
        return None;
    }

    struct_name = self._struct_name_of(nd.params[0] if nd.params else None);
    if (
        struct_name is not None
        and struct_name in self.struct_types
        and not self._arch_has_vtable(struct_name)
    ) {
        if self._is_owned(operand) {
            self._emit_rc_release_simple(operand, op="isinstance_arg", loc="");
        }
        return ir.Constant(i1, 0);
    }

    pre_bb = self.builder.block;
    null_ptr = ir.Constant(operand.type, None);
    is_null = self.builder.icmp_unsigned(
        "==", operand, null_ptr, name="isinst.null.chk"
    );
    nonnull_bb = self.builder.append_basic_block(name="isinst.nonnull");
    merge_bb = self.builder.append_basic_block(name="isinst.merge");
    self.builder.cbranch(is_null, merge_bb, nonnull_bb);

    self.builder.position_at_end(nonnull_bb);
    i8_pp = i8.as_pointer().as_pointer();
    op_as = self.builder.bitcast(operand, i8_pp.as_pointer(), name="isinst.obj");
    vptr = self.builder.load(op_as, name="isinst.vptr");
    cmp: (ir.Value | None) = None;
    for vt in target_vtables {
        vt_base = self.builder.gep(
            vt, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="isinst.vt.base"
        );
        eq = self.builder.icmp_unsigned("==", vptr, vt_base, name="isinst.eq");
        cmp = eq if cmp is None else self.builder.or_(cmp, eq, name="isinst.or");
    }
    if cmp is not None
        and self._vtable_slot_certain(
            self._flow_narrowed_type_of(nd.params[0] if nd.params else None)
        ) {
        cmp = self._isinstance_vtable_fallback(cmp, vptr, names, "isinst");
    } elif cmp is not None {
        cmp = self._isinstance_name_fallback(cmp, operand, names, "isinst");
    }

    if self._is_owned(operand) {
        self._emit_rc_release_simple(operand, op="isinstance_arg", loc="");
    }
    end_nonnull = self.builder.block;
    self.builder.branch(merge_bb);

    self.builder.position_at_end(merge_bb);
    result = self.builder.phi(i1, name="isinst.result");
    result.add_incoming(ir.Constant(i1, 0), pre_bb);
    result.add_incoming(cmp, end_nonnull);
    return result;
}

impl NaIRGenPass._flow_future_licensed(nd: uni.ConcurrentExpr) -> (uni.Name | None) {
    asgn = nd.parent;
    if not (
        isinstance(asgn, uni.Assignment)
        and asgn.value is nd
        and asgn.aug_op is None
        and len(asgn.target) == 1
        and isinstance(asgn.target[0], uni.Name)
    ) {
        return None;
    }
    h = asgn.target[0];
    if h.sym is None {
        return None;
    }
    _fn = asgn.enclosing_decl(uni.Ability);
    _scope = _fn if _fn is not None else asgn.find_parent_of_type(uni.ModuleCode);
    if _scope is None {
        return None;
    }
    _spawn_loop = (
        asgn.find_parent_of_type(uni.InForStmt)
        or asgn.find_parent_of_type(uni.WhileStmt)
        or asgn.find_parent_of_type(uni.IterForStmt)
    );
    _waits = 0;
    for use in _scope.element_sub_nodes(uni.Name) {
        if use.sym is not h.sym or use is h {
            continue;
        }
        _p = use.parent;
        _use_loop = (
            use.find_parent_of_type(uni.InForStmt)
            or use.find_parent_of_type(uni.WhileStmt)
            or use.find_parent_of_type(uni.IterForStmt)
        );
        if isinstance(_p, uni.ConcurrentExpr)
            and _p.target is use
            and _p.tok is not None
            and _p.tok.name == Tok.KW_WAIT
            and _use_loop is _spawn_loop {
            _waits += 1;
            continue;
        }
        return None;
    }
    if _waits != 1 {
        return None;
    }
    return h;
}

impl NaIRGenPass._try_flow_future(nd: uni.ConcurrentExpr) -> (ir.Value | None) {
    if nd.tok is None {
        return None;
    }
    _par_ok = (self.module.gen.nogc_enforced and self._gc_mode() == "none")
        or (self._gc_mode() == "rc" and not self._rc_debug_codegen);
    if not _par_ok or self._target_is_wasm() or self._gen_ctx is not None {
        return None;
    }
    i64 = ir.IntType(64);
    i32 = ir.IntType(32);
    i8p = ir.IntType(8).as_pointer();
    if nd.tok.name == Tok.KW_WAIT {
        if not isinstance(nd.target, uni.Name) or nd.target.sym is None {
            return None;
        }
        _meta = self.flow_future_meta.get(id(nd.target.sym));
        if _meta is None {
            return None;
        }
        (fut_ty, res_ty) = _meta;
        _slot = self.local_vars.get(nd.target.sym_name);
        if _slot is None {
            _slot = self.global_vars.get(nd.target.sym_name);
        }
        if _slot is None {
            return None;
        }
        _hv = self.builder.load(_slot, name="fut.h");
        if isinstance(_hv.type, ir.DoubleType) {
            _hv = self.builder.bitcast(_hv, i64, name="fut.h.i");
        }
        if isinstance(_hv.type, ir.PointerType) {
            _fut = self.builder.bitcast(_hv, fut_ty.as_pointer(), name="fut.p");
        } else {
            _fut = self.builder.inttoptr(_hv, fut_ty.as_pointer(), name="fut.p");
        }
        _tid = self.builder.load(
            self.builder.gep(
                _fut, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="fut.tid.s"
            ),
            name="fut.tid"
        );
        _join_bb = self.builder.function.append_basic_block("fut.join");
        _done_bb = self.builder.function.append_basic_block("fut.done");
        self.builder.cbranch(
            self.builder.icmp_signed("!=", _tid, ir.Constant(i64, 0), name="fut.live"),
            _join_bb,
            _done_bb
        );
        self.builder.position_at_end(_join_bb);
        _pjoin = self._get_or_declare_extern("pthread_join", i32, [i64, i8p]);
        self.builder.call(_pjoin, [_tid, ir.Constant(i8p, None)]);
        self.builder.branch(_done_bb);
        self.builder.position_at_end(_done_bb);
        _res = self.builder.load(
            self.builder.gep(
                _fut, [ir.Constant(i32, 0), ir.Constant(i32, 1)], name="fut.res.s"
            ),
            name="fut.res"
        );
        _free = self._get_or_declare_extern("free", ir.VoidType(), [i8p]);
        self.builder.call(_free, [self.builder.bitcast(_fut, i8p, name="fut.i8")]);
        if isinstance(res_ty, ir.PointerType) {
            self._mark_owned(_res);
        }
        return _res;
    }
    if nd.tok.name != Tok.KW_FLOW {
        return None;
    }
    call = nd.target;
    if not isinstance(call, uni.FuncCall) or not isinstance(call.target, uni.Name) {
        return None;
    }
    fname = call.target.sym_name;
    callee = self.scope.function(fname);
    if callee is None
        or not isinstance(callee, ir.Function)
        or fname in self.clib_fn_abi
        or fname in self.clib_extern_names {
        return None;
    }
    _res_ty = callee.function_type.return_type;
    _res_ok = (isinstance(_res_ty, ir.IntType) and _res_ty.width == 64)
        or isinstance(_res_ty, ir.DoubleType)
        or isinstance(_res_ty, ir.PointerType);
    if not _res_ok {
        return None;
    }
    h = self._flow_future_licensed(nd);
    if h is None {
        return None;
    }
    _argv: list[ir.Value] = [];
    for p in (call.params or []) {
        if isinstance(p, uni.KWPair) {
            return None;
        }
        _v = self._codegen_expr(p);
        if _v is None {
            return None;
        }
        _argv.append(_v);
    }
    if len(_argv) != len(callee.args) {
        return None;
    }
    _cargs: list[ir.Value] = [];
    for (i, a) in enumerate(_argv) {
        _cargs.append(self._coerce_type(a, callee.args[i].type));
    }
    fut_ty = ir.LiteralStructType([i64, _res_ty] + [a.type for a in _cargs]);
    self._str_count += 1;
    _fid = self._str_count;
    _task_fn = ir.Function(
        self.llvm_module, ir.FunctionType(i8p, [i8p]), name=f"__jac_flow_task_{_fid}"
    );
    _task_fn.linkage = "private";
    _tb = ir.IRBuilder(_task_fn.append_basic_block("entry"));
    _tf = _tb.bitcast(_task_fn.args[0], fut_ty.as_pointer(), name="t.fut");
    _t_args: list[ir.Value] = [];
    for i in range(len(_cargs)) {
        _t_args.append(
            _tb.load(
                _tb.gep(
                    _tf,
                    [ir.Constant(i32, 0), ir.Constant(i32, 2 + i)],
                    name=f"t.a{i}.s"
                ),
                name=f"t.a{i}"
            )
        );
    }
    _t_res = _tb.call(callee, _t_args, name="t.call");
    _tb.store(
        _t_res, _tb.gep(_tf, [ir.Constant(i32, 0), ir.Constant(i32, 1)], name="t.res.s")
    );
    if self._gc_mode() != "none" {
        _saved_b = self._builder;
        self._builder = _tb;
        for (i, a) in enumerate(_cargs) {
            if isinstance(a.type, ir.PointerType) {
                self._emit_rc_release_simple(_t_args[i], op="flow_arg", loc="");
            }
        }
        self._builder = _saved_b;
    }
    _tb.ret(ir.Constant(i8p, None));
    _malloc = self._get_or_declare_extern("malloc", i8p, [i64]);
    _sz = self.builder.ptrtoint(
        self.builder.gep(
            ir.Constant(fut_ty.as_pointer(), None),
            [ir.Constant(i32, 1)],
            name="fut.szp"
        ),
        i64,
        name="fut.sz"
    );
    _fut8 = self.builder.call(_malloc, [_sz], name="fut.raw");
    _fut = self.builder.bitcast(_fut8, fut_ty.as_pointer(), name="fut.new");
    for (i, a) in enumerate(_cargs) {
        if isinstance(a.type, ir.PointerType) and self._gc_mode() != "none" {
            self._emit_rc_retain(a, op="flow_arg", loc="");
        }
        self.builder.store(
            a,
            self.builder.gep(
                _fut, [ir.Constant(i32, 0), ir.Constant(i32, 2 + i)], name=f"fut.a{i}.s"
            )
        );
    }
    _tid_slot = self.builder.gep(
        _fut, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="fut.tid.w"
    );
    self.builder.store(ir.Constant(i64, 0), _tid_slot);
    _thr_fnty_p = ir.FunctionType(i8p, [i8p]).as_pointer();
    _pcreate = self._get_or_declare_extern(
        "pthread_create", i32, [i64.as_pointer(), i8p, _thr_fnty_p, i8p]
    );
    self._emit_rc_mark_threaded();
    _crc = self.builder.call(
        _pcreate, [_tid_slot, ir.Constant(i8p, None), _task_fn, _fut8], name="fut.crc"
    );
    _seq_bb = self.builder.function.append_basic_block("fut.seq");
    _ok_bb = self.builder.function.append_basic_block("fut.spawned");
    self.builder.cbranch(
        self.builder.icmp_signed("!=", _crc, ir.Constant(i32, 0), name="fut.crc.bad"),
        _seq_bb,
        _ok_bb
    );
    self.builder.position_at_end(_seq_bb);
    self.builder.store(ir.Constant(i64, 0), _tid_slot);
    self.builder.call(_task_fn, [_fut8]);
    self.builder.branch(_ok_bb);
    self.builder.position_at_end(_ok_bb);
    self.flow_future_meta[id(h.sym)] = (fut_ty, _res_ty);
    _hraw = self.builder.ptrtoint(_fut8, i64, name="fut.h.raw");
    if isinstance(_res_ty, ir.DoubleType) {
        return self.builder.bitcast(_hraw, ir.DoubleType(), name="fut.h.f");
    }
    if isinstance(_res_ty, ir.PointerType) {
        return self.builder.bitcast(_fut8, _res_ty, name="fut.h.p");
    }
    return _hraw;
}

impl NaIRGenPass._empty_ctor_args_of(nd: uni.FuncCall) -> list[TypeBase] {
    _own = self._container_type_args(nd?.type);
    if _own {
        return _own;
    }
    _cur: (uni.UniNode | None) = nd;
    _par = _cur?.parent;
    while isinstance(_par, uni.CfgExpr) {
        _cur = _par;
        _par = _par.parent;
    }
    if isinstance(_par, uni.IfElseExpr) {
        _sib = _par.else_value if _par.value is _cur else _par.value;
        if _sib is not _cur {
            _sib_e = self._unwrap_cfg_expr(_sib);
            return self._container_type_args(
                _sib_e.type if isinstance(_sib_e, uni.Expr) else None
            );
        }
    }
    return [];
}

impl NaIRGenPass._unwrap_cfg_expr(e: any) -> any {
    _cur = e;
    while isinstance(_cur, uni.CfgExpr) {
        _cur = _cur.expr;
    }
    return _cur;
}

impl NaIRGenPass._call_args_lowered(
    nd: uni.UniNode, func: ir.Function, func_name: str, coerced: list[ir.Value]
) -> bool {
    _n = min(len(coerced), len(func.args));
    for _i in range(_n) {
        if coerced[_i].type == func.args[_i].type {
            continue;
        }
        self.emit(
            E5092,
            node_override=nd,
            kind="call argument",
            name=f"{func_name} parameter {_i + 1}",
            help_text=f"The argument lowered to `{coerced[_i].type}` but "
            f"`{func_name}` takes `{func.args[_i].type}` there, and no "
            "coercion connects the two. Some type upstream of this call was "
            "lost -- an unlinked imported archetype, an erased container "
            "element, or a narrow the backend could not follow."
        );
        return False;
    }
    return True;
}

impl NaIRGenPass._spec_from_container_ptr(t: (ir.Type | None)) -> (str | None) {
    if t is None or not isinstance(t, ir.PointerType) {
        return None;
    }
    tables: list[dict[str, ir.IdentifiedStructType]] = [
        self.list_types,
        self.set_types
    ];
    for _tbl in tables {
        for (spec, lt) in _tbl.items() {
            if lt.as_pointer() == t {
                return spec;
            }
        }
    }
    return None;
}

impl NaIRGenPass._container_type_args(t: any) -> list[TypeBase] {
    _cands: list[TypeBase] = [];
    if isinstance(t, UnionType) and t.types {
        _cands = list(t.types);
    } elif isinstance(t, TypeBase) {
        _cands = [t];
    }
    for _cand in _cands {
        if isinstance(_cand, ClassType) {
            _targs = _cand.private.type_args;
            if _targs {
                return list(_targs);
            }
        }
    }
    return [];
}

impl NaIRGenPass._prep_kwbind_record(
    name: str,
    slot_type: ir.Type,
    args_idx: int,
    stored: ir.Value,
    bound_kind: (str | None),
    required_kind: (str | None),
    erased: bool = False,
    erased_want: (ir.Type | None) = None
) -> dict[str, any] {
    rec: dict[str, any] = {};
    rec["name"] = name;
    rec["slot_type"] = slot_type;
    rec["erased"] = erased;
    rec["erased_want"] = erased_want;
    rec["args_idx"] = args_idx;
    rec["alloca"] = None;
    rec["flag"] = None;
    rec["missing_msg"] = None;
    if bound_kind is not None {
        _noun = "argument" if bound_kind == "pos" else "keyword argument";
        rec["dup_msg"] = f"got multiple values for {_noun} '{name}'";
        return rec;
    }
    rec["dup_msg"] = f"got multiple values for keyword argument '{name}'";
    _al = self._entry_alloca(slot_type, f"kwbind.{name}");
    _init = self._coerce_type(stored, slot_type);
    if not self._is_owned(stored) {
        self._emit_elem_retain(self.builder, slot_type, _init);
    }
    self.builder.store(_init, _al);
    _fl = self._entry_alloca(ir.IntType(1), f"kwbind.{name}.bound");
    self.builder.store(ir.Constant(ir.IntType(1), 0), _fl);
    rec["alloca"] = _al;
    rec["flag"] = _fl;
    if required_kind is not None {
        rec["missing_msg"] = f"missing 1 required {required_kind} argument: '{name}'";
    }
    return rec;
}

impl NaIRGenPass._emit_kw_spread_refusal(nd: uni.FuncCall) -> None {
    self.emit(
        E5092,
        node_override=nd,
        kind="call argument unpacking",
        name="**",
        help_text="A `**` spread binds against the callee's declared parameters, so the callee's signature must be statically known and its `*args`/`**kwargs` packs must lay out natively. Call a declared function, or pass the arguments explicitly."
    );
}

impl NaIRGenPass._str_dict_helpers_of(value: ir.Value) -> (dict[str, any] | None) {
    for (key, dict_type) in self.dict_types.items() {
        if key.startswith("ptr:") and dict_type.as_pointer() == value.type {
            return self.dict_helpers.get(key);
        }
    }
    return None;
}

impl NaIRGenPass._kw_spread_fail(
    is_error: ir.Value, msg: str, deferred: (list[tuple[ir.Value, str]] | None)
) -> None {
    if deferred is None {
        self._emit_runtime_raise(is_error, "TypeError", msg);
    } else {
        deferred.append((is_error, msg));
    }
}

impl NaIRGenPass._bind_kw_spread(
    spread: ir.Value,
    helpers: dict[str, any],
    bind_records: list[dict[str, any]],
    loc: str,
    deferred: (list[tuple[ir.Value, str]] | None) = None
) -> ir.Value {
    i64 = ir.IntType(64);
    matched: ir.Value = ir.Constant(i64, 0);
    for rec in bind_records {
        key = self._make_global_string(rec["name"], name_prefix=".kwname");
        key_hash = ir.Constant(i64, self._static_str_hash(rec["name"]));
        present = self.builder.call(
            helpers["contains_ph"], [spread, key, key_hash], name="kwbind.present"
        );
        matched = self.builder.add(
            matched, self.builder.zext(present, i64), name="kwbind.matched"
        );
        if rec["alloca"] is None {
            self._kw_spread_fail(present, rec["dup_msg"], deferred);
            continue;
        }
        _want = rec["erased_want"];
        _box = rec["erased"]
            and not isinstance(helpers["val_type"], ir.PointerType)
            and self._erased_boxable(helpers["val_type"], _want);
        _fit_type = (self._opt_payload_of(_want) or _want)
            if rec["erased"] and _want is not None
            else rec["slot_type"];
        if not (_box and _want is None)
            and not self._kw_spread_value_fits(helpers["val_type"], _fit_type) {
            self._kw_spread_fail(
                present,
                f"argument '{rec[
                    'name'
                ]}' cannot take a value of the unpacked mapping's type",
                deferred
            );
            continue;
        }
        bound = self.builder.load(rec["flag"], name="kwbind.flag");
        self._kw_spread_fail(
            self.builder.and_(present, bound, name="kwbind.dup"),
            rec["dup_msg"],
            deferred
        );
        take = self.builder.and_(
            present, self.builder.not_(bound, name="kwbind.unset"), name="kwbind.do"
        );
        fn = self.builder.block.function;
        bind_bb = fn.append_basic_block("kwbind.set");
        cont_bb = fn.append_basic_block("kwbind.cont");
        self.builder.cbranch(take, bind_bb, cont_bb);
        self.builder.position_at_end(bind_bb);
        value: ir.Value = self.builder.call(
            helpers["get_ph"], [spread, key, key_hash], name="kwbind.get"
        );
        if _box {
            value = self._erased_box(value, _want);
        }
        value = self._coerce_type(value, rec["slot_type"]);
        if not _box {
            self._emit_elem_retain(self.builder, rec["slot_type"], value);
        }
        self._emit_elem_release(
            self.builder,
            rec["slot_type"],
            self.builder.load(rec["alloca"], name="kwbind.old")
        );
        self.builder.store(value, rec["alloca"]);
        self.builder.store(ir.Constant(ir.IntType(1), 1), rec["flag"]);
        self.builder.branch(cont_bb);
        self.builder.position_at_end(cont_bb);
    }
    return matched;
}

impl NaIRGenPass._kw_spread_value_fits(
    value_type: ir.Type, slot_type: ir.Type
) -> bool {
    if value_type == slot_type {
        return True;
    }
    if self?.jacval_type is not None and value_type == self.jacval_type {
        return True;
    }
    if isinstance(value_type, ir.IntType) {
        return isinstance(slot_type, (ir.IntType, ir.DoubleType))
            and (
                not isinstance(slot_type, ir.IntType)
                or slot_type.width >= value_type.width
            );
    }
    if self._str_desc_ty is not None and slot_type == self._str_desc_ty {
        return value_type == ir.IntType(8).as_pointer();
    }
    return False;
}

impl NaIRGenPass._consume_kw_spreads(
    nd: uni.FuncCall, order: list[str | uni.Expr], bind_records: list[dict[str, any]]
) -> None {
    callee = self._get_name(nd.target) or "function";
    if isinstance(nd.target, uni.AtomTrailer)
        and isinstance(nd.target.right, uni.Name) {
        callee = nd.target.right.sym_name;
    }
    loc = f"{os.path.basename(self.module.loc.mod_path)}:{nd.loc.first_line
        if nd.loc
        else 0}";
    for item in order {
        if isinstance(item, str) {
            continue;
        }
        spread = self._codegen_expr(item);
        helpers = self._str_dict_helpers_of(spread) if spread is not None else None;
        if spread is None or helpers is None {
            self.emit(
                E5092,
                node_override=nd,
                kind="call argument unpacking",
                name="**",
                help_text="A `**` spread must lower to a native str-keyed dict."
            );
            continue;
        }
        matched = self._bind_kw_spread(spread, helpers, bind_records, loc);
        owned = [spread] if self._is_owned(spread) else [];
        self._emit_runtime_raise(
            self.builder.icmp_signed(
                "!=",
                self.builder.call(helpers["len"], [spread], name="kwargs.len"),
                matched,
                name="kwargs.extra"
            ),
            "TypeError",
            f"{callee}() got an unexpected keyword argument",
            release_on_error=owned
        );
        if owned {
            self._emit_rc_release_simple(spread, op="kwargs_spread", loc=loc);
        }
    }
}

impl NaIRGenPass._codegen_sized_builtin_call(
    nd: uni.FuncCall, func_name: (str | None), call_kind: str
) -> (ir.Value | None) {
    if call_kind == "method" and isinstance(nd.target, uni.AtomTrailer) {
        _owner = self._get_name(nd.target.target);
        _attr = self._get_name(nd.target.right);
        if (
            _owner is not None
            and _attr == "wrap"
            and JAC_TYPE_REGISTRY.is_sized(_owner)
            and _owner not in self.local_vars
        ) {
            return self._codegen_sized_wrap(nd, _owner);
        }
        return None;
    }
    if func_name is None
        or func_name in self.local_vars
        or self._names_user_symbol(nd.target) {
        return None;
    }
    if JAC_TYPE_REGISTRY.is_sized(func_name) {
        return self._codegen_sized_cast(nd, func_name);
    }
    if func_name.startswith("wrapping_") and JAC_TYPE_REGISTRY.is_builtin(func_name) {
        return self._codegen_wrapping(nd, func_name);
    }
    return None;
}

impl NaIRGenPass._names_user_symbol(target: uni.UniNode) -> bool {
    if not isinstance(target, uni.Name) or target.sym is None {
        return False;
    }
    scope = target.sym.parent_tab;
    return not (isinstance(scope, uni.Module) and scope.stub_only);
}

impl NaIRGenPass._emit_take(nd: uni.FuncCall) -> (ir.Value | None) {
    params_l = list(nd.params or []);
    if len(params_l) != 1 or isinstance(params_l[0], uni.KWPair) {
        self.emit(E5092, node_override=nd, kind="take() call", name="take");
        return None;
    }
    _place = params_l[0];
    _slot = self._codegen_place_ptr(_place);
    if _slot is None {
        self.emit(
            E5092,
            node_override=_place,
            kind="take() place",
            name=type(_place).__name__,
            help_text="take() moves out of a local or an attribute of an archetype instance."
        );
        return None;
    }
    _val = self.builder.load(_slot, name="take.val");
    self.builder.store(ir.Constant(_slot.pointee_type, None), _slot);
    return _val;
}

impl NaIRGenPass._emit_swap(nd: uni.FuncCall) -> (ir.Value | None) {
    params_l: list[uni.Expr] = [];
    _kw_seen = False;
    for _q in (nd.params or []) {
        if isinstance(_q, uni.KWPair) {
            _kw_seen = True;
        } else {
            params_l.append(_q);
        }
    }
    if len(params_l) != 2 or _kw_seen {
        self.emit(E5092, node_override=nd, kind="swap() call", name="swap");
        return None;
    }
    _slots: list[ir.Value] = [];
    for _p in params_l {
        _place = _p.operand if isinstance(_p, uni.UnaryExpr) else _p;
        _slot = self._codegen_place_ptr(_place, allow_inline=True);
        if _slot is None {
            self.emit(
                E5092,
                node_override=_place,
                kind="swap() place",
                name=type(_place).__name__,
                help_text="swap() exchanges two locals or two attributes of archetype instances."
            );
            return None;
        }
        _slots.append(_slot);
    }
    if _slots[0].type != _slots[1].type {
        self.emit(
            E5092,
            node_override=nd,
            kind="swap() operands",
            name="swap",
            help_text="swap() needs two places of the same type."
        );
        return None;
    }
    _a = self.builder.load(_slots[0], name="swap.a");
    _b = self.builder.load(_slots[1], name="swap.b");
    self.builder.store(_b, _slots[0]);
    self.builder.store(_a, _slots[1]);
    return ir.Constant(ir.IntType(64), 0);
}

impl NaIRGenPass._codegen_callable_value(
    nd: uni.FuncCall, value: ir.Value, captures: list[tuple[str, ir.Value]]
) -> (ir.Value | None) {
    _opt_pl = self._opt_payload_of(value.type);
    if _opt_pl is not None and self._callable_signature_of(_opt_pl) is not None {
        _ct = nd.target.type if isinstance(nd.target, uni.Expr) else None;
        _members = _ct.types if isinstance(_ct, UnionType) else [_ct];
        if not any(
            isinstance(_m, SemanticFunctionType) and not _m.is_gradual_callable_form()
            for _m in _members
        ) {
            self.emit(
                E5092,
                node_override=nd,
                kind="call",
                name="Optional callable without a parameter list",
                help_text="Only a parameterized `Callable[[...], R] | None` is called natively; annotate the parameter types."
            );
            return None;
        }
        _owned = self._is_owned(value);
        _opt_closure = self._closure_struct_of(_opt_pl);
        if _opt_closure is not None {
            _none = self.builder.icmp_signed(
                "==",
                self.builder.extract_value(value, 0, name="call.opt.tag"),
                ir.Constant(ir.IntType(8), 0),
                name="call.opt.none"
            );
            _callee = self.builder.select(
                _none,
                ir.Constant(_opt_pl, None),
                self.builder.extract_value(value, 1, name="call.opt.val"),
                name="call.opt.callee"
            );
            if not _owned {
                self._emit_rc_retain(_callee, op="opt_callee", loc="");
            }
            self._mark_owned(_callee);
            return self._codegen_closure_call(nd, _callee, _opt_closure, _none);
        }
        _unwrapped = self._opt_unwrap_guarded(
            value, "call", "'NoneType' object is not callable"
        );
        if _unwrapped is None {
            return None;
        }
        value = _unwrapped;
        if _owned {
            self._mark_owned(value);
        }
    }
    closure_name = self._closure_struct_of(value.type);
    if closure_name is not None {
        return self._codegen_closure_call(nd, value, closure_name);
    }
    if not isinstance(value.type, ir.PointerType)
        or not isinstance(value.type.pointee, ir.FunctionType) {
        _boxed = self._codegen_boxed_call(nd, value);
        if _boxed is not None {
            return _boxed;
        }
        self.emit(
            E5092,
            node_override=nd,
            kind="call through a value",
            name=self._get_name(nd.target) or "callable",
            help_text="The callee's native type carries no call signature "
            "(an `any` or an unparameterized `Callable`). Annotate it as "
            "`Callable[[...], R]` so the native lane can call it, or make "
            "the call from a Python/@sv context."
        );
        return None;
    }
    signature = value.type.pointee;
    args = self._codegen_call_args(nd);
    coerced: list[ir.Value] = [];
    for (index, arg) in enumerate(args) {
        coerced.append(
            self._coerce_type(arg, signature.args[index])
                if index < len(signature.args)
                else arg
        );
    }
    for (name, slot) in captures {
        coerced.append(self.builder.load(slot, name=f"cap.{name}"));
    }
    result = self.builder.call(
        value, coerced, name="icall", cconv=self._field_call_convention(nd) or None
    );
    for arg in args {
        if isinstance(arg.type, ir.PointerType) and self._is_owned(arg) {
            self._emit_rc_release_simple(arg, op="icall_arg", loc="");
        }
    }
    return result;
}

impl NaIRGenPass._folded_ord(nd: uni.FuncCall) -> (ir.Constant | None) {
    params = list(nd.params or []);
    if len(params) != 1 or not isinstance(params[0], uni.Expr) {
        return None;
    }
    (ok, value) = fold_const(params[0]);
    if not ok or not isinstance(value, str) or len(value) != 1 {
        return None;
    }
    return ir.Constant(ir.IntType(64), ord(value));
}

impl NaIRGenPass._emit_intrinsic_c_thread_local(
    nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
) -> (ir.Value | None) {
    name = c_string_literal(args[0]);
    if not name {
        self._emit_intrinsic_misuse(
            nd, intr, "the C variable is named by a string literal"
        );
        return None;
    }

    defining = intr.name != "__c_thread_local";
    cell: ir.Type = ir.IntType(64) if defining else ir.IntType(8);
    if intr.name == "__thread_local_block" {
        (ok, size) = c_scalar_constant(args[1]);
        if not ok or not isinstance(size, int) or size <= 0 {
            self._emit_intrinsic_misuse(
                nd, intr, "the block size is a positive constant"
            );
            return None;
        }
        cell = ir.ArrayType(ir.IntType(64), (size + 7) // 8);
    }
    existing = self.llvm_module.globals.get(name);
    if existing is None {
        existing = ir.GlobalVariable(self.llvm_module, cell, name=name);
        existing.linkage = "weak" if defining else "external";
        if defining {
            existing.initializer = ir.Constant(cell, 0)
                if isinstance(cell, ir.IntType)
                else ir.Constant(cell, None);
        }
        existing.thread_local = True;
        existing.tls_model = "initialexec";
        if intr.name == "__thread_local" {
            self._record_export(name, name, "global", True);
        }
    } elif not isinstance(existing, ir.GlobalVariable) or not existing.thread_local {
        self._emit_intrinsic_misuse(
            nd, intr, f"'{name}' is already declared and is not thread-local"
        );
        return None;
    }
    return self.builder.ptrtoint(existing, ir.IntType(64), name="c.tls.addr");
}

impl NaIRGenPass._intrinsic_memory_order(
    nd: uni.FuncCall, intr: IntrinsicEntry, arg: uni.Expr, kind: str
) -> (str | None) {
    (ok, value) = c_scalar_constant(arg);
    names = ["monotonic", "acquire", "acquire", "release", "acq_rel", "seq_cst"];
    if not ok or not isinstance(value, int) or value < 0 or value >= len(names) {
        self._emit_intrinsic_misuse(
            nd, intr, "the memory order is a constant from 0 (relaxed) to 5 (seq_cst)"
        );
        return None;
    }
    order = names[value];
    if (kind == "load" and order in ("release", "acq_rel"))
        or (kind == "store" and order in ("acquire", "acq_rel")) {
        self._emit_intrinsic_misuse(
            nd, intr, f"a {kind} cannot use memory order {value}"
        );
        return None;
    }
    return order;
}

impl NaIRGenPass._emit_intrinsic_atomic(
    nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
) -> (ir.Value | None) {
    b = self.builder;
    if intr.dispatch == IntrinsicDispatch.ATOMIC_FENCE {
        order = self._intrinsic_memory_order(nd, intr, args[0], "fence");
        if order is None {
            return None;
        }
        if order != "monotonic" {
            b.fence(order);
        }
        return None;
    }
    width = int(intr.name.rsplit("_i", 1)[1]);
    value_type = ir.IntType(width);
    addr = self._intrinsic_operand(nd, intr, args[0], "i64");
    if addr is None {
        return None;
    }
    slot = b.inttoptr(addr, value_type.as_pointer(), name="atomic.p");
    align = width // 8;
    if intr.dispatch == IntrinsicDispatch.ATOMIC_LOAD {
        order = self._intrinsic_memory_order(nd, intr, args[1], "load");
        if order is None {
            return None;
        }
        return b.load_atomic(slot, order, align, name="atomic.ld");
    }
    if intr.dispatch == IntrinsicDispatch.ATOMIC_STORE {
        val = self._intrinsic_operand(nd, intr, args[1], intr.param_specs[1]);
        order = self._intrinsic_memory_order(nd, intr, args[2], "store");
        if val is None or order is None {
            return None;
        }
        b.store_atomic(val, slot, order, align);
        return None;
    }
    if intr.dispatch == IntrinsicDispatch.ATOMIC_CAS {
        expected = self._intrinsic_operand(nd, intr, args[1], intr.param_specs[1]);
        desired = self._intrinsic_operand(nd, intr, args[2], intr.param_specs[2]);
        order = self._intrinsic_memory_order(nd, intr, args[3], "rmw");
        if expected is None or desired is None or order is None {
            return None;
        }
        failure = "acquire"
            if order == "acq_rel"
            else ("monotonic" if order == "release" else order);
        pair = b.cmpxchg(slot, expected, desired, order, failure, name="atomic.cas");
        return b.extract_value(pair, 0, name="atomic.cas.old");
    }
    val = self._intrinsic_operand(nd, intr, args[1], intr.param_specs[1]);
    order = self._intrinsic_memory_order(nd, intr, args[2], "rmw");
    if val is None or order is None {
        return None;
    }
    op = intr.name[len("__atomic_"):].rsplit("_i", 1)[0];
    return b.atomic_rmw(
        "xchg" if op == "swap" else op, slot, val, ordering=order, name="atomic.rmw"
    );
}

impl NaIRGenPass._field_call_convention(nd: uni.FuncCall) -> str {
    target = nd.target;
    if not isinstance(target, uni.AtomTrailer) or not target.is_attr {
        return "";
    }
    arch = foreign_struct_of_type(target.target.type) if target.target else None;
    if arch is None {
        return "";
    }
    return self._calling_convention_of(arch.decorators);
}

impl NaIRGenPass._codegen_boxed_call(
    nd: uni.FuncCall, callee: ir.Value
) -> (ir.Value | None) {
    if self?.jacval_type is None or self._nogc_headerless() {
        return None;
    }
    is_jv = callee.type == self.jacval_type;
    if not is_jv and not isinstance(callee.type, ir.PointerType) {
        return None;
    }
    passed = list(nd.params or []);
    for p in passed {
        if isinstance(p, uni.KWPair)
            or (
                isinstance(p, uni.UnaryExpr)
                and p.op.name in (Tok.STAR_MUL, Tok.STAR_POW)
            ) {
            return None;
        }
    }
    i8 = ir.IntType(8);
    i8p = i8.as_pointer();
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    jv = self.jacval_type;
    held: list[str] = [];
    if not self._is_owned(callee)
        and self._elem_kind(callee.type) in ("rc_ptr", "str", "jacval") {
        self._emit_take_ref(callee, op="bcall_target");
        self._mark_owned(callee);
    }
    target_held = self._hold_owned_temp(callee, "bcall.target");
    if target_held is not None {
        held.append(target_held);
    }
    args: list[ir.Value] = [];
    unheld: list[ir.Value] = [];
    for p in passed {
        a = self._codegen_expr(p);
        if a is None {
            return None;
        }
        args.append(a);
        arg_held = self._hold_owned_temp(a, "bcall.arg");
        if arg_held is not None {
            held.append(arg_held);
        } else {
            unheld.append(a);
        }
    }
    b = self.builder;
    raw: ir.Value;
    kind: ir.Value;
    if is_jv {
        tag = b.extract_value(callee, 0, name="bcall.tag");
        self._emit_runtime_raise(
            b.icmp_unsigned("==", tag, ir.Constant(i8, 8), name="bcall.none"),
            "TypeError",
            "'NoneType' object is not callable",
            release_on_error=unheld
        );
        b = self.builder;
        is_str = b.icmp_unsigned("==", tag, ir.Constant(i8, 2), name="bcall.isstr");
        self._emit_runtime_raise(
            b.and_(
                b.not_(is_str),
                b.icmp_unsigned("!=", tag, ir.Constant(i8, 6), name="bcall.notobj"),
                name="bcall.bad"
            ),
            "TypeError",
            "object is not callable",
            release_on_error=unheld
        );
        b = self.builder;
        raw = b.inttoptr(
            b.extract_value(callee, 1, name="bcall.pay"), i8p, name="bcall.raw"
        );
        kind = b.select(
            is_str,
            ir.Constant(i64, BOXED_CALL_STR),
            ir.Constant(i64, BOXED_CALL_OBJ),
            name="bcall.kind"
        );
    } else {
        raw = b.bitcast(callee, i8p, name="bcall.raw");
        self._emit_runtime_raise(
            b.icmp_unsigned("==", raw, ir.Constant(i8p, None), name="bcall.null"),
            "TypeError",
            "'NoneType' object is not callable",
            release_on_error=unheld
        );
        b = self.builder;
        _callee_clos = self._closure_struct_of(callee.type);
        kind = ir.Constant(
            i64,
            BOXED_CALL_CLOSURE
                if _callee_clos is not None
                    and _callee_clos not in self._gradual_closure_sigs
                else BOXED_CALL_UNKNOWN
        );
    }
    arr = self._entry_alloca(ir.ArrayType(jv, max(len(args), 1)), "bcall.args");
    fresh: list[ir.Value] = [];
    for (i, a) in enumerate(args) {
        boxed = self._box_to_jacval(a);
        if boxed is not a and self._is_owned(boxed) and not self._is_owned(a) {
            fresh.append(boxed);
        }
        b.store(
            boxed,
            b.gep(arr, [ir.Constant(i32, 0), ir.Constant(i32, i)], name=f"bcall.a{i}")
        );
    }
    res: any = b.call(
        self._boxed_call_fn(),
        [
            raw,
            kind,
            b.gep(arr, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="bcall.argv"),
            ir.Constant(i64, len(args))
        ],
        name="bcall"
    );
    for h in held {
        self._drop_held_temp(h);
    }
    self._release_owned_args(unheld, op="bcall_arg");
    self._release_owned_args(fresh, op="bcall_box");
    if target_held is None and self._is_owned(callee) {
        self._release_owned_args([callee], op="bcall_target");
    }
    self._mark_owned(res);
    expected = self._lower_type(nd.type) if isinstance(nd, uni.Expr) else None;
    if expected is not None
        and expected != jv
        and not isinstance(expected, ir.VoidType)
        and self._jacval_crosses(expected) {
        out = self._coerce_type(res, expected);
        if isinstance(out.type, ir.PointerType) {
            self._mark_owned(out);
        }
        return out;
    }
    return res;
}

impl NaIRGenPass._boxed_call_fn -> ir.Function {
    found = self.llvm_module.globals.get("__jac_boxed_call");
    if isinstance(found, ir.Function) {
        return found;
    }
    i32 = ir.IntType(32);
    i64 = ir.IntType(64);
    i8p = ir.IntType(8).as_pointer();
    jv = self.jacval_type;
    entry_ty = ir.FunctionType(jv, [i8p, jv.as_pointer(), i64]);
    fn = self._define_function(
        "__jac_boxed_call", ir.FunctionType(jv, [i8p, i64, jv.as_pointer(), i64])
    );
    fn.linkage = "private";
    (raw, kind, argv, n) = fn.args;
    state = self._enter_function(fn);
    try {
        b = self.builder;
        cls_bb = b.append_basic_block("bcall.cls");
        rec_bb = b.append_basic_block("bcall.rec");
        notcls_bb = b.append_basic_block("bcall.notcls");
        clos_bb = b.append_basic_block("bcall.clos");
        b.cbranch(
            b.icmp_unsigned(
                "<", kind, ir.Constant(i64, BOXED_CALL_OBJ), name="bcall.maycls"
            ),
            cls_bb,
            clos_bb
        );
        b.position_at_end(cls_bb);
        rec = b.call(self._emit_class_record_lookup_fn(), [raw], name="bcall.record");
        b.cbranch(
            b.icmp_unsigned("!=", rec, ir.Constant(i8p, None), name="bcall.iscls"),
            rec_bb,
            notcls_bb
        );
        b.position_at_end(rec_bb);
        record = b.bitcast(
            rec, self._class_record_type().as_pointer(), name="bcall.recp"
        );
        bctor = b.load(
            b.gep(record, [ir.Constant(i32, 0), ir.Constant(i32, 9)]),
            name="bcall.bctor"
        );
        self._emit_runtime_raise(
            b.icmp_unsigned("==", bctor, ir.Constant(i8p, None), name="bcall.nobctor"),
            "TypeError",
            "this class cannot be constructed natively through an untyped reference"
        );
        b = self.builder;
        made = b.call(
            b.bitcast(
                bctor,
                ir.FunctionType(i8p, [i8p, jv.as_pointer(), i64]).as_pointer(),
                name="bcall.bctor.fn"
            ),
            [raw, argv, n],
            name="bcall.new"
        );
        boxed_obj = b.insert_value(
            ir.Constant(jv, [ir.Constant(ir.IntType(8), 6), ir.Constant(i64, 0)]),
            b.ptrtoint(made, i64, name="bcall.new.i"),
            1,
            name="bcall.new.jv"
        );
        b.ret(boxed_obj);
        b.position_at_end(notcls_bb);
        self._emit_runtime_raise(
            b.icmp_unsigned(
                "==", kind, ir.Constant(i64, BOXED_CALL_STR), name="bcall.str"
            ),
            "TypeError",
            "'str' object is not callable"
        );
        b = self.builder;
        b.branch(clos_bb);
        b.position_at_end(clos_bb);
        known = b.icmp_unsigned(
            "==", kind, ir.Constant(i64, BOXED_CALL_CLOSURE), name="bcall.known"
        );
        is_clos = self._emit_hdr_tag_is(b, raw, ["JacClosure"], untagged=True);
        b = self.builder;
        self._emit_runtime_raise(
            b.not_(b.or_(known, is_clos), name="bcall.notclos"),
            "TypeError",
            "object is not callable"
        );
        b = self.builder;
        clos = b.bitcast(
            raw, ir.LiteralStructType([i64, i8p, i64]).as_pointer(), name="bcall.c"
        );
        adapter = b.load(
            b.gep(clos, [ir.Constant(i32, 0), ir.Constant(i32, 2)]),
            name="bcall.adapter"
        );
        self._emit_runtime_raise(
            b.icmp_unsigned("==", adapter, ir.Constant(i64, 0), name="bcall.noadapter"),
            "TypeError",
            "object is not callable"
        );
        b = self.builder;
        b.ret(
            b.call(
                b.inttoptr(adapter, entry_ty.as_pointer(), name="bcall.fn"),
                [raw, argv, n],
                name="bcall.res"
            )
        );
    } finally {
        self._leave_function(state);
    }
    return fn;
}

impl NaIRGenPass._hold_owned_temp(value: ir.Value, prefix: str) -> (str | None) {
    _gen = self._gen_ctx;
    if not self._is_owned(value)
        or self._nogc_headerless()
        or (_gen is not None and self.builder.function is _gen.resume_fn)
        or self._elem_kind(value.type) not in ("rc_ptr", "str", "jacval") {
        return None;
    }
    name = f"{prefix}.{self._loop_coll_seq}";
    self._loop_coll_seq += 1;
    slot = self._entry_alloca(value.type, name);
    self.local_vars[name] = slot;
    self._release_owned_args(
        [self._mark_owned(self.builder.load(slot, name=f"{name}.old"))], op="held_old"
    );
    self.builder.store(value, slot);
    return name;
}

impl NaIRGenPass._drop_held_temp(name: str) -> None {
    slot = self.local_vars.get(name);
    if slot is None {
        return;
    }
    held = self._mark_owned(self.builder.load(slot, name=f"{name}.end"));
    self._release_owned_args([held], op="held_end");
    self.builder.store(ir.Constant(slot.pointee_type, None), slot);
}
