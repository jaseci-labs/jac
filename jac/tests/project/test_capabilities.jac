"""Tests for jaclang.project.capabilities -- the capability registry."""

import os;
import tempfile;
import shutil;
import from pathlib { Path }
import from unittest.mock { patch }

import from jaclang.project.config { JacConfig }
import from jaclang.project.providers {
    InstallContext,
    PythonProvider,
    capability_dependencies,
    get_python_provider
}
import from jaclang.project.pyvenv {
    make_pip_spec,
    pip_command,
    pip_python,
    _bundled_runtime_python
}
import from jaclang.project.capabilities {
    Capability,
    CapabilityClosure,
    CAPABILITY_SPECS,
    RUNTIME,
    DEPLOY,
    all_capability_names,
    capability_for_package,
    command_capabilities,
    derive_capabilities,
    ensure_global_capability,
    get_capability,
    get_capability_registry,
    missing_capability_dists,
    missing_capability_error,
    package_missing_error,
    resolve_closure,
    resolve_closures,
    resolve_config_closures,
    scale_intent_from_config
}

def reset_config {
    import from jaclang.project { config as config_mod }
    config_mod._config = None;
}

"""Write `toml` and a main.jac entry under `base_dir/name`, and load its config."""
def load_project(base_dir: Path, name: str, toml: str) -> JacConfig {
    project_dir = base_dir / name;
    project_dir.mkdir();
    (project_dir / "jac.toml").write_text(toml);
    (project_dir / "main.jac").write_text("with entry {\n    print(\"hi\");\n}\n");
    reset_config();
    return JacConfig.load(project_dir / "jac.toml");
}

glob PLAIN_TOML = '[project]\nname = "svc"\nversion = "0.1.0"\nentry-point = "main"\n',
     SERVICE_TOML = '[project]\nname = "svc"\nversion = "0.1.0"\nkind = "service"\nentry-point = "main"\n',
     CLI_TOML = '[project]\nname = "cli"\nversion = "0.1.0"\nkind = "cli"\nentry-point = "main"\n',
     MONITORING = '\n[scale.monitoring]\nenabled = true\n',
     K8S_TARGET = '\n[scale.deploy]\ntarget = "kubernetes"\n';

# ===== Registry =====
test "the registry builds one cached Capability per spec entry" {
    registry = get_capability_registry();
    assert registry is get_capability_registry();
    assert set(registry.keys()) == set(CAPABILITY_SPECS.keys());
    assert set(all_capability_names()) == set(CAPABILITY_SPECS.keys());
    for (name, cap) in registry.items() {
        assert isinstance(cap, Capability) and cap.name == name , name;
        assert len(cap.deps) >= 1 , name;
    }
    assert {
        name
        for (name, cap) in registry.items()
        if cap.context == DEPLOY
    }
        == {"deploy.k8s"};
    assert all(
        cap.context == RUNTIME or name == "deploy.k8s"
        for (name, cap) in registry.items()
    );
    assert set(registry["deploy.k8s"].deps) == {"docker", "kubernetes", "requests"};
    # the data capabilities were retired with #8000
    for name in ["data.mongo", "data.redis", "data.sql", "nope"] {
        assert get_capability(name) is None , name;
        assert name not in all_capability_names() , name;
    }
}

# ===== Intent derivation =====
test "derive_capabilities maps scale intent and command capabilities" {
    assert command_capabilities("serve") == ["serve"];
    assert command_capabilities("serve", scale=True) == ["serve", "deploy.k8s"];
    assert command_capabilities("execute") == [];
    assert command_capabilities("build") == [];
    serve = command_capabilities("serve");
    scale_serve = command_capabilities("serve", scale=True);
    rows: list[any] = [
        # #8000: pre-0.36 [scale.database] mongo/redis backends map to nothing
        ({"database": {"backend": "mongo"}}, [], set()),
        ({"database": {"backend": "redis"}}, [], set()),
        ({"events": {"backend": "redis"}}, [], set()),
        ({"deploy": {"target": "kubernetes"}}, [], {"deploy.k8s"}),
        (
            {
                "monitoring": {"enabled": True},
                "tracing": {"enabled": True},
                "scheduler": {"enabled": False}
            },
            [],
            {"monitoring", "tracing"}
        ),
        ({"storage": {"backend": "s3"}}, [], {"storage.s3"}),
        (
            {"monitoring": {"enabled": True}},
            scale_serve,
            {"serve", "deploy.k8s", "monitoring"}
        ),
        ({}, ["serve"], {"serve"}),
        (None, ["serve"], {"serve"}),
        ({}, None, set()),
        # #8000: serve adds no data capability (#7137 closed every served app
        # over pymongo); the Postgres driver is vendored with the runtime
        ({}, serve, {"serve"}),
        ({"gateway": {"colocate": False}}, serve, {"serve"}),
        ({"database": {"type": "postgres"}}, serve, {"serve"}),
        ({}, scale_serve, {"serve", "deploy.k8s"}),
        ({"gateway": {"colocate": False}}, scale_serve, {"serve", "deploy.k8s"}),
        ({"database": {"type": "postgres"}}, scale_serve, {"serve", "deploy.k8s"})
    ];
    wrong = [
        (intent, cmds, derive_capabilities(intent, cmds), want)
        for (intent, cmds, want) in rows
        if derive_capabilities(intent, cmds) != want
    ];
    assert not wrong , wrong;
}

# ===== Closure resolution =====
test "closures keep deploy-only capabilities out of the runtime closure" {
    # Each context's (capabilities, packages). The pod runtime never carries
    # kubernetes, docker or a database driver; the operator's deploy closure
    # carries everything.
    rows: list[any] = [
        (
            {"serve", "deploy.k8s"},
            (["serve"], ["python-dotenv"]),
            (
                ["deploy.k8s", "serve"],
                ["docker", "kubernetes", "python-dotenv", "requests"]
            )
        ),
        (
            {"monitoring"},
            (["monitoring"], ["prometheus-client", "requests"]),
            (["monitoring"], ["prometheus-client", "requests"])
        ),
        (
            derive_capabilities(
                {"monitoring": {"enabled": True}},
                command_capabilities("serve", scale=True)
            ),
            (
                ["monitoring", "serve"],
                ["prometheus-client", "python-dotenv", "requests"]
            ),
            (
                ["deploy.k8s", "monitoring", "serve"],
                [
                    "docker",
                    "kubernetes",
                    "prometheus-client",
                    "python-dotenv",
                    "requests"
                ]
            )
        ),
        # a plain run pulls zero scale deps
        (derive_capabilities({}, command_capabilities("execute")), ([], []), ([], []))
    ];
    wrong: list[any] = [];
    for (caps, runtime, deploy) in rows {
        closures = resolve_closures(caps);
        for (ctx, want) in [(RUNTIME, runtime), (DEPLOY, deploy)] {
            closure = closures[ctx];
            got = (sorted(closure.capabilities), closure.package_names());
            if got != want
                or closure.context != ctx
                or closure.is_empty() != (want == ([], []))
                or resolve_closure(caps, ctx).deps != closure.deps {
                wrong.append((sorted(caps), ctx, got, want));
            }
        }
    }
    assert not wrong , wrong;
    # deps carry the registry pins
    assert resolve_closure({"monitoring"}, RUNTIME).deps["prometheus-client"]
        == ">=0.21.0,<1.0.0";
    raised = False;
    try {
        resolve_closure({"serve", "bogus"}, RUNTIME);
    } except ValueError as e {
        raised = True;
        assert "bogus" in str(e) and "Available:" in str(e) , str(e);
    }
    assert raised , "Expected ValueError for unknown capability";
}

# ===== Config integration =====
test "resolve_config_closures reads the [scale] intent from jac.toml" {
    # (intent, runtime packages, deploy packages) for `jac serve --scale`
    want = {
        PLAIN_TOML + MONITORING: (
            {"monitoring": {"enabled": True}},
            ["prometheus-client", "python-dotenv", "requests"],
            ["docker", "kubernetes", "prometheus-client", "python-dotenv", "requests"]
        ),
        # #8000: no scale sections, no database driver
        PLAIN_TOML: (
            {},
            ["python-dotenv"],
            ["docker", "kubernetes", "python-dotenv", "requests"]
        )
    };
    tmp = Path(tempfile.mkdtemp(prefix="jac_cap_test_"));
    got: dict[str, any] = {};
    try {
        for (i, toml) in enumerate(want) {
            config = load_project(tmp, f"p{i}", toml);
            closures = resolve_config_closures(config, action="serve", scale=True);
            got[toml] = (
                scale_intent_from_config(config),
                closures[RUNTIME].package_names(),
                closures[DEPLOY].package_names()
            );
        }
    } finally {
        shutil.rmtree(tmp, ignore_errors=True);
        reset_config();
    }
    assert got == want , got;
}

# ===== Reverse lookup + capability-oriented errors =====
test "capability_for_package reverse lookup" {
    assert capability_for_package("pymongo") is None;  # retired with #8000
    assert capability_for_package("kubernetes") == "deploy.k8s";
    assert capability_for_package("prometheus_client") == "monitoring";  # underscore normalized
    assert capability_for_package("nonexistent") is None;
}

test "missing_capability_error is capability-oriented, never mentions jac-scale extras" {
    msg = missing_capability_error("storage.s3");
    assert "storage.s3" in msg;
    assert "boto3" in msg;
    assert "jac install" in msg;
    assert "jac-scale[" not in msg;
    assert "pip install" not in msg;

    deploy_msg = missing_capability_error("deploy.k8s");
    assert "operator machine" in deploy_msg;

    assert "Unknown capability" in missing_capability_error("bogus");
}

test "package_missing_error routes through the providing capability" {
    msg = package_missing_error("boto3");
    assert "boto3" in msg;
    assert "storage.s3" in msg;
    assert "jac-scale[" not in msg;

    orphan = package_missing_error("some-random-lib");
    assert "jac install some-random-lib" in orphan;
}

# ===== Installer integration (.jac/venv sync) =====
test "python provider installs a capability closure into .jac/venv" {
    tmp = Path(tempfile.mkdtemp(prefix="jac_cap_test_"));
    try {
        config = load_project(tmp, "proj", PLAIN_TOML);
        python = PythonProvider();
        closure = resolve_closure({"serve", "deploy.k8s"}, RUNTIME);
        specs = [
            make_pip_spec(pkg, ver) for (pkg, ver) in sorted(closure.deps.items())
        ];
        with patch("jaclang.project.providers.ensure_venv") as _ev, patch.object(
            PythonProvider, "_run_project_pip"
        ) as mock_pip {
            mock_pip.return_value = (0, "Successfully installed", "");
            result = python.install_specs(config, specs, InstallContext());
            assert result;
            install_calls = [
                c
                for c in mock_pip.call_args_list
                if c.args[1] and c.args[1][0] == "install"
            ];
            assert install_calls , "expected a pip install call";
            installed_args: list[any] = list(install_calls[0].args[1]);
            assert "python-dotenv>=1.2.1,<2.0.0" in installed_args;
            # runtime closure must not push deploy clients to pip
            assert "kubernetes>=34.1.0,<35.0.0" not in installed_args;
        }
        # installing an empty spec list is a no-op success
        with patch.object(PythonProvider, "_run_project_pip") as mock_pip {
            assert python.install_specs(config, [], InstallContext());
            mock_pip.assert_not_called();
        }
    } finally {
        shutil.rmtree(tmp, ignore_errors=True);
        reset_config();
    }
}

# ===== Global capability sync (deploy tooling on the operator machine) =====
test "missing_capability_dists reports pinned specs for absent distributions" {
    import from importlib { metadata }
    with patch("importlib.metadata.distribution") as mock_dist {
        mock_dist.side_effect = metadata.PackageNotFoundError("gone");
        missing = missing_capability_dists("deploy.k8s");
        assert missing
            == [
                "docker>=7.1.0,<8.0.0",
                "kubernetes>=34.1.0,<35.0.0",
                "requests>=2.32.0,<3.0.0"
            ];
    }
    assert missing_capability_dists("bogus") == [];
}

test "ensure_global_capability pip-installs only the missing deploy tooling" {
    import sys;
    import from importlib { metadata }
    with patch("importlib.metadata.distribution") as mock_dist, patch(
        "subprocess.run"
    ) as mock_run {
        # first sweep: kubernetes + requests present, docker absent;
        # recheck: all three present
        mock_dist.side_effect = [
            object(),
            metadata.PackageNotFoundError("docker"),
            object(),
            object(),
            object(),
            object()
        ];
        mock_run.return_value.returncode = 0;
        assert ensure_global_capability("deploy.k8s");
        mock_run.assert_called_once();
        cmd: list[any] = list(mock_run.call_args[0][0]);
        assert cmd
            == pip_command(
                pip_python(), ["install", "--quiet", "docker>=7.1.0,<8.0.0"]
            ) , cmd;
        assert cmd[0] in (sys.executable, _bundled_runtime_python()) , cmd;
    }
}

test "ensure_global_capability reports failure and logs when pip errors" {
    import from importlib { metadata }
    with patch("importlib.metadata.distribution") as mock_dist, patch(
        "subprocess.run"
    ) as mock_run, patch("logging.Logger.warning") as mock_warn {
        mock_dist.side_effect = metadata.PackageNotFoundError("gone");
        mock_run.return_value.returncode = 1;
        mock_run.return_value.stderr = "No matching distribution found";
        assert not ensure_global_capability("deploy.k8s");
        mock_warn.assert_called_once();
        assert "No matching distribution found" in mock_warn.call_args[0][0];
    }
}

test "ensure_global_capability is a no-op when tooling is already present" {
    with patch("importlib.metadata.distribution"), patch(
        "subprocess.run"
    ) as mock_run {
        assert ensure_global_capability("deploy.k8s");
        mock_run.assert_not_called();
    }
    assert not ensure_global_capability("bogus");
}

# ===== Install wiring (capability_dependencies) =====
test "capability_dependencies pins each package to the capability that pulled it in" {
    # (toml, --scale, detected intents) -> {pip spec: origin}
    serve_monitoring = {
        "prometheus-client>=0.21.0,<1.0.0": "capability:monitoring",
        "python-dotenv>=1.2.1,<2.0.0": "capability:serve",
        "requests>=2.32.0,<3.0.0": "capability:monitoring"
    };
    deploy_k8s = {
        "docker>=7.1.0,<8.0.0": "capability:deploy.k8s",
        "kubernetes>=34.1.0,<35.0.0": "capability:deploy.k8s",
        "python-dotenv>=1.2.1,<2.0.0": "capability:serve",
        "requests>=2.32.0,<3.0.0": "capability:deploy.k8s"
    };
    rows: list[any] = [
        # serve comes from the service kind, monitoring from [scale]
        (SERVICE_TOML + MONITORING, False, [], serve_monitoring),
        (
            SERVICE_TOML + K8S_TARGET,
            False,
            [],
            {"python-dotenv>=1.2.1,<2.0.0": "capability:serve"}
        ),
        (SERVICE_TOML + K8S_TARGET, True, [], deploy_k8s),
        # #7206: no kind and a plain main.jac infer kind=cli, yet [scale] means served
        (PLAIN_TOML + MONITORING, False, [], serve_monitoring),
        (
            PLAIN_TOML + MONITORING,
            True,
            [],
            deploy_k8s | {"prometheus-client>=0.21.0,<1.0.0": "capability:monitoring"}
        ),
        (CLI_TOML, False, [], {}),
        (
            CLI_TOML,
            False,
            ["llm"],
            {
                "httpx>=0.27.0": "capability:llm",
                "litellm>=1.102.1,<1.103.0": "capability:llm",
                "loguru>=0.7.2,<0.8.0": "capability:llm",
                "pillow>=12.0.0,<14.0.0": "capability:llm"
            }
        )
    ];
    python = PythonProvider();
    tmp = Path(tempfile.mkdtemp(prefix="jac_capinst_"));
    wrong: list[any] = [];
    try {
        for (i, (toml, scale, intents, want)) in enumerate(rows) {
            config = load_project(tmp, f"p{i}", toml);
            deps = capability_dependencies(
                config, scale=scale, detected_intents=intents
            );
            got = {python.specs_for([d])[0]: d.origin for d in deps};
            if got != want or sorted(python.specs_for(deps)) != sorted(want) {
                wrong.append((i, got));
            }
        }
    } finally {
        shutil.rmtree(tmp, ignore_errors=True);
        reset_config();
    }
    assert not wrong , wrong;
}
