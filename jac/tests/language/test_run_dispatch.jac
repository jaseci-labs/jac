"""Tests for kind-aware `jac run` dispatch.

`jac run` with no explicit file resolves the app (the implicit single app of a
plain jac.toml here), its kind (explicit `[project] kind` or inferred from the
entry-point codespace) and dispatches to execute / serve. A build-only kind is
refused with the `jac build` line that makes it: run never builds. These tests
cover the planner (`plan_app_run`) for every kind, kind inference
(`resolve_app_kind`), entry-point resolution, error paths, and real execution
of the two cheap runnable kinds (cli, cli-native)."""

import from tests.support { jac_command }

import io;
import os;
import sys;
import shutil;
import tempfile;
import from pathlib { Path }
import from jaclang.cli.commands { execution }
import from jaclang.project.config { JacConfig, set_config }
import from jaclang.project.apps { AppConfig }
import from jaclang.project.kinds {
    plan_app_run,
    plan_workspace,
    resolve_app_kind,
    resolve_entry,
    RunPlan,
    KIND_SPECS,
    VALID_KINDS
}
import from jaclang.project.app_kinds { is_valid_kind, kind_entry, kind_spec }

glob _tmp_dirs: list[str] = [];

"""Create a throwaway project dir with a jac.toml and (optionally) an entry file,
which may sit in a subdirectory."""
def _mk_project(
    toml_extra: str,
    entry_name: str = "",
    entry_body: str = "with entry { print(\"ok\"); }"
) -> str {
    d = tempfile.mkdtemp(prefix="jackind_");
    _tmp_dirs.append(d);
    with open(os.path.join(d, "jac.toml"), "w") as f {
        f.write("[project]\nname = \"p\"\n" + toml_extra);
    }
    if entry_name {
        Path(d, entry_name).parent.mkdir(parents=True, exist_ok=True);
        Path(d, entry_name).write_text(entry_body);
    }
    return d;
}

"""Build the RunPlan for a freshly-created project (its implicit single app)."""
def _plan(
    toml_extra: str,
    entry_name: str = "",
    entry_body: str = "with entry { print(\"ok\"); }"
) -> RunPlan {
    d = _mk_project(toml_extra, entry_name, entry_body);
    cfg = JacConfig.discover(start_path=Path(d));
    assert cfg is not None , "expected a discovered config";
    plan = plan_app_run(cfg, d, cfg.resolve_app(""));
    assert plan is not None , "expected a run plan";
    return plan;
}

def _cleanup {
    for d in _tmp_dirs {
        shutil.rmtree(d, ignore_errors=True);
    }
    _tmp_dirs.clear();
}

"""What a plan shows: its kind, action, verb, flags, ui, run and build lines,
entry file, and whether it came from its kind's own spec; or the planning error."""
def _plan_view(toml_extra: str, entry_name: str) -> dict[str, any] {
    d = _mk_project(toml_extra, entry_name);
    cfg = JacConfig.discover(start_path=Path(d));
    assert cfg is not None , "expected a discovered config";
    try {
        p = plan_app_run(cfg, d, cfg.resolve_app(""));
    } except ValueError as e {
        return {"error": str(e)};
    }
    return {
        "kind": p.kind,
        "action": p.action,
        "verb": p.verb,
        "flags": {k: ("<dist>" if k == "output" else p.flags[k]) for k in p.flags},
        "ui": p.spec.ui,
        "run line": p.command_line(),
        "build line": p.build_line(),
        "entry": os.path.basename(p.entry_path),
        "from its spec": p.spec is KIND_SPECS[p.kind]
            and p.spec.name == p.kind
            and p.action == p.spec.action
            and p.verb == p.spec.verb
    };
}

"""Run `jac run` in a fresh project dir and show what came of it: the exit code,
what Python printed, what reached fd 1 (native code prints there), stderr,
whether a dist/ appeared, and whether the compiler context was restored."""
def _run_view(
    toml_extra: str, entry_name: str, entry_body: str, kwargs: dict[str, any]
) -> dict[str, any] {
    import from jaclang.compiler.frontend.codeinfo {
        get_effective_default_codespace_override
    }
    d = _mk_project(toml_extra, entry_name, entry_body);
    previous = get_effective_default_codespace_override();
    (printed, err) = (io.StringIO(), io.StringIO());
    (saved_out, saved_err, saved_cwd) = (sys.stdout, sys.stderr, os.getcwd());
    native = tempfile.TemporaryFile(mode="w+");
    sys.stdout.flush();
    saved_fd = os.dup(1);
    os.dup2(native.fileno(), 1);
    (sys.stdout, sys.stderr) = (printed, err);
    os.chdir(d);
    try {
        rc = execution.run(**kwargs);
    } finally {
        (sys.stdout, sys.stderr) = (saved_out, saved_err);
        os.dup2(saved_fd, 1);
        os.close(saved_fd);
        os.chdir(saved_cwd);
    }
    native.seek(0);
    view = {
        "rc": rc,
        "out": printed.getvalue().strip(),
        "native out": native.read(),
        "err": err.getvalue(),
        "built": os.path.exists(os.path.join(d, "dist")),
        "context restored": get_effective_default_codespace_override() == previous
    };
    native.close();
    return view;
}

"""Where a view differs from what a row wants. A list wants each text inside the
field, a "<field> lacks" list wants none of them, anything else must be equal."""
def _wrong(got: dict[str, any], want: dict[str, any]) -> list[str] {
    wrong: list[str] = [];
    for key in want {
        expected = want[key];
        field = key.removesuffix(" lacks");
        if field not in got {
            wrong.append(f"{key}: missing from {got}");
        } elif key != field {
            wrong.extend(
                [
                    f"{field} has {s!r}"
                    for s in expected
                    if s in got[field]
                ]
            );
        } elif isinstance(expected, list) {
            wrong.extend(
                [
                    f"{field} lacks {s!r}: {got[field]!r}"
                    for s in expected
                    if s not in got[field]
                ]
            );
        } elif got[key] != expected {
            wrong.append(f"{key}: {got[key]!r}, want {expected!r}");
        }
    }
    return wrong;
}

test "each project plans the run its kind asks for" {
    def explicit(kind: str, module: str) -> str {
        return f"kind = \"{kind}\"\n"
            + (f"entry-point = \"{module}\"\n" if module else "");
    }
    run_lines = {"run line": "jac run main.jac", "build line": "jac build"};
    rows = [
        (
            explicit("cli", "main"),
            "main.jac",
            {
                "kind": "cli",
                "action": "execute",
                "verb": "run",
                "flags": {},
                "entry": "main.jac"
            }
                | run_lines
        ),
        (
            explicit("cli-native", "main"),
            "main.jac",
            {"kind": "cli-native", "action": "execute", "verb": "run", "flags": {}}
                | run_lines
        ),
        # The build output path is jac build's business, never a run flag, and
        # an implicit app needs no build target.
        (
            explicit("native-binary", "main"),
            "main.jac",
            {"action": "execute", "verb": "native", "flags": {"output": "<dist>"}}
                | run_lines
        ),
        # Build-only: its run line is the build line; the kind routes the build.
        (
            explicit("native-lib", "lib"),
            "lib.jac",
            {
                "action": "build",
                "verb": "native",
                "flags": {"lib": True},
                "run line": "jac build",
                "build line": "jac build"
            }
        ),
        # Headless, and the default port is not carried (keeps --show clean).
        (
            explicit("service", "api"),
            "api.jac",
            {
                "action": "serve",
                "verb": "run",
                "flags": {"no_client": True},
                "run line": "jac run api.jac --no-client"
            }
        ),
        (
            explicit("service-mesh", "consumer"),
            "consumer.jac",
            {"action": "serve", "verb": "run", "flags": {}}
        ),
        # A package builds the project, not a single entry file.
        (
            explicit("py-package", ""),
            "main.jac",
            {
                "action": "build",
                "verb": "build",
                "flags": {"as": "wheel"},
                "entry": "",
                "run line": "jac build"
            }
        ),
        (
            explicit("js-package", ""),
            "main.jac",
            {"action": "build", "verb": "build", "flags": {"as": "npm"}}
        ),
        # The kind decides the client: no plan carries a client flag.
        (
            explicit("web-app", "app"),
            "app.jac",
            {"action": "serve", "verb": "run", "flags": {"dev": True}, "ui": "dom"}
        ),
        (
            explicit("web-static", "page"),
            "page.jac",
            {"action": "serve", "verb": "run", "flags": {}, "ui": "dom"}
        ),
        (
            explicit("desktop", "app"),
            "app.jac",
            {
                "action": "serve",
                "verb": "run",
                "flags": {},
                "ui": "dom",
                "run line": "jac run app.jac"
            }
        ),
        # The Expo dev server; `jac build` still makes the mobile shell (no `as`)
        # and there is no platform unless the app names one.
        (
            explicit("mobile", "app"),
            "app.jac",
            {
                "action": "serve",
                "verb": "run",
                "flags": {"dev": True},
                "ui": "mobui",
                "run line": "jac run app.jac --dev",
                "build line": "jac build"
            }
        ),
        # A workspace app names its platform in its own table.
        (
            '\n[apps.phone]\nkind = "mobile"\nentry-point = "phone.main"\nplatform = "ios"\n',
            "phone/main.jac",
            {
                "flags": {"dev": True, "platform": "ios"},
                "run line": "jac run phone --dev --platform ios",
                "build line": "jac build phone --platform ios"
            }
        ),
        # No explicit kind: a plain entry is cli (the main.na.jac marker that
        # once meant cli-native is retired), a client signal makes a web-app.
        ("entry-point = \"main\"\n", "main.jac", {"kind": "cli"}),
        (
            "entry-point = \"main\"\n\n[placement.pins]\nmain = \"client\"\n",
            "main.jac",
            {"kind": "web-app"}
        ),
        (
            "entry-point = \"main\"\n\n[dependencies.pypi]\njac-client = \"*\"\n",
            "main.jac",
            {"kind": "web-app"}
        ),
        (
            "entry-point = \"main\"\n\n[client]\npaths = {}\n",
            "main.jac",
            {"kind": "web-app"}
        ),
        # Module names are independent of the implementation language.
        ("entry-point = \"main\"\n", "main.py", {"entry": "main.py"}),
        (explicit("cli", "nope"), "", {"error": ["no entry file", "nope.jac"]})
    ];
    shared_flags = {k: dict(KIND_SPECS[k].flags) for k in KIND_SPECS};
    wrong: dict[str, list[str]] = {};
    for (toml, entry_name, want) in rows {
        got = _plan_view(toml, entry_name);
        if "error" not in want {
            want = want | {"from its spec": True};
        }
        if _wrong(got, want) {
            wrong[toml] = _wrong(got, want);
        }
    }
    _cleanup();
    planned = [
        toml.split("\"")[1]
        for (toml, e, w) in rows
        if toml.startswith("kind")
    ];
    assert sorted(set(planned) - {"nope"}) == sorted(VALID_KINDS) , planned;
    assert wrong == {} , wrong;
    # Planning puts a project's flags on its plan, never on the spec every
    # project shares.
    assert {k: dict(KIND_SPECS[k].flags) for k in KIND_SPECS} == shared_flags;
}

test "a named file keeps its project's kind and is the plan's entry" {
    # `jac run main.jac` in a service project serves exactly as bare `jac run`
    # does, and a package kind that plans without an entry keeps the named file.
    rows = [
        ("kind = \"service\"\nentry-point = \"main\"\n", "main.jac", "serve"),
        ("kind = \"py-package\"\n", "lib.jac", "build")
    ];
    for (toml, name, action) in rows {
        d = _mk_project(toml, name);
        cfg = JacConfig.discover(start_path=Path(d));
        assert cfg is not None;
        named = os.path.join(d, name);
        plan = plan_app_run(cfg, d, cfg.resolve_app(""), entry_override=named);
        assert plan is not None , toml;
        assert (plan.action, plan.entry_path) == (action, named) , toml;
    }
    _cleanup();
}

test "resolve_app_kind: an explicit kind wins; only the implicit app infers" {
    service = _mk_project("kind = \"service\"\nentry-point = \"main\"\n", "main.jac");
    client = _mk_project(
        "entry-point = \"main\"\n\n[dependencies.pypi]\njac-client = \"*\"\n",
        "main.jac"
    );
    for (d, want) in [(service, "service"), (client, "web-app")] {
        cfg = JacConfig.discover(start_path=Path(d));
        assert cfg is not None;
        app = cfg.resolve_app("");
        assert app.implicit;
        assert resolve_app_kind(cfg, app, resolve_entry(cfg, d, app)) == want;
        # An [apps] entry never infers: it is its explicit kind, else cli.
        named = AppConfig(name="tool", kind="native-binary", entry_point="tool.main");
        assert resolve_app_kind(cfg, named, "") == "native-binary";
        plain = AppConfig(name="web", kind="", entry_point="web.main");
        assert resolve_app_kind(cfg, plain, "") == "cli";
    }
    _cleanup();
}

test "plan_workspace on a plain project yields the implicit app's plan" {
    d = _mk_project("kind = \"cli\"\nentry-point = \"main\"\n", "main.jac");
    cfg = JacConfig.discover(start_path=Path(d));
    assert cfg is not None;
    plans = plan_workspace(cfg, d);
    assert len(plans) == 1;
    assert plans[0].kind == "cli" and plans[0].app == "";
    assert plans[0].command_line() == "jac run main.jac";
    _cleanup();
}

test "KIND_SPECS is the single source of truth for every kind" {
    assert len(VALID_KINDS) == 12;
    assert not is_valid_kind("banana") and kind_spec("banana") is None;
    for kname in VALID_KINDS {
        assert is_valid_kind(kname);
        spec = kind_spec(kname);
        assert spec is not None , f"no spec for {kname}";
        # The table key and the spec's own name can never drift apart.
        assert spec.name == kname;
        assert spec.action in ["execute", "build", "serve"];
        assert spec.verb in ["run", "build", "native"];
        assert spec.description;
        assert spec.`entry;
        # kind_entry() reads the table rather than a second hardcoded list.
        assert kind_entry(kname) == spec.`entry;
    }
}

test "jac run does what the project's kind and the typed flags ask" {
    cli = "kind = \"cli\"\nentry-point = \"main\"\n";
    service = "kind = \"service\"\nentry-point = \"main\"\n";
    package = "kind = \"py-package\"\n";
    ok = "with entry { print(\"ok\"); }";
    def says(text: str) -> str {
        return f"with entry {{ print(\"{text}\"); }}";
    }
    rows = [
        # --show prints the plan and runs nothing; a plain project is its own
        # implicit app, so no app row.
        (
            "kind = \"cli\"\n",
            "main.jac",
            says("SHOULD_NOT_RUN"),
            {"show": True},
            {
                "rc": 0,
                "out": ["kind         : cli", "action       : execute"],
                "out lacks": ["app          :", "SHOULD_NOT_RUN"]
            }
        ),
        # With no file, run executes the project from cwd. Native code prints
        # with C printf straight to fd 1, past sys.stdout.
        (
            "kind = \"cli\"\n",
            "main.jac",
            says("RAN_CLI_OK"),
            {},
            {"rc": 0, "out": ["RAN_CLI_OK"]}
        ),
        (
            "kind = \"cli-native\"\nentry-point = \"main\"\n",
            "main.jac",
            says("RAN_NA_OK"),
            {},
            {"rc": 0, "native out": ["RAN_NA_OK"]}
        ),
        (
            "kind = \"native-binary\"\nentry-point = \"app\"\n",
            "app.jac",
            says("RAN_NB_OK"),
            {},
            {"rc": 0, "native out": ["RAN_NB_OK"]}
        ),
        # Run never builds: a bare run of a build-only kind gives the build line.
        (
            "kind = \"py-package\"\nentry-point = \"lib\"\n",
            "lib.jac",
            ok,
            {},
            {"rc": 1, "err": ["never builds", "jac build"]}
        ),
        (
            "kind = \"native-lib\"\nentry-point = \"lib\"\n",
            "lib.jac",
            ok,
            {},
            {"rc": 1, "err": ["never builds", "jac build"]}
        ),
        (
            "kind = \"banana\"\n",
            "main.jac",
            ok,
            {},
            {"rc": 2, "err": ["unknown kind", "banana"]}
        ),
        # A named file runs in a build-only kind; only a bare run refuses.
        (package, "main.jac", ok, {"target": "main.jac", "show": True}, {"rc": 0}),
        # Flags are checked against the kind: serve flags need a serving kind
        # (--serve makes one), entry flags need an executing one (--no-serve).
        (
            cli,
            "main.jac",
            ok,
            {"target": "main.jac", "show": True, "tunnel": True},
            {"rc": 1}
        ),
        (
            cli,
            "main.jac",
            ok,
            {"target": "main.jac", "show": True, "port": 3000},
            {"rc": 1}
        ),
        (
            cli,
            "main.jac",
            ok,
            {"target": "main.jac", "show": True, "serve_mode": True, "port": 3000},
            {"rc": 0}
        ),
        (
            service,
            "main.jac",
            ok,
            {"target": "main.jac", "show": True, "entry_name": "walk"},
            {"rc": 1}
        ),
        (
            service,
            "main.jac",
            ok,
            {"target": "main.jac", "show": True, "serve_mode": False},
            {"rc": 0}
        ),
        # mobile serves its dev server by default, so an explicit --dev reaches it.
        (
            "kind = \"mobile\"\nentry-point = \"main\"\n",
            "main.jac",
            ok,
            {"target": "main.jac", "show": True, "dev": True},
            {"rc": 0}
        ),
        (
            package,
            "lib.jac",
            ok,
            {"target": "lib.jac", "show": True, "port": 3000},
            {"rc": 1}
        ),
        # The python backend runs a native project on Python (printf would
        # bypass sys.stdout), and restores the compiler context even when the
        # file does not compile.
        (
            "kind = \"cli-native\"\n",
            "main.jac",
            ok,
            {"target": "main.jac", "backend": "python"},
            {"rc": 0, "out": "ok"}
        ),
        (
            "kind = \"cli\"\n",
            "broken.jac",
            "with entry { print(",
            {"target": "broken.jac", "backend": "python"},
            {"rc": 1}
        ),
        # Backend overrides refuse modes they cannot run.
        (
            "kind = \"service\"\n",
            "main.jac",
            ok,
            {"target": "main.jac", "backend": "invalid"},
            {"rc": 1}
        ),
        (
            "kind = \"service\"\n",
            "main.jac",
            ok,
            {"target": "main.jac", "backend": "python", "show": True},
            {"rc": 1}
        ),
        (
            "kind = \"service\"\n",
            "main.jac",
            ok,
            {"target": "main.jac", "backend": "native", "debug_mode": True},
            {"rc": 1}
        ),
        (
            "kind = \"service\"\n",
            "main.jac",
            ok,
            {"target": "main.jac", "backend": "python", "entry_name": "f"},
            {"rc": 1}
        ),
        (
            "kind = \"service\"\n",
            "main.jac",
            ok,
            {"target": "bundle.jab", "backend": "python"},
            {"rc": 1}
        )
    ];
    wrong: dict[str, list[str]] = {};
    for (toml, entry_name, body, kwargs, want) in rows {
        got = _run_view(toml, entry_name, body, kwargs);
        problems = _wrong(got, {"built": False, "context restored": True} | want);
        if problems {
            wrong[f"{toml.splitlines()[0]} {kwargs}"] = problems;
        }
    }
    _cleanup();
    assert wrong == {} , wrong;
}

test "serve flags are recognised only when they were actually typed" {
    # (port, dev, api_port, no_client, faux, host, platform, fleet, workers,
    # tunnel): the old `client` slot is gone with the --client flag.
    untyped = [None, None, None, None, None, None, None, False, None, False];
    rows = [
        ({}, {}),
        ({1: True}, {"dev": True}),
        # --no-client is a real choice, not an absence: False must survive.
        ({3: False}, {"no_client": False}),
        # --platform is the only client-side choice that survives.
        ({6: "ios"}, {"platform": "ios"}),
        # --fleet and --tunnel are plain switches: only True is an override.
        ({7: True}, {"fleet": True}),
        ({9: True}, {"tunnel": True})
    ];
    for (typed, want) in rows {
        args = [typed.get(i, untyped[i]) for i in range(len(untyped))];
        assert execution._serve_overrides(*args) == want , typed;
    }
}

test "a served file binds --port, then JAC_SERVE_PORT, then [serve] port, then 8000" {
    import from unittest.mock { patch }
    import from jaclang.server.settings { ServeConfigError, ServeSettings }
    import from jaclang.cli.dispatch { _apply_profile }
    cli = "kind = \"cli\"\nentry-point = \"main\"\n";
    service = "kind = \"service\"\nentry-point = \"main\"\n";
    pinned = "\n[serve]\nport = 18002\n";
    app_overlay = "\n[apps.api]\nkind = \"service\"\nentry-point = \"main\"\n\n[apps.api.serve]\nport = 8100\n\n[serve]\nport = 8090\n";
    fleet = "\n[apps.api]\nkind = \"service\"\nentry-point = \"main\"\n\n[apps.orders]\nkind = \"service\"\nentry-point = \"orders\"\n\n[scale.gateway]\ncolocate = false\n";
    rows = [
        ("file", cli, None, None, None, 8000, False),
        ("file", cli + pinned, None, None, None, 18002, True),
        ("file", cli + pinned, "18003", None, None, 18003, True),
        ("file", cli + pinned, "18003", 18004, None, 18004, True),
        ("file", cli + pinned, "18003", 18002, None, 18002, True),
        ("file", service + pinned, "18003", None, None, 18003, True),
        ("file", cli + pinned, None, None, True, 18003, False),
        ("file", app_overlay, None, None, None, 8100, True),
        ("fleet", fleet + pinned, None, None, None, 18002, True),
        ("bundle", service + pinned, "18003", None, None, 18003, True),
        ("outside", pinned, None, None, None, None, None),
        ("outside", pinned, None, None, False, None, None)
    ];
    seen: list[dict[str, any]] = [];
    def stop_at_settings(base: any, overrides: any = None, config: any = None) -> any {
        seen.append(dict(overrides or {}));
        raise ServeConfigError("stopped before binding");
    }
    def stop_at_fleet(*args: any, port: int = 0, **kwargs: any) -> int {
        seen.append({"port": port, "strict_port": bool(port)});
        return 0;
    }
    def sealed_service(image: any) -> dict[str, any] {
        return {"kind": "service", "entry": {"path": "main.jac"}};
    }
    for row in rows {
        (via, toml, env_port, typed, dev, want_port, want_strict) = row;
        d = _mk_project(toml, "main.jac");
        if via == "fleet" {
            Path(d, "orders.jac").write_text("with entry { print(\"ok\"); }");
        }
        seen.clear();
        with patch.dict(os.environ, {"JAC_SERVE_PORT": env_port or ""}), patch.object(
            ServeSettings, "load", stop_at_settings
        ), patch("jaclang.scale.plugin.scale_local_serve", stop_at_fleet), patch(
            "jaclang.dist.jab.jab_app_meta", sealed_service
        ) {
            if via == "outside" {
                tool = tempfile.mkdtemp();
                _tmp_dirs.append(tool);
                Path(tool, "hello.jac").write_text("with entry { print(\"ok\"); }");
                saved = os.getcwd();
                args: dict[str, any] = {"port": None, "profile": ""};
                os.chdir(d);
                set_config(None);
                _apply_profile(execution.SPEC_RUN, args);
                rc = execution.run(
                    target=f"{tool}/hello.jac", serve_mode=dev, port=args["port"]
                );
                os.chdir(saved);
            } elif via == "bundle" {
                rc = execution.run_jab_image(Path(d), typed, [], True, "p.jab");
            } else {
                rc = execution.run(
                    target=f"{d}/main.jac", serve_mode=True, port=typed, dev=dev
                );
            }
        }
        got = [(s.get("port"), s.get("strict_port")) for s in seen];
        want = [(want_port, want_strict)] if want_port else [];
        assert got == want and (want or rc == 0) , f"{row}: bound {got}, rc {rc}";
    }
    _cleanup();
}

test "--tunnel serves only a mobile app bound for a device" {
    d = _mk_project(
        '\n[apps.phone]\nkind = "mobile"\nentry-point = "main"\n'
        '\n[apps.site]\nkind = "web-app"\nentry-point = "site"\n',
        "main.jac"
    );
    with open(os.path.join(d, "site.jac"), "w") as f {
        f.write("with entry { }");
    }
    cfg = JacConfig.discover(start_path=Path(d));
    assert cfg is not None;
    phone = cfg.app("phone");
    assert execution._serves_mobile_device(cfg, phone, "");
    assert execution._serves_mobile_device(cfg, phone, "android");
    assert not execution._serves_mobile_device(cfg, phone, "web");
    assert not execution._serves_mobile_device(cfg, cfg.app("site"), "");
    assert not execution._serves_mobile_device(cfg, None, "");
    _cleanup();
}

test "entry-only flags are reported by their CLI spelling" {
    assert execution._entry_flags_used("", "", "", False) == [];
    assert execution._entry_flags_used("w", "", "", False) == ["--entry"];
    assert execution._entry_flags_used("w", "n1", "r1", True)
        == ["--entry", "--node", "--root", "--debug"];
}

test "--serve is a plain serve: the kind's dev default does not ride along" {
    d = _mk_project("kind = \"web-app\"\nentry-point = \"main\"\n", "main.jac");
    cfg = JacConfig.discover(start_path=Path(d));
    assert cfg is not None;
    plan = plan_app_run(cfg, d, cfg.resolve_app(""));
    assert plan is not None and plan.flags.get("dev") == True;
    # Bare `jac run` takes the kind's default (the dev loop)...
    assert execution._kind_serve_flags(plan, True, None).get("dev") == True;
    # ...but `--serve`, the successor to `jac run --serve`, serves plainly.
    assert "dev" not in execution._kind_serve_flags(plan, True, True);
    # Kind properties other than the dev default still ride along.
    svc = _plan("kind = \"service\"\nentry-point = \"api\"\n", "api.jac");
    assert execution._kind_serve_flags(svc, True, True).get("no_client") == True;
    _cleanup();
}

test "backend flag selects either executor and forwards program arguments" {
    import subprocess;
    d = _mk_project(
        "kind = \"cli\"\n", "main.jac", "import sys; with entry { print(sys.argv[1]); }"
    );
    for backend in ["python", "native"] {
        result = subprocess.run(
            jac_command(
                "run",
                "--backend",
                backend,
                os.path.join(d, "main.jac"),
                "--",
                "forwarded"
            ),
            capture_output=True,
            text=True,
            timeout=300
        );
        assert result.returncode == 0 , result.stderr;
        assert result.stdout.strip() == "forwarded" , result.stdout;
    }
    _cleanup();
}

test "a served bundle takes --port after it and refuses other program arguments" {
    import socket;
    import subprocess;
    import time;
    import from urllib.request { urlopen }
    import from jaclang.dist.seal { build_jab }
    def free_port -> int {
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock {
            sock.bind(("127.0.0.1", 0));
            return sock.getsockname()[1];
        }
    }
    configured = free_port();
    d = _mk_project(
        f"kind = \"service\"\nentry-point = \"main\"\n\n[serve]\nport = {configured}\n",
        "main.jac",
        "def:pub ping -> str { return \"pong\"; }\nwith entry { print(\"up\"); }\n"
    );
    server: any = None;
    try {
        bundle = Path(d) / "out" / "p.jab";
        try {
            build_jab(JacConfig.load(Path(d) / "jac.toml"), bundle, bake_client=False);
        } finally {
            set_config(None);
        }
        for extra in (["--verbose"], ["--port=\u00b2"]) {
            refused = subprocess.run(
                jac_command("run", str(bundle), *extra),
                cwd=d,
                capture_output=True,
                text=True,
                timeout=300
            );
            assert refused.returncode != 0 , refused.stdout;
            assert "the only argument it takes is --port"
                in refused.stdout + refused.stderr , refused.stdout + refused.stderr;
        }
        port = free_port();
        server = subprocess.Popen(
            jac_command("run", str(bundle), "--port", str(port)),
            cwd=d,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL
        );
        served = False;
        deadline = time.time() + 120;
        while not served and time.time() < deadline {
            try {
                with urlopen(f"http://127.0.0.1:{port}/healthz", timeout=2) as reply {
                    served = reply.status == 200;
                }
            } except OSError {
                time.sleep(0.5);
            }
        }
        assert served , (
            f"the bundle did not serve on --port {port} (configured port {configured})"
        );
    } finally {
        if server is not None {
            server.terminate();
            try {
                server.wait(timeout=30);
            } except subprocess.TimeoutExpired {
                server.kill();
            }
        }
        _cleanup();
    }
}
