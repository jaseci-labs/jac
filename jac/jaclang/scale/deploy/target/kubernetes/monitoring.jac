import re;
import hashlib;

glob KUBE_STATE_METRICS_RESOURCES: dict[str, list[str]] = {
         '': [
             'nodes',
             'pods',
             'services',
             'resourcequotas',
             'replicationcontrollers',
             'limitranges',
             'persistentvolumeclaims',
             'persistentvolumes',
             'namespaces',
             'endpoints'
         ],
         'apps': ['statefulsets', 'daemonsets', 'deployments', 'replicasets'],
         'batch': ['cronjobs', 'jobs'],
         'autoscaling': ['horizontalpodautoscalers'],
         'policy': ['poddisruptionbudgets'],
         'storage.k8s.io': ['storageclasses', 'volumeattachments']
     };

obj MonitoringDeployer {
    has k8s_config: KubernetesConfig,
        logger: (Logger | None) = None;

    def ensure_service(core_v1: any, name: str, namespace: str, body: dict[str, any]);
    def _scrape_config(app_name: str, namespace: str) -> str;
    def _prometheus_deployment(
        app_name: str, namespace: str, volume_size: str = ''
    ) -> dict[str, any];

    def _deploy_prometheus(app_name: str, namespace: str, apps_v1: any, core_v1: any);
    def _kube_state_metrics_rbac(app_name: str, namespace: str) -> dict[str, any];
    def _deploy_kube_state_metrics(
        app_name: str, namespace: str, apps_v1: any, core_v1: any
    );

    def _deploy_node_exporter(
        app_name: str, namespace: str, apps_v1: any, core_v1: any
    );

    def _app_dashboard_json -> str;
    def _deploy_grafana(app_name: str, namespace: str, apps_v1: any, core_v1: any);
    def _tempo_config -> str;
    def _tempo_deployment(
        app_name: str, namespace: str, secret_version: str = ''
    ) -> dict[str, any];

    def _deploy_tempo(app_name: str, namespace: str, apps_v1: any, core_v1: any);
    def _loki_config -> str;
    def _loki_deployment(app_name: str, namespace: str) -> dict[str, any];
    def _deploy_loki(app_name: str, namespace: str, apps_v1: any, core_v1: any);
    def _alloy_config(app_name: str, namespace: str) -> str;
    def _deploy_alloy(app_name: str, namespace: str, apps_v1: any, core_v1: any);
    def deploy(app_name: str, namespace: str, apps_v1: any, core_v1: any);
    def destroy(app_name: str, namespace: str, apps_v1: any, core_v1: any);
    def _data_parts -> list[str];
    def _storage_problems -> list[str];
    def _storage_class_problem(classes: dict[str, bool]) -> str;
    def _claims_to_make(app_name: str, existing: set[str]) -> list[str];
    def _storage_unchecked(reason: any) -> None;
    def _existing_data_claims(
        core_v1: any, app_name: str, namespace: str
    ) -> (set[str] | None);

    def _storage_classes(storage_v1: any) -> (dict[str, bool] | None);
    def _cluster_storage_problem(
        app_name: str, namespace: str, core_v1: any, storage_v1: any
    ) -> str;

    def _claim_size(
        capacity: (str | None), requested: (str | None), asked: str
    ) -> str;

    def _object_store_written -> dict[str, str];
    def _object_store -> dict[str, str];
    def _warn_object_store_unused -> None;
    def _object_store_problems -> list[str];
    def _object_store_secret_problem(namespace: str, core_v1: any) -> str;
    def _object_store_secret_version(namespace: str, core_v1: any) -> str;
    def _object_store_secret_unread(name: str, reason: any, what: str) -> None;
    def _requests(part: str) -> dict[str, str];
    def _request_problems -> list[str];
    def _apply_requests(deployment: dict[str, any], part: str) -> dict[str, any];
    def _apply_storage(deployment: dict[str, any], volume: str) -> dict[str, any];
    def _data_pvc(app_name: str, namespace: str, component: str) -> dict[str, any];
    def _ensure_data_pvc(apps_v1: any, core_v1: any, manifest: dict[str, any]) -> str;
}
