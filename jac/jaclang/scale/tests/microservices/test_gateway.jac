import json;
import os;
import tempfile;
import from pathlib { Path }

test "resolve strips prefix and preserves walker path" {
    reg = ServiceRegistry();
    reg.register(
        ServiceEntry(
            name="orders",
            file="orders.jac",
            prefix="/api/orders",
            port=8001,
            url="http://127.0.0.1:8001",
            status=ServiceStatus.HEALTHY
        )
    );
    gw = MicroserviceGateway(registry=reg);

    svc = reg.entries["orders"];
    url = gw.resolve_target_url(svc, "/api/orders/walker/list_orders", "");
    assert url == "http://127.0.0.1:8001/walker/list_orders";
}

test "resolve strips prefix and preserves function path" {
    reg = ServiceRegistry();
    reg.register(
        ServiceEntry(
            name="orders",
            file="orders.jac",
            prefix="/api/orders",
            port=8001,
            url="http://127.0.0.1:8001",
            status=ServiceStatus.HEALTHY
        )
    );
    gw = MicroserviceGateway(registry=reg);

    svc = reg.entries["orders"];
    url = gw.resolve_target_url(svc, "/api/orders/function/get_total", "");
    assert url == "http://127.0.0.1:8001/function/get_total";
}

test "resolve appends query string" {
    reg = ServiceRegistry();
    reg.register(
        ServiceEntry(
            name="orders",
            file="orders.jac",
            prefix="/api/orders",
            port=8001,
            url="http://127.0.0.1:8001",
            status=ServiceStatus.HEALTHY
        )
    );
    gw = MicroserviceGateway(registry=reg);

    svc = reg.entries["orders"];
    url = gw.resolve_target_url(svc, "/api/orders/walker/list", "limit=10");
    assert url == "http://127.0.0.1:8001/walker/list?limit=10";
}

test "resolve exact prefix returns root" {
    reg = ServiceRegistry();
    reg.register(
        ServiceEntry(
            name="orders",
            file="orders.jac",
            prefix="/api/orders",
            port=8001,
            url="http://127.0.0.1:8001",
            status=ServiceStatus.HEALTHY
        )
    );
    gw = MicroserviceGateway(registry=reg);

    svc = reg.entries["orders"];
    url = gw.resolve_target_url(svc, "/api/orders", "");
    assert url == "http://127.0.0.1:8001/";
}

test "resolve no query string omits question mark" {
    reg = ServiceRegistry();
    reg.register(
        ServiceEntry(
            name="orders",
            file="orders.jac",
            prefix="/api/orders",
            port=8001,
            url="http://127.0.0.1:8001",
            status=ServiceStatus.HEALTHY
        )
    );
    gw = MicroserviceGateway(registry=reg);

    svc = reg.entries["orders"];
    url = gw.resolve_target_url(svc, "/api/orders/walker/list", "");
    assert "?" not in url;
}

test "resolve_target_url prefers the sv_registry URL over service_entry.url" {
    import from jaclang.server { sv_client }

    reg = ServiceRegistry();
    reg.register(
        ServiceEntry(
            name="orders",
            file="orders.jac",
            prefix="/api/orders",
            port=8001,
            url="http://127.0.0.1:8001",
            status=ServiceStatus.HEALTHY
        )
    );
    gw = MicroserviceGateway(registry=reg);

    sv_client.register("orders", "http://override.test.local:9999");
    try {
        svc = reg.entries["orders"];
        url = gw.resolve_target_url(svc, "/api/orders/walker/list", "");
        assert url == "http://override.test.local:9999/walker/list";
    } finally {
        sv_client.unregister("orders");
    }
}

test "resolve_target_url falls back to service_entry.url when sv_registry has no entry" {
    reg = ServiceRegistry();
    reg.register(
        ServiceEntry(
            name="orders",
            file="orders.jac",
            prefix="/api/orders",
            port=8001,
            url="http://127.0.0.1:8001",
            status=ServiceStatus.HEALTHY
        )
    );
    gw = MicroserviceGateway(registry=reg);

    svc = reg.entries["orders"];

    url = gw.resolve_target_url(svc, "/api/orders/walker/list", "");
    assert url == "http://127.0.0.1:8001/walker/list";
}

test "JacRuntime.get_sv_registry returns a snapshot, not a live view" {
    import jaclang;
    import from jaclang.server { sv_client }

    sv_client.register("snapshot_test", "http://a.test:1");
    try {
        snap = jaclang.JacRuntime.get_sv_registry();
        assert snap.get("snapshot_test") == "http://a.test:1";
        snap["snapshot_test"] = "http://mutated.test:2";

        fresh = jaclang.JacRuntime.get_sv_registry();
        assert fresh.get("snapshot_test") == "http://a.test:1";
    } finally {
        sv_client.unregister("snapshot_test");
    }
}

test "health endpoint returns service summary" {
    reg = ServiceRegistry();
    reg.register(
        ServiceEntry(
            name="orders",
            file="orders.jac",
            prefix="/api/orders",
            port=8001,
            url="http://127.0.0.1:8001",
            status=ServiceStatus.HEALTHY
        )
    );
    gw = MicroserviceGateway(registry=reg);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);
    resp = client.get("/health");
    assert resp.status_code == 200;
    data = resp.json();
    assert data["status"] == "healthy";
    assert "orders" in data["services"];
}

test "/healthz/live returns 200 always (liveness, no drain check)" {
    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);
    try {
        resp = client.get("/healthz/live");
        assert resp.status_code == 200;
        assert resp.json()["status"] == "alive";

        gw.drain.start("test");
        resp2 = client.get("/healthz/live");
        assert resp2.status_code == 200;
    } finally {
        gw.drain.reset();
    }
}


test "/healthz/ready returns 200 normally, 503 during drain (readiness)" {
    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);
    try {
        resp = client.get("/healthz/ready");
        assert resp.status_code == 200;
        assert resp.json()["status"] == "ready";

        gw.drain.start("test");
        resp2 = client.get("/healthz/ready");
        assert resp2.status_code == 503 , (
            "readiness must 503 during drain so kube-proxy removes "
            "the pod from Endpoints"
        );
        body = resp2.json();
        assert body["ready"] is False;
        assert body["status"] == "draining";
    } finally {
        gw.drain.reset();
    }
}


test "healthz returns 200 from gateway, not 404 from builtin passthrough" {
    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);
    resp = client.get("/healthz");
    assert resp.status_code == 200 , (
        f"/healthz must return 200 (gateway-local) even with empty registry, "
        f"got {resp.status_code}"
    );
    data = resp.json();
    assert data["status"] == "healthy";
}

test "unmatched path returns 404" {
    reg = ServiceRegistry();
    reg.register(
        ServiceEntry(
            name="orders",
            file="orders.jac",
            prefix="/api/orders",
            port=8001,
            url="http://127.0.0.1:8001",
            status=ServiceStatus.HEALTHY
        )
    );
    gw = MicroserviceGateway(registry=reg);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);
    resp = client.get("/api/unknown/walker/thing");
    assert resp.status_code == 404;
}

test "browser navigation to a client route gets the SPA index (history fallback)" {
    tmp = tempfile.mkdtemp();
    dist = Path(tmp) / "dist";
    dist.mkdir(parents=True);
    (dist / "index.html").write_text("<html><body>spa-shell</body></html>");

    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg, client_dist_dir=str(dist));
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);

    resp = client.get("/littlex", headers={"Accept": "text/html"});
    assert resp.status_code == 200 , (
        f"a browser deep link into a client-side route must serve the SPA "
        f"shell, got {resp.status_code}"
    );
    assert "spa-shell" in resp.text;

    api_resp = client.get("/littlex", headers={"Accept": "application/json"});
    assert api_resp.status_code == 404 , (
        "API clients must keep getting the JSON 404 envelope, not HTML"
    );
}

"""Serve the JSON payload `answers` holds for each `path?query` and 404 anything
else, gzipping the body whenever the request accepts it, the way a real
service's compression middleware does; returns (server, port). An answer that
is callable is called with the request's headers and what it returns is served."""
def _serve_owned(answers: dict[str, any]) -> tuple[any, ...] {
    import gzip;
    import http.server;
    import json;
    import threading;

    def _do_get(handler_self: any) {
        payload = answers.get(handler_self.path);
        if callable(payload) {
            payload = payload(handler_self.headers);
        }
        status = 200 if payload is not None else 404;
        if isinstance(payload, dict) and "__status__" in payload {
            status = payload["__status__"];
            payload = {
                k: v
                for (k, v) in payload.items()
                if k != "__status__"
            };
        }
        body = json.dumps(payload or {"error": "Node not found"}).encode();
        zipped = "gzip" in handler_self.headers.get("Accept-Encoding", "");
        if zipped {
            body = gzip.compress(body);
        }
        handler_self.send_response(status);
        handler_self.send_header("Content-Type", "application/json");
        if zipped {
            handler_self.send_header("Content-Encoding", "gzip");
        }
        handler_self.send_header("Content-Length", str(len(body)));
        handler_self.end_headers();
        handler_self.wfile.write(body);
    }

    def _log_quiet(handler_self: any, fmt: str, *args: any) {}

    handler_cls = type(
        "_OwnedHandler",
        (http.server.BaseHTTPRequestHandler, ),
        {"do_GET": _do_get, "log_message": _log_quiet}
    );
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler_cls);
    t = threading.Thread(target=srv.serve_forever, daemon=True);
    t.start();
    return (srv, srv.server_address[1]);
}


def _json_body(resp: any) -> any {
    import gzip;
    import json;
    raw = resp.content;
    if resp.headers.get("content-encoding") == "gzip" {
        raw = gzip.decompress(raw);
    }
    return json.loads(raw);
}


"""One service's page of `r`'s neighbors: an edge per (seq, node) pair."""
def _neighbors(
    rows: list[tuple[int, str]], more: bool, resume: (str | None) = None
) -> dict[str, any] {
    edges = [
        {"id": f"e{seq}", "from": "r", "to": nid, "cursor": f"{seq}.e{seq}"}
        for (seq, nid) in rows
    ];
    return {
        "id": "r",
        "dir": "out",
        "nodes": [{"id": nid, "type": "Doc"} for (_, nid) in rows],
        "edges": edges,
        "next_cursor": resume or (edges[-1]["cursor"] if more and edges else None)
    };
}


test "graph reads reach every service that can read the node, compressed or not" {
    # Both services share root r but each loads only its own neighbors, so a
    # page is the edge-ordered merge of both services' pages for the same
    # cursor; a node only one service can read is answered by that one.
    (srv_a, port_a) = _serve_owned(
        {
            "/graph/node?id=a": {"id": "a"},
            "/graph/neighbors?id=r&limit=2": _neighbors([(1, "a"), (3, "c")], True),
            "/graph/neighbors?id=r&limit=5": _neighbors([(1, "a"), (3, "c")], False),
            "/graph/neighbors?id=r&limit=2&cursor=2.e2": _neighbors([(3, "c")], False),
            "/graph/neighbors?id=r&limit=3": _neighbors([], False, "5.e5"),
            "/graph/neighbors?id=r&type=Task": {
                "__status__": 400,
                "error": "Unknown node type",
                "code": "unknown_type"
            },
            "/graph/neighbors?id=r&type=Nope": {
                "__status__": 400,
                "error": "Unknown node type",
                "code": "unknown_type"
            }
        }
    );
    (srv_b, port_b) = _serve_owned(
        {
            "/graph/node?id=b": {"id": "b"},
            "/graph/neighbors?id=r&limit=2": _neighbors([(2, "b"), (4, "d")], False),
            "/graph/neighbors?id=r&limit=5": _neighbors([(2, "b"), (4, "d")], False),
            "/graph/neighbors?id=r&limit=2&cursor=2.e2": _neighbors([(4, "d")], False),
            "/graph/neighbors?id=r&limit=3": _neighbors([(2, "b"), (7, "g")], False),
            "/graph/neighbors?id=r&type=Task": _neighbors([(2, "b")], False),
            "/graph/neighbors?id=r&type=Nope": {
                "__status__": 400,
                "error": "Unknown node type",
                "code": "unknown_type"
            }
        }
    );
    reg = ServiceRegistry();
    for (name, port) in [("analytics", port_a), ("guestbook", port_b)] {
        reg.register(
            ServiceEntry(
                name=name,
                file=f"{name}.jac",
                prefix=f"/{name}",
                port=port,
                url=f"http://127.0.0.1:{port}",
                status=ServiceStatus.HEALTHY
            )
        );
    }
    reg.register(
        ServiceEntry(
            name="stopped",
            file="stopped.jac",
            prefix="/stopped",
            port=1,
            url="http://127.0.0.1:1",
            status=ServiceStatus.STOPPED
        )
    );
    gw = MicroserviceGateway(registry=reg);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);
    # (path, Accept-Encoding, status, node ids, next cursor): the browser's gzip
    # never breaks the merge, a stopped service is skipped.
    rows = [
        ("/graph/node?id=a", "identity", 200, None, None),
        ("/graph/node?id=b", "gzip, deflate, br", 200, None, None),
        ("/graph/neighbors?id=r&limit=2", "gzip, deflate, br", 200, ["a", "b"], "2.e2"),
        ("/graph/neighbors?id=r&limit=2&cursor=2.e2", "gzip", 200, ["c", "d"], None),
        ("/graph/neighbors?id=r&limit=5", "identity", 200, ["a", "b", "c", "d"], None),
        # A service that stopped early at 5 has not ruled out rows before 7.
        ("/graph/neighbors?id=r&limit=3", "identity", 200, ["b"], "5.e5"),
        # Only one service loads Task; the other's "unknown type" is not an error.
        ("/graph/neighbors?id=r&type=Task", "identity", 200, ["b"], None),
        ("/graph/neighbors?id=r&type=Nope", "identity", 400, None, None),
        ("/graph/node?id=nobody", "gzip, deflate, br", 404, None, None),
        ("/graph/neighbors?id=nobody", "gzip, deflate, br", 404, None, None)
    ];
    try {
        for (path, encoding, status, ids, cursor) in rows {
            resp = client.get(path, headers={"Accept-Encoding": encoding});
            assert resp.status_code == status , (path, encoding, resp.status_code);
            if status != 200 {
                continue;
            }
            body = _json_body(resp);
            if ids is None {
                assert body["id"] == path.split("=")[1] , (path, body);
            } else {
                assert [n["id"] for n in body["nodes"]] == ids , (path, body);
                assert body["next_cursor"] == cursor , (path, body);
            }
        }
        # A routable service that does not answer must not let the others
        # advance the shared cursor past rows it still holds.
        down = ServiceRegistry();
        down.register(
            ServiceEntry(
                name="analytics",
                file="analytics.jac",
                prefix="/analytics",
                port=port_a,
                url=f"http://127.0.0.1:{port_a}",
                status=ServiceStatus.HEALTHY
            )
        );
        down.register(
            ServiceEntry(
                name="silent",
                file="silent.jac",
                prefix="/silent",
                port=1,
                url="http://127.0.0.1:1",
                status=ServiceStatus.HEALTHY
            )
        );
        gw_down = MicroserviceGateway(registry=down);
        gw_down.setup();
        resp = TestClient(gw_down.app).get("/graph/neighbors?id=r&limit=2");
        assert resp.status_code == 503 , (resp.status_code, resp.text);
    } finally {
        srv_a.shutdown();
        srv_b.shutdown();
    }
}

"""Two services answer only once both have been asked, so a gateway that asks
them in turn never gets the first answer. A service that keeps its own user
store refuses the gateway admin's token and answers the fleet's bridge secret.
A member registered with no port is stopped, so it is never asked."""
test "GET /admin/schedules through the gateway route is admin-only and merges the fleet" {
    names = {"orders": "nightly", "billing": "dunning"};
    def listing(service: str) -> dict[str, any] {
        return {
            "ok": True,
            "data": {
                "namespace": f"{service}.app",
                "schedules": [{"name": names[service], "last_run": None}]
            }
        };
    }
    both_asked = threading.Barrier(2);
    def once_both_asked(service: str) -> any {
        def answer(headers: any) -> any {
            both_asked.`wait(timeout=5.0);
            return listing(service);
        }
        return answer;
    }
    presented: list[str] = [];
    def to_the_fleet_only(headers: any) -> any {
        presented.append(str(headers.get("Authorization") or ""));
        if presented[-1] == "Bearer fleet-secret" {
            return listing("orders");
        }
        return {"__status__": 403, "ok": False, "error": {"code": "FORBIDDEN"}};
    }
    (srv_orders, orders) = _serve_owned(
        {"/admin/schedules": once_both_asked("orders")}
    );
    (srv_billing, billing) = _serve_owned(
        {"/admin/schedules": once_both_asked("billing")}
    );
    (srv_ledger, ledger) = _serve_owned(
        {"/admin/schedules": {"__status__": 500, "ok": False}}
    );
    (srv_locked, locked) = _serve_owned({"/admin/schedules": to_the_fleet_only});
    (srv_bare, bare) = _serve_owned({});
    (srv_gone, gone) = _serve_owned({});
    srv_gone.shutdown();
    srv_gone.server_close();

    reg = ServiceRegistry();
    gw = MicroserviceGateway(
        registry=reg, base_path=tempfile.mkdtemp(prefix="jac-gw-schedules-")
    );
    gw.setup();
    assert gw.server is not None , "the admin API must be installed for the route";
    users = gw.user_manager;
    tag = os.urandom(4).hex();
    admin = "Bearer "
        + users.create_jwt_token(
            str(
                users.create_internal_user(
                    "root" + tag, "correct horse battery", "admin"
                )["user_id"]
            )
        );
    member = "Bearer "
        + users.create_jwt_token(
            str(
                users.create_internal_user("member" + tag, "correct horse battery")[
                    "user_id"
                ]
            )
        );

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);
    saved = os.environ.get(BRIDGE_TOKEN_ENV);
    try {
        for (who, fleet, bridge, asked_with, status, services, unanswered) in [
            ("", {"orders": locked}, "", [], 403, [], {}),
            (member, {"orders": locked}, "", [], 403, [], {}),
            (
                admin,
                {
                    "orders": orders,
                    "billing": billing,
                    "ledger": ledger,
                    "search": gone,
                    "archive": 0
                },
                "",
                [],
                200,
                ["orders", "billing"],
                {"ledger": 500, "search": None, "archive": None}
            ),
            (admin, {"orders": locked}, "", [admin], 403, [], {}),
            (
                admin,
                {"orders": locked},
                "fleet-secret",
                ["Bearer fleet-secret"],
                200,
                ["orders"],
                {}
            ),
            (admin, {"orders": bare}, "", [], 502, [], {"orders": 404})
        ] {
            reg.entries.clear();
            for (name, port) in fleet.items() {
                reg.register(_entry(name, f"/{name}", port));
                if not port {
                    reg.entries[name].status = ServiceStatus.STOPPED;
                }
            }
            if bridge {
                os.environ[BRIDGE_TOKEN_ENV] = bridge;
            } else {
                os.environ.pop(BRIDGE_TOKEN_ENV, None);
            }
            presented.clear();
            headers = {"Accept-Encoding": "gzip"};
            if who {
                headers["Authorization"] = who;
            }
            resp = client.get("/admin/schedules", headers=headers);
            body = _json_body(resp);
            data = body.get("data") or {};
            asked = (who == admin, sorted(fleet), bridge, resp.status_code, body);
            assert resp.status_code == status and body["ok"] is (status == 200) , asked;
            assert presented == asked_with , (asked, presented);
            assert data.get("services", []) == services , asked;
            assert {m["service"]: m["status"] for m in data.get("unanswered", [])}
                == unanswered , asked;
            assert [
                (r["name"], r["service"], r["namespace"])
                for r in data.get("schedules", [])
            ]
                == [(names[svc], svc, f"{svc}.app") for svc in services] , asked;
        }
    } finally {
        if saved is None {
            os.environ.pop(BRIDGE_TOKEN_ENV, None);
        } else {
            os.environ[BRIDGE_TOKEN_ENV] = saved;
        }
        for srv in [srv_orders, srv_billing, srv_ledger, srv_locked, srv_bare] {
            srv.shutdown();
        }
    }
}

"""Answers every GET with `payload` as a JSON 404, so a probing gateway asks
each service in turn, and records the Host header each request actually
carried, so a test can verify the header genuinely reached the wire -- not just
that a headers dict was built correctly in memory."""
def _serve_capturing(payload: dict[str, any]) -> tuple[any, ...] {
    import http.server;
    import json;
    import threading;

    body = json.dumps(payload).encode();
    observed_hosts: list[str] = [];

    def _do_get(handler_self: any) {
        observed_hosts.append(handler_self.headers.get("Host", ""));
        handler_self.send_response(404);
        handler_self.send_header("Content-Type", "application/json");
        handler_self.send_header("Content-Length", str(len(body)));
        handler_self.end_headers();
        handler_self.wfile.write(body);
    }

    def _log_quiet(handler_self: any, fmt: str, *args: any) {}

    handler_cls = type(
        "_CapturingHandler",
        (http.server.BaseHTTPRequestHandler, ),
        {"do_GET": _do_get, "log_message": _log_quiet}
    );
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler_cls);
    t = threading.Thread(target=srv.serve_forever, daemon=True);
    t.start();
    return (srv, srv.server_address[1], observed_hosts);
}

# Two ServiceEntry's share one backing URL (simulating "both point at the
# shared KEDA interceptor proxy") but carry different host_override values.
# If the Host header genuinely
# reaches the socket -- not just a headers dict built in memory -- the real
# loopback server behind that one URL must observe two distinct Host values,
# one per service, exactly the mechanism the interceptor relies on to tell
# which HTTP-activated target a request is actually for.
test "forwarded requests carry each service's own host_override as the wire Host header" {
    (srv, port, observed_hosts) = _serve_capturing({"error": "Node not found"});

    reg = ServiceRegistry();
    reg.register(
        ServiceEntry(
            name="orders_app",
            file="orders_app.jac",
            prefix="/orders",
            port=port,
            url=f"http://127.0.0.1:{port}",
            host_override="orders-app-service.shop.svc.cluster.local",
            status=ServiceStatus.HEALTHY
        )
    );
    reg.register(
        ServiceEntry(
            name="cart_app",
            file="cart_app.jac",
            prefix="/cart",
            port=port,
            url=f"http://127.0.0.1:{port}",
            host_override="cart-app-service.shop.svc.cluster.local",
            status=ServiceStatus.HEALTHY
        )
    );
    gw = MicroserviceGateway(registry=reg);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);
    try {
        resp = client.get("/graph/node?id=unowned");
        assert resp.status_code == 404;
        assert set(observed_hosts)
            == {
                "orders-app-service.shop.svc.cluster.local",
                "cart-app-service.shop.svc.cluster.local"
            } , (
            f"expected the wire Host header to carry each service's own "
            f"host_override, observed: {observed_hosts}"
        );
    } finally {
        srv.shutdown();
    }
}

test "build_gateway_metrics returns a fresh registry with both collectors" {
    import from jaclang.scale.runtime.middleware.metrics { build_gateway_metrics }
    (registry, requests, duration) = build_gateway_metrics();
    assert registry is not None;
    assert requests is not None;
    assert duration is not None;
}

test "classify_outcome maps status codes to label values" {
    import from jaclang.scale.runtime.middleware.metrics { classify_outcome }
    assert classify_outcome(200) == "2xx";
    assert classify_outcome(302) == "3xx";
    assert classify_outcome(404) == "4xx";
    assert classify_outcome(503) == "5xx";
    assert classify_outcome(0) == "err";
}

test "gateway /metrics returns Prometheus exposition after a request" {
    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);

    client.get("/health");

    resp = client.get("/metrics");
    assert resp.status_code == 200;
    body = resp.text;

    assert "jaclang_scale_gateway_requests_total" in body;
    assert "jaclang_scale_gateway_request_duration_seconds" in body;

    assert "__health__" in body;
}

test "service-down returns standardized envelope with SERVICE_UNAVAILABLE + Retry-After" {
    reg = ServiceRegistry();
    reg.register(
        ServiceEntry(
            name="orders",
            file="orders.jac",
            prefix="/api/orders",
            port=8001,
            url="http://127.0.0.1:8001",
            status=ServiceStatus.STOPPED
        )
    );
    gw = MicroserviceGateway(registry=reg);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);
    resp = client.get("/api/orders/walker/list");

    assert resp.status_code == 503;
    body = resp.json();
    assert body["ok"] is False;
    assert body["error"]["code"] == "SERVICE_UNAVAILABLE";
    assert body["error"]["service"] == "orders";
    assert body["meta"]["http_status"] == 503;

    assert resp.headers.get("retry-after") == "2";
}

test "an unreachable service returns BAD_GATEWAY (502) without Retry-After" {
    reg = ServiceRegistry();
    reg.register(
        ServiceEntry(
            name="orders",
            file="orders.jac",
            prefix="/api/orders",
            port=8001,
            url="http://127.0.0.1:8001",
            status=ServiceStatus.HEALTHY
        )
    );
    gw = MicroserviceGateway(registry=reg);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);
    resp = client.get("/api/orders/walker/list");

    assert resp.status_code == 502;
    body = resp.json();
    assert body["error"]["code"] == "BAD_GATEWAY";
    assert body["error"]["service"] == "orders";
    assert resp.headers.get("retry-after") is None;
}

test "a service that accepts but never answers returns GATEWAY_TIMEOUT (504)" {
    import socket;
    import shutil;
    import from jaclang.scale.config.config_loader {
        get_scale_config,
        reset_scale_config
    }
    silent = socket.socket();
    silent.bind(("127.0.0.1", 0));
    silent.listen(4);
    port = silent.getsockname()[1];
    project = tempfile.mkdtemp(prefix="jac-gw-timeout-");
    (Path(project) / "jac.toml").write_text(
        '[project]\nname = "shop"\n\n[scale.gateway]\nhttp_forward_timeout = 1\n',
        encoding="utf-8"
    );
    reset_scale_config();
    try {
        get_scale_config(project_dir=Path(project));
        reg = ServiceRegistry();
        reg.register(
            ServiceEntry(
                name="orders",
                file="orders.jac",
                prefix="/api/orders",
                port=port,
                url=f"http://127.0.0.1:{port}",
                status=ServiceStatus.HEALTHY
            )
        );
        gw = MicroserviceGateway(registry=reg);
        gw.setup();
        import from jaclang.testing.testkit { ServingTestClient as TestClient }
        resp = TestClient(gw.app).get("/api/orders/walker/list");
    } finally {
        silent.close();
        reset_scale_config();
        shutil.rmtree(project, ignore_errors=True);
    }
    assert resp.status_code == 504;
    assert resp.json()["error"]["code"] == "GATEWAY_TIMEOUT";
}

test "unmatched path returns NOT_FOUND envelope" {
    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);
    resp = client.get("/this/does/not/match");

    assert resp.status_code == 404;
    body = resp.json();
    assert body["ok"] is False;
    assert body["error"]["code"] == "NOT_FOUND";

    assert "/this/does/not/match" in body["error"]["message"];
}

test "error envelope carries the request's trace id for correlation" {
    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);
    resp = client.get(
        "/this/does/not/match", headers={"X-Trace-Id": "trace-for-error-corr"}
    );
    assert resp.status_code == 404;
    body = resp.json();
    assert body["error"]["trace_id"] == "trace-for-error-corr";
}

test "_prefixed_paths prepends the service prefix to every key" {
    import from jaclang.scale.runtime.gateway.openapi_agg { _prefixed_paths }
    raw = {
        "/function/list_products": {"post": {"summary": "list"}},
        "/function/get_product": {"post": {"summary": "get"}}
    };
    out = _prefixed_paths(raw, "/api/products");
    assert "/api/products/function/list_products" in out;
    assert "/api/products/function/get_product" in out;

    assert "/function/list_products" not in out;
}

test "_prefixed_paths handles prefix with trailing slash" {
    import from jaclang.scale.runtime.gateway.openapi_agg { _prefixed_paths }
    out = _prefixed_paths({"/function/x": {"post": {}}}, "/api/products/");

    assert "/api/products/function/x" in out;
}

test "gateway /docs returns Swagger HTML pointing at /openapi.json" {
    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);
    resp = client.get("/docs");
    assert resp.status_code == 200;
    body = resp.text;
    assert "swagger-ui" in body.lower() or "Swagger" in body;
    assert "/openapi.json" in body;
}

test "gateway /openapi.json returns a minimal doc when no services reachable" {
    reg = ServiceRegistry();
    reg.register(
        ServiceEntry(
            name="unreachable",
            file="x.jac",
            prefix="/api/x",
            port=9,
            url="http://127.0.0.1:9",
            status=ServiceStatus.HEALTHY
        )
    );
    gw = MicroserviceGateway(registry=reg);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);
    resp = client.get("/openapi.json");
    assert resp.status_code == 200;
    doc = resp.json();
    assert doc["openapi"].startswith("3.");

    assert "/health" in doc["paths"];
    assert "/metrics" in doc["paths"];
}

test "gateway /openapi.json is its own route - not proxied to a service" {
    reg = ServiceRegistry();
    reg.register(
        ServiceEntry(
            name="orders",
            file="orders.jac",
            prefix="/api/orders",
            port=8001,
            url="http://127.0.0.1:8001",
            status=ServiceStatus.HEALTHY
        )
    );
    gw = MicroserviceGateway(registry=reg);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);
    resp = client.get("/openapi.json");

    assert resp.status_code == 200;
    assert resp.json().get("openapi", "").startswith("3.");
}

test "gateway /metrics is its own route - not proxied to a service" {
    reg = ServiceRegistry();
    reg.register(
        ServiceEntry(
            name="orders",
            file="orders.jac",
            prefix="/api/orders",
            port=8001,
            url="http://127.0.0.1:8001",
            status=ServiceStatus.HEALTHY
        )
    );
    gw = MicroserviceGateway(registry=reg);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);
    resp = client.get("/metrics");

    assert resp.status_code == 200;
    assert "jaclang_scale_gateway_requests_total" in resp.text;
}

test "unhealthy service returns 503" {
    reg = ServiceRegistry();
    reg.register(
        ServiceEntry(
            name="orders",
            file="orders.jac",
            prefix="/api/orders",
            port=8001,
            url="http://127.0.0.1:8001",
            status=ServiceStatus.UNHEALTHY
        )
    );
    gw = MicroserviceGateway(registry=reg);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);
    resp = client.get("/api/orders/walker/list");
    assert resp.status_code == 503;
}

test "stopped service returns 503" {
    reg = ServiceRegistry();
    reg.register(
        ServiceEntry(
            name="orders",
            file="orders.jac",
            prefix="/api/orders",
            port=8001,
            url="http://127.0.0.1:8001",
            status=ServiceStatus.STOPPED
        )
    );
    gw = MicroserviceGateway(registry=reg);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);
    resp = client.get("/api/orders/walker/list");
    assert resp.status_code == 503;
}

test "empty registry returns 404" {
    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);
    resp = client.get("/api/anything/walker/test");
    assert resp.status_code == 404;
}

test "serve static returns file with correct mime type" {
    tmp = tempfile.mkdtemp();
    assets_dir = Path(tmp) / "assets";
    assets_dir.mkdir();
    js_file = assets_dir / "app.js";
    js_file.write_text("console.log('hello');");

    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg, client_dist_dir=tmp);

    resp = gw.serve_static(Request(), "assets/app.js");
    assert resp is not None;
    assert "javascript" in resp.media_type;
    assert b"hello" in resp.body;

    import shutil;
    shutil.rmtree(tmp);
}

test "serve static returns none for missing file" {
    tmp = tempfile.mkdtemp();

    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg, client_dist_dir=tmp);

    resp = gw.serve_static(Request(), "nonexistent.js");
    assert resp is None;

    import shutil;
    shutil.rmtree(tmp);
}

test "serve static blocks path traversal" {
    tmp = tempfile.mkdtemp();

    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg, client_dist_dir=tmp);

    resp = gw.serve_static(Request(), "../../etc/passwd");
    assert resp is None;

    import shutil;
    shutil.rmtree(tmp);
}

test "serve static css file returns text content type" {
    tmp = tempfile.mkdtemp();
    css_file = Path(tmp) / "style.css";
    css_file.write_text("body { color: red; }");

    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg, client_dist_dir=tmp);

    resp = gw.serve_static(Request(), "style.css");
    assert resp is not None;
    assert resp.media_type == "text/css";

    import shutil;
    shutil.rmtree(tmp);
}

test "serve_extra_static serves a file from a configured local dir" {
    tmp = tempfile.mkdtemp();
    assets = Path(tmp) / "assets";
    assets.mkdir();
    (assets / "logo.png").write_bytes(b"PNG_DATA");

    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg, client_dist_dir=tmp);

    resp = gw.serve_extra_static(Request(), str(assets), "logo.png");
    assert resp is not None;
    assert b"PNG_DATA" in resp.body;
    assert "image/png" in resp.media_type;

    import shutil;
    shutil.rmtree(tmp);
}

test "serve_extra_static returns None when local_dir is empty" {
    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg);

    resp = gw.serve_extra_static(Request(), "", "anything.txt");
    assert resp is None;
}

test "serve_extra_static returns None for missing file" {
    tmp = tempfile.mkdtemp();
    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg);

    resp = gw.serve_extra_static(Request(), tmp, "nonexistent.png");
    assert resp is None;

    import shutil;
    shutil.rmtree(tmp);
}

test "serve_extra_static blocks path traversal escape" {
    tmp = tempfile.mkdtemp();
    assets = Path(tmp) / "assets";
    assets.mkdir();

    secret = Path(tmp) / "secret.txt";
    secret.write_text("classified");

    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg);

    resp = gw.serve_extra_static(Request(), str(assets), "../secret.txt");
    assert resp is None;

    import shutil;
    shutil.rmtree(tmp);
}

test "static_mounts wins over dist_dir for matching URL" {
    tmp = tempfile.mkdtemp();
    dist = Path(tmp) / "dist";
    dist.mkdir();
    assets = Path(tmp) / "assets";
    assets.mkdir();
    (assets / "logo.png").write_bytes(b"FROM_MOUNT");

    (dist / "static" / "assets").mkdir(parents=True);
    (dist / "static" / "assets" / "logo.png").write_bytes(b"FROM_DIST");

    reg = ServiceRegistry();
    gw = MicroserviceGateway(
        registry=reg,
        client_dist_dir=str(dist),
        static_mounts=[{"url_prefix": "/static/assets", "local_path": str(assets)}]
    );
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);

    resp = client.get("/static/assets/logo.png");
    assert resp.status_code == 200;
    assert resp.content == b"FROM_MOUNT";

    import shutil;
    shutil.rmtree(tmp);
}

test "static_mounts dispatch falls through to dist_dir for non-matching URL" {
    tmp = tempfile.mkdtemp();
    dist = Path(tmp) / "dist";
    dist.mkdir();
    (dist / "vendor.js").write_text("/* vendor bundle */");

    reg = ServiceRegistry();
    gw = MicroserviceGateway(
        registry=reg,
        client_dist_dir=str(dist),
        static_mounts=[{"url_prefix": "/static/assets", "local_path": "/nonexistent"}]
    );
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);

    resp = client.get("/vendor.js");
    assert resp.status_code == 200;
    content_type = resp.headers.get("content-type", "");
    assert content_type is not None;
    assert "javascript" in content_type;

    import shutil;
    shutil.rmtree(tmp);
}

test "matched static_mount with missing file does not fall back to dist" {
    tmp = tempfile.mkdtemp();
    dist = Path(tmp) / "dist";
    dist.mkdir();

    (dist / "static" / "assets").mkdir(parents=True);
    (dist / "static" / "assets" / "logo.png").write_bytes(b"FROM_DIST");
    assets = Path(tmp) / "assets";
    assets.mkdir();

    reg = ServiceRegistry();
    gw = MicroserviceGateway(
        registry=reg,
        client_dist_dir=str(dist),
        static_mounts=[{"url_prefix": "/static/assets", "local_path": str(assets)}]
    );
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);

    resp = client.get("/static/assets/logo.png");
    assert resp.status_code == 404;

    import shutil;
    shutil.rmtree(tmp);
}

test "spa fallback serves index.html" {
    tmp = tempfile.mkdtemp();
    index = Path(tmp) / "index.html";
    index.write_text("<html><body>SPA</body></html>");

    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg, client_dist_dir=tmp);

    resp = gw.serve_spa_fallback(Request());
    assert resp is not None;
    assert b"SPA" in resp.body;

    import shutil;
    shutil.rmtree(tmp);
}

test "spa fallback returns none when no index.html" {
    tmp = tempfile.mkdtemp();

    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg, client_dist_dir=tmp);

    resp = gw.serve_spa_fallback(Request());
    assert resp is None;

    import shutil;
    shutil.rmtree(tmp);
}

test "gateway serves static files for unmatched paths" {
    tmp = tempfile.mkdtemp();
    assets_dir = Path(tmp) / "assets";
    assets_dir.mkdir();
    (assets_dir / "app.js").write_text("var x = 1;");

    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg, client_dist_dir=tmp);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);
    resp = client.get("/assets/app.js");
    assert resp.status_code == 200;
    assert "var x = 1" in resp.text;

    import shutil;
    shutil.rmtree(tmp);
}

test "gateway serves spa fallback for html navigation" {
    tmp = tempfile.mkdtemp();
    (Path(tmp) / "index.html").write_text("<html>SPA App</html>");

    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg, client_dist_dir=tmp);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);
    resp = client.get("/dashboard", headers={"Accept": "text/html"});
    assert resp.status_code == 200;
    assert "SPA App" in resp.text;

    import shutil;
    shutil.rmtree(tmp);
}

test "a client build's manifest decides which static files are immutable" {
    tmp = tempfile.mkdtemp();
    dist = Path(tmp);
    (dist / "assets").mkdir();
    (dist / ".vite").mkdir();
    for name in ["client.CAdHr-OU.js", "assets/page-k3lmnopq.js", "styles.css"] {
        (dist / name).write_text("x");
    }
    (dist / "assets" / "logo-Ab12cdEf.png").write_bytes(b"png");
    (dist / ".vite" / "manifest.json").write_text(
        json.dumps(
            {
                "main.js": {
                    "file": "client.CAdHr-OU.js",
                    "isEntry": True,
                    "css": ["styles.css"],
                    "assets": ["assets/logo-Ab12cdEf.png"]
                },
                "_page.js": {"file": "assets/page-k3lmnopq.js"}
            }
        )
    );

    gw = MicroserviceGateway(registry=ServiceRegistry(), client_dist_dir=tmp);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);

    def cache_of(path: str) -> str {
        resp = client.get(path);
        assert resp.status_code == 200 , (path, resp.status_code);
        return resp.headers.get("cache-control");
    }

    # Chunks the build emitted are immutable whatever their hash contains.
    assert cache_of("/client.CAdHr-OU.js") == "public, max-age=31536000, immutable";
    assert cache_of("/assets/page-k3lmnopq.js")
        == "public, max-age=31536000, immutable";
    # Files the build did not hash revalidate, even when their name looks hashed.
    assert cache_of("/styles.css") == "no-cache";
    assert cache_of("/assets/logo-Ab12cdEf.png") == "no-cache";

    import shutil;
    shutil.rmtree(tmp);
}


test "gateway static files revalidate by etag and hashed names are immutable" {
    tmp = tempfile.mkdtemp();
    (Path(tmp) / "assets").mkdir();
    bundle = ("console.log('ok');\r\n" * 200).encode("utf-8");
    (Path(tmp) / "client.Ab3dE9xQ.js").write_bytes(bundle);
    (Path(tmp) / "styles.css").write_text("body { color: red; }");
    logo = bytes([137, 80, 78, 71, 13, 10, 26, 10, 0, 255]);
    (Path(tmp) / "assets" / "logo.png").write_bytes(logo);
    (Path(tmp) / "index.html").write_text("<html>SPA App</html>");

    gw = MicroserviceGateway(registry=ServiceRegistry(), client_dist_dir=tmp);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);

    # Hashed bundle: exact bytes on disk, an ETag, and a year-long immutable cache.
    first = client.get("/client.Ab3dE9xQ.js");
    assert first.status_code == 200;
    assert first.content == bundle;
    assert "javascript" in first.headers.get("content-type", "");
    tag = first.headers.get("etag");
    assert tag;
    cache = first.headers.get("cache-control");
    assert cache == "public, max-age=31536000, immutable";

    again = client.get("/client.Ab3dE9xQ.js", headers={"If-None-Match": tag});
    assert again.status_code == 304;
    assert again.content == b"";

    # Unhashed names must revalidate, never sit in a long-lived cache.
    css = client.get("/styles.css");
    assert css.status_code == 200;
    assert css.headers.get("content-type") == "text/css; charset=utf-8";
    assert css.headers.get("cache-control") == "no-cache";

    png = client.get("/assets/logo.png");
    assert png.status_code == 200;
    assert png.content == logo;
    assert png.headers.get("content-type") == "image/png";
    assert png.headers.get("cache-control") == "no-cache";

    # The SPA shell is revalidated too, so a deploy is picked up immediately.
    page = client.get("/dashboard", headers={"Accept": "text/html"});
    assert page.status_code == 200;
    assert "SPA App" in page.text;
    assert page.headers.get("cache-control") == "no-cache";
    page_tag = page.headers.get("etag");
    assert page_tag;
    page_again = client.get(
        "/dashboard", headers={"Accept": "text/html", "If-None-Match": page_tag}
    );
    assert page_again.status_code == 304;
    assert page_again.content == b"";

    import shutil;
    shutil.rmtree(tmp);
}

test "gateway honours If-Range so a stale resume gets the whole file" {
    tmp = tempfile.mkdtemp();
    body = bytes(range(256)) * 16;
    (Path(tmp) / "data.bin").write_bytes(body);

    gw = MicroserviceGateway(registry=ServiceRegistry(), client_dist_dir=tmp);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);

    first = client.get("/data.bin");
    assert first.status_code == 200;
    tag = first.headers.get("etag");
    modified = first.headers.get("last-modified");
    assert tag;
    assert modified;

    # If-Range needs a strong validator, so the weak ETag sends the whole file.
    whole = client.get("/data.bin", headers={"Range": "bytes=0-99", "If-Range": tag});
    assert whole.status_code == 200;
    assert whole.content == body;
    assert whole.headers.get("content-range") is None;
    dated = client.get(
        "/data.bin", headers={"Range": "bytes=0-99", "If-Range": modified}
    );
    assert dated.status_code == 206;

    # A stale validator must get the whole current file, never a mixed slice.
    stale = client.get(
        "/data.bin", headers={"Range": "bytes=0-99", "If-Range": 'W/"stale"'}
    );
    assert stale.status_code == 200;
    assert stale.content == body;
    assert stale.headers.get("content-range") is None;
    old = client.get(
        "/data.bin",
        headers={"Range": "bytes=0-99", "If-Range": "Mon, 01 Jan 2001 00:00:00 GMT"}
    );
    assert old.status_code == 200;
    assert old.content == body;

    import shutil;
    shutil.rmtree(tmp);
}

test "gateway returns 404 for missing static and no spa" {
    tmp = tempfile.mkdtemp();

    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg, client_dist_dir=tmp);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);
    resp = client.get("/nonexistent.js");
    assert resp.status_code == 404;

    import shutil;
    shutil.rmtree(tmp);
}


test "Gateway serves index.html for GET / regardless of Accept" {
    tmp = tempfile.mkdtemp();
    (Path(tmp) / "index.html").write_text("<html><body>SPA App</body></html>");

    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg, client_dist_dir=tmp);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);

    resp = client.get("/", headers={"Accept": ""});
    assert resp.status_code == 200 , (
        f"GET / should serve index.html even without text/html Accept, "
        f"got {resp.status_code}"
    );
    assert "SPA App" in resp.text;

    resp_browser = client.get("/", headers={"Accept": "text/html"});
    assert resp_browser.status_code == 200;
    assert "SPA App" in resp_browser.text;

    import shutil;
    shutil.rmtree(tmp);
}


test "Gateway returns 404 for GET / when no index.html exists" {
    tmp = tempfile.mkdtemp();

    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg, client_dist_dir=tmp);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);
    resp = client.get("/", headers={"Accept": ""});
    assert resp.status_code == 404;

    import shutil;
    shutil.rmtree(tmp);
}

test "admin surface answers files, the console and misses (#9877)" {
    import from jaclang.testing.testkit { ServingTestClient as TestClient }

    tmp = tempfile.mkdtemp();
    admin_dir = Path(tmp) / "admin";
    assets = admin_dir / "assets";
    assets.mkdir(parents=True);
    (admin_dir / "index.html").write_text("<html>Admin SPA</html>");
    (admin_dir / ".staged").touch();
    (assets / "admin.js").write_text("var admin = true;");
    html = {"Accept": "text/html"};
    api = {"Accept": "application/json"};

    # Each row: path, request headers, whether only the router serves it (the
    # read-only fallback has no admin API), then status, content type and the
    # body marker (the Location, for a redirect).
    rows = [
        ("/admin/", {}, False, 200, "text/html", "Admin SPA"),
        ("/admin/assets/admin.js", {}, False, 200, "javascript", "var admin"),
        ("/admin/assets/missing.js", {}, False, 404, "application/json", "NOT_FOUND"),
        ("/admin/does-not-exist", api, False, 404, "application/json", "NOT_FOUND"),
        ("/admin/does-not-exist", {}, False, 404, "application/json", "NOT_FOUND"),
        ("/admin/no/such/page", html, False, 404, "text/html", "Admin SPA"),
        ("/admin/users/", api, True, 307, "", "/admin/users"),

    ];
    try {
        for installed in [True, False] {
            gw = MicroserviceGateway(
                registry=ServiceRegistry(), admin_dist_dir=str(admin_dir), base_path=tmp
            );
            gw.setup();
            if not installed {
                gw.server = None;
            }
            client = TestClient(gw.app, follow_redirects=False);
            for (path, headers, router_only, status, ctype, marker) in rows {
                if router_only and not installed {
                    continue;
                }
                label = f"{'router' if installed else 'read-only'} GET {path} {headers}";
                resp = client.get(path, headers=headers);
                assert resp.status_code == status , f"{label} -> {resp.status_code}";
                assert ctype in resp.headers.get("content-type", "") , (
                    f"{label} -> {resp.headers.get('content-type')}"
                );
                if status == 307 {
                    assert resp.headers.get("location") == marker , label;
                } else {
                    assert marker in resp.text , f"{label} -> {resp.text[:80]!r}";
                }
            }
            assert gw.serve_admin_asset("../../etc/passwd").status_code == 404;
        }
    } finally {
        import shutil;
        shutil.rmtree(tmp);
    }
}

test "the gateway and the server register the same admin routes (#9877)" {
    import from jaclang.scale.server.extensions { AdminExtension }
    import from jaclang.server.serving.app { ServingApp }

    obj AdminHost {
        has app: any = None,
            user_manager: any = None,
            metrics: any = None,
            scheduler: any = None;

        def add_endpoint(ep: any) {
            self.app.add_endpoint(ep);
        }
    }

    def admin_routes(app: any) -> set[str] {
        return {
            f"{ep.method} {ep.path}"
            for ep in app.router.all_endpoints()
            if ep.path.startswith("/admin")
        };
    }

    tmp = tempfile.mkdtemp();
    try {
        gw = MicroserviceGateway(registry=ServiceRegistry(), base_path=tmp);
        gw.setup();
        host = AdminHost(app=ServingApp(), user_manager=gw.user_manager);
        AdminExtension().register(host);
        server_routes = admin_routes(host.app);
        gateway_routes = admin_routes(gw.app);
        assert server_routes , "the server registered no admin routes";
        assert server_routes == gateway_routes , (
            f"server only: {sorted(server_routes - gateway_routes)}, "
            f"gateway only: {sorted(gateway_routes - server_routes)}"
        );
    } finally {
        import shutil;
        shutil.rmtree(tmp);
    }
}

test "admin redirect via testclient" {
    tmp = tempfile.mkdtemp();
    admin_dir = Path(tmp) / "admin";
    admin_dir.mkdir();
    (admin_dir / "index.html").write_text("<html>Admin</html>");
    (admin_dir / ".staged").touch();

    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg, admin_dist_dir=str(admin_dir));
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app, follow_redirects=False);
    resp = client.get("/admin");
    assert resp.status_code == 302;
    assert resp.headers["location"] == "/admin/";

    import shutil;
    shutil.rmtree(tmp);
}

test "admin index served at /admin/" {
    tmp = tempfile.mkdtemp();
    admin_dir = Path(tmp) / "admin";
    admin_dir.mkdir();
    (admin_dir / "index.html").write_text("<html>Admin Dashboard</html>");
    (admin_dir / ".staged").touch();

    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg, admin_dist_dir=str(admin_dir));
    gw.setup();

    gw.server = None;

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);
    resp = client.get("/admin/");
    assert resp.status_code == 200;
    assert "Admin Dashboard" in resp.text;

    import shutil;
    shutil.rmtree(tmp);
}

test "api request to unreachable service returns 502" {
    reg = ServiceRegistry();
    reg.register(
        ServiceEntry(
            name="orders",
            file="orders.jac",
            prefix="/api/orders",
            port=8001,
            url="http://127.0.0.1:8001",
            status=ServiceStatus.HEALTHY
        )
    );
    gw = MicroserviceGateway(registry=reg);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);

    resp = client.get("/api/orders/walker/list");
    assert resp.status_code == 502;
}

test "health endpoint does not require auth" {
    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);

    resp = client.get("/health");
    assert resp.status_code == 200;
}

test "gateway drain 503s new requests with Retry-After + envelope" {
    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);

    resp = client.get("/health");
    assert resp.status_code == 200;

    gw.drain.start("test");
    assert gw.drain.draining;

    resp = client.get("/health");
    assert resp.status_code == 503;
    assert resp.headers.get("Retry-After") == "1";

    body = resp.json();
    assert body["ok"] == False;
    assert body["error"]["code"] == "SERVICE_UNAVAILABLE";
    assert "__gateway__" in body["error"]["message"];
    assert "draining" in body["error"]["message"];

    gw.drain.reset();
    resp = client.get("/health");
    assert resp.status_code == 200;
}

test "gateway drain does not burn metrics labels on 503d requests" {
    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);

    gw.drain.start("test");
    resp = client.get("/health");
    assert resp.status_code == 503;
    assert "x-trace-id" not in {k.lower() for k in resp.headers.keys()};

    gw.drain.reset();
}


obj _FakeScaleConfig {
    has _cors: dict[str, any] = {};

    def get_gateway_config -> dict[str, any] {
        return {
            "gateway_port": 8000,
            "gateway_host": "0.0.0.0",
            "rate_limit": {},
            "cors": self._cors,
            "tracing": {}
        };
    }

    def get_monitoring_config -> dict[str, any] {
        return {"namespace": "jaclang_scale", "histogram_buckets": None};
    }

    def get_events_config -> dict[str, any] {
        return {"enabled": False};
    }
}


def _with_cors_config(cfg: dict[str, any], fn: any) -> any {
    orig = config_loader.get_scale_config;
    fake = _FakeScaleConfig(_cors=cfg);
    def fake_factory(project_dir: object = None) -> object {
        return fake;
    }
    setattr(config_loader, "get_scale_config", fake_factory);
    try {
        return fn();
    } finally {
        setattr(config_loader, "get_scale_config", orig);
    }
}


test "CORS disabled when allow_origins is empty" {
    def build -> object {
        reg = ServiceRegistry();
        gw = MicroserviceGateway(registry=reg);
        gw.setup();
        return gw;
    }
    gw = _with_cors_config({"allow_origins": []}, build);

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);
    resp = client.get("/health", headers={"Origin": "http://example.com"});
    assert resp.status_code == 200;

    assert "access-control-allow-origin"
        not in {k.lower() for k in resp.headers.keys()};
}


test "CORS preflight returns Allow-Origin + Allow-Methods when configured" {
    def build -> object {
        reg = ServiceRegistry();
        gw = MicroserviceGateway(registry=reg);
        gw.setup();
        return gw;
    }
    cors = {
        "allow_origins": ["http://app.example.com"],
        "allow_methods": ["GET", "POST"],
        "allow_headers": ["Authorization", "Content-Type"],
        "allow_credentials": True,
        "expose_headers": [],
        "max_age": 600
    };
    gw = _with_cors_config(cors, build);

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);
    resp = client.options(
        "/health",
        headers={
            "Origin": "http://app.example.com",
            "Access-Control-Request-Method": "GET",
            "Access-Control-Request-Headers": "Authorization"
        }
    );
    assert resp.status_code == 200;
    assert resp.headers.get("access-control-allow-origin") == "http://app.example.com";
    allow_methods = resp.headers.get("access-control-allow-methods", "");
    assert allow_methods is not None;
    assert "GET" in allow_methods;
    assert resp.headers.get("access-control-allow-credentials") == "true";
}


test "CORS simple request echoes Allow-Origin on the response" {
    def build -> object {
        reg = ServiceRegistry();
        gw = MicroserviceGateway(registry=reg);
        gw.setup();
        return gw;
    }
    cors = {
        "allow_origins": ["http://app.example.com"],
        "allow_methods": ["*"],
        "allow_headers": ["*"],
        "allow_credentials": False,
        "expose_headers": [],
        "max_age": 600
    };
    gw = _with_cors_config(cors, build);

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);
    resp = client.get("/health", headers={"Origin": "http://app.example.com"});
    assert resp.status_code == 200;
    assert resp.headers.get("access-control-allow-origin") == "http://app.example.com";
}


test "CORS preflight still responds during drain (headers reachable on 503)" {
    def build -> object {
        reg = ServiceRegistry();
        gw = MicroserviceGateway(registry=reg);
        gw.setup();
        return gw;
    }
    cors = {
        "allow_origins": ["http://app.example.com"],
        "allow_methods": ["*"],
        "allow_headers": ["*"],
        "allow_credentials": False,
        "expose_headers": [],
        "max_age": 600
    };
    gw = _with_cors_config(cors, build);

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);
    gw.drain.start("test");
    try {
        resp = client.options(
            "/health",
            headers={
                "Origin": "http://app.example.com",
                "Access-Control-Request-Method": "GET"
            }
        );
        assert resp.status_code == 200;
        assert resp.headers.get("access-control-allow-origin")
            == "http://app.example.com";

        resp2 = client.get("/health", headers={"Origin": "http://app.example.com"});
        assert resp2.status_code == 503;
        assert resp2.headers.get("access-control-allow-origin")
            == "http://app.example.com";
    } finally {
        gw.drain.reset();
    }
}

test "http_forward_timeout falls back to 30s default when config read fails" {
    import from jaclang.scale.runtime.context.util { http_forward_timeout }

    t: float = http_forward_timeout("module_with_no_override");
    assert t == 30.0 , f"expected 30.0 default, got {t}";
}

obj _TimeoutStubCfg {
    has data: dict[str, any];

    def get_gateway_config -> dict[str, any] {
        return {
            k: v
            for (k, v) in self.data.items()
            if k != "apps"
        };
    }

    def get_app_scale_config(app_name: str) -> dict[str, any] {
        return dict(self.data.get("apps", {}).get(app_name, {}));
    }
}

test "http_forward_timeout precedence: per-app > gateway > default" {
    import from jaclang.scale.runtime.context.util { http_forward_timeout }
    import jaclang.scale.config.config_loader as cfg_mod;

    original = getattr(cfg_mod, "get_scale_config");
    try {
        setattr(
            cfg_mod,
            "get_scale_config",
            lambda { _TimeoutStubCfg(data={"http_forward_timeout": 45.0, "apps": {}}); }
        );
        assert http_forward_timeout(None) == 45.0;
        assert http_forward_timeout("any_service") == 45.0;

        setattr(
            cfg_mod,
            "get_scale_config",
            lambda { _TimeoutStubCfg(
                data={
                    "http_forward_timeout": 45.0,
                    "apps": {"llm_app": {"http_forward_timeout": 300.0}}
                }
            ); }
        );
        assert http_forward_timeout("llm_app") == 300.0;
        assert http_forward_timeout("other_service") == 45.0;

        setattr(
            cfg_mod,
            "get_scale_config",
            lambda { _TimeoutStubCfg(
                data={"apps": {"llm_app": {"http_forward_timeout": 120.0}}}
            ); }
        );
        assert http_forward_timeout("llm_app") == 120.0;
        assert http_forward_timeout("other_service") == 30.0;

        setattr(
            cfg_mod,
            "get_scale_config",
            lambda { _TimeoutStubCfg(
                data={
                    "http_forward_timeout": 45.0,
                    "apps": {"llm_app": {"rpc_timeout": 120.0}}
                }
            ); }
        );
        assert http_forward_timeout("llm_app") == 45.0;
    } finally {
        setattr(cfg_mod, "get_scale_config", original);
    }
}


test "bare /jobs (create + list) is forwarded as a built-in route, not 404'd" {
    reg = ServiceRegistry();
    reg.register(
        ServiceEntry(
            name="scheduler_app",
            file="app.jac",
            prefix="/api/app",
            port=8001,
            url="http://127.0.0.1:8001",
            status=ServiceStatus.HEALTHY
        )
    );
    gw = MicroserviceGateway(registry=reg);
    gw.setup();

    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    client = TestClient(gw.app);

    resp_list = client.get("/jobs");
    assert resp_list.status_code == 503 , (
        f"bare GET /jobs must be treated as a built-in route and forwarded "
        f"to backends (503 when unreachable), not 404'd; got "
        f"{resp_list.status_code}"
    );
    assert resp_list.json()["error"]["code"] == "SERVICE_UNAVAILABLE";

    resp_create = client.post("/jobs", json={"name": "nightly"});
    assert resp_create.status_code == 503 , (
        f"bare POST /jobs must be forwarded too; got {resp_create.status_code}"
    );

    resp_one = client.get("/jobs/abc123");
    assert resp_one.status_code == 503;
}

import socket;
import threading;


def _http_response(status: int, body: str) -> bytes {
    reason = {200: "OK", 404: "Not Found"}.get(status, "Error");
    payload = body.encode("utf-8");
    head = (
        f"HTTP/1.1 {status} {reason}\r\n"
        + "Content-Type: application/json\r\n"
        + f"Content-Length: {len(payload)}\r\n"
        + "Connection: close\r\n\r\n"
    );
    return head.encode("latin-1") + payload;
}


def _read_request(conn: any) -> bytes {
    raw = b"";
    while b"\r\n\r\n" not in raw {
        chunk = conn.recv(65536);
        if not chunk {
            return raw;
        }
        raw += chunk;
    }
    (head, _sep, body) = raw.partition(b"\r\n\r\n");
    length = 0;
    for line in head.split(b"\r\n")[1:] {
        (name, _colon, value) = line.partition(b":");
        if name.strip().lower() == b"content-length" {
            length = int(value.strip() or b"0");
        }
    }
    while len(body) < length {
        chunk = conn.recv(65536);
        if not chunk {
            break;
        }
        body += chunk;
    }
    return raw;
}


def _start_backend(
    hits: dict[str, any], routes: dict[str, any], port: int = 0
) -> tuple[any, ...] {
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM);
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1);
    srv.bind(("127.0.0.1", port));
    srv.listen(8);
    port = srv.getsockname()[1];

    def serve {
        while True {
            try {
                (conn, _addr) = srv.accept();
            } except OSError {
                return;
            }
            try {
                raw = _read_request(conn);
                line = raw.split(b"\r\n")[0].decode("latin-1");
                parts = line.split(" ");
                method = parts[0] if parts else "";
                target = parts[1].split("?")[0] if len(parts) > 1 else "";
                key = f"{method} {target}";
                hits[key] = hits.get(key, 0) + 1;
                reply = routes.get(key, (404, '{"detail": "nope"}'));
                if reply is None {
                    conn.close();
                    continue;
                }
                (status, body) = reply;
                conn.sendall(_http_response(status, body));
                conn.close();
            } except OSError {}
        }
    }
    t = threading.Thread(target=serve, daemon=True);
    t.start();
    return (srv, port);
}


def _stop_backend(srv: any) {
    try {
        srv.close();
    } except OSError {}
}


"""A bound port that never listens, so a connect is refused; the socket is
returned so the port stays reserved until `_stop_backend` releases it."""
def _refused_port -> tuple[any, ...] {
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM);
    s.bind(("127.0.0.1", 0));
    return (s, s.getsockname()[1]);
}


def _spec(paths: list[str]) -> tuple[any, ...] {
    import json;
    return (200, json.dumps({"paths": {p: {"post": {}} for p in paths}}));
}


def _entry(name: str, prefix: str, port: int) -> ServiceEntry {
    return ServiceEntry(
        name=name,
        file=f"{name}.jac",
        prefix=prefix,
        port=port,
        url=f"http://127.0.0.1:{port}",
        status=ServiceStatus.HEALTHY
    );
}


def _gateway(entries: list[any]) -> tuple[any, ...] {
    reg = ServiceRegistry();
    for e in entries {
        reg.register(e);
    }
    gw = MicroserviceGateway(registry=reg);
    gw.setup();
    import from jaclang.testing.testkit { ServingTestClient as TestClient }
    return (gw, TestClient(gw.app));
}


test "walker POST with a learned owner is forwarded only to the owner" {
    hits_a: dict[str, any] = {};
    hits_b: dict[str, any] = {};
    (srv_a, port_a) = _start_backend(hits_a, {});
    (srv_b, port_b) = _start_backend(
        hits_b, {"POST /walker/create_user": (200, '{"ok": true}')}
    );
    try {
        (gw, client) = _gateway(
            [_entry("svc_a", "/api/a", port_a), _entry("svc_b", "/api/b", port_b)]
        );
        gw.route_table.learn("svc_b", ["/walker/create_user"]);

        resp = client.post("/walker/create_user", json={"name": "x"});

        assert resp.status_code == 200;
        assert hits_b.get("POST /walker/create_user", 0) == 1;
        assert hits_a.get("POST /walker/create_user", 0) == 0 , (
            f"non-owning service must not receive the body; got {hits_a}"
        );
    } finally {
        _stop_backend(srv_a);
        _stop_backend(srv_b);
    }
}


test "cold gateway learns walker ownership from openapi before forwarding" {
    hits_a: dict[str, any] = {};
    hits_b: dict[str, any] = {};
    (srv_a, port_a) = _start_backend(hits_a, {"GET /openapi.json": _spec([])});
    (srv_b, port_b) = _start_backend(
        hits_b,
        {
            "GET /openapi.json": _spec(["/walker/create_user"]),
            "POST /walker/create_user": (200, '{"ok": true}')
        }
    );
    try {
        (gw, client) = _gateway(
            [_entry("svc_a", "/api/a", port_a), _entry("svc_b", "/api/b", port_b)]
        );
        resp = client.post("/walker/create_user", json={"name": "x"});

        assert resp.status_code == 200;
        assert hits_b.get("POST /walker/create_user", 0) == 1;
        assert hits_a.get("POST /walker/create_user", 0) == 0 , (
            f"cold start must learn ownership, not fan the body out; got {hits_a}"
        );
    } finally {
        _stop_backend(srv_a);
        _stop_backend(srv_b);
    }
}


test "a walker no learned service declares is 404'd without delivering the body" {
    hits_a: dict[str, any] = {};
    hits_b: dict[str, any] = {};
    (srv_a, port_a) = _start_backend(hits_a, {"GET /openapi.json": _spec([])});
    (srv_b, port_b) = _start_backend(
        hits_b, {"GET /openapi.json": _spec(["/walker/other"])}
    );
    try {
        (gw, client) = _gateway(
            [_entry("svc_a", "/api/a", port_a), _entry("svc_b", "/api/b", port_b)]
        );
        resp = client.post("/webhook/incoming", json={"payload": 1});

        assert resp.status_code == 404;
        assert resp.json()["error"]["code"] == "NOT_FOUND";
        delivered = (
            hits_a.get("POST /webhook/incoming", 0)
            + hits_b.get("POST /webhook/incoming", 0)
        );
        assert delivered == 0 , (
            f"every service published its routes and none declares the path, "
            f"so the body must reach nobody; reached {delivered}"
        );
    } finally {
        _stop_backend(srv_a);
        _stop_backend(srv_b);
    }
}


test "an unsafe miss probes only the services whose routes are unknown" {
    hits_a: dict[str, any] = {};
    hits_b: dict[str, any] = {};
    (srv_a, port_a) = _start_backend(hits_a, {"GET /openapi.json": _spec([])});
    (srv_b, port_b) = _start_backend(hits_b, {});
    try {
        (gw, client) = _gateway(
            [_entry("svc_a", "/api/a", port_a), _entry("svc_b", "/api/b", port_b)]
        );
        resp = client.post("/webhook/incoming", json={"payload": 1});

        assert resp.status_code == 404;
        assert hits_a.get("POST /webhook/incoming", 0) == 0 , (
            "svc_a's spec is authoritative and does not declare the path"
        );
        assert hits_b.get("POST /webhook/incoming", 0) == 1 , (
            "svc_b publishes no spec, so it is the only service that might own it"
        );
    } finally {
        _stop_backend(srv_a);
        _stop_backend(srv_b);
    }
}


# With docs disabled everywhere, ownership is unknowable, so the gateway probes
# svc_a then svc_b. Only a request that provably never reached a service lets
# the probe move on: one that was sent and lost may have run, so it is not
# replayed on the next service.
test "a fleet that publishes no specs keeps walker discovery by probing" {
    route = "POST /walker/create_user";
    owns = {route: (200, '{"ok": true}')};
    # (label, svc_a, svc_b routes, expected status, svc_b hits, 503 names)
    # svc_a is "live" (404s the walker), "refused" or "drops" (reads, no reply)
    cases: list[tuple[str, str, dict[str, any], int, int, str]] = [
        ("svc_a does not own the walker", "live", owns, 200, 1, ""),
        ("svc_a refuses the connection", "refused", owns, 200, 1, ""),
        ("svc_a refuses and svc_b does not own it", "refused", {}, 503, 1, "svc_a"),
        ("svc_a drops the request after reading it", "drops", owns, 503, 0, "svc_a")
    ];
    wrong: list[str] = [];
    for (label, a_kind, b_routes, status, b_hits, named) in cases {
        hits_a: dict[str, any] = {};
        hits_b: dict[str, any] = {};
        if a_kind == "refused" {
            (srv_a, port_a) = _refused_port();
        } else {
            (srv_a, port_a) = _start_backend(
                hits_a, {route: None} if a_kind == "drops" else {}
            );
        }
        (srv_b, port_b) = _start_backend(hits_b, b_routes);
        try {
            (gw, client) = _gateway(
                [_entry("svc_a", "/api/a", port_a), _entry("svc_b", "/api/b", port_b)]
            );
            resp = client.post("/walker/create_user", json={"name": "x"});
            got = (
                resp.status_code,
                hits_b.get(route, 0),
                resp.json()["error"]["service"] if resp.status_code == 503 else ""
            );
            if got != (status, b_hits, named) {
                wrong.append(f"{label}: expected {(status, b_hits, named)}, got {got}");
            }
        } finally {
            _stop_backend(srv_a);
            _stop_backend(srv_b);
        }
    }
    assert wrong == [] , "\n".join(wrong);
}


test "identity fallthrough POST is delivered exactly once" {
    hits_a: dict[str, any] = {};
    hits_b: dict[str, any] = {};
    (srv_a, port_a) = _start_backend(hits_a, {});
    (srv_b, port_b) = _start_backend(hits_b, {});
    try {
        (gw, client) = _gateway(
            [_entry("svc_a", "/api/a", port_a), _entry("svc_b", "/api/b", port_b)]
        );
        resp = client.post(
            "/user/send-verification", json={"token": "secret", "identity": "x"}
        );

        total = (
            hits_a.get("POST /user/send-verification", 0)
            + hits_b.get("POST /user/send-verification", 0)
        );
        assert total == 1 , (
            f"credential-bearing body must reach exactly one service, reached {total}"
        );
    } finally {
        _stop_backend(srv_a);
        _stop_backend(srv_b);
    }
}


test "replicated auth families are delivered once and never learned" {
    hits_a: dict[str, any] = {};
    hits_b: dict[str, any] = {};
    spec = _spec(["/api-key/create", "/sso/firebase/token", "/user/login"]);
    (srv_a, port_a) = _start_backend(hits_a, {"GET /openapi.json": spec});
    (srv_b, port_b) = _start_backend(hits_b, {"GET /openapi.json": spec});
    try {
        (gw, client) = _gateway(
            [_entry("svc_a", "/api/a", port_a), _entry("svc_b", "/api/b", port_b)]
        );
        assert client.post("/walker/anything", json={}).status_code == 404;
        for prefix in ["/api-key/create", "/sso/firebase/token", "/user/login"] {
            assert gw.route_table.owner(prefix) == "" , (
                f"{prefix} is served identically by every service; ownership "
                f"is meaningless and must not be learned"
            );
        }

        resp = client.post("/api-key/create", json={"name": "k"});
        total = (
            hits_a.get("POST /api-key/create", 0)
            + hits_b.get("POST /api-key/create", 0)
        );
        assert total == 1 , f"replicated handler must run once, ran {total}";
    } finally {
        _stop_backend(srv_a);
        _stop_backend(srv_b);
    }
}


test "POST /jobs cross-service discovery is preserved" {
    hits_a: dict[str, any] = {};
    hits_b: dict[str, any] = {};
    (srv_a, port_a) = _start_backend(hits_a, {});
    (srv_b, port_b) = _start_backend(hits_b, {"POST /jobs": (200, '{"job_id": "j1"}')});
    try {
        (gw, client) = _gateway(
            [_entry("svc_a", "/api/a", port_a), _entry("svc_b", "/api/b", port_b)]
        );
        resp = client.post("/jobs", json={"name": "nightly"});

        assert resp.status_code == 200;
        assert hits_a.get("POST /jobs", 0) == 1;
        assert hits_b.get("POST /jobs", 0) == 1;
    } finally {
        _stop_backend(srv_a);
        _stop_backend(srv_b);
    }
}


test "GET /cl page discovery across services is preserved" {
    hits_a: dict[str, any] = {};
    hits_b: dict[str, any] = {};
    (srv_a, port_a) = _start_backend(hits_a, {});
    (srv_b, port_b) = _start_backend(
        hits_b, {"GET /cl/dashboard": (200, '{"page": "dashboard"}')}
    );
    try {
        (gw, client) = _gateway(
            [_entry("svc_a", "/api/a", port_a), _entry("svc_b", "/api/b", port_b)]
        );
        resp = client.get("/cl/dashboard");

        assert resp.status_code == 200;
        assert hits_a.get("GET /cl/dashboard", 0) == 1;
        assert hits_b.get("GET /cl/dashboard", 0) == 1;
    } finally {
        _stop_backend(srv_a);
        _stop_backend(srv_b);
    }
}


test "a GET walker with a learned owner goes straight to the owner" {
    hits_a: dict[str, any] = {};
    hits_b: dict[str, any] = {};
    (srv_a, port_a) = _start_backend(hits_a, {});
    (srv_b, port_b) = _start_backend(
        hits_b, {"GET /walker/list_items": (200, '{"items": []}')}
    );
    try {
        (gw, client) = _gateway(
            [_entry("svc_a", "/api/a", port_a), _entry("svc_b", "/api/b", port_b)]
        );
        gw.route_table.learn("svc_b", ["/walker/list_items"]);

        resp = client.get("/walker/list_items");

        assert resp.status_code == 200;
        assert hits_a.get("GET /walker/list_items", 0) == 0 , (
            f"a safe method with a known owner must not pay the probe; got {hits_a}"
        );
        assert hits_b.get("GET /walker/list_items", 0) == 1;
    } finally {
        _stop_backend(srv_a);
        _stop_backend(srv_b);
    }
}


test "stale learned owner is forgotten and the path is re-resolved" {
    hits_a: dict[str, any] = {};
    (srv_a, port_a) = _start_backend(hits_a, {});
    try {
        (gw, client) = _gateway([_entry("svc_a", "/api/a", port_a)]);
        gw.route_table.learn("ghost", ["/walker/vanished"]);

        resp = client.post("/walker/vanished", json={});

        assert resp.status_code == 404;
        assert hits_a.get("POST /walker/vanished", 0) == 1;
        assert "/walker/vanished" not in gw.route_table.prefixes();
    } finally {
        _stop_backend(srv_a);
    }
}


test "a service registered after the first crawl is learned on the next miss" {
    hits_a: dict[str, any] = {};
    hits_b: dict[str, any] = {};
    (srv_a, port_a) = _start_backend(hits_a, {"GET /openapi.json": _spec([])});
    (srv_b, port_b) = _start_backend(
        hits_b,
        {
            "GET /openapi.json": _spec(["/walker/late"]),
            "POST /walker/late": (200, '{"ok": true}')
        }
    );
    try {
        (gw, client) = _gateway([_entry("svc_a", "/api/a", port_a)]);
        assert client.post("/walker/late", json={}).status_code == 404;
        assert hits_a.get("GET /openapi.json", 0) == 1;

        gw.registry.register(_entry("svc_b", "/api/b", port_b));
        resp = client.post("/walker/late", json={});

        assert resp.status_code == 200 , (
            "a service the gateway has never asked must be asked on the very "
            "next miss, not after the refresh window"
        );
        assert hits_b.get("POST /walker/late", 0) == 1;
        assert hits_a.get("POST /walker/late", 0) == 0;
        assert hits_a.get("GET /openapi.json", 0) == 1 , (
            "an already-learned service is not re-asked inside the window"
        );
    } finally {
        _stop_backend(srv_a);
        _stop_backend(srv_b);
    }
}


test "a service that was unreachable at the first crawl is learned once it answers" {
    hits_a: dict[str, any] = {};
    hits_b: dict[str, any] = {};
    (srv_a, port_a) = _start_backend(hits_a, {"GET /openapi.json": _spec([])});
    port_b = get_free_port();
    srv_b = None;
    try {
        (gw, client) = _gateway(
            [_entry("svc_a", "/api/a", port_a), _entry("svc_b", "/api/b", port_b)]
        );
        first = client.post("/walker/late", json={});
        assert first.status_code in (502, 503) , (
            f"svc_b's routes are unknown, so it is probed while it is down; "
            f"got {first.status_code}"
        );

        (srv_b, _p) = _start_backend(
            hits_b,
            {
                "GET /openapi.json": _spec(["/walker/late"]),
                "POST /walker/late": (200, '{"ok": true}')
            },
            port=port_b
        );
        resp = client.post("/walker/late", json={});

        assert resp.status_code == 200 , (
            "an unanswered spec fetch is not knowledge; the service must be "
            "asked again on the next miss instead of waiting out the window"
        );
        assert hits_b.get("POST /walker/late", 0) == 1;
        assert hits_a.get("POST /walker/late", 0) == 0;
    } finally {
        _stop_backend(srv_a);
        if srv_b is not None {
            _stop_backend(srv_b);
        }
    }
}


test "a walker added to an already-learned service waits for the refresh window" {
    hits_b: dict[str, any] = {};
    routes_b: dict[str, any] = {"GET /openapi.json": _spec(["/walker/old"])};
    (srv_b, port_b) = _start_backend(hits_b, routes_b);
    try {
        (gw, client) = _gateway([_entry("svc_b", "/api/b", port_b)]);
        assert client.post("/walker/nope", json={}).status_code == 404;

        routes_b["GET /openapi.json"] = _spec(["/walker/old", "/walker/new"]);
        routes_b["POST /walker/new"] = (200, '{"ok": true}');
        resp = client.post("/walker/new", json={});

        assert resp.status_code == 404;
        assert hits_b.get("POST /walker/new", 0) == 0 , (
            "svc_b's last spec is authoritative until route_refresh_seconds "
            "elapses; the body must not be delivered on a guess"
        );
        assert hits_b.get("GET /openapi.json", 0) == 1;
    } finally {
        _stop_backend(srv_b);
    }
}


test "learn skips bare builtin API roots so one service cannot capture them" {
    table = gw_route_table_for_poison_test();
    assert table.prefixes() == {};
}


def gw_route_table_for_poison_test -> any {
    table = ServiceRouteTable();
    table.learn(
        "core_app",
        [
            "/walker/{name}",
            "/function/{name}",
            "/webhook/{n}",
            "/cl/{page}",
            "/user/login",
            "/sso/{platform}/callback",
            "/api-key/create",
            "/jobs",
            "/graph/neighbors"
        ]
    );
    return table;
}


test "a learned owner that stops accepting traffic 503s instead of re-delivering" {
    hits_a: dict[str, any] = {};
    hits_b: dict[str, any] = {};
    (srv_a, port_a) = _start_backend(
        hits_a, {"GET /openapi.json": _spec(["/walker/charge"])}
    );
    (srv_b, port_b) = _start_backend(hits_b, {"GET /openapi.json": _spec([])});
    try {
        owner = _entry("svc_a", "/api/a", port_a);
        (gw, client) = _gateway([owner, _entry("svc_b", "/api/b", port_b)]);
        assert client.post("/walker/charge", json={"n": 1}).status_code != 503;

        owner.status = ServiceStatus.STOPPED;
        resp = client.post("/walker/charge", json={"n": 2});

        assert resp.status_code == 503;
        assert hits_a.get("POST /walker/charge", 0) == 1 , (
            "the owner is only reached while it is routable"
        );
        assert hits_b.get("POST /walker/charge", 0) == 0 , (
            "a down owner must not push the body onto the rest of the fleet"
        );
    } finally {
        _stop_backend(srv_a);
        _stop_backend(srv_b);
    }
}


test "a replicated family prefers a healthy service over one still starting" {
    hits_a: dict[str, any] = {};
    hits_b: dict[str, any] = {};
    (srv_a, port_a) = _start_backend(hits_a, {"GET /openapi.json": _spec([])});
    (srv_b, port_b) = _start_backend(hits_b, {"GET /openapi.json": _spec([])});
    try {
        booting = _entry("svc_a", "/api/a", port_a);
        booting.status = ServiceStatus.STARTING;
        (gw, client) = _gateway([booting, _entry("svc_b", "/api/b", port_b)]);

        client.post("/api-key/create", json={"name": "k"});

        assert hits_a.get("POST /api-key/create", 0) == 0 , (
            "a service that has not registered its routes yet would 404 it"
        );
        assert hits_b.get("POST /api-key/create", 0) == 1 , (
            "delivered exactly once, to the service that finished booting"
        );
    } finally {
        _stop_backend(srv_a);
        _stop_backend(srv_b);
    }
}


test "forward headers append the peer to the forwarded chain" {
    gw = MicroserviceGateway(registry=ServiceRegistry());
    h = Headers();
    h.append("x-forwarded-for", "203.0.113.7");
    h.append("X-Forwarded-For", "198.51.100.9");
    h.append("X-Ordinary", "kept");
    h.append("accept-encoding", "gzip");
    hop_by_hop = {
        "Expect": "100-continue",
        "Proxy-Authorization": "Basic cHJveHk6c2VjcmV0",
        "Proxy-Connection": "keep-alive",
        "TE": "trailers",
        "Trailer": "X-Checksum",
        "Upgrade": "h2c"
    };
    for (name, value) in hop_by_hop.items() {
        h.append(name, value);
    }
    req = Request(url=URL(path="/api/x"), headers=h, client_host="10.0.0.1");
    fwd = gw.build_forward_headers(req);
    assert fwd["X-Forwarded-For"] == "203.0.113.7, 198.51.100.9, 10.0.0.1";
    sent = {k.lower() for k in fwd.keys()};
    leaked = sorted(sent & {n.lower() for n in hop_by_hop});
    assert leaked == [] , f"hop-by-hop headers must not reach the service: {leaked}";
    assert fwd["X-Ordinary"] == "kept";
    assert fwd["accept-encoding"] == "gzip" , "the caller's encoding is forwarded as is";
    xff_keys = [
        k
        for k in fwd.keys()
        if k.lower() == "x-forwarded-for"
    ];
    assert len(xff_keys) == 1;

    uncompressed = gw.build_forward_headers(req, identity=True);
    encodings = {
        k: v
        for (k, v) in uncompressed.items()
        if k.lower() == "accept-encoding"
    };
    assert encodings == {"Accept-Encoding": "identity"} , (
        f"a fan-out that merges bodies must ask for them uncompressed, once: {encodings}"
    );
    assert uncompressed["X-Forwarded-For"] == fwd["X-Forwarded-For"];
}


test "forward headers stamp the peer when no chain is present" {
    gw = MicroserviceGateway(registry=ServiceRegistry());
    req = Request(url=URL(path="/api/x"), headers=Headers(), client_host="10.0.0.1");
    fwd = gw.build_forward_headers(req);
    assert fwd["X-Forwarded-For"] == "10.0.0.1";
}


test "a session cookie crosses the gateway to the service, for safe requests only" {
    import from jaclang.scale.tests.scale_test_client { extract_data, make_client }
    env_name = "JAC_SERVE_AUTH_SESSION_COOKIE";
    # The gateway is assembled first: identity settings are per process, and
    # the service, a real served app on a real port, must be the one that
    # reads the opt-in.
    reg = ServiceRegistry();
    gw = MicroserviceGateway(registry=reg);
    gw.setup();
    prior = os.environ.get(env_name);
    os.environ[env_name] = "1";
    try {
        service = make_client("restspec_fixtures.jac");
    } finally {
        if prior is None {
            os.environ.pop(env_name, None);
        } else {
            os.environ[env_name] = prior;
        }
    }
    try {
        port = service.raw_client._ensure_live_server();
        reg.register(_entry("svc_a", "/api/a", port));
        import from jaclang.testing.testkit { ServingTestClient as TestClient }
        client = TestClient(gw.app);
        credentials = {"type": "password", "password": "Pass!99"};
        who = {"type": "username", "value": "gw_cookie_user"};
        registered = client.post(
            "/api/a/user/register",
            json={"identities": [who], "credential": credentials}
        );
        assert registered.status_code == 201 , registered.text;
        user_id = extract_data(registered.json())["user_id"];
        login = client.post(
            "/api/a/user/login", json={"identity": who, "credential": credentials}
        );
        assert login.status_code == 200 , login.text;
        token = extract_data(login.json())["token"];
        # The service's Set-Cookie survives the hop back to the browser.
        set_cookie = str(login.headers.get("Set-Cookie"));
        assert set_cookie.startswith(f"jac_session={token};") , set_cookie;
        assert "HttpOnly" in set_cookie and "SameSite=Strict" in set_cookie;

        cookie = {"Cookie": f"jac_session={token}"};
        me = client.get("/api/a/user/me", headers=cookie);
        assert me.status_code == 200 , me.text;
        assert extract_data(me.json())["user_id"] == user_id;
        func = client.get("/api/a/function/get_func", headers=cookie);
        assert func.status_code == 200 , f"{func.status_code} {func.text}";
        assert client.get("/api/a/function/get_func").status_code == 401;
        assert client.post(
            "/api/a/function/post_func", json={}, headers=cookie
        ).status_code
            == 401;
    } finally {
        service.close();
    }
}
