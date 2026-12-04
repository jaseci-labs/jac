import importlib;
import os;
import sys;
import tempfile;
import unittest.mock;
import from contextlib { contextmanager }
import from kubernetes.client.exceptions { ApiException }
import from kubernetes.config.config_exception { ConfigException }
import from jaclang.scale.deploy.target.kubernetes { kubernetes_target as kt_module }

def _as_any(v: any) -> any {
    return v;
}

test "deployment target factory creates kubernetes target" {
    config = {"app_name": "test-app", "namespace": "default", "container_port": 8000};

    target = DeploymentTargetFactory.create("kubernetes", config);

    assert target is not None;
    assert hasattr(target, "deploy");
    assert hasattr(target, "destroy");
    assert hasattr(target, "get_status");
    assert hasattr(target, "scale");
    assert target.k8s_config.app_name == "test-app";
}

test "kubernetes target creation auto-syncs missing deploy tooling globally" {
    config = {"app_name": "test-app", "namespace": "default", "container_port": 8000};

    with unittest.mock.patch(
        "jaclang.scale.deploy.target.factory.missing_capability_dists"
    ) as mock_missing, unittest.mock.patch(
        "jaclang.scale.deploy.target.factory.ensure_global_capability"
    ) as mock_ensure {
        mock_missing.return_value = ["kubernetes>=34.1.0,<35.0.0"];
        target = DeploymentTargetFactory.create("kubernetes", config);
        assert target is not None;
        mock_ensure.assert_called_once_with("deploy.k8s");
    }

    with unittest.mock.patch(
        "jaclang.scale.deploy.target.factory.missing_capability_dists"
    ) as mock_missing, unittest.mock.patch(
        "jaclang.scale.deploy.target.factory.ensure_global_capability"
    ) as mock_ensure {
        mock_missing.return_value = [];
        DeploymentTargetFactory.create("kubernetes-microservice", config);
        mock_ensure.assert_not_called();
    }
}

class _Installed(Exception) {}


@contextmanager
def _machine_without_kubernetes -> any {
    def install(capability: str) -> bool {
        del sys.modules["kubernetes"];
        raise _Installed();
    }
    with unittest.mock.patch.dict(sys.modules) {
        for name in list(sys.modules) {
            if name.split(".")[0] == "kubernetes" or name.startswith("jaclang.scale") {
                del sys.modules[name];
            }
        }
        sys.modules["kubernetes"] = None;
        with unittest.mock.patch(
            "jaclang.scale.deploy.target.factory.missing_capability_dists",
            return_value=["kubernetes>=34.1.0,<35.0.0"]
        ), unittest.mock.patch(
            "jaclang.scale.deploy.target.factory.ensure_global_capability",
            side_effect=install
        ) {
            yield None;
        }
    }
}


def _scale_command(action: str) {
    plugin = importlib.import_module("jaclang.scale.plugin");
    scale_config = unittest.mock.MagicMock();
    scale_config.get_kubernetes_config.return_value = {
        "app_name": "a",
        "namespace": "n"
    };
    with unittest.mock.patch.object(
        plugin, "get_scale_config", return_value=scale_config
    ), unittest.mock.patch("builtins.input", return_value="y") {
        plugin.scale_cmd(action, __file__);
    }
}


def _sdk_client {
    sdk = importlib.import_module("jaclang.scale.sdk.client");
    spec = importlib.import_module("jaclang.scale.sdk.spec");
    sdk.ScaleClient()._make_target(spec.DeploySpec(app_name="a", namespace="n"));
}


test "a command that installs the kubernetes client uses it in the same run" {
    for (label, run) in [
        ("deploy", lambda { _scale_command("deploy"); }),
        ("build", lambda { _scale_command("build"); }),
        ("status", lambda { _scale_command("status"); }),
        ("destroy", lambda { _scale_command("destroy"); }),
        ("sdk", _sdk_client)
    ] {
        with _machine_without_kubernetes() {
            try {
                run();
            } except _Installed {}
            target_mod = importlib.import_module(
                "jaclang.scale.deploy.target.kubernetes.kubernetes_target"
            );
            assert target_mod.k8s_cluster_config is not None , label;
            assert target_mod.ConfigException is not Exception , label;
        }
    }
}


test "a process that loaded without the kubernetes client asks for a restart" {
    with _machine_without_kubernetes() {
        importlib.import_module("jaclang.scale._optdeps.kubernetes");
        factory_mod = importlib.import_module("jaclang.scale.deploy.target.factory");
        del sys.modules["kubernetes"];
        raised = "";
        try {
            factory_mod.require_deploy_tooling();
        } except RuntimeError as e {
            raised = str(e);
        }
        assert "Restart the process" in raised;
    }
}


test "deployment target factory raises for unsupported target" {
    config = {"app_name": "test-app"};

    raised = False;
    try {
        DeploymentTargetFactory.create("unsupported", config);
    } except ValueError as e {
        raised = True;
        assert "Unsupported deployment target" in str(e);
    }
    assert raised , "Expected ValueError for unsupported target";
}

test "deployment target factory raises for not implemented target" {
    config = {"app_name": "test-app"};

    raised = False;
    try {
        DeploymentTargetFactory.create("aws", config);
    } except NotImplementedError as e {
        raised = True;
        assert "not yet implemented" in str(e);
    }
    assert raised , "Expected NotImplementedError for aws target";
}

test "kubernetes-microservice stays a working alias for the unified target" {
    config = {"app_name": "test-app", "namespace": "default", "container_port": 8000};

    aliased = DeploymentTargetFactory.create("kubernetes-microservice", config);
    plain = DeploymentTargetFactory.create("kubernetes", config);

    assert aliased is not None;
    assert type(aliased) is type(plain);
    assert hasattr(aliased, "deploy");
    assert hasattr(aliased, "destroy");
}

test "utility factory creates standard logger" {
    logger = UtilityFactory.create_logger("standard");

    assert logger is not None;
    assert hasattr(logger, "info");
    assert hasattr(logger, "error");
    assert hasattr(logger, "warn");
    assert hasattr(logger, "debug");
}

test "utility factory defaults to standard logger" {
    logger = UtilityFactory.create_logger();

    assert logger is not None;
    assert hasattr(logger, "info");
}

test "kubernetes config from dict" {
    config_dict = {
        "app_name": "my-app",
        "namespace": "test-ns",
        "container_port": 9000,
        "ingress_node_port": 30082,
        "postgres_enabled": False
    };

    config = KubernetesConfig.from_dict(KubernetesConfig, config_dict);

    assert config.app_name == "my-app";
    assert config.namespace == "test-ns";
    assert config.container_port == 9000;
    assert config.ingress_node_port == 30082;
    # The retired boolean migrates onto the tri-state it could only half express.
    assert config.database_mode == "none";
    assert config.database_enabled() is False;
}

test "kubernetes config database_mode survives a to_dict round trip" {
    config = KubernetesConfig.from_dict(
        KubernetesConfig,
        {
            "app_name": "my-app",
            "namespace": "test-ns",
            "database_mode": "external",
            "database_url": "postgresql://u@db.other-ns.svc.cluster.local:5432/app",
            "database_namespace": "other-ns"
        }
    );
    round_tripped = KubernetesConfig.from_dict(KubernetesConfig, config.to_dict());

    assert round_tripped.database_mode == "external";
    assert round_tripped.database_url
        == "postgresql://u@db.other-ns.svc.cluster.local:5432/app";
    assert round_tripped.database_namespace == "other-ns";
    assert round_tripped.database_enabled() is True;
}

test "kubernetes config rejects an unknown database_mode" {
    raised = False;
    try {
        KubernetesConfig.from_dict(
            KubernetesConfig, {"app_name": "my-app", "database_mode": "maybe"}
        );
    } except ValueError as e {
        raised = True;
        assert "database_mode" in str(e);
    }
    assert raised , "Expected ValueError for an unknown database_mode";
}

test "direct construction rejects an unknown database_mode too" {
    # from_dict is not the only way in: a platform service builds the config
    # object itself, and an unvalidated mode would sail past database_enabled().
    raised = False;
    try {
        KubernetesConfig(app_name="my-app", database_mode="maybe");
    } except ValueError as e {
        raised = True;
        assert "database_mode" in str(e);
    }
    assert raised , "Expected ValueError constructing KubernetesConfig with an unknown database_mode";
}

test "direct construction canonicalizes a non-canonical database_mode" {
    # ' NONE ' asks for no database; without normalization database_enabled()
    # answered True and the deploy gate ran backwards.
    config = KubernetesConfig(app_name="my-app", database_mode=" NONE ");

    assert config.database_mode == "none";
    assert config.database_enabled() is False;
    assert config.database_deploy_intent("my-app")["database_mode"] == "none";
    assert config.to_dict()["database_mode"] == "none";

    mixed_case = KubernetesConfig(app_name="my-app", database_mode="External");
    assert mixed_case.database_mode == "external";
    assert mixed_case.database_enabled() is True;
}

test "app config creation" {
    app_config = AppConfig(
        code_folder="/path/to/code", file_name="main.jac", no_image=True
    );

    assert app_config.code_folder == "/path/to/code";
    assert app_config.file_name == "main.jac";
    assert app_config.no_image is True;
}

test "deployment target with logger" {
    with unittest.mock.patch(
        "jaclang.scale.deploy.target.kubernetes.target.KubernetesTarget"
    ) as mock_kubernetes_target {
        mock_target = unittest.mock.MagicMock();
        mock_kubernetes_target.return_value = mock_target;
        config = {"app_name": "test-app", "namespace": "default"};
        logger = UtilityFactory.create_logger("standard");
        DeploymentTargetFactory.create("kubernetes", config, logger);
        mock_kubernetes_target.assert_called_once();
        call_kwargs = mock_kubernetes_target.call_args[1];
        assert "logger" in call_kwargs;
        assert call_kwargs["logger"] == logger;
    }
}

test "deployment target factory register and create custom target" {
    mock_target = unittest.mock.MagicMock();

    def custom_factory(config: dict[str, any], logger: any = None) -> any {
        mock_target.config = config;
        mock_target.logger = logger;
        return mock_target;
    }

    DeploymentTargetFactory.register("custom-test", custom_factory);
    config = {"app_name": "custom-app", "namespace": "custom-ns"};
    result = DeploymentTargetFactory.create("custom-test", config);
    assert result is mock_target;
    assert result.config == config;

    del DeploymentTargetFactory._registry["custom-test"];
}

test "deployment target factory custom target with logger" {
    calls: list[dict[str, any]] = [];

    def custom_factory(config: dict[str, any], logger: any = None) -> any {
        calls.append({"config": config, "logger": logger});
        return unittest.mock.MagicMock();
    }

    DeploymentTargetFactory.register("logged-test", custom_factory);
    logger = UtilityFactory.create_logger("standard");
    config = {"app_name": "test"};
    DeploymentTargetFactory.create("logged-test", config, logger);
    assert len(calls) == 1;
    assert calls[0]["config"] == config;
    assert calls[0]["logger"] == logger;

    del DeploymentTargetFactory._registry["logged-test"];
}

test "deployment target factory custom target overrides builtin" {
    mock_target = unittest.mock.MagicMock();

    def override_factory(config: dict[str, any], logger: any = None) -> any {
        return mock_target;
    }

    DeploymentTargetFactory.register("kubernetes", override_factory);
    result = DeploymentTargetFactory.create("kubernetes", {"app_name": "test"});
    assert result is mock_target;

    del DeploymentTargetFactory._registry["kubernetes"];
}

test "autoscaler factory creates hpa autoscaler for engine=hpa" {
    autoscaler = AutoscalerFactory.create("hpa", {});
    assert isinstance(autoscaler, HPAAutoscaler);
}

test "autoscaler factory creates hpa autoscaler for engine=None" {
    autoscaler = AutoscalerFactory.create(None, {});
    assert isinstance(autoscaler, HPAAutoscaler);
}

test "autoscaler factory raises for unsupported engine" {
    raised = False;
    try {
        AutoscalerFactory.create("unsupported", {});
    } except ValueError as e {
        raised = True;
        assert "Unsupported autoscaler engine" in str(e);
    }
    assert raised , "Expected ValueError for unsupported engine";
}

test "autoscaler factory register and create custom engine" {
    mock_autoscaler = unittest.mock.MagicMock();

    def custom_factory(config: dict[str, any], logger: any = None) -> any {
        return mock_autoscaler;
    }

    AutoscalerFactory.register("custom-scaler", custom_factory);
    try {
        result = AutoscalerFactory.create("custom-scaler", {});
        assert result is mock_autoscaler;
    } finally {
        del AutoscalerFactory._registry["custom-scaler"];
    }
}

test "autoscaler factory custom engine overrides builtin" {
    mock_autoscaler = unittest.mock.MagicMock();

    def override_factory(config: dict[str, any], logger: any = None) -> any {
        return mock_autoscaler;
    }

    AutoscalerFactory.register("hpa", override_factory);
    try {
        result = AutoscalerFactory.create("hpa", {});
        assert result is mock_autoscaler;
    } finally {
        del AutoscalerFactory._registry["hpa"];
    }
}

test "hpa autoscaler build manifests produces correct dict" {
    spec = AutoscalerSpec(
        scale_target_name="my-service-deployment",
        autoscaler_name="my-service-hpa",
        namespace="default",
        min_replicas=1,
        max_replicas=3,
        triggers=[Trigger(type="cpu", metadata={"averageUtilization": "70"})]
    );
    result = HPAAutoscaler()._build_manifests(spec);
    expected = [
        {
            "apiVersion": "autoscaling/v2",
            "kind": "HorizontalPodAutoscaler",
            "metadata": {
                "name": "my-service-hpa",
                "namespace": "default",
                "labels": {"app": "my-service-deployment", "managed": "jac-scale"}
            },
            "spec": {
                "scaleTargetRef": {
                    "apiVersion": "apps/v1",
                    "kind": "Deployment",
                    "name": "my-service-deployment"
                },
                "minReplicas": 1,
                "maxReplicas": 3,
                "metrics": [
                    {
                        "type": "Resource",
                        "resource": {
                            "name": "cpu",
                            "target": {"type": "Utilization", "averageUtilization": 70}
                        }
                    }
                ],
                "behavior": {
                    "scaleUp": {
                        "stabilizationWindowSeconds": 60,
                        "policies": [{"type": "Pods", "value": 2, "periodSeconds": 60}]
                    },
                    "scaleDown": {
                        "stabilizationWindowSeconds": 300,
                        "policies": [
                            {"type": "Percent", "value": 50, "periodSeconds": 60}
                        ]
                    }
                }
            }
        }
    ];
    assert result == expected;
}

test "hpa autoscaler build manifests applies behavior_overlay onto the default shape" {
    spec = AutoscalerSpec(
        scale_target_name="my-service-deployment",
        autoscaler_name="my-service-hpa",
        namespace="default",
        min_replicas=1,
        max_replicas=3,
        triggers=[Trigger(type="cpu", metadata={"averageUtilization": "70"})],
        behavior_overlay={
            "scaleDown": {
                "stabilizationWindowSeconds": 600,
                "selectPolicy": "Min",
                "policies": [{"type": "Pods", "value": 2, "periodSeconds": 300}]
            }
        }
    );
    result = HPAAutoscaler()._build_manifests(spec)[0];
    behavior = result["spec"]["behavior"];
    assert behavior["scaleDown"]["stabilizationWindowSeconds"] == 600;
    assert behavior["scaleDown"]["selectPolicy"] == "Min";
    assert behavior["scaleDown"]["policies"]
        == [{"type": "Pods", "value": 2, "periodSeconds": 300}];
    assert behavior["scaleUp"]["stabilizationWindowSeconds"] == 60;
}

test "autoscaler factory creates keda autoscaler for engine=keda" {
    autoscaler = AutoscalerFactory.create("keda", {});
    assert isinstance(autoscaler, KEDAAutoscaler);
}

test "autoscaler factory error message lists both hpa and keda as valid engines" {
    raised = False;
    try {
        AutoscalerFactory.create("unknown-engine", {});
    } except ValueError as e {
        raised = True;
        assert "hpa" in str(e);
        assert "keda" in str(e);
    }
    assert raised , "Expected ValueError for unknown engine";
}

test "hpa resource_name_for returns target name with hpa suffix" {
    hpa = AutoscalerFactory.create("hpa", {});
    assert hpa.resource_name_for("my-app") == "my-app-hpa";
}

test "keda resource_name_for returns target name with scaledobject suffix" {
    keda = AutoscalerFactory.create("keda", {});
    assert keda.resource_name_for("my-app") == "my-app-scaledobject";
}

test "hpa apply deletes competing ScaledObject when switching from keda engine" {
    spec = AutoscalerSpec(
        scale_target_name="svc-deployment",
        app_name="svc",
        namespace="default",
        triggers=[Trigger(type="cpu", metadata={})]
    );
    with unittest.mock.patch(
        "jaclang.scale.deploy.autoscale.hpa_autoscaler.AutoscalingV2Api"
    ) as mock_v2_cls {
        with unittest.mock.patch(
            "jaclang.scale.deploy.autoscale.hpa_autoscaler.client"
        ) as mock_client {
            mock_v2_cls.return_value.read_namespaced_horizontal_pod_autoscaler.side_effect = ApiException(
                status=404
            );
            HPAAutoscaler().apply(spec);
            _as_any(
                mock_client
            ).CustomObjectsApi.return_value.delete_namespaced_custom_object.assert_called_once_with(
                group="keda.sh",
                version="v1alpha1",
                namespace="default",
                plural="scaledobjects",
                name="svc-scaledobject"
            );
        }
    }
}

test "hpa apply deletes a ScaledObject whose name KEDA's limit shortened" {
    long_app = "a" * 42;
    spec = AutoscalerSpec(
        scale_target_name=long_app + "-deployment",
        app_name=long_app,
        namespace="default",
        triggers=[Trigger(type="cpu", metadata={})]
    );
    with unittest.mock.patch(
        "jaclang.scale.deploy.autoscale.hpa_autoscaler.AutoscalingV2Api"
    ) as mock_v2_cls {
        with unittest.mock.patch(
            "jaclang.scale.deploy.autoscale.hpa_autoscaler.client"
        ) as mock_client {
            mock_v2_cls.return_value.read_namespaced_horizontal_pod_autoscaler.side_effect = ApiException(
                status=404
            );
            HPAAutoscaler().apply(spec);
            deleted = _as_any(
                mock_client
            ).CustomObjectsApi.return_value.delete_namespaced_custom_object.call_args[1][
                "name"
            ];
        }
    }
    assert deleted == AutoscalerFactory.create("keda", {}).resource_name_for(long_app);
    assert len("keda-hpa-" + deleted) <= 63 , deleted;
}

test "hpa apply engine-switch ScaledObject deletion is a no-op when no ScaledObject exists" {
    spec = AutoscalerSpec(
        scale_target_name="svc-deployment",
        app_name="svc",
        namespace="default",
        triggers=[Trigger(type="cpu", metadata={})]
    );
    with unittest.mock.patch(
        "jaclang.scale.deploy.autoscale.hpa_autoscaler.AutoscalingV2Api"
    ) as mock_v2_cls {
        with unittest.mock.patch(
            "jaclang.scale.deploy.autoscale.hpa_autoscaler.client"
        ) as mock_client {
            mock_v2_cls.return_value.read_namespaced_horizontal_pod_autoscaler.side_effect = ApiException(
                status=404
            );
            _as_any(
                mock_client
            ).CustomObjectsApi.return_value.delete_namespaced_custom_object.side_effect = ApiException(
                status=404
            );
            result = HPAAutoscaler().apply(spec);
            assert result == True;
        }
    }
}

test "hpa destroy collection also sweeps competing KEDA resources" {
    with unittest.mock.patch(
        "jaclang.scale.deploy.autoscale.hpa_autoscaler.AutoscalingV2Api"
    ) {
        with unittest.mock.patch(
            "jaclang.scale.deploy.autoscale.hpa_autoscaler.client"
        ) as mock_client {
            _as_any(
                mock_client
            ).CustomObjectsApi.return_value.list_namespaced_custom_object.return_value = {
                "items": []
            };
            HPAAutoscaler().destroy_collection("default", "managed=jac-scale");
            assert _as_any(
                mock_client
            ).CustomObjectsApi.return_value.list_namespaced_custom_object.call_count
                == 2;
        }
    }
}

test "kubernetes_target falls back to in-cluster config only when no cluster is configured" {
    # A configured cluster that fails to load must raise, not deploy to the pod's
    # own cluster (#10776). Real client; the machine's kubeconfig is swapped for
    # one with only a prod context, and its in-cluster env is hidden.
    only_prod = os.path.join(tempfile.mkdtemp(), "config");
    with open(only_prod, "w") as f {
        f.write("contexts: [{name: prod}]\n");
    }
    # (kube_context, kubeconfig, the client's own error)
    rows: list[tuple[str, str, str]] = [
        ("", "", "Expected key current-context"),
        ("prod-eks", "", "Expected object with name prod-eks"),
        ("", "/nonexistent/kubeconfig", "No configuration found")
    ];
    for (kube_context, kubeconfig, client_error) in rows {
        target = DeploymentTargetFactory.create(
            "kubernetes",
            {"app_name": "a", "kube_context": kube_context, "kubeconfig": kubeconfig}
        );
        raised = "";
        with unittest.mock.patch(
            "kubernetes.config.kube_config.KUBE_CONFIG_DEFAULT_LOCATION", only_prod
        ), unittest.mock.patch.dict(os.environ, {"KUBERNETES_SERVICE_HOST": ""}) {
            del os.environ["KUBERNETES_SERVICE_HOST"];
            try {
                _as_any(target)._load_cluster_config();
            } except ConfigException as e {
                raised = str(e);
            }
        }
        # Configured: refused. Nothing set: tried in-cluster. Both name the client's error.
        expected = (
            "Could not load the configured"
                if (kube_context or kubeconfig)
                else "Error from in-cluster load"
        );
        for part in (expected, client_error, kube_context, kubeconfig) {
            assert part in raised , f"{kube_context!r} {kubeconfig!r}: {raised}";
        }
    }
}
