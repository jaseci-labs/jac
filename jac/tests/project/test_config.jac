"""Tests for jaclang.project.config module."""

import os;
import shutil;
import tempfile;
import tomllib;
import from pathlib { Path }
import from tempfile { TemporaryDirectory, NamedTemporaryFile }
import from jaclang.project.config {
    JacConfig,
    find_project_root,
    get_config,
    get_config_for_path,
    get_explicit_config,
    interpolate_env_vars,
    is_in_project,
    serialize_toml,
    set_config
}
import jaclang.project.config as config_mod;

glob FIXTURE_BASE = str(Path(__file__).parent / "fixtures"),
     JAC_TOML_CONTENT = "[project]\nname = \"test-project\"\nversion = \"0.1.0\"\ndescription = \"A test project\"\nentry-point = \"main\"\n\n[dependencies.pypi]\nrequests = \">=2.28.0\"\n\n[dev-dependencies.pypi]\npytest = \">=8.0.0\"\n\n[run]\nmain = true\ncache = true\n\n[scripts]\ntest = \"jac test\"\n",
     MAIN_JAC_CONTENT = "\"\"\"Test main file.\"\"\"\n\nwith entry {\n    print(\"Hello, World!\");\n}\n",
     BASE_TOML = "[project]\nname = \"jactastic\"\n\n[serve]\nport = 8090\n\n[client]\n\n[dependencies.npm]\njac-client-node = \"1.0.4\"\n\n[dev-dependencies.pypi]\nwatchdog = \">=3.0\"\n",
     PROD_TOML = "[serve]\nport = 80\n\n[client]\nminify = true\n\n[byllm]\ndefault_model = \"gpt-4\"\n",
     LOCAL_TOML = "[serve]\nport = 9000\n\n[run]\ncache = false\n",
     FULL_TOML = "\n[project]\nname = \"full-project\"\nversion = \"1.2.3\"\ndescription = \"A full project\"\nauthors = [\"Jane Doe <jane@example.com>\"]\nlicense = \"MIT\"\nentry-point = \"app\"\n\n[dependencies.pypi]\nnumpy = \">=1.24.0\"\npandas = \">=2.0.0\"\n\n[run]\nsession = \"my_session\"\nmain = false\ncache = false\n\n[build]\ndir = \".jac\"\n\n[test]\ndirectory = \"tests\"\nverbose = true\nfail_fast = true\nmax_failures = 5\n\n[serve]\nport = 9000\n\n[cache]\nenabled = false\ndir = \".cache\"\n\n[scripts]\nstart = \"jac run app.jac\"\nlint = \"jac lint . --fix\"\n\n[byllm]\ndefault_model = \"gpt-4\"\ntemperature = 0.7\n\n[environments.development]\n[environments.development.serve]\nport = 3000\n\n[environments.production]\n[environments.production.serve]\nport = 8000\n";

"""Identity helper: routes duck-typed values past the checker."""
def _as_any(v: any) -> any {
    return v;
}

"""Create a temporary project directory with jac.toml."""
def make_temp_project(temp_dir: Path) -> Path {
    project_dir = temp_dir / "test_project";
    project_dir.mkdir();
    jac_toml = project_dir / "jac.toml";
    jac_toml.write_text(JAC_TOML_CONTENT);
    src_dir = project_dir / "src";
    src_dir.mkdir();
    main_jac = src_dir / "main.jac";
    main_jac.write_text(MAIN_JAC_CONTENT);
    return project_dir;
}

"""Write base, prod, and local TOML files into project_dir."""
def write_multi_profile(project_dir: Path) {
    (project_dir / "jac.toml").write_text(BASE_TOML);
    (project_dir / "jac.prod.toml").write_text(PROD_TOML);
    (project_dir / "jac.local.toml").write_text(LOCAL_TOML);
}

"""Read a dotted path from a config: attributes, then dict keys. `files` lists
the config files relative to the project root (a file outside it keeps its full
path, marked); a path that is not there reads as "<missing>"."""
def _at(cfg: any, path: str) -> any {
    if path == "files" {
        base_dir = cfg.project_root;
        return None
            if cfg.config_files is None
            else [
                f.relative_to(base_dir).as_posix()
                    if base_dir is not None
                        and f.is_absolute()
                        and f.is_relative_to(base_dir)
                    else f"{f} (outside {base_dir})" for f in cfg.config_files
            ];
    }
    at = cfg;
    for part in path.split(".") {
        if isinstance(at, dict) {
            if part not in at {
                return "<missing>";
            }
            at = at[part];
        } elif hasattr(at, part) {
            at = getattr(at, part);
        } else {
            return "<missing>";
        }
    }
    return at;
}

"""Every path whose value differs from what the row wants, as path -> got."""
def _off(cfg: any, want: dict[str, any]) -> dict[str, any] {
    return {
        path: _at(cfg, path)
        for path in want
        if _at(cfg, path) != want[path]
    };
}

"""Write each file into a fresh project dir (keyed by name) and return the dir."""
def _project_with(tmpdir: str, files: dict[str, str]) -> Path {
    project_dir = make_temp_project(Path(tmpdir));
    for name in files {
        (project_dir / name).write_text(files[name]);
    }
    return project_dir;
}

# ===========================================================================
# ${VAR} interpolation
# ===========================================================================
test "interpolate_env_vars expands, defaults and refuses as asked" {
    import from unittest.mock { patch }
    config_mod._config = None;
    pod = {"POD_VAR": "from-pod"};
    # (value, the environment to read (None: the process's), result, or a
    # ValueError whose text the raised error must contain)
    rows: list[any] = [
        ("prefix-${TEST_VAR}-suffix", None, "prefix-hello-suffix"),
        ("${NONEXISTENT_VAR:-default_value}", None, "default_value"),
        ("${MY_VAR:-default}", None, "actual"),
        ("http://${HOST}:${PORT}/api", None, "http://localhost:8080/api"),
        ("${REQUIRED_VAR}", None, ValueError("REQUIRED_VAR is not set")),
        (
            "${MY_SECRET:?Secret must be configured}",
            None,
            ValueError("Secret must be configured")
        ),
        (123, None, 123),
        (None, None, None),
        # A given environment replaces the process one.
        ("${POD_VAR}", pod, "from-pod"),
        ("${JAC_PROCESS_ONLY:-fallback}", pod, "fallback"),
        ("echo ${1}", pod, "echo ${1}"),
        (
            "${JAC_PROCESS_ONLY}",
            pod,
            ValueError("Environment variable JAC_PROCESS_ONLY is not set")
        ),
        (
            "${JAC_PROCESS_ONLY:?pods need it}",
            pod,
            ValueError("JAC_PROCESS_ONLY is required: pods need it")
        ),
        ("${POD_VAR:+on}", pod, ValueError("Unsupported form ${POD_VAR:+on}")),
        ("${POD_VAR:0:3}", pod, ValueError("Unsupported form ${POD_VAR:0:3}")),
        ("${POD_VAR-default}", pod, ValueError("Unsupported form ${POD_VAR-default}")),
        ("${POD_VAR?msg}", pod, ValueError("Unsupported form ${POD_VAR?msg}")),
        ("echo ${1:+on}", pod, "echo ${1:+on}"),
        ("echo ${#arr[@]}", pod, "echo ${#arr[@]}")
    ];
    process = {
        "TEST_VAR": "hello",
        "MY_VAR": "actual",
        "HOST": "localhost",
        "PORT": "8080",
        "JAC_PROCESS_ONLY": "from-process"
    };
    wrong: dict[str, any] = {};
    with patch.dict(os.environ, process) {
        for name in ["NONEXISTENT_VAR", "REQUIRED_VAR", "MY_SECRET"] {
            os.environ.pop(name, None);
        }
        for (i, (value, environ, want)) in enumerate(rows) {
            got: any = None;
            try {
                got = interpolate_env_vars(_as_any(value))
                    if environ is None
                    else interpolate_env_vars(_as_any(value), environ);
            } except ValueError as e {
                got = e;
            }
            ok = (isinstance(got, ValueError) and str(want) in str(got))
                if isinstance(want, ValueError)
                else (not isinstance(got, ValueError) and got == want);
            if not ok {
                wrong[f"{i} {value!r}"] = repr(got);
            }
        }
    }
    assert wrong == {} , wrong;
}

test "config load records the references it could not resolve" {
    config_mod._config = None;
    var_name = "JAC_TEST_UNRESOLVED";
    base = "[project]\nname = \"test-project\"\n\n";
    cases = [
        (
            "a bare reference",
            f"[scale.secrets]\nKEY = \"${{{var_name}}}\"\n",
            [("scale.secrets.KEY", False, "", False)]
        ),
        (
            "a required reference",
            f"[scale.secrets]\nKEY = \"${{{var_name}:?export it}}\"\n",
            [("scale.secrets.KEY", True, "export it", False)]
        ),
        ("a default", f"[scale.secrets]\nKEY = \"${{{var_name}:-x}}\"\n", []),
        (
            "a shell positional, which is not a variable name",
            "[scripts]\ngreet = \"sh -c 'echo ${1}'\"\n",
            []
        ),
        (
            "a reference inside a list",
            f"[serve]\ncors_origins = [\"${{{var_name}}}\"]\n",
            [("serve.cors_origins[0]", False, "", False)]
        ),
        (
            "a reference under an app",
            "[apps.web]\nkind = \"web-app\"\nentry-point = \"main\"\n"
                + f"[apps.web.dependencies.npm]\npkg = \"${{{var_name}}}\"\n",
            [("apps.web.dependencies.npm.pkg", False, "", False)]
        ),
        (
            "an alternate-value form, which jac does not read",
            f"[scale.secrets]\nKEY = \"${{{var_name}:+on}}\"\n",
            [("scale.secrets.KEY", False, "", True)]
        ),
        (
            "a substring form, which jac does not read",
            f"[scale.secrets]\nKEY = \"${{{var_name}:0:3}}\"\n",
            [("scale.secrets.KEY", False, "", True)]
        )
    ];
    previous = os.environ.pop(var_name, None);
    try {
        for (label, extra, expected) in cases {
            with TemporaryDirectory() as tmpdir {
                toml_path = Path(tmpdir) / "jac.toml";
                toml_path.write_text(base + extra);
                config = JacConfig.load(toml_path);
                got = [
                    (ref.path, ref.required, ref.message, ref.unsupported)
                    for ref in config.unresolved
                ];
                assert got == expected , f"{label}: {got}";
                for ref in config.unresolved {
                    assert ref.var == var_name , label;
                }
            }
        }
    } finally {
        if previous is not None {
            os.environ[var_name] = previous;
        }
    }
}

# ===========================================================================
# Finding the project
# ===========================================================================
test "find_project_root climbs from a dir or a file to the nearest jac.toml" {
    config_mod._config = None;
    with TemporaryDirectory() as tmpdir {
        project = make_temp_project(Path(tmpdir));
        (project / "src" / "submodule").mkdir();
        empty = Path(tmpdir) / "empty";
        empty.mkdir();
        rows = [
            (project, project),
            (project / "src" / "submodule", project),
            (project / "src" / "main.jac", project),
            (empty, None)
        ];
        for (start, want) in rows {
            found = find_project_root(start);
            got = None if found is None else (found[0].resolve(), found[1].resolve());
            expected = None
                if want is None
                else (want.resolve(), (want / "jac.toml").resolve());
            assert got == expected , f"{start}: {got}";
        }
        original_cwd = os.getcwd();
        try {
            os.chdir(project);
            assert is_in_project() is True;
            os.chdir(Path(tmpdir));
            assert is_in_project() is False;
        } finally {
            os.chdir(original_cwd);
        }
    }
}

test "get_config_for_path is cwd-independent (file-anchored)" {
    config_mod._config = None;
    config_mod._config_explicit = False;
    config_mod._config_by_root = {};
    with TemporaryDirectory() as tmpdir {
        temp_project = make_temp_project(Path(tmpdir));
        main_jac = temp_project / "src" / "main.jac";
        original_cwd = os.getcwd();
        try {
            # From an unrelated cwd, the file's config still resolves to its own
            # project root -- resolution follows the file, never the process cwd.
            os.chdir(Path(tmpdir));
            config_mod._config = None;
            config_mod._config_by_root = {};
            cfg = get_config_for_path(main_jac);
            assert cfg is not None;
            proj_root = cfg.project_root;
            assert proj_root is not None;
            assert proj_root.resolve() == temp_project.resolve();
        } finally {
            os.chdir(original_cwd);
        }
    }
}

test "get_config_for_path uses nearest jac.toml, never merges ancestors" {
    config_mod._config = None;
    config_mod._config_explicit = False;
    config_mod._config_by_root = {};
    with TemporaryDirectory() as tmpdir {
        parent = Path(tmpdir) / "parent";
        parent.mkdir();
        # Parent enables a non-default lint selection.
        (parent / "jac.toml").write_text(
            "[project]\nname = \"parent\"\n\n[check.lint]\nselect = [\"all\"]\n"
        );
        child = parent / "child";
        child.mkdir();
        # Child has its own jac.toml with NO [check.lint] section.
        (child / "jac.toml").write_text("[project]\nname = \"child\"\n");
        child_file = child / "main.jac";
        child_file.write_text(MAIN_JAC_CONTENT);
        cfg = get_config_for_path(child_file);
        assert cfg is not None;
        proj_root = cfg.project_root;
        assert proj_root is not None;
        assert proj_root.resolve() == child.resolve();
        # Absent [check.lint] in child => built-in default, NOT parent's ["all"].
        assert cfg.check.lint.select == ["default"];
    }
}

test "explicit set_config overrides file-anchored resolution" {
    config_mod._config = None;
    config_mod._config_explicit = False;
    config_mod._config_by_root = {};
    with TemporaryDirectory() as tmpdir {
        temp_project = make_temp_project(Path(tmpdir));
        main_jac = temp_project / "src" / "main.jac";
        pinned = JacConfig();
        try {
            # An explicit override (tests, `jac test`, MCP) wins over the file's
            # own jac.toml so callers can pin a config deterministically.
            set_config(pinned);
            assert get_explicit_config() is pinned;
            assert get_config_for_path(main_jac) is pinned;
        } finally {
            set_config(None);
        }
    }
    # set_config(None) clears the explicit flag.
    assert get_explicit_config() is None;
}

# ===========================================================================
# Loading and parsing
# ===========================================================================
test "the sample jac.toml loads, from its file or by discovery, with every value it sets" {
    config_mod._config = None;
    with TemporaryDirectory() as tmpdir {
        project = make_temp_project(Path(tmpdir));
        want = {
            "project.name": "test-project",
            "project.version": "0.1.0",
            "project.description": "A test project",
            "project.entry_point": "main",
            "pypi_dependencies": {"requests": ">=2.28.0"},
            "pypi_dev_dependencies": {"pytest": ">=8.0.0"},
            "run.main": True,
            "run.cache": True,
            "run.diagnostics": "error",
            "scripts": {"test": "jac test"},
            # Sections the file leaves out keep their defaults.
            "client_errors.verbose": False,
            "client.framework": "react",
            "serve.port": 8000,
            "storage.storage_type": "local",
            "check.exclude": [],
            "_raw_data.serve": "<missing>",
            "project_root": project,
            "toml_path": project / "jac.toml",
            "files": ["jac.toml"],
            "active_profile": ""
        };
        loaded = JacConfig.load(project / "jac.toml");
        assert _off(loaded, want) == {} , _off(loaded, want);
        assert loaded.is_valid() is True and JacConfig().is_valid() is False;
        # Discovery climbs to the project and says when it had to.
        for (start, climbed) in [(project, False), (project / "src", True)] {
            found = JacConfig.discover(start);
            assert found is not None , start;
            assert _off(found, want | {"discovered_from_ancestor": climbed}) == {} , (
                f"{start}: {_off(found, want | {'discovered_from_ancestor': climbed})}"
            );
        }
        assert JacConfig.discover(Path(tmpdir)) is None;
        missing = "";
        try {
            JacConfig.load(Path(tmpdir) / "nonexistent.toml");
        } except FileNotFoundError as e {
            missing = str(e);
        }
        assert missing , "Expected FileNotFoundError for nonexistent file";
    }
}

test "each jac.toml table reads into its config section" {
    serve = "\n[serve]\n";
    rows = [
        (
            "\n[project]\nname = \"minimal\"\n",
            {
                "project.name": "minimal",
                "project.version": "0.1.0",
                # An empty jobs knob means "unset": the per-command test_jobs /
                # check_jobs / fmt_jobs fall through to the shared [dev] jobs,
                # the environment, then auto. A non-empty default would shadow it.
                "dev.test_jobs": "",
                "dev.jobs": "",
                "dev.jaclang_source": ""
            }
        ),
        # on_conflict: absent and typos are the safe default (retry); case and
        # whitespace are normalized so a mis-cased value still means fail-fast.
        (serve + "port = 8000\n", {"serve.on_conflict": "retry"}),
        (serve + "on_conflict = \"fail\"\n", {"serve.on_conflict": "fail"}),
        (serve + "on_conflict = \" Fail \"\n", {"serve.on_conflict": "fail"}),
        (serve + "on_conflict = \"retri\"\n", {"serve.on_conflict": "retry"}),
        (
            "\n[dev]\njaclang_source = \"jac\"\ntest_jobs = \"4\"\n",
            {"dev.jaclang_source": "jac", "dev.test_jobs": "4"}
        ),
        # A bare integer is coerced to str so it flows into the worker count.
        ("\n[dev]\ntest_jobs = 0\n", {"dev.test_jobs": "0"}),
        # A retired key leaves the rest of its table read.
        (
            "\n[build]\ndir = \".out\"\nnative_closure_cap = 8\n",
            {"build.dir": ".out", "build.native_closure_cap": "<missing>"}
        ),
        (
            "[project]\nname = \"v\"\n\n[client_errors]\nverbose = true\n",
            {"client_errors.verbose": True}
        ),
        (
            "[project]\nname = \"fw\"\n\n[client]\nframework = \"preact\"\n",
            {"client.framework": "preact"}
        ),
        (
            FULL_TOML,
            {
                "project.name": "full-project",
                "project.version": "1.2.3",
                "project.description": "A full project",
                "project.license": "MIT",
                "project.entry_point": "app",
                "pypi_dependencies": {"numpy": ">=1.24.0", "pandas": ">=2.0.0"},
                "run.session": "my_session",
                "run.main": False,
                "run.cache": False,
                "build.dir": ".jac",
                "test.directory": "tests",
                "test.verbose": True,
                "test.fail_fast": True,
                "test.max_failures": 5,
                "serve.port": 9000,
                "cache.enabled": False,
                "cache.dir": ".cache",
                "scripts": {"start": "jac run app.jac", "lint": "jac lint . --fix"},
                "plugins.byllm.default_model": "gpt-4",
                "environments.development.serve.port": 3000,
                "environments.production.serve.port": 8000
            }
        )
    ];
    wrong: dict[str, any] = {};
    for (i, (toml_str, want)) in enumerate(rows) {
        config_mod._config = None;
        off = _off(JacConfig.from_toml_str(toml_str), want);
        if off {
            wrong[f"{i} {toml_str.strip().splitlines()[-1]}"] = off;
        }
    }
    assert wrong == {} , wrong;
}

test "get_plugin_config reads a plugin's own top-level table" {
    config_mod._config = None;
    cfg = JacConfig.from_toml_str(
        "\n[project]\nname = \"plugin-test\"\n\n[byllm]\nmodel = \"gpt-4\"\ntemperature = 0.5\n"
    );
    assert cfg.get_plugin_config("byllm") == {"model": "gpt-4", "temperature": 0.5};
    assert JacConfig().get_plugin_config("nonexistent") == {};
    # A [plugins] table is not special-cased into plugin config.
    cfg = JacConfig.from_toml_str(
        "[project]\nname = \"demo\"\n\n[plugins.scale.websocket]\nmax_message_bytes = 1\n"
    );
    assert cfg.get_plugin_config("scale") == {};
}

test "every build-tree dir sits under the build dir" {
    config_mod._config = None;
    rows = [
        ("", "/home/user/myproject", ".jac"),
        ("[build]\ndir = \".build\"\n", "/home/user/myproject", ".build"),
        ("[build]\ndir = \".custom-build\"\n", "/project", ".custom-build")
    ];
    for (build_table, base_dir, build) in rows {
        cfg = JacConfig.from_toml_str("[project]\nname = \"test\"\n\n" + build_table)
            if build_table
            else JacConfig();
        cfg.project_root = Path(base_dir);
        b = Path(base_dir) / build;
        got = (
            cfg.get_build_dir(),
            cfg.get_cache_dir(),
            cfg.get_venv_dir(),
            cfg.get_data_dir(),
            cfg.get_client_dir()
        );
        assert got == (b, b / "cache", b / "venv", b / "data", b / "client") , got;
    }
}

test "add_dependency files each kind in its table; remove_dependency says if it removed" {
    config_mod._config = None;
    git_url = "https://github.com/user/plugin.git";
    rows = [
        (("requests", ">=2.28.0"), {}, "pypi_dependencies.requests", ">=2.28.0"),
        (
            ("pytest", ">=8.0.0"),
            {"dev": True},
            "pypi_dev_dependencies.pytest",
            ">=8.0.0"
        ),
        (
            ("my-plugin", git_url),
            {"dep_type": "pypi-git"},
            "pypi_git_dependencies.my-plugin.git",
            git_url
        ),
        (
            ("react", "^19.0.0"),
            {"dep_type": "npm"},
            "plugin_dependencies.npm.react",
            "^19.0.0"
        )
    ];
    for (args, kwargs, path, want) in rows {
        cfg = JacConfig();
        cfg.add_dependency(*args, **kwargs);
        assert _at(cfg, path) == want , f"{args} {kwargs}: {_at(cfg, path)}";
    }
    cfg = JacConfig();
    cfg.pypi_dependencies["requests"] = ">=2.28.0";
    assert cfg.remove_dependency("requests") is True;
    assert "requests" not in cfg.pypi_dependencies;
    assert cfg.remove_dependency("nonexistent") is False;
}

test "create default toml" {
    config_mod._config = None;
    import from jaclang.project.template_registry {
        get_template_registry,
        initialize_template_registry
    }
    initialize_template_registry();
    registry = get_template_registry();
    template = registry.get_default();
    assert template is not None;
    assert "project" in template.config;
    assert "dependencies" in template.config;
}

# ===========================================================================
# Global config
# ===========================================================================
test "get_config discovers from cwd, returns a set config, and rediscovers when forced" {
    config_mod._config = None;
    with TemporaryDirectory() as tmpdir {
        temp_project = make_temp_project(Path(tmpdir));
        original_cwd = os.getcwd();
        try {
            os.chdir(temp_project);
            discovered = get_config();
            assert discovered is not None and discovered.project.name == "test-project";
            custom = JacConfig();
            custom.project.name = "custom";
            set_config(custom);
            retrieved = get_config();
            assert retrieved is not None and retrieved.project.name == "custom";
            rediscovered = get_config(force_discover=True);
            assert rediscovered is not None;
            assert rediscovered.project.name == "test-project";
        } finally {
            os.chdir(original_cwd);
            set_config(None);
        }
    }
}

"""Test that get_config with start_path discovers config from target directory instead of cwd."""
test "get config with start path" {
    config_mod._config = None;
    with TemporaryDirectory() as tmpdir {
        # Create two separate projects
        project1 = Path(tmpdir) / "project1";
        project1.mkdir();
        (project1 / "jac.toml").write_text(
            "[project]\nname = \"project-one\"\nversion = \"1.0.0\"\n"
        );
        nested_dir = project1 / "src" / "lib";
        nested_dir.mkdir(parents=True);
        project2 = Path(tmpdir) / "project2";
        project2.mkdir();
        (project2 / "jac.toml").write_text(
            "[project]\nname = \"project-two\"\nversion = \"2.0.0\"\n"
        );
        empty_dir = Path(tmpdir) / "empty";
        empty_dir.mkdir();
        original_cwd = os.getcwd();
        try {
            os.chdir(tmpdir);

            # 1. start_path discovers from specified directory
            cfg = get_config(start_path=project1, force_discover=True);
            assert cfg is not None , "Should discover config from project1";
            assert cfg.project.name == "project-one";
            proj_root = cfg.project_root;
            assert proj_root is not None;
            assert proj_root.resolve() == project1.resolve();

            # 2. start_path finds jac.toml in parent directories
            cfg = get_config(start_path=nested_dir, force_discover=True);
            assert cfg is not None , "Should find config in parent dir";
            assert cfg.project.name == "project-one";

            # 3. force_discover=True re-discovers from new location
            cfg = get_config(start_path=project2, force_discover=True);
            assert cfg is not None;
            assert cfg.project.name == "project-two";

            # 4. Without force_discover, returns cached config
            cfg_cached = get_config(start_path=project1);
            assert cfg_cached is not None;
            assert cfg_cached.project.name == "project-two" , "Should return cached config";

            # 5. Returns None when no jac.toml exists
            cfg = get_config(start_path=empty_dir, force_discover=True);
            assert cfg is None , "Should return None for empty dir";

            # 6. start_path overrides cwd
            os.chdir(project1);
            cfg = get_config(start_path=project2, force_discover=True);
            assert cfg is not None;
            assert cfg.project.name == "project-two" , "start_path should override cwd";
        } finally {
            os.chdir(original_cwd);
        }
    }
}

# ===========================================================================
# Merging toml files
# ===========================================================================
test "merging a toml file overlays only what it sets" {
    config_mod._config = None;
    nested_byllm = "[project]\nname = \"test\"\n\n[byllm]\ndefault_model = \"gpt-4\"\n\n[byllm.options]\ntemperature = 0.7\nmax_tokens = 1000\n";
    # (base jac.toml, "" for the sample project; the merged file; values after)
    rows = [
        ("", "[run]\ncache = false\n", {"run.cache": False, "run.main": True}),
        (
            "",
            "[serve]\nport = 9000\n",
            {"serve.port": 9000, "_raw_data.serve.port": 9000}
        ),
        ("", "[project]\nentry-point = \"app\"\n", {"project.entry_point": "app"}),
        (
            "",
            "[check]\nexclude = [\"tests\", \"*_err.jac\"]\n\n[check.lint]\nselect = [\"all\"]\n",
            {"check.exclude": ["tests", "*_err.jac"], "check.lint.select": ["all"]}
        ),
        ("", "[check.lint]\nselect = [\"all\"]\n", {"check.lint.select": ["all"]}),
        (
            "",
            "[byllm]\ndefault_model = \"gpt-4\"\n",
            {"plugins.byllm.default_model": "gpt-4"}
        ),
        (
            "",
            "[byllm]\napi_key = \"${TEST_API_KEY:-default_key}\"\n",
            {"plugins.byllm.api_key": "default_key"}
        ),
        (
            "",
            "[dependencies.pypi]\nnumpy = \">=1.24.0\"\n",
            {"pypi_dependencies": {"requests": ">=2.28.0", "numpy": ">=1.24.0"}}
        ),
        (
            "",
            "[dependencies.pypi]\nrequests = \">=3.0.0\"\n",
            {"pypi_dependencies.requests": ">=3.0.0"}
        ),
        (
            "",
            "[dev-dependencies.pypi]\nruff = \">=0.1.0\"\n",
            {"pypi_dev_dependencies": {"pytest": ">=8.0.0", "ruff": ">=0.1.0"}}
        ),
        (
            "",
            "[scripts]\nbuild = \"jac build\"\n",
            {"scripts": {"test": "jac test", "build": "jac build"}}
        ),
        (
            "",
            "[environments.ci]\n\n[environments.ci.test]\nverbose = true\n",
            {"environments.ci.test.verbose": True}
        ),
        (
            "",
            "[run]\nunknown_key = \"value\"\ncache = false\n",
            {"run.cache": False, "run.unknown_key": "<missing>"}
        ),
        (
            "",
            "[storage]\ntype = \"s3\"\nbase_path = \"/data\"\n",
            {"storage.storage_type": "s3", "storage.base_path": "/data"}
        ),
        ("", "[format]\noutfile = \"out.jac\"\n", {"format.outfile": "out.jac"}),
        (
            "",
            "[dot]\ndepth = 3\ntraverse = true\n",
            {"dot.depth": 3, "dot.traverse": True}
        ),
        (
            "",
            "[cache]\nenabled = false\ndir = \".custom_cache\"\n",
            {"cache.enabled": False, "cache.dir": ".custom_cache"}
        ),
        (
            "",
            "[environment]\ndefault_profile = \"dev\"\n",
            {"environment.default_profile": "dev"}
        ),
        # Plugin tables merge key by key at every depth.
        (
            nested_byllm,
            "[byllm.options]\ntemperature = 0.9\n",
            {
                "plugins.byllm": {
                    "default_model": "gpt-4",
                    "options": {"temperature": 0.9, "max_tokens": 1000}
                }
            }
        ),
        (BASE_TOML, PROD_TOML, {"serve.port": 80, "plugins.client.minify": True})
    ];
    wrong: dict[str, any] = {};
    os.environ.pop("TEST_API_KEY", None);
    for (i, (base, overlay, want)) in enumerate(rows) {
        with TemporaryDirectory() as tmpdir {
            project = _project_with(tmpdir, {"jac.toml": base} if base else {});
            cfg = JacConfig.load(project / "jac.toml");
            (project / "overlay.toml").write_text(overlay);
            cfg.merge_from_toml_file(project / "overlay.toml");
            off = _off(cfg, want | {"files": ["jac.toml", "overlay.toml"]});
            if off {
                wrong[f"{i} {overlay.splitlines()[0]}"] = off;
            }
        }
    }
    assert wrong == {} , wrong;
}

test "merging tracks each file once, skips a missing file and refuses malformed toml" {
    config_mod._config = None;
    with TemporaryDirectory() as tmpdir {
        project = make_temp_project(Path(tmpdir));
        cfg = JacConfig.load(project / "jac.toml");
        overlay = project / "overlay.toml";
        overlay.write_text("[run]\ncache = false\n");
        cfg.merge_from_toml_file(overlay);
        cfg.merge_from_toml_file(overlay);
        cfg.merge_from_toml_file(project / "nonexistent.toml");
        assert _at(cfg, "files") == ["jac.toml", "overlay.toml"] , cfg.config_files;
        assert cfg.serve.port == 8000;
        bad_file = project / "bad.toml";
        bad_file.write_text("this is not valid toml [[[");
        raised = False;
        try {
            cfg.merge_from_toml_file(bad_file);
        } except tomllib.TOMLDecodeError {
            raised = True;
        }
        assert raised , "Expected TOMLDecodeError for malformed TOML";
        # A config built in code has no files until one is merged.
        fresh = JacConfig();
        assert fresh.config_files is None;
        fresh.merge_from_toml_file(overlay);
        assert fresh.config_files == [overlay];
    }
}

test "merge simple sections" {
    import from jaclang.project.config { ServeConfigError }
    config_mod._config = None;
    with TemporaryDirectory() as tmpdir {
        temp_project = make_temp_project(Path(tmpdir));
        cfg = JacConfig.load(temp_project / "jac.toml");
        assert cfg.run.cache is True;
        assert cfg.serve.port == 8000;
        overlay = temp_project / "overlay.toml";
        overlay.write_text(
            "[run]\ncache = false\n\n[serve]\nport = 9000\n\n[serve.limits]\nbacklog = 512\n\n"
            "[serve.auth]\nsession_cookie = true\n"
        );
        cfg.merge_from_toml_file(overlay);
        assert cfg.run.cache is False;
        assert cfg.serve.port == 9000;
        local = temp_project / "jac.local.toml";
        local.write_text(
            "[serve.limits]\nmax_connections = 10\n\n[serve.auth.password]\nmin_length = 12\n"
        );
        cfg.merge_from_toml_file(local);
        assert (cfg.serve.limits.max_connections, cfg.serve.limits.backlog)
            == (10, 512);
        assert cfg.serve.auth
            == {"session_cookie": True, "password": {"min_length": 12}} , cfg.serve.auth;
        local.write_text("[serve]\ngraph_enabled = \"false\"\n");
        try {
            cfg.merge_from_toml_file(local);
            assert False , "a quoted boolean in jac.local.toml was accepted";
        } except ServeConfigError as refused {
            assert "jac.local.toml: [serve] graph_enabled must be true or false"
                in str(refused) , str(refused);
        }
        local.write_text("[serve]\nport = \"x\"\n\n[serve.limits]\nbacklog = true\n");
        try {
            cfg.merge_from_toml_file(local);
            assert False , "two bad values in jac.local.toml were accepted";
        } except ServeConfigError as refused {
            assert str(refused).splitlines()
                == [
                    "jac.local.toml: [serve] port must be an integer, got 'x'",
                    "jac.local.toml: [serve.limits] backlog must be an integer, got True"
                ];
        }
    }
}

# ===========================================================================
# Profiles
# ===========================================================================
test "an in-file profile overlays its tables, follows inherits, and stops at a cycle" {
    import from jaclang.project.config { ServeConfigError }
    project = "[project]\nname = \"test\"\n\n";
    cycle = "[environments.a]\ninherits = \"b\"\n[environments.a.serve]\nport = 1000\n\n[environments.b]\n";
    # (jac.toml after [project], profile to apply, values after)
    rows = [
        # A profile's [serve.limits] merges into the base table, not over it.
        (
            "[serve]\nport = 8000\n\n[serve.limits]\nbacklog = 512\n\n[environments.development]\n[environments.development.serve]\nport = 3000\n\n[environments.development.serve.limits]\nmax_connections = 10\n",
            "development",
            {
                "serve.port": 3000,
                "serve.limits.max_connections": 10,
                "serve.limits.backlog": 512
            }
        ),
        (
            "[serve]\nport = 8000\n\n[environments.base]\n[environments.base.serve]\nport = 9000\n\n[environments.staging]\ninherits = \"base\"\n\n[environments.staging.test]\nverbose = true\n",
            "staging",
            {"serve.port": 9000, "test.verbose": True}
        ),
        ("[serve]\nport = 8000\n", "nonexistent", {"serve.port": 8000}),
        (
            "[build]\ndir = \"base-out\"\n\n[environments.prod]\n[environments.prod.build]\ndir = \"prod-out\"\n",
            "prod",
            {"build.dir": "prod-out"}
        ),
        (
            "[environments.dev]\n[environments.dev.format]\noutfile = \"formatted.jac\"\n",
            "dev",
            {"format.outfile": "formatted.jac"}
        ),
        (
            "[environments.debug]\n[environments.debug.dot]\ndepth = 5\ntraverse = true\n",
            "debug",
            {"dot.depth": 5, "dot.traverse": True}
        ),
        (
            "[environments.ci]\n[environments.ci.cache]\nenabled = false\n",
            "ci",
            {"cache.enabled": False}
        ),
        (
            "[environments.prod]\n[environments.prod.storage]\ntype = \"s3\"\nbase_path = \"/prod-data\"\n",
            "prod",
            {"storage.storage_type": "s3", "storage.base_path": "/prod-data"}
        ),
        (
            "[environments.strict]\n[environments.strict.check.lint]\nselect = [\"all\"]\n",
            "strict",
            {"check.lint.select": ["all"]}
        ),
        (
            "[environments.alt]\n[environments.alt.project]\nentry-point = \"app\"\n",
            "alt",
            {"project.entry_point": "app"}
        ),
        (
            "[dependencies.pypi]\nrequests = \">=2.0\"\n\n[scripts]\ntest = \"jac test\"\n\n[environments.prod]\n[environments.prod.dependencies.pypi]\ngunicorn = \">=21.0\"\n\n[environments.prod.scripts]\nstart = \"jac run --port 80\"\n",
            "prod",
            {
                "pypi_dependencies.gunicorn": ">=21.0",
                "pypi_dependencies.requests": ">=2.0",
                "scripts.start": "jac run --port 80",
                "scripts.test": "jac test"
            }
        ),
        (
            cycle + "inherits = \"a\"\n[environments.b.serve]\nport = 2000\n",
            "a",
            {"serve.port": 1000}
        ),
        (
            cycle
                + "inherits = \"c\"\n[environments.b.serve]\nport = 2000\n\n[environments.c]\ninherits = \"a\"\n[environments.c.serve]\nport = 3000\n",
            "a",
            {"serve.port": 1000}
        )
    ];
    wrong: dict[str, any] = {};
    for (i, (toml_str, profile, want)) in enumerate(rows) {
        config_mod._config = None;
        cfg = JacConfig.from_toml_str(project + toml_str);
        cfg.apply_profile(profile);
        off = _off(cfg, want);
        if off {
            wrong[f"{i} {profile}: {toml_str.splitlines()[0]}"] = off;
        }
    }
    assert wrong == {} , wrong;
    cfg = JacConfig.from_toml_str(
        project + "[environments.broken.serve]\ngraph_enabled = \"false\"\n"
    );
    try {
        cfg.apply_profile("broken");
        assert False , "a quoted boolean in a profile was accepted";
    } except ServeConfigError as refused {
        assert "[environments.broken.serve] graph_enabled must be true or false"
            in str(refused) , str(refused);
    }
}

test "a profile layers jac.toml, then jac.<profile>.toml, then jac.local.toml" {
    multi = {
        "jac.toml": BASE_TOML,
        "jac.prod.toml": PROD_TOML,
        "jac.local.toml": LOCAL_TOML
    };
    infile = "[project]\nname = \"test-project\"\n\n[serve]\nport = 8000\n\n[environments.prod]\n[environments.prod.serve]\nport = 443\n";
    all_three = ["jac.toml", "jac.prod.toml", "jac.local.toml"];
    # (how the config is made, files, profile, values after). "overlay" loads
    # jac.toml and applies the profile; "discover" discovers with the profile.
    rows = [
        (
            "overlay",
            {"jac.local.toml": "[run]\ncache = false\n"},
            None,
            {"run.cache": False, "active_profile": ""}
        ),
        ("overlay", {}, "", {"active_profile": ""}),
        (
            "overlay",
            {"jac.toml": infile, "jac.prod.toml": "[build]\ndir = \"prod-out\"\n"},
            "prod",
            {"build.dir": "prod-out", "serve.port": 443, "active_profile": "prod"}
        ),
        (
            "overlay",
            {
                "jac.toml": "[project]\nname = \"test\"\n\n[serve]\nport = 8000\n",
                "jac.prod.toml": "[serve]\nport = 80\n",
                "jac.local.toml": "[serve]\nport = 9999\n"
            },
            "prod",
            {"serve.port": 9999}
        ),
        (
            "overlay",
            {
                "jac.toml": "[project]\nname = \"test\"\n\n[serve]\nport = 8000\n\n[environments.staging]\n[environments.staging.serve]\nport = 9000\n"
            },
            "staging",
            {"serve.port": 9000, "active_profile": "staging"}
        ),
        (
            "overlay",
            {},
            "nonexistent",
            {"serve.port": 8000, "active_profile": "nonexistent"}
        ),
        ("overlay", {}, "prod", {"active_profile": "prod"}),
        (
            "overlay",
            {
                "jac.toml": "[project]\nname = \"test\"\n",
                "jac.prod.toml": "[serve]\nport = 80\n",
                "jac.local.toml": "[run]\ncache = false\n"
            },
            "prod",
            {"files": all_three}
        ),
        (
            "overlay",
            {
                "jac.toml": "[project]\nname = \"test\"\n\n[test]\nverbose = false\n\n[environments.prod]\n[environments.prod.test]\nverbose = true\n",
                "jac.prod.toml": "[test]\nfail_fast = true\n",
                "jac.local.toml": "[test]\nverbose = false\n"
            },
            "prod",
            {"test.fail_fast": True, "test.verbose": False}
        ),
        ("overlay", multi, "prod", {"serve.port": 9000}),
        (
            "load",
            multi,
            None,
            {
                "project.name": "jactastic",
                "serve.port": 8090,
                "active_profile": "",
                "files": ["jac.toml"]
            }
        ),
        (
            "discover",
            {"jac.toml": infile},
            "prod",
            {"serve.port": 443, "active_profile": "prod"}
        ),
        ("discover", {}, None, {"active_profile": ""}),
        ("discover", multi, None, {"project.name": "jactastic", "active_profile": ""}),
        (
            "discover",
            multi,
            "prod",
            {
                "active_profile": "prod",
                "plugins.byllm.default_model": "gpt-4",
                "plugins.client.minify": True,
                "serve.port": 9000,
                "run.cache": False,
                "files": all_three,
                "plugin_dependencies.npm.jac-client-node": "1.0.4",
                "pypi_dev_dependencies.watchdog": ">=3.0"
            }
        ),
        (
            "discover",
            multi,
            "staging",
            {"active_profile": "staging", "serve.port": 9000, "run.cache": False}
        )
    ];
    wrong: dict[str, any] = {};
    for (i, (via, files, profile, want)) in enumerate(rows) {
        config_mod._config = None;
        with TemporaryDirectory() as tmpdir {
            project = _project_with(tmpdir, files);
            if via == "discover" {
                cfg = JacConfig.discover(project, profile=profile);
            } else {
                cfg = JacConfig.load(project / "jac.toml");
                if via == "overlay" {
                    cfg.apply_profile_overlay(profile);
                }
            }
            off = {"config": None} if cfg is None else _off(cfg, want);
            if off {
                wrong[f"{i} {via} {profile!r} {sorted(files)}"] = off;
            }
        }
    }
    assert wrong == {} , wrong;
    # Without a project root there are no files to layer.
    rootless = JacConfig();
    assert rootless.project_root is None;
    rootless.apply_profile_overlay("prod");
    assert rootless.active_profile == "";
}

# ===========================================================================
# Saving and serializing
# ===========================================================================
test "save preserves special chars and env vars in plugins" {
    # TOML serializer must:
    # 1. Quote table headers with special characters (e.g. //npm.pkg.github.com/)
    # 2. Preserve env var placeholders like ${VAR} without interpolating them
    config_mod._config = None;
    # Set an env var that could be interpolated
    os.environ["TEST_AUTH_TOKEN"] = "secret_value_12345";

    toml_with_special_chars = """[project]
name = "test-special"
version = "1.0.0"

[client.npm.auth."//npm.pkg.github.com/"]
_authToken = "${TEST_AUTH_TOKEN}"

[dependencies.npm]
some-package = "1.0.0"
""";

    with TemporaryDirectory() as tmpdir {
        toml_path = Path(tmpdir) / "jac.toml";
        toml_path.write_text(toml_with_special_chars);
        # Load config
        cfg = JacConfig.load(toml_path);
        # Modify something to trigger save
        cfg.add_dependency("another-package", "2.0.0", dev=False, dep_type="npm");
        cfg.save();
        # Read back saved content
        saved_content = toml_path.read_text();
        # Verify special characters are properly quoted in table header
        assert '"//npm.pkg.github.com/"' in saved_content , (
            "Special chars in table header must be quoted"
        );
        # Verify env var placeholder is preserved (not interpolated)
        assert '${TEST_AUTH_TOKEN}' in saved_content , (
            "Env var placeholder must be preserved, not interpolated"
        );
        assert "secret_value_12345" not in saved_content , (
            "Env var must NOT be interpolated to actual value"
        );
        # Verify the saved TOML is valid and can be reloaded
        cfg2 = JacConfig.load(toml_path);
        assert "another-package" in cfg2.plugin_dependencies["npm"];
    }
}

test "save round-trips inline-table authors and maintainers" {
    # The TOML serializer must emit a list of dicts as an array of inline
    # tables ([{ k = v }]), not Python repr strings. Regression test for
    # authors/maintainers corruption on any config.save().
    config_mod._config = None;
    toml_with_persons = """[project]
name = "person-test"
version = "1.0.0"
authors = [{ name = "Jason Mars", email = "jason@mars.ninja" }]
maintainers = [{ name = "A", email = "a@b.c" }, { name = "D", email = "d@e.f" }]

[dependencies.pypi]
jaclang = ">=0.15.2"
""";
    with TemporaryDirectory() as tmpdir {
        toml_path = Path(tmpdir) / "jac.toml";
        toml_path.write_text(toml_with_persons);
        cfg = JacConfig.load(toml_path);
        # Any dependency change triggers a full re-serialize of the file.
        cfg.add_dependency("rich", ">=13.0.0", dev=False, dep_type="pypi");
        cfg.save();
        saved = toml_path.read_text();
        # Must remain a parseable array of inline tables, not a repr string.
        parsed = tomllib.loads(saved);
        assert parsed["project"]["authors"]
            == [{"name": "Jason Mars", "email": "jason@mars.ninja"}] , "authors must survive save() as inline tables";
        assert parsed["project"]["maintainers"]
            == [{"name": "A", "email": "a@b.c"}, {"name": "D", "email": "d@e.f"}] , "maintainers must survive save() as inline tables";
        # save() must not leave behind a stray empty [plugins] table.
        assert "plugins" not in parsed , "empty [plugins] table must not be emitted";
        assert parsed["dependencies"]["pypi"]["rich"] == ">=13.0.0";
    }
}

test "save preserves comments when adding a dependency" {
    # save() must perform a surgical edit of jac.toml: adding one dependency
    # may not delete user comments, reorder keys, or touch unrelated lines.
    config_mod._config = None;
    commented_toml = """# Top-level note about this project.
[project]
name = "repro"
version = "0.1.0"  # keep in sync with git tags

[dependencies.pypi]
# Pinned <5.0.0 deliberately: bcrypt 5.x breaks our password hashes.
# DO NOT BUMP without migrating the hash format first.
bcrypt = ">=4.0.0,<5.0.0"
""";
    with TemporaryDirectory() as tmpdir {
        toml_path = Path(tmpdir) / "jac.toml";
        toml_path.write_text(commented_toml);
        cfg = JacConfig.load(toml_path);
        cfg.add_dependency("httpx", "~=0.28");
        cfg.save();
        saved = toml_path.read_text();
        assert "# Top-level note about this project." in saved , (
            "full-line comments must survive save()"
        );
        assert "# keep in sync with git tags" in saved , (
            "inline trailing comments must survive save()"
        );
        assert "# DO NOT BUMP without migrating the hash format first." in saved , (
            "comments inside [dependencies] must survive save()"
        );
        assert 'bcrypt = ">=4.0.0,<5.0.0"' in saved , (
            "untouched dependency lines must be preserved verbatim"
        );
        parsed = tomllib.loads(saved);
        assert parsed["dependencies"]["pypi"]["httpx"] == "~=0.28";
        assert parsed["dependencies"]["pypi"]["bcrypt"] == ">=4.0.0,<5.0.0";
    }
}

test "save preserves comments when removing a dependency" {
    # Removing one dependency must delete only that key's line; every comment
    # and unrelated line stays byte-for-byte intact.
    config_mod._config = None;
    commented_toml = """[project]
name = "repro"
version = "0.1.0"

[dependencies.pypi]
# httpx stays on 0.28 until the retry middleware is ported.
httpx = "~=0.28"
# bcrypt 5.x breaks our password hashes.
bcrypt = ">=4.0.0,<5.0.0"

[dev-dependencies.pypi]
# pytest 9 drops the plugin API we rely on.
pytest = ">=8.0.0,<9.0.0"
""";
    with TemporaryDirectory() as tmpdir {
        toml_path = Path(tmpdir) / "jac.toml";
        toml_path.write_text(commented_toml);
        cfg = JacConfig.load(toml_path);
        assert cfg.remove_dependency("httpx");
        cfg.save();
        saved = toml_path.read_text();
        assert "# bcrypt 5.x breaks our password hashes." in saved;
        assert "# pytest 9 drops the plugin API we rely on." in saved;
        assert 'bcrypt = ">=4.0.0,<5.0.0"' in saved;
        assert 'pytest = ">=8.0.0,<9.0.0"' in saved;
        parsed = tomllib.loads(saved);
        assert "httpx" not in parsed["dependencies"]["pypi"];
    }
}

test "serialize_toml preserves arbitrarily deep nested tables" {
    # The canonical serializer must round-trip tables nested 3+ levels deep
    # (e.g. [dependencies.npm.dev]). Regression for the old CLI writer that
    # silently dropped any table below the second level.
    doc = {
        "project": {"name": "deep"},
        "dependencies": {
            "npm": {
                "react": "^19.2.0",
                "dev": {"vite": "^6.4.1", "typescript": "^5.3.3"}
            }
        }
    };
    parsed = tomllib.loads(serialize_toml(doc));
    assert parsed["dependencies"]["npm"]["react"] == "^19.2.0";
    assert parsed["dependencies"]["npm"]["dev"]["vite"] == "^6.4.1" , (
        "deeply nested table must survive serialization"
    );
    assert parsed["dependencies"]["npm"]["dev"]["typescript"] == "^5.3.3";
}

# ===========================================================================
# Uniform ${VAR} interpolation and removed keys
# ===========================================================================
test "interpolation applies to every parsed string" {
    config_mod._config = None;
    os.environ["JAC_TEST_SESSION"] = "sess-42";
    try {
        cfg = JacConfig.from_toml_str(
            "[project]\nname = \"${JAC_TEST_SESSION}\"\n\n"
            "[serve]\nsession = \"${JAC_TEST_SESSION}\"\n\n"
            "[scripts]\nstart = \"jac run --session ${JAC_TEST_SESSION}\"\n\n"
            "[byllm]\nmodel = \"${JAC_TEST_MISSING_VAR:-fallback}\"\n"
        );
        assert cfg.project.name == "sess-42";
        assert cfg.serve.session == "sess-42";
        assert cfg.scripts["start"] == "jac run --session sess-42";
        assert cfg.plugins["byllm"]["model"] == "fallback";
        raw = cfg.get_section("serve");
        assert raw is not None and raw["session"] == "${JAC_TEST_SESSION}" , (
            "the raw view keeps placeholders so saves never leak secrets"
        );
    } finally {
        del os.environ["JAC_TEST_SESSION"];
    }
}

test "serve config carries no routing keys and refuses keys or values it does not know" {
    import from jaclang.project.config { ServeConfigError, apply_table }
    cfg = JacConfig.from_toml_str(
        "[serve]\nport = 8080\nworkers = 4\ncors_origins = \"https://app.example\"\n\n"
        "[serve.timeouts]\ndrain = 30\n"
    );
    assert cfg.serve.port == 8080;
    assert cfg.serve.workers.count == "4";
    assert cfg.serve.cors_origins == ["https://app.example"];
    assert cfg.serve.timeouts.drain == 30.0;
    assert not hasattr(cfg.project, "client_kind");
    for (body, needle) in [
        ('base_route_app = "app"', "[serve] base_route_app has moved to [apps.<name>]"),
        ("grpah_enabled = false", "[serve] has no key 'grpah_enabled'"),
        ('graph_enabled = "false"', "[serve] graph_enabled must be true or false"),
        (
            "[serve.limits]\nmax_connections = true",
            "[serve.limits] max_connections must be an integer"
        ),
        ("[serve.tls]\ncertfile = false", "[serve.tls] certfile must be a string"),
        (
            "[serve.proxy]\ntrusted = \"10.0.0.1\"",
            "[serve.proxy] trusted must be a list of strings"
        ),
        ("zzzz = 1", "[serve] has no key 'zzzz'; its keys are "),
        ("timeouts = 5", "[serve.timeouts] must be a table"),
        (
            "grpah_enabled = false\n[serve.limits]\nmax_connections = true",
            "[serve] has no key 'grpah_enabled'; did you mean 'graph_enabled'?\n"
            "[serve.limits] max_connections must be an integer"
        )
    ] {
        try {
            JacConfig.from_toml_str("[serve]\n" + body + "\n");
            assert False , f"{body!r} was accepted";
        } except ServeConfigError as refused {
            assert needle in str(refused) , str(refused);
        }
    }
    try {
        apply_table(
            cfg.serve,
            {"port": 9100, "timeouts": {"drain": 3}, "limits": {"backlog": True}},
            "serve",
            {}
        );
        assert False , "a bad [serve.limits] value was accepted";
    } except ServeConfigError {
        assert (cfg.serve.port, cfg.serve.timeouts.drain) == (8080, 30.0);
    }
}
