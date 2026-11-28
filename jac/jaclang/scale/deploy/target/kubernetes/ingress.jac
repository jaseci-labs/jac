import time;
import subprocess;

obj IngressDeployer {
    has k8s_config: KubernetesConfig,
        logger: (Logger | None) = None,
        kubectl: KubectlCluster = KubectlCluster();

    def _resolve_ingress_class(app_name: str, namespace: str) -> str;
    def _domain_rules(http_block: dict[str, any], domain: str) -> list[dict[str, any]];

    def _install_cert_manager(
        app_name: str,
        namespace: str,
        cert_manager_email: str,
        core_v1: any,
        apps_v1: any,
        custom_api: any
    ) -> None;

    def enable_tls(
        app_name: str,
        namespace: str,
        networking_v1: any,
        custom_api: any,
        core_v1: any,
        apps_v1: any
    ) -> None;

    def destroy(
        app_name: str,
        namespace: str,
        apps_v1: any,
        core_v1: any,
        rbac_v1: any,
        networking_v1: any
    );
}
