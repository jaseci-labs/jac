import from pathlib { Path }
import from tempfile { TemporaryDirectory }
import hashlib;
import shutil;
import from jaclang.compiler.driver.jir {
    SEC_IFACE,
    SEC_DIAG,
    SEC_MTIR,
    read_section_bytes
}
import from jaclang.runtime.semantic { FunctionInfo, info_graph_from_json }
import from jaclang.dist.precompile_bytecode { precompile_unit, write_manifest }

def _package(base_path: Path) -> Path {
    package = base_path / "library";
    package.mkdir(parents=True);
    (package / "__init__.jac").write_text("");
    (package / "jac.toml").write_text(
        '[project]\nname = "library"\n[placement]\ndefault = "server"\n'
    );
    return package;
}

test "precompiled interfaces are independent of the staging directory" {
    with TemporaryDirectory() as directory {
        artifacts: list[bytes] = [];
        for stage in ("first", "second-longer-path") {
            package = _package(Path(directory) / stage);
            nested = package / "nested";
            nested.mkdir();
            (nested / "__init__.jac").write_text("");
            (package / "model.jac").write_text("obj Box { has value: int; }\n");
            source = nested / "api.jac";
            source.write_text(
                "import from ..model { Box }\n"
                    + "def make() -> Box { return Box(42); }\n"
            );
            data = precompile_unit(str(source), str(package), collect=False);
            assert data is not None;
            assert read_section_bytes(data, SEC_IFACE) is not None;
            artifacts.append(data);
        }
        assert artifacts[0] == artifacts[1] , (
            "identical sources produced different sealed interfaces after relocation"
        );
    }
}

test "precompiled placement of a nested module resolves after relocation" {
    import from jaclang.compiler.driver.jir { JirPaths, SEC_PATH_ROOT, SEC_PLACEMENT }
    import from jaclang.compiler.placement.placement_export { summary_from_bytes }
    with TemporaryDirectory() as directory {
        base_path = Path(directory).resolve();
        package = _package(base_path / "build");
        nested = package / "nested";
        nested.mkdir();
        (nested / "__init__.jac").write_text("");
        (package / "model.jac").write_text("obj Box { has value: int; }\n");
        source = nested / "api.jac";
        source.write_text(
            "import from ..model { Box }\n" + "def make() -> Box { return Box(42); }\n"
        );
        data = precompile_unit(str(source), str(package), collect=False);
        assert data is not None;
        placement = read_section_bytes(data, SEC_PLACEMENT);
        assert placement is not None;
        installed = base_path / "installed" / "library";
        paths = JirPaths.from_bytes(
            read_section_bytes(data, SEC_PATH_ROOT), str(installed)
        );
        summary = summary_from_bytes(placement, paths.resolve);
        assert summary is not None;
        assert summary.mod_path == str(installed / "nested" / "api.jac");
    }
}

test "precompiled modules carry their type interface on cold and cached builds" {
    import contextlib;
    import from jaclang.compiler.driver.application { prepare_application }
    import from jaclang.compiler.driver.jir { get_module_cache_path }
    import from jaclang.compiler.driver.program { JacProgram }
    import from jaclang.compiler.frontend.codeinfo { effective_default_codespace }
    import from jaclang.dist.precompile_bytecode { precompile_unit_context }
    import from jaclang.runtime.prepared { forget }
    for served in (False, True) {
        with TemporaryDirectory() as directory {
            package = _package(Path(directory));
            source = package / "api.jac";
            source.write_text(
                "def answer() -> int { return 42; }\n"
                    + "glob llm: any = None;\n"
                    + "def ask(question: str) -> str by llm();\n"
                    + 'sem ask.question = "the question asked";\n'
            );
            with (contextlib.chdir(package) if served else contextlib.nullcontext()) {
                if served {
                    (package / "jac.toml").write_text('[project]\nname = "library"\n');
                    app_main = package / "main.jac";
                    app_main.write_text(
                        "import from api { answer }\n"
                            + "def:pub hello -> int { return answer(); }\n"
                    );
                    prepare_application(str(app_main), JacProgram(), str(package));
                    forget(str(app_main));
                    (package / ".jac" / "serve_manifest.json").write_text("{}");
                    prepared = {
                        str(p) for p in (package / ".jac" / "cache").rglob("api.*.jir")
                    };
                    with precompile_unit_context(
                        str(source), str(package)
                    ) as _program {
                        codespace = effective_default_codespace();
                        looked = str(get_module_cache_path(str(source)));
                    }
                    assert codespace == "server" , (
                        f"a served app's seal compiles under {codespace!r}, its prepare under server"
                    );
                    assert looked in prepared , (
                        f"the seal looks up {looked}; the prepare wrote {sorted(
                            prepared
                        )}"
                    );
                }
                for _attempt in range(2) {
                    data = precompile_unit(str(source), str(package), collect=False);
                    assert data is not None , "precompilation produced no artifact";
                    assert read_section_bytes(data, SEC_IFACE) is not None , (
                        "precompilation discarded the dependency's type interface"
                    );
                    assert read_section_bytes(data, SEC_DIAG) is not None , (
                        "precompilation discarded the interface's analysis diagnostics"
                    );
                    semantic = read_section_bytes(data, SEC_MTIR);
                    assert semantic is not None , (
                        "precompilation discarded the by llm functions' sem strings"
                    );
                    asked = info_graph_from_json(semantic.decode("utf-8"))["api.ask"];
                    assert isinstance(asked, FunctionInfo)
                        and asked.params[0].semstr == "the question asked" , (
                        "precompilation lost the sem of ask.question"
                    );
                }
            }
        }
    }
}

def _record_paths(raw: (bytes | None)) -> set[str] {
    if not raw {
        return set();
    }
    return {
        line.split("\t")[0]
        for line in raw.decode("utf-8").split("\n")
        if line.strip()
    };
}

test "skipping analysis changes no precompiled product, only analysis dependency records" {
    import from jaclang.compiler.driver.jir {
        HEADER_SIZE,
        SECTIONS_MAGIC,
        SEC_CTDEPS,
        SEC_DEPS,
        read_sections
    }
    with TemporaryDirectory() as directory {
        sections: dict[bool, dict[int, bytes]] = {};
        for skipped in (False, True) {
            package = _package(Path(directory) / ("skip" if skipped else "analyze"));
            (package / "model.jac").write_text("obj Box { has value: int; }\n");
            source = package / "api.jac";
            source.write_text(
                "import from .model { Box }\n"
                    + "def make() -> Box { return Box(42); }\n"
            );
            data = precompile_unit(
                str(source), str(package), collect=False, skip_analysis=skipped
            );
            assert data is not None;
            start = data.find(SECTIONS_MAGIC, HEADER_SIZE);
            assert start >= 0;
            sections[skipped] = read_sections(data, start + len(SECTIONS_MAGIC));
        }
        records = {SEC_CTDEPS, SEC_DEPS};
        for key in set(sections[False]) | set(sections[True]) {
            if key not in records {
                assert sections[False].get(key) == sections[True].get(key) , (
                    f"the analysis schedule changed precompiled section {key}"
                );
            }
        }
        for key in records {
            analyzed = _record_paths(sections[False].get(key));
            skipped_paths = _record_paths(sections[True].get(key));
            assert skipped_paths <= analyzed , (
                f"skipping analysis recorded dependencies {skipped_paths - analyzed} "
                + f"in section {key} that analysis did not"
            );
        }
    }
}

"""LLVM keeps process-wide tables (metadata kinds, for one) that grow with
whatever was compiled, and a module's bitcode carries them. A unit written
from the shared context therefore differed, byte for byte, from the same unit
written in a process that had compiled something else first, with identical
IR. Every unit is written from a context of its own."""
test "a unit's native bitcode does not depend on what the process compiled before" {
    import from jaclang.compiler.driver.jir {
        HEADER_SIZE,
        SECTIONS_MAGIC,
        SEC_NBITCODE,
        read_sections
    }
    import from jaclang.compiler.driver.program { JacProgram }
    earlier = JacProgram();
    earlier.compile(
        file_path="bitcode_context_probe.jac",
        use_str=(
            "import os;\n"
            + "glob xs: list[int] = [len(os.getcwd())];\n"
            + "def f(a: dict[str, int]) -> str { return str(sorted(a.items())); }\n"
        )
    );
    assert not earlier.errors_had , [e.pretty_print() for e in earlier.errors_had];
    with TemporaryDirectory() as directory {
        written: dict[bool, (bytes | None)] = {};
        for skipped in (False, True) {
            package = _package(Path(directory) / ("skip" if skipped else "analyze"));
            (package / "model.jac").write_text("obj Box { has value: int; }\n");
            source = package / "api.jac";
            source.write_text(
                "import from .model { Box }\n"
                    + "def make() -> Box { return Box(42); }\n"
            );
            data = precompile_unit(
                str(source), str(package), collect=False, skip_analysis=skipped
            );
            assert data is not None;
            start = data.find(SECTIONS_MAGIC, HEADER_SIZE);
            assert start >= 0;
            written[skipped] = read_sections(data, start + len(SECTIONS_MAGIC)).get(
                SEC_NBITCODE
            );
        }
        assert written[False] is not None , "the unit was not placed native";
        assert written[False] == written[True] , (
            "the same unit was written as different bitcode"
        );
    }
}

test "a unit that skips analysis is not gated by analysis diagnostics" {
    with TemporaryDirectory() as directory {
        results: dict[bool, (bytes | None)] = {};
        for skipped in (False, True) {
            package = _package(Path(directory) / ("skip" if skipped else "analyze"));
            source = package / "api.jac";
            source.write_text("def answer() -> int { return 'forty-two'; }\n");
            results[skipped] = precompile_unit(
                str(source), str(package), collect=False, skip_analysis=skipped
            );
        }
        assert results[False] is None , "the analyzed unit ignored its type error";
        assert results[True] is not None , "the unanalyzed unit was blocked";
    }
}

test "only the running toolchain package precompiles without analysis" {
    import from jaclang.compiler.frontend.codeinfo { jaclang_pkg_root }
    import from jaclang.dist.precompile_bytecode { is_toolchain_package }
    assert is_toolchain_package(jaclang_pkg_root());
    with TemporaryDirectory() as directory {
        assert not is_toolchain_package(str(_package(Path(directory))));
    }
}

test "an installed precompiled interface resolves paths without rebuilding its source" {
    import from jaclang.jac0core { sealed }
    import from jaclang.compiler.driver.program { JacProgram }
    import from jaclang.compiler.types.types { FunctionType, ClassType }
    with TemporaryDirectory() as directory {
        base_path = Path(directory).resolve();
        package = _package(base_path / "build");
        source = package / "api.jac";
        (package / "model.jac").write_text("obj Box { has value: int; }\n");
        source.write_text(
            "import from .model { Box }\n" + "def make() -> Box { return Box(42); }\n"
        );
        pre = package / "_precompiled";
        out = pre / sealed.python_tag();
        out.mkdir(parents=True);
        modules: dict[str, dict[str, any]] = {};
        for name in ("model", "api") {
            data = precompile_unit(
                str(package / (name + ".jac")), str(package), collect=False
            );
            assert data is not None;
            (out / (name + ".jir")).write_bytes(data);
            modules[name + ".jac"] = {
                "module": "library." + name,
                "jir": name + ".jir",
                "package": False,
                "sha256": hashlib.sha256(data).hexdigest()
            };
        }
        write_manifest(pre, "library", sealed.python_tag(), modules);
        installed = base_path / "installed" / "library";
        installed.parent.mkdir();
        shutil.move(str(package), str(installed));
        image = sealed.register_image(installed / "_precompiled");
        assert image is not None;
        try {
            program = JacProgram();
            registry = program.iface_registry();
            path = str(installed / "api.jac");
            iface_entry = registry.ensure(path, compile_on_miss=False);
            assert iface_entry is not None , "the installed interface could not be validated";
            module = registry._materialize(iface_entry);
            assert module is not None and module.stub_only;
            assert module.loc.mod_path == path;
            assert not program.analysis.pass_runs , "installation rebuilt the dependency";
            evaluator = program.get_type_evaluator();
            function = evaluator.get_type_of_symbol(module.lookup("make"));
            assert isinstance(function, FunctionType);
            assert module.lookup("make").decl.loc.mod_path == path;
            box = evaluator.get_type_of_symbol(module.lookup("Box"));
            assert isinstance(box, ClassType);
            identity = box.shared.canonical_key();
            assert identity is not None and identity[0] == str(installed / "model.jac");
            returned = function.return_type;
            assert isinstance(returned, ClassType);
            assert returned.shared.same_class(box.shared);
            program.compile(path, options=program.options.for_symbols(need_tree=True));
            reloaded = JacProgram().iface_registry();
            cached = reloaded.ensure(path, compile_on_miss=False);
            assert cached is not None , "local persistence lost the installed interface";
            assert reloaded._materialize(cached).loc.mod_path == path , (
                "persisting a reused interface lost its relocation metadata"
            );
            code = program._get_compiler().get_bytecode(path, program);
            assert code is not None and code.co_filename == path;
            import from jaclang.compiler.placement.placement { summary_store }
            assert summary_store(program)[path].mod_path == path;
        } finally {
            sealed._images.remove(image);
        }
    }
}

test "relocation changes path fields without rewriting diagnostic messages" {
    import json;
    import from jaclang.compiler.driver.jir { JirPaths }
    import from jaclang.compiler.driver.program { JacProgram }
    import from jaclang.compiler.driver.ifacecache { DIAG_SCHEMA }
    paths = JirPaths(roots=["/build/library"], base_dir="/installed/library");
    original = "/build/library/api.jac";
    raw = json.dumps(
        {
            "schema": DIAG_SCHEMA,
            "profiles": {
                "profile": {
                    "errors": [],
                    "warnings": [
                        {
                            "msg": original,
                            "span": [original, 1, 1, 0, 1],
                            "related": [["declared here", [original, 2, 2, 0, 1]]]
                        }
                    ]
                }
            }
        }
    ).encode();
    profiles = JacProgram().iface_registry()._profiles_of(raw, paths.resolve);
    assert profiles is not None;
    warning = profiles["profile"]["warnings"][0];
    assert warning["msg"] == original;
    assert warning["span"][0] == "/installed/library/api.jac";
    assert warning["related"][0][1][0] == "/installed/library/api.jac";
    assert paths.resolve("/build/library_extra/api.jac")
        == "/build/library_extra/api.jac";
    local = JirPaths.from_bytes(paths.to_bytes());
    assert local.resolve(original) == "/installed/library/api.jac";
    relocated = JirPaths.from_bytes(local.to_bytes(), "/second/library");
    assert relocated.resolve(original) == "/second/library/api.jac";
    assert relocated.resolve("/installed/library/api.jac") == "/second/library/api.jac";
    import os;
    if os.sep == "/" {
        # A POSIX filename may contain a literal backslash.
        assert paths.resolve("/build/library/file\\name.jac")
            == "/installed/library/file\\name.jac";
        windows = JirPaths(roots=["C:\\build\\library"], base_dir="/installed/library");
        assert windows.resolve("C:\\build\\library\\api.jac")
            == "/installed/library/api.jac";
    }
}

test "freezing bootstrap bytecode initializes and preserves its interface" {
    import os;
    import subprocess;
    import sys;
    # Finalization is a fresh process. A selfhost symbol-only compile does not
    # initialize the interface codec implicitly, unlike an application compile.
    script = """
from jaclang.jac0core.artifact_registry import begin
begin(['stubcat'])
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch
from jaclang.dist.precompile_bytecode import seal_bootstrap, _unit_program
from jaclang.compiler.driver.compiler import JacCompiler
from jaclang.compiler.driver.program import JacProgram
from jaclang.compiler.driver.selfhost import SelfHostCache
from jaclang.compiler.driver.jir import SEC_IFACE, read_section_bytes
from jaclang.jac0core import sealed
with TemporaryDirectory() as directory:
    package = Path(directory) / 'jaclang'
    driver = package / 'compiler' / 'driver'
    driver.mkdir(parents=True)
    (package / '__init__.jac').write_text('')
    source = driver / 'example.jac'
    source.write_text('def answer() -> int { return 42; }\\n')
    program = JacProgram()
    program._compiler = JacCompiler(_selfhost=SelfHostCache(
        _program=program, _jaclang_root=str(package)))
    _unit_program.append(program)
    out = package / '_precompiled' / sealed.python_tag()
    with patch('jaclang.bootstrap_manifest.seed_abs_entries',
               return_value=([], [str(source)])):
        assert seal_bootstrap(package, out, False) == 0
    data = (out / 'compiler' / 'driver' / 'example.jir').read_bytes()
    assert read_section_bytes(data, SEC_IFACE) is not None, (
        'fresh bootstrap sealing lost the dependency interface')
""";
    result = subprocess.run(
        [sys.executable, "-c", script], capture_output=True, text=True, timeout=600
    );
    assert result.returncode == 0 , result.stdout + result.stderr;
}

test "selfhost sealing resolves conditional stub classes before application analysis" {
    import os;
    import from unittest.mock { patch }
    import from jaclang.compiler.driver.compiler { JacCompiler }
    import from jaclang.compiler.driver.program { JacProgram }
    import from jaclang.compiler.driver.selfhost { SelfHostCache }
    import from jaclang.compiler.types.stubcat.locate { jaclang_pkg_dir }
    import from jaclang.compiler.types.stubcat.writer { module_of }
    import jaclang.dist.precompile_bytecode as precompile;
    import jaclang.jac0core.stubcat_hook as hook;
    package = jaclang_pkg_dir();
    compiler = JacCompiler();
    internal = JacProgram();
    internal._compiler = compiler;
    compiler._selfhost = SelfHostCache(_program=internal);
    source = os.path.join(package, "compiler", "driver", "compile_options.jac");
    stub = os.path.join(package, "vendor", "typeshed", "stdlib", "types.pyi");
    # A fresh finalizer has no active catalog. Symbol-only selfhost work
    # must prepare its own stub authority before resolving interface xrefs.
    with patch.object(precompile, "_unit_program", [internal]), patch.object(
        hook, "active", return_value=None
    ) {
        with precompile.precompile_unit_context(
            source, package, collect=False
        ) as program {
            shared = program.iface_registry().resolve_shared(
                stub, "NoneType", "NoneType"
            );
            assert shared is not None , "sealing could not resolve a version-guarded stub class";
            assert module_of(shared.symbol_table) is not None , (
                "sealing created an orphan class instead of a reusable interface reference"
            );
        }
    }
}
