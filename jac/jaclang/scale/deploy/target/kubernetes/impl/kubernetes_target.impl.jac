impl KubernetesTargetBase.postinit {
    self.k8s_config = self.config;
}

impl KubernetesTargetBase._emit(
    phase: str, status: str, message: str, step: str = "", detail: dict[str, any] = {}
) {
    self.events.emit(
        ProgressEvent(
            phase=phase, step=step, status=status, message=message, detail=detail
        )
    );
}

impl KubernetesTargetBase._owner_labels -> dict[str, str] {
    return {
        str(k): str(v)
        for (k, v) in dict[str, any](self.k8s_config.labels or {}).items()
    };
}

impl KubernetesTargetBase._load_cluster_config {
    kube_context: str = self.k8s_config.kube_context;
    kubeconfig: str = getattr(self.k8s_config, "kubeconfig", "");
    kubeconfig_error: (ConfigException | None) = None;
    try {
        k8s_cluster_config.load_kube_config(
            config_file=(kubeconfig or None), context=(kube_context or None)
        );
    } except ConfigException as e {
        if kube_context or kubeconfig {
            raise ConfigException(
                "Could not load the configured Kubernetes cluster "
                f"(kube_context={kube_context!r}, kubeconfig={kubeconfig!r}): {e}"
            ) from e;
        }
        kubeconfig_error = e;
    }
    if kubeconfig_error is None {
        self._kubectl = kubectl_cluster(kube_context, kubeconfig);
        return;
    }
    try {
        k8s_cluster_config.load_incluster_config();
        self._kubectl = in_cluster_kubectl();
    } except ConfigException as e {
        raise ConfigException(
            "Could not load Kubernetes config from either kubeconfig "
            "or in-cluster ServiceAccount.\n"
            "If you're deploying from a laptop:\n"
            "  - Start a local cluster:  minikube start\n"
            "  - Verify kubectl works:   kubectl get nodes\n"
            "  - For a remote cluster:   set KUBECONFIG or run "
            "`aws eks update-kubeconfig` / `gcloud container clusters get-credentials`\n"
            "If you're deploying from inside a pod, the pod needs a "
            "ServiceAccount with cluster API access (the default "
            "ServiceAccount usually does, but a restricted one may not).\n"
            f"Error from kubeconfig load: {kubeconfig_error}\n"
            f"Error from in-cluster load: {e}"
        );
    }
}

impl KubernetesTargetBase._get_database_init_containers(
    app_name: str
) -> list[dict[(str, any)]] {
    init_containers = [];
    wait_image = self.k8s_config.wait_image;

    if self.k8s_config.database_enabled() {
        pg_provider = KubernetesPostgresProvider(
            target=self, config=self.k8s_config.database_deploy_intent(app_name)
        );
        init_container = pg_provider.get_init_container(app_name, wait_image);
        if init_container {
            init_containers.append(init_container);
        }
    }

    return init_containers;
}

impl KubernetesTargetBase._deploy_databases(
    app_name: str, namespace: str, apps_v1: any, core_v1: any
) {
    if not self.k8s_config.database_enabled() {
        return;
    }
    pg_name = f"{app_name}-postgres";
    pg_service_name = f"{pg_name}-service";
    pg_provider = KubernetesPostgresProvider(
        target=self, config=self.k8s_config.database_deploy_intent(app_name)
    );
    pg_result = pg_provider.deploy({});
    if pg_result['mode'] == 'none' {
        return;
    }
    if pg_result['mode'] == 'external' {
        external_secret_name = f"{app_name}-external-db";
        create_k8s_secret(
            core_v1,
            namespace,
            external_secret_name,
            {'connection-string': pg_result['connection_string']}
        );
        self.env_list.append(
            {
                'name': DATABASE_URL_ENV,
                'valueFrom': {
                    'secretKeyRef': {
                        'name': external_secret_name,
                        'key': 'connection-string'
                    }
                }
            }
        );
        return;
    }
    self._apply_provider_service_account(
        pg_result['service_account'], namespace, core_v1
    );
    self.env_list.append(
        {
            'name': DATABASE_URL_ENV,
            'valueFrom': {
                'secretKeyRef': {
                    'name': pg_result['secret']['metadata']['name'],
                    'key': 'connection-string'
                }
            }
        }
    );
    try {
        core_v1.read_namespaced_secret(
            name=pg_result['secret']['metadata']['name'], namespace=namespace
        );
    } except ApiException as e {
        if e.status == 404 {
            core_v1.create_namespaced_secret(
                namespace=namespace, body=pg_result['secret']
            );
        } else {
            raise;
        }
    }
    try {
        apps_v1.read_namespaced_stateful_set(name=pg_name, namespace=namespace);
    } except ApiException as e {
        if (e.status == 404) {
            apps_v1.create_namespaced_stateful_set(
                namespace=namespace, body=pg_result['statefulset']
            );
        } else {
            raise;
        }
    }
    pg_pvc_name = f"{pg_name}-data-{pg_name}-0";
    resize_pvc_if_needed(
        core_v1,
        namespace,
        pg_pvc_name,
        str(
            get_scale_config().get_deploy_database_config().get('postgres_storage')
                or '2Gi'
        )
    );
    try {
        existing = core_v1.read_namespaced_service(
            name=pg_service_name, namespace=namespace
        );

        if existing.spec.cluster_ip == 'None' {
            core_v1.delete_namespaced_service(
                name=pg_service_name, namespace=namespace
            );
            core_v1.create_namespaced_service(
                namespace=namespace, body=pg_result['service']
            );
            if self.logger {
                self.logger.info(
                    f"Recreated '{pg_service_name}' as a ClusterIP Service"
                );
            }
        }
    } except ApiException as e {
        if (e.status == 404) {
            core_v1.create_namespaced_service(
                namespace=namespace, body=pg_result['service']
            );
        } else {
            raise;
        }
    }
}

impl KubernetesTargetBase._apply_provider_service_account(
    sa_spec: dict[str, any], namespace: str, core_v1: any
) {
    sa_spec['metadata']['namespace'] = namespace;
    sa_name = sa_spec['metadata']['name'];
    try {
        core_v1.read_namespaced_service_account(name=sa_name, namespace=namespace);
    } except ApiException as e {
        if e.status == 404 {
            core_v1.create_namespaced_service_account(
                namespace=namespace, body=sa_spec
            );
            if self.logger {
                self.logger.info(
                    f"Created ServiceAccount '{sa_name}' in namespace '{namespace}'"
                );
            }
        } else {
            raise;
        }
    }
}

impl KubernetesTargetBase._assert_own_app(app_name: str) {
    mine = str(self.k8s_config.app_name or "");
    if app_name and mine and str(app_name) != mine {
        detail = f"configured for '{mine}', asked about '{app_name}'";
        raise ValueError(
            "This target cannot report on or change another app "
                + f"({detail}). Build a target for that app."
        );
    }
}

impl KubernetesTargetBase._fleet_deployments(
    apps_v1: any, namespace: str, app_name: str
) -> list[any] {
    legacy = f"managed=jac-scale,app={k8s_safe_name(app_name)},!jac-scale.role";
    deployments: list[any] = [];
    for selector in [FLEET_SELECTOR, legacy] {
        listed = apps_v1.list_namespaced_deployment(
            namespace=namespace, label_selector=selector
        );
        deployments.extend(listed.items);
    }
    return deployments;
}

impl KubernetesTargetBase._fleet_health(
    deployments: list[any], crashlooping_apps: set[str]
) -> (ResourceStatusInfo | None) {
    members = [
        assess_workload(
            d, crashlooping=(d.metadata.labels or {}).get("app") in crashlooping_apps
        ) for d in deployments
    ];
    if not members {
        return None;
    }
    worst = min(members, key=lambda (m) { _FLEET_SEVERITY.index(m.status); });
    return ResourceStatusInfo(
        status=worst.status,
        reason=worst.reason,
        message=worst.message,
        replicas=sum(m.replicas for m in members),
        current_replicas=sum(m.current_replicas for m in members),
        ready_replicas=sum(m.ready_replicas for m in members),
        available_replicas=sum(m.available_replicas for m in members),
        updated_replicas=sum(m.updated_replicas for m in members),
        replica_floor=sum(m.replica_floor for m in members)
    );
}

impl KubernetesTargetBase.get_status(app_name: str) -> ResourceStatusInfo {
    try {
        self._assert_own_app(app_name);
        self._load_cluster_config();
        fleet = self._fleet_deployments(
            client.AppsV1Api(), self.k8s_config.namespace, app_name
        );
        return self._fleet_health(fleet, set()) or assess_workload(None);
    } except Exception as e {
        if self.logger {
            self.logger.error(f"Failed to get status for '{app_name}': {e}");
        }
        return ResourceStatusInfo(status=ResourceStatus.UNKNOWN, message=str(e));
    }
}

impl KubernetesTargetBase.scale(app_name: str, replicas: int, service: str = "") {
    self._assert_own_app(app_name);
    if self.logger {
        self.logger.info(f"Scaling application '{app_name}' to {replicas} replicas");
    }

    try {
        member: str = k8s_safe_name(service or app_name);
        self._load_cluster_config();
        apps_v1 = client.AppsV1Api();
        namespace = self.k8s_config.namespace;

        fleet = self._fleet_deployments(apps_v1, namespace, app_name);
        labels: list[str] = [
            str((d.metadata.labels or {}).get("app", "")) for d in fleet
        ];
        matches: list[any] = [
            d
            for d in fleet
            if (d.metadata.labels or {}).get("app") == member
        ];
        if not matches {
            raise ValueError(
                f"'{app_name}' has no fleet member '{member}' in namespace "
                f"'{namespace}'; pass service as one of {sorted(labels)}"
            );
        }
        if len(matches) > 1 {
            names = sorted([str(d.metadata.name) for d in matches]);
            raise ValueError(
                f"'{member}' labels more than one Deployment in '{namespace}': "
                f"{names}. Another app may own one of them, so none was scaled"
            );
        }
        apps_v1.patch_namespaced_deployment(
            name=matches[0].metadata.name,
            namespace=namespace,
            body={"spec": {"replicas": replicas}}
        );

        if self.logger {
            self.logger.info(f"Successfully scaled '{member}' to {replicas} replicas");
        }
    } except Exception as e {
        if self.logger {
            self.logger.error(f"Failed to scale '{app_name}': {e}");
        }
        raise;
    }
}

impl KubernetesTargetBase._get_lb_endpoint(app_name: str) -> (str | None) {
    try {
        self._load_cluster_config();
        namespace = self.k8s_config.namespace;

        if self.k8s_config.shared_ingress {
            networking_v1 = client.NetworkingV1Api();
            ingress = networking_v1.read_namespaced_ingress(
                name=f"{app_name}-ingress", namespace=namespace
            );
            ing_lb = ingress.status.load_balancer.ingress;
            if ing_lb and len(ing_lb) > 0 {
                return ing_lb[0].hostname or ing_lb[0].ip;
            }
            return None;
        }
        core_v1 = client.CoreV1Api();
        ingress_svc_name = f"{app_name}-ingress-nginx-service";
        svc = core_v1.read_namespaced_service(
            name=ingress_svc_name, namespace=namespace
        );
        lb_ingress = svc.status.load_balancer.ingress;
        if lb_ingress and len(lb_ingress) > 0 {
            return lb_ingress[0].hostname or lb_ingress[0].ip;
        }
    } except Exception as e {
        if self.logger {
            self.logger.debug(
                f"Could not get LoadBalancer endpoint for '{app_name}': {e}"
            );
        }
    }
    return None;
}

impl KubernetesTargetBase.port_forward_hint -> str {
    namespace = self.k8s_config.namespace;
    target_port = self.k8s_config.container_port;
    local_port = 8080;
    return (
        "No ingress is configured, so the gateway has no address outside "
        "the cluster. Reach it with:\n"
        f"  kubectl -n {namespace} port-forward svc/gateway-service "
        f"{local_port}:{target_port}\n"
        f"then open http://localhost:{local_port}"
    );
}

impl KubernetesTargetBase.get_service_url(app_name: str) -> (str | None) {
    try {
        self._load_cluster_config();
        namespace = self.k8s_config.namespace;

        if self.k8s_config.domain {
            if self.k8s_config.shared_ingress_tls {
                return f"https://{self.k8s_config.domain}";
            }
            try {
                networking_v1 = client.NetworkingV1Api();
                ingress = networking_v1.read_namespaced_ingress(
                    name=f"{app_name}-ingress", namespace=namespace
                );
                if ingress.spec.tls {
                    return f"https://{self.k8s_config.domain}";
                }
            } except Exception as e {
                if self.logger {
                    self.logger.debug(f"Could not read ingress TLS status: {e}");
                }
            }
            return f"http://{self.k8s_config.domain}";
        }

        provider = get_cluster_provider();
        lb_endpoint = self._get_lb_endpoint(app_name)
            if provider.needs_nlb_wait()
            else None;
        url = provider.service_url(lb_endpoint, self.k8s_config.ingress_node_port);
        if url {
            return url;
        }
    } except Exception as e {
        if self.logger {
            self.logger.debug(f"Could not get service URL for '{app_name}': {e}");
        }
    }
    return None;
}

impl KubernetesTargetBase.enable_tls(app_name: str) {
    if self.logger {
        self.logger.info(f"Enabling TLS for '{app_name}'...");
    }
    try {
        self._load_cluster_config();
        namespace = self.k8s_config.namespace;
        networking_v1 = client.NetworkingV1Api();
        custom_api = client.CustomObjectsApi();
        core_v1 = client.CoreV1Api();
        apps_v1 = client.AppsV1Api();

        ingress_deployer = IngressDeployer(
            self.k8s_config, self.logger, kubectl=self._kubectl
        );
        ingress_deployer.enable_tls(
            app_name, namespace, networking_v1, custom_api, core_v1, apps_v1
        );

        domain = self.k8s_config.domain;
        if not domain {
            try {
                ingress = networking_v1.read_namespaced_ingress(
                    name=f"{app_name}-ingress", namespace=namespace
                );
                ann: dict[str, str] = ingress.metadata.annotations or {};
                domain = ann.get('jac-scale/domain', '');
            } except Exception as e {
                if self.logger {
                    self.logger.debug(f"Could not read ingress annotations: {e}");
                }
            }
        }

        if domain {
            try {
                grafana_name = f"{app_name}-grafana";
                apps_v1.patch_namespaced_deployment(
                    name=grafana_name,
                    namespace=namespace,
                    body={
                        'spec': {
                            'template': {
                                'spec': {
                                    'containers': [
                                        {
                                            'name': 'grafana',
                                            'env': [
                                                {
                                                    'name': 'GF_SERVER_ROOT_URL',
                                                    'value': f"https://{domain}/grafana"
                                                }
                                            ]
                                        }
                                    ]
                                }
                            }
                        }
                    }
                );
                if self.logger {
                    self.logger.info(
                        f"Updated Grafana GF_SERVER_ROOT_URL to https://{domain}/grafana"
                    );
                }
            } except Exception as e {
                if self.logger {
                    self.logger.debug(f"Could not update Grafana deployment: {e}");
                }
            }
        }

        if domain and self.logger {
            self.logger.info(f"\nTLS enabled. App is now live at:");
            self.logger.info(f"  App URL:        https://{domain}");
            self.logger.info(f"  Grafana:        https://{domain}/grafana");
            self.logger.info(
                f"\nCertificate renewal is automatic (cert-manager renews ~30 days before expiry).\n"
            );
        }
        if self.logger {
            self.logger.info(f"TLS successfully enabled for '{app_name}'");
        }
    } except Exception as e {
        if self.logger {
            self.logger.error(f"Failed to enable TLS for '{app_name}': {e}");
        }
        raise;
    }
}

impl KubernetesTargetBase.get_full_status(app_name: str) -> dict[str, any] {
    try {
        self._assert_own_app(app_name);
        self._load_cluster_config();
        apps_v1 = client.AppsV1Api();
        core_v1 = client.CoreV1Api();
    } except Exception as e {
        return {
            'app_name': app_name,
            'namespace': self.k8s_config.namespace,
            'error': str(e),
            'components': [],
            'urls': {}
        };
    }

    namespace = self.k8s_config.namespace;
    components = [];
    urls = {};
    warnings: list[str] = [];

    dep_map = {};
    try {
        dep_items: list[any] = apps_v1.list_namespaced_deployment(
            namespace=namespace
        ).items;
        for d in dep_items {
            dep_map[d.metadata.name] = d;
        }
    } except Exception as e {
        if self.logger {
            self.logger.warning(f"Failed to list Deployments in '{namespace}': {e}");
        }
    }

    fleet: list[any] = [];
    try {
        fleet = self._fleet_deployments(apps_v1, namespace, app_name);
    } except Exception as e {
        if self.logger {
            self.logger.warning(f"Failed to list the fleet in '{namespace}': {e}");
        }
    }

    sts_map = {};
    try {
        sts_items: list[any] = apps_v1.list_namespaced_stateful_set(
            namespace=namespace
        ).items;
        for s in sts_items {
            sts_map[s.metadata.name] = s;
        }
    } except Exception as e {
        if self.logger {
            self.logger.warning(f"Failed to list StatefulSets in '{namespace}': {e}");
        }
    }

    restarting_apps = {};
    try {
        pod_items: list[any] = core_v1.list_namespaced_pod(namespace=namespace).items;
        for pod in pod_items {
            pod_labels: (dict[str, str] | None) = pod.metadata.labels;
            if pod_labels and 'app' in pod_labels {
                pod_app = pod_labels['app'];
                if pod.status
                    and not pod.metadata.deletion_timestamp
                    and pod.status.phase not in ("Failed", "Succeeded") {
                    statuses: list[any] = list(pod.status.init_container_statuses or [])
                        + list(pod.status.container_statuses or []);
                    for cs in statuses {
                        if container_crashlooping(cs) {
                            restarting_apps[pod_app] = True;
                        }
                    }
                }
            }
        }
    } except Exception as e {
        if self.logger {
            self.logger.warning(f"Failed to list Pods in '{namespace}': {e}");
        }
    }

    app_health = self._fleet_health(fleet, set(restarting_apps));
    components.append(
        {
            'name': 'Jaseci App',
            'status': app_health.status.value if app_health else 'not_deployed',
            'ready': app_health.ready_replicas if app_health else 0,
            'total': app_health.replicas if app_health else 0
        }
    );

    component_defs: list[dict[str, any]] = [
        {'k8s_name': app_name + d[0], 'display': d[1], 'is_sts': d[2]}
        for d in COMPANION_DEFS
    ];

    grafana_running = False;
    for cdef in component_defs {
        k8s_name = cdef['k8s_name'];
        display_name = cdef['display'];
        if cdef['is_sts'] {
            resource_map = sts_map;
        } else {
            resource_map = dep_map;
        }
        if k8s_name in resource_map {
            health = assess_workload(
                resource_map[k8s_name], crashlooping=k8s_name in restarting_apps
            );
            component = {
                'name': display_name,
                'status': health.status.value,
                'ready': health.ready_replicas,
                'total': health.replicas
            };
            disk = self._database_disk(app_name, namespace)
                if display_name == 'PostgreSQL'
                else None;
            if disk is not None {
                component['disk'] = disk;
                if disk['percent'] >= DB_DISK_WARN_PERCENT {
                    warnings.append(
                        f"The database volume is {disk['percent']}% full. Raise "
                        "[scale.database] postgres_storage and redeploy before "
                        "writes fail."
                    );
                }
            }
            components.append(component);
            if display_name == 'Grafana' {
                grafana_running = True;
            }
        } else {
            components.append(
                {'name': display_name, 'status': 'not_deployed', 'ready': 0, 'total': 0}
            );
        }
    }

    app_url = None;
    try {
        app_url = self.get_service_url(app_name);
        if app_url {
            urls['app'] = app_url;
        }
    } except Exception as e {
        if self.logger {
            self.logger.warning(f"Failed to resolve service URL for '{app_name}': {e}");
        }
    }

    base_url = app_url or '';

    if grafana_running {
        urls['grafana'] = f"{base_url}/grafana";
    }

    return {
        'app_name': app_name,
        'namespace': namespace,
        'components': components,
        'urls': urls,
        'warnings': warnings
    };
}

impl KubernetesTargetBase._database_disk(
    app_name: str, namespace: str
) -> (dict[str, any] | None) {
    pg_name = f"{app_name}-postgres";
    try {
        core_v1 = client.CoreV1Api();
        pvc = core_v1.read_namespaced_persistent_volume_claim(
            name=f"{pg_name}-data-{pg_name}-0",
            namespace=namespace,
            _request_timeout=DB_DISK_TIMEOUT_S
        );
        size = (pvc.status.capacity or {}).get('storage')
            or pvc.spec.resources.requests['storage'];
        total = parse_storage_quantity(str(size));
        out = stream(
            core_v1.connect_get_namespaced_pod_exec,
            f"{pg_name}-0",
            namespace,
            container='postgres',
            command=['du', '-sk', DB_DATA_PATH],
            stderr=False,
            stdin=False,
            stdout=True,
            tty=False,
            _request_timeout=DB_DISK_TIMEOUT_S
        );
        used = int(str(out).split()[0]) * 1024;
        return {'used': used, 'total': total, 'percent': round(100 * used / total, 1)};
    } except Exception as e {
        if self.logger {
            self.logger.warning(f"Could not read the database disk usage: {e}");
        }
        return None;
    }
}
