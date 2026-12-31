"""Tests for the jaclang.dist.publish pipeline.

Covers the four new modules added in this branch:
  metadata  — METADATA 2.4 string generation
  record    — RECORD CSV with SHA-256 fingerprints
  wheel_meta — WHEEL file and entry_points.txt generators
  sources   — source-file collector
  builder   — WheelBuilder end-to-end (wheel + sdist)
"""

import hashlib;
import base64;
import csv;
import io;
import tarfile;
import tomllib;
import zipfile;
import json;
import sys;
import tempfile;
import shutil;
import from pathlib { Path }
import from jaclang.project.config { JacConfig }
import from jaclang.dist.publish.metadata {
    normalize_package_name,
    normalize_constraint,
    generate_metadata,
    generate_pyproject_toml
}
import from jaclang.dist.publish.record { record_entry_from_bytes, generate_record }
import from jaclang.dist.publish.wheel_meta {
    generate_wheel_file,
    generate_entry_points,
    wheel_filename,
    dist_info_dirname,
    sdist_filename
}
import from jaclang.dist.publish.sources {
    SourceFile,
    read_source_file,
    collect_source_files
}
import from jaclang.dist.publish.builder { WheelBuilder }
import from jaclang.dist.publish.runtime_vendor { scan_jaclang_imports }
import from jaclang.dist.publish.wheel_archive { write_wheel }


# Helpers --------------------------------------------------------------------------
"""Identity helper: routes duck-typed values past the checker."""
def _as_any(v: any) -> any {
    return v;
}

def sha256_b64(data: bytes) -> str {
    b64 = _as_any(base64.urlsafe_b64encode(hashlib.sha256(data).digest()).rstrip(b"="));
    return f"sha256={b64.decode('ascii')}";
}

def scaffold_pkg(pkg_dir: Path, name: str = "mypkg") {
    pkg = pkg_dir / name;
    pkg.mkdir(exist_ok=True);
    (pkg / "__init__.jac").write_text(f"# {name}\n");
    (pkg / "core.jac").write_text("# core\n");
}

def pkg_config_with_include(
    pkg_dir: Path, name: str = "mypkg", version: str = "1.0.0"
) -> JacConfig {
    toml = '[project]\nname = "'
        + name
        + '"\nversion = "'
        + version
        + '"\nrequires-python = ">=3.11"\n\n[project.include]\npackages = ["'
        + name
        + '"]\n';
    cfg = JacConfig.from_toml_str(toml);
    cfg.project_root = pkg_dir;
    return cfg;
}

"""Scaffold mypkg with a compressible package-data file and return its config."""
def scaffold_pkg_with_data(pkg_dir: Path) -> JacConfig {
    scaffold_pkg(pkg_dir);
    (pkg_dir / "mypkg" / "guide.txt").write_text(
        "Jac wheels carry package data like this guide.\n" * 200
    );
    cfg = JacConfig.from_toml_str(
        '[project]\nname = "mypkg"\nversion = "1.0.0"\nrequires-python = ">=3.11"\n\n'
            + '[project.include]\npackages = ["mypkg"]\n\n'
            + '[project.include.data]\n"mypkg" = ["*.txt"]\n'
    );
    cfg.project_root = pkg_dir;
    return cfg;
}

"""Assert every wheel entry is deflated at the fixed timestamp and RECORD matches the members."""
def assert_deflated_wheel(wheel: bytes, record_path: str) {
    with zipfile.ZipFile(io.BytesIO(wheel)) as zf {
        for info in zf.infolist() {
            assert info.compress_type == zipfile.ZIP_DEFLATED , f"{info.filename} uses "
            f"compression method {info.compress_type}, expected ZIP_DEFLATED";
            assert info.date_time == (2016, 1, 1, 0, 0, 0) , f"{info.filename} lost the "
            f"fixed timestamp: {info.date_time}";
        }
        guide = zf.getinfo("mypkg/guide.txt");
        assert guide.compress_size < guide.file_size , f"compressible package data must "
        f"shrink: {guide.compress_size} >= {guide.file_size}";
        record_text = zf.read(record_path).decode("utf-8");
        rows: list[list[str]] = [
            r
            for r in csv.reader(io.StringIO(record_text))
            if r
        ];
        recorded = {row[0]: row[1:] for row in rows};
        assert set(recorded) == set(zf.namelist()) , f"RECORD paths {sorted(recorded)} "
        f"!= members {sorted(zf.namelist())}";
        assert recorded[record_path] == ["", ""];
        for name in zf.namelist() {
            if name == record_path {
                continue;
            }
            data = zf.read(name);
            assert recorded[name] == [sha256_b64(data), str(len(data))] , f"RECORD row "
            f"for {name} does not match its contents";
        }
    }
}

"""Rebuild a wheel through the sdist's bundled backend with a stdlib-only Python."""
def rebuild_from_sdist(builder: WheelBuilder, work_dir: Path) -> Path {
    import subprocess;
    extract = work_dir / "extract";
    with tarfile.open(fileobj=io.BytesIO(builder.build_sdist()), mode="r:gz") as tf {
        tf.extractall(path=str(extract), filter="data");
    }
    sdist_root = next(extract.iterdir());
    out_dir = work_dir / "rebuilt";
    out_dir.mkdir();
    result = subprocess.run(
        [
            sys.executable,
            "-I",
            "-c",
            "import sys; sys.path.insert(0, '.'); import _jac_build; "
                + f"print(_jac_build.build_wheel({str(out_dir)!r}))",

        ],
        capture_output=True,
        text=True,
        cwd=str(sdist_root),
    );
    assert result.returncode == 0 , result.stderr;
    rebuilt = out_dir / result.stdout.strip();
    assert rebuilt.exists();
    return rebuilt;
}

"""Write `files` (path relative to `base_dir` -> text) under `base_dir`."""
def _write(base_dir: Path, files: dict[str, str]) {
    for (name, text) in files.items() {
        (base_dir / name).parent.mkdir(parents=True, exist_ok=True);
        (base_dir / name).write_text(text);
    }
}

"""A config for project `name`: `listed` lists it as a package, otherwise the
project root is the package (flat layout). `extra` is appended to the toml."""
def _config(base_dir: Path, name: str, listed: bool, extra: str = "") -> JacConfig {
    if listed {
        return pkg_config_with_include(base_dir, name);
    }
    cfg = JacConfig.from_toml_str(
        '[project]\nname = "' + name + '"\nversion = "0.1.0"\n' + extra
    );
    cfg.project_root = base_dir;
    return cfg;
}

# metadata --------------------------------------------------------------------------
"""Each generated file carries what its config declares. A list names texts the
file must contain; a string is the exact text."""
test "generated metadata files carry what the config declares" {
    meta = generate_metadata(
        JacConfig.from_toml_str(
            '[project]\nname = "mypkg"\nversion = "1.2.3"\nrequires-python = ">=3.11"\nlicense = "MIT"\n\n[dependencies.pypi]\nrequests = ">=2.28.0"\nnumpy = "^1.24.0"\n\n[optional-dependencies.video]\nopencv-python-headless = ">=4.0"\n'
        )
    );
    classifiers = "\n".join(
        [
            l
            for l in generate_metadata(
                JacConfig.from_toml_str(
                    '[project]\nname = "mypkg"\nversion = "1.0.0"\nclassifiers = [\n  "Programming Language :: Python :: 3",\n  "License :: OSI Approved :: MIT License",\n  "Framework :: Jac",\n]\n'
                )
            ).splitlines()
            if l.startswith("Classifier:")
        ]
    );
    # One config covers the tables, optional and dev dependencies, and quotes that
    # need escaping in the license, keywords and classifiers.
    pyproject = generate_pyproject_toml(
        JacConfig.from_toml_str(
            '[project]\nname = "mypkg"\nversion = "1.2.3"\nrequires-python = ">=3.11"\n'
            'license = "MIT \\"Modified\\""\n'
            'keywords = ["key\\"word"]\n'
            'classifiers = ["Dev :: \\"Alpha\\""]\n\n'
            '[dependencies.pypi]\nrequests = ">=2.28"\n\n'
            '[optional-dependencies.video]\nopencv = ">=4.0"\n\n'
            '[dev-dependencies.pypi]\npytest = ">=7.0"\n'
        )
    );
    tomllib.loads(pyproject);  # raises TOMLDecodeError on any invalid TOML
    wheel_file = generate_wheel_file();
    entry_points = generate_entry_points(
        JacConfig.from_toml_str(
            '[project]\nname = "p"\nversion = "1.0.0"\n\n[entrypoints.scripts]\nmycli = "p.cli:main"\n\n[entrypoints.jac]\nplugin = "p:Plugin"\n'
        )
    );
    rows: list[any] = [
        (
            "METADATA",
            meta,
            [
                "Metadata-Version: 2.4",
                "Name: mypkg",
                "Version: 1.2.3",
                "Requires-Python: >=3.11",
                "License-Expression: MIT",
                "Requires-Dist: requests>=2.28.0",
                # a caret constraint, normalised
                "Requires-Dist: numpy>=1.24.0,<2.0.0",
                "Provides-Extra: video",
                'opencv-python-headless>=4.0; extra == "video"'
            ]
        ),
        (
            "METADATA classifiers, in order",
            classifiers,
            "Classifier: Programming Language :: Python :: 3\n"
            "Classifier: License :: OSI Approved :: MIT License\n"
            "Classifier: Framework :: Jac"
        ),
        (
            "pyproject.toml",
            pyproject,
            [
                'build-backend = "_jac_build"',
                "requires = []",
                'name = "mypkg"',
                'version = "1.2.3"',
                "[project.optional-dependencies]",
                "video = [",
                "opencv",
                "dev = [",
                "pytest"
            ]
        ),
        (
            "WHEEL",
            wheel_file,
            ["Wheel-Version: 1.0", "Root-Is-Purelib: true", "Tag: py3-none-any"]
        ),
        (
            "entry_points.txt",
            entry_points,
            ["[console_scripts]", "[jac]", "mycli = p.cli:main"]
        )
    ];
    wrong: dict[str, any] = {};
    for (label, text, want) in rows {
        if isinstance(want, str) {
            if text != want {
                wrong[label] = text;
            }
        } elif any([w not in text for w in want]) {
            wrong[label] = [
                w
                for w in want
                if w not in text
            ];
        }
    }
    assert not wrong , wrong;
    assert wheel_file.endswith("\n");
}

test "names, file names and version constraints are normalised" {
    import from jaclang.dist.publish.py_imports { wheel_module_name }
    cfg = JacConfig.from_toml_str(
        '[project]\nname = "mypkg"\nversion = "2.0.0"\nrequires-python = ">=3.11"\n'
    );
    dotted = JacConfig.from_toml_str('[project]\nname = "My.Pkg"\nversion = "1.0.0"\n');
    rows: list[any] = [
        (normalize_package_name, "My_Pkg.Name", "my-pkg-name"),
        (normalize_package_name, "JAC--Lang", "jac-lang"),
        (normalize_constraint, "^1.2.3", ">=1.2.3,<2.0.0"),
        (normalize_constraint, "^0.7.1", ">=0.7.1,<0.8.0"),
        (normalize_constraint, "~1.2", ">=1.2.0,<1.3.0"),
        (normalize_constraint, "*", ""),
        (normalize_constraint, ">=1.0", ">=1.0"),
        (wheel_module_name, "pkg/mod.py", "pkg.mod"),
        (wheel_module_name, "pkg/sub/mod.py", "pkg.sub.mod"),
        (wheel_module_name, "pkg/__init__.py", "pkg"),
        (wheel_filename, cfg, "mypkg-2.0.0-py3-none-any.whl"),
        (dist_info_dirname, cfg, "mypkg-2.0.0.dist-info"),
        # Regression: dots and uppercase were left in the sdist name.
        (sdist_filename, dotted, "my_pkg-1.0.0.tar.gz")
    ];
    wrong: dict[str, any] = {};
    for (i, (fn, arg, want)) in enumerate(rows) {
        got = fn(arg);
        if got != want {
            wrong[f"{i} {fn.__name__}"] = got;
        }
    }
    assert not wrong , wrong;
}

# record --------------------------------------------------------------------------
test "RECORD rows carry each file's sha256 and size, then RECORD itself" {
    data = b"hello jac";
    `entry = record_entry_from_bytes("pkg/main.jac", data);
    assert `entry.path == "pkg/main.jac";
    assert `entry.hash_value == sha256_b64(data);
    assert `entry.size == len(data);
    assert "=" not in `entry.hash_value[len("sha256="):];

    record_path = "pkg-1.0.dist-info/RECORD";
    text = generate_record([record_entry_from_bytes("f.jac", b"x")], record_path);
    rows = [
        r
        for r in csv.reader(io.StringIO(text))
        if r
    ];
    assert rows[-1] == [record_path, "", ""];
    assert "\r\n" not in text;
}

test "the builders refuse a config without a package section or project root" {
    no_root = JacConfig.from_toml_str("[project]\nname = \"p\"\nversion = \"1.0.0\"\n");
    def build(cfg: JacConfig, base_dir: (Path | None)) -> bytes {
        return WheelBuilder(config=cfg, project_root=base_dir).build();
    }
    with tempfile.TemporaryDirectory() as tmpdir {
        no_pkg = JacConfig();
        no_pkg.project_root = Path(tmpdir);
        rows: list[any] = [
            ("generate_metadata, no [project]", generate_metadata, [JacConfig()]),
            ("collect_source_files, no root", collect_source_files, [no_root]),
            ("collect_source_files, no [project]", collect_source_files, [no_pkg]),
            ("build, no [project]", build, [JacConfig(), Path(tmpdir)]),
            ("build, no root", build, [no_root, None])
        ];
        accepted: list[str] = [];
        for (label, fn, args) in rows {
            try {
                fn(*args);
            } except ValueError {
                continue;
            }
            accepted.append(label);
        }
        assert not accepted , accepted;
    }
}

# sources --------------------------------------------------------------------------
test "read_source_file returns preloaded content and reads from disk" {
    sf_mem = SourceFile(wheel_path="x.jac", content=b"data");
    assert read_source_file(sf_mem) == b"data";

    tmpdir = tempfile.mkdtemp();
    try {
        f = Path(tmpdir) / "t.jac";
        f.write_bytes(b"original");
        sf_disk = SourceFile(wheel_path="t.jac", source_path=f);
        assert read_source_file(sf_disk) == b"original";
    } finally {
        shutil.rmtree(tmpdir, ignore_errors=True);
    }
}

"""collect_source_files packs a listed package, or the project root as a package
named after the project (flat layout). Build artifacts, tests and the docs,
examples and scripts dirs stay out; a flat package without __init__.jac gets a
synthesized __init__.py. Each row lists every wheel path collected."""
test "collect_source_files picks the files a wheel ships" {
    pyc = f"main.cpython-{sys.version_info.major}{sys.version_info.minor}.pyc";
    rows: list[any] = [
        (
            "mypkg",
            True,
            {
                "mypkg/main.jac": "# main",
                "mypkg/helper.py": "# py",
                "mypkg/stale.pyc": "\x00",
                f"mypkg/__pycache__/{pyc}": "\x00"
            },
            ["mypkg/helper.py", "mypkg/main.jac"]
        ),
        (
            "mypkg",
            True,
            {"mypkg/main.jac": "# main", "mypkg/tests/fixture.jac": "# fixture"},
            ["mypkg/main.jac"]
        ),
        (
            "flatpkg",
            False,
            {
                "main.jac": "# main\n",
                "helper.py": "# helper\n",
                "tests/test_x.jac": "# test\n"
            },
            ["flatpkg/__init__.py", "flatpkg/helper.py", "flatpkg/main.jac"]
        ),
        ("flatinit", False, {"__init__.jac": "# init\n"}, ["flatinit/__init__.jac"]),
        (
            "flatdeep",
            False,
            {
                "main.jac": "# main\n",
                "utils/tools.jac": "# tools\n",
                "docs/extra.jac": "# extra\n",
                "examples/extra.jac": "# extra\n",
                "scripts/extra.jac": "# extra\n"
            },
            ["flatdeep/__init__.py", "flatdeep/main.jac", "flatdeep/utils/tools.jac"]
        )
    ];
    wrong: dict[str, any] = {};
    for (i, (name, listed, files, want)) in enumerate(rows) {
        with tempfile.TemporaryDirectory() as tmpdir {
            proj = Path(tmpdir);
            _write(proj, files);
            got = sorted(
                [
                    sf.wheel_path
                    for sf in collect_source_files(
                        _config(proj, name, listed), project_root=proj
                    )
                ]
            );
            if got != want {
                wrong[f"{i} {name}"] = got;
            }
        }
    }
    assert not wrong , wrong;
}

# builder — end-to-end --------------------------------------------------------------------------
"""WheelBuilder.build transpiles every module to .py, drops the .jac sources and
inlined impl/test annexes, writes the dist-info, and vendors the jac runtime only
when the code needs it and declares no jaclang dependency. A client-codespace
module stops the build unless allow_drop_client drops it.
`has`/`lacks` are member-name patterns that some/no member matches, `text` maps
a member to texts it contains (a string: its exact stripped text), `raises` lists
texts of the build's ValueError, and `vendored` is whether runtime modules were
vendored."""
test "WheelBuilder.build ships what each project needs" {
    import from fnmatch { fnmatch }
    scaffold = {"mypkg/__init__.jac": "# mypkg\n", "mypkg/core.jac": "# core\n"};
    client = {
        "mypkg/core.jac": "def go() -> int {\n    return 1;\n}\n",
        "mypkg/view.jac": "def View() -> JsxElement { return <div />; }\n"
    };
    thing = "node Thing {\n    has n: int = 1;\n}\n";
    rows: list[any] = [
        (
            "package",
            "mypkg",
            True,
            "",
            scaffold,
            {},
            {
                "has": [
                    "mypkg-1.0.0.dist-info/METADATA",
                    "mypkg-1.0.0.dist-info/WHEEL",
                    "mypkg-1.0.0.dist-info/RECORD",
                    "*.py"
                ],
                "lacks": ["*.jac"],
                "text": {"mypkg-1.0.0.dist-info/METADATA": ["Name: mypkg"]}
            }
        ),
        (
            "flat layout with __init__.jac",
            "flatinit",
            False,
            "",
            {"__init__.jac": "def hi() {\n    print(\"hi\");\n}\n"},
            {},
            {"has": ["flatinit/__init__.py"], "lacks": ["*.jac"]}
        ),
        (
            "impl and test annexes",
            "mypkg",
            True,
            "",
            {
                "mypkg/greeter.jac": "def greet() -> str;\n",
                "mypkg/greeter.impl.jac": "impl greet {\n    return \"hi\";\n}\n",
                "mypkg/greeter.test.jac": "test \"t\" {\n    assert 1 == 1;\n}\n"
            },
            {},
            {"has": ["mypkg/greeter.py"], "lacks": ["*.impl.py", "*.test.py", "*.jac"]}
        ),
        (
            "client module",
            "mypkg",
            True,
            "",
            client,
            {},
            {"raises": ["mypkg/view.jac", "--allow-drop-client"]}
        ),
        (
            "client module, allowed to drop",
            "mypkg",
            True,
            "",
            client,
            {"allow_drop_client": True},
            {
                "has": ["mypkg/core.py"],
                "lacks": ["*view*"],
                "skipped": ["mypkg/view.jac"]
            }
        ),
        (
            "runtime needed",
            "vendemo",
            False,
            "",
            {"main.jac": thing + "\ndef use() -> int {\n    return Thing().n;\n}\n"},
            {},
            {
                "has": [
                    "vendemo/_jac_vendor/jaclang/__init__.py",
                    "vendemo/_jac_vendor/jaclang/lib/jaclib.py",
                    "vendemo/_jac_vendor/jaclang/runtime/surface.py"
                ],
                # serving metadata must not pull the compiler into a runtime wheel
                "lacks": [
                    "vendemo/_jac_vendor/jaclang/compiler/frontend/codeinfo.py",
                    "vendemo/_jac_vendor/jaclang/compiler/driver/*"
                ],
                "text": {
                    "vendemo/__init__.py": ["_jac_use_vendored_runtime()"],
                    "vendemo-0.1.0.dist-info/top_level.txt": "vendemo"
                },
                "vendored": True
            }
        ),
        (
            "fixed-width runtime needed",
            "sizeddemo",
            False,
            "",
            {
                "main.jac": "obj Pixel {\n    has r: u8 = 200;\n}\n\n"
                    + "def bump(p: Pixel) -> u8 {\n    return wrapping_add(p.r, 100);\n}\n"
            },
            {},
            {
                "has": [
                    "sizeddemo/_jac_vendor/jaclang/runtime/sized.py",
                    "sizeddemo/_jac_vendor/jaclang/runtime/scalars.py"
                ],
                "text": {"sizeddemo/main.py": ["jaclang.runtime.sized", "_fw_wrapping"]}
            }
        ),
        (
            "jaclang declared as a dependency",
            "hostdemo",
            False,
            '\n[dependencies.pypi]\njaclang = ">=0.30"\n',
            {"main.jac": thing},
            {},
            {"lacks": ["*_jac_vendor*"], "vendored": False}
        )
    ];
    wrong: dict[str, any] = {};
    for (label, name, listed, extra, files, kwargs, want) in rows {
        with tempfile.TemporaryDirectory() as tmpdir {
            proj = Path(tmpdir);
            _write(proj, files);
            builder = WheelBuilder(
                config=_config(proj, name, listed, extra), project_root=proj, **kwargs
            );
            off: dict[str, any] = {};
            (data, raised) = (b"", "");
            try {
                data = builder.build();
            } except ValueError as e {
                raised = str(e);
            }
            if "raises" in want or raised {
                if not raised
                    or any([t not in raised for t in want.get("raises", [""])])
                    or "raises" not in want {
                    wrong[label] = {"raises": raised or "built without raising"};
                }
                continue;
            }
            with zipfile.ZipFile(io.BytesIO(data)) as zf {
                names = zf.namelist();
                missing = [
                    p
                    for p in want.get("has", [])
                    if not any([fnmatch(n, p) for n in names])
                ];
                present = [
                    n
                    for n in names
                    if any([fnmatch(n, p) for p in want.get("lacks", [])])
                ];
                for (member, texts) in want.get("text", {}).items() {
                    body = zf.read(member).decode("utf-8") if member in names else "";
                    if (
                        body.strip() != texts
                            if isinstance(texts, str)
                            else any([t not in body for t in texts])
                    ) {
                        off[member] = body;
                    }
                }
            }
            if missing {
                off["has"] = missing;
            }
            if present {
                off["lacks"] = present;
            }
            if "vendored" in want
                and (builder.vendored_runtime_modules > 0) != want["vendored"] {
                off["vendored"] = builder.vendored_runtime_modules;
            }
            if "skipped" in want and builder.skipped_codespace != want["skipped"] {
                off["skipped"] = builder.skipped_codespace;
            }
            if off {
                wrong[label] = off;
            }
        }
    }
    assert not wrong , wrong;
}

test "WheelBuilder rewrites sibling imports so the installed wheel imports cleanly" {
    import subprocess;
    import sys;
    tmpdir = tempfile.mkdtemp();
    try {
        proj = Path(tmpdir);
        (proj / "helper.jac").write_text(
            "def helper_fn() -> int {\n    return 7;\n}\n"
        );
        (proj / "main.jac").write_text(
            "import helper;\n\ndef use() -> int {\n"
                + "    return helper.helper_fn();\n}\n"
        );
        cfg = JacConfig.from_toml_str(
            '[project]\nname = "puredemo"\nversion = "0.1.0"\n'
        );
        cfg.project_root = proj;
        data = WheelBuilder(config=cfg, project_root=proj).build();
        site = proj / "site";
        with zipfile.ZipFile(io.BytesIO(data)) as zf {
            zf.extractall(path=str(site));
            main_py = zf.read("puredemo/main.py").decode("utf-8");
        }
        assert "from puredemo import helper" in main_py;
        result = subprocess.run(
            [
                sys.executable,
                "-c",
                f"import sys; sys.path.insert(0, {str(site)!r}); "
                    + "import puredemo.main as m; print(m.use())",

            ],
            capture_output=True,
            text=True,
        );
        assert result.returncode == 0 , result.stderr;
        assert result.stdout.strip() == "7";
    } finally {
        shutil.rmtree(tmpdir, ignore_errors=True);
    }
}

test "WheelBuilder wheels and sdists are byte-reproducible, deflated and fully recorded" {
    tmpdir = tempfile.mkdtemp();
    try {
        proj = Path(tmpdir);
        cfg = scaffold_pkg_with_data(proj);
        builder = WheelBuilder(config=cfg, project_root=proj);
        data = builder.build();
        assert_deflated_wheel(data, f"{dist_info_dirname(cfg)}/RECORD");
        assert builder.build() == data , "a deflated wheel must still be byte-reproducible";
        assert builder.build_sdist() == builder.build_sdist();
    } finally {
        shutil.rmtree(tmpdir, ignore_errors=True);
    }
}

test "WheelBuilder build_to and build_sdist_to write files with the right names" {
    tmpdir = tempfile.mkdtemp();
    try {
        proj = Path(tmpdir);
        scaffold_pkg(proj, "testpkg");
        cfg = pkg_config_with_include(proj, "testpkg", "2.0.0");
        builder = WheelBuilder(config=cfg, project_root=proj);
        for (result, want) in [
            (builder.build_to(proj / "dist"), wheel_filename(cfg)),
            (builder.build_sdist_to(proj / "dist"), sdist_filename(cfg))
        ] {
            assert result.exists() and result.name == want , (result, want);
        }
    } finally {
        shutil.rmtree(tmpdir, ignore_errors=True);
    }
}

test "write_wheel writes each member before reading the next" {
    out = io.BytesIO();
    offsets: list[int] = [];
    def members -> Iterator[tuple[str, bytes]] {
        for i in range(3) {
            offsets.append(out.tell());
            yield (f"pkg/f{i}.txt", b"data " * 200);
        }
    }
    write_wheel(out, members(), "pkg-1.0.dist-info", [], (2016, 1, 1, 0, 0, 0));
    assert offsets[0] < offsets[1] < offsets[2] , f"a member was read before the one "
    f"before it was written, so every file would sit in memory at once: {offsets}";
}

test "WheelBuilder.install_editable writes pth and dist-info" {
    tmpdir = tempfile.mkdtemp();
    try {
        proj = Path(tmpdir);
        src = proj / "src";
        src.mkdir();
        site = proj / "site-packages";
        site.mkdir();
        cfg = pkg_config_with_include(proj);
        pth = WheelBuilder(config=cfg, project_root=proj).install_editable(src, site);
        assert pth.exists() and pth.suffix == ".pth";
        assert str(src) in pth.read_text();
        di_dir = site / dist_info_dirname(cfg);
        assert (di_dir / "METADATA").exists();
        assert (di_dir / "RECORD").exists();
        assert json.loads((di_dir / "direct_url.json").read_text())["dir_info"][
            "editable"
        ];
    } finally {
        shutil.rmtree(tmpdir, ignore_errors=True);
    }
}

# sdist --------------------------------------------------------------------------
"""The sdist lives under one <stem>/ directory matching its file name (PEP 625),
carries PKG-INFO, pyproject.toml and its build backend but no .jac sources, and
its backend imports nothing from jaclang, since pip runs it without jaclang."""
test "WheelBuilder.build_sdist packs a self-contained sdist" {
    tmpdir = tempfile.mkdtemp();
    try {
        proj = Path(tmpdir);
        scaffold_pkg(proj);
        cfg = pkg_config_with_include(proj);
        data = WheelBuilder(config=cfg, project_root=proj).build_sdist();
        stem = sdist_filename(cfg)[:-len(".tar.gz")];
        with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as tf {
            names = tf.getnames();
            outside = [
                n
                for n in names
                if not n.startswith(stem + "/")
            ];
            assert not outside , f"members not under '{stem}/': {outside}";
            for suffix in [
                "/PKG-INFO",
                "/pyproject.toml",
                "/_jac_build.py",
                "/_jac_build.json",
                ".py"
            ] {
                assert any(n.endswith(suffix) for n in names) , suffix;
            }
            assert not any(n.endswith(".jac") for n in names);
            pkg_info_members = [
                n
                for n in names
                if n.endswith("/PKG-INFO")
            ];
            assert len(pkg_info_members) == 1 , pkg_info_members;
            pkg_info = _as_any(tf.extractfile(pkg_info_members[0])).read().decode(
                "utf-8"
            );
            backend = _as_any(tf.extractfile(f"{stem}/_jac_build.py")).read().decode(
                "utf-8"
            );
        }
        assert "Name: mypkg" in pkg_info and "Version: 1.0.0" in pkg_info , pkg_info;
        assert scan_jaclang_imports(backend) == set() , "the backend runs under pip "
        f"without jaclang installed:\n{backend}";
        assert "def build_wheel(" in backend;
        assert "def get_requires_for_build_wheel(" in backend;
    } finally {
        shutil.rmtree(tmpdir, ignore_errors=True);
    }
}

"""The sdist's bundled backend, run with a stdlib-only Python, rebuilds the
direct wheel byte for byte, since both share one writer; both wheels are
deflated and record a package-data file whose name has a comma."""
test "the sdist build backend rebuilds the direct wheel byte for byte" {
    import from importlib.metadata { Distribution }
    tmpdir = tempfile.mkdtemp();
    try {
        proj = Path(tmpdir);
        cfg = scaffold_pkg_with_data(proj);
        (proj / "mypkg" / "part,one.txt").write_text("example data\n");
        builder = WheelBuilder(config=cfg, project_root=proj);
        dist_info = dist_info_dirname(cfg);
        wheels = {
            "direct": builder.build(),
            "sdist rebuild": rebuild_from_sdist(builder, proj).read_bytes()
        };
        assert wheels["sdist rebuild"] == wheels["direct"];
        for (label, wheel) in wheels.items() {
            assert_deflated_wheel(wheel, f"{dist_info}/RECORD");
            installed = proj / f"installed-{label.replace(' ', '-')}";
            with zipfile.ZipFile(io.BytesIO(wheel)) as zf {
                zf.extractall(installed);
            }
            files = [str(f) for f in Distribution.at(installed / dist_info).files];
            assert "mypkg/part,one.txt" in files , f"[{label}] RECORD lost the comma "
            f"filename: {files}";
        }
    } finally {
        shutil.rmtree(tmpdir, ignore_errors=True);
    }
}

# py_imports — wheel-layout import rewriting -----------------------------------------------------

test "rewrite_imports repoints project imports and leaves stdlib alone" {
    import os;
    import from jaclang.dist.publish.py_imports { rewrite_imports }
    tmpdir = tempfile.mkdtemp();
    try {
        proj = Path(tmpdir);
        (proj / "helper.jac").write_text("def hi() -> int {\n    return 1;\n}\n");
        (proj / "main.jac").write_text("import helper;\n");
        module_map = {
            os.path.normpath(os.path.abspath(str(proj / "helper.jac"))): (
                "flatpkg.helper"
            ),
            os.path.normpath(os.path.abspath(str(proj / "main.jac"))): ("flatpkg.main"),

        };
        src = (
            "from __future__ import annotations\n"
            + "import os\n"
            + "import helper\n"
            + "import helper as h\n"
            + "from helper import hi\n"
        );
        out = rewrite_imports(src, proj / "main.jac", module_map);
        assert "import os\n" in out;
        assert "from flatpkg import helper\n" in out;
        assert "import flatpkg.helper as h\n" in out;
        assert "from flatpkg.helper import hi\n" in out;
        assert "\nimport helper\n" not in out;
    } finally {
        shutil.rmtree(tmpdir, ignore_errors=True);
    }
}
