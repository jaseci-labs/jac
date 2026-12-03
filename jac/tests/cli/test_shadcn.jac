"""Tests for the built-in shadcn provider (component handler + registry)."""

import os;
import tempfile;
import from pathlib { Path }
import from importlib.resources { files }
import from jaclang.cli.shadcn.shadcn_handler { _read_shadcn_config }
import from jaclang.cli.shadcn.shadcn_handler { _resolve_peer_deps }
import from jaclang.cli.shadcn.shadcn_handler { _update_npm_deps }
import from jaclang.cli.shadcn.shadcn_handler { add_shadcn_components }
import from jaclang.cli.shadcn.shadcn_handler { remove_shadcn_components }
import from jaclang.cli.shadcn.shadcn_handler { load_registry }
import from jaclang.cli.shadcn.shadcn_handler { parse_style_css }
import from jaclang.cli.shadcn.shadcn_handler { resolve_component }
import from jaclang.cli.shadcn.shadcn_handler { resolve_single_component }


# The jac-shadcn template dir, resolved from the installed package (robust to
# the test file's own location).
glob _TEMPLATE_DIR: any = Path(str(files("jaclang.cli.shadcn")))
         / "templates"
         / "jac-shadcn";


# Module-level config mocks. A dataclass declared inside a test function can't
# resolve its `__module__`, so these must live at module scope. `MockConfig`
# carries an explicit `_raw_data`; `MockConfigBare` omits it (to exercise the
# handler's `not hasattr(config, "_raw_data")` branch).
obj MockConfig {
    has project_root: any = None,
        _raw_data: any = None;
}

obj MockConfigBare {
    has project_root: any = None;
}


# ── Config Reader Tests ──
test "the config reader returns the [jac-shadcn] section, or None without one" {
    section = {"style": "nova", "registry": "http://localhost:8004"};
    rows = {
        "no project root": (MockConfigBare(), None),
        "no raw data": (MockConfigBare(project_root="/tmp"), None),
        "section present": (
            MockConfig(project_root="/tmp", _raw_data={"jac-shadcn": section}),
            section
        ),
        "section missing": (
            MockConfig(project_root="/tmp", _raw_data={"dependencies": {"npm": {}}}),
            None
        )
    };
    wrong: dict[str, any] = {};
    for (label, row) in rows.items() {
        (config, want) = row;
        got = _read_shadcn_config(config);
        if got != want {
            wrong[label] = got;
        }
    }
    assert not wrong , wrong;
}


# ── Peer Dependency Resolution Tests ──
"""A registry whose components each name their peer components."""
def peer_registry(peers: dict[str, list[str]]) -> dict[str, any] {
    return {
        "components": {
            name: {"file": f"{name}.jac", "peerComponents": deps}
            for (name, deps) in peers.items()
        }
    };
}

test "peer resolution adds missing peers once, transitively, and skips installed ones" {
    dialog = peer_registry({"dialog": ["button"], "button": []});
    chain = peer_registry({"a": ["b"], "b": ["c"], "c": []});
    shared = peer_registry({"a": ["c"], "b": ["c"], "c": []});
    # (requested, registry, already installed) -> the components to install
    rows = {
        "no peers": (["button"], peer_registry({"button": []}), set(), ["button"]),
        "adds a missing peer": (["dialog"], dialog, set(), ["button", "dialog"]),
        "skips an installed peer": (["dialog"], dialog, {"button"}, ["dialog"]),
        "unknown component": (["nonexistent"], peer_registry({}), set(), []),
        "transitive peers": (["a"], chain, set(), ["a", "b", "c"]),
        "a shared peer once": (["a", "b"], shared, set(), ["a", "b", "c"])
    };
    wrong: dict[str, any] = {};
    for (label, row) in rows.items() {
        (requested, registry, installed, want) = row;
        got = _resolve_peer_deps(requested, registry, installed);
        if sorted(got) != want {
            wrong[label] = got;
        }
    }
    assert not wrong , wrong;
}


# ── Update NPM Deps Tests ──
test "npm deps are added to jac.toml, leaving existing and empty updates untouched" {
    # (jac.toml before, deps to add) -> what jac.toml must contain, or None if unchanged
    rows = {
        "a new dependency": (
            '[dependencies.npm]\nclsx = "^2.1.1"\n',
            {"tailwind-merge": "^3.5.0"},
            ["tailwind-merge", "clsx"]
        ),
        "an existing dependency": (
            '[dependencies.npm]\nclsx = "^2.1.1"\n',
            {"clsx": "^2.1.1"},
            None
        ),
        "no dependencies": ('[dependencies.npm]\n', {}, None)
    };
    wrong: dict[str, str] = {};
    for (label, row) in rows.items() {
        (before, deps, want) = row;
        with tempfile.TemporaryDirectory() as tmpdir {
            toml_path = Path(tmpdir) / "jac.toml";
            toml_path.write_text(before);
            _update_npm_deps(MockConfig(project_root=tmpdir), deps);
            after = toml_path.read_text();
        }
        off = (after != before) if want is None else any(t not in after for t in want);
        if off {
            wrong[label] = after;
        }
    }
    assert not wrong , wrong;
}


# ── Remove Components Tests ──
test "remove deletes installed components by registry name and reports whether it did" {
    # (files in components/ui, or None for no ui dir; names to remove)
    #     -> (removed?, files left)
    rows = {
        "an installed component": (["button.jac"], ["button"], (True, [])),
        "several components": (
            ["button.jac", "card.jac"],
            ["button", "card"],
            (True, [])
        ),
        # `input-otp` installs as otp_input.jac (registry file otp-input.jac)
        "a registry/file name mismatch": (["otp_input.jac"], ["input-otp"], (True, [])),
        "a component that is not installed": ([], ["nonexistent"], (False, [])),
        "no ui dir": (None, ["button"], (False, None))
    };
    wrong: dict[str, any] = {};
    for (label, row) in rows.items() {
        (files, names, want) = row;
        with tempfile.TemporaryDirectory() as tmpdir {
            ui_dir = Path(tmpdir) / "components" / "ui";
            if files is not None {
                ui_dir.mkdir(parents=True);
                for name in files {
                    (ui_dir / name).write_text(f"// {name}");
                }
            }
            removed = remove_shadcn_components(MockConfig(project_root=tmpdir), names);
            left = sorted([f.name for f in ui_dir.iterdir()])
                if ui_dir.exists()
                else None;
        }
        if (removed, left) != want {
            wrong[label] = (removed, left);
        }
    }
    assert not wrong , wrong;
}


# ── Jacpack Template Tests ──
test "the jac-shadcn template loads with its shadcn config, npm deps and files" {
    import from jaclang.project.template_loader { load_template_from_directory }
    assert _TEMPLATE_DIR.is_dir();
    template = load_template_from_directory(_TEMPLATE_DIR);
    assert template is not None;
    assert template.name == "jac-shadcn";
    assert template.description != "";
    assert template.config is not None;
    assert len(template.files) > 0 and len(template.directories) > 0;
    missing = [
        f"[jac-shadcn] {key}"
        for key in ["style", "registry", "baseColor", "theme"]
        if key not in template.config.get("jac-shadcn", {})
    ]
        + [
            f"npm {pkg}"
            for pkg in ["clsx", "tailwind-merge", "tw-animate-css"]
            if pkg not in template.config["dependencies"]["npm"]
        ]
        + [
            f"file {name}"
            for name in ["main.jac", "styles/global.css"]
            if name not in template.files
        ];
    assert not missing , missing;
}


# ── Bundled Registry Tests ──
test "bundled registry loads with components" {
    data = load_registry();
    assert data is not None;
    assert "components" in data;
    assert isinstance(data["components"], dict);
    assert len(data["components"]) > 0;
    assert "button" in data["components"];
}

test "resolve single bundled component applies style" {
    data = resolve_single_component("button", "nova");
    assert data is not None;
    assert "error" not in data;
    assert data["name"] == "button";
    assert len(data["content"]) > 0;
    # cn-* tokens should have been resolved away in the delivered source.
    assert "cn-" not in data["content"];
}

test "resolve unknown component returns error" {
    data = resolve_single_component("nonexistent", "nova");
    assert "error" in data;
}

test "parse style css produces resolution map" {
    resolution_map = parse_style_css("nova");
    assert len(resolution_map) > 0;
    for key in resolution_map {
        assert key.startswith("cn-");
    }
}

test "resolve component replaces tokens longest first" {
    resolution_map = {"cn-foo": "A", "cn-foo-bar": "B"};
    result = resolve_component("x cn-foo-bar cn-foo y", resolution_map);
    assert result == "x B A y";
}

"""Install `components` into a fresh shadcn project and return whether add
succeeded, with the project root to inspect while `check` runs."""
def add_into_fresh_project(components: list[str], check: Callable[[Path], any]) -> any {
    with tempfile.TemporaryDirectory() as tmpdir {
        (Path(tmpdir) / "jac.toml").write_text(
            '[project]\nname = "test"\n\n[jac-shadcn]\nstyle = "nova"\n\n[dependencies.npm]\nclsx = "^2.1.1"\n'
        );
        config = MockConfig(
            project_root=tmpdir, _raw_data={"jac-shadcn": {"style": "nova"}}
        );
        added = add_shadcn_components(config, components);
        return (added, check(Path(tmpdir)));
    }
}

"""What is off in an installed project: each file of `want` that is missing or
lacks one of its snippets (a file mapped to None must not exist), plus any
installed component whose file name or relative import (quoted or not) has a
hyphen, which no Jac module name can."""
def install_problems(
    project_dir: Path, want: dict[str, list[str] | None]
) -> list[str] {
    import re;
    problems: list[str] = [];
    for (path, snippets) in want.items() {
        target = project_dir / path;
        if snippets is None {
            if target.exists() {
                problems.append(f"{path} exists");
            }
        } elif not target.exists() {
            problems.append(f"{path} missing");
        } else {
            text = target.read_text();
            problems.extend(
                [
                    f"{path} lacks {s}"
                    for s in snippets
                    if s not in text
                ]
            );
        }
    }
    for installed in (project_dir / "components" / "ui").`glob("*.jac") {
        if "-" in installed.name {
            problems.append(f"hyphenated file {installed.name}");
        }
        for spec in re.findall(r'import from "?(\.[^"\s{]*)', installed.read_text()) {
            if "-" in spec {
                problems.append(f"{installed.name} imports {spec}");
            }
        }
    }
    return problems;
}

test "add installs each component and its peers under Jac module names" {
    ui = "components/ui/";
    # component -> {file: snippets it must contain, or None if it must not exist}
    want = {
        "button": {ui + "button.jac": [], "lib/utils.jac": []},
        # a hyphen cannot appear in a Jac module name
        "dropdown-menu": {ui + "dropdown_menu.jac": [], ui + "dropdown-menu.jac": None},
        # registry file otp-input.jac
        "input-otp": {ui + "otp_input.jac": [], ui + "otp-input.jac": None},
        # combobox imports .input_group and declares input-group as a peer
        "combobox": {
            ui + "input_group.jac": [],
            ui + "combobox.jac": ['import from ".input_group"']
        },
        # AI-chat primitives synced from upstream (#8702)
        "message": {ui + "message.jac": []},
        "attachment": {
            ui + "attachment.jac": ["import from .button {"],
            ui + "button.jac": [],
            # the resolved ranges, not just the names: "*" would pass a name check
            "jac.toml": ['class-variance-authority = "^0.7.1"', 'radix-ui = "^1.6.7"']
        }
    };
    wrong: dict[str, any] = {};
    for (component, files) in want.items() {
        (added, problems) = add_into_fresh_project(
            [component],
            lambda (project_dir: Path) { install_problems(project_dir, files); }
        );
        if not added or problems {
            wrong[component] = (added, problems);
        }
    }
    assert not wrong , wrong;
}

test "add components fails without shadcn config" {
    with tempfile.TemporaryDirectory() as tmpdir {
        config = MockConfig(project_root=tmpdir, _raw_data={});
        result = add_shadcn_components(config, ["button"]);
        assert result == False;
    }
}

test "registry uses valid Jac module names throughout" {
    # GUARD: a hyphen is the minus operator and cannot be a Jac module name, so
    # no registry file may be hyphenated and no relative (dot-prefixed) import
    # may contain a hyphen - else the import cannot match its file.
    import from jaclang.cli.shadcn.shadcn_handler { _registry_dir }
    import re;
    ui_dir = _registry_dir() / "components" / "ui";
    for source_file in ui_dir.`glob("*.jac") {
        assert "-" not in source_file.name;
        for spec in re.findall(r'import from "(\.[^"]*)"', source_file.read_text()) {
            assert "-" not in spec;
        }
    }
}


# ── AI-chat primitives synced from upstream (issue #8702) ──
test "bubble resolves every cn- token against every style" {
    # bubble.tsx is token-only (no inline utilities on its variants), so an
    # unresolved cn-bubble-* token means the style CSS drifted and the
    # component would ship unstyled. Check all eight styles, not just nova.
    for style in ["lyra", "maia", "mira", "nova", "vega", "luma", "rhea", "sera"] {
        data = resolve_single_component("bubble", style);
        assert "error" not in data;
        assert "cn-" not in data["content"] , f"bubble has unresolved cn- token in {style}";
    }
}

test "every declared cn-* rule is parseable in every style" {
    # `len > 0` and a `cn-bubble` substring pass even when a style silently
    # drops a rule (a stray comment before @apply, a missing semicolon). The
    # invariant that actually holds: every `.cn-*` selector in the file must
    # come back out of parse_style_css. `declared` is derived by splitting
    # rule blocks first, independent of the selector shape parse_style_css
    # keys on, so a selector list (`.cn-a, .cn-b { @apply ... }`) that the
    # parser only half-sees still fails the assertion.
    import from jaclang.cli.shadcn.shadcn_handler { _registry_dir }
    import re;
    styles_dir = _registry_dir() / "styles";
    for style in ["lyra", "maia", "mira", "nova", "vega", "luma", "rhea", "sera"] {
        css = (styles_dir / f"style-{style}.css").read_text();
        css = re.sub(r'/\*.*?\*/', "", css, flags=re.DOTALL);
        declared = set();
        for (sel, body) in re.findall(r'([^{}]*)\{([^{}]*)\}', css) {
            if "@apply" in body {
                declared |= set(re.findall(r'\.(cn-[\w-]+)', sel));
                assert body.count("@apply") == 1 , f"{style}: {sel.strip()} has >1 @apply, only the first resolves";
            }
        }
        parsed = set(parse_style_css(style).keys());
        assert declared == parsed , f"{style}: unparsed {declared - parsed}";
    }
}

test "drawer and sheet keep their layout after style resolution" {
    # Upstream moved the direction/positioning and enter-exit animation
    # utilities out of the cn-drawer-content / cn-sheet-content tokens and into
    # the component. Guard against a resolved component that has lost them.
    for style in ["lyra", "maia", "mira", "nova", "vega", "luma", "rhea", "sera"] {
        drawer = resolve_single_component("drawer", style)["content"];
        assert "data-[vaul-drawer-direction=left]:left-0" in drawer , f"drawer lost edge positioning in {style}";
        sheet = resolve_single_component("sheet", style)["content"];
        assert "data-[side=right]:data-open:slide-in-from-right-10" in sheet , f"sheet lost its open animation in {style}";
    }
}
