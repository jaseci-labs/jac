impl _is_client_dist(rel: Path) -> bool {
    return rel.parts[:len(_CLIENT_DIST)] == _CLIENT_DIST;
}

impl _is_bundle_required(rel: Path) -> bool {
    return any([rel.parts[:len(prefix)] == prefix for prefix in _BUNDLE_REQUIRED]);
}

impl _may_hold_bundle_required(rel: Path) -> bool {
    parts = rel.parts;
    return any(
        [prefix[:len(parts)] == parts[:len(prefix)] for prefix in _BUNDLE_REQUIRED]
    );
}

impl BundleSourceFilter.parks(rel: Path) -> bool {
    return path_matches_exclude(rel.as_posix(), self.ignore_patterns);
}

impl BundleSourceFilter.is_build_tree(rel: Path) -> bool {
    return _exclude_dir_root(rel) is not None;
}

impl BundleSourceFilter.excludes_tree(rel: Path) -> bool {
    if self.is_build_tree(rel) {
        return True;
    }
    return self.parks(rel);
}

impl BundleSourceFilter.excludes(rel: Path) -> bool {
    if _is_bundle_required(rel) {
        return False;
    }
    if self.excludes_tree(rel) {
        return True;
    }
    name = rel.name;
    return name == "jac.toml" or is_secret_file(name);
}

impl BundleSourceFilter.matching_ignore_pattern(rel: Path) -> str {
    for pattern in self.ignore_patterns {
        if path_matches_exclude(rel.as_posix(), [pattern]) {
            return pattern;
        }
    }
    return "";
}

impl BundleSourceFilter.exclusion_reason(rel: Path) -> str {
    for part in rel.parts {
        if part in _EXCLUDE_DIRS {
            return f"'{part}/' is a build or cache tree the deploy never ships";
        }
    }
    pattern = self.matching_ignore_pattern(rel);
    if pattern {
        return f"parked by the .jacignore pattern '{pattern}'";
    }
    name = rel.name;
    if name == "jac.toml" {
        return (
            "the deploy ships a sanitized jac.toml with [scale.secrets] "
            "and [dev] stripped"
        );
    }
    if name == ".env" or name.startswith(".env.") {
        return (
            "'.env' files never ship; move deploy values to "
            "[scale.secrets] or pod env"
        );
    }
    if is_secret_file(name) {
        return f"'{name}' is key material the deploy never ships";
    }
    return "excluded from the bundle";
}

impl source_filter_for(base: Path) -> BundleSourceFilter {
    return BundleSourceFilter(ignore_patterns=read_jacignore_patterns(str(base)));
}

impl _project_config(project_dir: str) -> any {
    try {
        return get_config_for_path(Path(project_dir));
    } except Exception as exc {
        raise ValueError(
            f"jac.toml under '{project_dir}' cannot be parsed ({exc}), so the "
            "deploy cannot resolve the entry module or the service modules, "
            "and every pod would fail on the same file at boot. Fix jac.toml "
            "and re-deploy."
        ) from exc;
    }
}

impl _entry_module_spec(project_dir: str) -> (tuple[Path, Path] | None) {
    config = _project_config(project_dir);
    if config is None {
        return None;
    }
    proj_root: Path = config.project_root or Path(project_dir);
    if config.apps {
        try {
            app = config.resolve_app("");
        } except ValueError {
            return None;
        }
        return (proj_root.resolve(), Path(app.entry_path(str(proj_root))));
    }
    if not config.project.entry_point {
        return None;
    }

    return (
        proj_root.resolve(),
        Path(resolve_entry_path(config.project.entry_point, str(proj_root)))
    );
}

impl entry_module_rel(project_dir: str) -> (Path | None) {
    spec = _entry_module_spec(project_dir);
    if spec is None {
        return None;
    }
    (proj_root, entry_path) = spec;
    try {
        return (proj_root / entry_path).resolve().relative_to(
            Path(project_dir).resolve()
        );
    } except ValueError {
        return None;
    }
}

impl assert_entry_module_ships(base: Path, excluded: BundleSourceFilter) {
    rel = entry_module_rel(str(base));
    if rel is None or not (base / rel).is_file() or not excluded.excludes(rel) {
        return;
    }
    raise ValueError(
        f"The project entry module '{rel.as_posix()}' is excluded from the "
        f"bundle ({excluded.exclusion_reason(rel)}), so the bundle would ship "
        "without an entry point and every pod would crash-loop on boot. Ship "
        "the module (for .jacignore, drop the pattern that matches it), or "
        "point [project] entry-point at a module the bundle ships."
    );
}

impl _exclude_dir_root(rel: Path) -> (str | None) {
    parts = rel.parts;
    depth = 0;
    for part in parts {
        depth += 1;
        if part in _EXCLUDE_DIRS {
            return "/".join(parts[:depth]);
        }
    }
    return None;
}

impl partition_bundle_sources(base: Path) -> tuple[list[Path], list[str]] {
    excluded = source_filter_for(base);
    kept: list[Path] = [];
    pruned: set[str] = set();
    for (dirpath, dirnames, filenames) in os.walk(str(base)) {
        here = Path(str(dirpath));
        for name in dirnames + filenames {
            path = here / str(name);
            rel = path.relative_to(base);
            if not excluded.excludes(rel) {
                if path.is_file() {
                    kept.append(path);
                }
                continue;
            }
            pruned_tree = _exclude_dir_root(rel);
            if pruned_tree is not None {
                pruned.add(pruned_tree);
            }
        }
        dirnames[:] = [
            name
            for name in dirnames
            if _exclude_dir_root((here / str(name)).relative_to(base)) is None
                or _may_hold_bundle_required((here / str(name)).relative_to(base))
        ];
    }
    kept.sort();
    shipped: set[str] = set();
    for path in kept {
        parent = path.relative_to(base).parent;
        while parent.as_posix() not in (".", "") {
            shipped.add(parent.as_posix());
            parent = parent.parent;
        }
    }
    return (
        kept,
        sorted(
            [
                tree
                for tree in pruned
                if tree not in shipped
            ]
        )
    );
}

impl bundle_source_files(base: Path) -> list[Path] {
    (kept, pruned) = partition_bundle_sources(base);
    for pruned_tree in pruned {
        key = f"{base}::{pruned_tree}";
        if key in _reported_prunes {
            continue;
        }
        _reported_prunes.add(key);
        logger.info(
            f"Bundle: nothing under '{pruned_tree}/' ships, because a path segment "
            f"names a build output directory. Rename it if it holds source "
            f"the pods need."
        );
    }
    return kept;
}

impl client_build_sources(base: Path) -> list[Path] {
    return [
        path
        for path in bundle_source_files(base)
        if not _is_bundle_required(path.relative_to(base))
    ];
}

impl resolve_fleet_entries(project_dir: str, fleet: any) -> dict[str, str] {
    base = Path(project_dir).resolve();
    excluded = source_filter_for(base);
    members = [path.relative_to(base).as_posix() for path in bundle_source_files(base)];
    return check_fleet_entries(base, members, excluded, fleet);
}

impl _fleet_entry_rel(base: Path, app: str, file: str) -> str {
    raw = Path(file);
    if raw.is_absolute() {
        try {
            return raw.resolve().relative_to(base.resolve()).as_posix();
        } except ValueError {
            raise ValueError(
                f"App '{app}' boots '{file}', which resolves outside the deployed "
                f"tree '{base}', so the bundle cannot ship it and every '{app}' "
                "pod would crash-loop on boot. Deploy from the project root."
            );
        }
    }
    rel = Path(raw.as_posix()).as_posix();
    if rel.startswith("./") {
        rel = rel[2:];
    }
    if ".." in Path(rel).parts {
        raise ValueError(
            f"App '{app}' boots '{file}', which reaches outside the deployed "
            f"tree, so the bundle cannot ship it."
        );
    }
    return rel;
}

impl check_fleet_entries(
    base: Path,
    members: list[str],
    excluded: BundleSourceFilter,
    fleet: (FleetSpec | None)
) -> dict[str, str] {
    if fleet is None or fleet.is_empty() {
        return {};
    }
    member_set: set[str] = set(members);
    resolved: dict[str, str] = {};
    for (app, member) in fleet.members.items() {
        if not member.file {
            raise ValueError(
                f"App '{app}' has no entry file, so every '{app}' pod would "
                "crash-loop on boot. Set [apps.{app}] entry-point."
            );
        }
        rel = _fleet_entry_rel(base, app, member.file);
        if rel in member_set {
            resolved[app] = rel;
            continue;
        }
        if not (base / rel).is_file() {
            raise ValueError(
                f"App '{app}' boots '{rel}', but no such file exists in the "
                f"project, so every '{app}' pod would crash-loop on boot. Add "
                f"the module or fix [apps.{app}] entry-point."
            );
        }
        raise ValueError(
            f"App '{app}' boots '{rel}', but the bundle does not ship it "
            f"({excluded.exclusion_reason(Path(rel))}), so every '{app}' pod "
            "would crash-loop on boot. Ship the file, or point the app at a "
            "module the bundle ships."
        );
    }
    return resolved;
}

impl unresolved_toml_references(text: str, environ: dict[str, str]) -> list[str] {
    (_, refs) = resolve_env_refs(tomllib.loads(text), environ);
    return [
        f"{ref.path}: {ref.describe()}"
        for ref in refs
        if not _is_shell_script_ref(ref)
    ];
}

impl _is_shell_script_ref(ref: any) -> bool {
    parts = ref.path.split(".");
    in_scripts = parts[0] == "scripts"
        or (parts[0] == "environments" and parts[2:3] == ["scripts"]);
    return ref.unsupported and in_scripts;
}

impl add_source_members(
    tar: tarfile.TarFile, base: Path, sources: (list[Path] | None) = None
) {
    for path in (sources if sources is not None else bundle_source_files(base)) {
        tar.add(str(path), arcname=str(path.relative_to(base)), filter=det_tar_member);
    }
}

impl nested_sanitized_tomls(base: Path) -> dict[str, str] {
    excluded = source_filter_for(base);
    out: dict[str, str] = {};
    found: list[Path] = [];
    for (dirpath, dirnames, filenames) in os.walk(str(base)) {
        dirnames[:] = [
            name
            for name in dirnames
            if str(name) not in _EXCLUDE_DIRS
        ];
        if "jac.toml" in filenames {
            found.append(Path(str(dirpath)) / "jac.toml");
        }
    }
    for toml_path in sorted(found) {
        rel = toml_path.relative_to(base);
        if len(rel.parts) == 1 or excluded.excludes_tree(rel) {
            continue;
        }
        text = sanitized_jac_toml(toml_path.parent);
        if text is not None {
            out[rel.as_posix()] = text;
        }
    }
    return out;
}

impl stage_roots_in_use -> list[str] {
    return list(_stage_roots);
}

impl _stage_root_prefix -> str {
    return f"{STAGE_PREFIX}{os.getpid()}-";
}

impl _stage_root_pid(name: str) -> int {
    if not name.startswith(STAGE_PREFIX) {
        return 0;
    }
    parts = name[len(STAGE_PREFIX):].split("-");
    if len(parts) < 2 or not parts[0].isdigit() {
        return 0;
    }
    return int(parts[0]);
}

impl _pid_alive(pid: int) -> bool {
    try {
        os.kill(pid, 0);
        return True;
    } except ProcessLookupError {
        return False;
    } except OSError {
        return True;
    }
}

impl _stage_root_expired(stage_root: Path) -> bool {
    try {
        return (time.time() - stage_root.stat().st_mtime) > STAGE_REAP_AGE_S;
    } except OSError {
        return False;
    }
}

impl reap_stale_stage_roots -> int {
    removed = 0;
    holder = Path(tempfile.gettempdir());
    try {
        entries = sorted(holder.iterdir());
    } except OSError {
        return 0;
    }
    for `entry in entries {
        if not `entry.is_dir() or not `entry.name.startswith(STAGE_PREFIX) {
            continue;
        }
        pid = _stage_root_pid(`entry.name);
        if pid == 0 {
            if not _stage_root_expired(`entry) {
                continue;
            }
        } elif _pid_alive(pid) {
            continue;
        }
        shutil.rmtree(str(`entry), ignore_errors=True);
        if not `entry.exists() {
            removed += 1;
        }
    }
    if removed {
        logger.info(
            f"removed {removed} deploy staging director(ies) left by dead runs"
        );
    }
    return removed;
}

impl remove_stage_root(stage_root: Path) {
    shutil.rmtree(str(stage_root), ignore_errors=True);
    if str(stage_root) in _stage_roots {
        _stage_roots.remove(str(stage_root));
    }
}

impl _remove_stage_roots {
    for path in list(_stage_roots) {
        shutil.rmtree(path, ignore_errors=True);
    }
    _stage_roots.clear();
}

impl seal_step_env -> dict[str, str] {
    env = release_binary_env();
    env[SCRATCH_ENV] = "1";
    return env;
}

impl _stage_app(
    base: Path,
    sanitized_toml: (str | None),
    sources: (list[Path] | None) = None,
    tomls: (dict[str, str] | None) = None
) -> Path {
    reap_stale_stage_roots();
    stage_root = Path(tempfile.mkdtemp(prefix=_stage_root_prefix()));
    if not _stage_roots {
        import atexit;
        atexit.register(_remove_stage_roots);
    }
    _stage_roots.append(str(stage_root));
    stage = stage_root / "app";
    try {
        for path in (sources if sources is not None else bundle_source_files(base)) {
            dest = stage / path.relative_to(base);
            dest.parent.mkdir(parents=True, exist_ok=True);
            shutil.copy2(str(path), str(dest));
        }
        stage.mkdir(parents=True, exist_ok=True);
        if sanitized_toml is not None {
            (stage / "jac.toml").write_text(sanitized_toml, encoding="utf-8");
        } else {
            (stage / "jac.toml").write_text(PLACEHOLDER_JAC_TOML, encoding="utf-8");
        }
        for (rel, text) in (
            tomls if tomls is not None else nested_sanitized_tomls(base)
        ).items() {
            dest = stage / Path(rel);
            dest.parent.mkdir(parents=True, exist_ok=True);
            dest.write_text(text, encoding="utf-8");
        }
        marker = stage / "__init__.jac";
        if not marker.exists() {
            marker.write_text("");
        }
        return stage_root;
    } except Exception {
        remove_stage_root(stage_root);
        raise;
    }
}

impl release_binary_env -> dict[str, str] {
    return {
        k: v
        for (k, v) in os.environ.items()
        if k not in _EXCLUDE_ENV
    };
}

impl _child_tree_script(
    jac_path: Path,
    work_dir: Path,
    timeout_s: int,
    rel_candidates: tuple[str, ...],
    fallback: Path
) -> Path {
    probe = work_dir / "_seal_probe.jac";
    try {
        probe.write_text('import jaclang;\nwith entry { print(jaclang.__file__); }\n');
        result = subprocess.run(
            [str(jac_path), "run", str(probe)],
            capture_output=True,
            text=True,
            timeout=timeout_s,
            env=seal_step_env(),
            cwd=str(work_dir)
        );
    } except Exception {
        return fallback;
    } finally {
        probe.unlink(missing_ok=True);
    }
    if result.returncode != 0 {
        return fallback;
    }
    for line in reversed((result.stdout or "").splitlines()) {
        candidate = line.strip();
        if not candidate.endswith("__init__.py") {
            continue;
        }
        pkg_dir = Path(candidate).parent;
        for rel in rel_candidates {
            script = pkg_dir / rel;
            if script.is_file() {
                return script;
            }
        }
    }
    return fallback;
}

impl sealed_app_name(project_dir: str, fleet: (FleetSpec | None)) -> str {
    if fleet is None or not fleet.root_app {
        return "";
    }
    config = _project_config(project_dir);
    if config is None or not config.is_workspace {
        return "";
    }
    return fleet.root_app;
}

impl sealed_entry_module(project_dir: str, fleet: (FleetSpec | None)) -> str {
    served = fleet.root_member() if fleet is not None else None;
    if served is None or not served.file {
        return "";
    }
    config = _project_config(project_dir);
    if config is not None and config.is_workspace {
        return "";
    }
    base = Path(project_dir).resolve();
    rel = Path(_fleet_entry_rel(base, served.app, served.file));
    parts = [*rel.parent.parts, rel.stem];
    if not all(part.isidentifier() for part in parts) {
        raise ValueError(
            f"App '{served.app}' boots '{rel.as_posix()}', which is not an "
            "importable module name, so the deploy cannot seal it. Rename it "
            "so every part of its path is a plain identifier, such as "
            "'my_app.jac'."
        );
    }
    module = ".".join(parts);
    resolved = Path(resolve_entry_path(module, str(base))).resolve();
    if resolved != (base / rel).resolve() {
        raise ValueError(
            f"App '{served.app}' boots '{rel.as_posix()}', but its module name "
            f"'{module}' resolves to '{resolved.relative_to(base).as_posix()}', "
            "so the deploy would seal the wrong file. Rename one of the two."
        );
    }
    return module;
}

impl staged_jac_toml(sanitized: (str | None), entry_module: str) -> (str | None) {
    if not entry_module {
        return sanitized;
    }
    text = sanitized if sanitized is not None else PLACEHOLDER_JAC_TOML;
    old_doc = tomllib.loads(text);
    project = {** old_doc.get("project", {}), "entry-point": entry_module};
    new_doc = {** old_doc, "project": project};
    return toml_minimal_update(text, old_doc, new_doc, ["project"])
        or serialize_toml(new_doc);
}

impl shipped_jac_toml(project_dir: str, fleet: (FleetSpec | None)) -> (str | None) {
    return staged_jac_toml(
        sanitized_jac_toml(Path(project_dir).resolve()),
        sealed_entry_module(project_dir, fleet)
    );
}

impl shipped_tomls(project_dir: str, fleet: (FleetSpec | None)) -> dict[str, str] {
    top = shipped_jac_toml(project_dir, fleet);
    tomls = {"jac.toml": top} if top is not None else {};
    tomls.update(nested_sanitized_tomls(Path(project_dir).resolve()));
    return tomls;
}

impl require_serve_manifest(stage: Path, detail: str = "") -> Path {
    serve_manifest = stage / SERVE_MANIFEST_REL;
    if not serve_manifest.is_file() {
        raise RuntimeError(
            f"The app stage has no {serve_manifest}, so the deploy cannot "
            f"produce a .jab a pod can boot from. {detail}".rstrip()
        );
    }
    return serve_manifest;
}


impl _precompile_app(
    base: Path,
    seal_binary: bytes,
    sanitized_toml: (str | None),
    timeout_s: int,
    app: str = "",
    sources: (list[Path] | None) = None,
    tomls: (dict[str, str] | None) = None,
    seed: (Path | None) = None,
    bake_client: bool = False
) -> Path {
    stage_root = _stage_app(base, sanitized_toml, sources, tomls);
    stage = stage_root / "app";
    seeded = _seed_precompiled(stage, seed);
    if seeded {
        logger.info(
            f"Seeded {seeded} precompiled module(s) from the previous seal; only "
            "changed modules are compiled again."
        );
    }
    seal_flags: list[str] = ["--seal"] + ([f"--app={app}"] if app else []);
    try {
        jac_path = stage_root / ".seal-jac";
        jac_path.write_bytes(seal_binary);
        jac_path.chmod(0o755);

        serve_payloads = "import inspect\n"
            + "from pathlib import Path\n"
            + "from jaclang.project.config import get_config_for_path\n"
            + "from jaclang.dist.seal import bake_serve_payloads\n"
            + "project = Path('app').resolve()\n"
            + "config = get_config_for_path(project)\n"
            + f"options = dict(app={repr(app)}, bake_client={repr(bake_client)})\n"
            + "accepted = inspect.signature(bake_serve_payloads).parameters\n"
            + "if options['bake_client'] and 'prepared_client' in accepted:\n"
            + "    options['prepared_client'] = True\n"
            + "if not bake_serve_payloads(config, project, **options):\n"
            + "    raise RuntimeError('Serving metadata preparation failed')\n";
        prepared = subprocess.run(
            [str(jac_path), "-c", serve_payloads],
            capture_output=True,
            text=True,
            timeout=timeout_s,
            env=seal_step_env(),
            cwd=str(stage_root)
        );
        if prepared.returncode != 0 {
            raise RuntimeError(
                "App serving metadata preparation failed: "
                    + (prepared.stderr or prepared.stdout).strip()[-4000:]
            );
        }
        require_serve_manifest(stage, (prepared.stdout or "").strip()[-4000:]);

        result = subprocess.run(
            [str(jac_path), "precompile", str(stage_root)] + seal_flags,
            capture_output=True,
            text=True,
            timeout=timeout_s,
            env=seal_step_env(),
            cwd=str(stage_root)
        );
        jac_path.unlink();
        if (
            result.returncode != 0
            or not (stage / "_precompiled" / "MANIFEST.json").is_file()
        ) {
            for stream_line in (
                (result.stderr or "") + "\n" + (result.stdout or "")
            ).splitlines() {
                if stream_line.strip() {
                    logger.error(f"seal stderr: {stream_line.rstrip()}");
                }
            }
            raise RuntimeError(
                f"App seal did not complete, so the deploy cannot produce a "
                f".jab: {(result.stderr or result.stdout).strip()[-2000:]}"
            );
        }
        output = (result.stdout or "").splitlines();
        for line in [
            line
            for line in output
            if line.startswith("Done!")
        ]
            + output[-12:] {
            if line.strip() {
                logger.info(f"seal: {line.strip()}");
            }
        }
        return stage;
    } except Exception {
        remove_stage_root(stage_root);
        raise;
    }
}

impl fat_bundle_setting(project_dir: str) -> tuple[bool, bool] {
    try {
        config = get_config_for_path(Path(project_dir));
    } except Exception as exc {
        logger.warning(f"fat_bundle check skipped, jac.toml unparseable: {exc}");
        return (False, False);
    }
    if config is None {
        return (False, False);
    }
    section = config.get_section("scale");
    if section is None or "fat_bundle" not in section {
        return (True, False);
    }
    return (bool(section.get("fat_bundle")), True);
}

impl fat_bundle_enabled(project_dir: str) -> bool {
    (enabled, _) = fat_bundle_setting(project_dir);
    return enabled;
}

impl seal_timeout_setting(project_dir: str) -> int {
    try {
        config = get_config_for_path(Path(project_dir));
    } except Exception as exc {
        logger.warning(f"seal_timeout check skipped, jac.toml unparseable: {exc}");
        return DEFAULT_SEAL_TIMEOUT_S;
    }
    if config is None {
        return DEFAULT_SEAL_TIMEOUT_S;
    }
    section = config.get_section("scale");
    if section is None or "seal_timeout" not in section {
        return DEFAULT_SEAL_TIMEOUT_S;
    }
    try {
        val = int(section.get("seal_timeout"));
    } except (TypeError, ValueError) {
        logger.warning("Ignoring non-integer [scale] seal_timeout in jac.toml.");
        return DEFAULT_SEAL_TIMEOUT_S;
    }
    return val if val > 0 else DEFAULT_SEAL_TIMEOUT_S;
}

impl seal_cache_setting(project_dir: str) -> (Path | None) {
    configured = os.environ.get("JAC_SEAL_CACHE", "");
    if not configured {
        try {
            config = get_config_for_path(Path(project_dir));
        } except Exception as exc {
            logger.debug(f"seal_cache check skipped, jac.toml unparseable: {exc}");
            return None;
        }
        section = config.get_section("scale") if config is not None else None;
        if section is None or not section.get("seal_cache") {
            return None;
        }
        configured = str(section.get("seal_cache"));
    }
    path = Path(configured).expanduser();
    return path if path.is_absolute() else Path(project_dir).resolve() / path;
}

impl _vendor_stage(stage: Path, seal_binary: bytes, pod_arch: str = "") {
    jac_path = stage.parent / ".seal-jac";
    jac_path.write_bytes(seal_binary);
    jac_path.chmod(0o755);
    script = _child_tree_script(
        jac_path,
        stage.parent,
        900,
        ("scale/utils/vendor_wheels.jac", ),
        Path(str(__file__)).parent.parent / "utils" / "vendor_wheels.jac"
    );
    cmd = [str(jac_path), "run", str(script), str(stage)];
    if pod_arch {
        import from jaclang.scale.utils.vendor_wheels { pod_wheel_target }
        target = pod_wheel_target(pod_arch);
        if target is not None {
            cmd.append(target.platform_tag());
        }
    }
    try {
        result = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            timeout=900,
            env=seal_step_env(),
            cwd=str(stage.parent)
        );
    } finally {
        jac_path.unlink(missing_ok=True);
    }
    if (result.returncode != 0 or not (stage / "_vendor" / "VENDOR.json").is_file()) {
        raise RuntimeError(
            f"Fat bundle vendoring failed, so the deploy cannot ship offline "
            f"deps: {(result.stderr or result.stdout).strip()[-300:]}"
        );
    }

    for line in f"{result.stdout}\n{result.stderr}".splitlines() {
        if line.strip() {
            logger.info(f"vendor: {line.strip()}");
        }
    }
}

impl _resolved_python_specs(stage: Path) -> list[str] {
    config = JacConfig.load(stage / "jac.toml");
    deps = resolve_plan(config).for_ecosystem("python");
    return get_python_provider().specs_for(deps);
}

impl _strip_external_record_lines(site: Path) {
    for record in sorted(site.`glob("*.dist-info/RECORD")) {
        lines = record.read_text(encoding="utf-8").splitlines(keepends=True);
        kept = [
            line
            for line in lines
            if not line.startswith("../")
        ];
        if len(kept) != len(lines) {
            record.write_text("".join(kept), encoding="utf-8");
        }
    }
}

impl staged_venv_files(stage: Path) -> list[Path] {
    venv = stage / ".jac" / "venv";
    marker = venv / VENV_DEPS_MARKER;
    if not marker.is_file() {
        return [];
    }
    site = get_venv_site_packages(venv);
    if not site.is_dir() {
        return [];
    }
    files = [marker];
    for path in sorted(site.rglob("*")) {
        if (
            path.is_file() and path.suffix != ".pyc" and "__pycache__" not in path.parts
        ) {
            files.append(path);
        }
    }
    return files;
}

impl _prune_seed_pip(site: Path, specs: list[str]) {
    import re;
    for spec in specs {
        if re.split(r"[<>=!~\[ ;@]", spec.strip())[0].lower() == "pip" {
            return;
        }
    }
    for item in sorted(site.iterdir()) {
        if item.name == "pip"
            or (item.name.startswith("pip-") and item.name.endswith(".dist-info")) {
            shutil.rmtree(str(item), ignore_errors=True);
        }
    }
}

impl _venv_stage(stage: Path, seal_binary: bytes, timeout_s: int) {
    jac_path = stage.parent / ".seal-jac";
    jac_path.write_bytes(seal_binary);
    jac_path.chmod(0o755);
    env = seal_step_env();

    env["PIP_NO_INDEX"] = "1";
    env["PIP_FIND_LINKS"] = str(stage / "_vendor" / "wheels");
    env["JAC_CLIENT_SKIP_NPM_INSTALL"] = "1";
    try {
        result = subprocess.run(
            [str(jac_path), "install"],
            capture_output=True,
            text=True,
            timeout=timeout_s,
            env=env,
            cwd=str(stage)
        );
    } finally {
        jac_path.unlink(missing_ok=True);
    }
    if result.returncode != 0 {
        raise RuntimeError(
            f"seal-time venv build failed (host cannot install the "
            f"pod-platform wheels?): "
            f"{(result.stderr or result.stdout).strip()[-300:]}"
        );
    }
    venv = stage / ".jac" / "venv";

    site = get_venv_site_packages(venv);
    if not site.is_dir() {
        raise RuntimeError(f"seal-time venv build left no site-packages under {venv}");
    }
    specs = _resolved_python_specs(stage);
    _prune_seed_pip(site, specs);
    _strip_external_record_lines(site);

    write_venv_deps_marker(venv, specs);
}

impl _input_digest(
    base: Path,
    sources: list[Path],
    binary: bytes,
    parts: list[str],
    tomls: dict[str, str]
) -> str {
    digest = hashlib.sha256();
    digest.update(hashlib.sha256(binary).digest());
    for part in parts {
        digest.update(part.encode("utf-8"));
        digest.update(b"\0");
    }
    for (toml_rel, toml_text) in sorted(tomls.items()) {
        digest.update(toml_rel.encode("utf-8"));
        digest.update(b"\0");
        digest.update(toml_text.encode("utf-8"));
        digest.update(b"\0");
    }
    for path in sorted(sources) {
        digest.update(path.relative_to(base).as_posix().encode("utf-8"));
        digest.update(b"\0");
        digest.update(f"{path.stat().st_mode & 0o777:o}".encode("utf-8"));
        digest.update(b"\0");
        digest.update(hashlib.sha256(path.read_bytes()).digest());
    }
    return digest.hexdigest();
}

impl seal_input_digest(
    base: Path,
    sources: list[Path],
    seal_binary: bytes,
    pod_arch: str,
    app_name: str,
    sanitized: (str | None),
    fat: bool,
    tomls: dict[str, str],
    bake_client: bool = False
) -> str {
    parts = [
        pod_arch,
        app_name,
        "fat" if fat else "thin",
        os.environ.get("JAC_SEAL_SKIP_VENV", ""),
        sanitized or "",
        active_profile_name(None)
    ];
    if bake_client {
        parts.append("client");
        parts.extend(client_build_env());
    }
    return _input_digest(base, sources, seal_binary, parts, tomls);
}

impl client_input_digest(
    base: Path,
    sources: list[Path],
    jac_binary: bytes,
    entry_rel: str,
    sanitized: (str | None),
    tomls: dict[str, str]
) -> str {
    return _input_digest(
        base,
        sources,
        jac_binary,
        [
            "client",
            entry_rel,
            sanitized or "",
            active_profile_name(None),
            *client_build_env()
        ],
        tomls
    );
}

impl _seal_cache_dir(base: Path) -> Path {
    return base / ".jac" / "seal-cache";
}

impl _client_cache_dir(base: Path) -> Path {
    return base / ".jac" / "client-cache";
}

impl cached_client_dist(base: Path, key: str) -> (Path | None) {
    cached = _client_cache_dir(base) / key;
    if not (cached / "index.html").is_file() {
        return None;
    }
    try {
        os.utime(cached, None);
    } except OSError as exc {
        logger.debug(f"Could not touch the reused client build: {exc}");
    }
    return cached;
}

impl remember_client_dist(base: Path, key: str, dist: str) {
    cache = _client_cache_dir(base);
    partial = cache / f"{key}.partial-{os.getpid()}";
    try {
        cache.mkdir(parents=True, exist_ok=True);
        shutil.rmtree(partial, ignore_errors=True);
        shutil.copytree(dist, partial);
        shutil.rmtree(cache / key, ignore_errors=True);
        os.replace(partial, cache / key);
        kept = sorted(
            [
                child
                for child in cache.iterdir()
                if child.is_dir() and ".partial-" not in child.name
            ],
            key=_mtime,
            reverse=True
        );
        for stale in kept[CLIENT_CACHE_KEEP:] {
            shutil.rmtree(stale, ignore_errors=True);
        }
    } except OSError as exc {
        logger.warning(f"Could not keep the client build for reuse: {exc}");
    } finally {
        shutil.rmtree(partial, ignore_errors=True);
    }
}

impl _mtime(path: Path) -> float {
    return path.stat().st_mtime;
}

impl _latest_seal(base: Path) -> (Path | None) {
    try {
        bundles = sorted(
            _seal_cache_dir(base).`glob("*.jab"), key=_mtime, reverse=True
        );
    } except OSError {
        return None;
    }
    return bundles[0] if bundles else None;
}

impl _seed_precompiled(stage: Path, seed: (Path | None)) -> int {
    if seed is None {
        return 0;
    }
    seeded = 0;
    try {
        with tarfile.open(str(seed), "r:gz") as tar {
            for member in tar.getmembers() {
                parts = Path(member.name).parts;
                if not member.isfile()
                    or len(parts) < 3
                    or parts[0] != "_precompiled"
                    or not member.name.endswith(".jir")
                    or ".." in parts {
                    continue;
                }
                source = stage.joinpath(*parts[2:]).with_suffix(".jac");
                if not source.is_file() {
                    continue;
                }
                data = tar.extractfile(member);
                if data is None {
                    continue;
                }
                target = stage.joinpath(*parts);
                target.parent.mkdir(parents=True, exist_ok=True);
                target.write_bytes(data.read());
                seeded += 1;
            }
        }
    } except (OSError, tarfile.TarError) as exc {
        logger.warning(f"Could not seed the seal from the previous bundle: {exc}");
    }
    return seeded;
}

impl _cached_seal(cache: Path, key: str) -> (bytes | None) {
    cached = cache / f"{key}.jab";
    try {
        raw = cached.read_bytes();
    } except OSError {
        return None;
    }
    try {
        os.utime(cached, None);
    } except OSError as exc {
        logger.debug(f"Could not touch the reused sealed bundle: {exc}");
    }
    return raw;
}

impl _bundle_ships(raw: bytes, member: str) -> bool {
    try {
        with tarfile.open(fileobj=io.BytesIO(raw), mode="r:gz") as sealed {
            return member in sealed.getnames();
        }
    } except (OSError, EOFError, tarfile.TarError) {
        return False;
    }
}

impl sealed_tomls(raw: bytes) -> dict[str, str] {
    tomls: dict[str, str] = {};
    with tarfile.open(fileobj=io.BytesIO(raw), mode="r:gz") as sealed {
        for member in sealed.getmembers() {
            if member.isfile() and Path(member.name).name == "jac.toml" {
                handle = sealed.extractfile(member);
                if handle is not None {
                    tomls[member.name] = handle.read().decode("utf-8");
                }
            }
        }
    }
    return tomls;
}

impl _seal_reusable(raw: bytes, manifest: str, bake_client: bool, fat: bool) -> bool {
    return _bundle_ships(raw, manifest)
        and (not bake_client or _bundle_ships(raw, BAKED_CLIENT_INDEX))
        and (not fat or _bundle_ships(raw, VENDORED_MANIFEST));
}

impl _remember_seal(
    cache: Path, key: str, raw: bytes, keep: int = SEAL_CACHE_KEEP, mode: int = 0o600
) {
    partial = "";
    try {
        cache.mkdir(parents=True, exist_ok=True);
        name = cache / f"{key}.{os.getpid()}.{os.urandom(4).hex()}.partial";
        fd = os.open(name, os.O_WRONLY | os.O_CREAT | os.O_EXCL, mode);
        partial = str(name);
        with os.fdopen(fd, "wb") as out {
            out.write(raw);
        }
        os.replace(partial, cache / f"{key}.jab");
        if keep > 0 {
            kept = sorted(cache.`glob("*.jab"), key=_mtime, reverse=True);
            for stale in kept[keep:] {
                stale.unlink(missing_ok=True);
            }
        }
    } except OSError as exc {
        logger.warning(f"Could not keep the sealed bundle for reuse: {exc}");
    } finally {
        if partial {
            Path(partial).unlink(missing_ok=True);
        }
    }
}

impl pack_jab(
    project_dir: str,
    seal_binary: bytes,
    pod_arch: str = "",
    fleet: any = None,
    client_ready: any = None,
    bake_client: bool = False
) -> bytes {
    if not seal_binary {
        raise ValueError(
            "pack_jab requires a host-runnable jac binary to seal the app "
            "image; none given."
        );
    }
    base = Path(project_dir).resolve();
    if not base.is_dir() {
        raise ValueError(
            f"App project directory does not exist: {base}. A deploy seals "
            "the project tree; check the code_folder path."
        );
    }
    excluded = source_filter_for(base);
    entry_module = sealed_entry_module(project_dir, fleet);
    if not entry_module {
        assert_entry_module_ships(base, excluded);
    }
    sources = bundle_source_files(base);
    check_fleet_entries(
        base, [path.relative_to(base).as_posix() for path in sources], excluded, fleet
    );
    if excluded.ignore_patterns {
        logger.info(
            f"Honoring {len(excluded.ignore_patterns)} .jacignore pattern(s) "
            f"while staging the app bundle."
        );
    }
    sanitized = shipped_jac_toml(project_dir, fleet);
    app_name = sealed_app_name(project_dir, fleet);
    tomls = nested_sanitized_tomls(base);
    def input_key(tree: Path, files: list[Path]) -> str {
        return seal_input_digest(
            tree,
            files,
            seal_binary,
            pod_arch,
            app_name,
            sanitized,
            fat_bundle_setting(project_dir)[0],
            tomls,
            bake_client
        );
    }
    report_rel = Path("_precompiled") / RESULT_NAME;
    seal_sources = [
        path
        for path in sources
        if not _is_client_dist(path.relative_to(base))
            and path.relative_to(base) != report_rel
    ];
    key = input_key(base, seal_sources);
    import from jaclang.server.sealed_serve { SERVE_MANIFEST_REL }
    shared = seal_cache_setting(project_dir);
    fat = fat_bundle_setting(project_dir)[0];
    cached = _cached_seal(_seal_cache_dir(base), key);
    if cached is not None
        and _seal_reusable(cached, SERVE_MANIFEST_REL, bake_client, fat) {
        logger.info(
            f"Reusing the sealed bundle for unchanged inputs ({key[:12]}); skipping the seal."
        );
        if shared is not None and not os.path.isfile(shared / f"{key}.jab") {
            _remember_seal(shared, key, cached, keep=0, mode=0o666);
        }
    } elif shared is not None {
        cached = _cached_seal(shared, key);
        if cached is not None
            and _seal_reusable(cached, SERVE_MANIFEST_REL, bake_client, fat) {
            logger.info(
                f"Reusing the sealed bundle for unchanged inputs ({key[:12]}) from "
                f"the shared seal cache {shared}; skipping the seal."
            );
            _remember_seal(_seal_cache_dir(base), key, cached);
        } else {
            cached = None;
        }
    } else {
        cached = None;
    }
    if cached is not None {
        if client_ready is not None {
            client_ready();
        }
        return cached if bake_client else _with_client_dist(cached, base);
    }
    staged = _precompile_app(
        base,
        seal_binary,
        sanitized,
        seal_timeout_setting(project_dir),
        app_name,
        seal_sources,
        tomls,
        _latest_seal(base),
        bake_client
    );

    try {
        (fat, fat_explicit) = fat_bundle_setting(project_dir);
        if fat {
            try {
                _vendor_stage(staged, seal_binary, pod_arch);
            } except Exception as exc {
                if fat_explicit {
                    raise;
                }

                shutil.rmtree(str(staged / "_vendor"), ignore_errors=True);
                logger.warning(
                    f"Fat bundle vendoring failed; shipping a thin bundle "
                    f"(pods will install python deps from PyPI at boot). "
                    f"Set [scale] fat_bundle = true to make this fatal, or "
                    f"fat_bundle = false to ship thin bundles that later "
                    f"deploys reuse. {exc}"
                );
            }
        }
        if (
            not os.environ.get("JAC_SEAL_SKIP_VENV")
            and (staged / "_vendor" / "wheels").is_dir()
        ) {
            try {
                _venv_stage(staged, seal_binary, seal_timeout_setting(project_dir));
            } except Exception as exc {
                shutil.rmtree(str(staged / ".jac" / "venv"), ignore_errors=True);
                logger.warning(
                    f"Seal-time venv staging failed; pods will build the venv "
                    f"at boot instead. {exc}"
                );
            }
        }
        buf = io.BytesIO();
        (tar, gz) = open_det_tar(buf);
        try {
            with tar {
                snapshot = [
                    staged / path.relative_to(base)
                    for path in seal_sources
                    if (staged / path.relative_to(base)).is_file()
                ];
                add_source_members(tar, staged, sources=snapshot);
                pre = staged / "_precompiled";
                count = 0;
                for path in sorted(pre.rglob("*")) {
                    if path.is_file() {
                        rel = path.relative_to(staged);
                        tar.add(str(path), arcname=str(rel), filter=det_tar_member);
                        count += 1;
                    }
                }
                logger.info(
                    f"Sealed {count} precompiled app-module artifacts into the .jab."
                );
                tar.add(
                    str(require_serve_manifest(staged)),
                    arcname=SERVE_MANIFEST_REL,
                    filter=det_tar_member
                );
                ven = staged / "_vendor";
                if ven.is_dir() {
                    wheel_count = 0;
                    for path in sorted(ven.rglob("*")) {
                        if path.is_file() {
                            rel = path.relative_to(staged);
                            tar.add(str(path), arcname=str(rel), filter=det_tar_member);
                            if path.suffix == ".whl" {
                                wheel_count += 1;
                            }
                        }
                    }
                    logger.info(
                        f"Fat bundle: vendored {wheel_count} wheel(s) into the "
                        f".jab; pods install python deps offline."
                    );
                }
                venv_files = staged_venv_files(staged);
                for path in venv_files {
                    rel = path.relative_to(staged);
                    tar.add(str(path), arcname=str(rel), filter=det_tar_member);
                }
                if venv_files {
                    logger.info(
                        f"Sealed a prebuilt venv ({len(venv_files)} files) "
                        f"into the .jab; pods skip the boot-time dependency "
                        f"install."
                    );
                }
                if bake_client {
                    baked = staged / Path(*_CLIENT_DIST);
                    if not (baked / "index.html").is_file() {
                        raise RuntimeError(
                            "The seal was asked to build the client but left no "
                            f"index.html under {baked}."
                        );
                    }
                    add_source_members(
                        tar,
                        staged,
                        sources=sorted(
                            path
                            for path in baked.rglob("*")
                            if path.is_file()
                        )
                    );
                }
                if sanitized is not None {
                    data = sanitized.encode("utf-8");
                    info = tarfile.TarInfo(name="jac.toml");
                    info.size = len(data);
                    tar.addfile(info, io.BytesIO(data));
                }
                for (toml_rel, toml_text) in tomls.items() {
                    data = toml_text.encode("utf-8");
                    info = tarfile.TarInfo(name=toml_rel);
                    info.size = len(data);
                    tar.addfile(info, io.BytesIO(data));
                }
            }
        } finally {
            gz.close();
        }
        raw = buf.getvalue();
        try {
            unchanged = len(snapshot) == len(seal_sources)
                and input_key(staged, snapshot) == key;
        } except OSError {
            unchanged = False;
        }
        if unchanged {
            _remember_seal(_seal_cache_dir(base), key, raw);
            if shared is not None {
                _remember_seal(shared, key, raw, keep=0, mode=0o666);
            }
        } else {
            logger.info(
                "The project changed while it was sealed; not keeping this bundle for reuse."
            );
        }
    } finally {
        remove_stage_root(staged.parent);
    }
    if client_ready is not None {
        client_ready();
    }
    return raw if bake_client else _with_client_dist(raw, base);
}

impl _with_client_dist(raw: bytes, base: Path) -> bytes {
    dist = [
        path
        for path in bundle_source_files(base)
        if _is_client_dist(path.relative_to(base))
    ];
    buf = io.BytesIO();
    (tar, gz) = open_det_tar(buf);
    try {
        with tar {
            with tarfile.open(fileobj=io.BytesIO(raw), mode="r:gz") as sealed {
                for member in sealed.getmembers() {
                    if _is_client_dist(Path(member.name)) {
                        continue;
                    }
                    tar.addfile(
                        member, sealed.extractfile(member) if member.isfile() else None
                    );
                }
            }
            add_source_members(tar, base, sources=dist);
        }
    } finally {
        gz.close();
    }
    return buf.getvalue();
}

impl content_address(raw: bytes) -> str {
    return hashlib.sha256(raw).hexdigest();
}

impl bundle_object_key(app_name: str, digest: str) -> str {
    return f"bundles/{app_name}/{digest}.jab";
}

impl _app_only_member(name: str) -> bool {
    import from jaclang.server.sealed_serve { SERVE_MANIFEST_REL }
    rel = Path(name);
    if rel.parts[0] == "_precompiled" or name == SERVE_MANIFEST_REL {
        return True;
    }
    gateway_roots = (".jac", "_vendor", "assets", "dist", "public");
    return rel.suffix in (".jac", ".py") and rel.parts[0] not in gateway_roots;
}

impl gateway_input_digest(raw: bytes) -> str {
    files: dict[str, any] = {};
    with tarfile.open(fileobj=io.BytesIO(raw), mode="r:gz") as sealed {
        for member in sealed.getmembers() {
            if not member.isdir() and not _app_only_member(member.name) {
                files[member.name] = member;
            }
        }
        digest = hashlib.sha256();
        for name in sorted(files) {
            member = files[name];
            handle = sealed.extractfile(member) if member.isfile() else None;
            body = handle.read() if handle else member.linkname.encode("utf-8");
            digest.update(name.encode("utf-8") + b"\0" + member.type);
            digest.update(hashlib.sha256(body).digest());
        }
    }
    return digest.hexdigest();
}

impl gateway_object_key(app_name: str, digest: str) -> str {
    return f"gateway/{app_name}/{digest}.jab";
}

impl ensure_jac_toml_cmd -> str {
    return (
        f"[ -f {APP_MOUNT_PATH}/jac.toml ] || "
        f"printf '[project]\\nname = \"app\"\\n' > {APP_MOUNT_PATH}/jac.toml"
    );
}
