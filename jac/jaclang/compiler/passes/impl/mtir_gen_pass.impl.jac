import from pathlib { Path }

impl MTIRGenPass._run_impl(ir_in: Module) -> Module {
    self._owned = [];
    self._overlay = {};
    for nd in ir_in.get_all_sub_nodes(Ability) {
        self._process_ability(nd);
    }
    for call in ir_in.get_all_sub_nodes(FuncCall) {
        self._process_sem_site(call);
    }
    for arch in self._collect_routing_archetypes(ir_in) {
        self._register_archetype_light(arch);
    }
    self.prog.analysis.mtir_owned[ir_in.loc.mod_path] = list(self._owned);
    return ir_in;
}

impl MTIRGenPass._is_primitive_type(type_expr: Expr | None) -> bool {
    if type_expr is None {
        return False;
    }
    if isinstance(type_expr, Name) or isinstance(type_expr, BuiltinType) {
        return type_expr.value in PRIMITIVE_TYPES;
    }
    return False;
}

impl MTIRGenPass._doc_text(doc: String | None) -> str | None {
    if doc is None {
        return None;
    }
    lit = doc.lit_value;
    return lit if isinstance(lit, str) else None;
}

impl MTIRGenPass._parse_type_expr(
    type_expr: Expr | None, scope: UniScopeNode
) -> ClassInfo | EnumInfo | TypeForm | str | None {
    if type_expr is None {
        return None;
    }
    if self._is_primitive_type(type_expr) {
        if isinstance(type_expr, Name) {
            return type_expr.value;
        }
        return str(type_expr);
    }
    try {
        text = unparse_node(type_expr)
            if isinstance(type_expr, UniNode)
            else str(type_expr);
        if ('[' in text) and (']' in text) {
            base = text.split('[', 1)[0].strip();
            inner = text[(text.find('[') + 1):text.rfind(']')].strip();
            parts = [
                p.strip()
                for p in inner.split(',')
                if p.strip()
            ];
            resolved_parts: list[(ClassInfo | EnumInfo | TypeForm | str | None)] = [];
            for p in parts {
                try_sym = None;
                if isinstance(scope, UniScopeNode) {
                    try {
                        try_sym = scope.lookup(p, deep=True);
                    } except Exception {
                        try_sym = None;
                    }
                }
                if try_sym {
                    nested = self._extract_class_info(try_sym);
                    resolved_parts.append(nested or p);
                } elif p in PRIMITIVE_TYPES {
                    resolved_parts.append(p);
                } else {
                    resolved_parts.append(p);
                }
            }
            if (base == 'list') and (len(resolved_parts) == 1) {
                return mk_list(resolved_parts[0]);
            }
            if (base == 'dict') and (len(resolved_parts) == 2) {
                return mk_dict(resolved_parts[0], resolved_parts[1]);
            }
            return mk_form(base, resolved_parts);
        }
    } except Exception {}
    sym = self._extract_type_symbol(type_expr, scope);
    if sym is not None {
        if sym.sym_type.value == 'enum' {
            enum_info = self._extract_enum_info(sym);
            return enum_info;
        } else {
            nested = self._extract_class_info(sym);
            if nested {
                return nested;
            }
            if isinstance(type_expr, Name) {
                return type_expr.value;
            }
        }
    }
    return None;
}

impl MTIRGenPass._extract_type_symbol(
    type_expr: Expr | None, scope: UniScopeNode
) -> Symbol | None {
    if (type_expr is None) or self._is_primitive_type(type_expr) {
        return None;
    }
    if isinstance(type_expr, NameAtom) and type_expr.sym {
        return type_expr.sym;
    }
    if isinstance(type_expr, Name) {
        return scope.lookup(type_expr.value, deep=True);
    }
    return None;
}

impl MTIRGenPass._extract_enum_info(symbol: Symbol) -> EnumInfo {
    decl = symbol.decl;
    if not isinstance(decl.name_of, Enum) {
        raise RuntimeError(self.ctx.ice(f"Symbol {symbol} is not an Enum."));
    }
    enum_node = decl.name_of;
    members: list[FieldInfo] = [];

    if enum_node.body and isinstance(enum_node.body, Sequence) {
        for enum_stmt in enum_node.body {
            if isinstance(enum_stmt, Assignment) and enum_stmt.is_enum_stmt {
                if enum_stmt.target and len(enum_stmt.target) > 0 {
                    target = enum_stmt.target[0];
                    if isinstance(target, Name) {
                        member_name = target.value;

                        type_info = None;
                        if enum_stmt.value {
                            if isinstance(enum_stmt.value, Int) {
                                type_info = "int";
                            } elif isinstance(enum_stmt.value, String) {
                                type_info = "str";
                            } elif isinstance(enum_stmt.value, MultiString) {
                                type_info = "str";
                            } elif isinstance(enum_stmt.value, Float) {
                                type_info = "float";
                            } elif isinstance(enum_stmt.value, Bool) {
                                type_info = "bool";
                            } else {
                                raise RuntimeError(
                                    self.ctx.ice(
                                        f"Enum member '{member_name}' has invalid value type: {type(
                                            enum_stmt.value
                                        ).__name__}. "
                                        f"Only int, str, float, and bool literals are allowed."
                                    )
                                );
                            }
                        }

                        semstr_val = self._sem(target.sym);
                        field_info = FieldInfo(
                            name=member_name, semstr=semstr_val, type_info=type_info
                        );
                        members.append(field_info);
                    }
                }
            } elif isinstance(enum_stmt, Name) and enum_stmt.is_enum_stmt {
                member_name = enum_stmt.value;
                semstr_val = self._sem(enum_stmt.sym);
                field_info = FieldInfo(
                    name=member_name, semstr=semstr_val, type_info=None
                );
                members.append(field_info);
            }
        }
    }
    return EnumInfo(
        name=enum_node.name.value,
        semstr=self._sem(symbol) or self._doc_text(enum_node.doc),
        members=members
    );
}

impl MTIRGenPass._extract_class_info(symbol: Symbol) -> ClassInfo | None {
    cache_key = id(symbol);
    if cache_key in self._class_info_cache {
        return self._class_info_cache[cache_key];
    }
    decl = symbol.decl;
    if not isinstance(decl.name_of, Archetype) {
        return None;
    }
    arch_node = decl.name_of;
    class_name = arch_node.name.value;
    placeholder = ClassInfo(
        name=class_name,
        semstr=self._sem(symbol) or self._doc_text(arch_node.doc),
        fields=[],
        base_classes=[],
        methods=[]
    );
    self._class_info_cache[cache_key] = placeholder;
    base_classes: list[ClassInfo] = [];
    if arch_node.base_classes {
        for base in arch_node.base_classes {
            try_sym = self._extract_type_symbol(base, arch_node);
            if try_sym {
                nested = self._extract_class_info(try_sym);
                if nested {
                    base_classes.append(nested);
                    continue;
                }
            }
            if isinstance(base, Name) {
                base_name = base.value;
            } elif isinstance(base, AtomTrailer) {
                base_name = unparse_node(base);
            } else {
                base_name = str(base);
            }
            base_classes.append(
                ClassInfo(
                    name=base_name, semstr=None, fields=[], base_classes=[], methods=[]
                )
            );
        }
    }
    fields: list[FieldInfo] = [];
    for var in arch_node.get_has_vars() {
        type_annotation = var.type_tag.tag if var.type_tag else None;
        parsed_type: (ClassInfo | EnumInfo | TypeForm | str | None) = self._parse_type_expr(
            type_annotation, arch_node
        );
        semstr_val = self._sem(var.sym);
        field_info = FieldInfo(
            name=var.name.value, semstr=semstr_val, type_info=parsed_type
        );
        fields.append(field_info);
    }
    methods: list[MethodInfo] = [];
    for method in arch_node.get_methods() {
        methods.append(self._extract_method_info(method));
    }
    placeholder.fields = fields;
    placeholder.base_classes = base_classes;
    placeholder.methods = methods;
    return placeholder;
}

impl MTIRGenPass._extract_function_info(nd: Ability) -> FunctionInfo {
    function_name = nd.py_resolve_name();
    parameters: list[ParamInfo] = [];
    if nd.signature and isinstance(nd.signature, FuncSignature) {
        all_params = nd.signature.get_parameters();
        for param in all_params {
            type_annotation = param.type_tag.tag if param.type_tag else None;
            parsed_type = self._parse_type_expr(type_annotation, nd);
            type_symbol_obj = self._extract_type_symbol(type_annotation, nd);
            semstr_val = self._sem(param.name.sym) or self._sem(type_symbol_obj);

            param_info = ParamInfo(
                name=param.name.value, semstr=semstr_val, type_info=parsed_type
            );
            parameters.append(param_info);
        }
    }
    return_type: str | ClassInfo | EnumInfo | TypeForm | None = None;
    if nd.signature and isinstance(nd.signature, FuncSignature) {
        return_type_annotation = nd.signature.return_type;
        parsed_return = self._parse_type_expr(return_type_annotation, nd);
        return_type = parsed_return;
    }
    tools: list[FunctionInfo] = [];
    if nd.is_genai_ability {
        by_expr = nd.body;
        if isinstance(by_expr, Expr) {
            tools = self._extract_tools_from_expr(by_expr, nd);
        }
    }
    return FunctionInfo(
        name=function_name,
        semstr=self._sem(nd.sym) or self._doc_text(nd.doc),
        params=parameters,
        return_type=return_type,
        tools=tools
    );
}

impl MTIRGenPass._extract_method_info(
    nd: Ability, by_call: bool = False
) -> MethodInfo {
    func_info = self._extract_function_info(nd=nd);
    parent_arch = nd.enclosing_decl(Archetype);
    parent_sym = parent_arch.name.sym if parent_arch else None;
    parent_class_info: (ClassInfo | None) = None;
    if parent_sym is not None and by_call {
        parent_class_info = self._extract_class_info(parent_sym);
    } elif parent_sym is not None {
        parent_class_info = ClassInfo(
            name=parent_sym.sym_name,
            semstr=self._sem(parent_sym),
            fields=[],
            base_classes=[],
            methods=[]
        );
    }
    return MethodInfo(
        name=func_info.name,
        semstr=func_info.semstr,
        params=func_info.params,
        return_type=func_info.return_type,
        parent_class=parent_class_info,
        tools=func_info.tools
    );
}

impl MTIRGenPass._get_scope_str(nd: UniScopeNode) -> str {
    if isinstance(nd, Module) {
        mod_path = nd.loc.mod_path;
        if mod_path {
            import from jaclang.compiler.frontend.host { active_host }
            return active_host().path_facts(mod_path).scope_stem;
        }

        return nd.scope_name;
    }
    self_name = nd.scope_name;
    if nd.parent_scope and isinstance(nd.parent_scope, UniScopeNode) {
        parent_scope_str = self._get_scope_str(nd.parent_scope);
        return f"{parent_scope_str}.{self_name}";
    }
    return self_name;
}

impl MTIRGenPass._extract_tools_from_expr(
    expr: Expr, scope: UniScopeNode
) -> list[FunctionInfo] {
    tools: list[FunctionInfo] = [];

    params_to_check: list[Expr | KWPair] = [];

    if isinstance(expr, FuncCall) and expr?.params {
        params_to_check = list(expr.params or []);
    } elif isinstance(expr, AtomTrailer) {
        current = expr;
        while current {
            right = current.right;
            if isinstance(right, FuncCall) and right?.params {
                params_to_check = list(right.params or []);
                break;
            }

            if isinstance(current.target, AtomTrailer) {
                current = current.target;
            } else {
                break;
            }
        }
    }

    for param in params_to_check {
        if isinstance(param, KWPair)
            and isinstance(param.key, Name)
            and (param.key.value == 'tools') {
            tools_arg = param.value;
            if isinstance(tools_arg, (ListVal, TupleVal)) {
                for tool in tools_arg.values {
                    try {
                        tool_sym: (Symbol | None) = None;
                        if isinstance(tool, Name) {
                            tool_sym = scope.lookup(tool.value, deep=True);
                        } elif isinstance(tool, AtomTrailer)
                            and isinstance(tool.right, Name) {
                            tool_sym = scope.lookup(tool.right.value, deep=True);
                        } elif isinstance(tool, AstSymbolNode) {
                            tool_sym = tool.sym;
                        }

                        if tool_sym {
                            tool_ability = tool_sym.decl.name_of
                                if tool_sym.decl
                                else None;
                            if tool_ability and isinstance(tool_ability, Ability) {
                                tool_info: FunctionInfo = (
                                    self._extract_method_info(tool_ability)
                                        if tool_ability.is_method
                                        else self._extract_function_info(tool_ability)
                                );
                                tools.append(tool_info);
                            }
                        }
                    } except Exception {}
                }
            }
        }
    }
    return tools;
}

impl MTIRGenPass._sem(sym: Symbol | None) -> str | None {
    if sym is None {
        return None;
    }
    if id(sym) in self._overlay {
        return self._overlay[id(sym)];
    }
    return sym.semstr or None;
}

impl MTIRGenPass._process_ability(nd: Ability) -> None {
    if not nd.is_genai_ability {
        return;
    }
    scope = self._get_scope_str(nd);
    self.prog.mtir_map[scope] = self._ability_info(nd);
    self._owned.append(scope);
}

impl MTIRGenPass._process_sem_site(call: FuncCall) -> None {
    callee = genai_callee(call);
    if callee is None {
        return;
    }
    overlay: dict[int, str] = {};
    for semdef in lexical_sem_defs(call) {
        target = resolve_sem_target(semdef);
        value = semdef.value.lit_value;
        if target is not None and isinstance(value, str) {
            overlay[id(target)] = value;
        }
    }
    if not overlay {
        return;
    }
    saved_overlay = self._overlay;
    saved_cache = self._class_info_cache;
    self._overlay = overlay;
    self._class_info_cache = {};
    try {
        info = self._ability_info(callee);
    } finally {
        self._overlay = saved_overlay;
        self._class_info_cache = saved_cache;
    }
    scope = f"{self._get_scope_str(callee)}@{sem_site_key(call)}";
    self.prog.mtir_map[scope] = info;
    self._owned.append(scope);
}

impl MTIRGenPass._ability_info(nd: Ability) -> FunctionInfo {
    func_info: FunctionInfo = (
        self._extract_method_info(nd=nd, by_call=True)
            if nd.is_method
            else self._extract_function_info(nd=nd)
    );
    if isinstance(func_info, MethodInfo) {
        parent_class = func_info.parent_class;
        if (
            isinstance(func_info.return_type, str)
            and parent_class
            and (func_info.return_type == parent_class.name)
        ) {
            func_info.return_type = parent_class;
        }
    }
    return func_info;
}

impl MTIRGenPass._collect_routing_archetypes(ir_in: Module) -> list[Archetype] {
    scoped: dict[int, Archetype] = {};
    widen_all = False;
    saw_routing = False;
    for vs in ir_in.get_all_sub_nodes(VisitStmt) {
        tgt = vs.target;
        if not isinstance(tgt, BinaryExpr) {
            continue;
        }
        tgt_op = tgt.op;
        if not (isinstance(tgt_op, Token) and (tgt_op.name == Tok.KW_BY)) {
            continue;
        }
        saw_routing = True;
        scope_node = vs.enclosing_decl(Ability) or ir_in;
        walker_arch = vs.enclosing_decl(Archetype);
        if walker_arch is not None {
            scoped[id(walker_arch)] = walker_arch;
        }
        here_arch = self._archetype_from_event(vs.enclosing_decl(Ability));
        if here_arch is not None {
            scoped[id(here_arch)] = here_arch;
        }
        (cands, bare) = self._traversal_candidate_archetypes(tgt.left, scope_node);
        for c in cands {
            scoped[id(c)] = c;
        }
        if bare {
            widen_all = True;
        }
    }
    if not saw_routing {
        return [];
    }
    if widen_all {
        for arch in ir_in.get_all_sub_nodes(Archetype) {
            if arch.arch_kind in ('node', 'edge') {
                scoped[id(arch)] = arch;
            }
        }
    }
    return list(scoped.values());
}

impl MTIRGenPass._archetype_from_event(ab: Ability | None) -> Archetype | None {
    if ab is None {
        return None;
    }
    sig = ab.signature;
    if not (isinstance(sig, EventSignature) and sig?.arch_tag_info) {
        return None;
    }
    return self._archetype_of_type_expr(sig.arch_tag_info, ab);
}

impl MTIRGenPass._archetype_of_type_expr(
    type_expr: Expr, scope: UniScopeNode
) -> Archetype | None {
    sym = self._extract_type_symbol(type_expr, scope);
    if sym
        and sym?.decl
        and sym.decl?.name_of
        and isinstance(sym.decl.name_of, Archetype) {
        return sym.decl.name_of;
    }
    return None;
}

impl MTIRGenPass._traversal_candidate_archetypes(
    expr: Expr, scope: UniScopeNode
) -> tuple[list[Archetype], bool] {
    cands: list[Archetype] = [];
    bare = False;
    if not isinstance(expr, EdgeRefTrailer) {
        return ([], True);
    }
    for item in expr.chain {
        if isinstance(item, FilterCompr) {
            if item?.f_type {
                node_arch = self._archetype_of_type_expr(item.f_type, scope);
                if node_arch is not None {
                    cands.append(node_arch);
                } else {
                    bare = True;
                }
            }
        } elif isinstance(item, EdgeOpRef) {
            fc = item.filter_cond;
            if fc and fc?.f_type {
                edge_arch = self._archetype_of_type_expr(fc.f_type, scope);
                if edge_arch is not None {
                    cands.append(edge_arch);
                    found_ep = False;
                    for ep in [edge_arch.src_endpoint, edge_arch.tgt_endpoint] {
                        if ep is not None {
                            ep_arch = self._archetype_of_type_expr(ep, scope);
                            if ep_arch is not None {
                                cands.append(ep_arch);
                                found_ep = True;
                            }
                        }
                    }
                    if not found_ep {
                        bare = True;
                    }
                } else {
                    bare = True;
                }
            } else {
                bare = True;
            }
        }
    }
    return (cands, bare);
}

impl MTIRGenPass._register_archetype_light(nd: Archetype) -> None {
    class_sym = nd.name?.sym;
    if not class_sym {
        return;
    }

    fields: list[FieldInfo] = [];
    for var in nd.get_has_vars() {
        fsem = self._sem(var.sym);
        fields.append(
            FieldInfo(name=var.name.value, semstr=fsem or None, type_info=None)
        );
    }
    methods: list[MethodInfo] = [];
    for method in nd.get_methods() {
        msem = self._sem(method.sym);
        methods.append(MethodInfo(name=method.py_resolve_name(), semstr=msem or None));
    }
    class_info = ClassInfo(
        name=nd.name.value,
        semstr=self._sem(class_sym) or self._doc_text(nd.doc),
        fields=fields,
        base_classes=[],
        methods=methods
    );
    scope = self._get_scope_str(nd);
    self.prog.mtir_map[scope] = class_info;
    self._owned.append(scope);
}

impl MTIRGenPass.run_walk with Module entry {
    self.module = self._run_impl(here);
}

impl SemSitePass._run_impl(ir_in: Module) -> Module {
    owned = self.prog.analysis.mtir_owned.get(ir_in.loc.mod_path);
    if owned is None {
        return ir_in;
    }
    self._owned = [];
    for call in ir_in.get_all_sub_nodes(FuncCall) {
        if call.sem_site is None {
            call.sem_site = sem_site_for_call(call);
            if call.sem_site is not None {
                self._process_sem_site(call);
            }
        }
    }
    owned.extend(self._owned);
    return ir_in;
}
