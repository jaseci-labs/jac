"""Placement evidence semantics: PERSIST on graph archetypes requires
actual persistence evidence (root access in the defining module), and
imports of jaclang-internal .jac modules pin server.

Without the first rule, every node/edge/walker archetype anchored server
unconditionally and beat explicit client pins, making in-browser OSP
object models unreachable in real projects. Without the second, a def:pub
whose module imports compiler internals was dual-emitted into the client
bundle, where the internal import is a ReferenceError at call time."""

import os;
import shutil;
import tempfile;
import from jaclang.compiler.driver.program { JacProgram }
import from jaclang.compiler.driver.compile_options { CompileOptions }
import from jaclang.compiler.frontend.unitree { Ability, AstAccessNode }

def _proj(files: dict[str, any], pins: str = "") -> str {
    d = tempfile.mkdtemp(prefix="jacplace_");
    toml = "[project]\nname = \"t\"\nentry-point = \"main\"\n";
    if pins != "" {
        toml += "\n[placement.pins]\n" + pins + "\n";
    }
    with open(os.path.join(d, "jac.toml"), "w") as f {
        f.write(toml);
    }
    for (name, content) in files.items() {
        path = os.path.join(d, name);
        os.makedirs(os.path.dirname(path), exist_ok=True);
        with open(path, "w") as f {
            f.write(content);
        }
    }
    return d;
}

test "authenticated endpoints bridge within their app without placement pins" {
    for access in ["protect"] {
        d = _proj(
            {
                "api.jac": "import os;\ndef:"
                    + access
                    + " read_value -> int { return len(os.sep); }\n",
                "main.jac": "import from .api { read_value }\n"
                    + "def:pub app -> JsxElement { return <div>{read_value()}</div>; }\n"
            }
        );
        try {
            prog = JacProgram();
            mod = prog.compile(
                os.path.join(d, "main.jac"), options=CompileOptions(no_ir_cache=True)
            );
            assert not prog.errors_had , [str(e) for e in prog.errors_had];
            assert '__jacCallFunction("api.read_value"' in mod.gen.js , mod.gen.js;
            binding = mod.gen.interop_manifest.bindings["read_value"];
            decl = binding.ast_node;
            assert isinstance(decl, AstAccessNode) and decl.access is not None;
            assert decl.access.tag.value == access;
            provider = JacProgram().compile(
                os.path.join(d, "api.jac"), options=CompileOptions(no_ir_cache=True)
            );
            assert provider.gen.interop_manifest.surface["read_value"].requires_auth();
        } finally {
            shutil.rmtree(d, ignore_errors=True);
        }
    }
}

test "a :priv function is private: client imports do not bridge it" {
    d = _proj(
        {
            "api.jac": "import os;\ndef:priv read_value -> int { return len(os.sep); }\n",
            "main.jac": "import from .api { read_value }\n"
                + "def:pub app -> JsxElement { return <div>{read_value()}</div>; }\n"
        }
    );
    try {
        prog = JacProgram();
        prog.compile(
            os.path.join(d, "main.jac"), options=CompileOptions(no_ir_cache=True)
        );
        found = [
            e.code.code
            for e in prog.errors_had
            if e.code is not None
        ];
        assert "E5082" in found , [str(e) for e in prog.errors_had];
        provider = JacProgram().compile(
            os.path.join(d, "api.jac"), options=CompileOptions(no_ir_cache=True)
        );
        assert not provider.gen.interop_manifest.surface["read_value"].is_served();
        assert provider.gen.interop_manifest.surface["read_value"].exposure
            == "private";
    } finally {
        shutil.rmtree(d, ignore_errors=True);
    }
}

test "private functions remain unavailable across app boundaries" {
    d = _proj(
        {
            "api.jac": "import os;\ndef:priv read_value -> int { return len(os.sep); }\n",
            "main.jac": "import from .api { read_value }\n"
                + "def:pub app -> JsxElement { return <div>{read_value()}</div>; }\n"
        }
    );
    try {
        with open(os.path.join(d, "jac.toml"), "w") as config {
            config.write(
                '[project]\nname = "private-boundary"\ndefault-app = "web"\n[apps.web]\nkind = "web-app"\nentry-point = "main"\n[apps.api]\nkind = "service"\nentry-point = "api"\n'
            );
        }
        prog = JacProgram();
        mod = prog.compile(
            os.path.join(d, "main.jac"), options=CompileOptions(no_ir_cache=True)
        );
        assert any(
            e.code is not None and e.code.code in ("E5082", "E5106")
            for e in prog.errors_had
        ) , ([str(e) for e in prog.errors_had], mod.gen.js);
    } finally {
        shutil.rmtree(d, ignore_errors=True);
    }
}

test "rootless graph archetypes follow a client pin" {
    d = _proj(
        {
            "model.jac": (
                "node Block {\n    has opcode: str = \"\";\n}\n"
                + "edge NextOf: Block --> Block {}\n"
                + "def make_pair() -> Block {\n"
                + "    a = Block(opcode=\"a\");\n"
                + "    b = Block(opcode=\"b\");\n"
                + "    a +>:NextOf():+> b;\n"
                + "    return a;\n"
                + "}\n"
            )
        },
        pins='"model.*" = "client"'
    );
    try {
        prog = JacProgram();
        mod = prog.compile(os.path.join(d, "model.jac"));
        js = mod.gen.js;
        assert "class Block" in js , f"rootless pinned archetype missing from client bundle: {js[0:400]}";
        msgs = " ".join([str(e) for e in prog.errors_had]);
        assert "E5082" not in msgs and "no client-side presence" not in msgs , msgs;
    } finally {
        shutil.rmtree(d, ignore_errors=True);
    }
}

test "root-using archetypes keep the server anchor" {
    d = _proj(
        {
            "store.jac": (
                "node Doc {\n    has label: str = \"\";\n}\n"
                + "def:pub save_doc() -> None {\n"
                + "    root ++> Doc(label=\"x\");\n"
                + "}\n"
            )
        }
    );
    try {
        prog = JacProgram();
        mod = prog.compile(os.path.join(d, "store.jac"));
        found = "";
        for el in mod.body {
            if type(el).__name__ == "Archetype" {
                # `body` elements are typed as the statement union; only the
                # Archetype member carries `code_context`.
                arch: any = el;
                found = str(arch.code_context);
            }
        }
        assert "server" in found , f"persisted archetype should anchor server, got {found}";
    } finally {
        shutil.rmtree(d, ignore_errors=True);
    }
}

test "jaclang-internal imports pin the importing element server" {
    d = _proj(
        {
            "bridge.jac": (
                "import from jaclang.cli.console { console }\n"
                + "def:pub check_src(src: str) -> str {\n"
                + "    console.print(src);\n"
                + "    return src;\n"
                + "}\n"
            ),
            "main.jac": (
                "import from .bridge { check_src }\n"
                + "def:pub app -> JsxElement {\n"
                + "    <button onClick={lambda { check_src(\"x\"); }}>go</button>;\n"
                + "}\n"
            )
        }
    );
    try {
        prog = JacProgram();
        mod = prog.compile(os.path.join(d, "main.jac"));
        js = mod.gen.js;
        assert 'from "./bridge.js"' not in js , f"jaclang-importing module dual-emitted into the client bundle: {js[0:400]}";
    } finally {
        shutil.rmtree(d, ignore_errors=True);
    }
}

test "unpinned rootless archetypes pull into client closures" {
    d = _proj(
        {
            "model.jac": (
                "node Block {\n    has opcode: str = \"\";\n}\n"
                + "def make_block(op: str) -> Block {\n"
                + "    return Block(opcode=op);\n"
                + "}\n"
            ),
            "main.jac": (
                "import from .model { Block, make_block }\n"
                + "def:pub app -> JsxElement {\n"
                + "    has items: list[any] = [];\n"
                + "    <button onClick={lambda { items = items + [make_block(\"x\")]; }}>\n"
                + "        add\n"
                + "    </button>;\n"
                + "}\n"
            )
        }
    );
    try {
        prog = JacProgram();
        mod = prog.compile(os.path.join(d, "main.jac"));
        msgs = " ".join([str(e) for e in prog.errors_had]);
        assert "no client-side presence" not in msgs , f"rootless archetype closure should pull client, got: {msgs[0:500]}";
    } finally {
        shutil.rmtree(d, ignore_errors=True);
    }
}

# Edge disconnect (`a del --> b`) lowers natively now (osp_disconn_between),
# so it no longer blocks native placement; an async ability remains a
# statically-known native-incompatible construct.
test "solver does not propose native for capability-violating modules" {
    d = _proj({"pymod.jac": "async def f -> int {\n    return 1;\n}\n"});
    import from jaclang.compiler.frontend.codeinfo {
        get_effective_default_codespace_override,
        set_effective_default_codespace
    }
    previous = get_effective_default_codespace_override();
    try {
        prog = JacProgram();
        path = os.path.join(d, "pymod.jac");
        mod = prog.compile(
            path,
            options=CompileOptions(default_codespace="native", skip_native_engine=True)
        );
        assert mod.decided_codespace != 'native' , "capability-violating module must not be placed native";
        f_elem = [
            s
            for s in mod.body
            if isinstance(s, Ability)
        ][0];
        assert f_elem.code_context.value == 'server';
        assert not mod.gen.native_undecided , (
            "an async ability closes the module's native preference before typing"
        );
        assert "async ability" in mod.gen.native_closed_why , mod.gen.native_closed_why;
    } finally {
        set_effective_default_codespace(previous);
        shutil.rmtree(d, ignore_errors=True);
    }
}
