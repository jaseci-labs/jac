impl python_source(path: str, program: JacProgram) -> tuple[str, Module | None] {
    if Path(path).suffix == '.py' {
        return (Path(path).read_text(encoding='utf-8'), None);
    }
    actual = program._get_compiler().product_program(path, program);
    options = copy.copy(actual.options);
    options.need_full_ast = True;
    options.no_cgen = False;
    options.symtab_ir_only = False;
    before = len(actual.errors_had);
    module = actual.compile(file_path=path, options=options);
    if len(actual.errors_had) > before {
        raise RuntimeError(
            '\n'.join(error.pretty_print() for error in actual.errors_had[before:])
        );
    }
    if module is None or not module.gen.py_ast {
        import from jaclang.compiler.driver.source_failures {
            module_scoped_failure_details,
            bootstrap_tier_failure_details
        }
        details = module_scoped_failure_details(path, actual)
            or bootstrap_tier_failure_details(path);
        if details {
            raise RuntimeError(details);
        }
        raise RuntimeError(f'No Python source product for {path}');
    }
    import from jaclang.compiler.backends.py.codegen_shim { generated_python }
    return (generated_python(module.gen), module);
}

impl python_text(path: str, program: JacProgram) -> str {
    import os;
    if Path(path).suffix == '.py' {
        return Path(path).read_text(encoding='utf-8');
    }
    real = os.path.realpath(path);
    compiler = program._get_compiler();
    shipped = compiler._precompiled_jir_data(real);
    if shipped is not None {
        bundled = read_section_bytes(shipped[0], SEC_PYSRC);
        if bundled is not None {
            base = shipped[1];
            marker = f"{PRECOMPILE_SENTINEL}{os.sep}";
            rebased = re.sub(
                "'" + re.escape(marker) + r"([^'\\]*)'",
                lambda (found: re.Match) -> str { repr(
                    f"{base}{os.sep}{found.group(1)}"
                ) },
                zlib.decompress(bundled).decode('utf-8')
            );
            if marker not in rebased {
                return rebased;
            }
        }
    }
    scope = owner_scope_options(compiler.product_program(path, program));
    with cache_scope(scope) {
        cache_path = get_module_cache_path(real);
        if is_module_cache_valid(real, cache_path) {
            cached = read_section_bytes(read_jir(cache_path), SEC_PYSRC);
            if cached is not None {
                return cached.decode('utf-8');
            }
        }
    }
    text = python_source(path, program)[0];
    with cache_scope(scope) {
        if is_module_cache_valid(real, get_module_cache_path(real)) {
            write_module_cache(
                real, None, extra_sections={SEC_PYSRC: text.encode('utf-8')}
            );
        }
    }
    return text;
}
