impl _http_activation_nested_schema(cluster_scoped: bool = False) -> dict[str, any] {
    fields = {
        "enabled": {
            "type": "bool",
            "default": False,
            "description": "Master switch. Off by default."
        },
        "min_replicas": {
            "type": "int",
            "default": 0,
            "description": "Replica floor while inactive. 0 enables true scale-to-zero."
        },
        "max_replicas": {
            "type": "int",
            "default": 1,
            "description": "Replica ceiling once activated."
        },
        "polling_interval": {
            "type": "int",
            "default": 30,
            "description": "How often KEDA evaluates the HTTP scaling metric, in seconds."
        },
        "cooldown_period": {
            "type": "int",
            "default": 300,
            "description": "Seconds of inactivity before scaling back to min_replicas."
        },
        "initial_cooldown_period": {
            "type": "int",
            "default": 0,
            "description": "Seconds after the ScaledObject is created before the target may scale to min_replicas. A new target has served no request yet, so with 0 KEDA scales it down at once."
        },
        "target_port": {
            "type": "int",
            "default": None,
            "description": "Container port on the target's own generated Service. Exactly one of target_port/target_port_name must be set when enabled."
        },
        "target_port_name": {
            "type": "string",
            "default": None,
            "description": "Named container port on the target's own generated Service, as an alternative to target_port."
        },
        "concurrency_target": {
            "type": "int",
            "default": None,
            "description": "In-flight-request concurrency target. Exactly one of concurrency_target/request_rate_target must be set when enabled."
        },
        "request_rate_target": {
            "type": "int",
            "default": None,
            "description": "Requests-per-window target, as an alternative to concurrency_target."
        },
        "request_rate_window": {
            "type": "string",
            "default": "1m",
            "description": "Window duration for request_rate_target."
        },
        "request_rate_granularity": {
            "type": "string",
            "default": "1s",
            "description": "Sampling granularity for request_rate_target."
        },
        "cold_start_status_code": {
            "type": "int",
            "default": 503,
            "description": "HTTP status the interceptor returns while the target cold-starts, if a placeholder response is configured."
        },
        "cold_start_body": {
            "type": "string",
            "default": None,
            "description": "Static placeholder response body served while the target cold-starts."
        },
        "cold_start_body_config_map": {
            "type": "dict",
            "default": None,
            "description": "ConfigMap reference to source the placeholder response body from, as an alternative to cold_start_body."
        },
        "cold_start_headers": {
            "type": "dict",
            "default": {},
            "description": "Extra headers on the placeholder response."
        },
        "cold_start_fallback_service": {
            "type": "string",
            "default": None,
            "description": "Service name to forward requests to while the target cold-starts, as an alternative to a static placeholder response."
        },
        "cold_start_fallback_port": {
            "type": "int",
            "default": None,
            "description": "Port on cold_start_fallback_service."
        },
        "timeout_readiness": {
            "type": "string",
            "default": None,
            "description": "Duration (e.g. \"30s\") the interceptor waits for the target to become ready after scaling up."
        },
        "timeout_request": {
            "type": "string",
            "default": None,
            "description": "Duration the interceptor waits for the forwarded request to complete."
        },
        "timeout_response_header": {
            "type": "string",
            "default": None,
            "description": "Duration the interceptor waits for response headers from the target."
        },
        "scale_target_kind": {
            "type": "string",
            "default": "Deployment",
            "description": "Kind of the scale target. Deployment/StatefulSet work directly; other kinds require scale_target_plural."
        },
        "scale_target_api_version": {
            "type": "string",
            "default": "apps/v1",
            "description": "apiVersion of the scale target, used when scale_target_plural is set for a custom-resource target."
        },
        "scale_target_plural": {
            "type": "string",
            "default": None,
            "description": "Plural resource name for a custom-resource scale target (e.g. \"rollouts\"), enabling existence validation before writing anything."
        },
        "rules": {
            "type": "list",
            "default": [],
            "description": "[[...rules]] array-of-tables. Each entry: hosts (list[str]), paths (list[str]), headers (list of {name, value?}). Fields within one rule are AND'd; separate rules are OR'd. At least one rule is required -- leaving this empty raises an error at build time, since no traffic would ever match and the target would never wake. Use hosts = [\"*\"] for an explicit catch-all."
        }
    };
    if cluster_scoped {
        fields["interceptor_service_address"] = {
            "type": "string",
            "default": KEDA_INTERCEPTOR_SERVICE_ADDRESS,
            "description": "host:port of the KEDA HTTP Add-on interceptor proxy Service that activated apps are routed through. Cluster-wide, so it is read from this block only, never from a per-app override. Change it when the Add-on is installed outside the default `keda` namespace."
        };
    }
    return fields;
}

impl app_scale_schema -> dict[str, any] {
    return {
        "rpc_timeout": {
            "type": "float",
            "default": 10.0,
            "description": "App-to-app RPC call timeout in seconds. Unset on an HTTP-activated app, it is 300 so a call can wait out a cold wake."
        },
        "http_forward_timeout": {
            "type": "float",
            "default": 30.0,
            "description": "Gateway-to-app forward timeout in seconds. Unset on an HTTP-activated app, it is at least 300 so a request can wait out a cold wake."
        },
        "replicas": {
            "type": "int",
            "default": 1,
            "description": "K8s Deployment.spec.replicas"
        },
        "cpu_request": {
            "type": "string",
            "default": None,
            "description": "K8s container CPU request, e.g. '100m'"
        },
        "cpu_limit": {
            "type": "string",
            "default": None,
            "description": "K8s container CPU limit, e.g. '2000m'"
        },
        "memory_request": {
            "type": "string",
            "default": None,
            "description": "K8s container memory request, e.g. '128Mi'"
        },
        "memory_limit": {
            "type": "string",
            "default": None,
            "description": "K8s container memory limit, e.g. '4Gi'"
        },
        "env": {
            "type": "dict",
            "default": {},
            "description": "Extra container env vars merged with the auto-set JAC_SV_NAME, JAC_SV_FILE and JAC_APP_<PEER>_URL"
        },
        "read_cache": {
            "type": "bool",
            "default": False,
            "description": "Cache bridged calls whose provider endpoint declares no effects, invalidated when an effectful call to the same provider goes through"
        },
        "workers": {
            "type": "string",
            "default": None,
            "description": "Worker processes for this app's pods (overrides [serve.workers] count). 'auto' sizes from the pod's CPU quota. A CPU-bound app on a 2-core limit wants 2; an I/O-bound one is fine at 1."
        },
        "threads": {
            "type": "string",
            "default": None,
            "description": "Sync-handler threads per worker for this app's pods (overrides [serve.workers] threads)."
        },
        "hpa": {
            "type": "dict",
            "default": {},
            "description": "Autoscaler settings for this app",
            "nested": {
                "enabled": {
                    "type": "bool",
                    "default": True,
                    "description": "Emit an HPA/ScaledObject for this app"
                },
                "min": {"type": "int", "default": 1, "description": "Minimum replicas"},
                "max": {"type": "int", "default": 3, "description": "Maximum replicas"},
                "cpu_target": {
                    "type": "int",
                    "default": 50,
                    "description": "CPU utilization target percent"
                },
                "memory_target": {
                    "type": "int",
                    "default": 80,
                    "description": "Memory utilization target percent (of the memory request)"
                },
                "behavior": {
                    "type": "dict",
                    "default": {},
                    "description": "Raw HPA behavior fragment deep-merged over generated defaults"
                }
            }
        },
        "pdb": {
            "type": "dict",
            "default": {},
            "description": "PodDisruptionBudget settings for this app",
            "nested": {
                "enabled": {
                    "type": "bool",
                    "default": True,
                    "description": "Emit a PDB for this app"
                },
                "max_unavailable": {
                    "type": "int",
                    "default": 1,
                    "description": "PDB maxUnavailable. A budget that permits evicting every replica protects nothing, so no PDB is emitted when this is at or above the app's replica floor (hpa.min, or replicas when the HPA is off)."
                },
                "min_available": {
                    "type": "int",
                    "default": None,
                    "description": "PDB minAvailable. Set it to keep a floor of healthy pods through voluntary disruption; it wins over max_unavailable."
                }
            }
        },
        "deployment_overlay": {
            "type": "dict",
            "default": {},
            "description": "Raw Deployment-manifest fragment merged into the generated manifest: maps merge recursively, lists whose members all carry `name` merge by that name, anything else replaces; identity fields are reasserted after the merge"
        },
        "triggers": {
            "type": "list",
            "default": [],
            "description": "(KEDA only) Per-app event-driven trigger dicts: `type`, `metadata`, optional `name`, optional `auth.secret_refs`. Requires autoscaler_engine = \"keda\" in [scale.kubernetes]."
        },
        "http_activation": {
            "type": "dict",
            "default": {},
            "description": "(KEDA HTTP Add-on only) Per-app HTTP scale-to-zero activation. Same keys as [scale.kubernetes.http_activation]; the target Service is always this app's own generated Service. Falls back to [scale.kubernetes.http_activation]'s values for any key left unset.",
            "nested": _http_activation_nested_schema()
        }
    };
}

impl JacScalePluginConfig.get_plugin_metadata -> dict[str, any] {
    return {
        "name": "scale",
        "version": "0.1.0",
        "description": "Jac Scale - Deploy and scale Jac applications with Kubernetes"
    };
}

impl JacScalePluginConfig.get_config_schema -> dict[str, any] {
    return {
        "section": "scale",
        "options": {
            "sso": {
                "type": "dict",
                "default": {},
                "description": "SSO authentication configuration",
                "nested": {
                    "host": {
                        "type": "string",
                        "default": "http://localhost:8000",
                        "description": "SSO callback host URL"
                    },
                    "client_auth_callback_url": {
                        "type": "string",
                        "default": "",
                        "description": "Client-side URL the SSO flow redirects back to after provider auth"
                    },
                    "google": {
                        "type": "dict",
                        "default": {},
                        "description": "Google OAuth configuration",
                        "nested": {
                            "client_id": {
                                "type": "string",
                                "default": "",
                                "description": "Google OAuth client ID"
                            },
                            "client_secret": {
                                "type": "string",
                                "default": "",
                                "description": "Google OAuth client secret"
                            },
                            "scopes": {
                                "type": "list",
                                "default": [],
                                "description": "Extra scopes a signed-in user may grant when connecting Google for API access"
                            }
                        }
                    },
                    "apple": {
                        "type": "dict",
                        "default": {},
                        "description": "Apple OAuth configuration",
                        "nested": {
                            "client_id": {
                                "type": "string",
                                "default": "",
                                "description": "Apple OAuth client ID"
                            },
                            "client_secret": {
                                "type": "string",
                                "default": "",
                                "description": "Apple OAuth client secret"
                            },
                            "scopes": {
                                "type": "list",
                                "default": [],
                                "description": "Extra scopes a signed-in user may grant when connecting Apple for API access"
                            }
                        }
                    },
                    "github": {
                        "type": "dict",
                        "default": {},
                        "description": "GitHub OAuth configuration",
                        "nested": {
                            "client_id": {
                                "type": "string",
                                "default": "",
                                "description": "GitHub OAuth client ID"
                            },
                            "client_secret": {
                                "type": "string",
                                "default": "",
                                "description": "GitHub OAuth client secret"
                            },
                            "scopes": {
                                "type": "list",
                                "default": [],
                                "description": "Extra scopes a signed-in user may grant when connecting GitHub for API access"
                            }
                        }
                    },
                    "firebase": {
                        "type": "dict",
                        "default": {},
                        "description": "Firebase auth configuration",
                        "nested": {
                            "project_id": {
                                "type": "string",
                                "default": "",
                                "description": "Firebase project id (also honored via env)"
                            }
                        }
                    }
                }
            },
            "database": {
                "type": "dict",
                "default": {},
                "description": "Database connection configuration",
                "nested": {
                    "url": {
                        "type": "string",
                        "default": None,
                        "description": "Postgres connection URL (postgresql://user:pass@host:port/db) for this process, also honored via the JAC_DB_URL env var, which wins at runtime. Setting it here (not via the env var) also makes a deploy of this app point at that database instead of provisioning one; [scale.kubernetes] database_mode overrides that."
                    },
                    "deploy_mode": {
                        "type": "string",
                        "default": "image",
                        "description": "How the k8s target runs Postgres: 'image' (official postgres image), 'embedded' (the app's jac image running `jac db serve`), or implicit 'external' when url is set."
                    },
                    "postgres_image": {
                        "type": "string",
                        "default": "postgres:18",
                        "description": "Image used in deploy_mode='image'."
                    },
                    "postgres_storage": {
                        "type": "string",
                        "default": None,
                        "description": "PVC size for the provisioned Postgres StatefulSet. When unset, keeps an existing volume's size; new volumes use 2Gi. Explicit sizes must be valid Kubernetes quantities, e.g. 10Gi."
                    }
                }
            },
            "kubernetes": {
                "type": "dict",
                "default": {},
                "description": "Kubernetes deployment configuration",
                "nested": {
                    "app_name": {
                        "type": "string",
                        "default": None,
                        "description": "Application name for Kubernetes resources. Defaults to a k8s-safe slug of [project].name when unset, or 'jaseci' if no project name is usable"
                    },
                    "namespace": {
                        "type": "string",
                        "default": "default",
                        "description": "Kubernetes namespace for deployment"
                    },
                    "container_port": {
                        "type": "int",
                        "default": 8000,
                        "description": "Container port for the application"
                    },
                    "database_mode": {
                        "type": "string",
                        "default": "auto",
                        "description": "What database the DEPLOYED app gets: 'provision' (a per-app Postgres owned by jac), 'external' (point it at database_url, or [scale.database] url), 'none' (wire no database at all), or 'auto' (external when a url is configured, otherwise provision). The deploying process's own JAC_DB_URL is never consulted."
                    },
                    "database_url": {
                        "type": "string",
                        "default": "",
                        "description": "Connection URL handed to the deployed app in external mode. Highest precedence, above [scale.database] url. A bare Kubernetes service name is namespace-relative: set database_namespace, or write the fully qualified <service>.<namespace>.svc.cluster.local host."
                    },
                    "database_namespace": {
                        "type": "string",
                        "default": "",
                        "description": "Namespace that runs the external database service, used to qualify a bare service name in the url when the app deploys into a different namespace. Defaults to the deploying pod's own namespace when it can be detected."
                    },
                    "postgres_enabled": {
                        "type": "bool",
                        "default": True,
                        "description": "Deprecated, use database_mode. false maps to database_mode = 'none'; true is ignored because it cannot distinguish provisioning from pointing at an external database."
                    },
                    "autoscaler_engine": {
                        "type": "string",
                        "default": "hpa",
                        "description": "Autoscaler engine to use. Built-in: 'hpa' (default, CPU/memory only) or 'keda' (event-driven, supports scale-to-zero). External plugins can register additional engines via AutoscalerFactory.register()."
                    },
                    "min_replicas": {
                        "type": "int",
                        "default": 1,
                        "description": "Minimum pod replicas for the autoscaler."
                    },
                    "max_replicas": {
                        "type": "int",
                        "default": 3,
                        "description": "Maximum pod replicas for the autoscaler."
                    },
                    "revision_history_limit": {
                        "type": "int",
                        "default": 10,
                        "description": "How many superseded ReplicaSets Kubernetes keeps per Deployment, which is how far back a rollback can reach. 0 keeps no history and makes a rollback impossible."
                    },
                    "cpu_utilization_target": {
                        "type": "int",
                        "default": 50,
                        "description": "CPU utilization percentage for the HPA cpu trigger (engine='hpa') or the KEDA cpu trigger when no explicit cpu trigger is listed. Ignored when engine='keda' and at least one non-cpu trigger is configured without a cpu trigger."
                    },
                    "memory_utilization_target": {
                        "type": "int",
                        "default": 80,
                        "description": "Memory utilization percentage (of the container memory request) for the default memory trigger, so pods scale out before hitting their memory limit instead of getting OOM-killed. Applied alongside cpu_utilization_target when no explicit triggers are configured."
                    },
                    "autoscaler_scale_up_stabilization": {
                        "type": "int",
                        "default": 60,
                        "description": "HPA scale-up stabilization window in seconds. Prevents the Kubernetes default (double the fleet every 15s) from bursting pods faster than nodes can absorb their memory."
                    },
                    "autoscaler_scale_up_max_pods": {
                        "type": "int",
                        "default": 2,
                        "description": "Maximum pods the autoscaler may add per minute. Rate-limits scale-up so a traffic spike cannot OOM the node with a burst of booting pods."
                    },
                    "idle_replicas": {
                        "type": "int",
                        "default": None,
                        "description": "(KEDA only) Replica count when all triggers go inactive. Set to 0 for scale-to-zero. Omit (null) to fall back to min_replicas."
                    },
                    "autoscaler_polling_interval": {
                        "type": "int",
                        "default": 30,
                        "description": "(KEDA only) How often KEDA evaluates triggers, in seconds."
                    },
                    "autoscaler_cooldown": {
                        "type": "int",
                        "default": 300,
                        "description": "Seconds of continuous inactivity before scaling down to idle_replicas (KEDA); also used as the HPA scale-down stabilization window on both engines."
                    },
                    "autoscaler_initial_cooldown": {
                        "type": "int",
                        "default": 0,
                        "description": "(KEDA only) Delay after a fresh deploy before scale-to-zero becomes eligible. Prevents cold-start thrash on slow-booting apps."
                    },
                    "extra_triggers": {
                        "type": "list",
                        "default": [],
                        "description": "(KEDA only) Additional KEDA trigger dicts applied to every service. Each entry: `type` (str), `metadata` (dict[str,str]), optional `name` (str), optional `auth.secret_refs` (dict). For per-app triggers use [[apps.NAME.scale.triggers]] instead."
                    },
                    "cpu_request": {
                        "type": "string",
                        "default": None,
                        "description": "Container CPU request for the app pod (e.g. '100m')"
                    },
                    "cpu_limit": {
                        "type": "string",
                        "default": None,
                        "description": "Container CPU limit for the app pod (e.g. '1000m')"
                    },
                    "memory_request": {
                        "type": "string",
                        "default": None,
                        "description": "Container memory request for the app pod (e.g. '128Mi')"
                    },
                    "memory_limit": {
                        "type": "string",
                        "default": None,
                        "description": "Container memory limit for the app pod (e.g. '1Gi')"
                    },
                    "readiness_initial_delay": {
                        "type": "int",
                        "default": 0,
                        "description": "Readiness probe initialDelaySeconds. The startup probe already holds readiness until the server answers, so any delay here only postpones the first Ready."
                    },
                    "readiness_period": {
                        "type": "int",
                        "default": 20,
                        "description": "Readiness probe periodSeconds"
                    },
                    "liveness_initial_delay": {
                        "type": "int",
                        "default": 10,
                        "description": "Liveness probe initialDelaySeconds"
                    },
                    "liveness_period": {
                        "type": "int",
                        "default": 20,
                        "description": "Liveness probe periodSeconds"
                    },
                    "liveness_failure_threshold": {
                        "type": "int",
                        "default": 80,
                        "description": "Liveness probe failureThreshold"
                    },
                    "health_check_path": {
                        "type": "string",
                        "default": "/docs",
                        "description": "HTTP path used for readiness/liveness probes"
                    },
                    "python_image": {
                        "type": "string",
                        "default": "",
                        "description": "Base container image for app pods; empty resolves the default jac image"
                    },
                    "wait_image": {
                        "type": "string",
                        "default": "busybox:1.36",
                        "description": "Image used by init/wait containers"
                    },
                    "bundle_storage_class": {
                        "type": "string",
                        "default": "",
                        "description": "StorageClass for the code-bundle PVC; empty uses the cluster default"
                    },
                    "bundle_access_mode": {
                        "type": "string",
                        "default": "ReadWriteMany",
                        "description": "Access mode for the code-bundle PVC"
                    },
                    "resource_deletion_wait": {
                        "type": "int",
                        "default": 5,
                        "description": "Seconds to wait between resource deletions on destroy"
                    },
                    "aws_nlb_wait": {
                        "type": "int",
                        "default": 60,
                        "description": "Seconds to wait for an AWS NLB to become reachable"
                    },
                    "app_mount_path": {
                        "type": "string",
                        "default": "/app",
                        "description": "Mount path for the application volume inside pods"
                    },
                    "code_mount_path": {
                        "type": "string",
                        "default": "/code",
                        "description": "Mount path for the code bundle volume inside pods"
                    },
                    "workspace_path": {
                        "type": "string",
                        "default": "/code/workspace",
                        "description": "Working directory for the app inside pods"
                    },
                    "additional_packages": {
                        "type": "list",
                        "default": [],
                        "description": "Extra pip packages installed into app pods at startup"
                    },
                    "loki_enabled": {
                        "type": "bool",
                        "default": False,
                        "description": "Deploy the Loki + Alloy log pipeline (see [scale.gateway.logs])"
                    },
                    "tracing_enabled": {
                        "type": "bool",
                        "default": False,
                        "description": "Deploy the tracing stack (see [scale.gateway.tracing])"
                    },
                    "ingress_node_port": {
                        "type": "int",
                        "default": 30080,
                        "description": "NodePort used when exposing the app without a LoadBalancer"
                    },
                    "shared_ingress": {
                        "type": "bool",
                        "default": False,
                        "description": "Join a cluster-shared ingress instead of provisioning a dedicated one"
                    },
                    "shared_ingress_class": {
                        "type": "string",
                        "default": "nginx",
                        "description": "IngressClass used when shared_ingress is enabled"
                    },
                    "shared_ingress_annotations": {
                        "type": "dict",
                        "default": {},
                        "description": "Extra annotations applied to the shared ingress"
                    },
                    "shared_ingress_tls": {
                        "type": "bool",
                        "default": False,
                        "description": "Enable TLS on the shared ingress"
                    },
                    "shared_ingress_skip_reachability": {
                        "type": "bool",
                        "default": False,
                        "description": "Skip the post-deploy reachability probe for the shared ingress"
                    },
                    "ingress_limit_rps": {
                        "type": "int",
                        "default": 20,
                        "description": "Ingress rate limit: requests per second per client"
                    },
                    "ingress_limit_burst_multiplier": {
                        "type": "int",
                        "default": 5,
                        "description": "Ingress rate limit burst multiplier"
                    },
                    "ingress_limit_connections": {
                        "type": "int",
                        "default": 20,
                        "description": "Ingress concurrent connection limit per client"
                    },
                    "ingress_session_affinity": {
                        "type": "bool",
                        "default": True,
                        "description": "Enable cookie-based session affinity on the ingress"
                    },
                    "domain": {
                        "type": "string",
                        "default": "",
                        "description": "Public domain for the deployment (enables host-based ingress rules)"
                    },
                    "cert_manager_email": {
                        "type": "string",
                        "default": "",
                        "description": "Email used for cert-manager ACME registration when TLS is enabled"
                    },
                    "service_account_name": {
                        "type": "string",
                        "default": "",
                        "description": "ServiceAccount assigned to app pods; empty uses the namespace default. With ops_console on, the gateway runs as its own <app>-ops ServiceAccount instead"
                    },
                    "ops_console": {
                        "type": "bool",
                        "default": False,
                        "description": "Deploy the experimental ops console"
                    },
                    "ops_console_mutations": {
                        "type": "bool",
                        "default": False,
                        "description": "Allow mutating operations from the ops console"
                    },
                    "kube_context": {
                        "type": "string",
                        "default": "",
                        "description": "kubectl context to deploy with; empty uses the active context"
                    },
                    "kubeconfig": {
                        "type": "string",
                        "default": "",
                        "description": "Path to an explicit kubeconfig file; empty uses the default resolution"
                    },
                    "labels": {
                        "type": "dict",
                        "default": {},
                        "description": "Extra labels applied to every generated Kubernetes resource"
                    },
                    "http_activation": {
                        "type": "dict",
                        "default": {},
                        "description": "KEDA HTTP Add-on scale-to-zero activation defaults shared by every fleet app unless overridden per app. Requires the KEDA HTTP Add-on installed separately from core KEDA. For per-app activation use [apps.NAME.scale.http_activation] instead.",
                        "nested": _http_activation_nested_schema(cluster_scoped=True)
                    }
                }
            },
            "secrets": {
                "type": "dict",
                "default": {},
                "description": "Environment variable secrets for K8s deployment. Values use ${ENV_VAR} syntax, resolved at deploy time and created as a K8s Secret with envFrom.secretRef."
            },
            "server": {
                "type": "dict",
                "default": {},
                "description": "Serving-process logging. Listener, worker, limit and timeout settings live in [serve]",
                "nested": {
                    "structured_logs": {
                        "type": "bool",
                        "default": True,
                        "description": "Install jac-scale's JSON log handler on the root logger at serving startup (the format Kubernetes pod log collection expects). Set false when embedding jac-scale in an application that owns its own logging configuration: handlers, levels and formatters are then left untouched."
                    }
                }
            },
            "gateway": {
                "type": "dict",
                "default": {},
                "description": "The gateway that fronts a workspace's service apps: its port, host, drain and forward timeouts, boot budgets, rate limiting, CORS, identity ownership, ingress, observability lanes, shared volumes and the pod settings of the gateway itself. Which apps are services is declared by [apps.<name>] kind = \"service\" (route = /api/<name> by default); per-app overrides live in [apps.<name>.scale].",
                "nested": {
                    "colocate": {
                        "type": "bool",
                        "default": True,
                        "description": "Serve the workspace's service apps inside the served app's process (bridged calls stay in-process). Set false to run them as separate local processes behind the gateway on every `jac run`; `jac run --fleet` does the same for one run. Deploys always run as a fleet and ignore this key."
                    },
                    "gateway_port": {
                        "type": "int",
                        "default": 8000,
                        "description": "Gateway port (external-facing)"
                    },
                    "gateway_host": {
                        "type": "string",
                        "default": "0.0.0.0",
                        "description": "Gateway host"
                    },
                    "http_forward_timeout": {
                        "type": "float",
                        "default": 30.0,
                        "description": "Gateway-to-app forward timeout (seconds). Applies to `raw_forward` (built-in passthrough fan-out) and `stream_forward` (path-routed proxy). Distinct from an app's `rpc_timeout`, which controls app-to-app RPC calls. Override per app with [apps.NAME.scale] http_forward_timeout."
                    },
                    "boot_health_timeout": {
                        "type": "float",
                        "default": None,
                        "description": "How long a service app process may take to answer /healthz before it is given up on (seconds); absent uses the process manager default (60). Raise it for apps with an expensive import graph."
                    },
                    "boot_max_wait": {
                        "type": "int",
                        "default": 90,
                        "description": "Overall window (seconds) the orchestrator waits for the whole fleet to report healthy at boot before it proceeds anyway. Distinct from `boot_health_timeout`, which is per app."
                    },
                    "health_monitor_interval": {
                        "type": "float",
                        "default": None,
                        "description": "Cadence (seconds) of the background health check that restarts fleet members which died after boot; absent uses the process manager default (10). While any member is not healthy the monitor polls at 2s regardless, and steps back to this cadence once the fleet settles."
                    },
                    "app_boot_timeout": {
                        "type": "float",
                        "default": 900.0,
                        "description": "How long the orchestrator waits for the served app (the fleet's root member) to finish booting before it starts the service apps (seconds). The root member compiles the client, and a module another member analyzed first reaches the client backend with its calls unresolved, so it goes first and alone. Like `boot_health_timeout` this is a stall budget, not a wall-clock cap: while the member is still writing to its log the clock resets, so a cold client build is not cut off. Only applies when the root member serves a client (a local `--fleet` run of a web-app); a headless fleet starts every member in parallel."
                    },
                    "route_refresh_seconds": {
                        "type": "float",
                        "default": None,
                        "description": "How often (seconds) the gateway re-reads each member's /openapi.json to learn the root paths it declares; absent uses the default (30)."
                    },
                    "identity": {
                        "type": "dict",
                        "default": {},
                        "description": "Who owns user records in a fleet. The gateway serves /user/register and /user/login, so a session token it mints names a user that only the gateway's store knows; an app receiving that token has no local record for the subject.",
                        "nested": {
                            "gateway_owned": {
                                "type": "bool",
                                "default": True,
                                "description": "An app that holds an identity store of its own (its own env sets JAC_DB_URL) and receives a signature-valid, unexpired token for a user it does not know provisions that user's root once, instead of rejecting the request. Apps on the fleet's database, the default, never provision: every real account is already there, so an unknown subject is refused. Set false when a deployment manages identity itself and no app should provision."
                            }
                        }
                    },
                    "ingress": {
                        "type": "dict",
                        "default": {},
                        "description": "Optional K8s Ingress for the gateway. Default off (no Ingress emitted) so existing deployments don't grow one unexpectedly. HTTP only - TLS via cert-manager / ACM is deployment-specific. Routes all external traffic to gateway-service:container_port; the gateway dispatches each app's route (/api/<name> by default) internally and everything else to the served app.",
                        "nested": {
                            "enabled": {
                                "type": "bool",
                                "default": False,
                                "description": "Emit an Ingress manifest for the gateway (opt-in)"
                            },
                            "host": {
                                "type": "string",
                                "default": None,
                                "description": "Ingress host rule; omitted means match-any-host"
                            },
                            "ingress_class_name": {
                                "type": "string",
                                "default": None,
                                "description": "IngressClass, e.g. 'nginx', 'alb', 'gce'"
                            },
                            "annotations": {
                                "type": "dict",
                                "default": {},
                                "description": "Controller-specific annotations, e.g. nginx.ingress.kubernetes.io/proxy-body-size"
                            }
                        }
                    },
                    "rate_limit": {
                        "type": "dict",
                        "default": {},
                        "description": "Gateway rate limiting (token bucket). Disabled unless `enabled = true`.",
                        "nested": {
                            "enabled": {
                                "type": "bool",
                                "default": False,
                                "description": "Master switch."
                            },
                            "per_ip_rpm": {
                                "type": "int",
                                "default": 60,
                                "description": "Requests per minute per client IP. 0 disables per-IP limit."
                            },
                            "per_user_rpm": {
                                "type": "int",
                                "default": 0,
                                "description": "Additional requests per minute per authenticated user (keyed by Authorization header hash). 0 disables per-user limit."
                            },
                            "burst_multiplier": {
                                "type": "float",
                                "default": 2.0,
                                "description": "Bucket capacity = rpm * burst_multiplier / 60 (allows short bursts above the steady rate)."
                            },
                            "shared": {
                                "type": "bool",
                                "default": True,
                                "description": "Keep buckets in the project database so the limit is enforced once across every gateway process and replica. false keeps buckets in process memory, which only makes sense for a single-process dev gateway."
                            },
                            "exempt_paths": {
                                "type": "list",
                                "default": ["/health", "/healthz", "/metrics"],
                                "description": "Paths that bypass rate limiting entirely (monitoring + probes)."
                            },
                            "client_error_rpm": {
                                "type": "int",
                                "default": 20,
                                "description": "Client error reports (POST /cl/__error__) per minute per client IP, answered with 429 and Retry-After past the limit before they reach a service. Applies even when `enabled` is false. 0 disables it. In a cluster the gateway applies it only with the ingress in [serve.proxy] trusted; otherwise it skips the limit and the services limit each client."
                            },

                        }
                    },
                    "cors": {
                        "type": "dict",
                        "default": {},
                        "description": "CORS middleware on the gateway. Open by default (any origin). Set `allow_origins = []` to disable, or provide a concrete list to restrict.",
                        "nested": {
                            "allow_origins": {
                                "type": "list",
                                "default": ["*"],
                                "description": "Origins that may access the gateway. Default [\"*\"] allows any. Empty list disables CORS."
                            },
                            "allow_methods": {
                                "type": "list",
                                "default": ["*"],
                                "description": "HTTP methods allowed on cross-origin requests. [\"*\"] allows any, answered with the method the preflight asked for."
                            },
                            "allow_headers": {
                                "type": "list",
                                "default": ["*"],
                                "description": "Request headers allowed on cross-origin requests. [\"*\"] allows any, answered with the headers the preflight asked for, so Authorization is covered."
                            },
                            "allow_credentials": {
                                "type": "bool",
                                "default": False,
                                "description": "Send Access-Control-Allow-Credentials so browsers include cookies on cross-origin requests. Needs a list in allow_origins: with [\"*\"] the config is refused, since browsers reject that pair."
                            },
                            "expose_headers": {
                                "type": "list",
                                "default": [],
                                "description": "Response headers the browser is allowed to read across origins."
                            },
                            "max_age": {
                                "type": "int",
                                "default": 600,
                                "description": "How long (seconds) the browser may cache a preflight response."
                            }
                        }
                    },
                    "logs": {
                        "type": "dict",
                        "default": {},
                        "description": "Centralised log aggregation via Loki + Grafana Alloy (M-14). Off by default. When enabled, deploys the full monitoring stack (Prometheus + Grafana + Loki + Alloy) into the app namespace; Alloy tails the stdout/stderr of every pod in the app namespace from `/var/log/pods` and ships to Loki, queried via Grafana's `Pod Logs` dashboard. Loki keeps its data on `emptyDir` unless `[scale.monitoring] storage_enabled` is set.",
                        "nested": {
                            "enabled": {
                                "type": "bool",
                                "default": False,
                                "description": "Enable the Loki + Alloy logging pipeline. Implies the full monitoring stack (Prometheus + Grafana) because the Pod Logs dashboard view lives in Grafana."
                            }
                        }
                    },
                    "tracing": {
                        "type": "dict",
                        "default": {},
                        "description": "Distributed tracing for the gateway and every fleet app. Off by default.",
                        "nested": {
                            "enabled": {
                                "type": "bool",
                                "default": False,
                                "description": "Enable trace emission"
                            },
                            "endpoint": {
                                "type": "string",
                                "default": None,
                                "description": "Collector endpoint traces are shipped to"
                            },
                            "sample_ratio": {
                                "type": "float",
                                "default": 1.0,
                                "description": "Fraction of requests to trace (0.0-1.0)"
                            }
                        }
                    },
                    "shared_volumes": {
                        "type": "list",
                        "default": [],
                        "description": "Volume declarations mounted into fleet pods; each entry names the apps that mount it under `apps`."
                    },
                    "replicas": {
                        "type": "int",
                        "default": 1,
                        "description": "K8s Deployment.spec.replicas for the gateway pod"
                    },
                    "cpu_request": {
                        "type": "string",
                        "default": None,
                        "description": "Gateway container CPU request, e.g. '100m'"
                    },
                    "cpu_limit": {
                        "type": "string",
                        "default": None,
                        "description": "Gateway container CPU limit, e.g. '2000m'"
                    },
                    "memory_request": {
                        "type": "string",
                        "default": None,
                        "description": "Gateway container memory request, e.g. '128Mi'"
                    },
                    "memory_limit": {
                        "type": "string",
                        "default": None,
                        "description": "Gateway container memory limit, e.g. '4Gi'"
                    },
                    "env": {
                        "type": "dict",
                        "default": {},
                        "description": "Extra container env vars for the gateway pod"
                    },
                    "hpa": {
                        "type": "dict",
                        "default": {},
                        "description": "Gateway autoscaler settings; same keys as [apps.NAME.scale.hpa]"
                    },
                    "pdb": {
                        "type": "dict",
                        "default": {},
                        "description": "Gateway PodDisruptionBudget settings; same keys as [apps.NAME.scale.pdb]"
                    },
                    "deployment_overlay": {
                        "type": "dict",
                        "default": {},
                        "description": "Raw Deployment-manifest fragment merged into the generated gateway manifest"
                    }
                }
            },
            "websocket": {
                "type": "dict",
                "default": {},
                "description": "WebSocket serving limits and the cross-pod broadcast backplane",
                "nested": {
                    "backplane": {
                        "type": "string",
                        "default": None,
                        "description": "Broadcast backplane: 'memory' (single-pod, in-process fan-out) or 'pg' (cross-pod fan-out over Postgres LISTEN/NOTIFY). Unset auto-selects 'pg' when a scale database resolves, else 'memory'."
                    },
                    "max_message_bytes": {
                        "type": "int",
                        "default": 65536,
                        "description": "Maximum decoded inbound WebSocket message size in bytes; larger messages are rejected and the connection closed."
                    },
                    "max_connections_per_target": {
                        "type": "int",
                        "default": 5000,
                        "description": "Maximum concurrent connections per WebSocket target (walker or function endpoint)."
                    },
                    "max_connections_per_user": {
                        "type": "int",
                        "default": 10,
                        "description": "Maximum concurrent WebSocket connections per authenticated user."
                    },
                    "max_anonymous_per_target": {
                        "type": "int",
                        "default": 100,
                        "description": "Maximum concurrent anonymous (unauthenticated) connections per target."
                    },
                    "target_timeout_seconds": {
                        "type": "float",
                        "default": 30,
                        "description": "Per-invocation timeout in seconds for the walker/function handling a WebSocket message."
                    },
                    "messages_per_second": {
                        "type": "float",
                        "default": 20,
                        "description": "Per-connection inbound message rate limit (token bucket refill rate)."
                    }
                }
            },
            "events": {
                "type": "dict",
                "default": {},
                "description": "Event-streaming broker configuration. Off by default. When enabled, jac-scale exposes publish() / @subscribe via the active stream (PostgresEventStream when a database URL resolves, otherwise LocalEventStream in-memory).",
                "nested": {
                    "enabled": {
                        "type": "bool",
                        "default": False,
                        "description": "Enable the event-streaming broker. When false, all publish() calls become no-ops."
                    },
                    "url": {
                        "type": "string",
                        "default": None,
                        "description": "Postgres connection URL for the event stream. If unset, falls back to [scale.database].url / JAC_DB_URL. With no database, LocalEventStream (in-memory) is used."
                    },
                    "consumer_group": {
                        "type": "string",
                        "default": "jac-scale",
                        "description": "Default consumer group name used when @subscribe does not specify one."
                    },
                    "serializer": {
                        "type": "string",
                        "default": "json",
                        "description": "Payload serializer: 'json' (default) or 'msgpack' (requires extra)."
                    },
                    "retry": {
                        "type": "dict",
                        "default": {},
                        "description": "Default retry policy applied when a subscription does not provide its own.",
                        "nested": {
                            "max_attempts": {
                                "type": "int",
                                "default": 3,
                                "description": "Number of delivery attempts before the message is sent to the dead-letter topic."
                            },
                            "backoff_seconds": {
                                "type": "list",
                                "default": [1.0, 5.0, 30.0],
                                "description": "Backoff delays per attempt index, clamped to the last value."
                            },
                            "dead_letter_suffix": {
                                "type": "string",
                                "default": ".dlq",
                                "description": "Suffix appended to the topic name to form its dead-letter topic."
                            }
                        }
                    }
                }
            },
            "monitoring": {
                "type": "dict",
                "default": {},
                "description": "Monitoring configuration for the HTTP /metrics endpoint and Kubernetes Prometheus + Grafana stack",
                "nested": {
                    "enabled": {
                        "type": "bool",
                        "default": False,
                        "description": "Enable Prometheus metrics collection, /metrics endpoint, and Kubernetes monitoring stack"
                    },
                    "endpoint": {
                        "type": "string",
                        "default": "/metrics",
                        "description": "Path for the Prometheus metrics endpoint"
                    },
                    "namespace": {
                        "type": "string",
                        "default": "jaclang_scale",
                        "description": "Metrics namespace prefix (e.g., myapp_http_requests_total). Sanitized to [a-zA-Z0-9_] before use; a rewritten value logs a warning at startup"
                    },
                    "walker_metrics": {
                        "type": "bool",
                        "default": False,
                        "description": "Enable walker execution timing metrics"
                    },
                    "histogram_buckets": {
                        "type": "list",
                        "default": [
                            0.005,
                            0.01,
                            0.025,
                            0.05,
                            0.075,
                            0.1,
                            0.25,
                            0.5,
                            0.75,
                            1.0,
                            2.5,
                            5.0,
                            10.0
                        ],
                        "description": "Histogram bucket boundaries in seconds for latency metrics"
                    },
                    "prometheus_admin_password": {
                        "type": "string",
                        "default": "Adminpassword123",
                        "description": "Admin password for Grafana when deploying the monitoring stack"
                    },
                    "k8s_metrics_enabled": {
                        "type": "bool",
                        "default": True,
                        "description": "Deploy the Kubernetes monitoring stack (Prometheus + Grafana) alongside the app"
                    },
                    "storage_enabled": {
                        "type": "bool",
                        "default": False,
                        "description": "Keep Prometheus, Loki and Tempo data on PersistentVolumeClaims instead of `emptyDir`, so a replaced pod keeps its history. Off by default: on `emptyDir` every pod replacement (node drain, lost node, rollout) starts the component empty. Turning it on replaces each pod once, and `jac scale destroy` deletes the claims"
                    },
                    "storage_class": {
                        "type": "string",
                        "default": "",
                        "description": "StorageClass for the monitoring data claims. Empty uses the cluster's default class. Use a block-storage class (ReadWriteOnce), not the ReadWriteMany class used for bundles. Cannot be changed on a claim that already exists"
                    },
                    "prometheus_storage": {
                        "type": "string",
                        "default": "10Gi",
                        "description": "Size of the Prometheus data claim when storage_enabled is set. A whole-number Kubernetes quantity of at least 1Gi, e.g. 30Gi. Prometheus is capped at 80% of the size the claim really has, so it cannot fill the volume. Can be raised later, not lowered"
                    },
                    "loki_storage": {
                        "type": "string",
                        "default": "10Gi",
                        "description": "Size of the Loki data claim when storage_enabled is set. Loki drops data by age only (loki_retention), so size it for the busiest stretch of that length. Can be raised later, not lowered"
                    },
                    "tempo_storage": {
                        "type": "string",
                        "default": "5Gi",
                        "description": "Size of the Tempo data claim when storage_enabled is set. Tempo keeps traces for 48h. Can be raised later, not lowered"
                    },
                    "loki_retention": {
                        "type": "string",
                        "default": "168h",
                        "description": "How long Loki keeps logs when storage_enabled is set, as hours, days or weeks (e.g. 168h, 7d, 1w). At least 24h"
                    },
                    "prometheus_cpu_request": {
                        "type": "string",
                        "default": None,
                        "description": "CPU request for the Prometheus container, e.g. '100m' or '0.5'. Unset by default: no request is sent, and one put on by another tool is left as it is. Setting or changing it replaces the pod once"
                    },
                    "prometheus_memory_request": {
                        "type": "string",
                        "default": None,
                        "description": "Memory request for the Prometheus container, a whole number with a unit, e.g. '768Mi'. Unset by default. A pod with no memory request is among the first evicted when a node runs short of memory"
                    },
                    "loki_cpu_request": {
                        "type": "string",
                        "default": None,
                        "description": "CPU request for the Loki container, e.g. '100m' or '0.5'. Unset by default: no request is sent, and one put on by another tool is left as it is. Setting or changing it replaces the pod once"
                    },
                    "loki_memory_request": {
                        "type": "string",
                        "default": None,
                        "description": "Memory request for the Loki container, a whole number with a unit, e.g. '768Mi'. Unset by default. A pod with no memory request is among the first evicted when a node runs short of memory"
                    },
                    "tempo_cpu_request": {
                        "type": "string",
                        "default": None,
                        "description": "CPU request for the Tempo container, e.g. '100m' or '0.5'. Unset by default: no request is sent, and one put on by another tool is left as it is. Setting or changing it replaces the pod once"
                    },
                    "tempo_memory_request": {
                        "type": "string",
                        "default": None,
                        "description": "Memory request for the Tempo container, a whole number with a unit, e.g. '768Mi'. Unset by default. A pod with no memory request is among the first evicted when a node runs short of memory"
                    },
                    "object_store": {
                        "type": "string",
                        "default": "",
                        "description": "Where Tempo keeps its trace blocks: empty (the default) for files on its volume, or 's3' for an S3-compatible bucket. Needs storage_enabled, since what has not been written to the bucket yet is kept on the volume. Loki is not moved by this key"
                    },
                    "object_store_bucket": {
                        "type": "string",
                        "default": "",
                        "description": "Name of the bucket, when object_store is set. It has to exist already: it is not created, and destroy does not empty or delete it"
                    },
                    "object_store_region": {
                        "type": "string",
                        "default": "",
                        "description": "Region of the bucket, e.g. 'us-east-2'. Needed for AWS; optional when object_store_endpoint_url is set"
                    },
                    "object_store_endpoint_url": {
                        "type": "string",
                        "default": "",
                        "description": "URL of an S3-compatible store that is not AWS, with its scheme and no path, e.g. 'http://store.svc:9000'. Empty means AWS"
                    },
                    "object_store_prefix": {
                        "type": "string",
                        "default": "",
                        "description": "Folder in the bucket to write under. Empty means the namespace and the app's name, so apps and environments in one cluster can share a bucket. Deployments in different clusters with the same namespace and app name need their own. Do not change it once data is written"
                    },
                    "object_store_secret": {
                        "type": "string",
                        "default": "",
                        "description": "Name of an existing Secret in the monitoring namespace that holds AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY. It is only read, never created, changed or deleted. Empty means the pod's own AWS identity"
                    }
                }
            },
            "webhook": {
                "type": "dict",
                "default": {},
                "description": "Inbound webhook verification and limits",
                "nested": {
                    "secret": {
                        "type": "string",
                        "default": "webhook-secret-key",
                        "description": "Shared secret used to verify webhook signatures"
                    },
                    "signature_header": {
                        "type": "string",
                        "default": "X-Webhook-Signature",
                        "description": "Header carrying the webhook signature"
                    },
                    "timestamp_header": {
                        "type": "string",
                        "default": "X-Webhook-Timestamp",
                        "description": "Header carrying the webhook timestamp"
                    },
                    "verify_signature": {
                        "type": "bool",
                        "default": True,
                        "description": "Reject webhooks whose signature does not verify"
                    },
                    "replay_tolerance_seconds": {
                        "type": "int",
                        "default": 300,
                        "description": "Maximum allowed clock skew before a webhook is treated as a replay"
                    },
                    "max_body_bytes": {
                        "type": "int",
                        "default": 1048576,
                        "description": "Maximum webhook body size in bytes"
                    },
                    "rate_limit_per_minute": {
                        "type": "int",
                        "default": 0,
                        "description": "Webhook rate limit per minute; 0 disables"
                    },
                    "api_key_expiry_days": {
                        "type": "int",
                        "default": 365,
                        "description": "Lifetime of generated webhook API keys in days"
                    },
                    "github_secret": {
                        "type": "string",
                        "default": "",
                        "description": "Secret that scheme=\"github\" webhook walkers verify X-Hub-Signature-256 against; the GitHub App's webhook secret"
                    },
                    "github_signature_header": {
                        "type": "string",
                        "default": "X-Hub-Signature-256",
                        "description": "Header carrying the GitHub-style signature for scheme=\"github\" walkers"
                    }
                }
            },
            "admin": {
                "type": "dict",
                "default": {},
                "description": "Bootstrap admin account configuration",
                "nested": {
                    "enabled": {
                        "type": "bool",
                        "default": True,
                        "description": "Create the bootstrap admin user on first start"
                    },
                    "username": {
                        "type": "string",
                        "default": "admin",
                        "description": "Admin username"
                    },
                    "email": {
                        "type": "string",
                        "default": "admin@localhost",
                        "description": "Admin email address"
                    },
                    "default_password": {
                        "type": "string",
                        "default": "",
                        "description": "Initial admin password, held to [serve.auth.password]. Unset: a dev server mints a one-time password and logs it once; a cluster needs one configured"
                    },
                    "session_expiry_hours": {
                        "type": "int",
                        "default": 24,
                        "description": "Admin session lifetime in hours"
                    },
                    "require_password_reset": {
                        "type": "bool",
                        "default": True,
                        "description": "Force a password change on first admin login"
                    }
                }
            },
            "scheduler": {
                "type": "dict",
                "default": {},
                "description": "Scheduled-job runner configuration",
                "nested": {
                    "enabled": {
                        "type": "bool",
                        "default": None,
                        "description": "Declares scheduler use; read at install time for capability detection"
                    },
                    "collection": {
                        "type": "string",
                        "default": "scheduled_jobs",
                        "description": "Collection name where job state is persisted"
                    },
                    "thread_pool_size": {
                        "type": "int",
                        "default": 10,
                        "description": "Worker threads available to the scheduler"
                    },
                    "misfire_grace_time": {
                        "type": "int",
                        "default": 60,
                        "description": "Seconds a job may fire late before it is skipped"
                    },
                    "shutdown_timeout": {
                        "type": "int",
                        "default": 10,
                        "description": "Seconds to wait for running jobs on shutdown"
                    },
                    "system_user_password": {
                        "type": "string",
                        "default": "__no_login__",
                        "description": "Password for the internal scheduler system user"
                    },
                    "user_exists_ttl": {
                        "type": "float",
                        "default": 30.0,
                        "description": "Seconds the scheduler caches user-existence checks"
                    },
                    "min_interval": {
                        "type": "float",
                        "default": 1.0,
                        "description": "Shortest interval a scheduled job may ask for, in seconds"
                    },
                    "max_jobs_per_user": {
                        "type": "int",
                        "default": 25,
                        "description": "Active scheduled jobs one non-admin may hold in one service, as a whole number; 0 means unlimited"
                    }
                }
            },
            "telemetry": {
                "type": "dict",
                "default": {},
                "description": "In-process telemetry buffer configuration",
                "nested": {
                    "max_traces": {
                        "type": "int",
                        "default": 1000,
                        "description": "Maximum traces retained in memory"
                    }
                }
            },
            "emailer": {
                "type": "dict",
                "default": {},
                "description": "Outbound email (password reset, verification) configuration",
                "nested": {
                    "provider": {
                        "type": "string",
                        "default": "",
                        "description": "Emailer provider: empty disables email; 'smtp' or a custom 'module.path:ClassName' enables it"
                    },
                    "enabled": {
                        "type": "bool",
                        "default": True,
                        "description": "Enable outbound email"
                    },
                    "from_address": {
                        "type": "string",
                        "default": "",
                        "description": "From address on outbound mail"
                    },
                    "smtp": {
                        "type": "dict",
                        "default": {},
                        "description": "SMTP transport settings",
                        "nested": {
                            "host": {
                                "type": "string",
                                "default": "localhost",
                                "description": "SMTP server host"
                            },
                            "port": {
                                "type": "int",
                                "default": 25,
                                "description": "SMTP server port"
                            },
                            "username": {
                                "type": "string",
                                "default": "",
                                "description": "SMTP username"
                            },
                            "password": {
                                "type": "string",
                                "default": "",
                                "description": "SMTP password (EMAILER_SMTP_PASSWORD env overrides)"
                            },
                            "use_tls": {
                                "type": "bool",
                                "default": True,
                                "description": "Use STARTTLS"
                            },
                            "timeout": {
                                "type": "float",
                                "default": 10.0,
                                "description": "SMTP connection timeout in seconds"
                            }
                        }
                    }
                }
            },
            "storage": {
                "type": "dict",
                "default": {},
                "description": "Persistence storage backend configuration (e.g. backend, type); read at install time for capability detection. Keys are backend-specific and not validated."
            },
            "deploy": {
                "type": "dict",
                "default": {},
                "description": "Deploy intent (e.g. target = 'kubernetes'); read at install time for capability detection. Keys are target-specific and not validated."
            },
            "tracing": {
                "type": "dict",
                "default": {},
                "description": "Tracing intent (enabled = true installs the tracing extras at install time); runtime tracing settings live under [scale.gateway.tracing]."
            },
            "fat_bundle": {
                "type": "bool",
                "default": None,
                "description": "Bundle all dependencies into the deploy artifact; absent lets the deploy pipeline decide"
            },
            "seal_timeout": {
                "type": "int",
                "default": None,
                "description": "Seconds to wait for the code bundle to seal before deploy fails"
            },
            "seal_cache": {
                "type": "string",
                "default": None,
                "description": "Shared directory of sealed bundles a deploy reuses and fills (path relative to the project or absolute); JAC_SEAL_CACHE overrides it"
            }
        }
    };
}
