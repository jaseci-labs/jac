"""The one cross-app import rule (#8823).

Every import is classified once by `classify_cross_app_import` over the
workspace's app facts: LOCAL (same app or shared), CLIENT_BRIDGE (client code
reaching server-placed elements), SERVICE_BRIDGE (server/native code reaching
elements owned by another serving app) and NATIVE_BIND (a client-native edge
recorded in the interop manifest). The fixture under fixtures/apps is a five-app
workspace: a web-app entry, a social service entry, a cli app and a
pair of mutually-importing services that close an app cycle.
"""

import from jaclang.compiler.backends.py.codegen_shim { generated_python }
import os;
import re;
import from tests.support { JAC_ROOT }
import jaclang.compiler.frontend.unitree as uni;
import from jaclang.compiler.driver.boundary_classify {
    CrossAppKind,
    classify_cross_app_import,
    import_crosses_apps,
    import_provider_app,
    import_provider_route,
    is_client_boundary_import
}
import from jaclang.compiler.driver.program { JacProgram }
import from jaclang.compiler.frontend.codeinfo {
    InteropBinding,
    InteropContext,
    InteropManifest
}

glob APPS_DIR = os.path.join(JAC_ROOT, "tests", "compiler", "fixtures", "apps");

def fixture(*parts: str) -> str {
    return os.path.join(APPS_DIR, *parts);
}

def compile_fixture(
    path: str, cgen: bool = False, app: str = "", provider: str = ""
) -> tuple[any, ...] {
    prog = JacProgram();
    import from jaclang.compiler.driver.compile_options { CompileOptions }
    if provider {
        prog.compile(provider, options=CompileOptions(no_cgen=not cgen));
    }
    options = CompileOptions(no_cgen=not cgen);
    if app {
        options.target_app = app;
        options.entry_point = fixture(app, "main.jac");
        options.project_root = APPS_DIR;
    }
    mod = prog.compile(path, options=options);
    return (prog, mod);
}

def import_of(mod: uni.Module, stem: str) -> uni.Import {
    for imp in mod.get_all_sub_nodes(uni.Import) {
        if imp.from_loc is not None and imp.from_loc.base_module_name == stem {
            return imp;
        }
    }
    raise AssertionError(f"no import of '{stem}' in {mod.loc.mod_path}");
}

def codes(prog: JacProgram) -> list[str] {
    return [
        e.code.code
        for e in prog.errors_had
        if e.code is not None
    ];
}

test "same-app import is LOCAL" {
    (prog, mod) = compile_fixture(fixture("web", "main.jac"));
    imp = import_of(mod, "helpers");
    assert classify_cross_app_import(imp, None) == CrossAppKind.LOCAL;
    assert not imp.is_service_import;
    assert not import_crosses_apps(imp);
    assert import_provider_app(imp) is None;
}

test "server-context import of another serving app is SERVICE_BRIDGE" {
    (prog, mod) = compile_fixture(fixture("web", "main.jac"));
    imp = import_of(mod, "social_app");
    assert classify_cross_app_import(imp, None) == CrossAppKind.SERVICE_BRIDGE;
    assert imp.is_service_import , (
        "Import.is_service_import is the SERVICE_BRIDGE verdict"
    );
    assert import_provider_app(imp) == "social";
    assert import_provider_route(imp) == "/api/social";
    assert not is_client_boundary_import(imp);
    manifest = mod.gen.interop_manifest;
    assert ("web", "social") in manifest.app_edges , (
        f"consumer->provider edge must be recorded; got {manifest.app_edges}"
    );
    assert manifest.provider_routes.get("social") == "/api/social";
    greet = manifest.bindings.get("greet");
    assert greet is not None and greet.provider_app == "social";
    walker_binding = manifest.bindings.get("Greet");
    assert walker_binding is not None and walker_binding.kind == "walker" , (
        "an exposed (:protect) walker bridges like a :pub one"
    );
    assert "E5106" not in codes(prog) , f"{[str(e) for e in prog.errors_had]}";
    assert "E5104" not in codes(prog);
}

test "bridging to a private element of another app is E5106" {
    cases = [
        ("bad_bridge.jac", "hidden"),
        ("bad_walker_bridge.jac", "Housekeep"),
        ("bad_reexport_bridge.jac", "Sweep")
    ];
    for (consumer, name) in cases {
        (prog, mod) = compile_fixture(fixture("web", consumer));
        found = codes(prog);
        msgs = [
            str(e)
            for e in prog.errors_had
            if e.code is not None and e.code.code == "E5106"
        ];
        assert any(f"'{name}'" in m for m in msgs) , (
            f"{consumer}: expected E5106 naming '{name}', got "
            + str([str(e) for e in prog.errors_had])
        );
        assert "E5082" not in found , (
            f"{consumer}: cross-app dead bindings report E5106, not E5082"
        );
    }
}

test "SERVICE_BRIDGE stubs are typed-async and keyed by the owner app" {
    (prog, mod) = compile_fixture(fixture("web", "main.jac"), cgen=True);
    py = generated_python(mod.gen);
    assert "async def greet(" in py , py;
    assert "await __jac_sv_client.call('social', 'greet'" in py , py;
    for (name, route) in [
        ("greet", "social_app.greet"),
        ("relay", "social_ops.relay")
    ] {
        call = re.search(rf"__jac_sv_client\.call\('social', '{name}'[^\n]*", py);
        assert call and f"route='{route}'" in call.group(0) , (
            f"{name} must call /function/{route}:\n" + py
        );
    }
    assert "__jac_provider_app__ = 'social'" in py , py;
    assert "spawn_walker('social', 'Greet', kwargs, cls)" in py , py;
    assert "def _deferred(cls, **kwargs)" in py , py;
    assert "spawn_deferred('social', 'Greet', kwargs)" in py , py;
    assert "_declare_consumer_provider('web', 'social', '/api/social')" in py , py;
    assert "Greet._deferred(name='z')" in py , (
        "an un-awaited statement-level spawn lowers to deferred delivery; got:\n" + py
    );
    assert "__jac_provider_module__" not in py;
}

test "cli app importing a service walker is a SERVICE_BRIDGE consumer" {
    (prog, mod) = compile_fixture(fixture("cli_app.jac"), cgen=True);
    imp = import_of(mod, "social_app");
    assert classify_cross_app_import(imp, None) == CrossAppKind.SERVICE_BRIDGE;
    assert ("cli", "social") in mod.gen.interop_manifest.app_edges;
    assert "spawn_walker('social', 'Greet'" in generated_python(mod.gen);
    assert "E5106" not in codes(prog) , f"{[str(e) for e in prog.errors_had]}";
}

test "client-context import of server-placed elements is CLIENT_BRIDGE" {
    (prog, mod) = compile_fixture(fixture("web", "panel.jac"), cgen=True, app="web");
    imp = import_of(mod, "social_app");
    assert classify_cross_app_import(imp, None) == CrossAppKind.CLIENT_BRIDGE;
    assert is_client_boundary_import(imp);
    assert not imp.is_service_import;
    js = mod.gen.js;
    assert '__jacCallFunction("social_app.greet"' in js , js;
    assert '"route": "/api/social"' in js or "route: \"/api/social\"" in js , (
        "cross-app client stubs carry the provider route; got:\n" + js
    );
    assert ("web", "social") in mod.gen.interop_manifest.app_edges;
}

test "direct, aliased and re-imported client RPC calls retain the service route" {
    (prog, mod) = compile_fixture(
        fixture("web", "panel.jac"),
        cgen=True,
        app="web",
        provider=fixture("social_app.jac")
    );
    assert not prog.errors_had , str(prog.errors_had);
    js = mod.gen.js;
    calls = re.findall(r'__jacCallFunction\("social_app\.greet",[^\n]+', js);
    assert len(calls) == 4 , js;
    for name in ["relay", "relay_alias"] {
        assert js.count(f"async function {name}(") == 1 , (
            f"'{name}' is re-imported by the social entry from social_ops and "
            "bridges to exactly one stub; got:\n"
            + js
        );
    }
    relayed = re.findall(r'__jacCallFunction\("\w+\.relay",[^\n]+', js);
    fed = [
        c
        for c in relayed
        if '"app": "feed"' in c
    ];
    assert len(fed) == 2
        and js.count('Item.__from_wire(await __jacCallFunction("feed_app.relay"')
            == 2 , js;
    relayed = [
        c
        for c in relayed
        if c not in fed
    ];
    assert len(relayed) >= 2 , js;
    assert 'relay_alias"' not in js , (
        "the entry's alias is a local name; the endpoint is the declared one"
    );
    for call in relayed {
        assert '"name":' in call , (
            "the re-imported def's signature reaches the bridge binding; got: " + call
        );
    }
    calls += relayed;
    for call in calls {
        assert '"app": "social"' in call , call;
        assert '"route": "/api/social"' in call , call;
        assert '"contract":' in call , call;
    }
    assert not re.search(r'__jacCallFunction\("[\w.]*\bhello"', js);
    spawns = re.findall(r'__jacSpawn\("Relay(?:Alias)?",[^\n]+', js);
    assert len(spawns) == 2 , js;
    for call in spawns {
        assert call.startswith('__jacSpawn("Relay",') , (
            "a walker spawn targets the declared walker, not the entry's alias: " + call
        );
        assert '"app": "social"' in call , call;
    }
    assert "class Badge" in js , js;
    assert "const Medal = Badge;" in js , (
        "a type renamed by both the entry and the client binds its declaration: " + js
    );
    social_path = os.path.realpath(fixture("social_app.jac"));
    assert all(
        os.path.realpath(path) != social_path
        for path in mod.gen.client_manifest.runtime_imports
    ) , (
        "bridged names never become runtime imports of the provider entry; got "
        + str(mod.gen.client_manifest.runtime_imports)
    );
    # One client name reused for other server functions in inner scopes (#10756).
    (reuse, reuse_mod) = compile_fixture(
        fixture("web", "name_reuse.jac"),
        cgen=True,
        app="web",
        provider=fixture("social_app.jac")
    );
    assert "E2036" not in codes(reuse) , str(reuse.errors_had);
    for (arg, target) in [
        ("x", "social_ops.relay"),
        ("y", "social_app.greet"),
        ("z", "social_ops.relay")
    ] {
        assert f'__jacCallFunction("{target}", {{"name": "{arg}"}}'
            in reuse_mod.gen.js , (f"{arg} must call {target}:\n" + reuse_mod.gen.js);
    }
}

test "NATIVE_BIND wins for a client import recorded as a client-native edge" {
    (prog, mod) = compile_fixture(fixture("web", "panel.jac"));
    imp = import_of(mod, "social_app");
    from_loc = imp.from_loc;
    if from_loc is None {
        raise AssertionError("import has no from_loc");
    }
    resolved = from_loc.resolve_relative_path();
    manifest = InteropManifest();
    manifest.bindings["greet"] = InteropBinding(
        name="greet",
        source_context=InteropContext.NATIVE,
        callers={InteropContext.CLIENT},
        source_module=resolved
    );
    assert classify_cross_app_import(imp, manifest) == CrossAppKind.NATIVE_BIND;
}

test "app dependency cycle is E5104" {
    (prog, mod) = compile_fixture(fixture("cycle_a.jac"));
    found = codes(prog);
    assert "E5104" in found , (
        f"expected E5104, got {[str(e) for e in prog.errors_had]}"
    );
    msg = [
        str(e)
        for e in prog.errors_had
        if e.code is not None and e.code.code == "E5104"
    ][0];
    assert "cycle_a" in msg and "cycle_b" in msg , msg;
}

test "missing await on a SERVICE_BRIDGE stub is E1042" {
    (prog, mod) = compile_fixture(fixture("web", "no_await.jac"));
    found = codes(prog);
    assert "E1042" in found , (
        f"expected E1042, got {[str(e) for e in prog.errors_had]}"
    );
}

"""Write a notes project (a web app plus `notes/store.jac`) with this jac.toml
and `notes/helper.jac`, and compile the helper."""
def _compile_notes_helper(
    tmp: str, toml: str, helper: str
) -> tuple[JacProgram, uni.Module] {
    import from pathlib { Path }
    import from jaclang.compiler.driver.compile_options { CompileOptions }
    base = Path(tmp);
    (base / "jac.toml").write_text(toml);
    (base / "main.jac").write_text(
        "def:pub app -> JsxElement {\n    return <div>notes</div>;\n}\n"
    );
    (base / "notes").mkdir();
    (base / "notes" / "store.jac").write_text(
        "node Note {\n    has title: str;\n}\n\n"
            + "def:pub list_notes -> list[str] {\n"
            + "    return [n.title for n in [root --> [?:Note]]];\n}\n"
    );
    (base / "notes" / "helper.jac").write_text(helper);
    prog = JacProgram();
    mod = prog.compile(
        str(base / "notes" / "helper.jac"),
        options=CompileOptions(no_cgen=True, skip_native_engine=True)
    );
    return (prog, mod);
}

test "two aliases of one server function are typed by their own import's placement" {
    import tempfile;
    with tempfile.TemporaryDirectory(prefix="jac-alias-bridge-") as tmp {
        (prog, _) = _compile_notes_helper(
            tmp,
            '[project]\nname = "notes"\nkind = "web-app"\nentry-point = "main"\n\n'
                + '[placement.pins]\n"notes.helper.count_notes" = "client"\n',
            "import from .store { list_notes as client_list }\n"
                + "import from .store { list_notes as server_list }\n\n"
                + "def count_notes -> int {\n    return len(client_list());\n}\n\n"
                + "def:pub note_total -> int {\n    return len(server_list());\n}\n"
        );
        lines = sorted(
            [
                e.loc.first_line
                for e in prog.errors_had
                if "Coroutine" in str(e)
            ]
        );
        assert lines == [5] , (
            "only the client alias is an RPC stub; the server alias of the same "
            + f"function returns its value: {[str(e) for e in prog.errors_had]}"
        );
    }
}

test "a cross-app import shared by a client pin and server code stays a service bridge" {
    import tempfile;
    with tempfile.TemporaryDirectory(prefix="jac-shared-bridge-") as tmp {
        (_, mod) = _compile_notes_helper(
            tmp,
            '[project]\nname = "notes"\ndefault-app = "notes"\n\n'
                + '[placement.pins]\n"notes.helper.count_notes" = "client"\n\n'
                + '[apps.notes]\nkind = "web-app"\nentry-point = "main"\n\n'
                + '[apps.store]\nkind = "service"\nentry-point = "notes.store"\n'
                + 'route = "/store"\n',
            "import from .store { list_notes }\n\n"
                + "def count_notes -> None {\n    list_notes();\n}\n\n"
                + "def:pub refresh -> None {\n    list_notes();\n}\n"
        );
        imp = import_of(mod, "store");
        assert import_crosses_apps(imp) , "the fixture must exercise a cross-app import";
        assert str(imp.code_context) == "server" and not imp.codespace_dual , (
            "server code calls the import through its service, so it stays server-placed"
        );
        assert classify_cross_app_import(imp, None) == CrossAppKind.SERVICE_BRIDGE , (
            "the server call must go through the owning service's stub"
        );
    }
}

test "a generator-returning SERVICE_BRIDGE stub is a coroutine until awaited" {
    # The bridge stub is `async def` whatever the provider returns, so a
    # streaming provider is reached as `await narrate(...)`; iterating the
    # un-awaited call is a type error, not a runtime TypeError.
    (prog, mod) = compile_fixture(fixture("web", "stream_no_await.jac"));
    msgs = [str(e) for e in prog.errors_had];
    assert any("Coroutine" in m and "not iterable" in m for m in msgs) , (
        f"iterating an un-awaited bridge stub checked clean: {msgs}"
    );
    (prog, mod) = compile_fixture(fixture("web", "stream_awaited.jac"), cgen=True);
    assert not prog.errors_had , [str(e) for e in prog.errors_had];
    assert "await __jac_sv_client.call('social', 'narrate'"
        in generated_python(mod.gen) , generated_python(mod.gen);
}

test "spawning a bridged walker types as the stub's coroutine, not E1114" {
    # A `cli` app has no server, so its import of a service walker bridges and
    # the stub's constructor is the remote spawn. Codegen lowers
    # `root spawn Stub(...)` to the stub call alone, so the checker types the
    # spawn as that coroutine: awaited it is the walker, un-awaited it is E1042.
    (prog, mod) = compile_fixture(fixture("cli_spawn.jac"), cgen=True);
    found = codes(prog);
    assert "E1114" not in found , f"{[str(e) for e in prog.errors_had]}";
    unawaited = [
        e
        for e in prog.errors_had
        if e.code and e.code.code == "E1042"
    ];
    assert len(unawaited) == 1 and unawaited[0].loc.first_line == 13 , (
        f"{[str(e) for e in prog.errors_had]}"
    );
    assert len(prog.errors_had) == 1 , [str(e) for e in prog.errors_had];
    import re;
    assert re.search(r"(?<![\w.])spawn\(", generated_python(mod.gen)) is None , (
        "the runtime spawn must not wrap a bridged stub:\n" + generated_python(mod.gen)
    );
}

test "a bridged obj imported alone mirrors as a boundary type, not an RPC stub" {
    (prog, mod) = compile_fixture(fixture("web", "only_profile.jac"), cgen=True);
    assert not prog.errors_had , [str(e) for e in prog.errors_had];
    py = generated_python(mod.gen);
    assert "async def Profile" not in py , (
        "a data type must never lower to a coroutine stub; got:\n" + py
    );
    assert "Profile = _jac_boundary_Profile" in py , (
        "the consumer needs a local mirror of the provider's obj; got:\n" + py
    );
    assert any(
        t.name == "Profile" for t in mod.gen.interop_manifest.boundary_types.values()
    );
}

test "a bridged node imported alone is E5108" {
    (prog, mod) = compile_fixture(fixture("web", "only_node.jac"));
    found = codes(prog);
    assert "E5108" in found , (
        f"expected E5108, got {[str(e) for e in prog.errors_had]}"
    );
    msg = [
        str(e)
        for e in prog.errors_had
        if e.code is not None and e.code.code == "E5108"
    ][0];
    assert "Post" in msg and "node" in msg and "social" in msg , msg;
}

test "a provider's import of a shared pure helper is not an app edge" {
    (prog, mod) = compile_fixture(fixture("portal", "main.jac"), cgen=True);
    found = codes(prog);
    assert "E5104" not in found , (
        f"false cycle through a shared helper: {[str(e) for e in prog.errors_had]}"
    );
    import from jaclang.compiler.driver.boundary_classify {
        symbol_linked_source_module
    }
    import from pathlib { Path }
    compiler = prog._get_compiler();
    feed_path = fixture("feed_app.jac");
    feed = JacProgram().parse_source(Path(feed_path).read_text(), feed_path);
    assert feed is not None;
    imp = import_of(feed, "shared_fmt");
    assert symbol_linked_source_module(imp) is None , (
        "a parsed-for-types module has unlinked import bindings; the importer itself"
        + " is not their source module"
    );
    assert import_provider_app(imp) is None , (
        "shared_fmt carries no walker, node or edge: importing it bridges nowhere"
    );
    ui_path = fixture("shared_ui.jac");
    ui = JacProgram().parse_source(Path(ui_path).read_text(), ui_path);
    assert ui is not None;
    assert import_provider_app(import_of(ui, "feed_app")) == "feed" , (
        "the walker import still bridges to its owner when the binding is unlinked"
    );
}

def _client_top_scans(imports: int) -> int {
    import sys;
    import tempfile;
    import from jaclang.compiler.driver.compile_options { CompileOptions }
    scans = [0];
    with tempfile.TemporaryDirectory() as tmp {
        lines: list[str] = [];
        for k in range(imports) {
            with open(os.path.join(tmp, f'm{k}.jac'), 'w') as f {
                f.write(f'def:pub f{k} -> int {{ return {k}; }}\n');
            }
            lines.append(f'import from m{k} {{ f{k} }}\n');
        }
        main = os.path.join(tmp, 'main.jac');
        with open(main, 'w') as f {
            f.write(''.join(lines));
        }
        def tally(frame: any, event: str, arg: any) {
            if event == 'call' and frame.f_code.co_name == 'module_has_client_top' {
                scans[0] += 1;
            }
        }
        sys.setprofile(tally);
        try {
            JacProgram().compile(main, options=CompileOptions(no_cgen=True));
        } finally {
            sys.setprofile(None);
        }
    }
    return scans[0];
}

"""Classifying each import as a client-native edge used to rescan the importing
module's top-level statements, so an entry with many imports was analysed in
time quadratic in its import count. The module is scanned once per pass."""
test "client-native edge checks scan a module once, not once per import" {
    few = _client_top_scans(10);
    many = _client_top_scans(40);
    assert many == few , f"{few} scans for 10 imports, {many} for 40";
}
