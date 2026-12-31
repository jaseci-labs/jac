"""Tests for the ecosystem dependency provider engine.

Covers jaclang.project.pyvenv (venv/pip mechanics), jaclang.project.providers
(PythonProvider, ProviderRegistry, resolve_plan), and the jac
install/add/remove/update CLI commands that dispatch through them.
"""

import os;
import sys;
import tempfile;
import shutil;
import from pathlib { Path }
import from unittest.mock { MagicMock, patch }

import from jaclang.cli.commands { project as proj_cmds }
import from jaclang.project.config { JacConfig }
import from jaclang.project.pyvenv {
    add_venv_to_path,
    ensure_venv,
    get_venv_site_packages,
    is_venv_in_path,
    make_git_spec,
    make_pip_spec,
    pip_command,
    pip_python,
    remove_venv_from_path,
    summarize_pip_failure,
    _bundled_runtime_python,
    _is_fused_venv
}
import from jaclang.project.providers {
    InstallContext,
    PythonProvider,
    ResolvedDependency,
    VENV_DEPS_MARKER,
    get_provider_registry,
    get_python_provider,
    reset_provider_registry,
    resolve_plan,
    venv_deps_satisfied,
    write_venv_deps_marker
}

"""Reset global config singleton."""
def reset_config {
    import from jaclang.project { config as config_mod }
    config_mod._config = None;
}

"""Create a temporary project directory with jac.toml. Returns (temp_dir, project_dir)."""
def make_temp_project -> tuple[any, ...] {
    tmp = tempfile.mkdtemp(prefix="jac_test_");
    project_dir = Path(tmp) / "test_project";
    project_dir.mkdir();

    jac_toml = project_dir / "jac.toml";
    jac_toml.write_text(
        '[project]\nname = "test-project"\nversion = "0.1.0"\ndescription = "A test project"\nentry-point = "main"\n\n[dependencies.pypi]\nrequests = ">=2.28.0"\n\n[dev-dependencies.pypi]\npytest = ">=8.0.0"\n\n[run]\nmain = true\ncache = true\n\n[scripts]\ntest = "jac test"\n'
    );

    src_dir = project_dir / "src";
    src_dir.mkdir();
    main_jac = src_dir / "main.jac";
    main_jac.write_text(
        '"""Test main file."""\n\nwith entry {\n    print("Hello, World!");\n}\n'
    );

    return (tmp, project_dir);
}

"""Create a minimal jac project for testing."""
def create_test_project(tmpdir: str, toml_content: str = "") -> str {
    project_path = os.path.join(tmpdir, "testproj");
    os.makedirs(project_path, exist_ok=True);
    if not toml_content {
        toml_content = '[project]\nname = "testproj"\nversion = "0.1.0"\n\n[dependencies.pypi]\nrequests = ">=2.28.0"\nflask = "~=3.0"\n\n[dev-dependencies.pypi]\npytest = ">=8.0.0"\n';
    }
    f = open(os.path.join(project_path, "jac.toml"), "w");
    f.write(toml_content);
    f.close();
    return project_path;
}

"""Get venv bin directory path (Scripts on Windows, bin on Unix)."""
def get_venv_bin_dir(venv_dir: Path) -> Path {
    return venv_dir / ("Scripts" if sys.platform == "win32" else "bin");
}

"""Set up a mock venv with site-packages and bin directories. Returns (config, bin_str, site_str)."""
def setup_mock_venv(project_dir: Path) -> tuple[JacConfig, str, str] {
    config = JacConfig.load(project_dir / "jac.toml");
    venv_dir = config.get_venv_dir();
    site_packages = get_venv_site_packages(venv_dir);
    site_packages.mkdir(parents=True, exist_ok=True);
    bin_dir = get_venv_bin_dir(venv_dir);
    bin_dir.mkdir(parents=True, exist_ok=True);
    return (config, str(bin_dir), str(site_packages));
}

"""A stand-in for `_run_project_pip`: records each pip argument list and answers
with `replies` in order (the last one repeats; none means a quiet success)."""
def _fake_pip(replies: list[any], calls: list[any]) -> any {
    def answer(config: any, args: list[str], *rest: any) -> tuple[int, str, str] {
        calls.append(list(args));
        return replies[min(len(calls), len(replies)) - 1] if replies else (0, "", "");
    }
    return answer;
}

"""Run `jac <command>` with `kwargs` in a project made from `toml` ("" for the
default project, None for no project at all) whose venv dir exists. pip answers
with `replies`; with `npm`, an npm provider is registered whose installs are
recorded. Shows the exit code, the pip and npm calls, and the saved jac.toml."""
def _run_command(
    command: str,
    kwargs: dict[str, any],
    toml: str | None,
    replies: list[any],
    npm: bool
) -> dict[str, any] {
    import from jaclang.client.npm_provider { NpmProvider }
    reset_config();
    reset_provider_registry();
    tmp = tempfile.mkdtemp(prefix="jac_test_");
    original_cwd = os.getcwd();
    calls: list[any] = [];
    npm_calls: list[any] = [];
    def npm_install(*args: any, **kw: any) -> bool {
        npm_calls.append(sorted([d.name for d in args[1]]));
        return True;
    }
    try {
        before = "";
        if toml is None {
            os.chdir(tmp);
        } else {
            project_path = create_test_project(tmp, toml);
            os.makedirs(os.path.join(project_path, ".jac", "venv"), exist_ok=True);
            os.chdir(project_path);
            before = Path("jac.toml").read_text();
        }
        reset_config();
        if npm {
            get_provider_registry().register(NpmProvider());
        }
        with patch("jaclang.project.providers.ensure_venv"), patch.object(
            PythonProvider, "_run_project_pip"
        ) as mock_pip, patch.object(
            PythonProvider, "_snapshot_installed", return_value=(False, set())
        ), patch.object(NpmProvider, "install_all") as mock_npm {
            mock_pip.side_effect = _fake_pip(replies, calls);
            mock_npm.side_effect = npm_install;
            rc = getattr(proj_cmds, command)(**kwargs);
        }
        view: dict[str, any] = {
            "rc": rc,
            "pip": calls,
            "pip last": calls[-1] if calls else None,
            "npm": npm_calls
        };
        if toml is not None {
            saved = Path("jac.toml").read_text();
            config = JacConfig.load(Path("jac.toml"));
            view = view
                | {
                    "toml": saved,
                    "toml kept": saved == before,
                    "pypi": dict(config.pypi_dependencies),
                    "dev": dict(config.pypi_dev_dependencies),
                    "git": dict(config.pypi_git_dependencies)
                };
        }
        return view;
    } finally {
        os.chdir(original_cwd);
        shutil.rmtree(tmp, ignore_errors=True);
        reset_provider_registry();
        reset_config();
    }
}

"""Where a command's view differs from what a row wants. "pip install" lists
arguments the pip install call must carry, "toml has" text the saved jac.toml
must keep, and a dotted key such as "pypi.numpy" reads into the view
("<missing>" when absent)."""
def _off(view: dict[str, any], want: dict[str, any]) -> dict[str, any] {
    off: dict[str, any] = {};
    for key in want {
        if key == "pip install" {
            installs = [
                c
                for c in view["pip"]
                if c and c[0] == "install"
            ];
            got = installs[0] if installs else [];
            if any([a not in got for a in want[key]]) {
                off[key] = got;
            }
        } elif key == "toml has" {
            if any([t not in view["toml"] for t in want[key]]) {
                off[key] = view["toml"];
            }
        } else {
            at: any = view;
            for part in key.split(".") {
                at = at.get(part, "<missing>") if isinstance(at, dict) else "<missing>";
            }
            if at != want[key] {
                off[key] = at;
            }
        }
    }
    return off;
}

# ===== venv mechanics =====
test "ensure_venv creates a missing or broken venv and keeps a working one" {
    for (state, creates) in [
        ("missing", True),
        ("valid", False),
        ("corrupted", True)
    ] {
        reset_config();
        (tmp, project_dir) = make_temp_project();
        try {
            venv_dir = JacConfig.load(project_dir / "jac.toml").get_venv_dir();
            if state != "missing" {
                venv_dir.mkdir(parents=True, exist_ok=True);
                (venv_dir / "pyvenv.cfg").write_text("home = /usr/bin");
            }
            if state == "valid" {
                (venv_dir / "bin").mkdir(exist_ok=True);
                (venv_dir / "bin" / "python").write_text("#!/usr/bin/env python");
            }
            with patch(
                "jaclang.project.pyvenv._bundled_runtime_python", return_value=None
            ), patch("venv.EnvBuilder") as builder {
                ensure_venv(venv_dir, verbose=True);
            }
            created = [c.args for c in builder.return_value.create.call_args_list];
            assert created == ([(str(venv_dir), )] if creates else []) , (
                state,
                created
            );
        } finally {
            shutil.rmtree(tmp, ignore_errors=True);
            reset_config();
        }
    }
}

test "ensure_venv seeds the build backend" {
    # ensurepip on Python 3.12+ gives a fresh venv pip but NOT setuptools, so
    # source-only (sdist) deps that build via setuptools.build_meta failed in
    # pods. ensure_venv must seed the backend itself so `jac install` is
    # self-sufficient (no caller-side `pip install setuptools wheel` needed).
    # subprocess.run is mocked so the test is deterministic and never reaches
    # PyPI; it asserts the seed command is issued (with a timeout) after the
    # venv is created.
    reset_config();
    (tmp, project_dir) = make_temp_project();
    try {
        config = JacConfig.load(project_dir / "jac.toml");
        with patch("subprocess.run") as run {
            run.return_value = MagicMock(returncode=0, stderr="");
            ensure_venv(config.get_venv_dir());
        }
        seed_calls = [
            call
            for call in run.call_args_list
            if any(["setuptools" in str(arg) for arg in call.args])
        ];
        assert seed_calls , "expected the build backend to be seeded via pip";
        seed_cmd = seed_calls[0].args[0];
        assert "setuptools" in seed_cmd;
        assert "wheel" in seed_cmd;
        # bounded so a hung index cannot block venv creation forever
        assert seed_calls[0].kwargs.get("timeout") is not None;
    } finally {
        shutil.rmtree(tmp, ignore_errors=True);
        reset_config();
    }
}

test "ensure_venv ensurepip missing" {
    reset_config();
    (tmp, project_dir) = make_temp_project();
    try {
        config = JacConfig.load(project_dir / "jac.toml");

        with patch(
            "jaclang.project.pyvenv._bundled_runtime_python", return_value=None
        ), patch("venv.EnvBuilder") as mock_builder_class {
            mock_builder = MagicMock();
            mock_builder.create.side_effect = Exception("No module named 'ensurepip'");
            mock_builder_class.return_value = mock_builder;
            raised = False;
            try {
                ensure_venv(config.get_venv_dir());
            } except RuntimeError as e {
                raised = True;
                assert "sudo apt install python3-venv" in str(e);
            }
            assert raised , "Expected RuntimeError";
        }
    } finally {
        shutil.rmtree(tmp, ignore_errors=True);
        reset_config();
    }
}

# ===== Project venv interpreter selection =====
def _make_fused_venv_stub(project_dir: Path) -> Path {
    # Stub a venv whose bin/python resolves to sys.executable (fused-like).
    config = JacConfig.load(project_dir / "jac.toml");
    venv_dir = config.get_venv_dir();
    bin_dir = venv_dir / "bin";
    bin_dir.mkdir(parents=True, exist_ok=True);
    py = bin_dir / "python";
    try {
        py.symlink_to(Path(sys.executable));
    } except OSError {
        py.write_text(sys.executable);
    }
    (venv_dir / "pyvenv.cfg").write_text("home = /usr/bin\nversion = 3.14.0\n");
    return venv_dir;
}

test "pip runs as `python -m pip` on the bundled CPython in a sealed runtime, else sys.executable" {
    with patch.dict(os.environ, {}, clear=False) {
        os.environ.pop("JAC_STANDALONE", None);
        assert _bundled_runtime_python() is None;
        assert pip_python() == sys.executable;
    }
    bundled = "/fake/rt/python/bin/python3.14";
    with patch(
        "jaclang.project.pyvenv._bundled_runtime_python", return_value=bundled
    ) {
        assert pip_python() == bundled;
        assert pip_command(pip_python(), ["wheel"]) == [bundled, "-m", "pip", "wheel"];
    }
    # No external package manager: flags pass through unchanged.
    for args in [
        ["install", "requests"],
        ["install", "--force-reinstall", "--prefer-binary", "pkg"]
    ] {
        assert pip_command("/path/to/python", args)
            == ["/path/to/python", "-m", "pip"] + args;
    }
}

test "ensure_venv keeps symlinked python venv outside standalone" {
    # In pip-install mode venv/bin/python symlinks to sys.executable; that must
    # not trigger the fused-venv recreation path reserved for standalone.
    reset_config();
    (tmp, project_dir) = make_temp_project();
    try {
        venv_dir = _make_fused_venv_stub(project_dir);
        assert _is_fused_venv(venv_dir);
        with patch.dict(os.environ, {}, clear=False) {
            os.environ.pop("JAC_STANDALONE", None);
            with patch("shutil.rmtree") as rm, patch(
                "venv.EnvBuilder"
            ) as mock_builder_class {
                mock_builder = MagicMock();
                mock_builder_class.return_value = mock_builder;
                ensure_venv(venv_dir, verbose=False);
                rm.assert_not_called();
                mock_builder.create.assert_not_called();
            }
        }
    } finally {
        shutil.rmtree(tmp, ignore_errors=True);
        reset_config();
    }
}

test "ensure_venv recreates fused jac-as-python venvs" {
    reset_config();
    (tmp, project_dir) = make_temp_project();
    try {
        venv_dir = _make_fused_venv_stub(project_dir);
        assert _is_fused_venv(venv_dir);
        with patch.dict(os.environ, {"JAC_STANDALONE": "1"}, clear=False), patch(
            "shutil.rmtree"
        ) as rm, patch("subprocess.run") as run, patch(
            "jaclang.project.pyvenv.run_pip", return_value=(0, "", "")
        ), patch(
            "jaclang.project.pyvenv._bundled_runtime_python",
            return_value="/fake/rt/python/bin/python3.14"
        ) {
            run.return_value = MagicMock(returncode=0, stdout="", stderr="");
            ensure_venv(venv_dir, verbose=False);
            rm.assert_called_once_with(venv_dir);
            assert run.call_count == 2 , (
                "bundled venv create should run venv then ensurepip"
            );
            assert run.call_args_list[0].args[0]
                == ["/fake/rt/python/bin/python3.14", "-m", "venv", str(venv_dir), ];
            assert "--with-pip" not in run.call_args_list[0].args[0];
            ensurepip_cmd = run.call_args_list[1].args[0];
            assert ensurepip_cmd[-3:] == ["-m", "ensurepip", "--upgrade"];
        }
    } finally {
        shutil.rmtree(tmp, ignore_errors=True);
        reset_config();
    }
}

# ===== PythonProvider install/uninstall =====
test "PythonProvider.install_specs runs one pip install and says whether it worked" {
    git_spec = make_git_spec("https://github.com/user/plugin.git", branch="main");
    assert git_spec == "git+https://github.com/user/plugin.git@main";
    # (specs, install flags, pip's answer, result)
    rows = [
        (["requests>=2.28.0"], [], (0, "Successfully installed", ""), True),
        (["nonexistent-package"], [], (1, "", "Package not found"), False),
        (["requests"], [], (0, "", ""), True),
        ([git_spec], [], (0, "", ""), True),
        (
            ["requests>=2.28.0"],
            ["--no-cache-dir"],
            (0, "Successfully installed requests-2.31.0", ""),
            True
        )
    ];
    for (specs, flags, reply, ok) in rows {
        reset_config();
        (tmp, project_dir) = make_temp_project();
        try {
            config = JacConfig.load(project_dir / "jac.toml");
            calls: list[any] = [];
            with patch("jaclang.project.providers.ensure_venv"), patch.object(
                PythonProvider, "_run_project_pip"
            ) as mock_pip {
                mock_pip.side_effect = _fake_pip([reply], calls);
                result = PythonProvider().install_specs(
                    config, specs, InstallContext(install_flags=flags)
                );
            }
            # A package list before the install, and after it when it worked.
            want = [
                ["list", "--format=json"],
                ["install", "--upgrade"] + flags + specs
            ];
            if ok {
                want.append(["list", "--format=json"]);
            }
            assert (result, calls) == (ok, want) , (specs, result, calls);
        } finally {
            shutil.rmtree(tmp, ignore_errors=True);
            reset_config();
        }
    }
}

test "summarize_pip_failure names the failing spec only when it can, and keeps pip's last error" {
    traceback = "ERROR: Exception:\nTraceback (most recent call last):\n  File \"pip/_internal/x.py\", line 109\nBuilding wheel for numpy (pyproject.toml) did not run successfully.\npip._vendor.pyproject_hooks._impl.BackendUnavailable: Cannot import 'setuptools.build_meta'\n";
    direct = "mypkg @ https://example.com/mypkg.tar.gz";
    vcs = "git+https://github.com/acme/coollib.git@main";
    # (specs, stderr, package named, detail)
    rows = [
        # A traceback collapses to pip's last line; the named spec is pinned.
        (
            ["sympy>=1.10.0", "numpy==1.24.3"],
            traceback,
            "numpy==1.24.3",
            "pip._vendor.pyproject_hooks._impl.BackendUnavailable: Cannot import 'setuptools.build_meta'"
        ),
        # An explicit ERROR line wins.
        (
            ["foopkg==9.9.9"],
            "WARNING: Retrying...\nERROR: No matching distribution found for foopkg==9.9.9\n",
            "foopkg==9.9.9",
            "No matching distribution found for foopkg==9.9.9"
        ),
        # Two specs, neither named: no guess.
        (
            ["flask>=3.0", "django>=5.0"],
            "ERROR: something went wrong during install\n",
            None,
            "something went wrong during install"
        ),
        # "name @ url" still carries a plain name before the "@".
        (
            [direct, "flask>=3.0"],
            "ERROR: Could not install packages due to an error building mypkg\n",
            direct,
            "Could not install packages due to an error building mypkg"
        ),
        # git+/URL specs have no plain name, so "git" in stderr names nothing.
        (
            [vcs, "flask>=3.0"],
            "ERROR: git clone of https://github.com/acme/coollib.git failed\n",
            None,
            "git clone of https://github.com/acme/coollib.git failed"
        )
    ];
    for (specs, stderr, package, detail) in rows {
        assert summarize_pip_failure(specs, stderr) == (package, detail) , specs;
    }
}

test "PythonProvider asks pip show, list and uninstall in the venv, and nothing without one" {
    listing = '[{"name":"requests","version":"2.28.0"},{"name":"numpy","version":"1.24.0"},{"name":"pip","version":"23.0"},{"name":"setuptools","version":"67.0"}]';
    not_found = (1, "", "WARNING: Package(s) not found: nonexistent");
    # (method, package, venv exists, pip's answers, result, pip calls)
    rows = [
        (
            "is_installed",
            "requests",
            True,
            [(0, "Name: requests\nVersion: 2.28.0", "")],
            True,
            [["show", "requests"]]
        ),
        (
            "is_installed",
            "nonexistent",
            True,
            [not_found],
            False,
            [["show", "nonexistent"]]
        ),
        (
            "get_installed_version",
            "numpy",
            True,
            [(0, "Name: numpy\nVersion: 2.4.1\nSummary: Fundamental package\n", "")],
            "2.4.1",
            [["show", "numpy"]]
        ),
        (
            "get_installed_version",
            "nonexistent",
            True,
            [not_found],
            None,
            [["show", "nonexistent"]]
        ),
        (
            "get_installed_version",
            "strange-pkg",
            True,
            [(0, "Name: strange-pkg\nSummary: Missing version field\n", "")],
            None,
            [["show", "strange-pkg"]]
        ),
        ("get_installed_version", "requests", False, [], None, []),
        # pip's own tooling is not a project package.
        (
            "list_installed",
            "",
            True,
            [(0, listing, "")],
            ["numpy", "requests"],
            [["list", "--format=json"]]
        ),
        (
            "uninstall",
            "testpkg",
            True,
            [
                (0, "Name: testpkg\nVersion: 1.0.0", ""),
                (0, "Successfully uninstalled testpkg-1.0.0", "")
            ],
            True,
            [["show", "testpkg"], ["uninstall", "-y", "testpkg"]]
        ),
        (
            "uninstall",
            "testpkg",
            True,
            [(1, "", "WARNING: Skipping testpkg as it is not installed.")],
            False,
            [["show", "testpkg"]]
        ),
        ("uninstall", "testpkg", False, [], False, [])
    ];
    wrong: list[any] = [];
    for (method, name, venv, replies, want, want_calls) in rows {
        reset_config();
        (tmp, project_dir) = make_temp_project();
        try {
            config = JacConfig.load(project_dir / "jac.toml");
            if venv {
                config.get_venv_dir().mkdir(parents=True, exist_ok=True);
            }
            python = PythonProvider();
            calls: list[any] = [];
            result: any = None;
            with patch.object(PythonProvider, "_run_project_pip") as mock_pip {
                mock_pip.side_effect = _fake_pip(replies, calls);
                if method == "list_installed" {
                    result = python.list_installed(config);
                } elif method == "uninstall" {
                    result = python.uninstall(
                        config, name, InstallContext(verbose=True)
                    );
                } else {
                    result = getattr(python, method)(config, name);
                }
            }
            if (result, calls) != (want, want_calls) {
                wrong.append((method, name, venv, result, calls));
            }
        } finally {
            shutil.rmtree(tmp, ignore_errors=True);
            reset_config();
        }
    }
    assert wrong == [] , wrong;
}

# ===== PythonProvider spec parsing / resolution =====
test "python parse_spec splits a name from its version constraint" {
    python = PythonProvider();
    rows = [
        ("requests>=2.28.0", ("requests", ">=2.28.0")),
        ("requests", ("requests", "")),
        ("numpy==1.24.0", ("numpy", "==1.24.0")),
        ("django~=4.0", ("django", "~=4.0"))
    ];
    for (spec, want) in rows {
        assert python.parse_spec(spec) == want , spec;
    }
}

test "python resolve reads manifest deps, dev deps only when asked, and git deps" {
    reset_config();
    (tmp, project_dir) = make_temp_project();
    try {
        config = JacConfig.load(project_dir / "jac.toml");
        python = PythonProvider();
        def shown(deps: list[ResolvedDependency]) -> list[any] {
            return sorted([(d.name, d.dev, d.source, d.origin) for d in deps]);
        }
        requests = ("requests", False, "pypi", "manifest");
        assert shown(python.resolve(config, include_dev=False)) == [requests];
        assert shown(python.resolve(config, include_dev=True))
            == [("pytest", True, "pypi", "manifest"), requests];
    } finally {
        shutil.rmtree(tmp, ignore_errors=True);
        reset_config();
    }
    tmp = tempfile.mkdtemp(prefix="jac_test_");
    try {
        toml = '[project]\nname = "testproj"\nversion = "0.1.0"\n\n[dependencies.pypi]\nrequests = ">=2.28.0"\nmy-lib = {git = "https://github.com/user/my-lib.git", branch = "main"}\n';
        project_path = create_test_project(tmp, toml);
        config = JacConfig.load(Path(project_path) / "jac.toml");
        python = PythonProvider();
        git_deps = [
            r
            for r in python.resolve(config)
            if r.source == "git"
        ];
        assert len(git_deps) == 1;
        assert git_deps[0].name == "my-lib";
        assert git_deps[0].data["git"] == "https://github.com/user/my-lib.git";
        assert python.pip_spec(git_deps[0])
            == "git+https://github.com/user/my-lib.git@main";
    } finally {
        shutil.rmtree(tmp, ignore_errors=True);
        reset_config();
    }
}

# ===== ResolvedDependency =====
test "ResolvedDependency defaults to a python manifest pypi dep and carries what it is given" {
    dep = ResolvedDependency(name="requests", version=">=2.28.0");
    assert (
        dep.name,
        dep.version,
        dep.ecosystem,
        dep.source,
        dep.origin,
        dep.dev,
        dep.data
    )
        == ("requests", ">=2.28.0", "python", "pypi", "manifest", False, {});
    dep = ResolvedDependency(
        name="react",
        version="^18.2.0",
        ecosystem="npm",
        source="npm",
        origin="self-heal:client-core",
        dev=True
    );
    assert (dep.ecosystem, dep.origin, dep.dev)
        == ("npm", "self-heal:client-core", True);
}

# ===== Provider registry / resolve_plan =====
test "provider registry always carries the python provider" {
    reset_provider_registry();
    try {
        registry = get_provider_registry();
        assert registry.`has("python");
        assert get_python_provider() is not None;
        assert registry.get_by_flag("--nope") is None;
    } finally {
        reset_provider_registry();
    }
}

test "resolve_plan folds capability deps with manifest priority" {
    reset_config();
    reset_provider_registry();
    tmp = tempfile.mkdtemp(prefix="jac_test_");
    try {
        # Manifest pins its own fastapi; the serve capability must not
        # override or duplicate it.
        toml = '[project]\nname = "svc"\nversion = "0.1.0"\nkind = "service"\nentry-point = "main"\n\n[dependencies.pypi]\nfastapi = ">=0.100.0"\n';
        project_path = create_test_project(tmp, toml);
        (Path(project_path) / "main.jac").write_text(
            "with entry {\n    print(\"hi\");\n}\n"
        );
        config = JacConfig.load(Path(project_path) / "jac.toml");
        plan = resolve_plan(config, action="serve");
        py = plan.for_ecosystem("python");
        fastapi_entries = [
            d
            for d in py
            if d.name == "fastapi"
        ];
        assert len(fastapi_entries) == 1;
        assert fastapi_entries[0].origin == "manifest";
        assert fastapi_entries[0].version == ">=0.100.0";
        cap_origins = {
            d.origin
            for d in py
            if d.origin.startswith("capability:")
        };
        assert "capability:serve" in cap_origins;
    } finally {
        shutil.rmtree(tmp, ignore_errors=True);
        reset_provider_registry();
        reset_config();
    }
}

test "resolve_plan skips capabilities when disabled" {
    reset_config();
    reset_provider_registry();
    (tmp, project_dir) = make_temp_project();
    try {
        config = JacConfig.load(project_dir / "jac.toml");
        plan = resolve_plan(config, action="serve", include_capabilities=False);
        origins = {d.origin for d in plan.deps};
        assert not any([o.startswith("capability:") for o in origins]);
    } finally {
        shutil.rmtree(tmp, ignore_errors=True);
        reset_provider_registry();
        reset_config();
    }
}

# ===== TestGetVenvSitePackages =====
test "get_venv_site_packages follows pyvenv.cfg's version, else finds lib/python*" {
    # The venv's own python version, never the host's.
    rows = [("version = 3.11.0\n", "python3.11"), ("", "python3.10")];
    for (version_line, python_dir) in rows {
        tmp = tempfile.mkdtemp(prefix="jac_test_");
        try {
            venv_dir = Path(tmp) / ".jac" / "venv";
            site_packages = venv_dir / "lib" / python_dir / "site-packages";
            site_packages.mkdir(parents=True, exist_ok=True);
            if version_line {
                (venv_dir / "pyvenv.cfg").write_text(
                    "home = /usr/bin\n" + version_line
                );
            }
            assert get_venv_site_packages(venv_dir) == site_packages , python_dir;
        } finally {
            shutil.rmtree(tmp, ignore_errors=True);
        }
    }
}

# ===== TestPathManagement =====
test "add/remove_venv_to_path put the venv's site-packages on sys.path and its bin on PATH" {
    reset_config();
    (tmp, project_dir) = make_temp_project();
    saved_path = list(sys.path);
    saved_env_path = os.environ.get("PATH", "");
    def on_path(bin_str: str) -> bool {
        return os.path.realpath(bin_str)
            in [
                os.path.realpath(p)
                for p in os.environ.get("PATH", "").split(os.pathsep)
            ];
    }
    try {
        # No config, or no site-packages yet: nothing is added.
        add_venv_to_path(None);
        config = JacConfig.load(project_dir / "jac.toml");
        absent = str(get_venv_site_packages(config.get_venv_dir()));
        add_venv_to_path(config);
        assert absent not in sys.path;
        (config, bin_str, site_str) = setup_mock_venv(project_dir);
        os.environ["PATH"] = os.pathsep.join(
            [
                p
                for p in saved_env_path.split(os.pathsep)
                if p != bin_str
            ]
        );
        assert (site_str in sys.path, on_path(bin_str), is_venv_in_path(config))
            == (False, False, False);
        add_venv_to_path(config);
        assert (site_str in sys.path, on_path(bin_str), is_venv_in_path(config))
            == (True, True, True);
        remove_venv_from_path(config);
        assert (site_str in sys.path, on_path(bin_str), is_venv_in_path(config))
            == (False, False, False);
    } finally {
        sys.path.clear();
        sys.path.extend(saved_path);
        os.environ["PATH"] = saved_env_path;
        shutil.rmtree(tmp, ignore_errors=True);
        reset_config();
    }
}

# ===== TestProjectCommands =====
test "jac install, update and remove install what they should and record it in jac.toml" {
    git_toml = '[project]\nname = "testproj"\nversion = "0.1.0"\n\n[dependencies.pypi]\nrequests = ">=2.28.0"\nmy-lib = {git = "https://github.com/user/my-lib.git", branch = "main"}\n';
    fullstack = '[project]\nname = "fullstack"\nversion = "0.1.0"\n\n[dependencies.pypi]\nrequests = "~=2.31"\nflask = "~=3.0"\n\n[dependencies.npm]\nreact = "^19.2.0"\ntypescript = "^5.0.0"\n\n[dev-dependencies.pypi]\npytest = ">=8.0.0"\n';
    npm_only = '[project]\nname = "testproj"\nversion = "0.1.0"\n\n[dependencies.pypi]\n\n[dependencies.npm]\nreact = "18.0"\n';
    bcrypt = '[project]\nname = "testproj"\nversion = "0.1.0"\n\n[dependencies.pypi]\n# bcrypt 5.x breaks stored hashes; do not bump.\nbcrypt = ">=4.0.0,<5.0.0"\n';
    pinned = '[project]\nname = "testproj"\nversion = "0.1.0"\n\n[dependencies.pypi]\nrequests = "~=2.28"\nflask = "~=3.0"\n\n[dev-dependencies.pypi]\npytest = "~=8.0"\n';
    empty = '[project]\nname = "empty"\nversion = "0.1.0"\n\n[dependencies.pypi]\n\n[dev-dependencies.pypi]\n';
    git_url = "https://github.com/user/my-lib.git";
    def shows(name: str, version: str) -> tuple[int, str, str] {
        return (0, f"Name: {name}\nVersion: {version}", "");
    }
    ok = (0, "Successfully installed", "");
    # (command, arguments, jac.toml ("" the default project, None no project),
    #  pip's answers, register npm, what should come of it). The default project
    # has requests >=2.28.0 and flask ~=3.0, and pytest >=8.0.0 for dev.
    rows = [
        # A full install upgrades every dependency, git ones included, and hands
        # npm dependencies to the npm provider unless --no-npm.
        (
            "install",
            {},
            git_toml,
            [],
            False,
            {
                "rc": 0,
                "pip install": [
                    "--upgrade",
                    "git+https://github.com/user/my-lib.git@main"
                ]
            }
        ),
        (
            "install",
            {},
            fullstack,
            [],
            True,
            {"rc": 0, "pip install": ["--upgrade"], "npm": [["react", "typescript"]]}
        ),
        ("install", {}, npm_only, [], True, {"rc": 0, "npm": [["react"]]}),
        ("install", {"npm": False}, npm_only, [], True, {"rc": 0, "npm": []}),
        ("install", {}, empty, [], False, {"rc": 0}),
        # Outside a project nothing installs: there is no venv to install into.
        ("install", {}, None, [], False, {"rc": 1}),
        (
            "install",
            {"pypi": True, "packages": ["requests"]},
            None,
            [],
            False,
            {"rc": 1}
        ),
        (
            "install",
            {"pypi": True, "packages": ["pip"], "no_deps": True},
            None,
            [],
            False,
            {"rc": 1, "pip": []}
        ),
        # A named install records the installed version as ~=major.minor ...
        (
            "install",
            {"pypi": True, "packages": ["numpy"]},
            "",
            [ok, shows("numpy", "1.26.4")],
            False,
            {"rc": 0, "pypi.numpy": "~=1.26"}
        ),
        (
            "install",
            {"pypi": True, "packages": ["numpy", "pandas"]},
            "",
            [ok, shows("numpy", "2.4.2"), shows("pandas", "3.0.0")],
            False,
            {"rc": 0, "pypi.numpy": "~=2.4", "pypi.pandas": "~=3.0"}
        ),
        (
            "install",
            {"pypi": True, "packages": ["pytest-cov"], "dev": True},
            "",
            [ok, shows("pytest-cov", "7.0.0")],
            False,
            {"rc": 0, "dev.pytest-cov": "~=7.0", "pypi.pytest-cov": "<missing>"}
        ),
        # ... a typed constraint as written ...
        (
            "install",
            {"pypi": True, "packages": ["numpy>=1.24"]},
            "",
            [ok],
            False,
            {"rc": 0, "pypi.numpy": ">=1.24"}
        ),
        # ... installs within a declared constraint, keeping it and its comment ...
        (
            "install",
            {"pypi": True, "packages": ["bcrypt"]},
            bcrypt,
            [ok, shows("bcrypt", "4.3.0")],
            False,
            {
                "rc": 0,
                "pip install": ["bcrypt>=4.0.0,<5.0.0"],
                "pypi.bcrypt": ">=4.0.0,<5.0.0",
                "toml has": ["# bcrypt 5.x breaks stored hashes; do not bump."]
            }
        ),
        # ... while a typed constraint replaces the declared pin.
        (
            "install",
            {"pypi": True, "packages": ["bcrypt~=5.0"]},
            bcrypt,
            [ok],
            False,
            {"rc": 0, "pip install": ["bcrypt~=5.0"], "pypi.bcrypt": "~=5.0"}
        ),
        (
            "install",
            {"pypi": True, "git": git_url},
            "",
            [ok],
            False,
            {"rc": 0, "git.my-lib.git": git_url}
        ),
        # --no-save and a failed pip install leave jac.toml as it was.
        (
            "install",
            {"pypi": True, "packages": ["numpy"], "no_save": True},
            "",
            [ok],
            False,
            {"rc": 0, "toml kept": True}
        ),
        (
            "install",
            {"pypi": True, "packages": ["badpkg"]},
            "",
            [(1, "", "ERROR: No matching distribution found for badpkg")],
            False,
            {"rc": 1, "toml kept": True}
        ),
        # One positional is the git alias; more is ambiguous and installs nothing.
        (
            "install",
            {
                "pypi": True,
                "packages": ["mylib", "extra"],
                "git": "https://github.com/u/plugin.git"
            },
            "",
            [],
            False,
            {"rc": 1, "pip": []}
        ),
        # update always upgrades, then re-pins what changed (an open >= stays).
        (
            "update",
            {"pypi": True},
            "",
            [ok, shows("requests", "2.31.0"), shows("flask", "3.1.0")],
            False,
            {
                "rc": 0,
                "pip install": ["--upgrade"],
                "pypi.requests": ">=2.28.0",
                "pypi.flask": "~=3.1"
            }
        ),
        (
            "update",
            {"pypi": True, "packages": ["requests"]},
            pinned,
            [ok, shows("requests", "2.32.0")],
            False,
            {"rc": 0, "pypi.requests": "~=2.32", "pypi.flask": "~=3.0"}
        ),
        (
            "update",
            {"pypi": True, "dev": True},
            pinned,
            [
                ok,
                shows("requests", "2.32.0"),
                shows("flask", "3.1.0"),
                shows("pytest", "8.3.0")
            ],
            False,
            {
                "rc": 0,
                "pypi.requests": "~=2.32",
                "pypi.flask": "~=3.1",
                "dev.pytest": "~=8.3"
            }
        ),
        (
            "update",
            {"pypi": True, "packages": ["nonexistent"]},
            "",
            [],
            False,
            {"rc": 1}
        ),
        ("update", {"pypi": True}, None, [], False, {"rc": 1}),
        # remove uninstalls and drops the entry, from dev deps too without --dev.
        (
            "remove",
            {"pypi": True, "packages": ["requests"]},
            "",
            [(0, "Successfully uninstalled requests-2.31.0", "")],
            False,
            {
                "rc": 0,
                "pypi.requests": "<missing>",
                "pypi.flask": "~=3.0",
                "pip last": ["uninstall", "-y", "requests"]
            }
        ),
        (
            "remove",
            {"pypi": True, "packages": ["pytest"]},
            "",
            [(0, "Successfully uninstalled pytest-8.0.0", "")],
            False,
            {"rc": 0, "dev.pytest": "<missing>"}
        ),
        (
            "remove",
            {"pypi": True, "packages": ["nonexistent"]},
            "",
            [],
            False,
            {"rc": 0}
        ),
        ("remove", {}, "", [], False, {"rc": 1}),
        ("remove", {"pypi": True, "packages": ["requests"]}, None, [], False, {"rc": 1})
    ];
    wrong: dict[str, any] = {};
    for (command, kwargs, toml, replies, npm, want) in rows {
        off = _off(_run_command(command, kwargs, toml, replies, npm), want);
        if off {
            wrong[f"{command} {kwargs} {'no project' if toml is None else ''}"] = off;
        }
    }
    assert wrong == {} , wrong;
}

test "install --npm warns when a venv-only save flag is ignored" {
    # --no-save applies only to Python venv installs; on the npm path it is
    # silently ineffective, so the command warns instead of quietly recording.
    reset_config();
    import from jaclang.cli.commands { project as proj_cmds }
    import from jaclang.cli.console { console }
    tmp = tempfile.mkdtemp(prefix="jac_test_");
    try {
        project_path = create_test_project(tmp);
        original_cwd = os.getcwd();
        os.chdir(project_path);
        reset_config();
        try {
            with patch("jaclang.client.cli.run_npm_add") as mock_npm, patch.object(
                console, "warning"
            ) as mock_warn {
                mock_npm.return_value = 0;
                result = proj_cmds.install(packages=["lodash"], npm=True, no_save=True);
            }
            assert result == 0;
            mock_npm.assert_called_once();
            warned = " ".join([str(c) for c in mock_warn.call_args_list]);
            assert "--no-save" in warned , f"expected an ignored-flag warning, got: {warned}";
        } finally {
            os.chdir(original_cwd);
            reset_config();
        }
    } finally {
        shutil.rmtree(tmp, ignore_errors=True);
    }
}

# ===== Extras resolution =====
glob EXTRAS_TOML = '[project]\nname = "mypkg"\nversion = "0.1.0"\n\n[dependencies.pypi]\n\n[optional-dependencies.data]\npymongo = ">=4.0,<5.0"\nredis = ">=7.0,<8.0"\n\n[optional-dependencies.monitoring]\nprometheus-client = ">=0.21.0,<1.0.0"\n\n[optional-dependencies.all]\n"mypkg[data,monitoring]" = "*"\n\n[optional-dependencies.test]\n"mypkg[all]" = "*"\n"testcontainers[mongodb,redis]" = "*"\nrequests = "*"\n';

test "resolve_extras expands groups, nested groups included, once each" {
    reset_config();
    tmp = tempfile.mkdtemp(prefix="jac_test_");
    try {
        project_path = create_test_project(tmp, EXTRAS_TOML);
        config = JacConfig.load(Path(project_path) / "jac.toml");
        python = PythonProvider();
        data = ["pymongo>=4.0,<5.0", "redis>=7.0,<8.0"];
        monitoring = ["prometheus-client>=0.21.0,<1.0.0"];
        rows = [
            (["data"], data),
            (
                ["test"],
                data + monitoring + ["requests", "testcontainers[mongodb,redis]"]
            ),
            (["data", "all"], data + monitoring)
        ];
        for (groups, want) in rows {
            specs = python.specs_for(python.resolve_extras(config, groups));
            assert sorted(specs) == sorted(want) , (groups, specs);
        }
        raised = "";
        try {
            python.resolve_extras(config, ["typo"]);
        } except ValueError as e {
            raised = str(e);
        }
        assert "typo" in raised and "Available:" in raised , raised;
    } finally {
        shutil.rmtree(tmp, ignore_errors=True);
        reset_config();
    }
}

# ===== TestMakePipSpec =====
test "make_pip_spec special version values" {
    # Empty version returns bare name (no version constraint)
    assert make_pip_spec("requests", "") == "requests";
    # "*" is treated as unconstrained — must not produce ==*
    assert make_pip_spec("requests", "*") == "requests";
    # "latest" is treated as unconstrained — must not produce ==latest
    assert make_pip_spec("requests", "latest") == "requests";
    # Specifier-prefixed versions are passed through unchanged
    assert make_pip_spec("numpy", ">=1.24.0") == "numpy>=1.24.0";
    assert make_pip_spec("django", "~=4.0") == "django~=4.0";
    assert make_pip_spec("flask", "==3.0") == "flask==3.0";
    assert make_pip_spec("celery", "!=4.0") == "celery!=4.0";
    # Bare version gets an == prefix
    assert make_pip_spec("mylib", "1.2.3") == "mylib==1.2.3";
}

# ===== sealed-venv marker fast path =====
test "venv_deps_satisfied truth table" {
    (tmp, project_dir) = make_temp_project();
    try {
        cases = [
            (["b==2", "a==1"], True, ["a==1", "b==2"], True),
            (["b==2", "a==1"], True, ["a==1", "b==3"], False),
            (["b==2", "a==1"], True, ["a==1"], False),
            (None, True, ["a==1"], False),
            (None, False, ["a==1"], False)
        ];
        for (i, (marker, venv_exists, query, expected)) in enumerate(cases) {
            venv_dir = project_dir / ".jac" / f"venv{i}";
            if venv_exists {
                venv_dir.mkdir(parents=True);
            }
            if marker is not None {
                write_venv_deps_marker(venv_dir, marker);
            }
            assert venv_deps_satisfied(venv_dir, query) == expected , (
                i,
                marker,
                query
            );
        }
    } finally {
        shutil.rmtree(tmp, ignore_errors=True);
    }
}

test "install_specs honors the sealed-venv marker" {
    # The marker is written only by the seal (pack_jab), never by a local
    # install. A matching marker must return before ensure_venv, which would
    # classify the interpreter-less sealed venv as corrupted and delete it;
    # everything else keeps today's behavior, including never writing the
    # marker locally.
    cases = [
        ("match skips pip", ["b==2", "a==1"], ["a==1", "b==2"], [], False),
        ("stale runs pip", ["requests>=2.27.0"], ["requests>=2.28.0"], [], True),
        (
            "dry run ignores match",
            ["requests>=2.28.0"],
            ["requests>=2.28.0"],
            ["--dry-run"],
            True
        ),
        ("local install writes no marker", None, ["requests>=2.28.0"], [], True)
    ];
    for (name, marker, specs, flags, expect_pip) in cases {
        reset_config();
        (tmp, project_dir) = make_temp_project();
        try {
            config = JacConfig.load(project_dir / "jac.toml");
            venv_dir = config.get_venv_dir();
            if marker is not None {
                venv_dir.mkdir(parents=True);
                write_venv_deps_marker(venv_dir, marker);
            }
            python = PythonProvider();
            with patch("jaclang.project.providers.ensure_venv") as mock_ev, patch.object(
                PythonProvider, "_run_project_pip"
            ) as mock_pip {
                mock_pip.return_value = (0, "Successfully installed", "");
                result = python.install_specs(
                    config, specs, InstallContext(install_flags=flags)
                );
            }
            assert result is True , name;
            assert mock_pip.called == expect_pip , (name, mock_pip.call_count);
            assert mock_ev.called == expect_pip , name;
            assert (venv_dir / VENV_DEPS_MARKER).exists()
                == (marker is not None) , name;
            if marker is not None {
                assert venv_dir.exists() , name;
            }
        } finally {
            shutil.rmtree(tmp, ignore_errors=True);
            reset_config();
        }
    }
}

test "jac install keeps a sealed venv when jac.lock pins differ" {
    import from jaclang.packages.commands { install_project }
    import from jaclang.packages.lock { Lockfile, digest_of }
    import from jaclang.packages.install { write_lock }
    reset_config();
    (tmp, project_dir) = make_temp_project();
    saved = {k: os.environ.get(k) for k in ("PIP_NO_INDEX", "PIP_FIND_LINKS")};
    try {
        config = JacConfig.load(project_dir / "jac.toml");
        specs = ["requests>=2.28.0"];
        write_lock(
            config,
            Lockfile(
                pypi_resolved=["requests==0.0.0.unavailable"],
                pypi_inputs=digest_of(sorted(specs))
            )
        );
        venv_dir = config.get_venv_dir();
        site = venv_dir / "lib" / "python3.12" / "site-packages";
        site.mkdir(parents=True);
        (site / "sealed.py").write_text("SEALED = True\n");
        write_venv_deps_marker(venv_dir, specs);
        os.environ["PIP_NO_INDEX"] = "1";
        os.environ["PIP_FIND_LINKS"] = str(Path(tmp) / "no-wheels");
        assert install_project(config, skip_npm=True) == 0;
        assert (site / "sealed.py").exists();
        assert venv_deps_satisfied(venv_dir, specs);
    } finally {
        for (k, v) in saved.items() {
            if v is None {
                os.environ.pop(k, None);
            } else {
                os.environ[k] = v;
            }
        }
        shutil.rmtree(tmp, ignore_errors=True);
        reset_config();
    }
}

test "jac install refuses jaclang as a PyPI dependency and installs nothing" {
    import from contextlib { redirect_stderr }
    import from io { StringIO }
    import from jaclang.packages.commands { install_project }
    import from tests.packages.fixture_registry { package_toml, write_tree }
    reset_config();
    (tmp, project_dir) = make_temp_project();
    original_cwd = os.getcwd();
    try {
        write_tree(
            Path(tmp) / "left",
            {
                "jac.toml": package_toml("local/left", "1.0.0", ["mod"]),
                "mod.jac": "def ok -> bool { return True; }\n"
            }
        );
        toml = project_dir / "jac.toml";
        toml.write_text(
            toml.read_text().replace(
                'requests = ">=2.28.0"', 'requests = ">=2.28.0"\njaclang = ">=0.16.7"'
            )
                + '\n[dependencies]\n"local/left" = { path = "../left" }\n'
        );
        config = JacConfig.load(toml);
        errors = StringIO();
        with redirect_stderr(errors) {
            rc = install_project(config, skip_npm=True);
        }
        assert rc == 1;
        assert "'jaclang' is the Jac toolchain itself" in errors.getvalue() , errors.getvalue();
        assert not config.get_venv_dir().exists() , "nothing may be installed";
        assert not config.get_build_dir().exists() , "no Jac package may be mounted either";
        assert not (project_dir / "jac.lock").exists();

        # A named install is refused the same way, before it touches anything.
        os.chdir(project_dir);
        reset_config();
        before = toml.read_text();
        errors = StringIO();
        with redirect_stderr(errors) {
            named_rc = proj_cmds.install(pypi=True, packages=["jaclang>=0.16.7"]);
        }
        assert named_rc == 1 , errors.getvalue();
        assert "'jaclang' is the Jac toolchain itself" in errors.getvalue();
        assert toml.read_text() == before , "jac.toml must not record it";
        assert not config.get_venv_dir().exists();
    } finally {
        os.chdir(original_cwd);
        shutil.rmtree(tmp, ignore_errors=True);
        reset_config();
    }
}

test "standalone pip ignores inherited Python paths and user site" {
    import from jaclang.project.pyvenv { pip_env }
    inherited = {
        "JAC_STANDALONE": "1",
        "PYTHONPATH": "/foreign/site",
        "PYTHONHOME": "/foreign/python",
        "PYTHONUSERBASE": "/foreign/user",
        "PIP_INDEX_URL": "https://example.invalid/simple"
    };
    with patch.dict(os.environ, inherited, clear=True) {
        env = pip_env();
        assert "PYTHONPATH" not in env;
        assert "PYTHONHOME" not in env;
        assert "PYTHONUSERBASE" not in env;
        assert env["PYTHONNOUSERSITE"] == "1";
        assert env["PIP_INDEX_URL"] == inherited["PIP_INDEX_URL"];
        assert os.environ["PYTHONPATH"] == "/foreign/site";
        os.environ.pop("JAC_STANDALONE");
        assert pip_env()["PYTHONPATH"] == "/foreign/site";
    }
}
