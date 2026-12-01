impl EsastGenPass._has_import(name: str) -> bool {
    for import_decl in self.imports {
        for spec in import_decl.specifiers {
            if isinstance(spec, es.ImportSpecifier) {
                if spec.local and spec.local.name == name {
                    return True;
                }
            }
        }
    }
    return False;
}

impl EsastGenPass._plan_import_names -> dict[tuple[int, str], str] {
    self._import_names = {};
    taken: dict[str, str] = {};
    imports = [
        nd
        for nd in self.module.get_all_sub_nodes(uni.Import)
        if nd.from_loc and not (nd.is_typed or nd.is_comptime or nd.is_absorb)
    ];

    for nd in sorted(
        imports, key=lambda (nd: uni.Import) { not isinstance(nd.parent, uni.Module); }
    ) {
        for item in nd.items {
            if not isinstance(item, uni.ModuleItem) {
                continue;
            }
            bound = item.alias or item.name;
            if not isinstance(bound, uni.Name) or bound.sym is None {
                continue;
            }
            src = item.from_mod_path;
            target = os.path.realpath(src.resolve_relative_path() or src.dot_path_str)
                + ":"
                + item.name.value;
            (name, n) = (bound.sym_name, 0);
            while taken.setdefault(name, target) != target {
                n += 1;
                name = f"{bound.sym_name}${n}";
            }
            self._import_names[(id(bound.sym), bound.sym_name)] = name;
        }
    }
    return self._import_names;
}

impl EsastGenPass._import_js_name(nd: uni.Name) -> str {
    names = self._import_names
        if self._import_names is not None
        else self._plan_import_names();

    return names.get((id(nd.sym), nd.sym_name), nd.sym_name);
}

impl EsastGenPass._emit_import_name(nd: uni.Name) -> (str | None) {
    name = self._import_js_name(nd);
    if name in self._emitted_imports {
        return None;
    }
    self._emitted_imports.add(name);
    return name;
}

impl EsastGenPass._register_jac_virtual_import(module_id: str) -> None {
    if not self.client_manifest or module_id in self.client_manifest.imports {
        return;
    }
    source_path = active_host().jac_virtual_module_path(module_id);
    if source_path {
        self.client_manifest.imports[module_id] = source_path;
    }
}

impl EsastGenPass._register_jac_runtime_import -> None {
    self._register_jac_virtual_import(self.resolved_backend.runtime_module());
}

impl EsastGenPass._inject_runtime_import(
    name: str, nd: uni.UniNode, src: str = ""
) -> None {
    if name in self.injected_imports or self._has_import(name) {
        return;
    }
    src = src or runtime_import_source(name, self.resolved_backend);
    specifier = self.sync_loc(
        es.ImportSpecifier(
            imported=es.Identifier(name=name), local=es.Identifier(name=name)
        ),
        jac_node=nd
    );
    source = self.sync_loc(es.Literal(value=src, raw='"' + src + '"'), jac_node=nd);
    import_decl = self.sync_loc(
        es.ImportDeclaration(specifiers=[specifier], source=source), jac_node=nd
    );
    self.imports.append(import_decl);
    self.injected_imports.add(name);
    if src.startswith('@jac/') and (src != JAC_PRELUDE_MODULE) {
        self._register_jac_runtime_import();
    }
}

impl EsastGenPass.exit_import with uni.Import exit {
    if here.is_typed or here.is_comptime {
        here.gen.es_ast = None;
        return;
    }

    if self._is_service_bridge_import(here) {
        if (here.from_loc and here.items) {
            self._generate_sv_import_stubs(here);
            self._record_sv_backend(here);
        }
        return;
    }

    if self._is_client_native_import(here) {
        if (here.from_loc and here.items) {
            self._generate_na_import_binding(here);
        }
        here.gen.es_ast = None;
        return;
    }
    emit_items: list[uni.ModuleItem | uni.ModulePath] = list(here.items);
    if (here.from_loc and here.items) {
        resolved_path = here.from_loc.resolve_relative_path();
        partition = self._partition_client_import_items(here);
        if partition is not None {
            (emit_items, bridged_items) = partition;
            if bridged_items {
                self._generate_sv_import_stubs(here, bridged_items);
                self._record_sv_backend(here);
            }
            if not emit_items {
                here.gen.es_ast = None;
                return;
            }
        }
        import_key = here.from_loc.dot_path_str;
        self.client_manifest.imports[import_key] = resolved_path;
        self.client_manifest.has_client = True;

        import_path = here.from_loc.dot_path_str;
        is_jac_runtime = here.is_virtual_jac;
        if not is_jac_runtime
            and (
                resolved_path.endswith('.jac')
                or (
                    self.prog.options.client_source_root
                    and import_path.startswith('.')
                    and os.path.isfile(resolved_path)
                )
            ) {
            js_import_path = relative_js_specifier(
                resolved_path,
                self.module.loc.mod_path or here.loc.mod_path,
                self.prog.options.client_source_root
            );
        } else {
            js_import_path = convert_to_js_import_path(import_path);
        }
    } elif (not here.from_loc and here.items) {
        self.client_manifest.has_client = True;
        first_item = here.items[0];
        if (isinstance(first_item, uni.ModulePath) and first_item.path) {
            path_elem = first_item.path[0];
            import_key = str(path_elem.lit_value)
                if isinstance(path_elem, uni.String)
                else path_elem.value;
        } else {
            import_key = '';
        }
        (resolved_path, _lang) = active_host().resolve_module(
            import_key,
            here.loc.mod_path,
            string_spec=isinstance(first_item, uni.ModulePath)
                and first_item.string_path_value is not None
        );
        self.client_manifest.imports[import_key] = resolved_path;
        import_path = import_key;
        if not here.is_virtual_jac
            and (
                resolved_path.endswith('.jac')
                or (
                    self.prog.options.client_source_root
                    and import_path.startswith('.')
                    and os.path.isfile(resolved_path)
                )
            ) {
            js_import_path = relative_js_specifier(
                resolved_path,
                self.module.loc.mod_path or here.loc.mod_path,
                self.prog.options.client_source_root
            );
        } else {
            js_import_path = convert_to_js_import_path(import_path);
        }
    } else {
        return;
    }
    if resolved_path.endswith(".jac") {
        self.module_import_paths[js_import_path] = resolved_path;
    }
    source = self.sync_loc(es.Literal(value=js_import_path), jac_node=here.from_loc);
    specifiers:
        list[
            es.ImportSpecifier | es.ImportDefaultSpecifier | es.ImportNamespaceSpecifier
        ] = [];
    deduped = False;
    for item in emit_items {
        if isinstance(item, uni.ModuleItem) {
            if isinstance(item.name, uni.Name) {
                local_name = self._emit_import_name(item.alias or item.name);
                if local_name is None {
                    deduped = True;
                    continue;
                }
                imported = self.sync_loc(
                    es.Identifier(name=item.name.sym_name), jac_node=item.name
                );
                local = self.sync_loc(
                    es.Identifier(name=local_name), jac_node=item.alias or item.name
                );
                specifiers.append(
                    self.sync_loc(
                        es.ImportSpecifier(imported=imported, local=local),
                        jac_node=item
                    )
                );
                if resolved_path.endswith(".jac") {
                    self.client_manifest.forwards[local.name] = [
                        js_import_path,
                        resolved_path,
                        imported.name
                    ];
                }
            } elif isinstance(item.name, uni.Token) {
                if (item.name.value == 'default') {
                    local_name = self._emit_import_name(item.alias)
                        if isinstance(item.alias, uni.Name)
                        else None;
                    if local_name is None {
                        deduped = deduped or item.alias is not None;
                        continue;
                    }
                    local = self.sync_loc(
                        es.Identifier(name=local_name), jac_node=item.alias
                    );
                    specifiers.append(
                        self.sync_loc(
                            es.ImportDefaultSpecifier(local=local), jac_node=item
                        )
                    );
                } elif (item.name.value == '*') {
                    local_name = self._emit_import_name(item.alias)
                        if isinstance(item.alias, uni.Name)
                        else None;
                    if local_name is None {
                        deduped = deduped or item.alias is not None;
                        continue;
                    }
                    local = self.sync_loc(
                        es.Identifier(name=local_name), jac_node=item.alias
                    );
                    specifiers.append(
                        self.sync_loc(
                            es.ImportNamespaceSpecifier(local=local), jac_node=item
                        )
                    );
                }
            }
        }
    }
    if deduped and not specifiers {
        here.gen.es_ast = None;
        return;
    }
    import_decl = self.sync_loc(
        es.ImportDeclaration(specifiers=specifiers, source=source), jac_node=here
    );
    self.imports.append(import_decl);
    here.gen.es_ast = None;
}

impl EsastGenPass._partition_client_import_items(
    nd: uni.Import
) -> (
    tuple[list[uni.ModuleItem | uni.ModulePath], list[uni.ModuleItem | uni.ModulePath]]
    | None
) {
    if not is_client_boundary_import(nd) {
        return None;
    }

    cross_app = import_crosses_apps(nd);
    source_mod = self._resolve_source_module(nd);
    if source_mod is None {
        return None;
    }
    kept: list[uni.ModuleItem | uni.ModulePath] = [];
    bridged: list[uni.ModuleItem | uni.ModulePath] = [];
    for item in nd.items {
        if isinstance(item, uni.ModuleItem) {
            local_name = item.alias.sym_name if item.alias else item.name.value;
            binding = self.module.gen.interop_manifest.bindings.get(local_name);
            if binding is not None and binding.kind == 'type' {
                bridged.append(item);
                continue;
            }
        }
        verdict = classify_client_import_item(source_mod, item, self.prog);
        if verdict == ClientImportVerdict.BRIDGED {
            bridged.append(item);
        } elif verdict == ClientImportVerdict.DEAD {
            if not cross_app and isinstance(item, uni.ModuleItem) {
                report_dead_client_import(self, nd, item, self._unbound_reported);
            }
        } else {
            kept.append(item);
        }
    }
    return (kept, bridged);
}

impl EsastGenPass._generate_sv_import_stubs(
    nd: uni.Import, items: (Sequence[uni.ModuleItem | uni.ModulePath] | None) = None
) -> None {
    manifest = self.module.gen.interop_manifest;
    stubs: list[es.Statement] = [];
    for item in (items if items is not None else nd.items) {
        if not isinstance(item, uni.ModuleItem)
            or not isinstance(item.name, uni.Name) {
            continue;
        }

        if self._sv_import_item_is_type(nd, item) {
            continue;
        }
        func_name = item.name.sym_name;
        local_name = item.alias.sym_name if item.alias else func_name;

        ability = nd.boundary_facts.bridged_decls.get(func_name)
            if nd.boundary_facts
            else None;
        matched = [
            b
            for b in manifest.bindings.values()
            if ability is not None and b.ast_node is ability
        ];
        binding = matched[0] if matched else manifest.bindings.get(local_name);
        if binding is not None and binding.kind != 'function' {
            continue;
        }
        js_name = self._emit_import_name(item.alias or item.name);
        if js_name is None {
            continue;
        }
        boundary_types = manifest.boundary_types_for(
            binding.type_scope if binding is not None else self.module.loc.mod_path
        );
        param_names: list[str] = [];
        param_type_map: dict[str, str] = {};
        ret_type_name: str = '';
        effect_key: str = '';
        route_name = func_name;
        if binding is not None {
            param_names = list(binding.param_names);
            for i in range(len(param_names)) {
                if i < len(binding.param_types) {
                    param_type_map[param_names[i]] = binding.param_types[i];
                }
            }
            ret_type_name = binding.ret_type;
            if isinstance(binding.ast_node, uni.Ability)
                and binding.ast_node.sym_name {
                func_name = binding.ast_node.sym_name;
            }
            _src_mod = binding.ast_node.find_parent_of_type(uni.Module)
                if binding.ast_node is not None
                else None;
            if _src_mod is not None {
                import from jaclang.compiler.frontend.codeinfo {
                    endpoint_key,
                    endpoint_route_name
                }
                effect_key = endpoint_key(_src_mod, "func", func_name);
                route_name = endpoint_route_name(_src_mod, func_name);
                src_effect = _src_mod.gen.interop_manifest.endpoint_effects.get(
                    effect_key
                );
                if src_effect is not None {
                    self.client_manifest.endpoint_effects[effect_key] = src_effect;
                }
            }
        }

        js_params: list[es.Pattern] = [];
        for pname in param_names {
            js_params.append(self.sync_loc(es.Identifier(name=pname), jac_node=nd));
        }

        props: list[es.Property | es.SpreadElement] = [];
        for pname in param_names {
            key = self.sync_loc(es.Literal(value=pname), jac_node=nd);
            value: es.Expression = self._wrap_to_wire_if_boundary(
                self.sync_loc(es.Identifier(name=pname), jac_node=nd),
                param_type_map.get(pname, ''),
                boundary_types,
                nd
            );
            props.append(
                self.sync_loc(
                    es.Property(
                        key=key,
                        value=value,
                        kind='init',
                        method=False,
                        shorthand=False,
                        computed=False
                    ),
                    jac_node=nd
                )
            );
        }
        args_obj = self.sync_loc(es.ObjectExpression(properties=props), jac_node=nd);

        call_args: list[es.Expression] = [
            self.sync_loc(es.Literal(value=route_name), jac_node=nd),
            args_obj
        ];
        provider_opts = self._sv_provider_options(nd);
        if provider_opts is None {
            provider_opts = es.ObjectExpression(properties=[]);
        }
        if effect_key and isinstance(provider_opts, es.ObjectExpression) {
            provider_opts.properties.append(
                es.Property(
                    key=es.Literal(value="contract"),
                    value=es.Literal(value=effect_key),
                    kind="init",
                    method=False,
                    shorthand=False,
                    computed=False
                )
            );
        }
        call_args.append(provider_opts);
        call_expr = self.sync_loc(
            es.CallExpression(
                callee=self.sync_loc(
                    es.Identifier(name='__jacCallFunction'), jac_node=nd
                ),
                arguments=call_args
            ),
            jac_node=nd
        );
        await_expr: es.Expression = self.sync_loc(
            es.AwaitExpression(argument=call_expr), jac_node=nd
        );
        await_expr = self._wrap_return_with_boundary(
            await_expr, ret_type_name, boundary_types, nd, pre_awaited=True
        );
        return_stmt = self.sync_loc(
            es.ReturnStatement(argument=await_expr), jac_node=nd
        );
        body = self.sync_loc(es.BlockStatement(body=[return_stmt]), jac_node=nd);
        func_id = self.sync_loc(es.Identifier(name=js_name), jac_node=nd);
        func_decl = self.sync_loc(
            es.FunctionDeclaration(
                id=func_id, params=js_params, body=body, generator=False, async_=True
            ),
            jac_node=nd
        );
        stubs.append(func_decl);
    }
    if stubs {
        self._inject_runtime_import('__jacCallFunction', nd);

        self.sv_import_stubs.extend(stubs);
    }
}

impl EsastGenPass._is_client_native_import(nd: uni.Import) -> bool {
    return import_binds_client_native(nd, self.module.gen.interop_manifest);
}

impl EsastGenPass._generate_na_import_binding(nd: uni.Import) -> None {
    import json;
    contracts: dict[str, dict[str, any]] = {};
    host_imports: dict[str, any] = {};
    assert nd.from_loc is not None;
    resolved_path = nd.from_loc.resolve_relative_path();
    stem = native_wasm_stem(resolved_path);

    if self.client_manifest {
        self.client_manifest.has_client = True;
    }

    bind_local = '__jac_na_bind';
    if bind_local not in self.injected_imports {
        host_module = WASM_HOST_MODULE;
        specifier = self.sync_loc(
            es.ImportSpecifier(
                imported=es.Identifier(name='__na_bind'),
                local=es.Identifier(name=bind_local)
            ),
            jac_node=nd
        );
        source = self.sync_loc(
            es.Literal(value=host_module, raw=f'"{host_module}"'), jac_node=nd
        );
        self.imports.append(
            self.sync_loc(
                es.ImportDeclaration(specifiers=[specifier], source=source), jac_node=nd
            )
        );
        self.injected_imports.add(bind_local);
        self._register_jac_virtual_import(host_module);
    }

    props: list[(es.AssignmentProperty | es.RestElement)] = [];
    for item in nd.items {
        if not isinstance(item, uni.ModuleItem)
            or not isinstance(item.name, uni.Name) {
            continue;
        }
        if self._sv_import_item_is_type(nd, item) {
            continue;
        }
        export_name = item.name.sym_name;
        local_name = item.alias.sym_name if item.alias else export_name;
        binding = self.module.gen.interop_manifest.bindings.get(local_name);
        if binding is None or not binding.native_contract {
            raise ValueError(f"Missing native contract for '{export_name}'");
        }
        js_local = self._emit_import_name(item.alias or item.name);
        if js_local is None {
            continue;
        }
        contracts[export_name] = binding.native_contract;
        host_imports = self.module.gen.interop_manifest.native_host_imports[stem];
        props.append(
            self.sync_loc(
                es.AssignmentProperty(
                    key=es.Identifier(name=export_name),
                    value=es.Identifier(name=js_local),
                    shorthand=(export_name == js_local)
                ),
                jac_node=item
            )
        );
    }
    if not props {
        return;
    }

    bind_payload: dict[str, any] = {"exports": contracts, "imports": host_imports};
    bind_call = self.sync_loc(
        es.CallExpression(
            callee=es.Identifier(name=bind_local),
            arguments=[
                self.sync_loc(es.Literal(value=stem, raw=f'"{stem}"'), jac_node=nd),
                self.sync_loc(es.Literal(value=json.dumps(bind_payload)), jac_node=nd),

            ]
        ),
        jac_node=nd
    );
    self.na_import_stubs.append(
        self.sync_loc(
            es.VariableDeclaration(
                kind='const',
                declarations=[
                    self.sync_loc(
                        es.VariableDeclarator(
                            id=self.sync_loc(
                                es.ObjectPattern(properties=props), jac_node=nd
                            ),
                            init=bind_call
                        ),
                        jac_node=nd
                    )
                ]
            ),
            jac_node=nd
        )
    );
}

impl EsastGenPass._sv_import_item_is_type(
    nd: uni.Import, item: uni.ModuleItem
) -> bool {
    sym = item.name.sym if isinstance(item.name, uni.Name) else None;
    if sym and sym.binding_kind.denotes_type() {
        return True;
    }
    local_name = item.alias.sym_name if item.alias else item.name.value;
    binding = self.module.gen.interop_manifest.bindings.get(local_name);
    return binding is not None and binding.kind == 'type';
}

impl EsastGenPass.exit_sub_tag with uni.SubTag exit {
    tag = here.tag;
    if isinstance(tag, uni.UniNode) and tag.gen.es_ast {
        here.gen.es_ast = tag.gen.es_ast;
    }
}

impl EsastGenPass._import_item_named(
    name: str, near: (uni.UniNode | None) = None
) -> (uni.ModuleItem | None) {
    scopes: list[uni.UniNode] = [];
    at = near;
    while at is not None {
        scopes.append(at);
        at = at.decl_parent;
    }
    (best, best_depth) = (None, len(scopes) + 1);
    for imp in self.module.get_all_sub_nodes(uni.Import) {
        if imp.from_loc is None {
            continue;
        }
        owner = imp.enclosing_decl(uni.Ability) or self.module;
        depth = scopes.index(owner) if owner in scopes else len(scopes);
        for item in imp.items {
            if not isinstance(item, uni.ModuleItem) {
                continue;
            }
            local = item.alias.value if item.alias is not None else item.name.value;
            if local == name and near is None {
                return item;
            }
            if local == name and depth < best_depth {
                (best, best_depth) = (item, depth);
            }
        }
    }
    return best;
}

impl EsastGenPass._finalize_runtime_imports(program: es.Program) -> None {
    if not self.module_import_paths {
        return;
    }
    manifest = self.client_manifest;
    assert manifest is not None;
    value_body = es.Program(
        body=[
            stmt
            for stmt in program.body
            if not isinstance(stmt, es.ImportDeclaration)
        ]
    );

    referenced: set[str] = set();
    pending: list[any] = [value_body];
    while pending {
        value = pending.pop();
        if isinstance(value, es.Identifier) {
            referenced.update(js_identifiers(value.name));
        } elif isinstance(value, es.JsxIdentifier) {
            referenced.update(js_identifiers(value.name));
        } elif isinstance(value, es.RawCode) {
            referenced.update(js_identifiers(value.code));
        } elif isinstance(value, es.Node) {
            for (_field, child) in es.es_children(value).items() {
                pending.append(child);
            }
        } elif isinstance(value, list) {
            for item in value {
                pending.append(item);
            }
        }
    }
    for stmt in program.body {
        if not isinstance(stmt, es.ImportDeclaration) {
            continue;
        }
        source = stmt.source;
        assert source is not None;
        source_path = self.module_import_paths.get(str(source.value));
        if source_path is None {
            continue;
        }
        stmt.specifiers = [
            spec
            for spec in stmt.specifiers
            if spec.local is not None and spec.local.name in referenced
        ];
        names: list[str] = [];
        for spec in stmt.specifiers {
            if isinstance(spec, es.ImportSpecifier) {
                imported = spec.imported;
                assert imported is not None;
                names.append(imported.name);
            } elif isinstance(spec, es.ImportDefaultSpecifier) {
                names.append("default");
            }
        }
        manifest.runtime_imports.setdefault(source_path, []).extend(names);
    }
}
