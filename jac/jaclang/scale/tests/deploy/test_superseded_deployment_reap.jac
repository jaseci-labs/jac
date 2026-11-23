import from types { SimpleNamespace }

# A Deployment as a pre-0.34.9 toolchain wrote it: bare app name, no role label,
# and the same pod selector the current one uses.
def _legacy_deployment(app: str) -> any {
    return SimpleNamespace(
        metadata=SimpleNamespace(name=app, labels={"app": app, "managed": "jac-scale"}),
        spec=SimpleNamespace(selector=SimpleNamespace(match_labels={"app": app}))
    );
}


def _current_deployment(app: str) -> any {
    return SimpleNamespace(
        metadata=SimpleNamespace(
            name=f"{app}-deployment",
            labels={
                "app": app,
                "managed": "jac-scale",
                "jac-scale.role": "microservice"
            }
        ),
        spec=SimpleNamespace(selector=SimpleNamespace(match_labels={"app": app}))
    );
}


# A companion jac-scale owns but must never reap: same namespace, same owner
# label, different selector.
def _provisioned_postgres(app: str) -> any {
    name = f"{app}-postgres";
    return SimpleNamespace(
        metadata=SimpleNamespace(
            name=name, labels={"app": name, "managed": "jac-scale"}
        ),
        spec=SimpleNamespace(selector=SimpleNamespace(match_labels={"app": name}))
    );
}


# A Deployment on the same selector that jac-scale did NOT create; deleting an
# operator's own object would be worse than the split it prevents.
def _hand_rolled_canary(app: str) -> any {
    return SimpleNamespace(
        metadata=SimpleNamespace(name=f"{app}-canary", labels={"app": app}),
        spec=SimpleNamespace(selector=SimpleNamespace(match_labels={"app": app}))
    );
}


def _selected(selector: str, labels: dict[str, str]) -> bool {
    import re;
    terms: list[str] = re.split(r",(?![^()]*\))", selector) if selector else [];
    for term in terms {
        term = term.strip();
        if term.startswith("!") {
            matched = term[1:] not in labels;
        } elif " in " in term {
            (key, values) = term.split(" in ", 1);
            matched = labels.get(key.strip())
                in [v.strip() for v in values.strip(" ()").split(",")];
        } else {
            (key, value) = term.split("=", 1);
            matched = labels.get(key) == value;
        }
        if not matched {
            return False;
        }
    }
    return True;
}


obj FakeAppsV1 {
    has items: list[any],
        deleted: list[str] = [],
        stateful_sets: list[any] = [],
        patched: list[tuple[str, any]] = [];

    def list_namespaced_deployment(namespace: str, **kwargs: any) -> any {
        selector = str(kwargs.get("label_selector") or "");
        return SimpleNamespace(
            items=[
                item
                for item in self.items
                if _selected(selector, item.metadata?.labels or {})
            ]
        );
    }

    def patch_namespaced_deployment(
        name: str, namespace: str, body: any, **kwargs: any
    ) {
        self.patched.append((name, body));
    }

    def list_namespaced_stateful_set(namespace: str, **kwargs: any) -> any {
        return SimpleNamespace(items=list(self.stateful_sets));
    }

    def delete_namespaced_deployment(name: str, namespace: str, **kwargs: any) {
        self.deleted.append(name);
    }
}


def _target(app: str = "standup", namespace: str = "standup") -> KubernetesTarget {
    return KubernetesTarget(config=KubernetesConfig(app_name=app, namespace=namespace));
}


def _bundle_for(app: str) -> dict[str, any] {
    builder = ManifestBuilder(k8s_config=KubernetesConfig(app_name=app, namespace=app));
    specs = builder.generate_service_pod_specs(
        AppConfig(code_folder=f"/apps/{app}", file_name="main.jac"), "img"
    );
    deployments: dict[str, any] = {};
    services: dict[str, any] = {};
    for svc_name in specs.keys() {
        deployments[svc_name] = builder._build_deployment_manifest(svc_name, {});
        services[svc_name] = builder._build_service_manifest(svc_name);
    }
    return {"deployments": deployments, "services": services};
}


test "a bundle never ships two Deployments backing one Service selector" {
    bundle = _bundle_for("standup");

    by_selector: dict[str, list[any]] = {};
    for dep in bundle["deployments"].values() {
        selector = dep["spec"]["selector"]["matchLabels"]["app"];
        by_selector.setdefault(selector, []).append(dep["metadata"]["name"]);
    }

    for svc in bundle["services"].values() {
        selector = svc["spec"]["selector"]["app"];
        backing = by_selector.get(selector, []);
        assert len(backing) == 1 , f"Service {svc['metadata']['name']} is backed by {len(
            backing
        )} "
        f"Deployments in one bundle: {backing}";
    }
}


test "the superseded pre-0.34.9 Deployment is reaped on upgrade" {
    apps_v1 = FakeAppsV1(items=[_legacy_deployment("standup")]);

    _target().reap_superseded_deployments(apps_v1, "standup", _bundle_for("standup"));

    assert apps_v1.deleted == ["standup"] , f"expected the pre-0.34.9 Deployment to be reaped, deleted={apps_v1.deleted}";
}


test "the Deployment we just applied is never reaped" {
    apps_v1 = FakeAppsV1(items=[_current_deployment("standup")]);

    _target().reap_superseded_deployments(apps_v1, "standup", _bundle_for("standup"));

    assert apps_v1.deleted == [] , f"the current Deployment must survive its own apply, deleted={apps_v1.deleted}";
}


test "a provisioned database on another selector is never reaped" {
    apps_v1 = FakeAppsV1(
        items=[_current_deployment("standup"), _provisioned_postgres("standup")]
    );

    _target().reap_superseded_deployments(apps_v1, "standup", _bundle_for("standup"));

    assert apps_v1.deleted == [] , f"jac-scale companions must survive, deleted={apps_v1.deleted}";
}


test "a Deployment jac-scale does not own is never reaped" {
    apps_v1 = FakeAppsV1(
        items=[_current_deployment("standup"), _hand_rolled_canary("standup")]
    );

    _target().reap_superseded_deployments(apps_v1, "standup", _bundle_for("standup"));

    assert apps_v1.deleted == [] , f"an unowned Deployment must never be deleted, deleted={apps_v1.deleted}";
}


# The reap keys off the Service selector rather than the absence of a role
# label, so it holds for a rename in either direction, not just this one.
test "a future rename is reaped from either direction" {
    renamed = _current_deployment("standup");
    renamed.metadata.name = "standup-app";
    apps_v1 = FakeAppsV1(items=[renamed]);

    _target().reap_superseded_deployments(apps_v1, "standup", _bundle_for("standup"));

    assert apps_v1.deleted == ["standup-app"] , f"a renamed owned Deployment on our selector must be reaped, "
    f"deleted={apps_v1.deleted}";
}


test "reaping survives a cluster that cannot list Deployments" {
    obj BrokenAppsV1 {
        def list_namespaced_deployment(namespace: str, **kwargs: any) -> any {
            raise RuntimeError("apiserver unavailable");
        }
    }

    # A cleanup failure must not fail an otherwise healthy deploy.
    _target().reap_superseded_deployments(
        BrokenAppsV1(), "standup", _bundle_for("standup")
    );
}


# Revision based rollback (#8089). Selecting which ReplicaSet backs a revision
# is the decision worth testing; the patch call around it is a single client
# call. A ReplicaSet is keyed by its owning Deployment because a fleet reverts
# per Deployment, and one with no owner is not ours to revert.
def _replica_set(deployment: str, revision: str, owned: bool = True) -> any {
    return SimpleNamespace(
        metadata=SimpleNamespace(
            name=f"{deployment}-{revision}",
            annotations={"deployment.kubernetes.io/revision": revision},
            owner_references=([SimpleNamespace(name=deployment)] if owned else [])
        )
    );
}


# pod-template-hash is stamped by the ReplicaSet controller. Reverting a
# template that still carries it pins the new ReplicaSet to the old hash, so
# the controller cannot own the pods it creates.
test "reverting a template drops pod-template-hash and keeps the rest" {
    cleaned = restorable_pod_template(
        {
            "metadata": {
                "labels": {
                    "app": "orders",
                    "managed": "jac-scale",
                    "pod-template-hash": "76785c59cb"
                }
            },
            "spec": {"containers": []}
        }
    );

    labels = cleaned["metadata"]["labels"];
    assert "pod-template-hash" not in labels;
    assert labels == {"app": "orders", "managed": "jac-scale"};
    assert cleaned["spec"] == {"containers": []};
}


# App scoping. `managed=jac-scale` marks the product, not the app, and two apps
# can share a namespace. Kubernetes revision numbers are per Deployment and
# overlap freely, so an unscoped revert would patch a neighbour's fleet.
obj _FleetApps {
    has names: list[any],
        selector: str = "";

    def list_namespaced_deployment(namespace: str, **kwargs: any) -> any {
        self.selector = str(kwargs.get("label_selector", ""));
        return SimpleNamespace(
            items=[
                SimpleNamespace(metadata=SimpleNamespace(name=n)) for n in self.names
            ]
        );
    }
}


# ScaleClient hands every lifecycle call a bare DeploySpec, and
# the fleet it derives for a bare spec is the app alone, so deriving the
# fleet from that resolved `{app}-deployment` plus the gateway --
# a Deployment that does not exist for a microservice app, and one that is a
# fraction of the set. rollback() refused every time and revisions() reported
# the gateway alone.
test "the fleet is read from the cluster, not from a route table" {
    target = KubernetesTarget(
        config=KubernetesConfig(app_name="shop", namespace="shop")
    );
    api = _FleetApps(
        names=["orders-app-deployment", "gateway-deployment", "cart-app-deployment"]
    );

    names = target._fleet_deployment_names(api, "shop");

    assert names
        == ["cart-app-deployment", "orders-app-deployment", "gateway-deployment"] , (
        f"the real fleet, gateway last: {names}"
    );
    assert api.selector
        == "managed=jac-scale,jac-scale.role in (microservice,gateway)" , (
        "the fleet must be scoped exactly as destroy scopes it, or a rollback "
        "reaches objects the app does not own"
    );
}


# The gateway fronts the fleet, so restoring it before the services it routes to
# serves the restored frontend against services still on the release being left.
# rollback_to patches in this order, so the order is the guarantee.
test "the revert order puts the gateway last whatever the cluster returns" {
    assert fleet_revert_order(
        ["gateway-deployment", "orders-app-deployment", "cart-app-deployment"]
    )
        == ["cart-app-deployment", "orders-app-deployment", "gateway-deployment"];
}


test "a fleet with no gateway is still ordered and complete" {
    assert fleet_revert_order(["b-deployment", "a-deployment"])
        == ["a-deployment", "b-deployment"];
}


test "an unreadable cluster resolves no fleet rather than a wrong one" {
    obj_target = KubernetesTarget(
        config=KubernetesConfig(app_name="shop", namespace="shop")
    );

    assert obj_target._fleet_deployment_names(_BrokenFleetApps(), "shop") == [];
}


# A release is a bundle digest, not a revision number: a service whose pod
# template did not change gets no new revision, so the fleet drifts apart and
# "revision 2" means different releases for different services.
test "a release groups the revisions that share a bundle digest" {
    releases = releases_from_revisions(
        [
            {
                "deployment": "orders-app-deployment",
                "revision": 4,
                "bundle_digest": "aaa",
                "created": "t4"
            },
            {
                "deployment": "gateway-deployment",
                "revision": 2,
                "bundle_digest": "aaa",
                "created": "t2"
            },
            {
                "deployment": "orders-app-deployment",
                "revision": 3,
                "bundle_digest": "bbb",
                "created": "t3"
            }
        ]
    );

    assert len(releases) == 2;
    assert releases[0]["bundle_digest"] == "aaa";
    assert releases[0]["deployments"]
        == {"orders-app-deployment": 4, "gateway-deployment": 2} , "a release spans every service that shipped it, at whatever revision each took";
}


test "the app bundle digest is read from the app bundle, not the toolchain" {
    assert app_bundle_digest(["toolchain/shop/ccc.tar.gz", "bundles/shop/aaa.jab"])
        == "aaa";
    assert app_bundle_digest(["toolchain/shop/ccc.tar.gz"]) == "";
}


# The blocker this guards: a fleet where one service has no retained revision
# for the target release must refuse, not revert the rest and report success.
test "a release missing a fleet member refuses rather than half reverting" {
    releases = releases_from_revisions(
        [
            {
                "deployment": "orders-app-deployment",
                "revision": 2,
                "bundle_digest": "aaa",
                "created": "t"
            }
        ]
    );

    out = fleet_targets_for_release(
        releases, 2, ["orders-app-deployment", "gateway-deployment"]
    );

    assert not out["ok"];
    assert out["missing"] == ["gateway-deployment"];
    assert out["targets"] == {} , "nothing may be patched when the fleet cannot fully revert";
}


test "a complete release resolves every member's own revision" {
    releases = releases_from_revisions(
        [
            {
                "deployment": "orders-app-deployment",
                "revision": 4,
                "bundle_digest": "aaa",
                "created": "t"
            },
            {
                "deployment": "gateway-deployment",
                "revision": 2,
                "bundle_digest": "aaa",
                "created": "t"
            }
        ]
    );

    out = fleet_targets_for_release(
        releases, 4, ["orders-app-deployment", "gateway-deployment"]
    );

    assert out["ok"];
    assert out["targets"] == {"orders-app-deployment": 4, "gateway-deployment": 2} , "each service reverts to the revision that carried this release, not to 4";
}


# A release is the code bundle. A config-only deploy leaves the bundle digest
# unchanged, so it folds into the release it shares a bundle with rather than
# appearing as a rollback target of its own: reverting a pod template restores
# code, and the Secret it reads is always the current one.
test "a config-only redeploy is not a rollback target of its own" {
    releases = releases_from_revisions(
        [
            {
                "deployment": "orders-app-deployment",
                "revision": 1,
                "bundle_digest": "aaa",
                "created": "t1"
            },
            {
                "deployment": "orders-app-deployment",
                "revision": 2,
                "bundle_digest": "aaa",
                "created": "t2"
            }
        ]
    );

    assert len(releases) == 1 , (
        f"same bundle is one release whatever config it ran with; got {len(releases)}"
    );
    assert releases[0]["revision"] == 2 , "the newest revision carries the release";
}


test "the same code and config stays one release across services" {
    releases = releases_from_revisions(
        [
            {
                "deployment": "orders-app-deployment",
                "revision": 4,
                "bundle_digest": "aaa",
                "created": "t"
            },
            {
                "deployment": "gateway-deployment",
                "revision": 2,
                "bundle_digest": "aaa",
                "created": "t"
            }
        ]
    );

    assert len(releases) == 1;
    assert releases[0]["deployments"]
        == {"orders-app-deployment": 4, "gateway-deployment": 2};
}


def _as_emitted(deployment: any, svc: str, app: str = "standup") -> any {
    builder = ManifestBuilder(k8s_config=KubernetesConfig(app_name=app, namespace=app));
    emitted = builder._build_deployment_manifest(svc, {})["metadata"];
    deployment.metadata.name = emitted["name"];
    deployment.metadata.labels = emitted["labels"];
    return deployment;
}


def _rollout(
    generation: int,
    observed: int,
    replicas: int,
    updated: int,
    available: int,
    desired: int = 1,
    floor: (int | None) = None,
    stuck: bool = False,
    ready: (int | None) = None
) -> any {
    annotations = {REPLICA_FLOOR_ANNOTATION: str(floor)} if floor is not None else None;
    conditions = [
        SimpleNamespace(
            type="Progressing", reason="ProgressDeadlineExceeded", message="stuck"
        )
    ]
        if stuck
        else [];
    return SimpleNamespace(
        metadata=SimpleNamespace(generation=generation, annotations=annotations),
        spec=SimpleNamespace(replicas=desired),
        status=SimpleNamespace(
            observed_generation=observed,
            replicas=replicas,
            updated_replicas=updated,
            available_replicas=available,
            ready_replicas=available if ready is None else ready,
            conditions=conditions
        )
    );
}


# The rollout waiter used to accept "at least one ready replica". Immediately
# after a pod template is patched the OLD pods are still ready, so it returned
# success before the reverted template had rolled out at all, and a revert that
# never started -- or crash-looped once it did -- still reported success. The
# same verdict now also has to tell a deliberately idle workload (replica floor
# 0) from one that should be up, and a failed rollout from a slow one.
test "assess_workload settles only on active or intentionally inactive" {
    cases: list[tuple[any, str, bool, bool, str]] = [
        (
            _rollout(generation=2, observed=1, replicas=1, updated=0, available=1),
            "activating",
            False,
            True,
            "the controller has not observed the patch yet"
        ),
        (
            _rollout(generation=2, observed=2, replicas=1, updated=0, available=1),
            "activating",
            False,
            True,
            "no replica runs the reverted template yet"
        ),
        (
            _rollout(generation=2, observed=2, replicas=2, updated=1, available=1),
            "activating",
            False,
            True,
            "an old replica is still serving beside the reverted one"
        ),
        (
            _rollout(generation=2, observed=2, replicas=1, updated=1, available=0),
            "activating",
            False,
            False,
            "the reverted pod exists but has not become available"
        ),
        (
            _rollout(generation=2, observed=2, replicas=1, updated=1, available=1),
            "active",
            True,
            True,
            "every replica runs the new template"
        ),
        (
            _rollout(
                generation=3, observed=3, replicas=3, updated=3, available=3, desired=3
            ),
            "active",
            True,
            True,
            "three of three"
        ),
        (
            _rollout(
                generation=3, observed=3, replicas=2, updated=2, available=2, desired=3
            ),
            "activating",
            False,
            True,
            "a three replica service is not rolled out on two"
        ),
        (
            _rollout(
                generation=3, observed=3, replicas=3, updated=3, available=3, desired=1
            ),
            "deactivating",
            False,
            True,
            "surplus replicas are still draining after a scale-down"
        ),
        (
            _rollout(
                generation=1, observed=1, replicas=0, updated=0, available=0, desired=0
            ),
            "degraded",
            False,
            False,
            "zero replicas with no floor stamped is a workload that should be up"
        ),
        (
            _rollout(
                generation=1,
                observed=1,
                replicas=0,
                updated=0,
                available=0,
                desired=0,
                floor=0
            ),
            "inactive",
            True,
            True,
            "zero replicas at a replica floor of zero is the idle resting state"
        ),
        (
            _rollout(
                generation=1,
                observed=1,
                replicas=1,
                updated=1,
                available=1,
                desired=0,
                floor=0
            ),
            "deactivating",
            False,
            True,
            "the last replica is still draining down to idle"
        ),
        (
            _rollout(
                generation=2, observed=2, replicas=2, updated=1, available=1, stuck=True
            ),
            "degraded",
            False,
            False,
            "a rollout past its progress deadline is broken even while the old replica serves"
        ),
        (
            _rollout(
                generation=1,
                observed=1,
                replicas=2,
                updated=2,
                available=2,
                desired=2,
                ready=0
            ),
            "active",
            True,
            True,
            "active is serving whatever ready_replicas the apiserver reported"
        )
    ];
    for (dep, expected, settled, serving, why) in cases {
        health = assess_workload(dep);
        assert health.status.value == expected , f"{why}: got {health.status.value}";
        assert health.is_settled() == settled , f"{why}: settled={health.is_settled()}";
        assert health.is_serving() == serving , f"{why}: serving={health.is_serving()}";
    }
    assert not assess_workload(
        _rollout(generation=2, observed=2, replicas=1, updated=1, available=0),
        crashlooping=True
    ).is_settled();
    assert assess_workload(
        _rollout(generation=2, observed=2, replicas=1, updated=1, available=0),
        crashlooping=True
    ).reason
        == "CrashLoopBackOff";
}


obj FakeCoreV1 {
    has pods: list[any];

    def list_namespaced_pod(namespace: str, **kwargs: any) -> any {
        return SimpleNamespace(items=list(self.pods));
    }

    def list_node(**kwargs: any) -> any {
        return SimpleNamespace(items=[]);
    }
}


def _container(
    ready: bool,
    restarts: int,
    waiting: (str | None) = None,
    last_terminated: bool = False
) -> any {
    return SimpleNamespace(
        name="main",
        ready=ready,
        restart_count=restarts,
        state=SimpleNamespace(
            waiting=SimpleNamespace(reason=waiting) if waiting else None,
            running=None if waiting else SimpleNamespace(),
            terminated=None
        ),
        last_state=SimpleNamespace(
            terminated=SimpleNamespace(exit_code=1) if last_terminated else None
        )
    );
}


def _pod(
    app: str,
    ready: bool,
    restarts: int,
    waiting: (str | None) = None,
    last_terminated: bool = False,
    deleting: bool = False,
    labeled: bool = True,
    statuses: bool = True,
    init_statuses: (list[any] | None) = None,
    phase: str = "Running"
) -> any {
    return SimpleNamespace(
        metadata=SimpleNamespace(
            name=f"{app}-pod",
            labels={"app": app} if labeled else None,
            deletion_timestamp="2026-01-01T00:00:00Z" if deleting else None
        ),
        status=SimpleNamespace(
            phase=phase,
            init_container_statuses=init_statuses,
            container_statuses=[_container(ready, restarts, waiting, last_terminated)]
                if statuses
                else None
        )
    );
}


# restart_count is the lifetime total and never goes down. `jac deploy status`
# read any nonzero count as "crash-looping", so a pod that restarted once while
# its volume attached read degraded through every later rollout. Only a
# container (init containers included) that is not Ready now and has restarted
# is crash-looping, which is the rule the deploy-wait path shares.
test "status reads a container's current state, not its lifetime restart count" {
    import unittest.mock;
    # (label, the app's pod, expected status of a Deployment mid-rollout)
    cases: list[tuple[str, any, str]] = [
        (
            "restarted twice, Ready now",
            _pod("standup", ready=True, restarts=2),
            "activating"
        ),
        (
            "waiting in CrashLoopBackOff",
            _pod("standup", ready=False, restarts=2, waiting="CrashLoopBackOff"),
            "degraded"
        ),
        (
            "not Ready and its last run terminated",
            _pod("standup", ready=False, restarts=3, last_terminated=True),
            "degraded"
        ),
        (
            "not Ready, running, restarted, no last state recorded",
            _pod("standup", ready=False, restarts=3),
            "degraded"
        ),
        (
            "an init container in CrashLoopBackOff",
            _pod(
                "standup",
                ready=False,
                restarts=0,
                waiting="PodInitializing",
                init_statuses=[_container(False, 2, waiting="CrashLoopBackOff")]
            ),
            "degraded"
        ),
        (
            "an init container that finished after a restart",
            _pod(
                "standup",
                ready=True,
                restarts=0,
                init_statuses=[_container(True, 2, last_terminated=True)]
            ),
            "activating"
        ),
        (
            "still starting, never restarted",
            _pod("standup", ready=False, restarts=0, waiting="ContainerCreating"),
            "activating"
        ),
        (
            "an outgoing pod being deleted",
            _pod(
                "standup",
                ready=False,
                restarts=5,
                waiting="CrashLoopBackOff",
                deleting=True
            ),
            "activating"
        ),
        (
            "an evicted pod whose container had restarted",
            _pod(
                "standup", ready=False, restarts=1, last_terminated=True, phase="Failed"
            ),
            "activating"
        ),
        (
            "another app's crash-looping pod",
            _pod("other", ready=False, restarts=5, waiting="CrashLoopBackOff"),
            "activating"
        ),
        (
            "a pod with no labels",
            _pod(
                "standup",
                ready=False,
                restarts=5,
                waiting="CrashLoopBackOff",
                labeled=False
            ),
            "activating"
        ),
        (
            "a pod that reports no container statuses yet",
            _pod("standup", ready=False, restarts=0, statuses=False),
            "activating"
        )
    ];
    deployment = _as_emitted(
        _rollout(generation=2, observed=2, replicas=2, updated=1, available=1),
        "standup"
    );
    core = FakeCoreV1(pods=[]);
    wrong: list[str] = [];
    with unittest.mock.patch(
        "jaclang.scale.deploy.target.kubernetes.kubernetes_target.k8s_cluster_config"
    ), unittest.mock.patch(
        "jaclang.scale.deploy.target.kubernetes.kubernetes_target.client.AppsV1Api",
        return_value=FakeAppsV1(items=[deployment])
    ), unittest.mock.patch(
        "jaclang.scale.deploy.target.kubernetes.kubernetes_target.client.CoreV1Api",
        return_value=core
    ) {
        for (label, pod, expected) in cases {
            core.pods = [pod];
            status = _target().get_full_status("standup");
            app = [
                c
                for c in status["components"]
                if c["name"] == "Jaseci App"
            ][0];
            if app["status"] != expected {
                wrong.append(f"{label}: expected {expected}, got {app['status']}");
            }
        }
    }
    assert wrong == [] , "\n".join(wrong);
    # min_restarts is one threshold for every state, so a waiting container
    # under it is tolerated and one at it is not.
    assert not container_crashlooping(
        _container(False, 1, waiting="CrashLoopBackOff"), 3
    );
    assert container_crashlooping(_container(False, 3, waiting="CrashLoopBackOff"), 3);
    assert container_crashlooping(_container(False, 3), 3);
    assert not container_crashlooping(_container(True, 9), 3);
}


test "a deployed fleet is found by the Deployments the builder emitted" {
    import unittest.mock;
    def member(svc: str, available: int = 1) -> any {
        return _as_emitted(
            _rollout(
                generation=1, observed=1, replicas=1, updated=1, available=available
            ),
            svc,
            "shop"
        );
    }
    legacy = _rollout(generation=1, observed=1, replicas=1, updated=1, available=1);
    legacy.metadata.name = "shop";
    legacy.metadata.labels = _legacy_deployment("shop").metadata.labels;
    # (label, fleet, service passed to scale, expected status, Deployment scaled)
    cases: list[tuple[str, list[any], str, str, str]] = [
        (
            "a solo app and its gateway",
            [member("shop"), member(GATEWAY_NAME)],
            "",
            "active",
            "shop-deployment"
        ),
        (
            "a workspace service named by its [apps] key",
            [member("web"), member("products_app"), member(GATEWAY_NAME)],
            "products_app",
            "active",
            "products-app-deployment"
        ),
        (
            "a fleet with one service still starting",
            [member("web", available=0), member(GATEWAY_NAME)],
            "web",
            "activating",
            "web-deployment"
        ),
        (
            "a pre-0.34.9 Deployment beside another app's fleet",
            [legacy, member("orders"), member(GATEWAY_NAME)],
            "",
            "active",
            "shop"
        )
    ];
    wrong: list[str] = [];
    with unittest.mock.patch(
        "jaclang.scale.deploy.target.kubernetes.kubernetes_target.k8s_cluster_config"
    ) {
        for (label, fleet, service, status, scaled) in cases {
            apps = FakeAppsV1(items=fleet);
            with unittest.mock.patch(
                "jaclang.scale.deploy.target.kubernetes.kubernetes_target.client.AppsV1Api",
                return_value=apps
            ) {
                got = _target("shop", "shop").get_status("shop").status.value;
                if got != status {
                    wrong.append(f"{label}: status {got}, expected {status}");
                }
                try {
                    _target("shop", "shop").scale("shop", 3, service);
                } except Exception as e {
                    wrong.append(f"{label}: scale raised {e}");
                }
                if apps.patched != [(scaled, {"spec": {"replicas": 3}})] {
                    wrong.append(f"{label}: patched {apps.patched}, expected {scaled}");
                }
            }
        }
        with unittest.mock.patch(
            "jaclang.scale.deploy.target.kubernetes.kubernetes_target.client.AppsV1Api",
            return_value=FakeAppsV1(items=[])
        ) {
            got = _target("shop", "shop").get_status("shop").status.value;
            if got != "unknown" {
                wrong.append(f"an undeployed fleet: status {got}, expected unknown");
            }
        }
        # (label, fleet, Deployment the refusal names)
        refusals: list[tuple[str, list[any], str]] = [
            (
                "a workspace with no member named after the app",
                [member("web"), member(GATEWAY_NAME)],
                "pass service as one of ['gateway', 'web']"
            ),
            (
                "a pre-0.34.9 Deployment and another app's member both labelled shop",
                [legacy, member("shop"), member(GATEWAY_NAME)],
                "shop-deployment"
            )
        ];
        for (label, fleet, named) in refusals {
            apps = FakeAppsV1(items=fleet);
            with unittest.mock.patch(
                "jaclang.scale.deploy.target.kubernetes.kubernetes_target.client.AppsV1Api",
                return_value=apps
            ) {
                try {
                    _target("shop", "shop").scale("shop", 3);
                    wrong.append(f"{label}: scale did not refuse");
                } except ValueError as e {
                    if named not in str(e) or apps.patched {
                        wrong.append(f"{label}: {e}, patched {apps.patched}");
                    }
                }
            }
        }
    }
    assert wrong == [] , "\n".join(wrong);
}


# ReplicaSet list order is not guaranteed by the API. Keying a release on the
# bundle digest alone puts every revision of a deployment that shipped that
# bundle into one release, so taking the last one seen would let the API report
# release revision 2 while rolling that service back to revision 1.
# A revert replaces /spec/template wholesale, so the retained template brings
# its own jac-scale.config-revision back with it. The pods come up reading the
# CURRENT Secret, which is the stated intent, so a marker naming an older config
# generation is simply false, and the next deploy reads it as a config change
# and rolls the whole fleet for nothing. Same shape as the controller's own
# pod-template-hash: a field the restored template must not carry back.
test "a restored template drops the config marker it was stamped with" {
    cleaned = restorable_pod_template(
        {
            "metadata": {
                "labels": {"app": "orders", "pod-template-hash": "abc123"},
                "annotations": {"jac-scale.config-revision": "1001", "team": "ops"}
            }
        }
    );

    assert "pod-template-hash" not in cleaned["metadata"]["labels"];
    assert "jac-scale.config-revision" not in cleaned["metadata"]["annotations"] , (
        "the restored template claims a config generation its pods are not "
        "running, and the next deploy rolls the fleet over the difference"
    );
    assert cleaned["metadata"]["annotations"]["team"] == "ops" , (
        "unrelated annotations belong to the release and must survive"
    );
}


test "a restored template with only the config marker keeps no empty annotations" {
    cleaned = restorable_pod_template(
        {"metadata": {"annotations": {"jac-scale.config-revision": "1001"}}}
    );

    assert "annotations" not in cleaned["metadata"];
}


test "a release holds the newest revision of each service, whatever the order" {
    entries = [
        {
            "deployment": "orders-app-deployment",
            "revision": 1,
            "bundle_digest": "aaa",
            "created": "t1"
        },
        {
            "deployment": "orders-app-deployment",
            "revision": 2,
            "bundle_digest": "aaa",
            "created": "t2"
        }
    ];

    for ordered in [entries, list(reversed(entries))] {
        release = releases_from_revisions(ordered)[0];
        assert release["deployments"] == {"orders-app-deployment": 2} , (
            "the release restores the newest revision that carried its bundle, "
            "not whichever the API happened to list last"
        );
        assert release["revision"] == 2;
    }
}


obj _HalfPatchApps {
    has fail_on: str,
        patched: list[any] = [];

    def read_namespaced_deployment(name: str, namespace: str) -> any {
        return SimpleNamespace(
            spec=SimpleNamespace(
                template={"metadata": {"labels": {}}, "spec": {"live": name}}
            )
        );
    }

    def patch_namespaced_deployment(name: str, namespace: str, body: any) -> any {
        value = body[0]["value"];
        if name == self.fail_on and "live" not in dict(value.get("spec") or {}) {
            raise RuntimeError("apiserver rejected the patch");
        }
        self.patched.append((name, dict(value.get("spec") or {}).get("live", "old")));
        return None;
    }
}


# Resolving every target up front stops a rollback that could never complete,
# but the patches still land one at a time. A failure halfway used to leave the
# already reverted services on the old release while the rest served the new
# one: the split this feature exists to prevent.
test "a rollback that fails halfway puts the reverted services back" {
    target = _target(app="orders", namespace="orders");
    api = _HalfPatchApps(fail_on="gateway-deployment");

    stranded = target._restore_templates(
        api,
        "orders",
        ["orders-app-deployment"],
        {"orders-app-deployment": {"spec": {"live": "orders-app-deployment"}}}
    );

    assert stranded == [] , "the reverted deployment must be put back";
    assert api.patched == [("orders-app-deployment", "orders-app-deployment")];
}


test "a compensation that also fails names what is left split" {
    target = _target(app="orders", namespace="orders");
    api = _HalfPatchApps(fail_on="orders-app-deployment");

    stranded = target._restore_templates(
        api, "orders", ["orders-app-deployment"], {"orders-app-deployment": {}}
    );

    assert stranded == ["orders-app-deployment"] , (
        "an operator has to be told which services are still on the old release"
    );
}


# The revision API is scoped by the target's own config, not by the argument,
# so passing another app's name used to return THIS app's revisions with no
# complaint, and rollback_to would revert this app while reporting the other.
test "a target refuses an app it was not built for" {
    target = _target(app="orders", namespace="shared");
    def refusal(call: str) -> str {
        try {
            if call == "get_status" {
                return str(target.get_status("billing").message);
            }
            if call == "get_full_status" {
                return str(target.get_full_status("billing").get("error"));
            }
            if call == "scale" {
                target.scale("billing", 2);
            } else {
                target.list_revisions("billing");
            }
        } except ValueError as e {
            return str(e);
        }
        return "";
    }
    wrong: list[str] = [];
    for call in ["list_revisions", "scale", "get_status", "get_full_status"] {
        text = refusal(call);
        if not ("orders" in text and "billing" in text) {
            wrong.append(f"{call}: {text}");
        }
    }
    assert wrong == [] , "\n".join(wrong);
}


test "the revision API accepts its own app and an unnamed caller" {
    target = _target(app="orders", namespace="shared");

    target._assert_own_app("orders");
    target._assert_own_app("");
}


obj _BrokenFleetApps {
    def list_namespaced_deployment(namespace: str, **kwargs: any) -> any {
        raise RuntimeError("apiserver unavailable");
    }
}


# --- rollback_to, end to end ------------------------------------------------
# Findings 1 and 4 both lived inside this function and neither was reachable
# from a test: the fleet it reverts came from a route table ScaleClient never
# fills, and the undo capture it took to compensate a half-applied revert was
# stripped of the marker that makes putting it back a no-op.

obj _RollbackApps {
    has revisions: dict[str, any],
        fail_on: str = "",
        patched: list[any] = [],
        bodies: list[any] = [],
        reads: list[str] = [];

    def list_namespaced_deployment(namespace: str, **kwargs: any) -> any {
        return SimpleNamespace(
            items=[
                SimpleNamespace(metadata=SimpleNamespace(name=n))
                for n in self.revisions.keys()
            ]
        );
    }

    def list_namespaced_replica_set(namespace: str, **kwargs: any) -> any {
        items: list[any] = [];
        for (dep, revs) in self.revisions.items() {
            for rev in revs {
                items.append(_rs_for(dep, rev));
            }
        }
        return SimpleNamespace(items=items);
    }

    def read_namespaced_deployment(name: str, namespace: str) -> any {
        self.reads.append(name);
        return SimpleNamespace(
            spec=SimpleNamespace(
                template={
                    "metadata": {
                        "labels": {"app": name, "pod-template-hash": "live"},
                        "annotations": {"jac-scale.config-revision": "cfg-live"}
                    },
                    "spec": {"live": name}
                },
                selector={"matchLabels": {"app": name}}
            )
        );
    }

    def patch_namespaced_deployment(name: str, namespace: str, body: any) -> any {
        value = body[0]["value"];
        # The revert patch carries the OLD ReplicaSet's template; the
        # compensating one carries the live template this fake hands back, which
        # is how a restore is told apart from a revert here.
        is_restore = dict(dict(value).get("spec") or {}).get("live") == name;
        if name == self.fail_on and not is_restore {
            raise RuntimeError("apiserver rejected the patch");
        }
        self.patched.append(name);
        self.bodies.append((name, dict(value)));
        return None;
    }
}


def _rs_for(deployment: str, revision: int) -> any {
    digest = "old" if revision == 1 else "new";
    return SimpleNamespace(
        metadata=SimpleNamespace(
            name=f"{deployment}-{revision}",
            annotations={"deployment.kubernetes.io/revision": str(revision)},
            owner_references=[SimpleNamespace(name=deployment)],
            creation_timestamp=None
        ),
        spec=SimpleNamespace(
            replicas=1,
            template=SimpleNamespace(
                spec={
                    "initContainers": [
                        {
                            "name": "jac-pvc-bootstrap",
                            "args": [f"/jac-bundles/bundles/app/{digest}.jab"]
                        }
                    ]
                }
            )
        )
    );
}


import unittest.mock;
import jaclang.scale.deploy.target.kubernetes.target as target_mod;


# Stands in for ApiClient.sanitize_for_serialization, which turns a kubernetes
# model into plain dicts. The fixtures are SimpleNamespaces for the same reason
# the rest of this file uses them, so the stand-in has to do the same flattening
# or rollback_to reads a namespace where the real one reads a dict.
obj _Serializer {
    def sanitize_for_serialization(value: any) -> any {
        if isinstance(value, SimpleNamespace) {
            out: dict[str, any] = {};
            for (key, item) in vars(value).items() {
                out[key] = self.sanitize_for_serialization(item);
            }
            return out;
        }
        return value;
    }
}


obj _FakeClient {
    has apps: any;

    def AppsV1Api -> any {
        return self.apps;
    }

    def ApiClient -> any {
        return _Serializer();
    }
}


"""Drive rollback_to against a fake cluster.

Three stand-ins: the kubernetes client the function builds, the kubeconfig load,
and the post-revert rollout wait. The wait polls a live cluster on a sleep loop
and has its own tests (assess_workload above); what these exercise is
which Deployments a revert touches and in what order."""
def _rollback_with(api: any) -> any {
    with unittest.mock.patch.object(target_mod, "client", _FakeClient(apps=api)) {
        with unittest.mock.patch.object(
            target_mod.KubernetesTarget, "_wait_for_fleet_rollout", return_value=None
        ) {
            with unittest.mock.patch.object(
                target_mod.KubernetesTarget, "_load_cluster_config", return_value=None
            ) {
                t = target_mod.KubernetesTarget(
                    config=KubernetesConfig(app_name="shop", namespace="shop")
                );
                return t.rollback_to("shop", 1);
            }
        }
    }
}


# The whole point of the feature, and until now unreachable from a test: a
# microservice app rolls its ENTIRE fleet back, in an order that never fronts
# restored services with a stale gateway.
test "a rollback reverts the whole microservice fleet, gateway last" {
    api = _RollbackApps(
        revisions={
            "orders-app-deployment": [1, 2],
            "cart-app-deployment": [1, 2],
            "gateway-deployment": [1, 2]
        }
    );

    res = _rollback_with(api);

    assert res.success , res.message;
    assert api.patched
        == ["cart-app-deployment", "orders-app-deployment", "gateway-deployment"] , f"the fleet reverts services first and the gateway last: {api.patched}";
}


"""Drive a rollback whose patch fails on `fail_on`, so the compensating restore
runs and its captured template can be inspected."""
def _rollback_failing_on(name: str) -> any {
    api = _RollbackApps(
        revisions={
            "cart-app-deployment": [1, 2],
            "orders-app-deployment": [1, 2],
            "gateway-deployment": [1, 2]
        },
        fail_on=name
    );
    return (_rollback_with(api), api);
}


# The undo capture is the template that is ALREADY live, so putting it back has
# to be a no-op. Running it through restorable_pod_template stripped the current
# jac-scale.config-revision, which turned the compensation into a real template
# change: a failed rollback rolled the restored services once for nothing, and
# the next deploy rolled them again to restamp the marker.
test "a compensating restore puts back the marker the live template carried" {
    (res, api) = _rollback_failing_on("orders-app-deployment");

    assert not res.success , "the patch was rejected, so the rollback failed";
    restores = [
        b
        for b in api.bodies
        if dict(b[1].get("spec") or {}).get("live")
    ];
    assert restores , "the reverted service must be put back";
    (name, body) = restores[0];
    marker = dict(dict(body.get("metadata") or {}).get("annotations") or {}).get(
        "jac-scale.config-revision"
    );
    assert marker == "cfg-live" , (
        f"the restore dropped the live config marker ({marker}), so putting the "
        "template back is a template CHANGE and rolls the service for nothing"
    );
}


obj _RetentionApps {
    has broken: str = "";

    def list_namespaced_deployment(namespace: str, **kwargs: any) -> any {
        if self.broken == "deployments" {
            raise RuntimeError("deployments is forbidden: RBAC");
        }
        pending = {
            "initContainers": [
                {
                    "name": "jac-bootstrap",
                    "args": ["/jac-bundles/bundles/app/pending.jab"]
                }
            ]
        };
        return SimpleNamespace(
            items=[
                SimpleNamespace(
                    metadata=SimpleNamespace(name="app-deployment"),
                    spec=SimpleNamespace(template=SimpleNamespace(spec=pending))
                )
            ]
        );
    }

    def list_namespaced_replica_set(namespace: str, **kwargs: any) -> any {
        if self.broken == "replicasets" {
            raise RuntimeError("replicasets is forbidden: RBAC");
        }
        return SimpleNamespace(items=[_rs_for("app-deployment", 1)]);
    }
}


# The keep-set is strict; a deploy that cannot read it warns and skips the prune.
test "the retention keep-set covers every template and refuses an unreadable cluster" {
    import from jaclang.scale.models.progress { CallbackSink, ProgressEvent }
    for (broken, expected) in [
        ("replicasets", None),
        ("deployments", None),
        ("", {"bundles/app/old.jab", "bundles/app/pending.jab"})
    ] {
        api = _RetentionApps(broken=broken);
        keys: (set[str] | None) = None;
        deploy_keys: set[str] = set();
        events: list[ProgressEvent] = [];
        sink = CallbackSink(callback=lambda (e: ProgressEvent) { events.append(e); });

        with unittest.mock.patch.object(target_mod, "client", _FakeClient(apps=api)) {
            with unittest.mock.patch.object(
                target_mod.KubernetesTarget, "_load_cluster_config", return_value=None
            ) {
                t = target_mod.KubernetesTarget(
                    config=KubernetesConfig(app_name="shop", namespace="shop"),
                    events=sink
                );
                try {
                    keys = t.referenced_bundle_keys("shop");
                } except Exception {
                    keys = None;
                }
                deploy_keys = t._bundle_keep_set();
                if broken {
                    assert t.list_revisions("shop") == [] , (
                        f"{broken}: list_revisions stays lenient; only the keep-set is strict"
                    );
                }
            }
        }

        assert keys == expected , (
            f"unlisted {broken or 'nothing'}: got {keys}; an empty keep-set tells a "
            "pruner to delete every bundle the app references"
        );
        assert deploy_keys == (expected or set()) , (
            f"unlisted {broken or 'nothing'}: the deploy pruned against {deploy_keys}"
        );
        warnings = [
            e.message
            for e in events
            if e.status == "warn"
        ];
        assert bool(warnings) == bool(broken) , (
            f"unlisted {broken or 'nothing'}: warnings {warnings}"
        );
    }
}


test "the autoscaler's view is reachable from the public SDK" {
    # Before this, asking why a workload sat at zero meant importing internal
    # module paths and wiring three Kubernetes API clients by hand, so the
    # capability existed and no application could use it.
    assert hasattr(ScaleClient, "autoscaler_status");
    assert hasattr(ScaleClient, "watch_autoscaler_transitions");
    assert AutoscalerRuntimeStatus is not None;
    assert AutoscalerTransition is not None;

    # The scale-target name a caller no longer has to know the shape of: which
    # autoscaler resource is live depends on the scaling mode, and deriving it
    # is what the abstraction is for.
    assert ScaleClient()._scale_target_name("orders") == "orders-deployment";
}
