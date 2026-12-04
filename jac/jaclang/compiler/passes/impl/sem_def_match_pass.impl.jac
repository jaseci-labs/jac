import hashlib;

impl SemDefMatchPass._run_impl(ir_in: Module) -> Module {
    self.ctx.current_node = ir_in;
    for semdef in ir_in.get_all_sub_nodes(SemDef) {
        target_sym = resolve_sem_target(semdef);
        if target_sym is None or is_use_site_sem(semdef) {
            continue;
        }
        sem_value = semdef.value.lit_value;
        if isinstance(sem_value, str) {
            target_sym.decl.name_of.semstr = sem_value;
            target_sym.semstr = sem_value;
        }
    }
    for call in ir_in.get_all_sub_nodes(FuncCall) {
        if isinstance(call.target, AtomTrailer)
            and resolved_callee(call) is None
            and lexical_sem_defs(call) {
            self.prog.get_type_evaluator().get_type_of_expression(call.target);
        }
        call.sem_site = sem_site_for_call(call);
    }
    return ir_in;
}

impl SemDefMatchPass.run_walk with Module entry {
    self.module = self._run_impl(here);
}

impl resolve_sem_target(semdef: SemDef) -> (Symbol | None) {
    current_sym_tab: (UniScopeNode | None) = semdef.parent_scope;
    if isinstance(current_sym_tab, ImplDef) and not is_use_site_sem(semdef) {
        current_sym_tab = impl_target_scope(current_sym_tab);
    }
    sym: (Symbol | None) = None;
    first = True;
    for part_node in semdef.target {
        if current_sym_tab is None {
            return None;
        }
        sym = current_sym_tab.lookup(part_node.sym_name, deep=first);
        first = False;
        if sym is None {
            return None;
        }
        if part_node.sym is None {
            sym.add_use(part_node);
        }
        current_sym_tab = sym.symbol_table;
    }
    return sym;
}

impl impl_target_scope(impl_def: ImplDef) -> (UniScopeNode | None) {
    if isinstance(impl_def.decl_link, UniScopeNode) {
        return impl_def.decl_link;
    }
    scope: (UniScopeNode | None) = impl_def.parent_scope;
    first = True;
    for part in impl_def.target {
        if scope is None {
            return None;
        }
        sym = scope.lookup(part.sym_name, deep=first);
        first = False;
        if sym is None {
            return None;
        }
        scope = sym.symbol_table;
    }
    return scope;
}

impl is_use_site_sem(semdef: SemDef) -> bool {
    cur = semdef.parent;
    while cur is not None {
        if isinstance(cur, (Ability, LambdaExpr)) {
            return True;
        }
        if isinstance(cur, ImplDef) {
            return isinstance(cur.decl_link, Ability)
                or isinstance(cur.spec, (FuncSignature, EventSignature));
        }
        if isinstance(cur, (Archetype, Enum, Module)) {
            return False;
        }
        cur = cur.parent;
    }
    return False;
}

impl lexical_sem_defs(nd: UniNode) -> list[SemDef] {
    depth_of: dict[int, int] = {};
    module: (Module | None) = None;
    cur = nd.parent;
    depth = 0;
    while cur is not None {
        if isinstance(cur, Module) {
            module = cur;
            break;
        }
        depth_of[id(cur)] = depth;
        depth += 1;
        cur = cur.parent;
    }
    if module is None {
        return [];
    }
    found: list[SemDef] = [
        sd
        for sd in module.get_all_sub_nodes(SemDef)
        if sd.parent is not None and id(sd.parent) in depth_of and is_use_site_sem(sd)
    ];

    return sorted(found, key=lambda (sd: SemDef) -> int { -depth_of[id(sd.parent)]; });
}

impl genai_callee(call: FuncCall) -> (Ability | None) {
    ab = resolved_callee(call);
    if ab is not None and ab.is_genai_ability {
        return ab;
    }
    return None;
}

impl sem_site_key(call: FuncCall) -> str {
    mod_tag = hashlib.sha1(str(call.loc.mod_path).encode()).hexdigest()[:12];
    return f"{mod_tag}:{call.loc.first_line}:{call.loc.col_start}";
}

impl sem_site_for_call(call: FuncCall) -> (str | None) {
    if genai_callee(call) is None {
        return None;
    }
    if not lexical_sem_defs(call) {
        return None;
    }
    return sem_site_key(call);
}
