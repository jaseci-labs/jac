import os;
import tempfile;


def _builder(gateway: dict[str, any], project_dir: str) -> ManifestBuilder {
    return ManifestBuilder(
        k8s_config=KubernetesConfig(
            app_name="shop", namespace="shop-ns", bundle_storage_class="standard"
        ),
        project_dir=project_dir,
        fleet=fleet_of({}, root_app="shop"),
        gateway_config=gateway,
        client_entry="",
        dry_run=True
    );
}


def _bundle(gateway: dict[str, any]) -> dict[str, any] {
    with tempfile.TemporaryDirectory() as project {
        with open(os.path.join(project, "main.jac"), "w") as f {
            f.write("with entry {}\n");
        }
        return _builder(gateway, project).generate_manifests(
            AppConfig(code_folder=project, app_name="shop"), ""
        );
    }
}


test "a bundle built without an ingress block carries no ingress manifest" {
    bundle = _bundle({});
    assert bundle.get("ingress") is None;
}


test "a bundle built with an enabled ingress block carries its manifest, shaped by its configuration" {
    bundle = _bundle({"ingress": {"enabled": True, "host": "shop.example.com"}});
    ingress = bundle.get("ingress");
    assert ingress is not None;
    assert ingress["kind"] == "Ingress";

    host = "shop.example.com";
    nginx_tuning = {"nginx.ingress.kubernetes.io/proxy-body-size": "8m"};
    alb = {"alb.ingress.kubernetes.io/group.name": "shared-alb"};
    issuer = {"cert-manager.io/cluster-issuer": "letsencrypt-prod"};
    for (label, k8s, ingress_cfg, rule_host, ingress_class, annotations, tls) in [
        (
            "a gateway ingress with a host",
            KubernetesConfig(app_name="shop", namespace="shop-ns"),
            {"enabled": True, "host": host},
            host,
            None,
            None,
            None
        ),
        (
            "a gateway ingress with no host",
            KubernetesConfig(app_name="shop", namespace="shop-ns"),
            {"enabled": True},
            None,
            None,
            None,
            None
        ),
        (
            "a gateway ingress with a class and annotations",
            KubernetesConfig(app_name="shop", namespace="shop-ns"),
            {
                "enabled": True,
                "ingress_class_name": "nginx",
                "annotations": nginx_tuning
            },
            None,
            "nginx",
            nginx_tuning,
            None
        ),
        (
            "a shared ingress on an ALB",
            KubernetesConfig(
                app_name="shop",
                namespace="shop-ns",
                shared_ingress=True,
                shared_ingress_class="alb",
                shared_ingress_annotations=alb,
                domain=host
            ),
            {},
            host,
            "alb",
            alb,
            None
        ),
        (
            "a shared ingress with a cert-manager issuer",
            KubernetesConfig(
                app_name="shop",
                namespace="shop-ns",
                shared_ingress=True,
                shared_ingress_tls=True,
                shared_ingress_annotations=issuer,
                domain=host
            ),
            {},
            host,
            "nginx",
            issuer,
            [{"hosts": [host], "secretName": "gateway-tls"}]
        ),
        (
            "a shared ingress with TLS but no issuer",
            KubernetesConfig(
                app_name="shop",
                namespace="shop-ns",
                shared_ingress=True,
                shared_ingress_tls=True,
                domain=host
            ),
            {},
            host,
            "nginx",
            None,
            None
        )
    ] {
        manifest: any = ManifestBuilder(k8s_config=k8s)._build_ingress_manifest(
            ingress_cfg
        );
        spec: any = manifest["spec"];
        assert [rule.get("host") for rule in spec["rules"]] == [rule_host] , label;
        assert spec["rules"][0]["http"]["paths"][0]["backend"]["service"]
            == {"name": "gateway-service", "port": {"number": 8000}} , label;
        assert spec.get("ingressClassName") == ingress_class , label;
        assert manifest["metadata"].get("annotations") == annotations , label;
        if tls is None {
            assert "tls" not in spec , label;
        } else {
            assert spec["tls"] == tls , label;
        }
        assert manifest["metadata"]["labels"]["jac-scale.role"] == "gateway" , label;
    }

    no_domain = KubernetesConfig(
        app_name="shop", namespace="shop-ns", shared_ingress=True
    );
    assert ManifestBuilder(k8s_config=no_domain)._build_ingress_manifest({}) is None;
}


test "the port-forward hint names the deployed namespace and container port" {
    target = KubernetesTarget(
        config=KubernetesConfig(
            app_name="shop", namespace="shop-ns", container_port=8000
        ),
        dry_run=True
    );
    hint = target.port_forward_hint();
    assert "kubectl -n shop-ns port-forward svc/gateway-service 8080:8000" in hint;
    assert "http://localhost:8080" in hint;
    assert "No ingress is configured" in hint;
}


test "the hint follows the configured container port" {
    target = KubernetesTarget(
        config=KubernetesConfig(
            app_name="shop", namespace="shop-ns", container_port=9000
        ),
        dry_run=True
    );
    assert "8080:9000" in target.port_forward_hint();
}
