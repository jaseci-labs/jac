"""Tests for kind-aware `jac create`.

`jac create --kind <kind>` scaffolds a project for a specific kind: it stamps
`[project] kind` into jac.toml (or, for a scaffold that is already an app,
an explicit `[apps.<name>]` table), lays down an entry-point in the right
codespace, and produces a project whose bare `jac run` resolves to the natural
action for that kind. Every kind of the KIND_SPECS table is covered here."""

import os;
import tempfile;
import from pathlib { Path }
import from jaclang.cli.commands { project }
import from jaclang.project.config { JacConfig }
import from jaclang.project.kinds { plan_app_run }
import from jaclang.project.app_kinds { VALID_KINDS, is_valid_kind, kind_entry }
import from jaclang.project.template_registry { initialize_template_registry }

glob _orig_cwd: str = os.getcwd();

"""Create a project named `app` inside `folder` and return create's exit code.
An empty `kind` is left out, so create's own default applies."""
def _create(folder: str, kind: str = "") -> int {
    initialize_template_registry();
    os.chdir(folder);
    try {
        # Scaffold only — create-time dep install needs network and is not under test.
        args: dict[str, any] = {"name": "app", "force": True, "skip": True};
        if kind {
            args["kind"] = kind;
        }
        return project.create(**args);
    } finally {
        os.chdir(_orig_cwd);
    }
}

"""What a fresh `kind` scaffold in `folder` looks like: whether create succeeded,
the kind stamped in jac.toml, its entry file, and how the config and the run
planner see the project."""
def _scaffold_view(folder: Path, kind: str, entry_file: str) -> dict[str, any] {
    folder.mkdir();
    if _create(str(folder), kind) != 0 {
        return {"created": False};
    }
    proj = folder / "app";
    stamped = kind or "cli";
    cfg = JacConfig.discover(start_path=proj);
    if cfg is None {
        return {"created": True, "config found": False};
    }
    app = cfg.resolve_app("");
    plan = plan_app_run(cfg, str(proj), app);
    return {
        "created": True,
        "kind stamped": f'kind = "{stamped}"' in (proj / "jac.toml").read_text(),
        "entry file": (proj / entry_file).exists(),
        "kind_entry": kind_entry(stamped) + ".jac",
        "valid kind": is_valid_kind(stamped),
        "workspace": cfg.is_workspace,
        "project kind": cfg.project.kind,
        "implicit app": app.implicit,
        "app kind": app.kind,
        "run action": plan.action if plan else None,
        "planned app name": plan.app if plan else None
    };
}

test "create --awetiny preserves the workspace and renames the project" {
    initialize_template_registry();
    with tempfile.TemporaryDirectory() as folder {
        os.chdir(folder);
        try {
            assert project.create(name="tiny", awetiny=True, `skip=True) == 0;
            proj = Path(folder) / "tiny";
            cfg = JacConfig.discover(start_path=proj);
            assert cfg is not None and cfg.is_workspace;
            assert cfg.project.name == "tiny";
            assert cfg.resolve_app("").name == "web";
            for (name, kind) in [
                ("web", "web-app"),
                ("mobile", "mobile"),
                ("desktop", "desktop"),
                ("cli", "cli"),
                ("feed", "service"),
                ("scoring", "service")
            ] {
                assert cfg.resolve_app(name).kind == kind;
            }
            assert (proj / "core" / "feed.jac").is_file();
            assert (proj / "core" / "scoring.jac").is_file();
            assert (
                proj / "docs" / "screenshots" / "web-desktop.png"
            ).read_bytes().startswith(
                b"\x89PNG"
            );
            config = (proj / "jac.toml").read_text();
            assert "[dev]" not in config and "[jacpack]" not in config;
        } finally {
            os.chdir(_orig_cwd);
        }
    }
}

test "create rejects an unknown kind and conflicting scaffold selectors" {
    assert not is_valid_kind("nope");
    with tempfile.TemporaryDirectory() as folder {
        assert _create(folder, "not-a-kind") != 0 , "unknown kind should fail";
    }
    assert project.create(awetiny=True, awesome=True, `skip=True) == 1;
    assert project.create(awetiny=True, kind="cli", `skip=True) == 1;
    assert project.create(awetiny=True, use="custom", `skip=True) == 1;
    assert project.create(awetiny=True, app="mobile", `skip=True) == 1;
}

test "create stamps each kind (cli by default), lays its entry file and plans its run action" {
    want = {
        "": ("main.jac", "execute"),
        "cli": ("main.jac", "execute"),
        "cli-native": ("main.jac", "execute"),
        "native-binary": ("main.jac", "execute"),
        "native-lib": ("main.jac", "build"),
        "service": ("main.jac", "serve"),
        "service-mesh": ("main.jac", "serve"),
        "py-package": ("lib.jac", "build"),
        "js-package": ("lib.jac", "build"),
        "web-app": ("main.jac", "serve"),
        "web-static": ("main.jac", "serve"),
        "desktop": ("main.jac", "serve"),
        "mobile": ("main.jac", "serve")
    };
    assert sorted(
        [
            kind
            for kind in want
            if kind
        ]
    )
        == sorted(VALID_KINDS) , "every kind has a row";
    wrong: dict[str, any] = {};
    with tempfile.TemporaryDirectory() as folder {
        for (kind, row) in want.items() {
            (entry_file, action) = row;
            stamped = kind or "cli";
            expected = {
                "created": True,
                "kind stamped": True,
                "entry file": True,
                "kind_entry": entry_file,
                "valid kind": True,
                "workspace": False,
                "project kind": stamped,
                "implicit app": True,
                "app kind": stamped,
                "run action": action,
                "planned app name": ""
            };
            got = _scaffold_view(Path(folder) / (kind or "default"), kind, entry_file);
            if got != expected {
                wrong[kind or "(default)"] = got;
            }
        }
    }
    assert not wrong , wrong;
}

test "create --kind mobile scaffolds a single-app mobUI project" {
    with tempfile.TemporaryDirectory() as folder {
        assert _create(folder, "mobile") == 0;
        proj = Path(folder) / "app";
        toml = (proj / "jac.toml").read_text();
        assert "[apps." not in toml , "a single-app scaffold uses the [project] sugar";
        assert (proj / "theme.jac").exists();
        assert (proj / "screens" / "Home.jac").exists();
        cfg = JacConfig.discover(start_path=proj);
        assert cfg is not None;
        app = cfg.resolve_app("");
        assert app.ui() == "mobui" , "a mobile app is mobUI by kind alone";
        assert not hasattr(app, "client") and not hasattr(app, "client_kind") , (
            "the scaffolded app carries no client axis"
        );
        assert "client =" not in toml and "client_kind" not in toml , (
            "the scaffold writes no client / client_kind keys"
        );
        plan = plan_app_run(cfg, str(proj), app);
        assert "client" not in plan.flags , "the plan carries no client flag";
        assert plan.spec.ui == "mobui";
        assert plan.command_line() == "jac run main.jac --dev" , plan.command_line();
        assert plan.build_line() == "jac build" , plan.build_line();
        assert plan.entry_path.endswith("main.jac") , plan.entry_path;
    }
}
