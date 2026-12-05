"""Explicit runtime dependencies must resolve before source is emitted."""

import from jaclang.dist.publish.runtime_vendor { build_runtime_closure }

test "unresolvable extra seed fails loudly" {
    # This exact module was deleted by #7947; the vendorer used to skip the
    # seed silently and exit 0, leaving a backend that dies on first import.
    with testraises(ValueError) as exc {
        build_runtime_closure(
            [], extra_seeds=["jaclang.data.storage.sqlalchemy_memory"]
        );
    }
    assert "sqlalchemy_memory" in str(exc.value);
}

test "vendored runtime modules compile in the server codespace unless native by policy" {
    import from pathlib { Path }
    import from unittest.mock { patch }
    import jaclang.dist.publish.runtime_vendor as vendor;
    import from jaclang.compiler.driver.program { JacProgram }
    import from jaclang.compiler.frontend.codeinfo {
        is_native_by_location,
        is_shared_runtime_module
    }
    seen: dict[str, str] = {};
    def record(
        pkg_root: Path,
        path: Path,
        prog: JacProgram,
        native: (dict[str, any] | None) = None,
        native_sources: bool = True
    ) -> str {
        seen[str(path)] = prog.options.default_codespace;
        return "";
    }
    with patch.object(vendor, "_compile_runtime_module", side_effect=record) {
        vendor.build_runtime_closure([]);
    }
    assert seen , "the base runtime closure compiles at least one module";
    for (path, space) in seen.items() {
        policy_native = is_native_by_location(path) or is_shared_runtime_module(path);
        expected = "" if policy_native else "server";
        assert space == expected , f"{path}: {space}";
    }
}

test "source products of package-owned modules come from the compiler's own program" {
    import os;
    import zlib;
    import jaclang;
    import from unittest.mock { patch }
    import jaclang.compiler.placement.placement_facts as placement_facts;
    import from jaclang.compiler.driver.compiler { JacCompiler }
    import from jaclang.compiler.driver.jir {
        PRECOMPILE_SENTINEL,
        SEC_PLACEMENT,
        SEC_PYSRC,
        write_precompiled_jir
    }
    import from jaclang.compiler.driver.program { JacProgram }
    import from jaclang.compiler.driver.source_products { python_source, python_text }
    import from jaclang.compiler.frontend.codeinfo { is_compiler_source_path }
    import from jaclang.compiler.placement.placement { PlacementSummary }
    import from jaclang.compiler.placement.placement_export { summary_to_bytes }
    path = os.path.join(
        os.path.dirname(os.path.realpath(str(jaclang.__file__))),
        "runtime",
        "surface.jac"
    );
    program = JacProgram();
    (source, module) = python_source(path, program);
    assert source;
    assert module is not None;
    assert is_compiler_source_path(path);
    assert os.path.realpath(path) not in program.mod.hub , (
        "the caller's program must not analyze the compiler's own module"
    );
    shipped_text = f"origin = '{PRECOMPILE_SENTINEL}{os.sep}surface.jac'\n";
    shipped = write_precompiled_jir(
        None,
        extra_sections={
            SEC_PYSRC: zlib.compress(shipped_text.encode("utf-8")),
            SEC_PLACEMENT: summary_to_bytes(
                PlacementSummary(mod_path=path, decided="server")
            )
        }
    );
    with patch.object(
        JacCompiler,
        "_precompiled_jir_data",
        return_value=(shipped, os.path.dirname(path))
    ) {
        assert python_text(path, JacProgram()) == f"origin = '{path}'\n";
        with patch.object(placement_facts, "_record_at", return_value=None) {
            recorded = placement_facts.module_record(path, JacProgram());
        }
        assert recorded is not None and recorded.decided == "server";
    }
    quoted = os.path.join(os.sep, "home", "o'neil", "jaclang");
    with patch.object(
        JacCompiler, "_precompiled_jir_data", return_value=(shipped, quoted)
    ) {
        assert python_text(path, JacProgram())
            == (f"origin = {os.path.join(quoted, 'surface.jac')!r}\n");
    }
}
