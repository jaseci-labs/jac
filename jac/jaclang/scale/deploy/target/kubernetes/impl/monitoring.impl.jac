impl MonitoringDeployer.ensure_service(
    core_v1: any, name: str, namespace: str, body: dict[str, any]
) {
    try {
        core_v1.read_namespaced_service(name=name, namespace=namespace);
    } except ApiException as e {
        if e.status == 404 {
            core_v1.create_namespaced_service(namespace=namespace, body=body);
        } else {
            raise;
        }
    }
}

impl MonitoringDeployer._scrape_config(app_name: str, namespace: str) -> str {
    ksm_name = f"{app_name}-kube-state-metrics";
    ne_name = f"{app_name}-node-exporter";
    scrape_config = (
        "global:\n"
        "  scrape_interval: 15s\n"
        "  evaluation_interval: 15s\n"
        "scrape_configs:\n"
        f"  - job_name: '{app_name}'\n"
        "    kubernetes_sd_configs:\n"
        "      - role: pod\n"
        "        namespaces:\n"
        f"          names: ['{namespace}']\n"
        "        selectors:\n"
        "          - role: pod\n"
        f"            label: '{FLEET_SELECTOR}'\n"
        "    metrics_path: '/metrics'\n"
        "    basic_auth:\n"
        f"      username: '{self.k8s_config.admin_username}'\n"
        "      password_file: /etc/prometheus/scrape-secret/password\n"
        "    relabel_configs:\n"
        "      - source_labels: [__meta_kubernetes_pod_container_port_number]\n"
        f"        regex: '{self.k8s_config.container_port}'\n"
        "        action: keep\n"
        "      - source_labels: [__meta_kubernetes_pod_label_jac_scale_role]\n"
        "        target_label: role\n"
        "      - source_labels: [__meta_kubernetes_pod_label_jac_scale_role]\n"
        "        regex: microservice\n"
        "        target_label: __metrics_path__\n"
        f"        replacement: '{self.k8s_config.metrics_endpoint}'\n"
        "      - source_labels: [__meta_kubernetes_pod_label_app]\n"
        "        target_label: app\n"
        "      - source_labels: [__meta_kubernetes_pod_name]\n"
        "        target_label: pod\n"
    );
    if self.k8s_config.k8s_metrics_enabled {
        scrape_config = scrape_config
            + (
                f"  - job_name: 'kube-state-metrics'\n"
                "    static_configs:\n"
                f"      - targets: ['{ksm_name}-service:8080']\n"
                "    metrics_path: '/metrics'\n"
                f"  - job_name: 'node-exporter'\n"
                "    static_configs:\n"
                f"      - targets: ['{ne_name}-service:9100']\n"
                "    metrics_path: '/metrics'\n"
            );

        scrape_config = scrape_config
            + (
                "  - job_name: 'kubernetes-cadvisor'\n"
                "    scheme: https\n"
                "    tls_config:\n"
                "      insecure_skip_verify: true\n"
                "    authorization:\n"
                "      credentials_file: /var/run/secrets/kubernetes.io/serviceaccount/token\n"
                "    kubernetes_sd_configs:\n"
                "      - role: node\n"
                "    relabel_configs:\n"
                "      - action: labelmap\n"
                "        regex: __meta_kubernetes_node_label_(.+)\n"
                "      - target_label: __address__\n"
                "        replacement: kubernetes.default.svc:443\n"
                "      - source_labels: [__meta_kubernetes_node_name]\n"
                "        regex: (.+)\n"
                "        target_label: __metrics_path__\n"
                "        replacement: /api/v1/nodes/${1}/proxy/metrics/cadvisor\n"
            );
    }
    return scrape_config;
}

impl MonitoringDeployer._prometheus_deployment(
    app_name: str, namespace: str, volume_size: str = ''
) -> dict[str, any] {
    prometheus_name = f"{app_name}-prometheus";
    prometheus_sa_name = f"{prometheus_name}-sa";
    scrape_secret_name = f"{prometheus_name}-scrape-secret";
    config_hash = hashlib.md5(
        self._scrape_config(app_name, namespace).encode()
    ).hexdigest()[:12];
    deployment: dict[str, any] = {
        'apiVersion': 'apps/v1',
        'kind': 'Deployment',
        'metadata': {
            'name': prometheus_name,
            'namespace': namespace,
            'labels': {'app': prometheus_name, 'managed': 'jac-scale'}
        },
        'spec': {
            'replicas': 1,
            'selector': {'matchLabels': {'app': prometheus_name}},
            'template': {
                'metadata': {
                    'labels': {'app': prometheus_name},
                    'annotations': {'checksum/config': config_hash}
                },
                'spec': {
                    'automountServiceAccountToken': True,
                    'serviceAccountName': prometheus_sa_name,
                    'securityContext': {'seccompProfile': {'type': 'RuntimeDefault'}},
                    'containers': [
                        {
                            'name': 'prometheus',
                            'image': 'prom/prometheus:v3.14.0',
                            'securityContext': {
                                'runAsNonRoot': True,
                                'runAsUser': 65534,
                                'readOnlyRootFilesystem': True,
                                'allowPrivilegeEscalation': False,
                                'capabilities': {'drop': ['ALL']}
                            },
                            'args': [
                                '--config.file=/etc/prometheus/prometheus.yml',
                                '--storage.tsdb.path=/prometheus',
                                '--web.console.libraries=/usr/share/prometheus/console_libraries',
                                '--web.console.templates=/usr/share/prometheus/consoles',
                                '--web.enable-lifecycle'
                            ],
                            'ports': [{'containerPort': 9090}],
                            'volumeMounts': [
                                {
                                    'name': 'prometheus-config-vol',
                                    'mountPath': '/etc/prometheus'
                                },
                                {
                                    'name': 'prometheus-scrape-secret',
                                    'mountPath': '/etc/prometheus/scrape-secret',
                                    'readOnly': True
                                },
                                {'name': 'prometheus-data', 'mountPath': '/prometheus'},
                                {'name': 'tmp', 'mountPath': '/tmp'}
                            ]
                        }
                    ],
                    'volumes': [
                        {
                            'name': 'prometheus-config-vol',
                            'configMap': {'name': f"{prometheus_name}-config"}
                        },
                        {
                            'name': 'prometheus-scrape-secret',
                            'secret': {'secretName': scrape_secret_name}
                        },
                        {'name': 'prometheus-data', 'emptyDir': {}},
                        {'name': 'tmp', 'emptyDir': {}}
                    ]
                }
            }
        }
    };
    if self.k8s_config.monitoring_storage_enabled {
        cap: int = (
            parse_storage_quantity(volume_size or self.k8s_config.prometheus_storage)
                * 4
            // 5
        )
            // (1024 ** 2);
        deployment['spec']['template']['spec']['containers'][0]['args'] += [
            '--storage.tsdb.retention.time=15d',
            f"--storage.tsdb.retention.size={cap}MB"
        ];
    }
    return self._apply_requests(
        self._apply_storage(deployment, 'prometheus-data'), 'prometheus'
    );
}

impl MonitoringDeployer._deploy_prometheus(
    app_name: str, namespace: str, apps_v1: any, core_v1: any
) {
    prometheus_name = f"{app_name}-prometheus";
    scrape_config = self._scrape_config(app_name, namespace);

    prometheus_configmap = {
        'apiVersion': 'v1',
        'kind': 'ConfigMap',
        'metadata': {
            'name': f"{prometheus_name}-config",
            'namespace': namespace,
            'labels': {'app': prometheus_name, 'managed': 'jac-scale'}
        },
        'data': {'prometheus.yml': scrape_config}
    };
    try {
        core_v1.read_namespaced_config_map(
            name=f"{prometheus_name}-config", namespace=namespace
        );
        core_v1.replace_namespaced_config_map(
            name=f"{prometheus_name}-config",
            namespace=namespace,
            body=prometheus_configmap
        );
    } except ApiException as e {
        if e.status == 404 {
            core_v1.create_namespaced_config_map(
                namespace=namespace, body=prometheus_configmap
            );
        } else {
            raise;
        }
    }

    scrape_secret_name = f"{prometheus_name}-scrape-secret";
    scrape_secret = {
        'apiVersion': 'v1',
        'kind': 'Secret',
        'metadata': {
            'name': scrape_secret_name,
            'namespace': namespace,
            'labels': {'app': prometheus_name, 'managed': 'jac-scale'}
        },
        'type': 'Opaque',
        'stringData': {'password': self.k8s_config.prometheus_admin_password}
    };
    try {
        core_v1.read_namespaced_secret(name=scrape_secret_name, namespace=namespace);
        core_v1.replace_namespaced_secret(
            name=scrape_secret_name, namespace=namespace, body=scrape_secret
        );
    } except ApiException as e {
        if e.status == 404 {
            core_v1.create_namespaced_secret(namespace=namespace, body=scrape_secret);
        } else {
            raise;
        }
    }

    prometheus_sa_name = f"{prometheus_name}-sa";

    prometheus_sa = {
        'apiVersion': 'v1',
        'kind': 'ServiceAccount',
        'metadata': {
            'name': prometheus_sa_name,
            'namespace': namespace,
            'labels': {'app': prometheus_name, 'managed': 'jac-scale'}
        },
        'automountServiceAccountToken': True
    };
    try {
        core_v1.read_namespaced_service_account(
            name=prometheus_sa_name, namespace=namespace
        );
    } except ApiException as e {
        if e.status == 404 {
            core_v1.create_namespaced_service_account(
                namespace=namespace, body=prometheus_sa
            );
        } else {
            raise;
        }
    }

    prometheus_cluster_role_name = f"{namespace}-{prometheus_name}";
    prometheus_rbac_v1 = client.RbacAuthorizationV1Api();
    prometheus_cluster_role = {
        'apiVersion': 'rbac.authorization.k8s.io/v1',
        'kind': 'ClusterRole',
        'metadata': {
            'name': prometheus_cluster_role_name,
            'labels': {'app': prometheus_name, 'managed': 'jac-scale'}
        },
        'rules': [
            {
                'apiGroups': [''],
                'resources': [
                    'nodes',
                    'nodes/proxy',
                    'nodes/metrics',
                    'services',
                    'endpoints',
                    'pods'
                ],
                'verbs': ['get', 'list', 'watch']
            },
            {'nonResourceURLs': ['/metrics', '/metrics/cadvisor'], 'verbs': ['get']}
        ]
    };
    try {
        prometheus_rbac_v1.read_cluster_role(name=prometheus_cluster_role_name);
        prometheus_rbac_v1.replace_cluster_role(
            name=prometheus_cluster_role_name, body=prometheus_cluster_role
        );
    } except ApiException as e {
        if e.status == 404 {
            prometheus_rbac_v1.create_cluster_role(body=prometheus_cluster_role);
        } else {
            raise;
        }
    }
    prometheus_crb = {
        'apiVersion': 'rbac.authorization.k8s.io/v1',
        'kind': 'ClusterRoleBinding',
        'metadata': {
            'name': prometheus_cluster_role_name,
            'labels': {'app': prometheus_name, 'managed': 'jac-scale'}
        },
        'roleRef': {
            'apiGroup': 'rbac.authorization.k8s.io',
            'kind': 'ClusterRole',
            'name': prometheus_cluster_role_name
        },
        'subjects': [
            {
                'kind': 'ServiceAccount',
                'name': prometheus_sa_name,
                'namespace': namespace
            }
        ]
    };
    try {
        prometheus_rbac_v1.read_cluster_role_binding(name=prometheus_cluster_role_name);
        prometheus_rbac_v1.replace_cluster_role_binding(
            name=prometheus_cluster_role_name, body=prometheus_crb
        );
    } except ApiException as e {
        if e.status == 404 {
            prometheus_rbac_v1.create_cluster_role_binding(body=prometheus_crb);
        } else {
            raise;
        }
    }

    volume_size: str = '';
    if self.k8s_config.monitoring_storage_enabled {
        volume_size = self._ensure_data_pvc(
            apps_v1, core_v1, self._data_pvc(app_name, namespace, 'prometheus')
        );
    }
    prometheus_deployment = self._prometheus_deployment(
        app_name, namespace, volume_size
    );

    try {
        apps_v1.patch_namespaced_deployment(
            name=prometheus_name, namespace=namespace, body=prometheus_deployment
        );
    } except ApiException as e {
        if e.status == 404 {
            apps_v1.create_namespaced_deployment(
                namespace=namespace, body=prometheus_deployment
            );
        } else {
            raise;
        }
    }

    prometheus_service = {
        'apiVersion': 'v1',
        'kind': 'Service',
        'metadata': {
            'name': f"{prometheus_name}-service",
            'namespace': namespace,
            'labels': {'app': prometheus_name, 'managed': 'jac-scale'}
        },
        'spec': {
            'type': 'ClusterIP',
            'selector': {'app': prometheus_name},
            'ports': [{'protocol': 'TCP', 'port': 9090, 'targetPort': 9090}]
        }
    };
    self.ensure_service(
        core_v1, f"{prometheus_name}-service", namespace, prometheus_service
    );

    if self.logger {
        self.logger.info(f"Prometheus deployed for '{app_name}'");
    }
}

impl MonitoringDeployer._kube_state_metrics_rbac(
    app_name: str, namespace: str
) -> dict[str, any] {
    ksm_name = f"{app_name}-kube-state-metrics";
    role_name = f"{namespace}-{ksm_name}";
    rules: list[dict[str, any]] = [];
    watched: list[str] = [];
    for (group, resources) in KUBE_STATE_METRICS_RESOURCES.items() {
        rules.append(
            {
                'apiGroups': [group],
                'resources': list(resources),
                'verbs': ['list', 'watch']
            }
        );
        watched.extend(resources);
    }
    return {
        'cluster_role': {
            'apiVersion': 'rbac.authorization.k8s.io/v1',
            'kind': 'ClusterRole',
            'metadata': {
                'name': role_name,
                'labels': {'app': ksm_name, 'managed': 'jac-scale'}
            },
            'rules': rules
        },
        'cluster_role_binding': {
            'apiVersion': 'rbac.authorization.k8s.io/v1',
            'kind': 'ClusterRoleBinding',
            'metadata': {
                'name': role_name,
                'labels': {'app': ksm_name, 'managed': 'jac-scale'}
            },
            'roleRef': {
                'apiGroup': 'rbac.authorization.k8s.io',
                'kind': 'ClusterRole',
                'name': role_name
            },
            'subjects': [
                {
                    'kind': 'ServiceAccount',
                    'name': f"{ksm_name}-sa",
                    'namespace': namespace
                }
            ]
        },
        'args': [f"--resources={','.join(watched)}"]
    };
}

impl MonitoringDeployer._deploy_kube_state_metrics(
    app_name: str, namespace: str, apps_v1: any, core_v1: any
) {
    ksm_name = f"{app_name}-kube-state-metrics";
    ksm_sa_name = f"{ksm_name}-sa";

    rbac = self._kube_state_metrics_rbac(app_name, namespace);
    rbac_v1 = client.RbacAuthorizationV1Api();

    sa_body = {
        'apiVersion': 'v1',
        'kind': 'ServiceAccount',
        'metadata': {
            'name': ksm_sa_name,
            'namespace': namespace,
            'labels': {'app': ksm_name, 'managed': 'jac-scale'}
        }
    };
    try {
        core_v1.read_namespaced_service_account(name=ksm_sa_name, namespace=namespace);
    } except ApiException as e {
        if e.status == 404 {
            core_v1.create_namespaced_service_account(
                namespace=namespace, body=sa_body
            );
        } else {
            raise;
        }
    }

    cluster_role_body = rbac['cluster_role'];
    try {
        rbac_v1.read_cluster_role(name=cluster_role_body['metadata']['name']);
    } except ApiException as e {
        if e.status == 404 {
            rbac_v1.create_cluster_role(body=cluster_role_body);
        } else {
            raise;
        }
    }

    crb_body = rbac['cluster_role_binding'];
    try {
        rbac_v1.read_cluster_role_binding(name=crb_body['metadata']['name']);
    } except ApiException as e {
        if e.status == 404 {
            rbac_v1.create_cluster_role_binding(body=crb_body);
        } else {
            raise;
        }
    }

    ksm_deployment = {
        'apiVersion': 'apps/v1',
        'kind': 'Deployment',
        'metadata': {
            'name': ksm_name,
            'namespace': namespace,
            'labels': {'app': ksm_name, 'managed': 'jac-scale'}
        },
        'spec': {
            'replicas': 1,
            'selector': {'matchLabels': {'app': ksm_name}},
            'template': {
                'metadata': {'labels': {'app': ksm_name, 'managed': 'jac-scale'}},
                'spec': {
                    'automountServiceAccountToken': True,
                    'serviceAccountName': ksm_sa_name,
                    'securityContext': {'seccompProfile': {'type': 'RuntimeDefault'}},
                    'containers': [
                        {
                            'name': 'kube-state-metrics',
                            'image': 'registry.k8s.io/kube-state-metrics/kube-state-metrics:v2.10.1',
                            'args': rbac['args'],
                            'securityContext': {
                                'runAsNonRoot': True,
                                'runAsUser': 65534,
                                'readOnlyRootFilesystem': True,
                                'allowPrivilegeEscalation': False,
                                'capabilities': {'drop': ['ALL']}
                            },
                            'ports': [
                                {'containerPort': 8080, 'name': 'http-metrics'},
                                {'containerPort': 8081, 'name': 'telemetry'}
                            ],
                            'readinessProbe': {
                                'httpGet': {'path': '/healthz', 'port': 8080},
                                'initialDelaySeconds': 5,
                                'timeoutSeconds': 5
                            },
                            'livenessProbe': {
                                'httpGet': {'path': '/healthz', 'port': 8080},
                                'initialDelaySeconds': 5,
                                'timeoutSeconds': 5
                            }
                        }
                    ]
                }
            }
        }
    };
    try {
        apps_v1.read_namespaced_deployment(name=ksm_name, namespace=namespace);
    } except ApiException as e {
        if e.status == 404 {
            apps_v1.create_namespaced_deployment(
                namespace=namespace, body=ksm_deployment
            );
        } else {
            raise;
        }
    }

    ksm_service = {
        'apiVersion': 'v1',
        'kind': 'Service',
        'metadata': {
            'name': f"{ksm_name}-service",
            'namespace': namespace,
            'labels': {'app': ksm_name, 'managed': 'jac-scale'}
        },
        'spec': {
            'type': 'ClusterIP',
            'selector': {'app': ksm_name},
            'ports': [
                {
                    'name': 'http-metrics',
                    'protocol': 'TCP',
                    'port': 8080,
                    'targetPort': 8080
                }
            ]
        }
    };
    self.ensure_service(core_v1, f"{ksm_name}-service", namespace, ksm_service);

    if self.logger {
        self.logger.info(f"kube-state-metrics deployed for '{app_name}'");
    }
}

impl MonitoringDeployer._deploy_node_exporter(
    app_name: str, namespace: str, apps_v1: any, core_v1: any
) {
    ne_name = f"{app_name}-node-exporter";

    ne_daemonset = {
        'apiVersion': 'apps/v1',
        'kind': 'DaemonSet',
        'metadata': {
            'name': ne_name,
            'namespace': namespace,
            'labels': {'app': ne_name, 'managed': 'jac-scale'}
        },
        'spec': {
            'selector': {'matchLabels': {'app': ne_name}},
            'template': {
                'metadata': {'labels': {'app': ne_name, 'managed': 'jac-scale'}},
                'spec': {
                    'automountServiceAccountToken': False,
                    'tolerations': [{'operator': 'Exists', 'effect': 'NoSchedule'}],
                    'securityContext': {'seccompProfile': {'type': 'RuntimeDefault'}},
                    'containers': [
                        {
                            'name': 'node-exporter',
                            'image': 'prom/node-exporter:v1.10.2',
                            'securityContext': {
                                'runAsNonRoot': True,
                                'runAsUser': 65534,
                                'readOnlyRootFilesystem': True,
                                'allowPrivilegeEscalation': False,
                                'capabilities': {'drop': ['ALL']}
                            },
                            'args': [
                                '--path.procfs=/host/proc',
                                '--path.sysfs=/host/sys'
                            ],
                            'ports': [{'containerPort': 9100, 'name': 'metrics'}],
                            'volumeMounts': [
                                {
                                    'name': 'proc',
                                    'mountPath': '/host/proc',
                                    'readOnly': True
                                },
                                {
                                    'name': 'sys',
                                    'mountPath': '/host/sys',
                                    'readOnly': True
                                }
                            ]
                        }
                    ],
                    'volumes': [
                        {'name': 'proc', 'hostPath': {'path': '/proc'}},
                        {'name': 'sys', 'hostPath': {'path': '/sys'}}
                    ]
                }
            }
        }
    };
    try {
        apps_v1.read_namespaced_daemon_set(name=ne_name, namespace=namespace);
    } except ApiException as e {
        if e.status == 404 {
            apps_v1.create_namespaced_daemon_set(
                namespace=namespace, body=ne_daemonset
            );
        } else {
            raise;
        }
    }

    ne_service = {
        'apiVersion': 'v1',
        'kind': 'Service',
        'metadata': {
            'name': f"{ne_name}-service",
            'namespace': namespace,
            'labels': {'app': ne_name}
        },
        'spec': {
            'type': 'ClusterIP',
            'selector': {'app': ne_name},
            'ports': [
                {'name': 'metrics', 'protocol': 'TCP', 'port': 9100, 'targetPort': 9100}
            ]
        }
    };
    self.ensure_service(core_v1, f"{ne_name}-service", namespace, ne_service);

    if self.logger {
        self.logger.info(f"node-exporter deployed for '{app_name}'");
    }
}

impl MonitoringDeployer._app_dashboard_json -> str {
    pfx = re.sub(r'[^a-zA-Z0-9]', '_', self.k8s_config.namespace);
    pfx = re.sub(r'_+', '_', pfx).strip('_');
    if pfx and pfx[0].isdigit() {
        pfx = f"_{pfx}";
    }
    ds = '{"type":"prometheus","uid":"prometheus"}';
    return (
        '{"title":"Jac Scale - App Metrics","uid":"jac-scale-app",'
        '"schemaVersion":36,"refresh":"10s","time":{"from":"now-1h","to":"now"},'
        '"panels":['
        '{"id":1,"type":"timeseries","title":"HTTP Request Rate (req/s)",'
        '"gridPos":{"x":0,"y":0,"w":12,"h":8},'
        '"fieldConfig":{"defaults":{"unit":"reqps"}},'
        f'"datasource":{ds},'
        '"targets":[{"refId":"A",'
        f'"expr":"sum(rate({pfx}_http_requests_total[1m])) by (method,path)",'
        '"legendFormat":"{{method}} {{path}}",'
        f'"datasource":{ds}'
        + '}]},'
        '{"id":2,"type":"timeseries","title":"Error Rate (5xx req/s)",'
        '"gridPos":{"x":12,"y":0,"w":12,"h":8},'
        '"fieldConfig":{"defaults":{"unit":"reqps"}},'
        f'"datasource":{ds},'
        '"targets":[{"refId":"A",'
        f'"expr":"sum(rate({pfx}_http_requests_total'
        + '{status_code=~\\"5..\\"}[1m]))",'
        '"legendFormat":"5xx errors",'
        f'"datasource":{ds}'
        + '}]},'
        '{"id":3,"type":"timeseries","title":"Request Latency p50/p95/p99",'
        '"gridPos":{"x":0,"y":8,"w":12,"h":8},'
        '"fieldConfig":{"defaults":{"unit":"s"}},'
        f'"datasource":{ds},'
        '"targets":['
        f'{{"refId":"A","expr":"histogram_quantile(0.50,rate({pfx}_http_request_duration_seconds_bucket[5m]))",'
        f'"legendFormat":"p50","datasource":{ds}'
        + '},'
        f'{{"refId":"B","expr":"histogram_quantile(0.95,rate({pfx}_http_request_duration_seconds_bucket[5m]))",'
        f'"legendFormat":"p95","datasource":{ds}'
        + '},'
        f'{{"refId":"C","expr":"histogram_quantile(0.99,rate({pfx}_http_request_duration_seconds_bucket[5m]))",'
        f'"legendFormat":"p99","datasource":{ds}'
        + '}]},'
        '{"id":4,"type":"stat","title":"Active Requests",'
        '"gridPos":{"x":12,"y":8,"w":6,"h":8},'
        f'"datasource":{ds},'
        f'"targets":[{{"refId":"A","expr":"{pfx}_http_requests_in_progress",'
        f'"legendFormat":"active","datasource":{ds}'
        + '}]},'
        '{"id":5,"type":"timeseries","title":"Requests by Status Code",'
        '"gridPos":{"x":0,"y":16,"w":12,"h":8},'
        '"fieldConfig":{"defaults":{"unit":"reqps"}},'
        f'"datasource":{ds},'
        '"targets":[{"refId":"A",'
        f'"expr":"sum(rate({pfx}_http_requests_total[1m])) by (status_code)",'
        f'"legendFormat":"{{{{status_code}}}}","datasource":{ds}'
        + '}]},'
        '{"id":6,"type":"timeseries","title":"Requests by Path",'
        '"gridPos":{"x":12,"y":16,"w":12,"h":8},'
        '"fieldConfig":{"defaults":{"unit":"reqps"}},'
        f'"datasource":{ds},'
        '"targets":[{"refId":"A",'
        f'"expr":"sum(rate({pfx}_http_requests_total[1m])) by (path)",'
        f'"legendFormat":"{{{{path}}}}","datasource":{ds}'
        + '}]},'
        '{"id":7,"type":"timeseries","title":"p95 Latency by Path",'
        '"gridPos":{"x":0,"y":24,"w":12,"h":8},'
        f'"datasource":{ds},'
        '"fieldConfig":{"defaults":{"unit":"s"}},'
        '"targets":[{"refId":"A",'
        f'"expr":"histogram_quantile(0.95,sum(rate({pfx}_http_request_duration_seconds_bucket[5m])) by (le,path))",'
        f'"legendFormat":"{{{{path}}}}","datasource":{ds}'
        + '}]},'
        '{"id":8,"type":"timeseries","title":"p95 Latency by Method",'
        '"gridPos":{"x":12,"y":24,"w":12,"h":8},'
        f'"datasource":{ds},'
        '"fieldConfig":{"defaults":{"unit":"s"}},'
        '"targets":[{"refId":"A",'
        f'"expr":"histogram_quantile(0.95,sum(rate({pfx}_http_request_duration_seconds_bucket[5m])) by (le,method))",'
        f'"legendFormat":"{{{{method}}}}","datasource":{ds}'
        + '}]},'
        '{"id":9,"type":"timeseries","title":"Average Request Duration",'
        '"gridPos":{"x":0,"y":32,"w":12,"h":8},'
        f'"datasource":{ds},'
        '"fieldConfig":{"defaults":{"unit":"s"}},'
        '"targets":[{"refId":"A",'
        f'"expr":"rate({pfx}_http_request_duration_seconds_sum[5m]) / rate({pfx}_http_request_duration_seconds_count[5m])",'
        f'"legendFormat":"avg latency","datasource":{ds}'
        + '}]},'
        '{"id":10,"type":"timeseries","title":"Average Latency per Path",'
        '"gridPos":{"x":12,"y":32,"w":12,"h":8},'
        f'"datasource":{ds},'
        '"fieldConfig":{"defaults":{"unit":"s"}},'
        '"targets":[{"refId":"A",'
        f'"expr":"sum(rate({pfx}_http_request_duration_seconds_sum[5m])) by (path) / sum(rate({pfx}_http_request_duration_seconds_count[5m])) by (path)",'
        f'"legendFormat":"{{{{path}}}}","datasource":{ds}'
        + '}]},'
        '{"id":11,"type":"heatmap","title":"Request Duration Heatmap",'
        '"gridPos":{"x":0,"y":40,"w":24,"h":8},'
        f'"datasource":{ds},'
        '"options":{"calculate":false,"yAxis":{"unit":"s"}},'
        '"targets":[{"refId":"A",'
        f'"expr":"sum(increase({pfx}_http_request_duration_seconds_bucket[1m])) by (le)",'
        '"format":"heatmap",'
        f'"legendFormat":"{{{{le}}}}","datasource":{ds}'
        + '}]}' ']}'
    );
}

impl MonitoringDeployer._deploy_grafana(
    app_name: str, namespace: str, apps_v1: any, core_v1: any
) {
    grafana_name = f"{app_name}-grafana";
    prometheus_name = f"{app_name}-prometheus";
    grafana_secret_name = f"{grafana_name}-secret";

    grafana_secret = {
        'apiVersion': 'v1',
        'kind': 'Secret',
        'metadata': {
            'name': grafana_secret_name,
            'namespace': namespace,
            'labels': {'app': grafana_name, 'managed': 'jac-scale'}
        },
        'type': 'Opaque',
        'stringData': {
            'GF_SECURITY_ADMIN_USER': 'admin',
            'GF_SECURITY_ADMIN_PASSWORD': self.k8s_config.prometheus_admin_password
        }
    };
    try {
        core_v1.read_namespaced_secret(name=grafana_secret_name, namespace=namespace);
    } except ApiException as e {
        if e.status == 404 {
            core_v1.create_namespaced_secret(namespace=namespace, body=grafana_secret);
        } else {
            raise;
        }
    }

    prometheus_url = f"http://{prometheus_name}-service:9090";
    loki_name = f"{app_name}-loki";
    loki_url = f"http://{loki_name}-service:3100";
    datasource_yaml = (
        "apiVersion: 1\n"
        "datasources:\n"
        "  - name: Prometheus\n"
        "    uid: prometheus\n"
        "    type: prometheus\n"
        f"    url: {prometheus_url}\n"
        "    isDefault: true\n"
        "    access: proxy\n"
        "    editable: true\n"
    );
    if self.k8s_config.loki_enabled {
        datasource_yaml = datasource_yaml
            + (
                "  - name: Loki\n"
                "    uid: loki\n"
                "    type: loki\n"
                f"    url: {loki_url}\n"
                "    access: proxy\n"
                "    editable: true\n"
            );
    }

    if self.k8s_config.tracing_enabled {
        tempo_name = f"{app_name}-tempo";
        tempo_url = f"http://{tempo_name}-service:3200";
        tempo_ds = (
            "  - name: Tempo\n"
            "    uid: tempo\n"
            "    type: tempo\n"
            f"    url: {tempo_url}\n"
            "    access: proxy\n"
            "    editable: true\n"
            "    jsonData:\n"
            "      nodeGraph:\n"
            "        enabled: true\n"
        );
        if self.k8s_config.loki_enabled {
            tempo_ds = tempo_ds
                + (
                    "      tracesToLogsV2:\n"
                    "        datasourceUid: loki\n"
                    "        filterByTraceID: true\n"
                    "        spanStartTimeShift: \"-1h\"\n"
                    "        spanEndTimeShift: \"1h\"\n"
                );
        }
        datasource_yaml = datasource_yaml + tempo_ds;
    }
    grafana_ds_configmap = {
        'apiVersion': 'v1',
        'kind': 'ConfigMap',
        'metadata': {
            'name': f"{grafana_name}-datasources",
            'namespace': namespace,
            'labels': {'app': grafana_name, 'managed': 'jac-scale'}
        },
        'data': {'datasource.yaml': datasource_yaml}
    };
    try {
        core_v1.read_namespaced_config_map(
            name=f"{grafana_name}-datasources", namespace=namespace
        );
        core_v1.replace_namespaced_config_map(
            name=f"{grafana_name}-datasources",
            namespace=namespace,
            body=grafana_ds_configmap
        );
    } except ApiException as e {
        if e.status == 404 {
            core_v1.create_namespaced_config_map(
                namespace=namespace, body=grafana_ds_configmap
            );
        } else {
            raise;
        }
    }

    dashboard_provider_yaml = (
        "apiVersion: 1\n"
        "providers:\n"
        "  - name: 'jac-scale'\n"
        "    orgId: 1\n"
        "    folder: 'Jac Scale'\n"
        "    type: file\n"
        "    disableDeletion: false\n"
        "    updateIntervalSeconds: 10\n"
        "    options:\n"
        "      path: /var/lib/grafana/dashboards\n"
    );
    grafana_provider_configmap = {
        'apiVersion': 'v1',
        'kind': 'ConfigMap',
        'metadata': {
            'name': f"{grafana_name}-dashboard-provider",
            'namespace': namespace,
            'labels': {'app': grafana_name, 'managed': 'jac-scale'}
        },
        'data': {'provider.yaml': dashboard_provider_yaml}
    };
    try {
        core_v1.read_namespaced_config_map(
            name=f"{grafana_name}-dashboard-provider", namespace=namespace
        );
        core_v1.replace_namespaced_config_map(
            name=f"{grafana_name}-dashboard-provider",
            namespace=namespace,
            body=grafana_provider_configmap
        );
    } except ApiException as e {
        if e.status == 404 {
            core_v1.create_namespaced_config_map(
                namespace=namespace, body=grafana_provider_configmap
            );
        } else {
            raise;
        }
    }

    ds = '{"type":"prometheus","uid":"prometheus"}';

    k8s_dashboard_json = (
        '{"title":"Kubernetes Cluster Metrics","uid":"k8s-cluster",'
        '"schemaVersion":36,"refresh":"30s","time":{"from":"now-1h","to":"now"},'
        '"panels":['
        '{"id":1,"type":"timeseries","title":"Node CPU Usage (%)",'
        '"gridPos":{"x":0,"y":0,"w":12,"h":8},'
        '"fieldConfig":{"defaults":{"unit":"percent","min":0,"max":100}},'
        f'"datasource":{ds},'
        '"targets":[{"refId":"A",'
        '"expr":"(1 - avg(rate(node_cpu_seconds_total'
        + '{mode=\\"idle\\"}[5m])) by (instance)) * 100",'
        f'"legendFormat":"{{{{instance}}}}","datasource":{ds}'
        + '}]},'
        '{"id":2,"type":"timeseries","title":"Node Memory Usage (%)",'
        '"gridPos":{"x":12,"y":0,"w":12,"h":8},'
        '"fieldConfig":{"defaults":{"unit":"percent","min":0,"max":100}},'
        f'"datasource":{ds},'
        '"targets":[{"refId":"A",'
        '"expr":"(1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes) * 100",'
        f'"legendFormat":"{{{{instance}}}}","datasource":{ds}'
        + '}]},'
        '{"id":3,"type":"stat","title":"Running Pods",'
        '"gridPos":{"x":0,"y":8,"w":6,"h":4},'
        f'"datasource":{ds},'
        '"targets":[{"refId":"A",'
        '"expr":"count(kube_pod_status_phase'
        + '{phase=\\"Running\\"} == 1) or vector(0)",'
        f'"legendFormat":"Running","datasource":{ds}'
        + '}]},'
        '{"id":4,"type":"stat","title":"Pending Pods",'
        '"gridPos":{"x":6,"y":8,"w":6,"h":4},'
        f'"datasource":{ds},'
        '"targets":[{"refId":"A",'
        '"expr":"count(kube_pod_status_phase'
        + '{phase=\\"Pending\\"} == 1) or vector(0)",'
        f'"legendFormat":"Pending","datasource":{ds}'
        + '}]},'
        '{"id":5,"type":"stat","title":"Failed Pods",'
        '"gridPos":{"x":12,"y":8,"w":6,"h":4},'
        f'"datasource":{ds},'
        '"targets":[{"refId":"A",'
        '"expr":"count(kube_pod_status_phase'
        + '{phase=\\"Failed\\"} == 1) or vector(0)",'
        f'"legendFormat":"Failed","datasource":{ds}'
        + '}]},'
        '{"id":6,"type":"timeseries","title":"Deployment Available Replicas",'
        '"gridPos":{"x":0,"y":12,"w":12,"h":8},'
        f'"datasource":{ds},'
        '"targets":[{"refId":"A",'
        '"expr":"kube_deployment_status_replicas_available",'
        f'"legendFormat":"{{{{deployment}}}}","datasource":{ds}'
        + '}]},'
        '{"id":7,"type":"timeseries","title":"Pod Container Restarts (last 1h)",'
        '"gridPos":{"x":12,"y":12,"w":12,"h":8},'
        f'"datasource":{ds},'
        '"targets":[{"refId":"A",'
        '"expr":"sum(increase(kube_pod_container_status_restarts_total[1h])) by (pod) > 0",'
        f'"legendFormat":"{{{{pod}}}}","datasource":{ds}'
        + '}]},'
        '{"id":8,"type":"timeseries","title":"Node Disk Read/Write (Bps)",'
        '"gridPos":{"x":0,"y":20,"w":12,"h":8},'
        '"fieldConfig":{"defaults":{"unit":"Bps"}},'
        f'"datasource":{ds},'
        '"targets":['
        '{"refId":"A",'
        '"expr":"sum(rate(node_disk_read_bytes_total[5m])) by (instance)",'
        f'"legendFormat":"{{{{instance}}}} read","datasource":{ds}'
        + '},'
        '{"refId":"B",'
        '"expr":"sum(rate(node_disk_written_bytes_total[5m])) by (instance)",'
        f'"legendFormat":"{{{{instance}}}} write","datasource":{ds}'
        + '}]},'
        '{"id":9,"type":"timeseries","title":"Node Network Receive/Transmit (Bps)",'
        '"gridPos":{"x":12,"y":20,"w":12,"h":8},'
        '"fieldConfig":{"defaults":{"unit":"Bps"}},'
        f'"datasource":{ds},'
        '"targets":['
        '{"refId":"A",'
        '"expr":"sum(rate(node_network_receive_bytes_total[5m])) by (instance)",'
        f'"legendFormat":"{{{{instance}}}} rx","datasource":{ds}'
        + '},'
        '{"refId":"B",'
        '"expr":"sum(rate(node_network_transmit_bytes_total[5m])) by (instance)",'
        f'"legendFormat":"{{{{instance}}}} tx","datasource":{ds}'
        + '}]},'
        '{"id":10,"type":"timeseries","title":"Pod CPU Requests (cores)",'
        '"gridPos":{"x":0,"y":28,"w":12,"h":8},'
        '"fieldConfig":{"defaults":{"unit":"short"}},'
        f'"datasource":{ds},'
        '"targets":[{"refId":"A",'
        '"expr":"sum(kube_pod_container_resource_requests'
        + '{resource=\\"cpu\\"}) by (pod)",'
        f'"legendFormat":"{{{{pod}}}}","datasource":{ds}'
        + '}]},'
        '{"id":11,"type":"timeseries","title":"Pod Memory Requests (bytes)",'
        '"gridPos":{"x":12,"y":28,"w":12,"h":8},'
        '"fieldConfig":{"defaults":{"unit":"bytes"}},'
        f'"datasource":{ds},'
        '"targets":[{"refId":"A",'
        '"expr":"sum(kube_pod_container_resource_requests'
        + '{resource=\\"memory\\"}) by (pod)",'
        f'"legendFormat":"{{{{pod}}}}","datasource":{ds}'
        + '}]},'
        '{"id":12,"type":"stat","title":"Total Nodes",'
        '"gridPos":{"x":0,"y":36,"w":6,"h":4},'
        f'"datasource":{ds},'
        '"targets":[{"refId":"A",'
        '"expr":"count(kube_node_info) or vector(0)",'
        f'"legendFormat":"nodes","datasource":{ds}'
        + '}]},'
        '{"id":13,"type":"stat","title":"Ready Nodes",'
        '"gridPos":{"x":6,"y":36,"w":6,"h":4},'
        '"fieldConfig":{"defaults":{"color":{"mode":"thresholds"},'
        '"thresholds":{"steps":[{"color":"red","value":0},{"color":"green","value":1}]}}},'
        f'"datasource":{ds},'
        '"targets":[{"refId":"A",'
        '"expr":"count(kube_node_status_condition'
        + '{condition=\\"Ready\\",status=\\"true\\"} == 1) or vector(0)",'
        f'"legendFormat":"ready","datasource":{ds}'
        + '}]},'
        '{"id":14,"type":"stat","title":"Not-Ready Nodes",'
        '"gridPos":{"x":12,"y":36,"w":6,"h":4},'
        '"fieldConfig":{"defaults":{"color":{"mode":"thresholds"},'
        '"thresholds":{"steps":[{"color":"green","value":0},{"color":"red","value":1}]}}},'
        f'"datasource":{ds},'
        '"targets":[{"refId":"A",'
        '"expr":"count(kube_node_status_condition'
        + '{condition=\\"Ready\\",status=\\"false\\"} == 1) or vector(0)",'
        f'"legendFormat":"not-ready","datasource":{ds}'
        + '}]},'
        '{"id":15,"type":"timeseries","title":"Pods per Node",'
        '"gridPos":{"x":0,"y":40,"w":24,"h":8},'
        '"fieldConfig":{"defaults":{"unit":"short"}},'
        f'"datasource":{ds},'
        '"targets":[{"refId":"A",'
        '"expr":"count(kube_pod_info'
        + '{node!=\\"\\"}) by (node)",'
        f'"legendFormat":"{{{{node}}}}","datasource":{ds}'
        + '}]},'
        '{"id":16,"type":"timeseries","title":"Node CPU Usage (%) per Node",'
        '"gridPos":{"x":0,"y":48,"w":12,"h":8},'
        '"fieldConfig":{"defaults":{"unit":"percent","min":0,"max":100}},'
        f'"datasource":{ds},'
        '"targets":[{"refId":"A",'
        '"expr":"(1 - avg(rate(node_cpu_seconds_total'
        + '{mode=\\"idle\\"}[5m])) by (instance)) * 100",'
        f'"legendFormat":"{{{{instance}}}}","datasource":{ds}'
        + '}]},'
        '{"id":17,"type":"timeseries","title":"Node Memory Usage (%) per Node",'
        '"gridPos":{"x":12,"y":48,"w":12,"h":8},'
        '"fieldConfig":{"defaults":{"unit":"percent","min":0,"max":100}},'
        f'"datasource":{ds},'
        '"targets":[{"refId":"A",'
        '"expr":"(1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes) * 100",'
        f'"legendFormat":"{{{{instance}}}}","datasource":{ds}'
        + '}]},'
        '{"id":18,"type":"timeseries","title":"CPU Requests per Node (cores)",'
        '"gridPos":{"x":0,"y":56,"w":12,"h":8},'
        '"fieldConfig":{"defaults":{"unit":"short"}},'
        f'"datasource":{ds},'
        '"targets":[{"refId":"A",'
        '"expr":"sum(kube_pod_container_resource_requests'
        + '{resource=\\"cpu\\"}) by (node)",'
        f'"legendFormat":"{{{{node}}}}","datasource":{ds}'
        + '}]},'
        '{"id":19,"type":"timeseries","title":"Memory Requests per Node (bytes)",'
        '"gridPos":{"x":12,"y":56,"w":12,"h":8},'
        '"fieldConfig":{"defaults":{"unit":"bytes"}},'
        f'"datasource":{ds},'
        '"targets":[{"refId":"A",'
        '"expr":"sum(kube_pod_container_resource_requests'
        + '{resource=\\"memory\\"}) by (node)",'
        f'"legendFormat":"{{{{node}}}}","datasource":{ds}'
        + '}]}' ']}'
    );

    lds = '{"type":"loki","uid":"loki"}';
    logs_dashboard_json = (
        '{"title":"Pod Logs","uid":"pod-logs",'
        '"schemaVersion":36,"refresh":"30s","time":{"from":"now-1h","to":"now"},'
        '"panels":['
        '{"id":1,"type":"timeseries","title":"Log Volume (lines/min)",'
        '"gridPos":{"x":0,"y":0,"w":24,"h":6},'
        '"fieldConfig":{"defaults":{"unit":"short"}},'
        f'"datasource":{lds},'
        '"targets":[{"refId":"A",'
        '"expr":"sum(count_over_time({namespace=~\\".+\\"}[1m])) by (namespace,pod)",'
        f'"legendFormat":"{{{{namespace}}}}/{{{{pod}}}}","datasource":{lds}'
        + '}]},'
        '{"id":2,"type":"logs","title":"All Pod Logs",'
        '"gridPos":{"x":0,"y":6,"w":24,"h":20},'
        f'"datasource":{lds},'
        '"options":{"dedupStrategy":"none","showLabels":true,'
        '"showCommonLabels":false,"wrapLogMessage":true,"sortOrder":"Descending"},'
        '"targets":[{"refId":"A",'
        '"expr":"{namespace=~\\".+\\"}",'
        f'"datasource":{lds}'
        + '}]}]}'
    );

    dashboard_data: dict[str, str] = {'jac-scale.json': self._app_dashboard_json()};
    if self.k8s_config.k8s_metrics_enabled {
        dashboard_data['k8s-metrics.json'] = k8s_dashboard_json;
    }
    if self.k8s_config.loki_enabled {
        dashboard_data['pod-logs.json'] = logs_dashboard_json;
    }

    grafana_dashboard_configmap = {
        'apiVersion': 'v1',
        'kind': 'ConfigMap',
        'metadata': {
            'name': f"{grafana_name}-dashboard",
            'namespace': namespace,
            'labels': {'app': grafana_name, 'managed': 'jac-scale'}
        },
        'data': dashboard_data
    };
    try {
        core_v1.read_namespaced_config_map(
            name=f"{grafana_name}-dashboard", namespace=namespace
        );
        core_v1.replace_namespaced_config_map(
            name=f"{grafana_name}-dashboard",
            namespace=namespace,
            body=grafana_dashboard_configmap
        );
    } except ApiException as e {
        if e.status == 404 {
            core_v1.create_namespaced_config_map(
                namespace=namespace, body=grafana_dashboard_configmap
            );
        } else {
            raise;
        }
    }

    grafana_sa_name = f"{grafana_name}-sa";
    grafana_sa = {
        'apiVersion': 'v1',
        'kind': 'ServiceAccount',
        'metadata': {
            'name': grafana_sa_name,
            'namespace': namespace,
            'labels': {'app': grafana_name, 'managed': 'jac-scale'}
        },
        'automountServiceAccountToken': False
    };
    try {
        core_v1.read_namespaced_service_account(
            name=grafana_sa_name, namespace=namespace
        );
    } except ApiException as e {
        if e.status == 404 {
            core_v1.create_namespaced_service_account(
                namespace=namespace, body=grafana_sa
            );
        } else {
            raise;
        }
    }

    grafana_deployment = {
        'apiVersion': 'apps/v1',
        'kind': 'Deployment',
        'metadata': {
            'name': grafana_name,
            'namespace': namespace,
            'labels': {'app': grafana_name, 'managed': 'jac-scale'}
        },
        'spec': {
            'replicas': 1,
            'selector': {'matchLabels': {'app': grafana_name}},
            'template': {
                'metadata': {'labels': {'app': grafana_name}},
                'spec': {
                    'automountServiceAccountToken': False,
                    'serviceAccountName': grafana_sa_name,
                    'securityContext': {'seccompProfile': {'type': 'RuntimeDefault'}},
                    'containers': [
                        {
                            'name': 'grafana',
                            'image': 'grafana/grafana:13.2.0',
                            'securityContext': {
                                'runAsNonRoot': True,
                                'runAsUser': 472,
                                'readOnlyRootFilesystem': True,
                                'allowPrivilegeEscalation': False,
                                'capabilities': {'drop': ['ALL']}
                            },
                            'ports': [{'containerPort': 3000}],
                            'envFrom': [{'secretRef': {'name': grafana_secret_name}}],
                            'env': [
                                {
                                    'name': 'GF_SERVER_ROOT_URL',
                                    'value': f"http://{self.k8s_config.domain}/grafana"
                                        if self.k8s_config.domain
                                        else '%(protocol)s://%(domain)s/grafana'
                                },
                                {
                                    'name': 'GF_SERVER_SERVE_FROM_SUB_PATH',
                                    'value': 'true'
                                }
                            ],
                            'volumeMounts': [
                                {
                                    'name': 'grafana-datasources-vol',
                                    'mountPath': '/etc/grafana/provisioning/datasources'
                                },
                                {
                                    'name': 'grafana-dashboard-provider-vol',
                                    'mountPath': '/etc/grafana/provisioning/dashboards'
                                },
                                {
                                    'name': 'grafana-dashboard-vol',
                                    'mountPath': '/var/lib/grafana/dashboards'
                                },
                                {
                                    'name': 'grafana-data',
                                    'mountPath': '/var/lib/grafana'
                                },
                                {'name': 'tmp', 'mountPath': '/tmp'}
                            ]
                        }
                    ],
                    'volumes': [
                        {
                            'name': 'grafana-datasources-vol',
                            'configMap': {'name': f"{grafana_name}-datasources"}
                        },
                        {
                            'name': 'grafana-dashboard-provider-vol',
                            'configMap': {'name': f"{grafana_name}-dashboard-provider"}
                        },
                        {
                            'name': 'grafana-dashboard-vol',
                            'configMap': {'name': f"{grafana_name}-dashboard"}
                        },
                        {'name': 'grafana-data', 'emptyDir': {}},
                        {'name': 'tmp', 'emptyDir': {}}
                    ]
                }
            }
        }
    };
    try {
        apps_v1.patch_namespaced_deployment(
            name=grafana_name, namespace=namespace, body=grafana_deployment
        );
    } except ApiException as e {
        if e.status == 404 {
            apps_v1.create_namespaced_deployment(
                namespace=namespace, body=grafana_deployment
            );
        } else {
            raise;
        }
    }

    grafana_service = {
        'apiVersion': 'v1',
        'kind': 'Service',
        'metadata': {
            'name': f"{grafana_name}-service",
            'namespace': namespace,
            'labels': {'app': grafana_name, 'managed': 'jac-scale'}
        },
        'spec': {
            'type': 'ClusterIP',
            'selector': {'app': grafana_name},
            'ports': [{'protocol': 'TCP', 'port': 3000, 'targetPort': 3000}]
        }
    };

    self.ensure_service(core_v1, f"{grafana_name}-service", namespace, grafana_service);

    if self.logger {
        self.logger.info(
            f"Grafana deployed for '{app_name}' (ClusterIP service "
            f"{grafana_name}-service:3000; served at /grafana when the app "
            "ingress is deployed, otherwise reach it via kubectl port-forward)"
        );
    }
}

impl MonitoringDeployer._tempo_config -> str {
    store: dict[str, str] = self._object_store();
    blocks: list[str] = [
        "    backend: local",
        "    local:",
        "      path: /var/tempo/blocks"
    ];
    if store {
        url: str = store['object_store_endpoint_url'];
        region: str = store['object_store_region'];
        prefix: str = store['object_store_prefix']
            or f"{self.k8s_config.namespace}/{self.k8s_config.app_name}";
        host: str = url.split('://', 1)[-1] if url else f"s3.{region}.amazonaws.com";
        blocks = [
            "    backend: s3",
            "    s3:",
            '      bucket: "' + store['object_store_bucket'] + '"',
            '      endpoint: "' + host + '"'
        ];
        if region {
            blocks.append('      region: "' + region + '"');
        }
        blocks.append('      prefix: "' + prefix + '/tempo"');
        if url.startswith('http://') {
            blocks.append("      insecure: true");
        }
        if url {
            blocks.append("      forcepathstyle: true");
        }
    }
    return (
        "server:\n"
        "  http_listen_port: 3200\n"
        "distributor:\n"
        "  receivers:\n"
        "    otlp:\n"
        "      protocols:\n"
        "        grpc:\n"
        "          endpoint: 0.0.0.0:4317\n"
        "        http:\n"
        "          endpoint: 0.0.0.0:4318\n"
        "ingester:\n"
        "  trace_idle_period: 10s\n"
        "  max_block_duration: 5m\n"
        "compactor:\n"
        "  compaction:\n"
        "    block_retention: 48h\n"
        "storage:\n"
        "  trace:\n"
    )
        + "\n".join(blocks)
        + (
            "\n"
            "    wal:\n"
            "      path: /var/tempo/wal\n"
            "usage_report:\n"
            "  reporting_enabled: false\n"
        );
}

impl MonitoringDeployer._tempo_deployment(
    app_name: str, namespace: str, secret_version: str = ''
) -> dict[str, any] {
    tempo_name = f"{app_name}-tempo";
    tempo_sa_name = f"{tempo_name}-sa";
    deployment: dict[str, any] = {
        'apiVersion': 'apps/v1',
        'kind': 'Deployment',
        'metadata': {
            'name': tempo_name,
            'namespace': namespace,
            'labels': {'app': tempo_name, 'managed': 'jac-scale'}
        },
        'spec': {
            'replicas': 1,
            'selector': {'matchLabels': {'app': tempo_name}},
            'template': {
                'metadata': {'labels': {'app': tempo_name}},
                'spec': {
                    'automountServiceAccountToken': False,
                    'serviceAccountName': tempo_sa_name,
                    'securityContext': {'seccompProfile': {'type': 'RuntimeDefault'}},
                    'containers': [
                        {
                            'name': 'tempo',
                            'image': 'grafana/tempo:2.7.0',
                            'securityContext': {
                                'runAsNonRoot': True,
                                'runAsUser': 10001,
                                'readOnlyRootFilesystem': True,
                                'allowPrivilegeEscalation': False,
                                'capabilities': {'drop': ['ALL']}
                            },
                            'args': ['-config.file=/etc/tempo/tempo.yaml'],
                            'ports': [
                                {'containerPort': 3200, 'name': 'http'},
                                {'containerPort': 4317, 'name': 'otlp-grpc'},
                                {'containerPort': 4318, 'name': 'otlp-http'}
                            ],
                            'readinessProbe': {
                                'httpGet': {'path': '/ready', 'port': 3200},
                                'initialDelaySeconds': 15,
                                'timeoutSeconds': 5
                            },
                            'livenessProbe': {
                                'httpGet': {'path': '/ready', 'port': 3200},
                                'initialDelaySeconds': 15,
                                'timeoutSeconds': 5
                            },
                            'volumeMounts': [
                                {'name': 'tempo-config-vol', 'mountPath': '/etc/tempo'},
                                {'name': 'tempo-data', 'mountPath': '/var/tempo'},
                                {'name': 'tmp', 'mountPath': '/tmp'}
                            ]
                        }
                    ],
                    'volumes': [
                        {
                            'name': 'tempo-config-vol',
                            'configMap': {'name': f"{tempo_name}-config"}
                        },
                        {'name': 'tempo-data', 'emptyDir': {}},
                        {'name': 'tmp', 'emptyDir': {}}
                    ]
                }
            }
        }
    };
    secret: str = self._object_store().get('object_store_secret', '');
    deployment['spec']['template']['spec']['containers'][0]['envFrom'] = (
        [{'secretRef': {'name': secret}}] if secret else None
    );
    if self.k8s_config.monitoring_storage_enabled {
        deployment['spec']['template']['metadata']['annotations'] = {
            'checksum/config': hashlib.md5(
                (self._tempo_config() + secret_version).encode()
            ).hexdigest()[:12]
        };
    }
    return self._apply_requests(self._apply_storage(deployment, 'tempo-data'), 'tempo');
}

impl MonitoringDeployer._deploy_tempo(
    app_name: str, namespace: str, apps_v1: any, core_v1: any
) {
    tempo_name = f"{app_name}-tempo";
    tempo_sa_name = f"{tempo_name}-sa";

    tempo_config_yaml = self._tempo_config();
    tempo_configmap = {
        'apiVersion': 'v1',
        'kind': 'ConfigMap',
        'metadata': {
            'name': f"{tempo_name}-config",
            'namespace': namespace,
            'labels': {'app': tempo_name, 'managed': 'jac-scale'}
        },
        'data': {'tempo.yaml': tempo_config_yaml}
    };
    try {
        core_v1.read_namespaced_config_map(
            name=f"{tempo_name}-config", namespace=namespace
        );
        core_v1.replace_namespaced_config_map(
            name=f"{tempo_name}-config", namespace=namespace, body=tempo_configmap
        );
    } except ApiException as e {
        if e.status == 404 {
            core_v1.create_namespaced_config_map(
                namespace=namespace, body=tempo_configmap
            );
        } else {
            raise;
        }
    }

    tempo_sa = {
        'apiVersion': 'v1',
        'kind': 'ServiceAccount',
        'metadata': {
            'name': tempo_sa_name,
            'namespace': namespace,
            'labels': {'app': tempo_name, 'managed': 'jac-scale'}
        },
        'automountServiceAccountToken': False
    };
    try {
        core_v1.read_namespaced_service_account(
            name=tempo_sa_name, namespace=namespace
        );
    } except ApiException as e {
        if e.status == 404 {
            core_v1.create_namespaced_service_account(
                namespace=namespace, body=tempo_sa
            );
        } else {
            raise;
        }
    }

    if self.k8s_config.monitoring_storage_enabled {
        self._ensure_data_pvc(
            apps_v1, core_v1, self._data_pvc(app_name, namespace, 'tempo')
        );
    }
    tempo_deployment = self._tempo_deployment(
        app_name, namespace, self._object_store_secret_version(namespace, core_v1)
    );
    try {
        apps_v1.patch_namespaced_deployment(
            name=tempo_name, namespace=namespace, body=tempo_deployment
        );
    } except ApiException as e {
        if e.status == 404 {
            apps_v1.create_namespaced_deployment(
                namespace=namespace, body=tempo_deployment
            );
        } else {
            raise;
        }
    }

    tempo_service = {
        'apiVersion': 'v1',
        'kind': 'Service',
        'metadata': {
            'name': f"{tempo_name}-service",
            'namespace': namespace,
            'labels': {'app': tempo_name, 'managed': 'jac-scale'}
        },
        'spec': {
            'type': 'ClusterIP',
            'selector': {'app': tempo_name},
            'ports': [
                {'name': 'http', 'protocol': 'TCP', 'port': 3200, 'targetPort': 3200},
                {
                    'name': 'otlp-grpc',
                    'protocol': 'TCP',
                    'port': 4317,
                    'targetPort': 4317
                },
                {
                    'name': 'otlp-http',
                    'protocol': 'TCP',
                    'port': 4318,
                    'targetPort': 4318
                }
            ]
        }
    };
    self.ensure_service(core_v1, f"{tempo_name}-service", namespace, tempo_service);

    if self.logger {
        self.logger.info(f"Tempo deployed for '{app_name}'");
    }
}

impl MonitoringDeployer._loki_config -> str {
    retention: str = "";
    if self.k8s_config.monitoring_storage_enabled {
        retention = (
            f"  retention_period: {self.k8s_config.loki_retention}\n"
            "compactor:\n"
            "  retention_enabled: true\n"
            "  delete_request_store: filesystem\n"
        );
    }
    return (
        "auth_enabled: false\n"
        "server:\n"
        "  http_listen_port: 3100\n"
        "  grpc_listen_port: 9096\n"
        "common:\n"
        "  path_prefix: /loki\n"
        "  storage:\n"
        "    filesystem:\n"
        "      chunks_directory: /loki/chunks\n"
        "      rules_directory: /loki/rules\n"
        "  replication_factor: 1\n"
        "  ring:\n"
        "    instance_addr: 127.0.0.1\n"
        "    kvstore:\n"
        "      store: inmemory\n"
        "schema_config:\n"
        "  configs:\n"
        "    - from: 2020-10-24\n"
        "      store: tsdb\n"
        "      object_store: filesystem\n"
        "      schema: v13\n"
        "      index:\n"
        "        prefix: index_\n"
        "        period: 24h\n"
        "limits_config:\n"
        "  reject_old_samples: true\n"
        "  reject_old_samples_max_age: 168h\n"
    )
        + retention;
}

impl MonitoringDeployer._loki_deployment(
    app_name: str, namespace: str
) -> dict[str, any] {
    loki_name = f"{app_name}-loki";
    loki_sa_name = f"{loki_name}-sa";
    deployment: dict[str, any] = {
        'apiVersion': 'apps/v1',
        'kind': 'Deployment',
        'metadata': {
            'name': loki_name,
            'namespace': namespace,
            'labels': {'app': loki_name, 'managed': 'jac-scale'}
        },
        'spec': {
            'replicas': 1,
            'selector': {'matchLabels': {'app': loki_name}},
            'template': {
                'metadata': {'labels': {'app': loki_name}},
                'spec': {
                    'automountServiceAccountToken': False,
                    'serviceAccountName': loki_sa_name,
                    'securityContext': {'seccompProfile': {'type': 'RuntimeDefault'}},
                    'containers': [
                        {
                            'name': 'loki',
                            'image': 'grafana/loki:3.4.2',
                            'securityContext': {
                                'runAsNonRoot': True,
                                'runAsUser': 10001,
                                'readOnlyRootFilesystem': True,
                                'allowPrivilegeEscalation': False,
                                'capabilities': {'drop': ['ALL']}
                            },
                            'args': ['-config.file=/etc/loki/loki.yaml'],
                            'ports': [{'containerPort': 3100, 'name': 'http'}],
                            'readinessProbe': {
                                'httpGet': {'path': '/ready', 'port': 3100},
                                'initialDelaySeconds': 15,
                                'timeoutSeconds': 5
                            },
                            'livenessProbe': {
                                'httpGet': {'path': '/ready', 'port': 3100},
                                'initialDelaySeconds': 15,
                                'timeoutSeconds': 5
                            },
                            'volumeMounts': [
                                {'name': 'loki-config-vol', 'mountPath': '/etc/loki'},
                                {'name': 'loki-data', 'mountPath': '/loki'},
                                {'name': 'tmp', 'mountPath': '/tmp'}
                            ]
                        }
                    ],
                    'volumes': [
                        {
                            'name': 'loki-config-vol',
                            'configMap': {'name': f"{loki_name}-config"}
                        },
                        {'name': 'loki-data', 'emptyDir': {}},
                        {'name': 'tmp', 'emptyDir': {}}
                    ]
                }
            }
        }
    };
    if self.k8s_config.monitoring_storage_enabled {
        deployment['spec']['template']['metadata']['annotations'] = {
            'checksum/config': hashlib.md5(self._loki_config().encode()).hexdigest()[:12]
        };
    }
    return self._apply_requests(self._apply_storage(deployment, 'loki-data'), 'loki');
}

impl MonitoringDeployer._deploy_loki(
    app_name: str, namespace: str, apps_v1: any, core_v1: any
) {
    loki_name = f"{app_name}-loki";
    loki_sa_name = f"{loki_name}-sa";

    loki_config_yaml = self._loki_config();
    loki_configmap = {
        'apiVersion': 'v1',
        'kind': 'ConfigMap',
        'metadata': {
            'name': f"{loki_name}-config",
            'namespace': namespace,
            'labels': {'app': loki_name, 'managed': 'jac-scale'}
        },
        'data': {'loki.yaml': loki_config_yaml}
    };
    try {
        core_v1.read_namespaced_config_map(
            name=f"{loki_name}-config", namespace=namespace
        );
        core_v1.replace_namespaced_config_map(
            name=f"{loki_name}-config", namespace=namespace, body=loki_configmap
        );
    } except ApiException as e {
        if e.status == 404 {
            core_v1.create_namespaced_config_map(
                namespace=namespace, body=loki_configmap
            );
        } else {
            raise;
        }
    }

    loki_sa = {
        'apiVersion': 'v1',
        'kind': 'ServiceAccount',
        'metadata': {
            'name': loki_sa_name,
            'namespace': namespace,
            'labels': {'app': loki_name, 'managed': 'jac-scale'}
        },
        'automountServiceAccountToken': False
    };
    try {
        core_v1.read_namespaced_service_account(name=loki_sa_name, namespace=namespace);
    } except ApiException as e {
        if e.status == 404 {
            core_v1.create_namespaced_service_account(
                namespace=namespace, body=loki_sa
            );
        } else {
            raise;
        }
    }

    if self.k8s_config.monitoring_storage_enabled {
        self._ensure_data_pvc(
            apps_v1, core_v1, self._data_pvc(app_name, namespace, 'loki')
        );
    }
    loki_deployment = self._loki_deployment(app_name, namespace);
    try {
        apps_v1.patch_namespaced_deployment(
            name=loki_name, namespace=namespace, body=loki_deployment
        );
    } except ApiException as e {
        if e.status == 404 {
            apps_v1.create_namespaced_deployment(
                namespace=namespace, body=loki_deployment
            );
        } else {
            raise;
        }
    }

    loki_service = {
        'apiVersion': 'v1',
        'kind': 'Service',
        'metadata': {
            'name': f"{loki_name}-service",
            'namespace': namespace,
            'labels': {'app': loki_name, 'managed': 'jac-scale'}
        },
        'spec': {
            'type': 'ClusterIP',
            'selector': {'app': loki_name},
            'ports': [{'protocol': 'TCP', 'port': 3100, 'targetPort': 3100}]
        }
    };
    self.ensure_service(core_v1, f"{loki_name}-service", namespace, loki_service);

    if self.logger {
        self.logger.info(f"Loki deployed for '{app_name}'");
    }
}

impl MonitoringDeployer._alloy_config(app_name: str, namespace: str) -> str {
    loki_name = f"{app_name}-loki";
    loki_push_url = f"http://{loki_name}-service:3100/loki/api/v1/push";
    tempo_name = f"{app_name}-tempo";
    tempo_otlp_endpoint = f"{tempo_name}-service:4317";

    alloy_header = (
        "logging {\n" "  level  = \"info\"\n" "  format = \"logfmt\"\n" "}\n" "\n"
    );

    alloy_logs_lane = (
        "discovery.kubernetes \"pods\" {\n"
        "  role = \"pod\"\n"
        "  namespaces {\n"
        f"    names = [\"{namespace}\"]\n"
        "  }\n"
        "}\n"
        "\n"
        "discovery.relabel \"pods\" {\n"
        "  targets = discovery.kubernetes.pods.targets\n"
        "\n"
        "  rule {\n"
        "    source_labels = [\"__meta_kubernetes_pod_node_name\"]\n"
        "    target_label  = \"__host__\"\n"
        "  }\n"
        "\n"
        "  rule {\n"
        "    action = \"labelmap\"\n"
        "    regex  = \"__meta_kubernetes_pod_label_(.+)\"\n"
        "  }\n"
        "\n"
        "  rule {\n"
        "    source_labels = [\"__meta_kubernetes_namespace\"]\n"
        "    target_label  = \"namespace\"\n"
        "  }\n"
        "\n"
        "  rule {\n"
        "    source_labels = [\"__meta_kubernetes_pod_name\"]\n"
        "    target_label  = \"pod\"\n"
        "  }\n"
        "\n"
        "  rule {\n"
        "    source_labels = [\"__meta_kubernetes_pod_container_name\"]\n"
        "    target_label  = \"container\"\n"
        "  }\n"
        "\n"
        "  rule {\n"
        "    action        = \"replace\"\n"
        "    separator     = \"/\"\n"
        "    source_labels = [\n"
        "      \"__meta_kubernetes_pod_uid\",\n"
        "      \"__meta_kubernetes_pod_container_name\",\n"
        "    ]\n"
        "    target_label = \"__path__\"\n"
        "    replacement  = \"/var/log/pods/*$1/*.log\"\n"
        "  }\n"
        "}\n"
        "\n"
        "local.file_match \"pods\" {\n"
        "  path_targets = discovery.relabel.pods.output\n"
        "}\n"
        "\n"
        "loki.source.file \"pods\" {\n"
        "  targets    = local.file_match.pods.targets\n"
        "  forward_to = [loki.process.cri.receiver]\n"
        "}\n"
        "\n"
        "loki.process \"cri\" {\n"
        "  forward_to = [loki.write.default.receiver]\n"
        "\n"
        "  // Strip the containerd CRI wrapper (timestamp + stream + tag\n"
        "  // + content). After this stage the line body is whatever the\n"
        "  // app wrote to stdout.\n"
        "  stage.cri {}\n"
        "\n"
        "  // Lift top-level keys out of structured-JSON log lines.\n"
        "  // Non-JSON lines fall through unmolested (variables stay unset).\n"
        "  stage.json {\n"
        "    expressions = {\n"
        "      ts       = \"ts\",\n"
        "      level    = \"level\",\n"
        "      service  = \"service\",\n"
        "      trace_id = \"trace_id\",\n"
        "    }\n"
        "  }\n"
        "\n"
        "  // Use the app-emitted timestamp when present (defends against\n"
        "  // node clock skew); lines without a valid ts keep the agent's.\n"
        "  stage.timestamp {\n"
        "    source            = \"ts\"\n"
        "    format            = \"RFC3339Nano\"\n"
        "    action_on_failure = \"skip\"\n"
        "  }\n"
        "\n"
        "  // Promote bounded-cardinality fields to Loki labels. trace_id\n"
        "  // is deliberately NOT a label (one stream per request); query\n"
        "  // it via `{namespace=ns} | json | trace_id=\"...\"`.\n"
        "  stage.labels {\n"
        "    values = {\n"
        "      service = \"\",\n"
        "      level   = \"\",\n"
        "    }\n"
        "  }\n"
        "}\n"
        "\n"
        "loki.write \"default\" {\n"
        "  endpoint {\n"
        f"    url = \"{loki_push_url}\"\n"
        "  }\n"
        "}\n"
    );

    if not self.k8s_config.loki_enabled {
        alloy_logs_lane = "";
    }

    alloy_otel_lane = "";
    if self.k8s_config.tracing_enabled {
        alloy_otel_lane = (
            "\n"
            "otelcol.receiver.otlp \"default\" {\n"
            "  grpc { endpoint = \"0.0.0.0:4317\" }\n"
            "  http { endpoint = \"0.0.0.0:4318\" }\n"
            "  output {\n"
            "    traces = [otelcol.processor.batch.default.input]\n"
            "  }\n"
            "}\n"
            "\n"
            "otelcol.processor.batch \"default\" {\n"
            "  output {\n"
            "    traces = [otelcol.exporter.otlp.tempo.input]\n"
            "  }\n"
            "}\n"
            "\n"
            "otelcol.exporter.otlp \"tempo\" {\n"
            "  client {\n"
            f"    endpoint = \"{tempo_otlp_endpoint}\"\n"
            "    tls { insecure = true }\n"
            "  }\n"
            "}\n"
        );
    }

    return alloy_header + alloy_logs_lane + alloy_otel_lane;
}

impl MonitoringDeployer._deploy_alloy(
    app_name: str, namespace: str, apps_v1: any, core_v1: any
) {
    alloy_name = f"{app_name}-alloy";
    alloy_sa_name = f"{alloy_name}-sa";
    cluster_role_name = f"{namespace}-{alloy_name}";
    cluster_role_binding_name = f"{namespace}-{alloy_name}";
    rbac_v1 = client.RbacAuthorizationV1Api();
    alloy_config_river = self._alloy_config(app_name, namespace);
    config_hash = hashlib.md5(alloy_config_river.encode()).hexdigest()[:12];
    alloy_configmap = {
        'apiVersion': 'v1',
        'kind': 'ConfigMap',
        'metadata': {
            'name': f"{alloy_name}-config",
            'namespace': namespace,
            'labels': {'app': alloy_name, 'managed': 'jac-scale'}
        },
        'data': {'config.alloy': alloy_config_river}
    };
    try {
        core_v1.read_namespaced_config_map(
            name=f"{alloy_name}-config", namespace=namespace
        );
        core_v1.replace_namespaced_config_map(
            name=f"{alloy_name}-config", namespace=namespace, body=alloy_configmap
        );
    } except ApiException as e {
        if e.status == 404 {
            core_v1.create_namespaced_config_map(
                namespace=namespace, body=alloy_configmap
            );
        } else {
            raise;
        }
    }

    alloy_sa = {
        'apiVersion': 'v1',
        'kind': 'ServiceAccount',
        'metadata': {
            'name': alloy_sa_name,
            'namespace': namespace,
            'labels': {'app': alloy_name, 'managed': 'jac-scale'}
        }
    };
    try {
        core_v1.read_namespaced_service_account(
            name=alloy_sa_name, namespace=namespace
        );
    } except ApiException as e {
        if e.status == 404 {
            core_v1.create_namespaced_service_account(
                namespace=namespace, body=alloy_sa
            );
        } else {
            raise;
        }
    }

    cluster_role_body = {
        'apiVersion': 'rbac.authorization.k8s.io/v1',
        'kind': 'ClusterRole',
        'metadata': {
            'name': cluster_role_name,
            'labels': {'app': alloy_name, 'managed': 'jac-scale'}
        },
        'rules': [
            {
                'apiGroups': [''],
                'resources': [
                    'nodes',
                    'nodes/proxy',
                    'pods',
                    'namespaces',
                    'services',
                    'endpoints'
                ],
                'verbs': ['get', 'watch', 'list']
            }
        ]
    };
    try {
        rbac_v1.read_cluster_role(name=cluster_role_name);
    } except ApiException as e {
        if e.status == 404 {
            rbac_v1.create_cluster_role(body=cluster_role_body);
        } else {
            raise;
        }
    }

    crb_body = {
        'apiVersion': 'rbac.authorization.k8s.io/v1',
        'kind': 'ClusterRoleBinding',
        'metadata': {
            'name': cluster_role_binding_name,
            'labels': {'app': alloy_name, 'managed': 'jac-scale'}
        },
        'roleRef': {
            'apiGroup': 'rbac.authorization.k8s.io',
            'kind': 'ClusterRole',
            'name': cluster_role_name
        },
        'subjects': [
            {'kind': 'ServiceAccount', 'name': alloy_sa_name, 'namespace': namespace}
        ]
    };
    try {
        rbac_v1.read_cluster_role_binding(name=cluster_role_binding_name);
    } except ApiException as e {
        if e.status == 404 {
            rbac_v1.create_cluster_role_binding(body=crb_body);
        } else {
            raise;
        }
    }

    alloy_ports = [{'containerPort': 12345, 'name': 'http'}];
    if self.k8s_config.tracing_enabled {
        alloy_ports.append({'containerPort': 4317, 'name': 'otlp-grpc'});
        alloy_ports.append({'containerPort': 4318, 'name': 'otlp-http'});
    }

    alloy_daemonset = {
        'apiVersion': 'apps/v1',
        'kind': 'DaemonSet',
        'metadata': {
            'name': alloy_name,
            'namespace': namespace,
            'labels': {'app': alloy_name, 'managed': 'jac-scale'}
        },
        'spec': {
            'selector': {'matchLabels': {'app': alloy_name}},
            'template': {
                'metadata': {
                    'labels': {'app': alloy_name, 'managed': 'jac-scale'},
                    'annotations': {'checksum/config': config_hash}
                },
                'spec': {
                    'automountServiceAccountToken': True,
                    'serviceAccountName': alloy_sa_name,
                    'tolerations': [{'operator': 'Exists', 'effect': 'NoSchedule'}],
                    'securityContext': {'seccompProfile': {'type': 'RuntimeDefault'}},
                    'containers': [
                        {
                            'name': 'alloy',
                            'image': 'grafana/alloy:v1.6.0',
                            'securityContext': {
                                'runAsUser': 0,
                                'allowPrivilegeEscalation': False,
                                'capabilities': {'drop': ['ALL']}
                            },
                            'args': [
                                'run',
                                '--server.http.listen-addr=0.0.0.0:12345',
                                '--storage.path=/tmp/alloy',
                                '/etc/alloy/config.alloy'
                            ],
                            'ports': alloy_ports,
                            'volumeMounts': [
                                {'name': 'alloy-config-vol', 'mountPath': '/etc/alloy'},
                                {
                                    'name': 'varlogpods',
                                    'mountPath': '/var/log/pods',
                                    'readOnly': True
                                },
                                {
                                    'name': 'varlogcontainers',
                                    'mountPath': '/var/lib/docker/containers',
                                    'readOnly': True
                                }
                            ]
                        }
                    ],
                    'volumes': [
                        {
                            'name': 'alloy-config-vol',
                            'configMap': {'name': f"{alloy_name}-config"}
                        },
                        {'name': 'varlogpods', 'hostPath': {'path': '/var/log/pods'}},
                        {
                            'name': 'varlogcontainers',
                            'hostPath': {'path': '/var/lib/docker/containers'}
                        }
                    ]
                }
            }
        }
    };
    try {
        apps_v1.patch_namespaced_daemon_set(
            name=alloy_name, namespace=namespace, body=alloy_daemonset
        );
    } except ApiException as e {
        if e.status == 404 {
            apps_v1.create_namespaced_daemon_set(
                namespace=namespace, body=alloy_daemonset
            );
        } else {
            raise;
        }
    }

    if self.k8s_config.tracing_enabled {
        alloy_service = {
            'apiVersion': 'v1',
            'kind': 'Service',
            'metadata': {
                'name': f"{alloy_name}-service",
                'namespace': namespace,
                'labels': {'app': alloy_name, 'managed': 'jac-scale'}
            },
            'spec': {
                'type': 'ClusterIP',
                'selector': {'app': alloy_name},
                'ports': [
                    {
                        'name': 'otlp-grpc',
                        'protocol': 'TCP',
                        'port': 4317,
                        'targetPort': 4317
                    },
                    {
                        'name': 'otlp-http',
                        'protocol': 'TCP',
                        'port': 4318,
                        'targetPort': 4318
                    }
                ]
            }
        };
        self.ensure_service(core_v1, f"{alloy_name}-service", namespace, alloy_service);
    }

    if self.logger {
        self.logger.info(f"Alloy deployed for '{app_name}'");
    }
}

impl MonitoringDeployer.deploy(
    app_name: str, namespace: str, apps_v1: any, core_v1: any
) {
    if self.k8s_config.monitoring_enabled {
        if self.k8s_config.k8s_metrics_enabled {
            self._deploy_kube_state_metrics(app_name, namespace, apps_v1, core_v1);
            self._deploy_node_exporter(app_name, namespace, apps_v1, core_v1);
        }
        self._deploy_prometheus(app_name, namespace, apps_v1, core_v1);
    }
    if self.k8s_config.tracing_enabled {
        self._deploy_tempo(app_name, namespace, apps_v1, core_v1);
    }
    if self.k8s_config.loki_enabled {
        self._deploy_loki(app_name, namespace, apps_v1, core_v1);
    }

    if self.k8s_config.loki_enabled or self.k8s_config.tracing_enabled {
        self._deploy_alloy(app_name, namespace, apps_v1, core_v1);
    }
    if self.k8s_config.monitoring_enabled
        or self.k8s_config.loki_enabled
        or self.k8s_config.tracing_enabled {
        self._deploy_grafana(app_name, namespace, apps_v1, core_v1);
    }
}

impl MonitoringDeployer.destroy(
    app_name: str, namespace: str, apps_v1: any, core_v1: any
) {
    prometheus_name = f"{app_name}-prometheus";
    grafana_name = f"{app_name}-grafana";
    ksm_name = f"{app_name}-kube-state-metrics";
    ne_name = f"{app_name}-node-exporter";
    loki_name = f"{app_name}-loki";
    alloy_name = f"{app_name}-alloy";
    cluster_role_name = f"{namespace}-{ksm_name}";
    cluster_role_binding_name = f"{namespace}-{ksm_name}";
    prometheus_cluster_role_name = f"{namespace}-{prometheus_name}";

    delete_if_exists(
        apps_v1.delete_namespaced_deployment, prometheus_name, namespace, 'Deployment'
    );
    delete_if_exists(
        core_v1.delete_namespaced_persistent_volume_claim,
        f"{prometheus_name}-data",
        namespace,
        'PersistentVolumeClaim'
    );
    delete_if_exists(
        core_v1.delete_namespaced_service,
        f"{prometheus_name}-service",
        namespace,
        'Service'
    );
    try {
        core_v1.delete_namespaced_config_map(
            name=f"{prometheus_name}-config", namespace=namespace
        );
    } except ApiException as e {
        if e.status != 404 {
            raise;
        }
    }
    delete_k8s_secret(core_v1, namespace, f"{prometheus_name}-scrape-secret");
    try {
        core_v1.delete_namespaced_service_account(
            name=f"{prometheus_name}-sa", namespace=namespace
        );
    } except ApiException as e {
        if e.status != 404 {
            raise;
        }
    }

    delete_if_exists(
        apps_v1.delete_namespaced_deployment, ksm_name, namespace, 'Deployment'
    );
    delete_if_exists(
        core_v1.delete_namespaced_service, f"{ksm_name}-service", namespace, 'Service'
    );
    try {
        core_v1.delete_namespaced_service_account(
            name=f"{ksm_name}-sa", namespace=namespace
        );
    } except ApiException as e {
        if e.status != 404 {
            raise;
        }
    }

    rbac_v1 = client.RbacAuthorizationV1Api();
    try {
        rbac_v1.delete_cluster_role(name=cluster_role_name);
    } except ApiException as e {
        if e.status != 404 {
            raise;
        }
    }
    try {
        rbac_v1.delete_cluster_role_binding(name=cluster_role_binding_name);
    } except ApiException as e {
        if e.status != 404 {
            raise;
        }
    }

    try {
        rbac_v1.delete_cluster_role(name=prometheus_cluster_role_name);
    } except ApiException as e {
        if e.status != 404 {
            raise;
        }
    }
    try {
        rbac_v1.delete_cluster_role_binding(name=prometheus_cluster_role_name);
    } except ApiException as e {
        if e.status != 404 {
            raise;
        }
    }

    try {
        apps_v1.delete_namespaced_daemon_set(name=ne_name, namespace=namespace);
    } except ApiException as e {
        if e.status != 404 {
            raise;
        }
    }
    delete_if_exists(
        core_v1.delete_namespaced_service, f"{ne_name}-service", namespace, 'Service'
    );

    delete_if_exists(
        apps_v1.delete_namespaced_deployment, loki_name, namespace, 'Deployment'
    );
    delete_if_exists(
        core_v1.delete_namespaced_persistent_volume_claim,
        f"{loki_name}-data",
        namespace,
        'PersistentVolumeClaim'
    );
    delete_if_exists(
        core_v1.delete_namespaced_service, f"{loki_name}-service", namespace, 'Service'
    );
    try {
        core_v1.delete_namespaced_config_map(
            name=f"{loki_name}-config", namespace=namespace
        );
    } except ApiException as e {
        if e.status != 404 {
            raise;
        }
    }
    try {
        core_v1.delete_namespaced_service_account(
            name=f"{loki_name}-sa", namespace=namespace
        );
    } except ApiException as e {
        if e.status != 404 {
            raise;
        }
    }

    try {
        apps_v1.delete_namespaced_daemon_set(name=alloy_name, namespace=namespace);
    } except ApiException as e {
        if e.status != 404 {
            raise;
        }
    }
    try {
        core_v1.delete_namespaced_config_map(
            name=f"{alloy_name}-config", namespace=namespace
        );
    } except ApiException as e {
        if e.status != 404 {
            raise;
        }
    }
    try {
        core_v1.delete_namespaced_service_account(
            name=f"{alloy_name}-sa", namespace=namespace
        );
    } except ApiException as e {
        if e.status != 404 {
            raise;
        }
    }

    delete_if_exists(
        core_v1.delete_namespaced_service, f"{alloy_name}-service", namespace, 'Service'
    );
    alloy_cr_name = f"{namespace}-{alloy_name}";
    try {
        rbac_v1.delete_cluster_role(name=alloy_cr_name);
    } except ApiException as e {
        if e.status != 404 {
            raise;
        }
    }
    try {
        rbac_v1.delete_cluster_role_binding(name=alloy_cr_name);
    } except ApiException as e {
        if e.status != 404 {
            raise;
        }
    }

    tempo_name = f"{app_name}-tempo";
    delete_if_exists(
        apps_v1.delete_namespaced_deployment, tempo_name, namespace, 'Deployment'
    );
    delete_if_exists(
        core_v1.delete_namespaced_persistent_volume_claim,
        f"{tempo_name}-data",
        namespace,
        'PersistentVolumeClaim'
    );
    delete_if_exists(
        core_v1.delete_namespaced_service, f"{tempo_name}-service", namespace, 'Service'
    );
    try {
        core_v1.delete_namespaced_config_map(
            name=f"{tempo_name}-config", namespace=namespace
        );
    } except ApiException as e {
        if e.status != 404 {
            raise;
        }
    }
    try {
        core_v1.delete_namespaced_service_account(
            name=f"{tempo_name}-sa", namespace=namespace
        );
    } except ApiException as e {
        if e.status != 404 {
            raise;
        }
    }

    delete_if_exists(
        apps_v1.delete_namespaced_deployment, grafana_name, namespace, 'Deployment'
    );
    delete_if_exists(
        core_v1.delete_namespaced_service,
        f"{grafana_name}-service",
        namespace,
        'Service'
    );
    for cm_name in [
        f"{grafana_name}-datasources",
        f"{grafana_name}-dashboard-provider",
        f"{grafana_name}-dashboard"
    ] {
        try {
            core_v1.delete_namespaced_config_map(name=cm_name, namespace=namespace);
        } except ApiException as e {
            if e.status != 404 {
                raise;
            }
        }
    }
    delete_k8s_secret(core_v1, namespace, f"{grafana_name}-secret");
    delete_if_exists(
        core_v1.delete_namespaced_service_account,
        f"{prometheus_name}-sa",
        namespace,
        'ServiceAccount'
    );
    delete_if_exists(
        core_v1.delete_namespaced_service_account,
        f"{grafana_name}-sa",
        namespace,
        'ServiceAccount'
    );

    if self.logger {
        self.logger.info(f"Monitoring stack destroyed for '{app_name}'");
    }
}

impl MonitoringDeployer._data_parts -> list[str] {
    cfg = self.k8s_config;
    return [
        part
        for (part, deployed) in [
            ('prometheus', cfg.monitoring_enabled),
            ('loki', cfg.loki_enabled),
            ('tempo', cfg.tracing_enabled)
        ]
        if deployed
    ];
}

impl MonitoringDeployer._storage_problems -> list[str] {
    cfg = self.k8s_config;
    parts: list[str] = self._data_parts();
    problems: list[str] = [];
    for part in parts {
        key: str = f"{part}_storage";
        size: any = getattr(cfg, key);
        if not isinstance(size, str)
            or re.fullmatch(r'[0-9]+(Ki|Mi|Gi|Ti|Pi|Ei|k|M|G|T|P|E)?', size.strip())
                is None {
            problems.append(
                f"[scale.monitoring] {key} = {size!r} is not a whole-number "
                "Kubernetes quantity in quotes, such as \"10Gi\""
            );
        } elif parse_storage_quantity(size) < 1024 ** 3 {
            problems.append(f"[scale.monitoring] {key} = '{size}' is below 1Gi");
        }
    }
    if 'loki' in parts {
        kept: any = cfg.loki_retention;
        hours: int = 0;
        if isinstance(kept, str) {
            period = re.fullmatch(r'([0-9]{1,6})([hdw])', kept.strip());
            if period {
                hours = int(period.group(1))
                    * {'h': 1, 'd': 24, 'w': 168}[period.group(2)];
            }
        }
        if hours < 24 {
            problems.append(
                f"[scale.monitoring] loki_retention = {kept!r} must be hours, days "
                "or weeks in quotes and at least 24h, such as \"168h\" or \"7d\""
            );
        }
    }
    return problems;
}

impl MonitoringDeployer._storage_class_problem(classes: dict[str, bool]) -> str {
    wanted: str = self.k8s_config.monitoring_storage_class;
    if wanted and wanted not in classes {
        return (
            f"[scale.monitoring] storage_class = '{wanted}' is not a StorageClass "
            "on this cluster"
        );
    }
    if not wanted and not any(classes.values()) {
        return (
            "[scale.monitoring] storage_enabled needs a default StorageClass on "
            "this cluster, or storage_class set to one that exists"
        );
    }
    return "";
}

impl MonitoringDeployer._claims_to_make(
    app_name: str, existing: set[str]
) -> list[str] {
    return [
        f"{app_name}-{part}-data"
        for part in self._data_parts()
        if f"{app_name}-{part}-data" not in existing
    ];
}

impl MonitoringDeployer._storage_unchecked(reason: any) -> None {
    if self.logger {
        self.logger.warn(
            "Could not check the monitoring storage class before deploying "
            f"({reason}). A claim on a class the cluster does not have stays Pending."
        );
    }
}

impl MonitoringDeployer._existing_data_claims(
    core_v1: any, app_name: str, namespace: str
) -> (set[str] | None) {
    found: set[str] = set();
    try {
        for part in self._data_parts() {
            name: str = f"{app_name}-{part}-data";
            try {
                core_v1.read_namespaced_persistent_volume_claim(
                    name=name, namespace=namespace
                );
                found.add(name);
            } except ApiException as e {
                if e.status != 404 {
                    raise;
                }
            }
        }
    } except ApiException as e {
        self._storage_unchecked(e.reason);
        return None;
    } except HTTPError as e {
        self._storage_unchecked(e);
        return None;
    }
    return found;
}

impl MonitoringDeployer._storage_classes(storage_v1: any) -> (dict[str, bool] | None) {
    classes: dict[str, bool] = {};
    try {
        for sc in storage_v1.list_storage_class().items {
            notes: dict[str, str] = sc.metadata.annotations or {};
            classes[sc.metadata.name] = 'true'
                in [
                    notes.get('storageclass.kubernetes.io/is-default-class'),
                    notes.get('storageclass.beta.kubernetes.io/is-default-class')
                ];
        }
    } except ApiException as e {
        self._storage_unchecked(e.reason);
        return None;
    } except HTTPError as e {
        self._storage_unchecked(e);
        return None;
    }
    return classes;
}

impl MonitoringDeployer._cluster_storage_problem(
    app_name: str, namespace: str, core_v1: any, storage_v1: any
) -> str {
    existing = self._existing_data_claims(core_v1, app_name, namespace);
    if existing is None or not self._claims_to_make(app_name, existing) {
        return "";
    }
    classes = self._storage_classes(storage_v1);
    return "" if classes is None else self._storage_class_problem(classes);
}

impl MonitoringDeployer._claim_size(
    capacity: (str | None), requested: (str | None), asked: str
) -> str {
    readable: dict[str, int] = {};
    for size in [capacity, requested, asked] {
        try {
            readable[str(size)] = parse_storage_quantity(str(size));
        } except ValueError {
            continue;
        }
    }
    if str(capacity) in readable {
        return str(capacity);
    }
    smallest: str = asked;
    for size in [str(requested), asked] {
        if size in readable
            and (smallest not in readable or readable[size] < readable[smallest]) {
            smallest = size;
        }
    }
    return smallest;
}

impl MonitoringDeployer._object_store_written -> dict[str, str] {
    found: dict[str, str] = {};
    for key in [
        'object_store',
        'object_store_bucket',
        'object_store_region',
        'object_store_endpoint_url',
        'object_store_prefix',
        'object_store_secret'
    ] {
        value: any = getattr(self.k8s_config, f"monitoring_{key}");
        found[key] = '' if value is None else str(value).strip();
    }
    return found;
}

impl MonitoringDeployer._object_store -> dict[str, str] {
    found: dict[str, str] = self._object_store_written();
    return found if found['object_store'] else {};
}

impl MonitoringDeployer._warn_object_store_unused -> None {
    written: dict[str, str] = self._object_store_written();
    unused: list[str] = [
        key
        for (key, value) in written.items()
        if value
    ];
    if written['object_store']
        or not unused
        or 'tempo' not in self._data_parts()
        or not self.logger {
        return;
    }
    self.logger.warn(
        f"[scale.monitoring] {', '.join(unused)} set while object_store is empty, so "
        "nothing is written to a bucket: Tempo keeps its trace blocks on its own "
        "disk. Set object_store = \"s3\" to turn the bucket on."
    );
}

impl MonitoringDeployer._object_store_problems -> list[str] {
    store: dict[str, str] = self._object_store();
    if not store or 'tempo' not in self._data_parts() {
        return [];
    }
    if store['object_store'] != 's3' {
        return [
            f"[scale.monitoring] object_store = {store['object_store']!r} must be "
            "\"s3\" or left empty"
        ];
    }
    forms: dict[str, tuple[str, str]] = {
        'object_store_bucket': (
            r'[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]',
            'the name of a bucket, such as "acme-observability"'
        ),
        'object_store_region': (r'[a-z0-9-]+', 'a region, such as "us-east-2"'),
        'object_store_endpoint_url': (
            r'https?://[A-Za-z0-9.-]+(:[0-9]{1,5})?',
            'a URL with its scheme and no path, such as "http://store.svc:9000"'
        ),
        'object_store_prefix': (
            r'[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*',
            'a folder with no slash at either end, such as "team/dev"'
        ),
        'object_store_secret': (
            r'[a-z0-9]([a-z0-9.-]{0,251}[a-z0-9])?',
            'the name of a Secret, such as "observability-s3"'
        )
    };
    problems: list[str] = [];
    for (key, (form, wanted)) in forms.items() {
        text: str = store[key];
        if (text or key == 'object_store_bucket')
            and re.fullmatch(form, text) is None {
            problems.append(f"[scale.monitoring] {key} = {text!r} must be {wanted}");
        }
    }
    if not store['object_store_region'] and not store['object_store_endpoint_url'] {
        problems.append(
            "[scale.monitoring] object_store_region is needed to find the bucket, "
            "unless object_store_endpoint_url names a store that is not AWS"
        );
    }
    if not self.k8s_config.monitoring_storage_enabled {
        problems.append(
            "[scale.monitoring] object_store needs storage_enabled = true: what is "
            "not yet written to the bucket is kept on the volume"
        );
    }
    return problems;
}

impl MonitoringDeployer._object_store_secret_problem(
    namespace: str, core_v1: any
) -> str {
    name: str = self._object_store().get('object_store_secret', '');
    if not name or 'tempo' not in self._data_parts() {
        return "";
    }
    try {
        found = core_v1.read_namespaced_secret(name=name, namespace=namespace);
    } except ApiException as e {
        if e.status != 404 {
            self._object_store_secret_unread(
                name, e.reason, "checked before deploying"
            );
            return "";
        }
        return (
            f"[scale.monitoring] object_store_secret names the Secret {name!r}, "
            f"which is not in the namespace {namespace!r}. Create it first, with "
            "AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY in it"
        );
    } except HTTPError as e {
        self._object_store_secret_unread(name, e, "checked before deploying");
        return "";
    }
    missing: list[str] = [
        key
        for key in ['AWS_ACCESS_KEY_ID', 'AWS_SECRET_ACCESS_KEY']
        if key not in (found.data or {})
    ];
    if not missing {
        return "";
    }
    return (
        f"[scale.monitoring] object_store_secret names the Secret {name!r}, "
        f"which has no {' or '.join(missing)}"
    );
}

impl MonitoringDeployer._object_store_secret_version(
    namespace: str, core_v1: any
) -> str {
    name: str = self._object_store().get('object_store_secret', '');
    if not name {
        return "";
    }
    try {
        found = core_v1.read_namespaced_secret(name=name, namespace=namespace);
    } except ApiException as e {
        if e.status != 403 {
            raise;
        }
        self._object_store_secret_unread(
            name, e.reason, "read, so keys rotated in it will not restart Tempo"
        );
        return "";
    }
    return str(found.metadata.resource_version or "");
}

impl MonitoringDeployer._object_store_secret_unread(
    name: str, reason: any, what: str
) -> None {
    if self.logger {
        self.logger.warn(
            f"The Secret {name!r} that [scale.monitoring] object_store_secret names "
            f"could not be {what} ({reason}). If it is missing or lacks a key, "
            "Tempo's new pod cannot start."
        );
    }
}

impl MonitoringDeployer._requests(part: str) -> dict[str, str] {
    found: dict[str, str] = {};
    for resource in ['cpu', 'memory'] {
        value: any = getattr(self.k8s_config, f"{part}_{resource}_request");
        text: str = '' if value is None else str(value).strip();
        if text {
            found[resource] = text;
        }
    }
    return found;
}

impl MonitoringDeployer._request_problems -> list[str] {
    forms: dict[str, tuple[str, str]] = {
        'cpu': (
            r'[0-9]+m|[0-9]+(\.[0-9]{1,3})?',
            'cores or millicores, such as "100m" or "0.5"'
        ),
        'memory': (
            r'[0-9]+(Ki|Mi|Gi|Ti|k|M|G|T)',
            'a whole number with a unit in quotes, such as "768Mi"'
        )
    };
    problems: list[str] = [];
    for part in self._data_parts() {
        for (resource, text) in self._requests(part).items() {
            (form, wanted) = forms[resource];
            if re.fullmatch(form, text) is None {
                problems.append(
                    f"[scale.monitoring] {part}_{resource}_request = {text!r} "
                    f"must be {wanted}"
                );
            }
        }
    }
    return problems;
}

impl MonitoringDeployer._apply_requests(
    deployment: dict[str, any], part: str
) -> dict[str, any] {
    requests: dict[str, str] = self._requests(part);
    if requests {
        deployment['spec']['template']['spec']['containers'][0]['resources'] = {
            'requests': requests
        };
    }
    return deployment;
}

impl MonitoringDeployer._apply_storage(
    deployment: dict[str, any], volume: str
) -> dict[str, any] {
    on: bool = self.k8s_config.monitoring_storage_enabled;
    pod: dict[str, any] = deployment['spec']['template']['spec'];
    container: dict[str, any] = pod['containers'][0];
    deployment['spec']['strategy'] = (
        {'type': 'Recreate', 'rollingUpdate': None} if on else {'type': 'RollingUpdate'}
    );
    pod['securityContext']['fsGroup'] = (
        container['securityContext']['runAsUser'] if on else None
    );
    pod['securityContext']['fsGroupChangePolicy'] = 'OnRootMismatch' if on else None;
    if 'livenessProbe' in container {
        container['startupProbe'] = (
            {
                'httpGet': container['livenessProbe']['httpGet'],
                'periodSeconds': 10,
                'failureThreshold': 60
            }
                if on
                else None
        );
    }
    for vol in pod['volumes'] {
        if vol['name'] == volume {
            vol['emptyDir'] = None if on else {};
            vol['persistentVolumeClaim'] = (
                {'claimName': f"{deployment['metadata']['name']}-data"} if on else None
            );
        }
    }
    return deployment;
}

impl MonitoringDeployer._data_pvc(
    app_name: str, namespace: str, component: str
) -> dict[str, any] {
    cfg = self.k8s_config;
    holder: str = f"{app_name}-{component}";
    spec: dict[str, any] = {
        'accessModes': ['ReadWriteOnce'],
        'resources': {
            'requests': {
                'storage': {
                    'prometheus': cfg.prometheus_storage,
                    'loki': cfg.loki_storage,
                    'tempo': cfg.tempo_storage
                }[component].strip()
            }
        }
    };
    if cfg.monitoring_storage_class {
        spec['storageClassName'] = cfg.monitoring_storage_class;
    }
    return {
        'apiVersion': 'v1',
        'kind': 'PersistentVolumeClaim',
        'metadata': {
            'name': f"{holder}-data",
            'namespace': namespace,
            'labels': {
                'app': holder,
                'managed': 'jac-scale',
                'jac-scale.role': 'monitoring-data',
                'jac-scale.owner': k8s_safe_name(app_name)
            }
        },
        'spec': spec
    };
}

impl MonitoringDeployer._ensure_data_pvc(
    apps_v1: any, core_v1: any, manifest: dict[str, any]
) -> str {
    name: str = manifest['metadata']['name'];
    namespace: str = manifest['metadata']['namespace'];
    asked: str = manifest['spec']['resources']['requests']['storage'];
    try {
        claim = core_v1.read_namespaced_persistent_volume_claim(
            name=name, namespace=namespace
        );
    } except ApiException as e {
        if e.status != 404 {
            raise;
        }
        core_v1.create_namespaced_persistent_volume_claim(
            namespace=namespace, body=manifest
        );
        return asked;
    }
    if claim.metadata.deletion_timestamp is not None {
        delete_if_exists(
            apps_v1.delete_namespaced_deployment,
            manifest['metadata']['labels']['app'],
            namespace,
            'Deployment'
        );
        wait_until_deleted(
            lambda { core_v1.read_namespaced_persistent_volume_claim(
                name, namespace
            ); },
            f"PVC '{name}'"
        );
        core_v1.create_namespaced_persistent_volume_claim(
            namespace=namespace, body=manifest
        );
        return asked;
    }
    refused: str = "";
    try {
        resize_pvc_if_needed(core_v1, namespace, name, asked);
    } except ValueError as e {
        refused = str(e);
    } except ApiException as e {
        refused = f"{e.reason} {str(e.body or '')[:300]}".strip();
    }
    if refused and self.logger {
        self.logger.warn(
            f"Monitoring data claim '{name}' was not resized to {asked}: {refused}"
        );
    }
    capacity: dict[str, str] = (claim.status.capacity if claim.status else None) or {};
    return self._claim_size(
        capacity.get('storage'), claim.spec.resources.requests.get('storage'), asked
    );
}
