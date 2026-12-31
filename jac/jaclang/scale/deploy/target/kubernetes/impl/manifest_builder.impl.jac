impl _output_tail(result: any, lines: int = 15) -> str {
    combined = ((result.stdout or "") + "\n" + (result.stderr or "")).strip();
    return "\n".join(combined.splitlines()[-lines:]);
}

impl _run_until_quiet(
    cmd: list[str], cwd: str, env: (dict[str, str] | None), quiet_s: float
) -> any {
    import subprocess;
    import threading;
    import time;
    proc = subprocess.Popen(
        cmd, cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True
    );
    out: list[str] = [];
    err: list[str] = [];
    heard = [time.monotonic()];
    def drain(stream: any, into: list[str]) {
        for line in stream {
            into.append(line);
            heard[0] = time.monotonic();
        }
    }
    readers = [
        threading.Thread(target=drain, args=(proc.stdout, out), daemon=True),
        threading.Thread(target=drain, args=(proc.stderr, err), daemon=True)
    ];
    for reader in readers {
        reader.start();
    }
    try {
        while proc.poll() is None {
            if time.monotonic() - heard[0] > quiet_s {
                raise subprocess.TimeoutExpired(cmd, quiet_s);
            }
            time.sleep(min(1.0, quiet_s / 4));
        }
    } except BaseException as e {
        proc.kill();
        proc.wait();
        for reader in readers {
            reader.join(timeout=5);
        }
        if isinstance(e, subprocess.TimeoutExpired) {
            raise subprocess.TimeoutExpired(
                cmd, quiet_s, output="".join(out), stderr="".join(err)
            ) from None;
        }
        raise;
    }
    for reader in readers {
        reader.join();
    }
    return subprocess.CompletedProcess(
        cmd, proc.returncode, "".join(out), "".join(err)
    );
}

impl _is_transient_client_build_failure(output: str) -> bool {
    lowered = output.lower();
    for marker in _TRANSIENT_CLIENT_BUILD_MARKERS {
        if marker in lowered {
            return True;
        }
    }
    return False;
}

impl _membership_diagnosis(output: str, base: any, excluded: any) -> str {
    import re;
    import from pathlib { Path }
    base_prefix = str(base).replace("\\", "/").rstrip("/") + "/";
    lines: list[str] = [];
    seen: set[str] = set();
    tried: set[str] = set();
    for token in re.findall(r"[\w.\\/-]+", output) {
        cand = token.replace("\\", "/").rstrip(".");
        if cand.startswith(base_prefix) {
            cand = cand[len(base_prefix):];
        }
        if cand in tried {
            continue;
        }
        tried.add(cand);
        variants = [cand];
        if "/" not in cand and "." in cand and not cand.startswith(".") {
            stem = cand.replace(".", "/");
            variants.extend([f"{stem}.jac", f"{stem}.py", stem]);
        }
        for variant in variants {
            if not variant or variant.startswith("/") or ".." in variant.split("/") {
                continue;
            }
            rel = Path(variant);
            if rel.name == "jac.toml" or rel.as_posix() in seen {
                continue;
            }
            if not (base / rel).exists() or not excluded.excludes(rel) {
                continue;
            }
            if excluded.is_build_tree(rel) {
                continue;
            }
            seen.add(rel.as_posix());
            lines.append(f"  - {rel.as_posix()}: {excluded.exclusion_reason(rel)}");
            break;
        }
    }
    if not lines {
        return "";
    }
    shown = lines[:_MEMBERSHIP_DIAGNOSIS_SHOWN];
    if len(lines) > _MEMBERSHIP_DIAGNOSIS_SHOWN {
        shown.append(f"  ... and {len(lines) - _MEMBERSHIP_DIAGNOSIS_SHOWN} more");
    }
    return (
        "\nThe client build ran on the bundle's staged sources, and these "
        "files named in its output never ship:\n"
        + "\n".join(shown)
        + "\nDrop the exclusion or remove the reference. Values the client "
        "needs at build time belong under [client.vite.define] in jac.toml; "
        "secrets stay server-side in [scale.secrets] or pod env and never "
        "reach the client."
    );
}

impl _vite_env_keys(base: any) -> dict[str, list[str]] {
    import from pathlib { Path }
    found: dict[str, list[str]] = {};
    for name in _VITE_BUILD_ENV_FILES {
        env_file: Path = Path(base, name);
        if not env_file.is_file() {
            continue;
        }
        keys: list[str] = [];
        text: str = env_file.read_text(encoding="utf-8", errors="replace");
        for raw in text.splitlines() {
            line: str = raw.strip();
            if line.startswith("export ") {
                line = line[len("export "):].lstrip();
            }
            if not line or line.startswith("#") or "=" not in line {
                continue;
            }
            key = line.split("=", 1)[0].strip();
            if key.startswith("VITE_") and key not in keys {
                keys.append(key);
            }
        }
        if keys {
            found[name] = keys;
        }
    }
    return found;
}

impl pdb_spec(
    replica_floor: int, max_unavailable: int, min_available: (int | None) = None
) -> dict[str, any] | None {
    if min_available is not None {
        return {"minAvailable": min_available};
    }
    if max_unavailable >= replica_floor {
        return None;
    }
    return {"maxUnavailable": max_unavailable};
}

impl _is_named_list(items: list[object]) -> bool {
    if not items {
        return False;
    }
    for item in items {
        if not isinstance(item, dict) or "name" not in item {
            return False;
        }
    }
    return True;
}

impl merge_manifest_overlay(base: any, overlay: any) -> any {
    if isinstance(base, dict) and isinstance(overlay, dict) {
        merged = dict(base);
        for (key, value) in overlay.items() {
            merged[key] = merge_manifest_overlay(base.get(key), value)
                if key in base
                else value;
        }
        return merged;
    }
    if (
        isinstance(base, list)
        and isinstance(overlay, list)
        and _is_named_list(base)
        and _is_named_list(overlay)
    ) {
        overlay_by_name = {item["name"]: item for item in overlay};
        merged_list: list[any] = [];
        for item in base {
            item_name = item["name"];
            if item_name in overlay_by_name {
                merged_list.append(
                    merge_manifest_overlay(item, overlay_by_name.pop(item_name))
                );
            } else {
                merged_list.append(item);
            }
        }
        for item in overlay {
            if item["name"] in overlay_by_name {
                merged_list.append(item);
            }
        }
        return merged_list;
    }
    return overlay;
}

impl with_config_revision(manifest: dict[str, any], revision: str) -> dict[str, any] {
    if not revision {
        return manifest;
    }
    return dict(
        merge_manifest_overlay(
            manifest,
            {
                "spec": {
                    "template": {
                        "metadata": {
                            "annotations": {CONFIG_REVISION_ANNOTATION: str(revision)}
                        }
                    }
                }
            }
        )
    );
}

impl ManifestBuilder._gateway_cfg -> dict[str, any] {
    if self.gateway_config is not None {
        return normalize_gateway_config(self.gateway_config);
    }
    return get_scale_config().get_gateway_config();
}

impl ManifestBuilder._project_config -> any {
    import os;
    if not self.project_dir or not os.path.isdir(self.project_dir) {
        return None;
    }

    return _project_config(self.project_dir);
}

impl ManifestBuilder._derive_fleet(app_config: AppConfig) -> FleetSpec {
    cfg = self._project_config();
    if cfg is not None and cfg.is_workspace {
        root_dir = str(cfg.project_root) if cfg.project_root else self.project_dir;
        fleet = fleet_from_config(
            cfg,
            app_config.served_app,
            project_root=root_dir,
            relative_to=self.project_dir
        );
    } else {
        name = app_config.app_name or self.k8s_config.app_name;
        if not name {
            raise ValueError(
                "Cannot name the app's pod: no app_name is set. Set "
                "[project].name in jac.toml."
            );
        }
        fleet = solo_fleet(
            name, app_config.file_name, client=self._has_client_source()
        );
    }
    for (app, cfg_over) in self.app_overrides.items() {
        merged = dict(fleet.overrides.get(app, {}));
        merged.update(dict(cfg_over) if isinstance(cfg_over, dict) else {});
        fleet.overrides[app] = merged;
    }
    return fleet;
}

impl ManifestBuilder._fleet(app_config: AppConfig) -> FleetSpec {
    if self.fleet is None {
        self.fleet = self._derive_fleet(app_config);
    }
    return self.fleet;
}

impl ManifestBuilder._injector_object_key(svc_name: str) -> str {
    if svc_name == GATEWAY_NAME and self._gateway_object_key {
        return self._gateway_object_key;
    }
    return self._bundle_object_key;
}

impl ManifestBuilder._prepare_injector(app_config: AppConfig) -> BinaryInjector {
    proj = self.project_dir or app_config.code_folder;
    self.project_dir = proj;
    fleet = self._fleet(app_config);
    bake = self._seal_bakes_client(proj);
    (client_wait, client_ready) = (None, None)
        if bake
        else self._start_client_build(proj);
    if bake {
        console.print("Building the client bundle in the seal, from the same compile.");
    }
    try {
        selection = select_injector(
            self.k8s_config.bundle_storage_class,
            k8s_safe_name(self.k8s_config.app_name),
            self.k8s_config.namespace,
            proj,
            dry_run=self.dry_run,
            access_mode=self.k8s_config.bundle_access_mode,
            fleet=fleet,
            client_ready=client_wait,
            bake_client=bake,
            pod_arch=self.pod_arch
        );
    } except Exception {
        if client_wait is not None {
            client_wait();
        }
        raise;
    }
    if client_ready is not None {
        client_ready();
    }
    return selection[0];
}

impl ManifestBuilder._injector_from_build(
    app_config: AppConfig, pod_arch: (str | None) = None
) -> BinaryInjector {
    import os;
    arch = pod_arch if pod_arch is not None else self.pod_arch;
    if pod_arch is None
        and not arch
        and (not self.dry_run or os.environ.get("JAC_NODE_ARCH")) {
        arch = node_arch();
    }
    return BinaryInjector.from_build(
        self.from_build,
        k8s_safe_name(self.k8s_config.app_name),
        self.project_dir,
        shipped_tomls(self.project_dir, self._fleet(app_config)),
        pod_arch=arch,
        storage_class=self.k8s_config.bundle_storage_class,
        access_mode=self.k8s_config.bundle_access_mode,
        dry_run=self.dry_run
    );
}

impl ManifestBuilder._install_app_deps(
    project_dir: str, jac_bin: str, env: (dict[str, str] | None)
) -> str {
    import subprocess;

    console.print("Installing the app's dependencies on the build host.");
    try {
        result = subprocess.run(
            [jac_bin, "install"],
            cwd=project_dir,
            capture_output=True,
            text=True,
            timeout=_DEP_INSTALL_TIMEOUT_S,
            env=env
        );
    } except subprocess.TimeoutExpired {
        return f"'jac install' timed out after {_DEP_INSTALL_TIMEOUT_S}s";
    } except OSError as exc {
        return f"'jac install' could not run: {exc}";
    }
    if result.returncode != 0 {
        return f"'jac install' exited {result.returncode}:\n{_output_tail(result)}";
    }
    return "";
}

impl client_build_alongside_seal -> bool {
    import os;
    if not os.path.isfile("/proc/meminfo") {
        return False;
    }
    return memory_headroom_bytes()
        >= _CLIENT_BUILD_ALONGSIDE_SEAL_GIB * 1024 * 1024 * 1024;
}

impl ManifestBuilder._start_client_build(project_dir: str) -> tuple[any, any] {
    if self.dry_run or not self._client_entry() or not client_build_alongside_seal() {
        self._build_client_bundle(project_dir);
        return (None, None);
    }
    import threading;
    failure: list[BaseException] = [];
    def build {
        try {
            self._build_client_bundle(project_dir);
        } except BaseException as exc {
            failure.append(exc);
        }
    }
    worker = threading.Thread(target=build, name="client-bundle", daemon=True);
    worker.start();
    console.print("Building the client bundle while the app is sealed.");
    def join_build {
        worker.join();
    }
    def ready {
        worker.join();
        if failure {
            raise failure[0];
        }
    }
    return (join_build, ready);
}

impl ManifestBuilder._client_entry_rel(
    project_dir: str
) -> (tuple[str, any, any] | None) {
    import from pathlib { Path }
    if self._client_checked {
        return self._client_check;
    }
    self._client_checked = True;
    client_entry = self._client_entry();
    if client_entry
        and not self._declared_client_entry()
        and not self._has_client_source() {
        client_entry = "";
    }
    if not client_entry {
        if self.client_entry is not None {
            console.print(
                "The deploy declares no client entry (client_entry = \"\"); "
                "skipping the client build."
            );
        } else {
            console.print(
                "The served app has no client target and the project has no "
                "client source (no pages/ or components/ directory, no "
                "[client] table in jac.toml); skipping the client build."
            );
        }
        return None;
    }
    base = Path(project_dir);
    entry_rel = Path(client_entry);
    if entry_rel.is_absolute() {
        try {
            entry_rel = entry_rel.relative_to(base);
        } except ValueError {
            raise ValueError(
                f"The client entry '{client_entry}' is outside the project "
                f"tree, so the bundle cannot ship it. Point the served app's "
                f"entry-point at a path inside the project root."
            );
        }
    }
    if ".." in entry_rel.parts {
        raise ValueError(
            f"The client entry '{client_entry}' reaches outside the project "
            f"tree, so the bundle cannot ship it. Point the served app's "
            f"entry-point at a path inside the project root."
        );
    }
    if not (base / entry_rel).is_file() {
        if self._declared_client_entry() {
            raise ValueError(
                f"The client entry '{client_entry}' does not exist under "
                f"{base}, so the deploy would ship a served app with no "
                f"client to serve. Fix the app's entry-point, or set "
                f"client_entry = \"\" to deploy without a client."
            );
        }
        console.print(
            f"No client entry is declared and '{client_entry}' does not "
            f"exist; skipping the client build. Give the served app a client "
            f"by making its kind one that ships a client (web-app, "
            f"web-static, desktop, or mobile under [project] or "
            f"[apps.<name>]) to build one."
        );
        return None;
    }
    excluded = source_filter_for(base);
    if excluded.excludes(entry_rel) {
        raise ValueError(
            f"The client entry '{entry_rel.as_posix()}' never ships: "
            f"{excluded.exclusion_reason(entry_rel)}. The client build runs "
            f"on exactly what the bundle ships, so it cannot build from "
            f"this file. Drop the exclusion, or point the served app's "
            f"entry-point at a module the bundle ships."
        );
    }
    for (env_name, keys) in _vite_env_keys(base).items() {
        console.warning(
            f"'{env_name}' declares {', '.join(keys)}, and the client build "
            f"runs on the bundle's staged sources, which never include "
            f".env files, so those compile to undefined in the served JS. "
            f"Values the client needs at build time belong under "
            f"[client.vite.define] in jac.toml; secrets stay server-side "
            f"and never reach the client."
        );
    }
    self._client_check = (client_entry, entry_rel, excluded);
    return self._client_check;
}

impl ManifestBuilder._seal_bakes_client(project_dir: str) -> bool {
    import from pathlib { Path }
    if self.dry_run or host_toolchain_path(project_dir) {
        return False;
    }
    checked = self._client_entry_rel(project_dir);
    if checked is None {
        return False;
    }
    sealed = entry_module_rel(project_dir);
    return sealed is not None and Path(checked[1]) == Path(sealed);
}

impl ManifestBuilder._build_client_bundle(project_dir: str) {
    import os;
    import shutil;
    import subprocess;
    import from pathlib { Path }

    checked = self._client_entry_rel(project_dir);
    if checked is None {
        return;
    }
    (client_entry, entry_rel, excluded) = checked;
    base = Path(project_dir);
    if self.dry_run {
        console.print(
            f"dry-run: skipped the host client bundle build ({client_entry})."
        );
        return;
    }
    import time;
    pinned = host_toolchain_path(project_dir);
    jac_bin = pinned or jac_executable();
    jac_env = release_binary_env() if pinned else None;
    if pinned {
        console.print(
            "Building with the jac release this app pins, not the one "
            f"running this deploy ({pinned})."
        );
    }
    sources = client_build_sources(base);
    sanitized = sanitized_jac_toml(base);
    tomls = nested_sanitized_tomls(base);
    jac_binary = Path(shutil.which(jac_bin) or jac_bin).read_bytes();
    key = client_input_digest(
        base, sources, jac_binary, entry_rel.as_posix(), sanitized, tomls
    );
    cached = cached_client_dist(base, key);
    if cached is not None {
        _install_client_dist(str(cached), project_dir);
        console.print(
            f"Reusing the client bundle built from unchanged inputs ({key[:12]}); "
            "skipping the client build."
        );
        return;
    }
    stage_root = _stage_app(base, sanitized, sources, tomls);
    stage = str(stage_root / "app");
    dist_candidates = self._client_dist_candidates(stage, entry_rel);
    try {
        for stale in dist_candidates {
            shutil.rmtree(stale, ignore_errors=True);
        }
        dep_error = self._install_app_deps(stage, jac_bin, jac_env);
        if dep_error {
            console.warning(
                f"The app's dependencies did not install on the build host, "
                f"so the client build may fail on a missing import. "
                f"{dep_error}"
            );
        }
        console.print(
            f"Building the client bundle on the host, from the bundle's "
            f"staged sources ({client_entry})."
        );
        attempt = 0;
        while True {
            attempt += 1;
            try {
                result = _run_until_quiet(
                    [jac_bin, "build", "--as", "client", entry_rel.as_posix()],
                    stage,
                    jac_env,
                    _CLIENT_BUILD_QUIET_S
                );
            } except subprocess.TimeoutExpired {
                if attempt >= _CLIENT_BUILD_ATTEMPTS {
                    raise RuntimeError(
                        f"client build timed out ({client_entry}): it printed "
                        f"nothing for {_CLIENT_BUILD_QUIET_S}s on all "
                        f"{_CLIENT_BUILD_ATTEMPTS} attempts. The pod serves "
                        f"the bundle built here and never rebuilds it - fix "
                        f"the client build and redeploy."
                    );
                }
                console.print(
                    f"Client build timed out: it printed nothing for "
                    f"{_CLIENT_BUILD_QUIET_S}s (attempt {attempt} of "
                    f"{_CLIENT_BUILD_ATTEMPTS}); retrying."
                );
                time.sleep(_CLIENT_BUILD_RETRY_PAUSE_S);
                continue;
            }
            if result.returncode == 0 {
                break;
            }
            output = ((result.stdout or "") + "\n" + (result.stderr or "")).strip();
            tail = _output_tail(result);
            if (
                attempt < _CLIENT_BUILD_ATTEMPTS
                and _is_transient_client_build_failure(output)
            ) {
                console.print(
                    f"Client build hit a transient install/network failure "
                    f"(attempt {attempt} of {_CLIENT_BUILD_ATTEMPTS}); "
                    f"retrying.\n{tail}"
                );
                time.sleep(_CLIENT_BUILD_RETRY_PAUSE_S);
                continue;
            }
            cause = (
                f"\nIts dependencies did not install on this host first, "
                f"which is the likely cause: {dep_error}"
                    if dep_error
                    else ""
            );
            parked = _membership_diagnosis(output, base, excluded);
            raise RuntimeError(
                f"client build failed ({client_entry}, exit "
                f"{result.returncode}). The pod serves the bundle built "
                f"here and never rebuilds it - fix the client build and "
                f"redeploy.\n{tail}{cause}{parked}"
            );
        }
        dist = "";
        for candidate in dist_candidates {
            if os.path.isfile(os.path.join(candidate, "index.html")) {
                dist = candidate;
                break;
            }
        }
        if not dist {
            looked = ", ".join([os.path.relpath(d, stage) for d in dist_candidates]);
            raise RuntimeError(
                f"client build produced no index.html under {looked} "
                f"({client_entry}); the gateway would have nothing to serve."
            );
        }
        _install_client_dist(dist, project_dir);
        staged = [Path(stage) / path.relative_to(base) for path in sources];
        if all(path.is_file() for path in staged)
            and client_input_digest(
                Path(stage), staged, jac_binary, entry_rel.as_posix(), sanitized, tomls
            )
                == key {
            remember_client_dist(base, key, dist);
        } else {
            console.print(
                "The project changed while the client was built; not keeping this "
                "build for reuse."
            );
        }
    } finally {
        remove_stage_root(stage_root);
    }
    console.print("Client bundle built; shipping it to the gateway pod.");
}

impl _install_client_dist(dist: str, project_dir: str) {
    import os;
    import shutil;
    target = os.path.join(project_dir, ".jac", "client", "dist");
    incoming = target + ".incoming";
    outgoing = target + ".outgoing";
    os.makedirs(os.path.dirname(target), exist_ok=True);
    shutil.rmtree(incoming, ignore_errors=True);
    shutil.rmtree(outgoing, ignore_errors=True);
    shutil.copytree(dist, incoming);
    if os.path.isdir(target) {
        os.replace(target, outgoing);
    }
    os.replace(incoming, target);
    shutil.rmtree(outgoing, ignore_errors=True);
}

impl ManifestBuilder._client_dist_candidates(stage: str, entry_rel: any) -> list[str] {
    import os;
    client_dir = os.path.join(stage, ".jac", "client");
    candidates: list[str] = [];
    cfg = self._project_config();
    if cfg is not None {
        import from jaclang.project.client_paths { client_workspace_app }
        app = client_workspace_app(
            cfg, os.path.join(self.project_dir, entry_rel.as_posix())
        );
        if app is not None {
            candidates.append(os.path.join(client_dir, app.name, "dist"));
        }
    }
    candidates.append(os.path.join(client_dir, "dist"));
    return candidates;
}

impl ManifestBuilder.generate_manifests(
    app_config: AppConfig, image: str
) -> dict[str, any] {
    self.project_dir = self.project_dir or app_config.code_folder;
    fleet = self._fleet(app_config);
    self._bundle_files();
    if self.injector is not None {
        injector = self.injector;
    } elif self.from_build {
        injector = self._injector_from_build(app_config);
    } else {
        injector = self._prepare_injector(app_config);
    }
    self._bundle_object_key = injector._object_key;
    if injector._bundle_bytes {
        injector._gateway_object_key = gateway_object_key(
            k8s_safe_name(self.k8s_config.app_name),
            gateway_input_digest(injector._bundle_bytes)
        );
        self._gateway_object_key = injector._gateway_object_key;
    }
    self._toolchain_object_key = injector._toolchain_object_key;
    self._pod_binary_sha256 = injector._pod_binary_sha256;

    pod_specs = self.generate_service_pod_specs(app_config, image);
    deployments: dict[str, dict[str, any]] = {};
    services: dict[str, dict[str, any]] = {};
    scaling: dict[str, dict[str, any]] = {};
    pdbs: dict[str, dict[str, any]] = {};

    for (svc_name, pod_spec) in pod_specs.items() {
        deployments[svc_name] = self._build_deployment_manifest(svc_name, pod_spec);
        services[svc_name] = self._build_service_manifest(svc_name);
        scaling[svc_name] = self._resolve_scaling(
            svc_name, deployments[svc_name], services[svc_name]
        );
        deployments[svc_name]["metadata"].setdefault("annotations", {})[
            REPLICA_FLOOR_ANNOTATION
        ] = str(scaling[svc_name]["replica_floor"]);
        pdb = self._build_pdb_manifest(svc_name, scaling[svc_name].get("mode"));
        if pdb is not None {
            pdbs[svc_name] = pdb;
        }
    }
    if self._gateway_object_key {
        import hashlib;
        import json;
        release_inputs = [
            self._gateway_object_key,
            image,
            self._toolchain_object_key,
            self._pod_binary_sha256,
            self.deploy_context.env_list
        ];
        fingerprint = hashlib.sha256(
            json.dumps(release_inputs, sort_keys=True).encode("utf-8")
        ).hexdigest();
        for deployment in deployments.values() {
            deployment["spec"]["template"]["metadata"].setdefault("annotations", {})[
                GATEWAY_RELEASE_ANNOTATION
            ] = fingerprint;
        }
    }
    self._validate_http_activation_rules(scaling);

    bundle: dict[str, any] = {
        "deployments": deployments,
        "services": services,
        "scaling": scaling,
        "pdbs": pdbs,
        "pod_specs": pod_specs,
        "fleet": fleet,
        "gateway_config": self._gateway_cfg()
    };

    bundle["injector"] = injector;
    for manifest in injector.extra_manifests(
        k8s_safe_name(self.k8s_config.app_name), self.k8s_config.namespace
    ) {
        if manifest.get("kind") == "PersistentVolumeClaim" {
            pvcs_from_injector = bundle.get("pvcs", {});
            pvcs_from_injector[manifest["metadata"]["name"]] = manifest;
            bundle["pvcs"] = pvcs_from_injector;
        }
    }

    shared_pvcs = self._build_shared_pvc_manifests();
    if shared_pvcs {
        merged_pvcs = bundle.get("pvcs", {});
        merged_pvcs.update(shared_pvcs);
        bundle["pvcs"] = merged_pvcs;
    }
    user_secret = self._build_user_secret_manifest();
    if user_secret is not None {
        bundle["user_secret"] = user_secret;
        bundle["admin_password_rules"] = AuthSettings.from_table(
            self._serve_config().auth, dict(user_secret["stringData"])
        ).password;
    }
    ingress_cfg: dict[str, any] = self._gateway_cfg().get("ingress", {});
    ingress = self._build_ingress_manifest(ingress_cfg);
    if ingress is not None {
        bundle["ingress"] = ingress;
    }

    if getattr(self.k8s_config, "ops_console", False) {
        import from jaclang.scale.deploy.target.kubernetes.ops_rbac { build_ops_rbac }
        if self._service_account_name() == ops_sa_name(self.k8s_config.app_name) {
            raise ValueError(
                f"[scale.kubernetes].service_account_name = "
                f"'{self._service_account_name()}' is the ServiceAccount the "
                f"Ops Console Role is bound to, so every pod would run as it "
                f"and inherit the console's rights. Set service_account_name "
                f"to another account, or leave it empty."
            );
        }
        if self._service_account_name() and self.logger {
            self.logger.warning(
                f"[scale.kubernetes].service_account_name = "
                f"'{self._service_account_name()}' does not apply to the "
                f"gateway while ops_console is on: it runs as "
                f"'{ops_sa_name(self.k8s_config.app_name)}'. Pre-create that "
                f"ServiceAccount to give the gateway a cloud identity."
            );
        }
        bundle["ops_rbac"] = build_ops_rbac(
            self.k8s_config.app_name,
            self.k8s_config.namespace,
            ops_sa_name(self.k8s_config.app_name),
            bool(getattr(self.k8s_config, "ops_console_mutations", False))
        );
    } elif getattr(self.k8s_config, "ops_console_mutations", False) {
        if self.logger {
            self.logger.warning(
                "[scale.kubernetes].ops_console_mutations is set but "
                "ops_console is false; no Ops Console RBAC will be provisioned. "
                "Set ops_console = true to enable it."
            );
        }
    }
    self._check_pod_config_resolves(deployments, user_secret);
    return bundle;
}

impl ManifestBuilder.check_pod_config(app_config: AppConfig, image: str) {
    self.project_dir = self.project_dir or app_config.code_folder;
    pod_specs = self.generate_service_pod_specs(app_config, image);
    deployments = {
        svc_name: self._build_deployment_manifest(svc_name, pod_spec)
        for (svc_name, pod_spec) in pod_specs.items()
    };
    self._check_pod_config_resolves(deployments, self._build_user_secret_manifest());
}

impl ManifestBuilder._check_deploy_settings_resolve {
    import from pathlib { Path }

    config = get_config_for_path(Path(self.project_dir));
    if config is None {
        return;
    }
    shipped: set = set();
    for value in self.secrets.values() {
        if isinstance(value, str) {
            shipped.add(value);
        }
    }
    for value in self.k8s_config.to_dict().values() {
        if isinstance(value, str) {
            shipped.add(value);
        }
    }
    report_env_findings(
        [
            ref
            for ref in config.unresolved
            if ref.raw in shipped
        ],
        "jac.toml reads environment variables this machine does not have, so the "
        "deploy would ship these settings as literal ${...} text:",
        hint="Export each one or put it in the project .env, "
        "or give it a ${VAR:-default}."
    );
}

impl ManifestBuilder._check_pod_config_resolves(
    deployments: dict[str, dict[str, any]], user_secret: dict[str, any] | None
) {
    import from pathlib { Path }

    base = Path(self.project_dir);
    self._check_deploy_settings_resolve();
    base_toml = sanitized_jac_toml(base);
    if base_toml is None {
        return;
    }
    nested = nested_sanitized_tomls(base);
    excluded = source_filter_for(base);
    secret_keys = set(dict(dict(user_secret or {}).get("stringData", {})).keys());
    affected: dict[str, list[str]] = {};
    for (svc_name, deployment) in deployments.items() {
        container = deployment["spec"]["template"]["spec"]["containers"][0];
        environ = self._pod_environ(container, secret_keys);
        if environ is None {
            continue;
        }
        tomls = self._pod_tomls(base, excluded, "jac.toml", base_toml, environ);
        nearest = self._nearest_nested_toml(nested, environ.get("JAC_SV_FILE", ""));
        if nearest {
            tomls.update(
                self._pod_tomls(base, excluded, nearest, nested[nearest], environ)
            );
        }
        for (rel, text) in tomls.items() {
            for problem in unresolved_toml_references(text, environ) {
                affected.setdefault(f"{rel}: {problem}", []).append(svc_name);
            }
        }
    }
    if not affected {
        return;
    }
    lines: list[str] = [];
    for (problem, pods) in affected.items() {
        scope = "every pod" if len(pods) == len(deployments) else ", ".join(pods);
        lines.append(f"  {problem} ({scope})");
    }
    raise ValueError(
        "jac.toml reads environment variables the deployed pods will not have, "
        "so these settings cannot resolve at boot:\n"
            + "\n".join(lines)
            + "\nSupply each one through [scale.secrets] or the app's env, or give "
            "it a ${VAR:-default}."
    );
}

impl ManifestBuilder._pod_environ(
    container: dict[str, any], secret_keys: set[str]
) -> dict[str, str] | None {
    environ: dict[str, str] = {
        name: ""
        for name in ("HOSTNAME", "KUBERNETES_SERVICE_HOST", "KUBERNETES_SERVICE_PORT")
    };
    for `entry in container.get("env", []) or [] {
        environ[str(`entry.get("name"))] = str(`entry.get("value", ""));
    }
    for source in container.get("envFrom", []) or [] {
        if dict(source.get("secretRef") or {}).get("name")
            != self._user_secret_name() {
            return None;
        }
        for key in secret_keys {
            environ.setdefault(key, "");
        }
    }
    if self.k8s_config.database_enabled() {
        environ.setdefault(DATABASE_URL_ENV, "");
    }
    return environ;
}

impl ManifestBuilder._pod_tomls(
    base: any, excluded: any, toml_rel: str, toml_text: str, environ: dict[str, str]
) -> dict[str, str] {
    import tomllib;
    import from pathlib { Path, PurePosixPath }
    environment = dict(tomllib.loads(toml_text).get("environment", {}) or {});
    profile = environ.get("JAC_PROFILE", "").strip()
        or str(environment.get("default_profile", "") or "").strip();
    names = [f"jac.{profile}.toml"] if profile else [];
    names.append("jac.local.toml");
    folder = PurePosixPath(toml_rel).parent;
    tomls = {toml_rel: toml_text};
    for name in names {
        rel = (folder / name).as_posix();
        path = Path(base) / rel;
        if path.is_file() and not excluded.excludes(Path(rel)) {
            tomls[rel] = path.read_text(encoding="utf-8");
        }
    }
    return tomls;
}

impl ManifestBuilder._nearest_nested_toml(nested: dict[str, str], sv_file: str) -> str {
    import from pathlib { PurePosixPath }
    nearest = "";
    for rel in nested {
        if sv_file
            and PurePosixPath(sv_file).is_relative_to(PurePosixPath(rel).parent)
            and len(rel) > len(nearest) {
            nearest = rel;
        }
    }
    return nearest;
}

impl ManifestBuilder.generate_service_pod_specs(
    app_config: AppConfig, image: str
) -> dict[str, dict[str, any]] {
    fleet = self._fleet(app_config);
    if fleet.is_empty() {
        raise ValueError(
            "Nothing to deploy: the fleet has no apps. Declare [apps] in "
            "jac.toml or set [project].name."
        );
    }

    specs: dict[str, dict[str, any]] = {};
    for svc_name in fleet.names() {
        specs[svc_name] = self._build_service_pod_spec(svc_name, image);
    }
    specs[GATEWAY_NAME] = self._build_gateway_pod_spec(image);

    if self.logger {
        self.logger.info(
            f"Generated {len(specs)} pod-spec stubs "
            f"(1 gateway + {len(fleet.members)} apps)",
            {"image": image, "namespace": self.k8s_config.namespace}
        );
    }
    return specs;
}

impl ManifestBuilder._serve_config -> ServeConfig {
    cached = self._serve_config_cache;
    if cached is not None {
        return cached;
    }
    project = self._shipped_config()
        if self.project_dir
        else get_scale_config().get_jac_config();
    serve: ServeConfig = project.serve if project is not None else ServeConfig();
    self._serve_config_cache = serve;
    return serve;
}

impl ManifestBuilder._shipped_config -> (JacConfig | None) {
    import from pathlib { Path }
    app_dir = Path(self.project_dir);
    if not (app_dir / "jac.toml").is_file() {
        return None;
    }
    return JacConfig.resolve(start_path=app_dir);
}

impl ManifestBuilder._drain_timeout -> int {
    return int(self._serve_config().timeouts.drain);
}

impl ManifestBuilder._signing_secret -> str {
    configured = str(self.secrets.get(SIGNING_SECRET_ENV) or "").strip();
    if configured {
        return configured;
    }
    from_project = str(self._serve_config().auth.get('secret') or '').strip();
    if from_project {
        return from_project;
    }
    return PLACEHOLDER_JWT_SECRET;
}

impl ManifestBuilder._worker_count_env(svc_cfg: dict[str, any]) -> str {
    raw = str(svc_cfg.get("workers") or self._serve_config().workers.count).strip();
    if not raw {
        return "1";
    }
    resolve_count(raw, 1, '[serve.workers] count');
    return raw;
}

impl ManifestBuilder._serve_env(
    svc_name: str, svc_cfg: dict[str, any]
) -> list[dict[str, any]] {
    serve = self._serve_config();
    env: list[dict[str, any]] = [
        {"name": "JAC_SERVE_WORKERS", "value": self._worker_count_env(svc_cfg)},
        {"name": "JAC_SERVE_ACCESS_LOG_FORMAT", "value": "json"},
        {"name": "JAC_SERVE_ACCESS_LOG_SUPPRESS_HEALTH", "value": "1"},
        {"name": "JAC_SERVE_DRAIN_TIMEOUT", "value": str(self._drain_timeout())}
    ];
    threads = svc_cfg.get("threads");
    if threads is not None {
        env.append({"name": "JAC_SERVE_THREADS", "value": str(threads)});
    }
    trusted = list(serve.proxy.trusted);
    behind_proxy = svc_name != GATEWAY_NAME
        or self._build_ingress_manifest(self._gateway_cfg().get("ingress", {}))
            is not None;
    if behind_proxy {
        trusted = trusted or ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"];
    }
    if trusted {
        env.append({"name": "JAC_SERVE_PROXY_TRUSTED", "value": ",".join(trusted)});
    }
    return env;
}

impl ManifestBuilder._service_config(svc_name: str) -> dict[str, any] {
    merged: dict[str, any] = {};
    if svc_name == GATEWAY_NAME {
        gw = self._gateway_cfg();
        merged.update(
            {
                key: gw[key]
                for key in GATEWAY_POD_KEYS
                if key in gw
            }
        );
    }
    if self.fleet is not None {
        merged.update(self.fleet.app_config(svc_name));
    }
    extra = self.app_overrides.get(svc_name);
    if isinstance(extra, dict) {
        merged.update(extra);
    }
    return merged;
}

impl ManifestBuilder._bundle_files -> dict[str, str] {
    if self._bundle_files_cache is None {
        import from jaclang.scale.injector.bundle { resolve_fleet_entries }
        self._bundle_files_cache = (
            resolve_fleet_entries(self.project_dir, self.fleet)
                if self.project_dir and self.fleet is not None
                else {}
        );
    }
    return self._bundle_files_cache;
}

impl ManifestBuilder._declared_client_entry -> str {
    if self.client_entry is not None {
        return self.client_entry.strip();
    }
    root_member = self.fleet.root_member() if self.fleet is not None else None;
    if root_member is not None and root_member.client {
        return root_member.file;
    }
    return "";
}

impl ManifestBuilder._client_entry -> str {
    if self.client_entry is not None {
        return self.client_entry.strip();
    }
    declared = self._declared_client_entry();
    if declared {
        return declared;
    }
    cfg = self._project_config();
    if cfg is not None and cfg.is_workspace {
        return "";
    }
    if cfg is not None {
        entry_point = str(cfg.project.entry_point or "").strip();
        import os;
        import from jaclang.project.apps { resolve_entry_path }
        return os.path.relpath(
            resolve_entry_path(entry_point or "main", self.project_dir),
            self.project_dir
        );
    }
    root_member = self.fleet.root_member() if self.fleet is not None else None;
    if root_member is not None and root_member.file {
        return root_member.file;
    }
    return "main.jac";
}

impl ManifestBuilder._has_client_source -> bool {
    root_dir = self.project_dir;
    if not root_dir {
        return False;
    }
    import os;
    import glob;
    if not os.path.isdir(root_dir) {
        return False;
    }
    for probe in ("pages", "components") {
        if os.path.isdir(os.path.join(root_dir, probe)) {
            return True;
        }
    }

    import tomllib;
    try {
        with open(os.path.join(root_dir, "jac.toml"), "rb") as fh {
            return isinstance(tomllib.load(fh).get("client"), dict);
        }
    } except Exception {
        return False;
    }
}

impl ManifestBuilder._shared_volumes_config -> list[dict[str, any]] {
    raw = self._gateway_cfg().get("shared_volumes", []);
    if not isinstance(raw, list) {
        return [];
    }
    out: list[dict[str, any]] = [];
    for `entry in raw {
        if isinstance(`entry, dict) {
            out.append(dict(`entry));
        }
    }
    return out;
}

impl ManifestBuilder._shared_volumes_for_service(
    svc_name: str
) -> tuple[list[dict[str, any]], list[dict[str, any]]] {
    volumes: list[dict[str, any]] = [];
    mounts: list[dict[str, any]] = [];
    for vol in self._shared_volumes_config() {
        apps = vol.get("apps", []);
        if not isinstance(apps, list) {
            continue;
        }
        if svc_name not in apps {
            continue;
        }
        name = str(vol.get("name", "")).strip();
        mount_path = str(vol.get("mount_path", "")).strip();
        if not name or not mount_path {
            continue;
        }
        vol_name = k8s_safe_name(name);
        host_path = str(vol.get("host_path", "")).strip();
        if host_path {
            volumes.append(
                {
                    "name": vol_name,
                    "hostPath": {"path": host_path, "type": "DirectoryOrCreate"}
                }
            );
        } else {
            volumes.append(
                {"name": vol_name, "persistentVolumeClaim": {"claimName": vol_name}}
            );
        }
        mount_entry: dict[str, any] = {"name": vol_name, "mountPath": mount_path};
        sub_path = str(vol.get("sub_path", "")).strip();
        if sub_path {
            mount_entry["subPath"] = sub_path;
        }
        mounts.append(mount_entry);
    }
    return (volumes, mounts);
}

impl ManifestBuilder._build_shared_pvc_manifests -> dict[str, dict[str, any]] {
    pvcs: dict[str, dict[str, any]] = {};
    for vol in self._shared_volumes_config() {
        name = str(vol.get("name", "")).strip();
        if not name {
            continue;
        }

        mount_path = str(vol.get("mount_path", "")).strip();
        if not mount_path {
            continue;
        }
        apps = vol.get("apps", []);
        if not isinstance(apps, list) or not apps {
            continue;
        }

        if str(vol.get("host_path", "")).strip() {
            continue;
        }
        size = str(vol.get("size", "1Gi")).strip() or "1Gi";
        access_mode = str(vol.get("access_mode", "ReadWriteOnce")).strip()
            or "ReadWriteOnce";
        storage_class = str(vol.get("storage_class", "")).strip();
        pvc_name = k8s_safe_name(name);

        spec: dict[str, any] = {
            "accessModes": [access_mode],
            "resources": {"requests": {"storage": size}}
        };
        if storage_class {
            spec["storageClassName"] = storage_class;
        }
        pvcs[pvc_name] = {
            "apiVersion": "v1",
            "kind": "PersistentVolumeClaim",
            "metadata": {
                "name": pvc_name,
                "namespace": self.k8s_config.namespace,
                "labels": {
                    "app": "jac-scale-shared",
                    "managed": "jac-scale",
                    "jac-scale.role": "shared-volume",
                    "jac-scale.owner": k8s_safe_name(self.k8s_config.app_name)
                }
            },
            "spec": spec
        };
    }
    return pvcs;
}

impl ManifestBuilder._build_user_secret_manifest -> dict[str, any] | None {
    data: dict[str, str] = {k: str(v) for (k, v) in self.secrets.items()};
    data[SIGNING_SECRET_ENV] = self._signing_secret();
    import os;
    admin = get_scale_config().get_admin_config();
    if admin.get('enabled', True) and ADMIN_PASSWORD_ENV not in data {
        from_shell = os.environ.get(ADMIN_PASSWORD_ENV) or '';
        if from_shell.strip() {
            data[ADMIN_PASSWORD_ENV] = from_shell;
        } elif not admin.get('default_password') {
            data[ADMIN_PASSWORD_ENV] = PLACEHOLDER_JWT_SECRET;
        }
    }
    return {
        "apiVersion": "v1",
        "kind": "Secret",
        "metadata": {
            "name": f"{self.k8s_config.app_name}-secrets",
            "namespace": self.k8s_config.namespace,
            "labels": {
                "app": "jac-scale-user-secrets",
                "managed": "jac-scale",
                "jac-scale.role": "user-secrets"
            }
        },
        "type": "Opaque",
        "stringData": data
    };
}

impl ManifestBuilder._user_secret_name -> str {
    return f"{self.k8s_config.app_name}-secrets";
}

impl ManifestBuilder._owner_labels -> dict[str, str] {
    return {
        str(k): str(v)
        for (k, v) in dict[str, any](self.k8s_config.labels or {}).items()
    };
}

impl ManifestBuilder._service_account_name -> str {
    return str(getattr(self.k8s_config, "service_account_name", "") or "").strip();
}

impl ManifestBuilder._pod_service_account(svc_name: str) -> str {
    if svc_name == GATEWAY_NAME and getattr(self.k8s_config, "ops_console", False) {
        return ops_sa_name(self.k8s_config.app_name);
    }
    return self._service_account_name();
}

impl ManifestBuilder._peer_dns_url(peer_name: str) -> str {
    return k8s_service_dns_url(
        k8s_safe_name(peer_name),
        self.k8s_config.namespace,
        self.k8s_config.container_port
    );
}

impl ManifestBuilder._build_env(
    svc_name: str, svc_cfg: dict[str, any]
) -> list[dict[str, any]] {
    env: list[dict[str, any]] = [
        {"name": "JAC_SV_NAME", "value": svc_name},
        {"name": "JAC_SV_SIBLING", "value": "1"},
        {"name": "K8S_APP_NAME", "value": self.k8s_config.app_name},
        {"name": "K8S_NAMESPACE", "value": self.k8s_config.namespace}
    ];
    svc_file: str = self._bundle_files().get(svc_name, "");
    if not svc_file and self.fleet is not None {
        member = self.fleet.member(svc_name);
        svc_file = member.file if member is not None else "";
    }
    if svc_file {
        env.append({"name": "JAC_SV_FILE", "value": svc_file});
    }

    trace_cfg: dict[str, any] = dict(self._gateway_cfg().get("tracing", {}));
    if trace_cfg.get("enabled", False) {
        env.append(
            {
                "name": "OTEL_EXPORTER_OTLP_ENDPOINT",
                "value": f"http://{self.k8s_config.app_name}-alloy-service:4318"
            }
        );
    }

    peers: list[str] = [];
    if self.fleet is not None and not self.fleet.is_empty() {
        env.append({"name": FLEET_ENV, "value": self.fleet.to_env()});
        peers = self.fleet.names();
    }
    seen_peer_keys: set = set();
    for peer_name in peers {
        if peer_name == svc_name or peer_name == GATEWAY_NAME {
            continue;
        }
        key = sv_client.peer_url_env_key(peer_name);
        if key in seen_peer_keys {
            continue;
        }
        seen_peer_keys.add(key);

        url = (
            ""
                if self._get_http_activation_config(peer_name) is not None
                else self._peer_dns_url(peer_name)
        );
        env.append({"name": key, "value": url});
    }

    for `entry in self.deploy_context.env_list {
        env.append(`entry);
    }
    env.extend(self._serve_env(svc_name, svc_cfg));

    extra: dict[str, any] = svc_cfg.get("env", {});
    if owns_identity_store(extra) {
        env.append({"name": OWN_STORE_ENV, "value": "1"});
    }
    for (k, v) in extra.items() {
        if k
            in (
                "JAC_SV_NAME",
                "JAC_SV_FILE",
                "JAC_SV_SIBLING",
                FLEET_ENV,
                OWN_STORE_ENV
            ) {
            continue;
        }
        if k.startswith("JAC_APP_") and (k.endswith("_URL") or k.endswith("_ROUTE")) {
            continue;
        }
        env.append({"name": k, "value": str(v)});
    }
    return env;
}

impl ManifestBuilder._configured_memory_request(svc_cfg: dict[str, any]) -> str | None {
    val = svc_cfg.get("memory_request");
    return self.k8s_config.memory_request if val is None else val;
}

impl ManifestBuilder._resolved_memory_request(
    svc_cfg: dict[str, any], is_gateway: bool
) -> str {
    val = self._configured_memory_request(svc_cfg);
    if val is None {
        val = "2Gi" if is_gateway else "1Gi";
    }
    return str(val) if val else "";
}

impl ManifestBuilder._build_resources(
    svc_cfg: dict[str, any], is_gateway: bool = False
) -> dict[str, any] {
    cfg = self.k8s_config;

    memory_request_val = self._resolved_memory_request(svc_cfg, is_gateway);
    memory_limit_val = svc_cfg.get("memory_limit");
    if memory_limit_val is None {
        memory_limit_val = cfg.memory_limit;
    }
    if memory_limit_val is None {
        memory_limit_val = "8Gi" if is_gateway else "4Gi";
    }
    cpu_request_val = svc_cfg.get("cpu_request");
    if cpu_request_val is None {
        cpu_request_val = cfg.cpu_request;
    }
    if cpu_request_val is None {
        cpu_request_val = "50m";
    }
    cpu_limit_val = svc_cfg.get("cpu_limit");
    if cpu_limit_val is None {
        cpu_limit_val = cfg.cpu_limit;
    }

    requests: dict[str, str] = {};
    limits: dict[str, str] = {};
    if cpu_request_val {
        requests["cpu"] = str(cpu_request_val);
    }
    if memory_request_val {
        requests["memory"] = str(memory_request_val);
    }
    if cpu_limit_val {
        limits["cpu"] = str(cpu_limit_val);
    }
    if memory_limit_val {
        limits["memory"] = str(memory_limit_val);
    }
    out: dict[str, any] = {};
    if requests {
        out["requests"] = requests;
    }
    if limits {
        out["limits"] = limits;
    }
    return out;
}

impl ManifestBuilder._build_readiness_probe -> dict[str, any] {
    cfg = self.k8s_config;
    return {
        "httpGet": {"path": "/healthz/ready", "port": cfg.container_port},
        "initialDelaySeconds": cfg.readiness_initial_delay,
        "periodSeconds": cfg.readiness_period,
        "timeoutSeconds": 3,
        "failureThreshold": 3
    };
}

impl ManifestBuilder._build_liveness_probe -> dict[str, any] {
    cfg = self.k8s_config;
    return {
        "httpGet": {"path": "/healthz/live", "port": cfg.container_port},
        "initialDelaySeconds": cfg.liveness_initial_delay,
        "periodSeconds": cfg.liveness_period,
        "timeoutSeconds": 3,
        "failureThreshold": cfg.liveness_failure_threshold
    };
}

impl ManifestBuilder._build_startup_probe -> dict[str, any] {
    cfg = self.k8s_config;
    return {
        "httpGet": {"path": "/healthz/live", "port": cfg.container_port},
        "periodSeconds": 1,
        "timeoutSeconds": 3,
        "failureThreshold": 900
    };
}

impl ManifestBuilder._alb_deregistration_cushion -> int {
    cfg = self.k8s_config;
    is_alb = bool(getattr(cfg, "shared_ingress", False))
        and str(getattr(cfg, "shared_ingress_class", "")).lower() == "alb";
    return 20 if is_alb else 0;
}

impl ManifestBuilder._build_prestop_hook -> dict[str, any] {
    cushion = 5 + self._alb_deregistration_cushion();
    return {"exec": {"command": ["sh", "-c", f"sleep {cushion}"]}};
}

impl ManifestBuilder._fleet_role(svc_name: str) -> str {
    return "gateway" if svc_name == GATEWAY_NAME else "microservice";
}

impl ManifestBuilder._build_deployment_manifest(
    svc_name: str, pod_spec: dict[str, any]
) -> dict[str, any] {
    k8s_name = k8s_safe_name(svc_name);
    role: str = self._fleet_role(svc_name);
    labels: dict[str, str] = {
        ** self._owner_labels(),
        "app": k8s_name,
        "managed": "jac-scale",
        "jac-scale.role": role
    };
    svc_cfg = self._service_config(svc_name);
    replicas: int = int(svc_cfg.get("replicas", 1));
    manifest: dict[str, any] = {
        "apiVersion": "apps/v1",
        "kind": "Deployment",
        "metadata": {
            "name": f"{k8s_name}-deployment",
            "namespace": self.k8s_config.namespace,
            "labels": labels
        },
        "spec": {
            "replicas": replicas,
            "revisionHistoryLimit": self.k8s_config.revision_history_limit,
            "strategy": {
                "type": "RollingUpdate",
                "rollingUpdate": {"maxSurge": 1, "maxUnavailable": 0}
            },
            "selector": {"matchLabels": {"app": k8s_name}},
            "template": {"metadata": {"labels": labels}, "spec": pod_spec}
        }
    };
    overlay = svc_cfg.get("deployment_overlay");
    if isinstance(overlay, dict) and overlay {
        manifest = merge_manifest_overlay(manifest, overlay);

        manifest["metadata"]["name"] = f"{k8s_name}-deployment";
        manifest["metadata"]["namespace"] = self.k8s_config.namespace;
        meta_labels = manifest["metadata"].get("labels", {});
        meta_labels.update(labels);
        manifest["metadata"]["labels"] = meta_labels;
        manifest["spec"]["selector"] = {"matchLabels": {"app": k8s_name}};
        tmpl_labels = manifest["spec"]["template"]["metadata"].get("labels", {});
        tmpl_labels.update({"app": k8s_name, "managed": "jac-scale"});
        manifest["spec"]["template"]["metadata"]["labels"] = tmpl_labels;
    }
    return manifest;
}

impl ManifestBuilder._build_service_manifest(svc_name: str) -> dict[str, any] {
    k8s_name = k8s_safe_name(svc_name);
    port: int = self.k8s_config.container_port;
    spec: dict[str, any] = {
        "type": "ClusterIP",
        "selector": {"app": k8s_name},
        "ports": [{"protocol": "TCP", "port": port, "targetPort": port}]
    };

    if svc_name == GATEWAY_NAME {
        spec["sessionAffinity"] = "ClientIP";
        spec["sessionAffinityConfig"] = {"clientIP": {"timeoutSeconds": 10800}};
    }
    return {
        "apiVersion": "v1",
        "kind": "Service",
        "metadata": {
            "name": f"{k8s_name}-service",
            "namespace": self.k8s_config.namespace,
            "labels": {
                ** self._owner_labels(),
                "app": k8s_name,
                "managed": "jac-scale",
                "jac-scale.role": self._fleet_role(svc_name)
            }
        },
        "spec": spec
    };
}

impl ManifestBuilder._resolve_scaling(
    svc_name: str, deployment: dict[str, any], service: dict[str, any]
) -> dict[str, any] {
    scale_target: str = deployment["metadata"]["name"];
    service_name: str = service["metadata"]["name"];
    http: dict[str, any] | None = self._get_http_activation_config(svc_name);
    if http is not None and svc_name == GATEWAY_NAME {
        if self.logger {
            self.logger.warn(
                "Ignoring http_activation for the gateway: it is the ingress "
                "entry point and must stay warm. Set http_activation "
                "per-service instead of relying on the shared default."
            );
        }
        http = None;
    }
    if http is not None {
        try {
            build_http_activation_spec(
                http, scale_target, self.k8s_config.namespace, service_name
            );
        } except ValueError as e {
            raise ValueError(f"[service '{svc_name}'] {e}") from e;
        }
        return {
            "mode": ScalingMode.HTTP_ACTIVATION,
            "scale_target_name": scale_target,
            "service_name": service_name,
            "autoscaler": {},
            "http_activation": http,
            "engine": self.k8s_config.autoscaler_engine,
            "replica_floor": int(http.get("min_replicas", 0))
        };
    }
    metric: dict[str, any] | None = self._get_autoscaler_config(svc_name);
    if metric is not None {
        idle = self.k8s_config.idle_replicas;
        if idle is not None and int(idle) == 0 and svc_name == GATEWAY_NAME {
            if self.logger {
                self.logger.warn(
                    "Ignoring idle_replicas=0 for the gateway: it is the "
                    "ingress entry point and must stay warm, and nothing "
                    "wakes it once it is idle. Set idle_replicas per "
                    "service, or use http_activation on the services that "
                    "should sleep."
                );
            }
            idle = None;
        }
        keda = self.k8s_config.autoscaler_engine == "keda";
        return {
            "mode": ScalingMode.METRIC,
            "engine": "keda" if keda else "hpa",
            "scale_target_name": scale_target,
            "service_name": service_name,
            "autoscaler": metric,
            "http_activation": {},
            "idle_replicas": idle if keda else None,
            "replica_floor": int(idle)
                if idle is not None and keda
                else int(metric["min"])
        };
    }
    return {
        "mode": ScalingMode.NONE,
        "engine": self.k8s_config.autoscaler_engine,
        "scale_target_name": scale_target,
        "service_name": service_name,
        "autoscaler": {},
        "http_activation": {},
        "replica_floor": int(deployment["spec"].get("replicas", 1))
    };
}

impl ManifestBuilder._canonical_rules_fingerprint(rules: list[dict[str, any]]) -> str {
    import json;
    canonical_rules = [];
    for rule in rules {
        headers = [
            (str(h.get("name", "")), str(h.get("value", "")))
            for h in rule.get("headers", [])
        ];
        canonical_rules.append(
            {
                "hosts": sorted(str(h) for h in rule.get("hosts", [])),
                "paths": sorted(str(p) for p in rule.get("paths", [])),
                "headers": sorted(headers)
            }
        );
    }
    canonical_rules.sort(key=lambda (r) { json.dumps(r, sort_keys=True); });
    return json.dumps(canonical_rules, sort_keys=True);
}

impl ManifestBuilder._validate_http_activation_rules(
    scaling: dict[str, dict[str, any]]
) {
    by_rules: dict[str, list[str]] = {};
    for (svc_name, plan) in scaling.items() {
        if plan.get("mode") != ScalingMode.HTTP_ACTIVATION {
            continue;
        }
        rules = plan.get("http_activation", {}).get("rules", []);
        if not rules {
            continue;
        }
        fingerprint = self._canonical_rules_fingerprint(rules);
        by_rules.setdefault(fingerprint, []).append(svc_name);
    }
    for svc_names in by_rules.values() {
        if len(svc_names) > 1 {
            names = ", ".join(sorted(svc_names));
            raise ValueError(
                f"[http_activation] {names} resolve to identical routing "
                f"rules, most likely all inheriting "
                f"[scale.kubernetes.http_activation]'s rules unchanged. The "
                f"KEDA HTTP Add-on interceptor can't tell which target a "
                f"matching request belongs to when two InterceptorRoutes "
                f"share the same match criteria. Set a distinct "
                f"[apps.NAME.scale.http_activation.rules] for at least all "
                f"but one of these services."
            );
        }
    }
}

impl ManifestBuilder._get_autoscaler_config(svc_name: str) -> dict[str, any] | None {
    svc: dict[str, any] = self._service_config(svc_name);

    hpa: dict[str, any] = svc.get("hpa", {});
    if not hpa.get("enabled", True) {
        return None;
    }
    raw_triggers: list[dict[str, any]] = [];
    for item in svc.get("triggers", []) {
        if isinstance(item, dict) {
            raw_triggers.append(dict(item));
        }
    }
    behavior = hpa.get("behavior", {});
    if not isinstance(behavior, dict) {
        if self.logger {
            self.logger.warning(
                f"Ignoring malformed hpa.behavior for '{svc_name}': expected "
                f"a table, got {type(behavior).__name__}"
            );
        }
        behavior = {};
    }
    cfg = self.k8s_config;
    return {
        "min": int(hpa.get("min", cfg.min_replicas)),
        "max": int(hpa.get("max", cfg.max_replicas)),
        "cpu_target": int(hpa.get("cpu_target", cfg.cpu_utilization_target)),
        "memory_target": int(hpa.get("memory_target", cfg.memory_utilization_target)),
        "has_memory_request": bool(
            self._resolved_memory_request(svc, svc_name == GATEWAY_NAME)
        ),
        "memory_request_configured": bool(self._configured_memory_request(svc)),
        "triggers": raw_triggers,
        "behavior": dict(behavior)
    };
}

impl ManifestBuilder._get_http_activation_config(
    svc_name: str
) -> dict[str, any] | None {
    return resolve_http_activation_config(
        dict(self.k8s_config.http_activation), self._service_config(svc_name)
    );
}

impl ManifestBuilder._build_ingress_manifest(
    ingress_cfg: dict[str, any]
) -> dict[str, any] | None {
    cfg = self.k8s_config;
    enabled: bool = bool(ingress_cfg.get("enabled", False));
    host: str = str(ingress_cfg.get("host", "")).strip();
    ingress_class: str = str(ingress_cfg.get("ingress_class_name", "")).strip();
    annotations: dict[str, str] = {};
    for (k, v) in ingress_cfg.get("annotations", {}).items() {
        annotations[str(k)] = str(v);
    }

    use_shared: bool = (not enabled) and cfg.shared_ingress and bool(cfg.domain);
    if use_shared {
        enabled = True;
        if not host {
            host = cfg.domain;
        }
        if not ingress_class {
            ingress_class = cfg.shared_ingress_class;
        }
        if not annotations {
            for (k, v) in cfg.shared_ingress_annotations.items() {
                annotations[str(k)] = str(v);
            }
        }
    }
    if not enabled {
        return None;
    }

    backend: dict[str, any] = {
        "service": {"name": "gateway-service", "port": {"number": cfg.container_port}}
    };
    path_entry: dict[str, any] = {
        "path": "/",
        "pathType": "Prefix",
        "backend": backend
    };

    rule: dict[str, any] = {"http": {"paths": [path_entry]}};
    if host {
        rule["host"] = host;
    }

    metadata: dict[str, any] = {
        "name": "gateway-ingress",
        "namespace": cfg.namespace,
        "labels": {
            "app": "gateway",
            "managed": "jac-scale",
            "jac-scale.role": "gateway"
        }
    };
    if annotations {
        metadata["annotations"] = annotations;
    }

    spec: dict[str, any] = {"rules": [rule]};
    if ingress_class {
        spec["ingressClassName"] = ingress_class;
    }

    cert_manager_managed: bool = (
        "cert-manager.io/cluster-issuer" in cfg.shared_ingress_annotations
        or "cert-manager.io/issuer" in cfg.shared_ingress_annotations
    );
    if use_shared and cfg.shared_ingress_tls and host and cert_manager_managed {
        spec["tls"] = [{"hosts": [host], "secretName": "gateway-tls"}];
    }

    return {
        "apiVersion": "networking.k8s.io/v1",
        "kind": "Ingress",
        "metadata": metadata,
        "spec": spec
    };
}

impl ManifestBuilder._replica_floor(svc_name: str) -> int {
    svc_cfg = self._service_config(svc_name);
    hpa: dict[str, any] = dict(svc_cfg.get("hpa", {}));
    if hpa.get("enabled", True) {
        return int(hpa.get("min", 1));
    }
    return int(svc_cfg.get("replicas", 1));
}

impl ManifestBuilder._build_pdb_manifest(
    svc_name: str, mode: (ScalingMode | None) = None
) -> dict[str, any] | None {
    cfg: dict[str, any] = self._service_config(svc_name).get("pdb", {});
    if not cfg.get("enabled", True) {
        return None;
    }
    if mode == ScalingMode.HTTP_ACTIVATION {
        if self.logger and cfg {
            self.logger.warn(
                f"No PodDisruptionBudget emitted for '{svc_name}': it is "
                f"HTTP-activated and legitimately scales to zero replicas, "
                f"so a floor-based budget (pdb.max_unavailable / "
                f"min_available) doesn't apply. Disable it explicitly with "
                f"pdb.enabled = false to silence this warning."
            );
        }
        return None;
    }
    floor = self._replica_floor(svc_name);
    raw_min = cfg.get("min_available", None);
    spec = pdb_spec(
        floor,
        int(cfg.get("max_unavailable", 1)),
        None if raw_min is None else int(raw_min)
    );
    if spec is None {
        if self.logger and cfg {
            self.logger.warn(
                f"No PodDisruptionBudget emitted for '{svc_name}': "
                f"max_unavailable={int(cfg.get('max_unavailable', 1))} at a "
                f"replica floor of {floor} would permit evicting every "
                f"replica, so the budget would protect nothing. Raise "
                f"hpa.min, or set pdb.min_available to refuse voluntary "
                f"disruption instead."
            );
        }
        return None;
    }
    k8s_name = k8s_safe_name(svc_name);
    spec["selector"] = {"matchLabels": {"app": k8s_name}};
    return {
        "apiVersion": "policy/v1",
        "kind": "PodDisruptionBudget",
        "metadata": {
            "name": f"{k8s_name}-pdb",
            "namespace": self.k8s_config.namespace,
            "labels": {
                "app": k8s_name,
                "managed": "jac-scale",
                "jac-scale.role": self._fleet_role(svc_name)
            }
        },
        "spec": spec
    };
}

impl ManifestBuilder._pod_entrypoint -> dict[str, any] {
    apt_prefix = build_service_apt_prefix(self.k8s_config);
    return {
        "command": ["bash", "-c"],
        "args": [
            "set -euo pipefail; "
            f"cd {APP_MOUNT_PATH}; "
            f"{apt_prefix}"
            'if [ "$JAC_SV_NAME" = "__gateway__" ]; then '
            "  exec jac scale gateway; "
            "else "
            '  SV_FILE="${JAC_SV_FILE:-}"; '
            '  if [ -z "$SV_FILE" ]; then '
            '    echo "jac-scale boot: JAC_SV_FILE is not set on this pod ($JAC_SV_NAME); the deploy bakes it into every service pod, so check for an edited manifest or an overlay that dropped it." >&2; '
            "    exit 1; "
            "  fi; "
            '  if [ ! -f "$SV_FILE" ]; then '
            '    echo "jac-scale boot: app $JAC_SV_NAME resolves to $SV_FILE, which the shipped bundle does not contain; check [apps] in jac.toml and re-deploy." >&2; '
            "    exit 1; "
            "  fi; "
            '  exec jac run --serve "$SV_FILE"; '
            "fi"
        ]
    };
}

impl ManifestBuilder._build_pod_spec(svc_name: str, image: str) -> dict[str, any] {
    drain_t: int = self._drain_timeout();
    svc_cfg = self._service_config(svc_name);
    `entry = self._pod_entrypoint();

    resolved_image: str = self.k8s_config.python_image;
    env_list = self._build_env(svc_name, svc_cfg);

    container: dict[str, any] = {
        "name": k8s_safe_name(svc_name),
        "image": resolved_image,
        "command": `entry["command"],
        "args": `entry["args"],
        "env": env_list,
        "ports": [{"containerPort": self.k8s_config.container_port}],
        "readinessProbe": self._build_readiness_probe(),
        "livenessProbe": self._build_liveness_probe(),
        "lifecycle": {"preStop": self._build_prestop_hook()}
    };

    pull_policy = image_pull_policy(resolved_image);
    if pull_policy {
        container["imagePullPolicy"] = pull_policy;
    }

    container["startupProbe"] = self._build_startup_probe();
    resources = self._build_resources(svc_cfg, svc_name == GATEWAY_NAME);
    if resources {
        container["resources"] = resources;
    }
    (shared_vols, shared_mounts) = self._shared_volumes_for_service(svc_name);

    container["workingDir"] = APP_MOUNT_PATH;
    env_list.extend(runtime_container_env());
    if shared_mounts {
        container["volumeMounts"] = shared_mounts;
    }

    container["envFrom"] = [{"secretRef": {"name": self._user_secret_name()}}];
    spec: dict[str, any] = {
        "containers": [container],
        "terminationGracePeriodSeconds": drain_t
            + _EXIT_CUSHION_S
            + self._alb_deregistration_cushion()
    };
    sa_name = self._pod_service_account(svc_name);
    if sa_name {
        spec["serviceAccountName"] = sa_name;
    }
    spec["volumes"] = list(shared_vols);
    spec["initContainers"] = list(self.deploy_context.init_containers);
    if shared_mounts {
        import from jaclang.scale.injector.pvc_injector {
            VOLUME_PERMS_NAME,
            build_volume_perms_init_container,
            runtime_pod_security_context
        }
        spec["initContainers"].insert(
            0,
            build_volume_perms_init_container(
                VOLUME_PERMS_NAME, resolved_image, shared_mounts
            )
        );
        spec["securityContext"] = runtime_pod_security_context();
    }

    injector: BinaryInjector = BinaryInjector(
        storage_class=self.k8s_config.bundle_storage_class
    );
    injector._toolchain_object_key = self._toolchain_object_key;
    injector._pod_binary_sha256 = self._pod_binary_sha256;
    injector._object_key = self._injector_object_key(svc_name);
    spec["_jac_meta"] = {
        "app_name": k8s_safe_name(self.k8s_config.app_name),
        "namespace": self.k8s_config.namespace
    };
    spec = injector.mutate_pod_spec(
        spec, self.k8s_config.python_image, unpack_container=False
    );
    spec.pop("_jac_meta", None);

    spec["initContainers"].append(
        build_bootstrap_init_container(
            self.k8s_config,
            self.k8s_config.python_image,
            unpack_script=injector.unpack_script()
        )
    );
    return spec;
}

impl ManifestBuilder._build_service_pod_spec(
    svc_name: str, image: str
) -> dict[str, any] {
    return self._build_pod_spec(svc_name, image);
}

impl ManifestBuilder._build_gateway_pod_spec(image: str) -> dict[str, any] {
    return self._build_pod_spec(GATEWAY_NAME, image);
}
