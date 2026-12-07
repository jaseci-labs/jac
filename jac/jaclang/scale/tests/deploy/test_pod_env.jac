import io;
import os;
import json;
import base64;
import hashlib;
import tarfile;
import unittest.mock as mock;
import from pathlib { Path }
import from kubernetes.client.exceptions { ApiException }
import from types { SimpleNamespace }


glob _K8S_E2E_FIXTURE: Path = Path(__file__).parents[1] / "fixtures" / "k8s_e2e",
     _DISCOVERED_ROUTES: dict[str, str] = {
         "cart_app": "/cart",
         "orders_app": "/orders",
         "products_app": "/products"
     };


def _shop_fleet -> any {
    return fleet_of(_DISCOVERED_ROUTES, root_app="web", root_file="main.jac");
}


# The [apps] table is the authoritative fleet: every service app becomes its own
# pod and the served app hosts the gateway at /. Driven through the real builder
# via a real FleetSpec, not a patched _fleet / _build_*_pod_spec.
test "generate_service_pod_specs builds one pod per app in the fleet" {
    cfg = KubernetesConfig(app_name="jac-shop", namespace="ns");
    builder = ManifestBuilder(
        k8s_config=cfg, project_dir=str(_K8S_E2E_FIXTURE), fleet=_shop_fleet()
    );
    app_cfg = AppConfig(code_folder=str(_K8S_E2E_FIXTURE), app_name="jac-shop");

    specs = builder.generate_service_pod_specs(app_cfg, "img");

    assert set(specs.keys())
        == {"products_app", "orders_app", "cart_app", "web", GATEWAY_NAME};
    orders_env = {
        e["name"]: e["value"] for e in specs["orders_app"]["containers"][0]["env"]
    };
    shipped = json.loads(orders_env[FLEET_ENV]);
    assert shipped["root"] == "web";
    assert {
        m["app"]: m["route"]
        for m in shipped["members"]
        if not m["root"]
    }
        == _DISCOVERED_ROUTES;
}


test "an app with no [apps] deploys as one pod plus the gateway" {
    cfg = KubernetesConfig(app_name="littlex", namespace="ns");
    builder = ManifestBuilder(k8s_config=cfg);
    app_cfg = AppConfig(code_folder="/apps/littlex", file_name="main.jac");

    specs = builder.generate_service_pod_specs(app_cfg, "img");

    # named after the app, not its entry file: main.jac must not turn every
    # monolith into a "main" service.
    assert set(specs.keys()) == {"littlex", GATEWAY_NAME};
    fleet = builder.fleet;
    assert fleet is not None and fleet.root_app == "littlex";
    env = {e["name"]: e["value"] for e in specs["littlex"]["containers"][0]["env"]};
    assert env["JAC_SV_NAME"] == "littlex";
    assert env["JAC_SV_FILE"] == "main.jac";
}


test "every generated deployment rolls with surge, never delete-and-recreate" {
    cfg = KubernetesConfig(app_name="littlex", namespace="ns");
    builder = ManifestBuilder(k8s_config=cfg);
    for name in ["littlex", GATEWAY_NAME] {
        manifest = builder._build_deployment_manifest(name, {});
        strategy = manifest["spec"]["strategy"];
        assert strategy["type"] == "RollingUpdate";
        assert strategy["rollingUpdate"] == {"maxSurge": 1, "maxUnavailable": 0};
    }
}


# Config-only deploys. Secret sections are stripped from the bundle before it is
# packed and the Secret is referenced by a constant name, so a deploy that
# changed only configuration produced a byte identical pod template: the patch
# was a no-op and running pods kept the old values while the deploy reported
# success.
#
# The marker is the Secret's own resourceVersion, stamped at apply time. It
# carries no secret material, which matters because OPS_READ_RULES grants read
# on deployments and replicasets while withholding secrets: a digest of the
# resolved values would put a brute-forceable fingerprint of them on an object
# that boundary deliberately exposes.

def _revision_of(manifest: dict[str, any]) -> str {
    return dict(
        dict(dict(manifest["spec"])["template"])["metadata"].get("annotations", {})
    ).get(
        CONFIG_REVISION_ANNOTATION, ""
    );
}


def _deployment(secrets: (dict[str, str] | None) = None) -> dict[str, any] {
    cfg = KubernetesConfig(app_name="jac-shop", namespace="ns");
    builder = ManifestBuilder(k8s_config=cfg, secrets=secrets or {});
    return builder._build_deployment_manifest("jac-shop", {});
}


test "a changed secret changes the pod template" {
    before = with_config_revision(_deployment({"MARKER": "v1"}), "1001");
    after = with_config_revision(_deployment({"MARKER": "v2"}), "1002");

    assert _revision_of(before) != _revision_of(after) , (
        "a config-only change left the pod template identical, so the patch "
        "is a no-op and running pods keep the old value"
    );
}


test "an unchanged secret leaves the pod template untouched" {
    first = with_config_revision(_deployment({"MARKER": "v1"}), "1001");
    second = with_config_revision(_deployment({"MARKER": "v1"}), "1001");

    assert first == second;
}


# An app with no secrets has no Secret object and so no revision. Stamping a
# constant here would still change every existing pod template once, rolling
# fleets that have no configuration at all.
test "an app with no secrets gets no marker and no rollout" {
    manifest = with_config_revision(_deployment({}), "");

    assert "annotations"
        not in dict(dict(dict(manifest["spec"])["template"])["metadata"]);
}


# The marker must not be derived from the values themselves: OPS_READ_RULES
# exposes deployments while withholding secrets, so a digest of low entropy
# config could be recovered offline from metadata a reader is allowed to see.
test "the marker is opaque and carries no secret material" {
    manifest = with_config_revision(
        _deployment({"API_KEY": "sk-not-in-here", "MARKER": "v1"}), "4242"
    );

    rendered = json.dumps(manifest);
    assert "sk-not-in-here" not in rendered;
    assert "v1" not in _revision_of(manifest);
    assert _revision_of(manifest) == "4242" , (
        "the marker is the Secret's resourceVersion, not a function of its values"
    );
}


test "build_env omits JAC_SV_FLEET when no fleet is resolved" {
    cfg = KubernetesConfig(app_name="jac-shop", namespace="ns");
    builder = ManifestBuilder(k8s_config=cfg);

    env = builder._build_env("orders_app", {});

    assert FLEET_ENV not in {e["name"] for e in env};
}

test "build_env injects K8S_APP_NAME and K8S_NAMESPACE from k8s_config" {
    cfg = KubernetesConfig(app_name="jac-shop", namespace="jac-shop-dev");
    builder = ManifestBuilder(k8s_config=cfg);

    env = builder._build_env("orders", {});

    pairs = {`entry["name"]: `entry["value"] for `entry in env};
    assert pairs.get("JAC_SV_NAME") == "orders";
    assert pairs.get("K8S_APP_NAME") == "jac-shop";
    assert pairs.get("K8S_NAMESPACE") == "jac-shop-dev";
}


test "build_env keeps per-service overrides but never shadows the K8S_* vars" {
    cfg = KubernetesConfig(app_name="jac-shop", namespace="jac-shop-dev");
    builder = ManifestBuilder(k8s_config=cfg);

    env = builder._build_env(
        "orders", {"env": {"STRIPE_KEY": "sk_test", "K8S_APP_NAME": "evil"}}
    );

    names = [`entry["name"] for `entry in env];
    assert "STRIPE_KEY" in names;

    first_app_name = next(
        (
            e["value"]
            for e in env
            if e["name"] == "K8S_APP_NAME"
        ),
        None
    );
    assert first_app_name == "jac-shop";
}


test "the gateway pod never rebuilds the client at boot" {
    # The deploy builds the client bundle on the host and fails fast when
    # that build fails; the pod serves what shipped and must not retry.
    cfg = KubernetesConfig(app_name="jac-shop", namespace="ns");
    builder = ManifestBuilder(k8s_config=cfg);
    with mock.patch.object(builder, "_client_entry", return_value="main.jac") {
        `entry = builder._pod_entrypoint();
    }
    args = `entry["args"][0];
    assert "jac build" not in args;
    assert "exec jac scale gateway" in args;
}


test "no client entry means no client build in the gateway entrypoint" {
    cfg = KubernetesConfig(app_name="jac-shop", namespace="ns");
    builder = ManifestBuilder(k8s_config=cfg);
    with mock.patch.object(builder, "_client_entry", return_value="") {
        `entry = builder._pod_entrypoint();
    }
    assert "jac build" not in `entry["args"][0];
}


def _entrypoint_run(
    project: str,
    env: dict[str, str],
    cfg: (KubernetesConfig | None) = None,
    failing_tools: (list[str] | None) = None
) -> tuple[int, str, str] {
    import subprocess;
    cfg = cfg or KubernetesConfig(app_name="jac-shop", namespace="ns");
    script: str = ManifestBuilder(k8s_config=cfg)._pod_entrypoint()["args"][0];
    mount = f"cd {APP_MOUNT_PATH}; ";
    assert mount in script , script;
    script = script.replace(mount, f"cd {project}; ", 1);
    bin_dir = Path(project) / ".stub-bin";
    bin_dir.mkdir();
    record = Path(project) / ".jac-argv";
    stub = bin_dir / "jac";
    stub.write_text(f"#!/bin/sh\nprintf '%s\\n' \"$@\" > \"{record}\"\n");
    stub.chmod(0o755);
    for tool in (failing_tools or []) {
        broken = bin_dir / tool;
        broken.write_text("#!/bin/sh\nexit 1\n");
        broken.chmod(0o755);
    }
    run_env: dict[str, str] = dict(os.environ);
    run_env["PATH"] = f"{bin_dir}{os.pathsep}{run_env.get('PATH', '')}";
    run_env.pop("JAC_SV_FILE", None);
    run_env.update(env);
    proc = subprocess.run(
        ["bash", "-c", script], env=run_env, capture_output=True, text=True
    );
    argv = record.read_text() if record.is_file() else "";
    return (proc.returncode, argv, proc.stderr);
}


test "a failed system package install neither stops the boot nor drops the sibling flag" {
    # `fi && export JAC_SV_SIBLING=1` chained the export onto the apt block,
    # and `set -e` exempts the left side of `&&`: on any non-root image that
    # lacked the packages the install failed, the export was skipped, and the
    # pod entered local microservice mode with the whole fleet inside it
    # (jac#8935). The apt step is one best-effort statement now, and the flag
    # travels in the pod env, where a boot script cannot lose it.
    import tempfile;
    cfg = KubernetesConfig(
        app_name="jac-shop", namespace="ns", service_dependencies=["git", "curl"]
    );
    with tempfile.TemporaryDirectory() as project {
        (Path(project) / "svc.jac").write_text("");
        (rc, argv, err) = _entrypoint_run(
            project,
            {"JAC_SV_NAME": "svc", "JAC_SV_FILE": "svc.jac"},
            cfg=cfg,
            failing_tools=["dpkg-query", "apt-get"]
        );
        assert rc == 0 , err;
        assert argv.split() == ["run", "--serve", "svc.jac"] , argv;
        assert "could not install system packages (curl git)" in err , err;
    }
    script = ManifestBuilder(k8s_config=cfg)._pod_entrypoint()["args"][0];
    assert "fi && " not in script , script;
    assert "JAC_SV_SIBLING" not in script , (
        "the sibling flag is a property of the pod, not a boot-script side effect"
    );
}


test "every service pod carries the sibling flag in its env, and no override drops it" {
    cfg = KubernetesConfig(app_name="jac-shop", namespace="ns");
    builder = ManifestBuilder(
        k8s_config=cfg,
        project_dir=str(_K8S_E2E_FIXTURE),
        fleet=fleet_of({"orders_app": "/orders"}, root_app="main", root_file="main.jac")
    );
    app_cfg = AppConfig(code_folder=str(_K8S_E2E_FIXTURE), app_name="jac-shop");
    specs = builder.generate_service_pod_specs(app_cfg, "img");
    assert set(specs.keys()) == {"orders_app", "main", GATEWAY_NAME};
    for (name, spec) in specs.items() {
        env = {e["name"]: e["value"] for e in spec["containers"][0]["env"]};
        assert env.get("JAC_SV_SIBLING") == "1" , f"{name}: {env}";
    }
    overridden = builder._build_env("orders_app", {"env": {"JAC_SV_SIBLING": "0"}});
    values = [
        e["value"]
        for e in overridden
        if e["name"] == "JAC_SV_SIBLING"
    ];
    assert values == ["1"] , overridden;
}


# Every init container is a serial container start on the cold-wake path, so
# unpacking the bundle happens inside the bootstrap container rather than in a
# container of its own, and the probes report Ready as soon as the app answers.
test "app pods unpack and bootstrap in one init container and probe for a fast first Ready" {
    import from jaclang.scale.injector.pvc_injector {
        BUNDLE_MOUNT_PATH,
        PVC_BOOTSTRAP_NAME,
        bundle_keys_from_pod_spec
    }
    cfg = KubernetesConfig(app_name="jac-shop", namespace="ns");
    builder = ManifestBuilder(
        k8s_config=cfg,
        project_dir=str(_K8S_E2E_FIXTURE),
        fleet=fleet_of(
            {"orders_app": "/orders", "cart_app": "/cart"},
            root_app="main",
            root_file="main.jac"
        )
    );
    builder._bundle_object_key = "bundles/jac-shop/aaa.jab";
    builder._toolchain_object_key = "toolchain/jac-shop/bbb.tar.gz";
    app_cfg = AppConfig(code_folder=str(_K8S_E2E_FIXTURE), app_name="jac-shop");
    cart = builder.generate_service_pod_specs(app_cfg, "img")["cart_app"];
    names = [c["name"] for c in cart["initContainers"]];
    assert PVC_BOOTSTRAP_NAME not in names , names;
    boot = [
        c
        for c in cart["initContainers"]
        if c["name"] == "jac-bootstrap"
    ];
    assert len(boot) == 1 , names;
    script = boot[0]["args"][0];
    assert script.index("tar xzf " + BUNDLE_MOUNT_PATH) < script.index("jac install");
    assert bundle_keys_from_pod_spec(cart) , script;
    container = cart["containers"][0];
    assert container["startupProbe"]["periodSeconds"] == 1;
    assert container["startupProbe"]["periodSeconds"]
        * container["startupProbe"]["failureThreshold"]
        == 900;
    assert container["readinessProbe"]["initialDelaySeconds"] == 0;
    assert "bundles/jac-shop/aaa.jab" in bundle_keys_from_pod_spec(cart);
}


test "a shared volume is handed to the runtime identity before the service starts" {
    # A PVC from [scale.gateway] shared_volumes arrives root-owned from most
    # provisioners, the service container runs as the image's `jac` user, and
    # nothing adjusted the mount: the first write into the volume the app
    # declared failed with EACCES (jac#8949). The bundle volume already solved
    # this with a root init container that chowns the mount root; a shared
    # volume gets the same container, plus fsGroup for the backends that honor
    # it.
    import from jaclang.scale.injector.pvc_injector {
        RUNTIME_UID,
        RUNTIME_GID,
        VOLUME_PERMS_NAME
    }
    cfg = KubernetesConfig(app_name="jac-shop", namespace="ns");
    gateway = {
        "shared_volumes": [
            {
                "name": "workspace",
                "mount_path": "/app/.jachome/.jac-ide",
                "apps": ["orders_app"],
                "size": "1Gi",
                "access_mode": "ReadWriteMany",
                "storage_class": "standard"
            }
        ]
    };
    builder = ManifestBuilder(
        k8s_config=cfg,
        project_dir=str(_K8S_E2E_FIXTURE),
        fleet=fleet_of(
            {"orders_app": "/orders", "cart_app": "/cart"},
            root_app="main",
            root_file="main.jac"
        ),
        gateway_config=gateway
    );
    app_cfg = AppConfig(code_folder=str(_K8S_E2E_FIXTURE), app_name="jac-shop");
    specs = builder.generate_service_pod_specs(app_cfg, "img");

    orders = specs["orders_app"];
    inits = orders["initContainers"];
    assert inits[0]["name"] == VOLUME_PERMS_NAME , [c["name"] for c in inits];
    perms = inits[0];
    assert perms["volumeMounts"]
        == [{"name": "workspace", "mountPath": "/app/.jachome/.jac-ide"}];
    script = perms["command"][-1];
    assert f'chown {RUNTIME_UID}:{RUNTIME_GID} "/app/.jachome/.jac-ide"'
        in script , script;
    assert "-R" not in script , "application data is never re-owned recursively";
    assert perms["securityContext"]["runAsUser"] == 0;
    assert perms["image"] == orders["containers"][0]["image"];
    assert orders["securityContext"]["fsGroup"] == RUNTIME_GID;
    assert orders["securityContext"]["fsGroupChangePolicy"] == "OnRootMismatch";

    cart = specs["cart_app"];
    assert VOLUME_PERMS_NAME not in [c["name"] for c in cart["initContainers"]];
    assert "securityContext" not in cart , "a pod without a shared volume is left as it was";
}


test "a service pod boots exactly the module the deploy resolved" {
    import tempfile;
    with tempfile.TemporaryDirectory() as project {
        (Path(project) / "svc.jac").write_text("");
        (Path(project) / "lib").mkdir();
        (Path(project) / "lib" / "svc.jac").write_text("");
        (rc, argv, err) = _entrypoint_run(
            project, {"JAC_SV_NAME": "svc", "JAC_SV_FILE": "svc.jac"}
        );
        assert rc == 0 , err;
        assert argv.split() == ["run", "--serve", "svc.jac"] , argv;
    }
}


test "a service pod refuses a file the bundle does not ship" {
    import tempfile;
    with tempfile.TemporaryDirectory() as project {
        (Path(project) / "svc.jac").write_text("");
        (rc, argv, err) = _entrypoint_run(
            project, {"JAC_SV_NAME": "svc", "JAC_SV_FILE": "lib/svc.jac"}
        );
        assert rc == 1 , (rc, err);
        assert argv == "" , argv;
        assert "does not contain" in err , err;
    }
}


test "a service pod with no resolved file refuses to guess" {
    import tempfile;
    with tempfile.TemporaryDirectory() as project {
        (Path(project) / "svc.jac").write_text("");
        (rc, argv, err) = _entrypoint_run(project, {"JAC_SV_NAME": "svc"});
        assert rc == 1 , (rc, err);
        assert argv == "" , argv;
        assert "JAC_SV_FILE is not set" in err , err;
    }
}


test "every app pod env carries its bundle-resolved file" {
    cfg = KubernetesConfig(app_name="jac-shop", namespace="ns");
    builder = ManifestBuilder(
        k8s_config=cfg, project_dir=str(_K8S_E2E_FIXTURE), fleet=_shop_fleet()
    );
    orders = {e["name"]: e["value"] for e in builder._build_env("orders_app", {})};
    assert orders["JAC_SV_FILE"] == "orders_app.jac" , orders;
    web_env = {e["name"]: e["value"] for e in builder._build_env("web", {})};
    assert web_env["JAC_SV_FILE"] == "main.jac" , web_env;
}


def _routed_project(tmp: str, files: list[str]) -> str {
    for rel in files {
        p = Path(tmp) / rel;
        p.parent.mkdir(parents=True, exist_ok=True);
        p.write_text("def:pub ping -> str { return \"pong\"; }\n");
    }
    (Path(tmp) / "jac.toml").write_text("[project]\nname = \"mini\"\n");
    return tmp;
}


test "the pod env resolves the apps the deploy emits pods for" {
    import tempfile;
    with tempfile.TemporaryDirectory() as tmp {
        project = _routed_project(tmp, ["svc.jac", "lib/svc.jac", "main.jac"]);
        cfg = KubernetesConfig(app_name="jac-shop", namespace="ns");
        builder = ManifestBuilder(
            k8s_config=cfg,
            project_dir=project,
            fleet=fleet_of({"svc": "/svc"}, root_app="main"),
            dry_run=True
        );
        app_cfg = AppConfig(code_folder=project, app_name="jac-shop");
        specs = builder.generate_service_pod_specs(app_cfg, "img");
        env = {e["name"]: e["value"] for e in specs["svc"]["containers"][0]["env"]};
        assert env["JAC_SV_FILE"] == "svc.jac" , env;
        main_env = {
            e["name"]: e["value"] for e in specs["main"]["containers"][0]["env"]
        };
        assert main_env["JAC_SV_FILE"] == "main.jac" , main_env;
    }
}


test "the pod env carries the bundle-validated path, not the declared string" {
    import tempfile;
    with tempfile.TemporaryDirectory() as tmp {
        project = _routed_project(tmp, ["lib/svc.jac", "main.jac"]);
        cfg = KubernetesConfig(app_name="jac-shop", namespace="ns");
        builder = ManifestBuilder(
            k8s_config=cfg,
            project_dir=project,
            fleet=fleet_of({"svc": "/svc"}, files={"svc": "./lib/svc.jac"}),
            dry_run=True
        );
        env = {e["name"]: e["value"] for e in builder._build_env("svc", {})};
        assert env["JAC_SV_FILE"] == "lib/svc.jac" , env;
    }
}


test "the injector seals against the config the deploy emits pods for" {
    import tempfile;
    with tempfile.TemporaryDirectory() as tmp {
        project = _routed_project(tmp, ["svc.jac", "main.jac"]);
        cfg = KubernetesConfig(app_name="jac-shop", namespace="ns");
        builder = ManifestBuilder(
            k8s_config=cfg,
            project_dir=project,
            fleet=fleet_of({"svc": "/svc"}, root_app="main"),
            dry_run=True
        );
        app_cfg = AppConfig(code_folder=project, app_name="jac-shop");
        injector = builder._prepare_injector(app_cfg);
        assert injector._fleet is builder.fleet , injector._fleet;
        assert injector._fleet.routes() == {"svc": "/svc"};
        assert injector._fleet.root_app == "main";
    }
}


def _jab(files: dict[str, bytes], links: dict[str, str]) -> bytes {
    buf = io.BytesIO();
    with tarfile.open(fileobj=buf, mode="w:gz") as tar {
        for (name, data) in files.items() {
            info = tarfile.TarInfo(name=name);
            info.size = len(data);
            tar.addfile(info, io.BytesIO(data));
        }
        for (name, target) in links.items() {
            info = tarfile.TarInfo(name=name);
            info.type = tarfile.SYMTYPE;
            info.linkname = target;
            tar.addfile(info);
        }
    }
    return buf.getvalue();
}


def _deploy(project: str, state: dict[str, any]) -> tuple[str, dict[str, any]] {
    shipped = [sorted(state["files"].items()), sorted(state["links"].items())];
    digest = hashlib.sha256(repr(shipped).encode("utf-8")).hexdigest();
    raw = _jab(state["files"], state["links"]);
    injector = BinaryInjector(storage_class="standard");
    injector._object_key = f"bundles/jac-shop/{digest}.jab";
    injector._toolchain_object_key = "toolchain/jac-shop/bbb.tar.gz";
    injector._bundle_bytes = b"" if state["legacy"] else raw;
    builder = ManifestBuilder(
        k8s_config=KubernetesConfig(app_name="jac-shop", namespace="ns"),
        project_dir=project,
        fleet=fleet_of({"svc": "/svc"}, root_app="main"),
        dry_run=True,
        injector=injector,
        gateway_config={"memory_limit": state["memory"]}
    );
    builder.deploy_context = type(builder.deploy_context)(
        env_list=[{"name": "MODE", "value": state["env"]}]
    );
    app_cfg = AppConfig(code_folder=project, app_name="jac-shop");
    return (digest, builder.generate_manifests(app_cfg, "img")["deployments"]);
}


obj _ReplicaSets {
    has history: dict[str, list[any]];

    def list_namespaced_deployment(namespace: str, **kwargs: any) -> any {
        return SimpleNamespace(
            items=[
                SimpleNamespace(metadata=SimpleNamespace(name=n))
                for n in self.history.keys()
            ]
        );
    }

    def list_namespaced_replica_set(namespace: str, **kwargs: any) -> any {
        items: list[any] = [];
        for (name, templates) in self.history.items() {
            for (index, template) in enumerate(templates) {
                rev = str(index + 1);
                items.append(
                    SimpleNamespace(
                        metadata=SimpleNamespace(
                            name=f"{name}-{rev}",
                            annotations={"deployment.kubernetes.io/revision": rev},
                            owner_references=[SimpleNamespace(name=name)],
                            creation_timestamp=None
                        ),
                        spec=SimpleNamespace(replicas=1, template=template)
                    )
                );
            }
        }
        return SimpleNamespace(items=items);
    }
}


test "a redeploy rolls the gateway only for its inputs and each release keeps its own" {
    import tempfile;
    files = [
        "main.jac",
        "_precompiled/MANIFEST.json",
        ".jac/serve_manifest.json",
        "jac.toml",
        ".jac/client/dist/index.html",
        "public/install.py",
        "_vendor/dep.whl"
    ];
    state: dict[str, any] = {
        "files": {name: b"v1" for name in files},
        "links": {"public/now.svg": "logo.svg"},
        "legacy": True,
        "env": "a",
        "memory": "8Gi"
    };
    history: dict[str, list[any]] = {};
    expected: dict[str, dict[str, int]] = {};
    with tempfile.TemporaryDirectory() as tmp {
        project = _routed_project(tmp, ["svc.jac", "main.jac"]);
        for (change, gateway_rolls, app_rolls) in [
            ({}, True, True),
            ({"legacy": False}, True, True),
            ({"main.jac": b"v2"}, False, True),
            ({"_precompiled/MANIFEST.json": b"v2"}, False, True),
            ({".jac/serve_manifest.json": b"v2"}, False, True),
            ({"jac.toml": b"v2"}, True, True),
            ({".jac/client/dist/index.html": b"v2"}, True, True),
            ({"public/install.py": b"v2"}, True, True),
            ({"_vendor/dep.whl": b"v2"}, True, True),
            ({"links": {"public/now.svg": "install.py"}}, True, True),
            ({"main.jac": b"v3", "env": "b"}, True, True),
            ({"memory": "9Gi"}, True, False)
        ] {
            for (key, value) in change.items() {
                if key in state {
                    state[key] = value;
                } else {
                    state["files"][key] = value;
                }
            }
            (digest, deployments) = _deploy(project, state);
            rolled: dict[str, bool] = {};
            for (svc, dep) in deployments.items() {
                template = dep["spec"]["template"];
                revisions = history.setdefault(dep["metadata"]["name"], []);
                rolled[svc] = not revisions or revisions[-1] != template;
                if rolled[svc] {
                    revisions.append(template);
                }
            }
            assert rolled.pop(GATEWAY_NAME) == gateway_rolls , f"{change}: gateway rolled";
            assert set(rolled.values()) == {app_rolls} , f"{change}: app pods rolled {rolled}";
            expected[digest] = {name: len(revs) for (name, revs) in history.items()};
        }
    }
    target = KubernetesTarget(
        config=KubernetesConfig(app_name="jac-shop", namespace="ns")
    );
    with mock.patch.object(target, "_load_cluster_config") {
        with mock.patch(
            "kubernetes.client.AppsV1Api", return_value=_ReplicaSets(history=history)
        ) {
            releases = target.list_revisions("jac-shop");
        }
    }
    assert {r["bundle_digest"]: r["deployments"] for r in releases} == expected , "each release rolls back to the revisions live after its last deploy";
}


test "a routed service with no module fails manifest generation, dry run included" {
    import tempfile;
    with tempfile.TemporaryDirectory() as tmp {
        project = _routed_project(tmp, ["main.jac"]);
        cfg = KubernetesConfig(app_name="jac-shop", namespace="ns");
        builder = ManifestBuilder(
            k8s_config=cfg,
            project_dir=project,
            fleet=fleet_of({"ghost": "/ghost"}, root_app="main"),
            dry_run=True
        );
        app_cfg = AppConfig(code_folder=project, app_name="jac-shop");
        caught = "";
        try {
            builder.generate_manifests(app_cfg, "img");
        } except ValueError as e {
            caught = str(e);
        }
        assert "'ghost'" in caught , caught;
        assert "ghost.jac" in caught , caught;
    }
}


test "a shipped jac.toml value the pods cannot resolve stops the deploy before provisioning, dry run included" {
    import tempfile;
    host_only = (
        "[scale.kubernetes]\n"
        "image_registry = \"${ECR_REGISTRY}\"\n"
        "service_account_name = \"${K8S_SERVICE_ACCOUNT_NAME}\"\n"
        "[scale.sso.github]\npublic_link = \"${GITHUB_PUBLIC_LINK}\"\n"
        "[[scale.gateway.shared_volumes]]\nname = \"${SHARED_DATA_PVC}\"\n"
    );
    pod_supplied = (
        "[plugins.demo]\napp = \"${K8S_APP_NAME}\"\nkey = \"${DEMO_API_KEY}\"\n"
        "region = \"${DEMO_REGION:-us-east-1}\"\nscript = \"sh -c 'echo ${1}'\"\n"
        "database = \"${JAC_DB_URL}\"\n"
    );
    cases = [
        (
            "host-only values",
            {"jac.toml": host_only},
            [
                "jac.toml: scale.kubernetes.image_registry: Environment variable ECR_REGISTRY is not set (every pod)",
                "jac.toml: scale.kubernetes.service_account_name: Environment variable K8S_SERVICE_ACCOUNT_NAME is not set (every pod)",
                "jac.toml: scale.sso.github.public_link: Environment variable GITHUB_PUBLIC_LINK is not set (every pod)",
                "jac.toml: scale.gateway.shared_volumes[0].name: Environment variable SHARED_DATA_PVC is not set (every pod)"
            ]
        ),
        ("values the pod env supplies", {"jac.toml": pod_supplied}, []),
        (
            "a shell form in a script, which the shell expands, not jac",
            {"jac.toml": "[scripts]\nbuild = \"npm run build ${CI:+--ci}\"\n"},
            []
        ),
        (
            "a shell form in a profile's script",
            {
                "jac.toml": "[environments.ci.scripts]\nbuild = \"npm run build ${CI:+--ci}\"\n"
            },
            []
        ),
        (
            "a form jac does not read in a value the pods are handed",
            {"jac.toml": "[plugins.demo]\nalt = \"${DEMO_ALT:+on}\"\n"},
            ["jac.toml: plugins.demo.alt: Unsupported form ${DEMO_ALT:+on}"]
        ),
        (
            "two unset variables in one value",
            {"jac.toml": "[plugins.demo]\npair = \"${PAIR_ONE}/${PAIR_TWO}\"\n"},
            [
                "jac.toml: plugins.demo.pair: Environment variable PAIR_ONE is not set (every pod)",
                "jac.toml: plugins.demo.pair: Environment variable PAIR_TWO is not set (every pod)"
            ]
        ),
        (
            "a nested app project",
            {"lib/jac.toml": "[plugins.demo]\nroot = \"${LIB_ONLY}\"\n"},
            [
                "lib/jac.toml: plugins.demo.root: Environment variable LIB_ONLY is not set (svc)"
            ]
        ),
        (
            "the active profile overlay and jac.local.toml",
            {
                "jac.toml": "[environment]\ndefault_profile = \"prod\"\n",
                "jac.prod.toml": "[plugins.demo]\nprod = \"${PROD_ONLY}\"\n",
                "jac.local.toml": "[plugins.demo]\nlocal = \"${LOCAL_ONLY}\"\n"
            },
            [
                "jac.prod.toml: plugins.demo.prod: Environment variable PROD_ONLY is not set (every pod)",
                "jac.local.toml: plugins.demo.local: Environment variable LOCAL_ONLY is not set (every pod)"
            ]
        ),
        (
            "an inactive profile overlay",
            {"jac.staging.toml": "[plugins.demo]\nstaging = \"${STAGING_ONLY}\"\n"},
            []
        )
    ];
    host_env = {
        "ECR_REGISTRY": "123.dkr.ecr.example.com",
        "K8S_SERVICE_ACCOUNT_NAME": "deployer",
        "GITHUB_PUBLIC_LINK": "https://example.com",
        "SHARED_DATA_PVC": "shared-data",
        "LIB_ONLY": "host-value",
        "PROD_ONLY": "host-value",
        "LOCAL_ONLY": "host-value",
        "STAGING_ONLY": "host-value"
    };
    for (label, tomls, expected) in cases {
        with tempfile.TemporaryDirectory() as tmp {
            project = _routed_project(tmp, ["lib/svc.jac", "main.jac"]);
            for (rel, extra) in tomls.items() {
                path = Path(project) / rel;
                header = "";
                if path.exists() {
                    header = path.read_text();
                } elif path.name == "jac.toml" {
                    header = "[project]\nname = \"lib\"\n";
                }
                path.write_text(header + extra);
            }
            k8s_config = KubernetesConfig(
                app_name="jac-shop", namespace="ns", bundle_storage_class="efs-sc"
            );
            fleet = fleet_of(
                {"svc": "/svc"}, root_app="main", files={"svc": "./lib/svc.jac"}
            );
            app_config = AppConfig(code_folder=project, app_name="jac-shop");
            builder = ManifestBuilder(
                k8s_config=k8s_config,
                project_dir=project,
                secrets={"DEMO_API_KEY": "sk-test"},
                fleet=fleet,
                dry_run=True
            );
            target = KubernetesTarget(
                config=k8s_config, secrets={"DEMO_API_KEY": "sk-test"}, fleet=fleet
            );
            caught = "";
            with mock.patch.dict(os.environ, host_env) {
                try {
                    builder.generate_manifests(app_config, "img");
                } except ValueError as e {
                    caught = str(e);
                }
            }
            with mock.patch.dict(os.environ, host_env), mock.patch.object(
                target, "_load_cluster_config"
            ), mock.patch.object(
                binary_mod, "deploy_generation_refusal", return_value=""
            ), mock.patch.object(
                binary_mod, "preflight_pod_runtime", return_value="0.0.0"
            ), mock.patch.object(
                binary_mod, "resolve_pod_base_image", return_value="img"
            ), mock.patch.object(binary_mod, "node_arch", return_value="x86_64"), mock.patch.object(
                DatabaseProvisioner,
                "provision",
                side_effect=RuntimeError("provisioned")
            ) {
                deployed = target.deploy(app_config).message;
            }
            assert bool(caught) == bool(expected) , f"{label}: {caught!r}";
            assert ("provisioned" in deployed) != bool(expected) , f"{label}: {deployed}";
            for fragment in expected {
                assert fragment in caught , f"{label}: {caught}";
                assert fragment in deployed , f"{label}: {deployed}";
            }
        }
    }
}


test "a deploy setting this machine cannot resolve stops the deploy, dry run included" {
    import tempfile;
    secret_toml = "[scale.secrets]\nOPENAI_API_KEY = \"${OPENAI_API_KEY}\"\n";
    target_toml = "[scale.kubernetes]\nnamespace = \"${K8S_NS:?set K8S_NS}\"\n";
    cases = [
        (
            "an unset secret",
            secret_toml,
            "ns",
            {"OPENAI_API_KEY": "${OPENAI_API_KEY}"},
            {},
            ["scale.secrets.OPENAI_API_KEY", "OPENAI_API_KEY is not set"]
        ),
        (
            "an unset target setting",
            target_toml,
            "${K8S_NS:?set K8S_NS}",
            {},
            {},
            ["scale.kubernetes.namespace", "K8S_NS is not set", "set K8S_NS"]
        ),
        (
            "the variable exported",
            secret_toml,
            "ns",
            {"OPENAI_API_KEY": "sk-live"},
            {"OPENAI_API_KEY": "sk-live"},
            []
        ),
        (
            "a default",
            "[scale.secrets]\nREGION = \"${DEPLOY_REGION:-us-east-1}\"\n",
            "ns",
            {"REGION": "us-east-1"},
            {},
            []
        ),
        (
            "an alternate-value form jac does not read, with the variable unset",
            "[scale.secrets]\nSNEAKY = \"${MISSING_ALT:+on}\"\n",
            "ns",
            {"SNEAKY": "${MISSING_ALT:+on}"},
            {},
            ["scale.secrets.SNEAKY", "${MISSING_ALT:+on} is not a form jac reads"]
        ),
        (
            "an alternate-value form jac does not read, with the variable exported",
            "[scale.secrets]\nSNEAKY = \"${DEPLOY_REGION:+on}\"\n",
            "ns",
            {"SNEAKY": "${DEPLOY_REGION:+on}"},
            {"DEPLOY_REGION": "us-east-1"},
            ["scale.secrets.SNEAKY", "${DEPLOY_REGION:+on} is not a form jac reads"]
        )
    ];
    for (label, extra, namespace, secrets, host_env, expected) in cases {
        with tempfile.TemporaryDirectory() as tmp {
            project = _routed_project(tmp, ["main.jac"]);
            toml_path = Path(project) / "jac.toml";
            toml_path.write_text(toml_path.read_text() + extra);
            builder = ManifestBuilder(
                k8s_config=KubernetesConfig(
                    app_name="jac-shop",
                    namespace=namespace,
                    bundle_storage_class="efs-sc"
                ),
                project_dir=project,
                secrets=secrets,
                fleet=fleet_of({}, root_app="main"),
                dry_run=True
            );
            caught = "";
            with mock.patch.dict(os.environ, host_env, clear=False) {
                for name in (
                    "OPENAI_API_KEY",
                    "K8S_NS",
                    "DEPLOY_REGION",
                    "MISSING_ALT"
                ) {
                    if name not in host_env {
                        os.environ.pop(name, None);
                    }
                }
                try {
                    builder.generate_manifests(
                        AppConfig(code_folder=project, app_name="jac-shop"), "img"
                    );
                } except ValueError as e {
                    caught = str(e);
                }
            }
            assert bool(caught) == bool(expected) , f"{label}: {caught!r}";
            for fragment in expected {
                assert fragment in caught , f"{label}: {caught}";
            }
        }
    }
}


test "user env cannot point a pod at an arbitrary service file" {
    cfg = KubernetesConfig(app_name="jac-shop", namespace="ns");
    builder = ManifestBuilder(k8s_config=cfg);
    env = builder._build_env(
        "orders", {"env": {"JAC_SV_FILE": "evil.jac", "JAC_SV_NAME": "evil"}}
    );
    values: dict[str, str] = {e["name"]: e["value"] for e in env};
    assert values["JAC_SV_NAME"] == "orders";
    assert "JAC_SV_FILE" not in values;
}


test "build_env bakes a direct peer URL only for peers that are not HTTP-activated" {
    # A baked JAC_APP_<PEER>_URL would let sv_client.peer_url_from_env's
    # env-var override (runtime_resolver.jac::resolve_peer_route) win over
    # the interceptor route on every call, sending traffic straight at a
    # Service with no live endpoints instead of through the KEDA HTTP
    # interceptor that can wake it.
    activated = {
        "worker": {
            "http_activation": {
                "enabled": True,
                "target_port": 8000,
                "concurrency_target": 1,
                "rules": [{"hosts": ["worker.ns.local"]}]
            }
        }
    };
    for (label, overrides, baked) in [
        ("HTTP-activated peer", activated, False),
        ("plain peer", {}, True)
    ] {
        builder = ManifestBuilder(
            k8s_config=KubernetesConfig(app_name="jac-shop", namespace="ns"),
            fleet=fleet_of(
                {"worker": "/worker"},
                root_app="app",
                root_file="app.jac",
                overrides=overrides
            )
        );
        env = {e["name"]: e["value"] for e in builder._build_env("app", {})};
        assert bool(env.get("JAC_APP_WORKER_URL", "")) == baked , f"{label}: {env}";
    }
}


test "turning on http_activation for a deployed peer routes the gateway through the interceptor" {
    # A redeploy patches the live Deployment, and Kubernetes merges `env` by
    # name, so a JAC_APP_<PEER>_URL baked while the peer was plain keeps its
    # value unless the activated manifest overwrites it. That value then wins
    # in resolve_peer_route and the gateway calls a Service with no endpoints.
    import jaclang.scale.config.config_loader as config_loader_mod;

    activation = {
        "enabled": True,
        "target_port": 8000,
        "concurrency_target": 1,
        "rules": [{"hosts": ["worker.ns.local"]}]
    };

    def gateway_env(overrides: dict[str, any]) -> list[dict[str, str]] {
        builder = ManifestBuilder(
            k8s_config=KubernetesConfig(app_name="jac-shop", namespace="ns"),
            fleet=fleet_of(
                {"worker": "/worker"},
                root_app="app",
                root_file="app.jac",
                overrides=overrides
            )
        );
        return builder._build_env("__gateway__", {});
    }

    live: dict[str, str] = {e["name"]: e["value"] for e in gateway_env({})};
    assert live.get("JAC_APP_WORKER_URL") , "a plain peer's URL is baked";
    for e in gateway_env({"worker": {"http_activation": activation}}) {
        live[e["name"]] = e["value"];
    }

    def activated_config(project_dir: object = None) -> object {
        return SimpleNamespace(
            get_kubernetes_config=lambda { {}},
            get_app_scale_config=lambda (app_name: str) { {
                "http_activation": activation
            }
                if app_name == "worker"
                else {}}
        );
    }

    original_get_scale_config = config_loader_mod.get_scale_config;
    setattr(config_loader_mod, "get_scale_config", activated_config);
    try {
        with mock.patch.dict(
            os.environ, {"JAC_APP_WORKER_URL": live.get("JAC_APP_WORKER_URL", "")}
        ) {
            route = resolve_peer_route("worker", "ns", 8000);
        }
    } finally {
        setattr(config_loader_mod, "get_scale_config", original_get_scale_config);
    }
    assert route.host_header == "worker-service.ns.svc.cluster.local" , route;
    assert "interceptor" in route.url , route;
}


test "resolve_peer_route warns once per service, then again after it recovers and fails again" {
    # resolve_peer_route runs per fleet member on every sv-to-sv call and
    # every get_sv_service_routes() lookup, so an unreachable or malformed
    # scale config used to warn on every single one of those, per service.
    import jaclang.scale.deploy.target.kubernetes.runtime_resolver as resolver_mod;
    import jaclang.scale.config.config_loader as config_loader_mod;

    original_warning = resolver_mod.logger.warning;
    original_get_scale_config = config_loader_mod.get_scale_config;
    warn_calls: list = [];

    def failing_config(project_dir: object = None) -> object {
        raise RuntimeError("config unreachable");
    }

    def healthy_config(project_dir: object = None) -> object {
        return SimpleNamespace(
            get_kubernetes_config=lambda { {}},
            get_app_scale_config=lambda (app_name: str) { {}}
        );
    }

    resolver_mod._config_load_warned.discard("k9_warn_once_svc");
    setattr(
        resolver_mod.logger, "warning", lambda (msg: str) { warn_calls.append(msg); }
    );

    try {
        for (label, loader, expected) in [
            ("three failing calls warn once", failing_config, 1),
            ("a recovered call stays quiet", healthy_config, 1),
            ("failing again after recovery warns again", failing_config, 2)
        ] {
            setattr(config_loader_mod, "get_scale_config", loader);
            for _ in range(3) {
                resolve_peer_route("k9_warn_once_svc", "ns", 8000);
            }
            assert len(warn_calls) == expected , label;
        }
    } finally {
        setattr(config_loader_mod, "get_scale_config", original_get_scale_config);
        setattr(resolver_mod.logger, "warning", original_warning);
        resolver_mod._config_load_warned.discard("k9_warn_once_svc");
    }
}


test "a single-file full-stack app still gets its client bundle built" {
    import tempfile;
    import os;
    with tempfile.TemporaryDirectory() as tmp {
        with open(os.path.join(tmp, "jac.toml"), "w") as f {
            f.write("[project]\nname = \"todo-app\"\n\n[client]\n");
        }
        cfg = KubernetesConfig(app_name="todo-app", namespace="ns");
        builder = ManifestBuilder(k8s_config=cfg, project_dir=tmp);
        assert builder._has_client_source();
        assert builder._client_entry() == "main.jac";
    }
}


# Peer URL resolution. jac-scale injects a JAC_APP_<PEER>_URL for every peer, so
# the registry must read it rather than deriving every URL from the app name.
# The env key keeps the raw app name while Kubernetes names are RFC1123-safe,
# so orders_app injects JAC_APP_ORDERS_APP_URL beside an orders-app-service; a
# reader keyed off the safe name would miss and fall back to the derived URL.

glob _PEER_ROUTES: dict[str, str] = {"orders_app": "/orders", "cart_app": "/cart"},
     _PEER_NS: str = "shop",
     _PEER_PORT: int = 8000,
     _ORDERS_DERIVED: str = "http://orders-app-service.shop.svc.cluster.local:8000",
     _CART_DERIVED: str = "http://cart-app-service.shop.svc.cluster.local:8000";


def _peer_env_snapshot -> dict[str, str | None] {
    keys = [peer_url_env_key(name) for name in _PEER_ROUTES.keys()];
    keys.append("POD_NAMESPACE");
    return {key: os.environ.get(key) for key in keys};
}


def _peer_env_restore(saved: dict[str, str | None]) {
    for (key, value) in saved.items() {
        if value is None {
            os.environ.pop(key, None);
        } else {
            os.environ[key] = value;
        }
    }
    reset_scale_config();
}


def _peer_env_isolate {
    for name in _PEER_ROUTES.keys() {
        os.environ.pop(peer_url_env_key(name), None);
    }
    os.environ["POD_NAMESPACE"] = _PEER_NS;
    # build_k8s_registry now consults scale config (for http_activation
    # awareness); reset so no earlier test's cached, possibly
    # activation-enabled config leaks into these naming-convention checks.
    reset_scale_config();
}


def _peer_builder -> ManifestBuilder {
    cfg = KubernetesConfig(
        app_name="jac-shop", namespace=_PEER_NS, container_port=_PEER_PORT
    );
    return ManifestBuilder(
        k8s_config=cfg,
        project_dir=str(_K8S_E2E_FIXTURE),
        fleet=fleet_of(_PEER_ROUTES, root_app="web", root_file="main.jac")
    );
}


def _peer_env_of(svc_name: str) -> dict[str, str] {
    app_cfg = AppConfig(code_folder=str(_K8S_E2E_FIXTURE), app_name="jac-shop");
    specs = _peer_builder().generate_service_pod_specs(app_cfg, "img");
    return {
        `entry["name"]: `entry["value"]
        for `entry in specs[svc_name]["containers"][0]["env"]
    };
}


test "a peer with no override resolves by naming convention" {
    saved = _peer_env_snapshot();
    try {
        _peer_env_isolate();

        registry = build_k8s_registry(_PEER_ROUTES, _PEER_PORT);

        assert registry["orders_app"] == _ORDERS_DERIVED , (
            f"expected the derived URL, got {registry['orders_app']}"
        );
        assert registry["cart_app"] == _CART_DERIVED;
    } finally {
        _peer_env_restore(saved);
    }
}


test "an override wins for its own peer and leaves the others derived" {
    saved = _peer_env_snapshot();
    try {
        _peer_env_isolate();
        standby = "http://orders-app-standby-service.shop.svc.cluster.local:8000";
        os.environ[peer_url_env_key("orders_app")] = standby;

        registry = build_k8s_registry(_PEER_ROUTES, _PEER_PORT);

        assert registry["orders_app"] == standby;
        assert registry["cart_app"] == _CART_DERIVED , (
            "an override for one peer must not affect another"
        );
    } finally {
        _peer_env_restore(saved);
    }
}


# A pod never given an override and one whose override was blanked must behave
# the same, or clearing a value would break routing instead of restoring it.
test "a blank override falls back to the derived URL" {
    saved = _peer_env_snapshot();
    try {
        _peer_env_isolate();
        os.environ[peer_url_env_key("orders_app")] = "   ";

        registry = build_k8s_registry(_PEER_ROUTES, _PEER_PORT);

        assert registry["orders_app"] == _ORDERS_DERIVED;
    } finally {
        _peer_env_restore(saved);
    }
}


# The literal is asserted rather than derived from peer_url_env_key, so a change
# to that helper fails here instead of moving both sides together. The override
# is a value the derivation cannot produce, so reading the wrong key shows up as
# a failure rather than an accidental match.
test "the key the builder injects is the key the registry reads" {
    saved = _peer_env_snapshot();
    try {
        _peer_env_isolate();
        cart_env = _peer_env_of("cart_app");

        assert "JAC_APP_ORDERS_APP_URL" in cart_env , (
            "the builder no longer injects the underscore-preserving key; "
            f"it wrote {sorted(cart_env.keys())}"
        );

        standby = "http://orders-app-standby-service.shop.svc.cluster.local:8000";
        os.environ["JAC_APP_ORDERS_APP_URL"] = standby;
        registry = build_k8s_registry(_PEER_ROUTES, _PEER_PORT);

        assert registry["orders_app"] == standby , (
            "the registry did not read the key the builder wrote, so it "
            f"resolved {registry['orders_app']}"
        );
    } finally {
        _peer_env_restore(saved);
    }
}


# Reading the env must be a no-op for existing deployments, which holds only
# while the injector and the resolver agree on namespace and port.
test "the injected default equals the derived URL under matching config" {
    saved = _peer_env_snapshot();
    try {
        _peer_env_isolate();

        cart_env = _peer_env_of("cart_app");

        assert cart_env[peer_url_env_key("orders_app")] == _ORDERS_DERIVED , (
            "injected and derived URLs diverged, so reading the env would "
            "change behavior for existing pods"
        );
    } finally {
        _peer_env_restore(saved);
    }
}


# The revision comes from the apply response rather than a follow up read. A
# second read would need get on secrets, which a least privilege deployer may
# not have, and a read that failed would silently produce no marker, no
# rollout, and a successful looking deploy: exactly the bug this fixes.

obj _FakeSecrets {
    has created: list[str] = [],
        reads: int = 0,
        version: str = "77";

    def create_namespaced_secret(namespace: str, body: any) -> any {
        self.created.append(body["metadata"]["name"]);
        return SimpleNamespace(metadata=SimpleNamespace(resource_version=self.version));
    }

    def read_namespaced_secret(name: str, namespace: str) -> any {
        self.reads += 1;
        raise ApiException(status=404);
    }
}


# Rollback depth (#8089) rode the Kubernetes default of 10 because the field was
# never set. Declaring it makes the depth something a consumer can read back and
# reason about before offering a rollback it cannot honor.
test "every deployment declares its revision history limit" {
    cfg = KubernetesConfig(app_name="littlex", namespace="ns");
    builder = ManifestBuilder(k8s_config=cfg);

    for name in ["littlex", GATEWAY_NAME] {
        manifest = builder._build_deployment_manifest(name, {});
        assert manifest["spec"]["revisionHistoryLimit"] == 10;
    }
}


test "the config revision comes from the applied Secret itself" {
    api = _FakeSecrets();

    revision = create_k8s_secret(api, "ns", "app-secrets", {"MARKER": "v1"});

    assert revision == "77" , "the apply response already carries the revision";
    assert api.created == ["app-secrets"];
}


# An apply that returns no usable revision must not fall through to a deploy
# with no marker: that is the stale config failure the fix exists to remove.
test "an unusable revision is reported rather than silently skipped" {
    api = _FakeSecrets(version="");

    assert create_k8s_secret(api, "ns", "app-secrets", {"MARKER": "v1"}) == "";
    assert with_config_revision(_deployment({"MARKER": "v1"}), "")
        == _deployment({"MARKER": "v1"}) , "an empty revision stamps nothing, so the caller has to fail loudly";
}


# The redeploy is where #8115 actually lives: the Secret already exists, the
# create 409s, and the revision has to come off the replace response instead.
# _FakeSecrets only implements create, so a regression in that second capture
# would leave the suite green while every real redeploy failed on the missing
# revision.
obj _FakeSecretsExisting(_FakeSecrets) {
    has replaced: list[str] = [],
        live: dict[str, (str | bytes)] = {},
        read_status: int = 0;

    def create_namespaced_secret(namespace: str, body: any) -> any {
        raise ApiException(status=409);
    }

    def replace_namespaced_secret(name: str, namespace: str, body: any) -> any {
        self.replaced.append(name);
        return SimpleNamespace(metadata=SimpleNamespace(resource_version=self.version));
    }

    def read_namespaced_secret(name: str, namespace: str) -> any {
        self.reads += 1;
        if self.read_status {
            raise ApiException(status=self.read_status);
        }
        return SimpleNamespace(
            data={
                k: base64.b64encode(v if isinstance(v, bytes) else v.encode()).decode()
                for (k, v) in self.live.items()
            }
        );
    }
}


test "a redeploy keeps the signing secret and takes its revision from the replace" {
    cases = [
        (
            "redeploy reuses live",
            {},
            {"JAC_SERVE_AUTH_SECRET": "kept"},
            0,
            "kept",
            1,
            False
        ),
        ("configured wins", {"JAC_SERVE_AUTH_SECRET": "mine"}, {}, 0, "mine", 0, False),
        (
            "live placeholder is replaced",
            {},
            {"JAC_SERVE_AUTH_SECRET": PLACEHOLDER_JWT_SECRET},
            0,
            None,
            1,
            True
        ),
        ("denied read fails the deploy", {}, {}, 403, ApiException, 1, None),
        (
            "non UTF-8 live value fails loud",
            {},
            {"JAC_SERVE_AUTH_SECRET": b"\xff\xfe"},
            0,
            RuntimeError,
            1,
            None
        )
    ];
    for (label, configured, live, read_status, expected, reads, minted) in cases {
        api = _FakeSecretsExisting(version="88", live=live, read_status=read_status);
        data = ManifestBuilder(
            k8s_config=KubernetesConfig(app_name="app", namespace="ns"),
            secrets=configured
        )._build_user_secret_manifest()["stringData"];

        if isinstance(expected, type) {
            raised = False;
            try {
                resolve_minted_secret(
                    api,
                    "ns",
                    "app-secrets",
                    data,
                    "JAC_SERVE_AUTH_SECRET",
                    "freshly-minted"
                );
                create_k8s_secret(api, "ns", "app-secrets", data);
            } except expected {
                raised = True;
            }
            assert raised , label;
            assert api.reads == reads , label;
            assert api.replaced == [] , (
                f"{label}: an unreadable live secret must stop the deploy before "
                "it replaces that secret with a fresh one"
            );
            continue;
        }
        assert resolve_minted_secret(
            api, "ns", "app-secrets", data, "JAC_SERVE_AUTH_SECRET", "freshly-minted"
        )
            == minted , label;
        revision = create_k8s_secret(api, "ns", "app-secrets", data);

        if expected is None {
            assert data["JAC_SERVE_AUTH_SECRET"]
                not in ("", PLACEHOLDER_JWT_SECRET) , label;
        } else {
            assert data["JAC_SERVE_AUTH_SECRET"] == expected , label;
        }
        assert api.reads == reads , label;
        assert revision == "88" , (
            "the 409 path has to return the replace response's revision, or a "
            "redeploy stamps nothing and the config never reaches running pods"
        );
        assert api.replaced == ["app-secrets"];
        assert api.created == [];
    }

    with mock.patch.dict(os.environ) {
        os.environ.pop("JAC_SCALE_ADMIN_PASSWORD", None);
        rendered = ManifestBuilder(
            k8s_config=KubernetesConfig(app_name="app", namespace="ns")
        )._build_user_secret_manifest()["stringData"];
    }
    with mock.patch.dict(
        os.environ, {"JAC_SCALE_ADMIN_PASSWORD": "From-The-Shell-1!"}
    ) {
        from_shell = ManifestBuilder(
            k8s_config=KubernetesConfig(app_name="app", namespace="ns")
        )._build_user_secret_manifest()["stringData"];
        assert from_shell["JAC_SCALE_ADMIN_PASSWORD"] == "From-The-Shell-1!" , (
            "a password given only in the deploy shell must reach the pods, or "
            "nothing is minted and the cluster never gets an admin"
        );
        kept = ManifestBuilder(
            k8s_config=KubernetesConfig(app_name="app", namespace="ns"),
            secrets={"JAC_SCALE_ADMIN_PASSWORD": "From-Scale-Secrets-1!"}
        )._build_user_secret_manifest()["stringData"];
        assert kept["JAC_SCALE_ADMIN_PASSWORD"] == "From-Scale-Secrets-1!";
    }
    with mock.patch.dict(
        os.environ, {"JAC_SCALE_ADMIN_PASSWORD": " spaced pass 1! "}
    ) {
        spaced = ManifestBuilder(
            k8s_config=KubernetesConfig(app_name="app", namespace="ns")
        )._build_user_secret_manifest()["stringData"];
        assert spaced["JAC_SCALE_ADMIN_PASSWORD"] == " spaced pass 1! " , (
            "a password is copied as given; trimming it changes what signs in"
        );
    }
    assert rendered["JAC_SERVE_AUTH_SECRET"] == PLACEHOLDER_JWT_SECRET , (
        "a rendered manifest must never carry a random value the apply will not use"
    );
    first = _FakeSecrets();
    assert resolve_minted_secret(
        first, "ns", "app-secrets", rendered, "JAC_SERVE_AUTH_SECRET", "freshly-minted"
    );
    assert rendered["JAC_SCALE_ADMIN_PASSWORD"] == PLACEHOLDER_JWT_SECRET , (
        "with no admin password configured the deploy mints one, like the signing secret"
    );
    assert resolve_minted_secret(
        first,
        "ns",
        "app-secrets",
        rendered,
        "JAC_SCALE_ADMIN_PASSWORD",
        "freshly-minted"
    );
    assert rendered["JAC_SCALE_ADMIN_PASSWORD"] == "freshly-minted" , (
        "the apply writes the value it was handed, so the admin password can be "
        "minted to the project's own length bounds"
    );
    assert rendered["JAC_SERVE_AUTH_SECRET"] not in ("", PLACEHOLDER_JWT_SECRET) , "a first deploy mints a real secret";
}


test "an app with no secrets applies none and needs no revision" {
    api = _FakeSecrets();

    assert create_k8s_secret(api, "ns", "app-secrets", {}) == "";
    assert api.created == [];
}


test "a configured revision history limit reaches the deployment" {
    cfg = KubernetesConfig(
        app_name="littlex", namespace="ns", revision_history_limit=3
    );
    builder = ManifestBuilder(k8s_config=cfg);

    manifest = builder._build_deployment_manifest("littlex", {});

    assert manifest["spec"]["revisionHistoryLimit"] == 3;
}


test "build_env marks an app whose own env sets JAC_DB_URL as holding its own identity store" {
    cfg = KubernetesConfig(app_name="jac-shop", namespace="ns");
    builder = ManifestBuilder(k8s_config=cfg);

    shared = {e["name"]: e["value"] for e in builder._build_env("orders_app", {})};
    assert OWN_STORE_ENV not in shared , "an app on the fleet's database must not provision";

    separate = builder._build_env(
        "orders_app", {"env": {"JAC_DB_URL": "postgresql://db.ns/orders"}}
    );
    marks = [
        e
        for e in separate
        if e["name"] == OWN_STORE_ENV
    ];
    assert len(marks) == 1 and marks[0]["value"] == "1" , separate;
}


test "build_env ignores an own-store mark an operator sets directly" {
    cfg = KubernetesConfig(app_name="jac-shop", namespace="ns");
    builder = ManifestBuilder(k8s_config=cfg);

    env = builder._build_env("orders_app", {"env": {OWN_STORE_ENV: "1"}});

    assert OWN_STORE_ENV not in {e["name"] for e in env} , (
        "only the launcher decides, from the app's own JAC_DB_URL"
    );
}
