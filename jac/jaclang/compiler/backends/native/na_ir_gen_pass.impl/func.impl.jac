impl NaIRGenPass._forward_declare_functions(module: uni.Module) -> None {
    for stmt in ModuleFacts.iter_context_stmts(module, CodeContext.NATIVE) {
        self._maybe_declare_ability(stmt);
    }
}

impl NaIRGenPass._apply_ownership_param_attrs(
    func: ir.Function, params: list[uni.ParamVar], base: int
) -> None {
    for (i, p) in enumerate(params) {
        if p.type_tag is None {
            continue;
        }
        kind = p.type_tag.ownership;
        if kind == OwnershipKind.NONE {
            continue;
        }
        arg = func.args[i + base];
        if not isinstance(arg.type, ir.PointerType) {
            continue;
        }
        if kind
            in (OwnershipKind.OWN, OwnershipKind.MUT_BORROW, OwnershipKind.BORROW) {
            arg.add_attribute("noalias");
        }
        if kind in (OwnershipKind.BORROW, OwnershipKind.IMM) {
            self.borrow_param_args.setdefault(func.name, set()).add(i + base);
            if self._gc_mode() == "none" {
                arg.add_attribute("readonly");
            }
        }
    }
}

impl NaIRGenPass._nogc_owned_param(p: uni.ParamVar) -> bool {
    if not self._nogc_owned_world() or p.type_tag is None {
        return False;
    }
    return p.type_tag.ownership == OwnershipKind.OWN;
}

impl NaIRGenPass._maybe_declare_ability(
    nd: uni.ElementStmt, imp_layout: any = None, symbol: (str | None) = None
) -> None {
    if not isinstance(nd, uni.Ability) {
        return;
    }
    if nd.signature is None or not isinstance(nd.signature, uni.FuncSignature) {
        return;
    }
    if nd.is_comptime {
        return;
    }
    name = nd.name_ref.sym_name if nd.name_ref else "unnamed";
    if nd.type_params or self._ability_has_ct_params(nd) {
        self.generic_fns[name] = nd;
        self.has_native_code = True;
        return;
    }
    sig = nd.signature;

    _sig_mark = len(self.ctx.errors_had);
    _saved_sig_kind = self._sig_decl_kind;
    self._sig_decl_kind = "signature type";
    va_param = c_variadic_param(sig);
    c_params = [
        p
        for p in sig.get_parameters()
        if p is not va_param
    ];

    param_types: list[ir.Type] = [];
    for p in c_params {
        param_types.append(self._resolve_jac_type(p));
    }

    ret_type: ir.Type;
    if self._ability_is_generator(nd) {
        self._ensure_iter_types();
        self.generator_fns[name] = nd;
        iterator_type = self._jac_iter_type;
        assert iterator_type is not None;
        ret_type = iterator_type.as_pointer();
    } else {
        ret_type = self._resolve_return_type(sig.return_type);
        if symbol is None {
            ret_type = self._byvalue_ret_type(ret_type);
        }
    }
    self._sig_decl_kind = _saved_sig_kind;

    local_type = ir.FunctionType(ret_type, param_types, var_arg=va_param is not None);

    _layout: (NativeModuleLayout | None) = imp_layout
        if isinstance(imp_layout, NativeModuleLayout)
        else None;
    imported = _layout.functions.get(name) if _layout is not None else None;
    if imported is not None
        and _layout is not None
        and _layout.str_headerless != self._nogc_headerless() {
        kind = "jacstr2" if _layout.str_headerless else "jacstr3";
        carrier = self.llvm_module.context.get_identified_type(f"JacStr.{kind}");
        if carrier.is_opaque {
            carrier.set_body(
                *[
                    ir.IntType(64) if field == "len" else ir.IntType(8).as_pointer()
                    for field in JACSTR_DESC_FIELDS[kind]
                ]
            );
        }
        param_types = [
            carrier if encoded == kind else ty
            for (ty, encoded) in zip(param_types, imported.param_types)
        ];
        if imported.ret_type == kind {
            ret_type = carrier;
        }
    }
    fnty = ir.FunctionType(ret_type, param_types, var_arg=va_param is not None);

    _dec_names: list[str] = [];
    if nd.decorators
        and nd.method_owner is None
        and nd.enclosing_decl(uni.Ability) is None
        and name not in self.generator_fns {
        runtime_decorators = [
            dx
            for dx in nd.decorators
            if not (isinstance(dx, uni.Name) and dx.value in CALLING_CONVENTIONS)
        ];
        for _dx in runtime_decorators {
            if isinstance(_dx, uni.Name) {
                _dec_names.append(_dx.value);
            }
        }
        if len(_dec_names) != len(runtime_decorators) {
            _dec_names = [];
        }
    }

    _c_entry = False;
    _c_name = "";
    if _dec_names {
        func = ir.Function(self.llvm_module, fnty, name=f"__jac_dec_raw_{name}");
        func.linkage = "private";
        slot_gv = ir.GlobalVariable(
            self.llvm_module, fnty.as_pointer(), name=f"{name}.__decslot"
        );
        slot_gv.linkage = "private";
        slot_gv.initializer = ir.Constant(fnty.as_pointer(), None);
        self.decorated_fns[name] = (func, slot_gv, _dec_names, fnty);
    } else {
        _def_m = nd.find_parent_of_type(uni.Module);
        _is_pub = bool(nd.access and nd.access.tag.name == Tok.KW_PUB);
        _c_name = symbol
            if symbol is not None
            else self._symbol_for(name, _def_m, _is_pub);
        _c_entry = symbol is None
            and va_param is None
            and nd.method_owner is None
            and name not in self.generator_fns
            and self._exports_bare(_def_m, _is_pub)
            and self._carries_jac_str(fnty);
        func = ir.Function(
            self.llvm_module,
            fnty,
            name=native_body_symbol(_c_name) if _c_entry else _c_name
        );
        func.calling_convention = self._calling_convention_of(nd.decorators);
    }

    for (i, p) in enumerate(c_params) {
        func.args[i].name = p.name.value if p.name else f"arg{i}";
    }
    self._apply_ownership_param_attrs(func, c_params, 0);
    self._record_linked_decl(func, nd);
    if fnty != local_type {
        func = self._imported_string_adapter(func, local_type);
        self._record_linked_decl(func, nd);
    }
    self.scope.bind_function(name, func);
    _fdm = nd.find_parent_of_type(uni.Module);
    if _fdm is not None {
        self._module_functions[(real_path(_fdm.source.file_path), name)] = func;
        self._func_def_mod[name] = _fdm.name;
        if _fdm is not self.module {
            self.scope.bind_function(f"{_fdm.name}.{name}", func);
        }
    }
    if _fdm is None or _fdm is self.module {
        _export_symbol = func.name;
        if _c_entry {
            self._emit_c_string_entry(func, _c_name);
            _export_symbol = _c_name;
        }
        self._record_export(
            name,
            _export_symbol,
            "function",
            bool(nd.access and nd.access.tag.name == Tok.KW_PUB)
        );
    }

    self._func_loc[name] = nd.loc.first_line if nd.loc else 0;

    self._record_ret_facts(name, sig, imported);
    self.has_native_code = True;

    if len(self.ctx.errors_had) > _sig_mark {
        self.generator_fns.pop(name, None);
        self.decorated_fns.pop(name, None);

        _fd_imported = _fdm is not None and _fdm is not self.module;
        if self._demote_method_if_unlowerable(
            name, func, _sig_mark, stub_body=not _fd_imported
        )
            and not _fd_imported {
            self._rename_demoted_symbol(name, func);
        }
    }
}

impl NaIRGenPass._imported_string_adapter(
    func: ir.Function, local_type: ir.FunctionType
) -> ir.Function {
    wrapper = ir.Function(self.llvm_module, local_type, name=f"{func.name}.__str_abi");
    wrapper.linkage = "private";
    builder = ir.IRBuilder(wrapper.append_basic_block("entry"));
    def convert(value: ir.Value, target: ir.Type) -> ir.Value {
        if value.type == target {
            return value;
        }
        source_type = value.type;
        assert isinstance(source_type, ir.IdentifiedStructType);
        assert isinstance(target, ir.IdentifiedStructType);
        assert source_type.elements is not None;
        assert target.elements is not None;
        source_fields = JACSTR_DESC_FIELDS[
            "jacstr2" if len(source_type.elements) == 2 else "jacstr3"
        ];
        target_fields = JACSTR_DESC_FIELDS[
            "jacstr2" if len(target.elements) == 2 else "jacstr3"
        ];
        result: ir.Value = ir.Constant(target, None);
        for (index, field) in enumerate(target_fields) {
            if field in source_fields {
                result = builder.insert_value(
                    result,
                    builder.extract_value(value, source_fields.index(field)),
                    index
                );
            }
        }
        return result;
    }
    arguments = [
        convert(arg, target)
        for (arg, target) in zip(wrapper.args, func.function_type.args)
    ];
    result = builder.call(func, arguments);
    if isinstance(local_type.return_type, ir.VoidType) {
        builder.ret_void();
    } elif result.type != local_type.return_type {
        self._emit_str_len_helpers();
        result_type = result.type;
        assert isinstance(result_type, ir.IdentifiedStructType);
        assert result_type.elements is not None;
        fields = JACSTR_DESC_FIELDS[
            "jacstr2" if len(result_type.elements) == 2 else "jacstr3"
        ];
        data = builder.extract_value(result, fields.index("data"));
        size = builder.extract_value(result, fields.index("len"));
        owned = builder.call(self.str_new_fn, [data, size]);
        local: ir.Value = ir.Constant(local_type.return_type, None);
        for (index, field) in enumerate(JACSTR_DESC_FIELDS[self._str_desc_kind()]) {
            local = builder.insert_value(
                local, size if field == "len" else owned, index
            );
        }
        builder.ret(local);
    } else {
        builder.ret(result);
    }
    return wrapper;
}

impl NaIRGenPass._carries_jac_str(fnty: ir.FunctionType) -> bool {
    return any(
        isinstance(t, ir.IdentifiedStructType) and t.name.split(".")[0] == "JacStr"
        for t in [fnty.return_type, *fnty.args]
    );
}

impl NaIRGenPass._emit_c_string_entry(body: ir.Function, c_name: str) -> None {
    if c_name in self.llvm_module.globals {
        return;
    }
    if self.str_import_fn is None {
        self._emit_str_desc_helpers();
    }
    i8p = ir.IntType(8).as_pointer();
    desc = self._str_desc_type();
    ret_type = body.function_type.return_type;
    c_fn = ir.Function(
        self.llvm_module,
        ir.FunctionType(
            i8p if ret_type == desc else ret_type,
            [i8p if t == desc else t for t in body.function_type.args]
        ),
        name=c_name
    );
    state = self._enter_function(c_fn);
    try {
        b = self.builder;
        args: list[ir.Value] = [];
        copies: list[ir.Value] = [];
        for (arg, want) in zip(c_fn.args, body.function_type.args) {
            if want != desc {
                args.append(arg);
            } elif self._nogc_headerless() {
                args.append(b.call(self.str_wrap_raw_fn, [arg], name="c.str.view"));
            } else {
                copy = b.call(self.str_import_fn, [arg], name="c.str.copy");
                copies.append(copy);
                args.append(b.call(self.str_wrap_fn, [copy], name="c.str.desc"));
            }
        }
        result = b.call(body, args, name="c.call");
        for owned in copies {
            self._emit_rc_release_simple(owned, op="c_str_arg");
        }
        if isinstance(ret_type, ir.VoidType) {
            b.ret_void();
        } elif ret_type == desc {
            b.ret(self._str_materialize(self._mark_owned(result)));
        } else {
            b.ret(result);
        }
    } finally {
        self._leave_function(state);
    }
}

impl NaIRGenPass._normalize_type_key(key: str) -> str {
    if " | " in key or ("|" in key and "type[" in key) {
        sep = " | " if " | " in key else "|";
        for part in key.split(sep) {
            _p = part.strip();
            if _p.startswith("type[") and _p.endswith("]") {
                _p = _p[5:-1];
            }
            if _p not in ("None", "NoneType") {
                return _p;
            }
        }
    }
    if key.startswith("type[") and key.endswith("]") {
        key = key[5:-1];
    }
    return key;
}

impl NaIRGenPass._elem_keys_of_annotation(
    ann: (uni.UniNode | None)
) -> (list[str | None] | None) {
    if ann is None {
        return None;
    }

    if isinstance(ann, uni.AtomUnit) {
        return self._elem_keys_of_annotation(ann.value);
    }
    if (
        isinstance(ann, uni.BinaryExpr)
        and isinstance(ann.op, uni.Token)
        and ann.op.value == "|"
    ) {
        return (
            self._elem_keys_of_annotation(ann.left)
            or self._elem_keys_of_annotation(ann.right)
        );
    }
    elems: list[uni.UniNode] = [];
    if isinstance(ann, uni.TupleVal) {
        elems = list(ann.values or []);
    } elif isinstance(ann, uni.AtomTrailer) and isinstance(ann.right, uni.IndexSlice) {
        for s in ann.right.slices {
            inner = s.start if s.start is not None else s;
            if isinstance(inner, uni.TupleVal) {
                elems.extend(list(inner.values or []));
            } else {
                elems.append(inner);
            }
        }
    }
    if not elems {
        return None;
    }
    keys: list[str | None] = [];
    for e in elems {
        while (
            isinstance(e, uni.BinaryExpr)
            and isinstance(e.op, uni.Token)
            and e.op.value == "|"
        ) {
            e = e.left;
        }
        _ek: (str | None) = None;
        _etb = e?.type if isinstance(e, uni.Expr) else None;
        if _etb is not None {
            try {
                mangled = self._mangled_of(_etb);
                if mangled is not None {
                    _ek = self._normalize_type_key(mangled);
                }
            } except Exception {}
        }
        keys.append(_ek);
    }
    return keys;
}

impl NaIRGenPass._record_ret_facts(
    name: str, sig: uni.FuncSignature, imported: (NativeFuncLayout | None) = None
) -> None {
    _rt = sig.return_type;
    if _rt is None {
        return;
    }
    if isinstance(_rt, uni.BinaryExpr)
        and isinstance(_rt.op, uni.Token)
        and _rt.op.value == "|" {
        _rt = _rt.left;
    }
    _rtb = _rt?.type;
    if _rtb is not None {
        try {
            mangled = self._mangled_of(_rtb);
            if mangled is not None {
                self.func_ret_type_key[name] = self._normalize_type_key(mangled);
            }
        } except Exception {}
    }
    if imported is not None and imported.ret_enum_type {
        self.func_ret_type_key.setdefault(name, imported.ret_enum_type);
    }
    keys = imported.ret_elem_keys
        if imported is not None
        else self._elem_keys_of_annotation(_rt);
    if keys {
        self.func_ret_elem_keys[name] = keys;
    }
}

glob RETURNS_TWICE_EXTERNS: frozenset[str] = frozenset(
         {
             "setjmp",
             "_setjmp",
             "sigsetjmp",
             "__sigsetjmp",
             "savectx",
             "getcontext",
             "vfork"
         }
     );

def _mark_returns_twice(name: str, func: ir.Function);

impl NaIRGenPass._declare_clib_ability(nd: uni.Ability) -> None {
    if not isinstance(nd, uni.Ability) {
        return;
    }
    if nd.signature is None or not isinstance(nd.signature, uni.FuncSignature) {
        return;
    }
    name = nd.name_ref.sym_name if nd.name_ref else "unnamed";
    sig = nd.signature;

    _abi_triple = str(self.llvm_module.triple or "");
    _abi_supported = (
        "x86_64" in _abi_triple or "aarch64" in _abi_triple or "arm64" in _abi_triple
    );
    _decl_params = [
        p
        for p in sig.get_parameters()
        if not (p.is_vararg or p.is_kwargs)
    ];
    _c_args = [self._clib_param_info(p) for p in _decl_params];
    _c_ret_ptr = self._clib_ret_is_cptr(sig);

    is_variadic = sig.varargs is not None;
    plan: (dict[str, any] | None) = None;
    if _abi_supported {
        _fdecl = self._foreign_fns().get(name);
        if _fdecl is not None {
            plan = classify_foreign_fn(
                self._foreign_model(),
                _fdecl["params"],
                _fdecl["ret"],
                _abi_triple,
                force=_c_ret_ptr
                    or any(bool(_ci) for _ci in _c_args)
                    or name in self._clib_definitions
            );
        }
    }
    if plan is not None {
        sysv_param_types: list[ir.Type] = [];
        _sig_slots: list[tuple[str, str | int | ir.Type]] = plan["sig"];
        for slot in _sig_slots {
            _slot_kind = slot[0];
            _slot_val = slot[1];
            if _slot_kind == "structptr" or _slot_kind == "sretptr" {
                if isinstance(_slot_val, str) {
                    sysv_param_types.append(self._clib_c_type(_slot_val).as_pointer());
                }
            } elif _slot_kind == "coerce" {
                if isinstance(_slot_val, ir.Type) {
                    sysv_param_types.append(_slot_val);
                }
            } elif isinstance(_slot_val, int) {
                if _slot_val < len(_c_args) and _c_args[_slot_val] {
                    sysv_param_types.append(ir.IntType(8).as_pointer());
                } else {
                    _sp = _decl_params[_slot_val];
                    sysv_param_types.append(
                        self._resolve_clib_type(_sp.type_tag.tag)
                            if (_sp.type_tag and _sp.type_tag.tag)
                            else ir.IntType(64)
                    );
                }
            }
        }

        param_plan: list[dict[str, any]] = plan["params"];
        for _pi in range(len(param_plan)) {
            pp = param_plan[_pi];
            if pp["kind"] == "scalar" {
                _scalar_pos: int = pp["argpos"];
                pp["type"] = sysv_param_types[_scalar_pos];
                pp["is_str"] = pp.get("tname") == "str";
                pp["c_arg"] = _c_args[_pi] if _pi < len(_c_args) else {};
            }
        }
        sysv_sret: bool = plan["sret"];
        sysv_ret_plan: dict[str, any] = plan["ret"];
        _ret_kind: str = sysv_ret_plan["kind"];
        sysv_ret_type: ir.Type;
        if _ret_kind == "sret" {
            sysv_ret_type = ir.VoidType();
        } elif _ret_kind == "struct_reg" {
            _rco: list[ir.Type] = sysv_ret_plan["coerce"];
            if len(_rco) == 1 {
                sysv_ret_type = _rco[0];
            } else {
                sysv_ret_type = ir.LiteralStructType(_rco);
            }
        } elif _c_ret_ptr {
            sysv_ret_type = ir.IntType(8).as_pointer();
            sysv_ret_plan["type"] = sysv_ret_type;
            sysv_ret_plan["cptr"] = True;
        } else {
            sysv_ret_type = self._resolve_clib_type(sig.return_type);
            sysv_ret_plan["type"] = sysv_ret_type;
        }
        sysv_fnty = ir.FunctionType(
            sysv_ret_type, sysv_param_types, var_arg=is_variadic
        );
        bound_func = self.scope.function(name);
        if name in self.extern_funcs {
            sysv_func = self.extern_funcs[name];
        } elif bound_func is not None {
            sysv_func = bound_func;
        } else {
            sysv_func = ir.Function(self.llvm_module, sysv_fnty, name=name);
        }
        sysv_func.calling_convention = self._calling_convention_of(nd.decorators);
        if sysv_sret and len(sysv_func.args) > 0 {
            sysv_func.args[0].add_attribute("sret");
            _sal: int = sysv_ret_plan["align"];
            sysv_func.args[0].attributes.align = _sal if _sal > 8 else 8;
            sysv_func.args[0].name = "agg.result";
        }
        for pp in param_plan {
            _pos: int = pp["argpos"];
            _pname: str = pp["pname"];
            if pp["kind"] == "struct_mem" and _pos < len(sysv_func.args) {
                _ba = sysv_func.args[_pos];

                if pp["byval"] {
                    _ba.add_attribute("byval");
                    _bal: int = pp["align"];
                    _ba.attributes.align = _bal if _bal > 8 else 8;
                }
                _ba.name = _pname;
            } elif pp["kind"] == "scalar" and _pos < len(sysv_func.args) {
                sysv_func.args[_pos].name = _pname;
            } elif pp["kind"] == "struct_reg" {
                _co: list[ir.Type] = pp["coerce"];
                if len(_co) == 1 and _pos < len(sysv_func.args) {
                    sysv_func.args[_pos].name = _pname;
                } else {
                    for _j in range(len(_co)) {
                        if (_pos + _j) < len(sysv_func.args) {
                            sysv_func.args[_pos + _j].name = f"{_pname}.{_j}";
                        }
                    }
                }
            }
        }
        sysv_ret_plan["is_str"] = _fdecl["ret"] == "str";
        self.clib_fn_abi[name] = {
            "params": param_plan,
            "ret": sysv_ret_plan,
            "sret": sysv_sret
        };
        _mark_returns_twice(name, sysv_func);
        self.scope.bind_function(name, sysv_func);
        self.clib_extern_fns[name] = sysv_func;
        self.has_native_code = True;
        return;
    }

    fixed_params: list[uni.ParamVar] = [];
    for p in sig.get_parameters() {
        if p.is_vararg or p.is_kwargs {
            continue;
        }
        fixed_params.append(p);
    }
    param_types: list[ir.Type] = [self._clib_param_type(p) for p in fixed_params];

    ret_type = self._resolve_clib_type(sig.return_type);

    self.clib_declared_sigs[name] = (ret_type, list(param_types));
    func = self._get_or_declare_extern(
        name, ret_type, param_types, var_arg=is_variadic
    );

    for (i, p) in enumerate(fixed_params) {
        func.args[i].name = p.name.value if p.name else f"arg{i}";
    }
    func.calling_convention = self._calling_convention_of(nd.decorators);
    _mark_returns_twice(name, func);
    self.scope.bind_function(name, func);
    self.clib_extern_fns[name] = func;
    self.has_native_code = True;
}

impl NaIRGenPass._clib_param_type(p: uni.ParamVar) -> ir.Type {
    if p.type_tag and p.type_tag.tag {
        return self._resolve_clib_type(p.type_tag.tag);
    }
    return ir.IntType(64);
}

impl NaIRGenPass._codegen_ability(nd: uni.Ability) -> None {
    name = (nd).name_ref.sym_name if (nd).name_ref else "unnamed";
    if nd.is_comptime {
        return;
    }
    if (nd.type_params or self._ability_has_ct_params(nd))
        and self._mono_solution is None {
        return;
    }
    func = self.scope.function(name);
    if func is None {
        if self._static_refusals(nd) is not None {
            self._claimed_units.add(id(nd));
        }
        return;
    }

    if name in self.clib_extern_names {
        _cb = ModuleFacts.unwrap_body(nd);
        if _cb is None or len(_cb) == 0 {
            return;
        }
    }

    _pre_viols = self._static_refusals(nd);
    if _pre_viols is not None {
        self._claimed_units.add(id(nd));
        if self._stub_refused_unit(name, func, _pre_viols) {
            self._rename_demoted_symbol(name, func);
            return;
        }
    }

    if (name in self.generator_fns and self.generator_fns[name] is nd)
        or (
            nd.type_params
            and self._mono_solution is not None
            and self._ability_is_generator(nd)
        ) {
        _gen_mark = len(self.ctx.errors_had);
        _gen_raised = False;
        try {
            self._codegen_generator(nd, func);
        } except Exception as _gen_exc {
            _gen_raised = True;
            self._internal_error(nd, "function", name, _gen_exc, _gen_mark);
        }
        if _gen_raised and self._demote_method_if_unlowerable(name, func, _gen_mark) {
            self._rename_demoted_symbol(name, func);
        }
        return;
    }

    _local_mark = len(self.ctx.errors_had);
    self._fn_def_nodes[func.name] = nd;
    state = self._enter_function(func);
    try {
        self._attach_di_subprogram(
            func, name, self._func_loc.get(name, nd.loc.first_line if nd.loc else 0)
        );

        body = ModuleFacts.unwrap_body(nd);
        if body is not None {
            self._scan_closure_escapes(nd, body);
        }

        sig = nd.signature;
        assert isinstance(sig, uni.FuncSignature) , "a declared function has a function signature";
        va_param = c_variadic_param(sig);
        for (i, p) in enumerate(sig.get_parameters()) {
            param_name = p.name.value if p.name else f"arg{i}";
            if p is va_param {
                started = self._c_va_start(p);
                if started is not None {
                    self._bind_function_parameter(param_name, started);
                }
                continue;
            }
            arg_val = func.args[i];
            borrowed = not self._nogc_owned_param(p);
            self._bind_function_parameter(
                param_name,
                arg_val,
                borrowed=borrowed,
                rebound=bool(p.name?.sym?.param_rebound)
            );
            if param_name == "self" and not borrowed {
                self._self_owned = True;
            }
        }

        if body is not None {
            _scope_before_body = self.scope;
            self.scope = _scope_before_body.child();
            self._codegen_body(body);
            self.scope = _scope_before_body;
        }

        if not self.builder.block.is_terminated {
            _fc_loc = f"{self.module.loc.mod_path}:{nd.loc.last_line if nd.loc else 0}";

            self._emit_scope_cleanup(skip_var=None, loc=_fc_loc);
            ret_type = func.return_value.type;
            if isinstance(ret_type, ir.VoidType) {
                self.builder.ret_void();
            } else {
                self.builder.ret(self._zero_const(ret_type));
            }
        }

        self._finalize_di_locations(
            func, self._func_loc.get(name, nd.loc.first_line if nd.loc else 1)
        );
    } except Exception as _codegen_exc {
        self._internal_error(nd, "function", name, _codegen_exc, _local_mark);
    } finally {
        self._leave_function(state);
    }
    if self._demote_method_if_unlowerable(name, func, _local_mark) {
        self._rename_demoted_symbol(name, func);
        return;
    }

    _is_priv = nd.access and nd.access.tag.name == Tok.KW_PRIV;
    if _is_priv {
        func.linkage = "internal";
        self._unit_exports.pop(name, None);
    }

    _is_pub = nd.access and nd.access.tag.name == Tok.KW_PUB;
    if _is_pub and self.module?.gen and func.name.isidentifier() {
        if func.name not in self.module.gen._exported_symbols {
            self.module.gen._exported_symbols.append(func.name);
        }
    }
}

impl NaIRGenPass._codegen_test(nd: uni.Test) -> None {
    i8p = ir.IntType(8).as_pointer();
    i32 = ir.IntType(32);
    if self._exc_raise_fn is None {
        self._declare_exception_runtime();
    }
    test_name = nd.name.sym_name;
    line = nd.loc.first_line if nd.loc else 0;
    symbol = native_test_symbol(test_name, line, self._own_prefix());
    fnty = ir.FunctionType(i8p, []);
    func = ir.Function(self.llvm_module, fnty, name=symbol);
    self._record_export(native_test_symbol(test_name, line), symbol, "test");

    func.attributes.add("optnone");
    func.attributes.add("noinline");
    _local_mark = len(self.ctx.errors_had);
    state = self._enter_function(func);
    try {
        body_bb = func.append_basic_block(name="test.body");
        success_bb = func.append_basic_block(name="test.success");
        fail_bb = func.append_basic_block(name="test.fail");
        if nd.body {
            self._scan_closure_escapes(nd, nd.body);
        }
        self._attach_di_subprogram(func, symbol, line);

        exc_state_type = self._exc_state_type;
        assert exc_state_type is not None;
        exc_state = self.builder.alloca(exc_state_type, name="exc.state");
        self._emit_exc_push(self.builder, exc_state);
        env_ptr = self.builder.gep(
            exc_state, [ir.Constant(i32, 0), ir.Constant(i32, 0)], name="env.ptr"
        );
        env_i8p = self.builder.bitcast(env_ptr, i8p, name="env.i8p");
        setjmp_result = self._emit_exc_arm(self.builder, env_i8p, "setjmp.result");
        is_exception = self.builder.icmp_signed(
            "!=", setjmp_result, ir.Constant(i32, 0), name="is.exception"
        );
        self.builder.cbranch(is_exception, fail_bb, body_bb);

        self.builder.position_at_end(body_bb);
        self._codegen_body(nd.body);
        if not self.builder.block.is_terminated {
            self.builder.branch(success_bb);
        }

        self.builder.position_at_end(success_bb);
        self._emit_exc_pop(self.builder);
        _tc_loc = f"{self.module.loc.mod_path}:{nd.loc.last_line if nd.loc else 0}";
        self._emit_scope_cleanup(skip_var=None, loc=_tc_loc);
        self.builder.ret(ir.Constant(i8p, None));

        self.builder.position_at_end(fail_bb);
        self._emit_exc_pop(self.builder);
        exc_obj_ptr = self.builder.gep(
            exc_state, [ir.Constant(i32, 0), ir.Constant(i32, 1)], name="exc.obj.ptr"
        );
        exc_msg = self.builder.load(exc_obj_ptr, name="exc.msg");
        self.builder.ret(exc_msg);
        self._finalize_di_locations(func, line);
    } except Exception as _codegen_exc {
        self._internal_error(nd, "test", test_name, _codegen_exc, _local_mark);
    } finally {
        self._leave_function(state);
    }
    desc = str(nd.description.lit_value) if nd.description else "";
    self.native_tests.append((test_name, symbol, desc, line));
    self._native_test_nodes[symbol] = nd;
    self.has_native_code = True;

    nd.code_context = CodeContext.NATIVE;
    if len(self.ctx.errors_had) > _local_mark {
        self._demote_native_test(nd, func, _local_mark);
    }
}

impl NaIRGenPass._demote_native_test(
    nd: uni.Test, func: ir.Function, local_mark: int
) -> None {
    line = nd.loc.first_line if nd.loc else 0;
    key = native_test_symbol(nd.name.sym_name, line);
    if not self._demote_method_if_unlowerable(key, func, local_mark, keep_func=True) {
        return;
    }
    self.native_tests = [
        t
        for t in self.native_tests
        if t[1] != func.name
    ];
    self._native_test_nodes.pop(func.name, None);
    nd.code_context = CodeContext.SERVER;
}

impl NaIRGenPass._codegen_nested_ability(nd: uni.Ability) -> None {
    name = nd.name_ref.sym_name if nd.name_ref else "unnamed";
    sig = nd.signature;
    if sig is not None and not isinstance(sig, uni.FuncSignature) {
        self.emit(
            E5092,
            node_override=nd,
            kind="function",
            name=name,
            help_text="An event ability (`can ... with entry/exit`) cannot lower as a nested native function; it belongs on an archetype in a server context."
        );
        return;
    }

    param_types: list[ir.Type] = [];
    param_names: list[str] = [];
    sig_params = sig.get_parameters() if isinstance(sig, uni.FuncSignature) else [];
    for (i, p) in enumerate(sig_params) {
        p_name = p.name.value if p?.name and p.name else f"arg{i}";

        p_type = self._resolve_jac_type(p);
        param_types.append(p_type);
        param_names.append(p_name);
    }
    ret_type: ir.Type = ir.IntType(64);
    if isinstance(sig, uni.FuncSignature) {
        ret_type = self._byvalue_ret_type(self._resolve_return_type(sig.return_type));
    }
    body = ModuleFacts.unwrap_body(nd);

    _pre = self._nested_predecl.get(nd);
    if _pre is None {
        self._predeclare_nested_siblings(nd);
        _pre = self._nested_predecl.get(nd);
    }
    captures: list[tuple[str, str, ir.Type]] = [];
    if _pre is not None {
        (fn, captures, param_names, ret_type) = _pre;
    } else {
        free_vars = [
            s.sym_name
            for s in nd.get_enclosing_captures()
            if s.sym_name in self.local_vars
        ];
        rebound: set = set();
        for _scope in ([nd] + nd.element_sub_nodes(uni.UniScopeNode)) {
            for _rn in _scope.implicit_rebinds {
                rebound.add(_rn);
            }
        }
        cap_order: list[str] = [];
        cap_modes: dict[str, str] = {};
        for fv_name in free_vars {
            cap_order.append(fv_name);
            cap_modes[fv_name] = "ptr" if fv_name in rebound else "val";
        }
        for _nm in nd.get_all_sub_nodes(typ=uni.Name) {
            _sib_entry = self.scope.closure(_nm.value);
            if _sib_entry is None {
                continue;
            }
            for (_tcn, _tcm) in _sib_entry[1] {
                if _tcn not in self.local_vars {
                    continue;
                }
                _cur_mode = cap_modes.get(_tcn);
                if _cur_mode is None {
                    cap_order.append(_tcn);
                    cap_modes[_tcn] = _tcm;
                } elif _tcm == "ptr" {
                    cap_modes[_tcn] = "ptr";
                }
            }
        }
        for fv_name in cap_order {
            cap_alloca = self.local_vars[fv_name];
            cap_mode = cap_modes[fv_name];
            cap_type = (
                cap_alloca.type if cap_mode == "ptr" else cap_alloca.pointee_type
            );
            captures.append((fv_name, cap_mode, cap_type));
            param_types.append(cap_type);
        }
        self._str_count += 1;
        mangled = f"__jac_nested_{name}_{self._str_count}";
        fn_type = ir.FunctionType(ret_type, param_types);
        fn = ir.Function(self.llvm_module, fn_type, name=mangled);
        fn.linkage = "private";
        self._fresh_fn_values.add(mangled);
        if not captures {
            self._nested_fn_frames[mangled] = self.builder.function;
        }
        for (i, arg) in enumerate(fn.args) {
            if i < len(param_names) {
                arg.name = param_names[i];
            } else {
                arg.name = f"cap.{captures[i - len(param_names)][0]}";
            }
        }
        self.scope.bind_function(name, fn);
        if captures {
            self.scope.bind_closure(
                name, (fn, [(cname, cmode) for (cname, cmode, _ct) in captures])
            );
        }
        self._register_pass_links(nd, fn);
    }

    state = self._enter_function(fn);
    try {
        if body is not None {
            self._scan_closure_escapes(nd, body);
        }
        for (i, arg) in enumerate(fn.args) {
            if i < len(param_names) {
                self._bind_function_parameter(
                    param_names[i],
                    arg,
                    rebound=i < len(sig_params)
                        and bool(sig_params[i].name?.sym?.param_rebound)
                );
                continue;
            }
            (cap_name, cap_mode, _cap_type) = captures[i - len(param_names)];
            if cap_mode == "ptr" {
                self.local_vars[cap_name] = arg;
            } else {
                alloca = self._entry_alloca(arg.type, cap_name);
                self.builder.store(arg, alloca);
                self.local_vars[cap_name] = alloca;
            }
            self.param_vars.add(cap_name);
        }
        if body is not None {
            self._codegen_body(body);
        }

        for bb in fn.basic_blocks {
            if not bb.is_terminated {
                tb = ir.IRBuilder(bb);
                if isinstance(ret_type, ir.VoidType) {
                    tb.ret_void();
                } else {
                    tb.ret(self._zero_const(ret_type));
                }
            }
        }
    } finally {
        self._leave_function(state);
    }

    _id_slot = self._fn_identity_slot(fn);
    if _id_slot is not None and not self.builder.block.is_terminated {
        self._release_loop_coll_slot(_id_slot, op="fn_identity");
    }
}

impl NaIRGenPass._predeclare_nested_siblings(nd: uni.Ability) -> None {
    _frame = nd.enclosing_frame;
    if not isinstance(_frame, uni.Ability) {
        return;
    }
    _fbody = ModuleFacts.unwrap_body(_frame);
    if not _fbody {
        return;
    }
    sibs: list[uni.Ability] = [];
    sib_names: dict[uni.Ability, str] = {};
    for _st in _fbody {
        if (
            isinstance(_st, uni.Ability)
            and _st.name_ref is not None
            and (_st.signature is None or isinstance(_st.signature, uni.FuncSignature))
            and not self._ability_is_generator(_st)
            and not _st?.type_params
            and _st not in self._nested_predecl
        ) {
            sibs.append(_st);
            sib_names[_st] = _st.name_ref.sym_name;
        }
    }
    _found_self = False;
    for _s in sibs {
        if _s is nd {
            _found_self = True;
            break;
        }
    }
    if not _found_self {
        return;
    }
    _sib_by_name: dict[str, uni.Ability] = {
        name: sib for (sib, name) in sib_names.items()
    };
    _cap_order: dict[uni.Ability, list[str]] = {};
    _cap_modes: dict[uni.Ability, dict[str, str]] = {};
    _sib_refs: dict[uni.Ability, set[str]] = {};
    _cap_syms: dict[str, uni.Symbol] = {};
    for s in sibs {
        _reb: set = set();
        for _scope in ([s] + s.element_sub_nodes(uni.UniScopeNode)) {
            for _rn in _scope.implicit_rebinds {
                _reb.add(_rn);
            }
        }
        _ord: list[str] = [];
        _md: dict[str, str] = {};
        for _sym in s.get_enclosing_captures() {
            if _sym.sym_name in _md or _sym.sym_name in _sib_by_name {
                continue;
            }
            if _sym.sym_type in (SymbolType.ABILITY, SymbolType.TEST) {
                continue;
            }
            if _sym.sym_name in self.local_vars or _sym.parent_tab is _frame {
                _ord.append(_sym.sym_name);
                _md[_sym.sym_name] = "ptr" if _sym.sym_name in _reb else "val";
                if _sym.sym_name not in _cap_syms {
                    _cap_syms[_sym.sym_name] = _sym;
                }
            }
        }
        _cap_order[s] = _ord;
        _cap_modes[s] = _md;
        _rf: set = set();
        for _nm in s.get_all_sub_nodes(typ=uni.Name) {
            if _nm.value in _sib_by_name and _sib_by_name[_nm.value] is not s {
                _rf.add(_nm.value);
            }
        }
        _sib_refs[s] = _rf;
    }

    _changed = True;
    while _changed {
        _changed = False;
        for s in sibs {
            for _tn in _sib_refs[s] {
                _t = _sib_by_name[_tn];
                for _cn in _cap_order[_t] {
                    _cm = _cap_modes[_t][_cn];
                    if _cn not in _cap_modes[s] {
                        _cap_order[s].append(_cn);
                        _cap_modes[s][_cn] = _cm;
                        _changed = True;
                    } elif _cm == "ptr" and _cap_modes[s][_cn] != "ptr" {
                        _cap_modes[s][_cn] = "ptr";
                        _changed = True;
                    }
                }
            }
        }
    }
    for s in sibs {
        _sname = sib_names[s];
        _ssig = s.signature if isinstance(s.signature, uni.FuncSignature) else None;

        _defer = False;
        _cap_types: dict[str, ir.Type] = {};
        for _cn in _cap_order[s] {
            _slot = self.local_vars.get(_cn);
            if _slot is not None {
                _cap_types[_cn] = (
                    _slot.type if _cap_modes[s][_cn] == "ptr" else _slot.pointee_type
                );
                continue;
            }
            if _cn in self.closure_cell_vars {
                _defer = True;
                break;
            }
            _csym = _cap_syms.get(_cn);
            _cvt = (
                self._lower_type(_csym.decl.type)
                    if _csym is not None and _csym.decl?.type is not None
                    else None
            );
            if _cvt is None {
                _defer = True;
                break;
            }
            _cap_types[_cn] = (
                _cvt.as_pointer() if _cap_modes[s][_cn] == "ptr" else _cvt
            );
        }
        if _defer {
            continue;
        }
        _ptypes: list[ir.Type] = [];
        _pnames: list[str] = [];
        _sparams = _ssig.get_parameters() if _ssig is not None else [];
        for (i, p) in enumerate(_sparams) {
            _pn = p.name.value if p?.name and p.name else f"arg{i}";
            _pt = self._resolve_jac_type(p);
            _ptypes.append(_pt);
            _pnames.append(_pn);
        }
        _rt: ir.Type = ir.IntType(64);
        if _ssig is not None {
            _rt = self._byvalue_ret_type(self._resolve_return_type(_ssig.return_type));
        }
        _caps: list[tuple[str, str, ir.Type]] = [];
        for _cn in _cap_order[s] {
            _ct0 = _cap_types.get(_cn);
            if _ct0 is None {
                continue;
            }
            _cm = _cap_modes[s][_cn];
            _caps.append((_cn, _cm, _ct0));
            _ptypes.append(_ct0);
        }
        self._str_count += 1;
        _mangled = f"__jac_nested_{_sname}_{self._str_count}";
        _fn = ir.Function(
            self.llvm_module, ir.FunctionType(_rt, _ptypes), name=_mangled
        );
        _fn.linkage = "private";
        self._fresh_fn_values.add(_mangled);
        if not _caps {
            self._nested_fn_frames[_mangled] = self.builder.function;
        }
        for (i, _arg) in enumerate(_fn.args) {
            if i < len(_pnames) {
                _arg.name = _pnames[i];
            } else {
                _arg.name = f"cap.{_caps[i - len(_pnames)][0]}";
            }
        }
        self.scope.bind_function(_sname, _fn);
        if _caps {
            self.scope.bind_closure(
                _sname, (_fn, [(_c0, _c1) for (_c0, _c1, _c2) in _caps])
            );
        }
        self._register_pass_links(s, _fn);
        self._nested_predecl[s] = (_fn, _caps, _pnames, _rt);
    }
}

impl NaIRGenPass._ability_is_generator(nd: uni.Ability) -> bool {
    for y in nd.element_sub_nodes(uni.YieldExpr) {
        if y.enclosing_frame is nd {
            return True;
        }
    }
    return False;
}

impl NaIRGenPass._generator_elem_type(nd: uni.Ability) -> (ir.Type | None) {
    sig = nd.signature;
    if not isinstance(sig, uni.FuncSignature) or sig.return_type is None {
        return None;
    }
    rt = sig.return_type;
    if not isinstance(rt, uni.Expr) {
        return None;
    }
    return_type = rt.type;
    if not isinstance(return_type, ClassType) {
        return None;
    }
    mangled = self._mangled_of(return_type);
    if mangled is None {
        return None;
    }
    if mangled.startswith("type[") {
        mangled = mangled[5:];
    }
    for prefix in ("Iterator[", "Generator[", "Iterable[") {
        if mangled.startswith(prefix) {
            targs = return_type.private.type_args;
            if targs {
                _low = self._lower_type(targs[0]);
                if _low is not None and isinstance(_low, ir.VoidType) {
                    return ir.IntType(64);
                }
                return _low;
            }
        }
    }
    return None;
}

impl NaIRGenPass._codegen_generator(
    nd: uni.Ability, func: ir.Function, self_arch: (str | None) = None
) -> None {
    name = nd.name_ref.sym_name if nd.name_ref else "unnamed";
    i1 = ir.IntType(1);
    i8 = ir.IntType(8);
    i8p = i8.as_pointer();
    i64 = ir.IntType(64);
    i64p = i64.as_pointer();
    self._ensure_iter_types();

    elem_type = self._generator_elem_type(nd);
    if elem_type is None {
        self.emit(
            E5092,
            node_override=nd,
            kind="function",
            name=name,
            help_text="A native generator must declare a generator-family return type with a lowerable element, e.g. `-> Iterator[int]`."
        );
        return;
    }

    _sym_base = func.name;
    resume_fnty = ir.FunctionType(i1, [i8p, i8p]);
    resume_fn = ir.Function(
        self.llvm_module, resume_fnty, name=f"__jac_gen_{_sym_base}_next"
    );
    resume_fn.linkage = "private";
    resume_fn.args[0].name = "frame";
    resume_fn.args[1].name = "out";

    state = self._enter_function(resume_fn);
    entry_bb = self.builder.block;
    try {
        gc = NativeGeneratorState(
            resume_fn=resume_fn,
            frame_i8=resume_fn.args[0],
            out_i8=resume_fn.args[1],
            elem_type=elem_type,
            func_name=name
        );
        self._gen_ctx = gc;
        if self_arch is not None {
            self._self_arch = self_arch;
        }

        _gen_scan_body = ModuleFacts.unwrap_body(nd);
        if _gen_scan_body is not None {
            self._scan_closure_escapes(nd, _gen_scan_body);
        }

        param_slots: list[tuple[str, int, ir.Type, int]] = [];
        sig = nd.signature;
        sig_params = sig.get_parameters() if isinstance(sig, uni.FuncSignature) else [];
        _names: list[str] = [];
        if self_arch is not None and not (nd.is_static or nd.is_classmethod) {
            if sig_params
                and sig_params[0].name
                and sig_params[0].name.value == "self" {
                sig_params = sig_params[1:];
            }
            _names.append("self");
        }
        for (i, p) in enumerate(sig_params) {
            _names.append(p.name.value if p.name else f"arg{i}");
        }
        for (i, pname) in enumerate(_names) {
            ptype = func.args[i].type;
            if pname in self.closure_cell_vars {
                slot = self._emit_closure_cell(pname, ptype);
                gc.cell_inits[-1].param_index = i;
            } else {
                slot = self._entry_alloca(ptype, pname);
                (_sn, _soff, _st) = gc.slots[-1];
                param_slots.append((pname, _soff, ptype, i));
            }
            self.local_vars[pname] = slot;
            self.param_vars.add(pname);
        }

        dispatch_bb = resume_fn.append_basic_block("dispatch");
        body_bb = resume_fn.append_basic_block("body");
        self.builder.position_at_end(body_bb);
        self._emit_gen_pending_raise();

        body = ModuleFacts.unwrap_body(nd);
        if body is not None {
            _scope_before = self.scope;
            self.scope = _scope_before.child();
            self._codegen_body(body);
            self.scope = _scope_before;
        }

        if not self.builder.block.is_terminated {
            _gd_loc = f"{self.module.loc.mod_path}:{nd.loc.last_line if nd.loc else 0}";
            self._emit_scope_cleanup(skip_var=None, loc=_gd_loc);
            _ip_done = self.builder.bitcast(gc.frame_i8, i64p, name="gen.ip.done");
            self.builder.store(ir.Constant(i64, -1), _ip_done);
            self.builder.ret(ir.Constant(i1, 0));
        }
        self.builder.position_at_end(entry_bb);
        self.builder.branch(dispatch_bb);

        self.builder.position_at_end(dispatch_bb);
        ip_slot = self.builder.bitcast(gc.frame_i8, i64p, name="gen.ip.slot");
        ip = self.builder.load(ip_slot, name="gen.ip");
        default_bb = resume_fn.append_basic_block("gen.exhausted");
        sw = self.builder.`switch(ip, default_bb);
        sw.add_case(ir.Constant(i64, 0), body_bb);
        for (k, rbb) in enumerate(gc.resume_blocks) {
            sw.add_case(ir.Constant(i64, k + 1), rbb);
        }
        self.builder.position_at_end(default_bb);
        self.builder.ret(ir.Constant(i1, 0));

        for bb in resume_fn.basic_blocks {
            if not bb.is_terminated {
                tb = ir.IRBuilder(bb);
                tb.ret(ir.Constant(i1, 0));
            }
        }

        frame_size = (gc.cursor + 7) // 8 * 8;
        frame_slots = list(gc.slots);
        frame_bindings = {
            binding
            for binding in self.local_vars
            if binding not in self.borrowed_vars
                and binding not in self.closure_cell_handles
        };
        cell_inits = list(gc.cell_inits);
    } finally {
        self._leave_function(state);
    }

    drop_fn = self._emit_generator_drop_fn(_sym_base, frame_slots, frame_bindings);

    state = self._enter_function(func);
    try {
        if self.rc_alloc_fn is None {
            self._emit_rc_helpers();
        }
        raw = self.builder.call(
            self.rc_alloc_fn, [ir.Constant(i64, frame_size)], name="gen.frame"
        );
        memset_fn = self._get_or_declare_extern(
            "memset", i8p, [i8p, ir.IntType(32), i64]
        );
        self.builder.call(
            memset_fn,
            [raw, ir.Constant(ir.IntType(32), 0), ir.Constant(i64, frame_size)]
        );
        dtor_slot = self.builder.gep(
            raw, [ir.Constant(i64, HDR_DTOR_OFF)], name="gen.dtor.slot"
        );
        dtor_slot_p = self.builder.bitcast(dtor_slot, i64p, name="gen.dtor.p");
        self.builder.store(
            self.builder.ptrtoint(drop_fn, i64, name="gen.dtor.i64"), dtor_slot_p
        );

        for (pname, poff, ptype, pidx) in param_slots {
            arg = func.args[pidx];
            p_raw = self.builder.gep(
                raw, [ir.Constant(i64, poff)], name=f"gen.p.{pname}"
            );
            p_slot = self.builder.bitcast(
                p_raw, ptype.as_pointer(), name=f"gen.ps.{pname}"
            );
            self.builder.store(arg, p_slot);
            self._emit_take_ref(arg, op="gen_param", loc=name);
        }

        _ci32 = ir.IntType(32);
        for ci in cell_inits {
            cellp = self._alloc_iter_struct(ci.cell_name);
            _cvalp = self.builder.gep(
                cellp,
                [ir.Constant(_ci32, 0), ir.Constant(_ci32, 0)],
                name=f"gen.cell.{ci.name}.val"
            );
            _vt = ci.val_type;
            if isinstance(_vt, ir.IntType) {
                self.builder.store(ir.Constant(_vt, 0), _cvalp);
            } elif isinstance(_vt, (ir.DoubleType, ir.FloatType)) {
                self.builder.store(ir.Constant(_vt, 0.0), _cvalp);
            } else {
                self.builder.store(ir.Constant(_vt, None), _cvalp);
            }
            param_index = ci.param_index;
            if param_index is not None {
                _parg = func.args[param_index];
                self.builder.store(_parg, _cvalp);
                self._emit_take_ref(_parg, op="gen_param", loc=name);
            }
            _ch_raw = self.builder.gep(
                raw, [ir.Constant(i64, ci.slot_off)], name=f"gen.cellh.{ci.name}"
            );
            _ch_slot = self.builder.bitcast(
                _ch_raw,
                self.struct_types[ci.cell_name].as_pointer().as_pointer(),
                name=f"gen.cellhs.{ci.name}"
            );
            self.builder.store(cellp, _ch_slot);
        }

        ji = self._make_jac_iter(resume_fn, raw);
        self.builder.ret(ji);
    } finally {
        self._leave_function(state);
    }
    nd.code_context = CodeContext.NATIVE;
    self.has_native_code = True;
}

impl NaIRGenPass._emit_generator_drop_fn(
    name: str, slots: list[tuple[str, int, ir.Type]], bindings: set[str]
) -> ir.Function {
    i8 = ir.IntType(8);
    i8p = i8.as_pointer();
    i64 = ir.IntType(64);
    fnty = ir.FunctionType(ir.VoidType(), [i8p]);
    fn = ir.Function(self.llvm_module, fnty, name=f"__jac_gen_{name}_drop");
    fn.linkage = "private";
    fn.args[0].name = "frame";

    state = self._enter_function(fn);
    try {
        for (sname, soff, stype) in slots {
            if not self._is_reference_type(stype)
                or (not isinstance(stype, ir.PointerType) and sname not in bindings) {
                continue;
            }
            s_raw = self.builder.gep(
                fn.args[0], [ir.Constant(i64, soff)], name=f"drop.{sname}"
            );
            s_slot = self.builder.bitcast(
                s_raw, stype.as_pointer(), name=f"drop.s.{sname}"
            );
            if isinstance(stype, ir.PointerType) {
                val = self.builder.load(s_slot, name=f"drop.v.{sname}");
                self._emit_rc_release_typed(val, op="gen_drop", loc=name);
                self.builder.store(ir.Constant(stype, None), s_slot);
            } else {
                self._emit_slot_clear(s_slot, op="gen_drop", loc=name);
            }
        }
        self.builder.ret_void();
    } finally {
        self._leave_function(state);
    }
    return fn;
}

impl NaIRGenPass._define_function(name: str, fnty: ir.FunctionType) -> ir.Function {
    try {
        self.llvm_module.get_global(name);
    } except KeyError {
        return ir.Function(self.llvm_module, fnty, name=name);
    }
    raise RuntimeError(
        f"native codegen internal error: duplicate definition of '{name}'. "
        f"This fixed-name runtime symbol must be emitted exactly once per module, "
        f"but its emitter was reached a second time. Collect the source nodes and "
        f"emit once, or add a memoized get-or-emit guard (see issue #6660)."
    );
}

impl NaIRGenPass._emit_glob_init_func -> None {
    fnty = ir.FunctionType(ir.VoidType(), []);
    func = self._define_function(
        native_glob_init_name(self.module.loc.mod_path)
            if self.module?.loc
            else "__jac_glob_init",
        fnty
    );
    self.scope.bind_function("__jac_glob_init", func);
    for attr in ("cold", "minsize", "optsize", "noinline") {
        func.attributes.add(attr);
    }
    state = self._enter_function(func);
    try {
        if self._global_init_nodes {
            self._scan_closure_escapes(
                self.module, [t[1] for t in self._global_init_nodes]
            );
        }

        self._attach_di_subprogram(func, "__jac_glob_init", 0);
        _i8 = ir.IntType(8);
        _gi_done_gv = ir.GlobalVariable(self.llvm_module, _i8, name="__jac_gi_done");
        _gi_done_gv.linkage = "internal";
        _gi_done_gv.initializer = ir.Constant(_i8, 0);
        _gi_run = func.append_basic_block(name="gi.run");
        _gi_done = func.append_basic_block(name="gi.done");
        self.builder.cbranch(
            self.builder.icmp_unsigned(
                "!=",
                self.builder.load(_gi_done_gv, name="gi.flag"),
                ir.Constant(_i8, 0)
            ),
            _gi_done,
            _gi_run
        );
        self.builder.position_at_end(_gi_done);
        self.builder.ret_void();
        self.builder.position_at_end(_gi_run);
        self.builder.store(ir.Constant(_i8, 1), _gi_done_gv);
        if self._gc_mode() == "cycles" and not self._nogc_headerless() {
            self.builder.call(self._rc_treg_register(), []);
        }
        self._emit_class_ctor_registrations();
        if self._global_init_nodes {
            for init_tuple in self._global_init_nodes {
                var_name = init_tuple[0];
                init_node = init_tuple[1];
                var_type = init_tuple[2];
                init_val = self._codegen_expr(init_node);

                if init_val is None and isinstance(var_type, ir.PointerType) {
                    for (dict_key, dtype) in self.dict_types.items() {
                        if var_type == dtype.as_pointer() {
                            helpers = self.dict_helpers.get(dict_key);
                            if helpers is not None {
                                init_val = self.builder.call(
                                    helpers["new"], [], name=f"dict.init.{var_name}"
                                );
                                break;
                            }
                        }
                    }
                }

                if init_val is None and isinstance(var_type, ir.PointerType) {
                    for (elem_key, ltype) in self.list_types.items() {
                        if var_type == ltype.as_pointer() {
                            helpers = self.list_helpers.get(elem_key);
                            if helpers is not None {
                                init_val = self.builder.call(
                                    helpers["new"], [], name=f"list.init.{var_name}"
                                );
                                break;
                            }
                        }
                    }
                }
                if init_val is not None {
                    global_var = self.global_vars.get(var_name);
                    if global_var is not None {
                        coerced = self._coerce_container_element(init_val, var_type)
                            if var_type == self.jacval_type
                            else self._coerce_type(init_val, var_type);
                        if not self._is_raw_int_ptr(coerced) {
                            self._emit_take_ref(coerced, op="glob_init");
                        }
                        self.builder.store(coerced, global_var);
                    }
                }
            }
        }
        self._apply_static_decorators();
        self.builder.ret_void();

        self._finalize_di_locations(func, 0);
    } finally {
        self._leave_function(state);
    }
}

impl NaIRGenPass._apply_static_decorators -> None {
    if not self.decorated_fns {
        return;
    }
    i64 = ir.IntType(64);
    i8p = ir.IntType(8).as_pointer();
    for (fname, dec_entry) in self.decorated_fns.items() {
        (raw_fn, slot_gv, dec_names, fnty) = dec_entry;
        cur: ir.Value = raw_fn;
        ok = True;
        for dec in reversed(dec_names) {
            d_fn = self.scope.function(dec);
            if d_fn is None or len(d_fn.args) != 1 {
                self.emit(
                    E5092,
                    node_override=self.module,
                    kind="decorator",
                    name=dec,
                    help_text="A native decorator must resolve to a module-level native function taking exactly one argument."
                );
                ok = False;
                break;
            }
            d_param = d_fn.args[0].type;
            if self?.jacval_type and d_param == self.jacval_type {
                d_arg = self._box_to_jacval(
                    self.builder.bitcast(cur, i8p, name="dec.fn.i8")
                );
            } elif self._closure_struct_of(d_param) is not None {
                d_arg = self._coerce_type(cur, d_param);
            } elif isinstance(d_param, ir.PointerType) {
                d_arg = self.builder.bitcast(cur, d_param, name="dec.fn.cast");
            } else {
                d_arg = self.builder.ptrtoint(cur, i64, name="dec.fn.i64");
            }
            res = self.builder.call(d_fn, [d_arg], name=f"dec.{dec}.{fname}");
            if self?.jacval_type and res.type == self.jacval_type {
                cur = self._unbox_from_jacval(res, fnty.as_pointer());
            } elif self._closure_struct_of(res.type) is not None {
                _i32d = ir.IntType(32);
                _denv_slot = self.builder.gep(
                    res,
                    [ir.Constant(_i32d, 0), ir.Constant(_i32d, 1)],
                    name="dec.res.env.slot"
                );
                _denv = self.builder.load(_denv_slot, name="dec.res.env");
                _denv_set = self.builder.icmp_unsigned(
                    "!=", _denv, ir.Constant(i8p, None), name="dec.res.env.set"
                );
                self._emit_runtime_raise(
                    _denv_set,
                    "TypeError",
                    "a native decorator returned a capturing closure; the decorated call slot holds a bare function pointer and cannot carry the closure environment"
                );
                _dfn_slot = self.builder.gep(
                    res,
                    [ir.Constant(_i32d, 0), ir.Constant(_i32d, 0)],
                    name="dec.res.fn.slot"
                );
                _dfn_i64 = self.builder.load(_dfn_slot, name="dec.res.fn.i64");
                cur = self.builder.inttoptr(
                    _dfn_i64, fnty.as_pointer(), name="dec.res.unwrap"
                );
            } elif isinstance(res.type, ir.PointerType) {
                cur = self.builder.bitcast(res, fnty.as_pointer(), name="dec.res.cast");
            } else {
                cur = self.builder.inttoptr(res, fnty.as_pointer(), name="dec.res.i2p");
            }
        }
        if ok {
            self.builder.store(self._coerce_type(cur, fnty.as_pointer()), slot_gv);
        }
    }
}

impl NaIRGenPass._codegen_entry(nodes: list[uni.ModuleCode]) -> None {
    if not nodes {
        return;
    }
    i64 = ir.IntType(64);

    fnty = ir.FunctionType(ir.VoidType(), []);
    _entry_sym = native_entry_name(self.module.loc.mod_path)
        if self.module?.loc
        else "jac_entry";
    func = self._define_function(_entry_sym, fnty);
    self.scope.bind_function("jac_entry", func);
    self._record_export("jac_entry", func.name, "entry");

    self._emit_glob_init_func();
    state = self._enter_function(func);
    try {
        for entry_node in nodes {
            if entry_node.body {
                self._scan_closure_escapes(entry_node, entry_node.body);
            }
        }
        first = nodes[0];
        entry_line = first.loc.first_line if first.loc else 0;
        self._attach_di_subprogram(func, "jac_entry", entry_line);
        glob_init_fn = self.scope.function("__jac_glob_init");

        _i8p = ir.IntType(8).as_pointer();
        _i32 = ir.IntType(32);

        _probe_fn = self._define_function(
            native_runtime_probe_name(self.module.loc.mod_path)
                if self.module?.loc
                else "__jac_rt_probe",
            fnty
        );
        _probe_block = _probe_fn.append_basic_block(name="entry");
        _entry_builder = self._builder;
        self._builder = ir.IRBuilder(_probe_block);
        self._record_export("__jac_rt_probe", _probe_fn.name, "probe");

        if not self._nogc_headerless() {
            _gc_is_off = self.builder.call(
                self._emit_rc_gc_env_off_fn(), [], name="gc.is.off"
            );
            _gc_off = _probe_fn.append_basic_block("gc_off");
            _gc_on = _probe_fn.append_basic_block("gc_on");
            _gc_cont = _probe_fn.append_basic_block("gc_cont");
            self.builder.cbranch(_gc_is_off, _gc_off, _gc_on);
            if self.rc_alloc_fn is None {
                self._emit_rc_helpers();
            }
            b_off = ir.IRBuilder(_gc_off);
            b_off.call(self.rc_gc_disable_fn, []);
            b_off.branch(_gc_cont);
            b_on = ir.IRBuilder(_gc_on);
            if self._gc_mode() == "cycles" {
                b_on.call(self.rc_cycles_enable_fn, []);
            }
            b_on.branch(_gc_cont);
            self._builder = ir.IRBuilder(_gc_cont);
        }
        self.builder.ret_void();
        self._builder = _entry_builder;

        if glob_init_fn is not None {
            self.builder.call(glob_init_fn, []);
        }

        for _ent in nodes {
            if self.builder.block.is_terminated {
                break;
            }
            if (_ent).body {
                self._codegen_body((_ent).body);
            }
        }

        if not self.builder.block.is_terminated {
            i32 = ir.IntType(32);
            i8p = ir.IntType(8).as_pointer();
            fflush_fn = self._get_or_declare_extern("fflush", i32, [i8p]);
            null_ptr = ir.Constant(i8p, None);
            self.builder.call(fflush_fn, [null_ptr]);

            _last = nodes[-1];
            self._emit_scope_cleanup(
                skip_var=None,
                loc=f"{os.path.basename(self.module.loc.mod_path)}:{_last.loc.last_line
                    if _last.loc
                    else 0}"
            );

            if self.rc_live_head_gv is not None {
                self._emit_rc_live_dump();
            }
            self.builder.ret_void();
        }

        self._finalize_di_locations(func, entry_line);
        self.has_native_code = True;
    } finally {
        self._leave_function(state);
    }
}

impl NaIRGenPass._emit_rc_gc_env_off_fn -> ir.Function {
    _existing = self.scope.function("__rc_gc_env_off");
    if _existing is not None {
        return _existing;
    }
    _i8p = ir.IntType(8).as_pointer();
    _i32 = ir.IntType(32);
    _i1 = ir.IntType(1);
    fn = self._define_function("__rc_gc_env_off", ir.FunctionType(_i1, []));
    fn.linkage = "private";
    self.scope.bind_function("__rc_gc_env_off", fn);
    entry_bb = fn.append_basic_block("entry");
    check_bb = fn.append_basic_block("gc_env_check");
    b = ir.IRBuilder(entry_bb);
    _getenv_fn = self._get_or_declare_extern("getenv", _i8p, [_i8p]);
    _strcmp_fn = self._get_or_declare_extern("strcmp", _i32, [_i8p, _i8p]);
    _gc_key = b.gep(
        self._get_snprintf_fmt("JAC_GC"),
        [ir.Constant(_i32, 0), ir.Constant(_i32, 0)],
        name="gc.key"
    );
    _gc_val = b.call(_getenv_fn, [_gc_key], name="gc.env");
    _gc_set = b.icmp_unsigned("!=", _gc_val, ir.Constant(_i8p, None), name="gc.set");
    unset_bb = fn.append_basic_block("gc_unset");
    b.cbranch(_gc_set, check_bb, unset_bb);
    b_un = ir.IRBuilder(unset_bb);
    b_un.ret(ir.Constant(_i1, 0));
    b_chk = ir.IRBuilder(check_bb);
    _off_lit = b_chk.gep(
        self._get_snprintf_fmt("off"),
        [ir.Constant(_i32, 0), ir.Constant(_i32, 0)],
        name="gc.off.lit"
    );
    _is_off = b_chk.icmp_signed(
        "==",
        b_chk.call(_strcmp_fn, [_gc_val, _off_lit]),
        ir.Constant(_i32, 0),
        name="gc.is.off"
    );
    b_chk.ret(_is_off);
    return fn;
}

impl _mark_returns_twice(name: str, func: ir.Function) {
    if name in RETURNS_TWICE_EXTERNS {
        func.attributes.add("returns_twice");
    }
}

impl NaIRGenPass._calling_convention_of(
    decorators: (Sequence[uni.Expr] | None)
) -> str {
    for dx in decorators or [] {
        if isinstance(dx, uni.Name) and dx.value in CALLING_CONVENTIONS {
            return CALLING_CONVENTIONS[dx.value];
        }
    }
    return "";
}
