"""Tests for typed object passing across SV/CL codespace boundaries.

Validates that the compiler correctly handles typed objects crossing
the server/client boundary in all four data flows:
  1. SV -> CL function returns (typed objects returned to client)
  2. CL -> SV function args (typed objects sent as arguments)
  3. SV -> CL walker reports (typed nodes/objects in reports)
  4. CL -> SV walker fields (typed objects as walker has fields)

Each fixture is compiled once and its generated JavaScript is checked
against a table of snippets it must contain.
"""

import from jaclang.compiler.backends.py.codegen_shim { generated_python }
import os;
import unittest;
import tempfile;
import from tests.support { JAC_ROOT }
import from tempfile { NamedTemporaryFile, TemporaryDirectory }
import jaclang;
import from jaclang.compiler.driver.program { JacProgram }
import from jaclang.compiler.frontend.codeinfo { endpoint_key }

glob FIXTURE_DIR = os.path.join(
         JAC_ROOT, "tests", "compiler", "backends", "es", "fixtures"
     ),
     _test_tmp_dir: str = tempfile.mkdtemp(prefix="jac_test_typed_interop_");

def compile_fixture(name: str, prog: JacProgram | None = None) -> any {
    fixture = os.path.join(FIXTURE_DIR, name);
    if prog is None {
        prog = JacProgram();
    }
    return prog.compile(fixture);
}

def compile_inline(code: str, prog: JacProgram | None = None) -> any {
    with NamedTemporaryFile(
        mode="w", suffix=".jac", delete=False, dir=_test_tmp_dir
    ) as f {
        f.write(code);
        f.flush();
        if prog is None {
            prog = JacProgram();
        }
        mod = prog.compile(f.name);
        os.unlink(f.name);
        return mod;
    }
}

"""The snippets of `want` missing from each fixture's generated JavaScript,
as {fixture: [snippet, ...]}. Empty output counts as missing "", and a
fixture that fails to compile is reported as its error, not raised, so the
other rows are still checked."""
def missing_js(want: dict[str, list[str]]) -> dict[str, list[str]] {
    missing: dict[str, list[str]] = {};
    for (fixture, snippets) in want.items() {
        try {
            js = compile_fixture(fixture).gen.js;
        } except Exception as e {
            missing[fixture] = [f"compile failed: {type(e).__name__}"];
            continue;
        }
        gone = [
            s
            for s in snippets
            if s not in js
        ];
        if not js.strip() {
            gone.append("");
        }
        if gone {
            missing[fixture] = gone;
        }
    }
    return missing;
}

test "every fixture compiles to JS with its RPC stubs and wire code" {
    # __jacCallFunction / __jacSpawn: the RPC stub for a function / walker.
    # __from_wire hydrates a server value on the client; __to_wire sends one back.
    want = {
        "typed_return_obj.jac": [
            "__jacCallFunction",
            "class Todo",
            "Todo.__from_wire(",  # the create_todo call site is wrapped
            "Todo.__from_wire(x)",  # get_todos: list[Todo] maps each element
            ".map(",
            '"__type__": "Todo"'  # __to_wire tags the type for the server
        ],
        "typed_return_obj_client.jac": ["__jacCallFunction"],
        "typed_return_nested.jac": [
            "__jacCallFunction",
            "class Person",
            "class Address",
            "Person.__from_wire(",
            "Address.__from_wire(d.address)",  # inner type hydrated inside outer
            "this.address ? this.address.__to_wire()"
        ],
        "typed_return_enum.jac": [
            "__jacCallFunction",
            "Priority",
            "Status",
            "Object.freeze"
        ],
        "typed_optional_union.jac": [
            "__jacCallFunction",
            "class UserProfile",
            "class ErrorResponse",
            "__from_wire"
        ],
        "typed_collection_return.jac": [
            "__jacCallFunction",
            "class Metric",
            "class Dashboard",
            "Metric.__from_wire(x)"  # a list[Metric] field maps each element
        ],
        "typed_dict_return.jac": [
            "Metric.__from_wire(",
            "Object.entries("  # dict[str, Metric] values are hydrated
        ],
        "typed_args_obj.jac": ["__jacCallFunction", "__to_wire"],
        "typed_bidirectional.jac": [
            "__jacCallFunction",
            "class CartItem",
            "class ShippingInfo",
            "class OrderSummary",
            "__to_wire",
            "__from_wire"
        ],
        "typed_bidirectional_client.jac": ["__jacCallFunction"],
        "typed_walker_spawn.jac": ["__jacSpawn", "class Project", "__from_wire"],
        "typed_walker_fields.jac": ["__jacSpawn", "__to_wire"],
        "typed_graph_return.jac": [
            "__jacSpawn",
            "class Department",
            "class Employee",
            "__from_wire"
        ],
        # non-typed fixtures still compile
        "separated_client.jac": ["__jacSpawn"],
        "separated_defpub_client.jac": ["__jacCallFunction"],
        "mixed_cl_default.jac": [],
        "mixed_sv_default.jac": []
    };
    missing = missing_js(want);
    assert not missing , missing;
}

test "the interop manifest records each boundary function's types" {
    want = {
        "typed_return_obj.jac": {
            "get_todos": ("list[Todo]", []),
            "create_todo": ("Todo", ["str"])
        },
        "typed_return_nested.jac": {"get_person": ("Person", ["str"])},
        "typed_bidirectional.jac": {
            "place_order": ("OrderSummary", ["list[CartItem]", "ShippingInfo"])
        },
        "typed_dict_return.jac": {"get_metrics_map": ("dict[str, Metric]", [])}
    };
    got = {
        fixture: {
            b.name: (b.ret_type, list(b.param_types))
            for b in compile_fixture(
                fixture
            ).gen.interop_manifest.server_exports_to_client
        } for fixture in want
    };
    assert got == want , {
        fx: (got[fx], want[fx])
        for fx in want
        if got[fx] != want[fx]
    };
    # nested types are collected transitively: Person carries Address
    mod = compile_fixture("typed_return_nested.jac");
    bt = mod.gen.interop_manifest.boundary_types_for(mod.loc.mod_path);
    assert sorted(bt.keys()) == ["Address", "Person"] , sorted(bt.keys());
    assert list(bt["Person"].nested_types) == ["Address"] , bt["Person"].nested_types;
    assert "app" in compile_fixture("typed_return_obj.jac").gen.client_manifest.exports;
}

# A *relative* `sv import from .provider` must lower to the same HTTP client
# stubs an absolute import does, instead of falling through to a plain Python
# `from .provider import ...` (#6507). The bug was a module-name key mismatch:
# BoundaryAnalysisPass keyed the binding on the dotted name (`.sv_relative_provider`)
# while PyastGen looked it up bare (`sv_relative_provider`), so no stub was
# generated and the consumer module failed to import — silently dropping every
# one of its own endpoints.
test "sv-to-sv: relative sv import generates HTTP stubs (#6507)" {
    py = generated_python(compile_fixture("sv_relative_consumer.jac").gen);
    # The provider must NOT be a plain Python import (that is the broken
    # fallthrough that crashes the module at load time).
    assert "from .sv_relative_provider import" not in py , (
        "relative sv import must not lower to a plain Python import"
    );
    # It must instead emit the sv-to-sv client machinery, keyed on the BARE
    # module name (no leading dot) so the runtime can resolve the provider.
    assert "import sv_client as __jac_sv_client" in py;
    assert (
        "_declare_consumer_provider('sv_relative_consumer', 'sv_relative_provider', '/sv-relative')"
        in py
    );
    assert "'.sv_relative_provider'" not in py , (
        "stubs must key the provider on the bare module name, not the dotted form"
    );
    # def-stub, walker-stub, and boundary-type-stub forms all route remotely.
    assert "__jac_sv_client.call('sv_relative_provider', 'analyze'" in py;
    assert "spawn_walker('sv_relative_provider', 'Analyze'" in py;
    # The module's own endpoints survive: the consumer compiles to importable
    # Python (the plain-import crash is gone).
    py_mod = compile_fixture("sv_relative_consumer.jac").gen.py_ast[0];
    compiled = compile(py_mod, filename="<sv_relative_consumer>", mode="exec");
    assert compiled is not None;
}

# A sv->sv function whose declared return type is an archetype must rehydrate
# that return value into a typed instance, even when the provider module is not
# in the consumer's program hub at codegen time (the per-service compile that
# `jac run --serve` does). The consumer's own symtab carries a `sv import` binding for
# the type name; boundary-type collection used to accept that non-type binding,
# short-circuit the provider AST-walk, and leave the type uncollected — so the
# return arrived as a raw `_jac_type` dict and the imported type degraded into a
# bogus callable stub (#6710).
test "sv-to-sv: typed archetype return is rehydrated, not a raw dict (#6710)" {
    py = generated_python(compile_fixture("sv_relative_consumer.jac").gen);
    # The function stub must wrap the remote call in the return type's
    # `_from_wire`, not hand the wire dict straight back.
    assert (
        "_jac_boundary_AnalyticsReport._from_wire(await __jac_sv_client.call('sv_relative_provider', "
        "'analyze'"
    )
        in py , "sv->sv typed return must be rehydrated via <RetType>._from_wire(...)";
    assert "async def analyze(" in py , "sv->sv function stubs are typed-async";
    # The imported archetype must lower to a boundary stub *class* (carrying
    # `_from_wire`), never a function stub that would RPC the type name itself.
    assert "AnalyticsReport = _jac_boundary_AnalyticsReport" in py , (
        "an sv-imported archetype must become a boundary stub class"
    );
    assert "def AnalyticsReport(" not in py , (
        "an sv-imported archetype must not degrade into a callable function stub"
    );
}

# A `.jac` that `sv import`s a function AND the obj type it returns must not
# emit an `async function <Type>()` RPC stub for the type. The type already
# lowers to a wire `class <Type>`, so a second `<Type>` declaration collides at
# bundle time with `The symbol "<Type>" has already been declared` (#6795 -- the
# cl->sv analog of the Python-path #6710 fix). Only the function gets a stub.
test "cl->sv: sv-imported type does not become a callable stub (#6795)" {
    js = compile_fixture("svc_kwargs/sv_import_type_client.jac").gen.js;
    assert "async function Todo(" not in js , (
        "an sv-imported type must not degrade into a callable RPC function stub"
    );
    assert "async function list_todos(" in js , (
        "the sv-imported function must still get its RPC stub"
    );
    assert "__jacCallFunction" in js;
}

# Inline cl block with def:pub produces __jacCallFunction
test "inline cl block with defpub generates stubs" {
    code = '"""Test."""\n\nimport os;\n\ndef:pub get_data(name: str) -> dict[any, any] {\n    return {"message": "Hello " + name + os.sep};\n}\n\nasync def:pub app() -> Any {\n    data = await get_data("World");\n    return <div>{data}</div>;\n}\n';
    mod = compile_inline(code);
    js = mod.gen.js;
    assert "__jacCallFunction" in js;
    assert '"get_data"' in js or "'get_data'" in js;
}

# Endpoint effects correctly classify readers and writers
test "endpoint effects classify readers and writers" {
    code = '"""Test."""\n\nnode Item { has name: str; }\n\nwalker read_items {\n    can visit_root with Root entry { report [-->]; }\n}\n\nwalker add_item {\n    has name: str;\n    can do_add with Root entry { here ++> Item(name=self.name); }\n}\n\ndef:pub get_count() -> int { return 0; }\n\ndef:pub delete_all() -> None { items = []; del items; }\n\nasync def:pub app() -> Any {\n    root spawn read_items();\n    root spawn add_item(name="x");\n    c = await get_count();\n    await delete_all();\n    return <div>{c}</div>;\n}\n';
    mod = compile_inline(code);
    effects = mod.gen.client_manifest.endpoint_effects;
    assert endpoint_key(mod, "walker", "read_items") in effects;
    assert not effects[endpoint_key(mod, "walker", "read_items")]["writes"];
    assert endpoint_key(mod, "walker", "add_item") in effects;
    assert effects[endpoint_key(mod, "walker", "add_item")]["writes"];
    assert endpoint_key(mod, "func", "get_count") in effects;
    assert not effects[endpoint_key(mod, "func", "get_count")]["writes"];
    assert endpoint_key(mod, "func", "delete_all") in effects;
    assert effects[endpoint_key(mod, "func", "delete_all")]["writes"];
}
