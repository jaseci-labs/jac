#!/usr/bin/env bash
# Temporary check for #10888: the real admin and SSO functions against fake
# services in the same process, with main's code for those files and #10888's.
#   reuse  1. each admin function 200 times in a row, through a proxy that counts
#             new TCP connections; 3. 20 SSO logins (token POST, GET /user,
#             GET /user/emails, revoke POST) recording each request's Connection
#             header and the new connections each call opened
#   stale  2. the fake server closes idle connections after 0.1 s and calls are
#             spaced 0.07 to 0.11 s apart; counts calls that fail. A POST with
#             keep_alive (never retried) runs as a control to show the race is hit.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export JAC_DEV_SOURCE="${ROOT}/jac"
DRIVER="${RUNNER_TEMP:-/tmp}/admin_sso_bench.jac"
OUT="${RUNNER_TEMP:-/tmp}/admin_sso_bench.jsonl"
FILES=(
    jac/jaclang/scale/admin/impl/logs.impl.jac
    jac/jaclang/scale/admin/impl/ops.impl.jac
    jac/jaclang/scale/admin/impl/traces.impl.jac
    jac/jaclang/scale/sso/impl/github.impl.jac
    jac/jaclang/scale/sso/impl/google.impl.jac
)

cat > "${DRIVER}" <<'EOF'
import asyncio;
import collections;
import json;
import os;
import random;
import threading;
import time;
import from unittest.mock { patch }
import from urllib.parse { urlsplit }
import from jaclang.server.serving.app { ServingApp }
import from jaclang.server.serving.endpoint { HTTPMethod, JEndPoint }
import from jaclang.server.serving.server { ServingServer }
import from jaclang.server.serving.datatypes { Request, Response }
import from jaclang.server.settings { ServeSettings, TimeoutSettings }
import from jaclang.server.serving.client { arequest }
import from jaclang.scale.admin.ops { _http_ready, _tempo_recent_count, _loki_recent_count }
import from jaclang.scale.admin.logs { _loki_request }
import from jaclang.scale.admin.traces { _tempo_request }
import from jaclang.scale.sso.github { GithubSSOProvider }

glob VARIANT: str = os.environ.get("BENCH_VARIANT", "?");
glob MODE: str = os.environ.get("BENCH_MODE", "reuse");
glob SEEN: list[dict[str, str]] = [];
glob FAKE: dict[str, str] = {"base": ""};
glob ADMIN: list[str] = [
    "_http_ready",
    "_loki_recent_count",
    "_tempo_recent_count",
    "_loki_request",
    "_tempo_request"
];

def emit(row: dict[str, any]) {
    row["variant"] = VARIANT;
    print("RESULT " + json.dumps(row), flush=True);
}

def make_handler(body: any) -> any {
    def handler(request: Request) -> Response {
        SEEN.append(
            {
                "path": request.url.path,
                "connection": str(request.headers.get("connection") or "").lower()
            }
        );
        return Response(
            content=json.dumps(body).encode(),
            headers={"content-type": "application/json"}
        );
    }
    return handler;
}

def make_app -> ServingApp {
    routes: list[tuple[any, str, any]] = [
        (HTTPMethod.GET, "/ready", "ready"),
        (HTTPMethod.GET, "/-/ready", "ready"),
        (HTTPMethod.GET, "/loki/api/v1/query_range", {"data": {"result": [{"values": [["1", "line"]]}]}}),
        (HTTPMethod.GET, "/api/search", {"traces": [{"traceID": "a"}]}),
        (HTTPMethod.POST, "/login/oauth/access_token", {"access_token": "tok", "token_type": "bearer", "scope": ""}),
        (HTTPMethod.GET, "/user", {"id": 1, "login": "alice"}),
        (HTTPMethod.GET, "/user/emails", [{"email": "a@example.com", "primary": True, "verified": True}]),
        (HTTPMethod.POST, "/revoke", {"ok": True}),
        (HTTPMethod.POST, "/control", {"ok": True})
    ];
    app = ServingApp();
    for (m, path, body) in routes {
        app.add_endpoint(JEndPoint(method=m, path=path, callback=make_handler(body)));
    }
    return app;
}

def start_backend(keepalive: float) -> dict[str, any] {
    settings = ServeSettings(timeouts=TimeoutSettings(keepalive=keepalive));
    server = ServingServer(app=make_app(), host="127.0.0.1", port=0, settings=settings);
    stop = server.serve_background();
    return {"name": "fake", "port": server.bound_port, "stop": stop};
}

def start_lb(pool: list[dict[str, any]]) -> dict[str, any] {
    lb: dict[str, any] = {"backends": pool, "opened": collections.Counter(), "port": 0};
    async def pipe(reader: any, writer: any) {
        try {
            while True {
                data = await reader.read(65536);
                if not data {
                    break;
                }
                writer.write(data);
                await writer.drain();
            }
        } except Exception {}
        try {
            writer.close();
        } except Exception {}
    }
    async def handle(creader: any, cwriter: any) {
        target = lb["backends"][0];
        try {
            (breader, bwriter) = await asyncio.open_connection("127.0.0.1", target["port"]);
        } except OSError {
            cwriter.close();
            return;
        }
        lb["opened"][target["name"]] += 1;
        await asyncio.gather(pipe(creader, bwriter), pipe(breader, cwriter));
    }
    async def serve_lb {
        server = await asyncio.start_server(handle, "127.0.0.1", 0);
        lb["port"] = server.sockets[0].getsockname()[1];
        await server.serve_forever();
    }
    def run_lb {
        asyncio.run(serve_lb());
    }
    threading.Thread(target=run_lb, daemon=True).start();
    while not lb["port"] {
        time.sleep(0.01);
    }
    return lb;
}

def opened(lb: dict[str, any]) -> int {
    return sum(lb["opened"].values());
}

def point_admin_at(base: str) {
    for var in ("LOKI_URL", "TEMPO_URL", "PROMETHEUS_URL") {
        os.environ[var] = base;
    }
}

async def call_once(kind: str) -> bool {
    base = os.environ["LOKI_URL"];
    try {
        if kind == "_http_ready" {
            return await _http_ready(base, "/-/ready");
        }
        if kind == "_loki_recent_count" {
            return (await _loki_recent_count()) == 1;
        }
        if kind == "_tempo_recent_count" {
            return (await _tempo_recent_count()) == 1;
        }
        if kind == "_loki_request" {
            got: any = await _loki_request("/loki/api/v1/query_range", {"query": "x"});
            return "data" in got;
        }
        if kind == "_tempo_request" {
            got = await _tempo_request("/api/search", {"q": "x"});
            return "traces" in got;
        }
        if kind == "control POST" {
            resp: any = await arequest("POST", base + "/control", data="x", keep_alive=True);
            return resp.status_code == 200;
        }
    } except Exception {
        return False;
    }
    return False;
}

async def reuse_test(lb: dict[str, any]) {
    for kind in ADMIN {
        before = opened(lb);
        failed = 0;
        t = time.monotonic();
        for i in range(200) {
            if not await call_once(kind) {
                failed += 1;
            }
        }
        ms = (time.monotonic() - t) * 1000 / 200;
        emit({"test": "admin_reuse", "fn": kind, "calls": 200, "connections": opened(lb) - before, "failed": failed, "ms_per_call": round(ms, 2)});
    }
}

async def redirect(method: str, url: str, **kwargs: any) -> any {
    parts = urlsplit(url);
    target = FAKE["base"] + parts.path + (("?" + parts.query) if parts.query else "");
    return await arequest(method, target, **kwargs);
}

def fake_revoke_url(self: any) -> str {
    return "https://github.com/revoke";
}

async def sso_step(p: any, step: str) -> bool {
    try {
        if step == "token POST" {
            tok: any = await p._token_request({"grant_type": "authorization_code", "code": "c"});
            return tok.get("access_token") == "tok";
        }
        if step == "GET /user" {
            user: any = await p._api_get("/user", "tok");
            return user.get("login") == "alice";
        }
        if step == "GET /user/emails" {
            emails: any = await p._api_get("/user/emails", "tok");
            return len(emails) == 1;
        }
        return bool(await p.revoke_token("tok"));
    } except Exception as e {
        print(f"sso step {step} failed: {type(e).__name__}: {e}", flush=True);
        return False;
    }
}

async def sso_test(lb: dict[str, any]) {
    FAKE["base"] = f"http://127.0.0.1:{lb['port']}";
    p = GithubSSOProvider(client_id="id", client_secret="secret", redirect_uri="https://app.test/callback");
    steps = ["token POST", "GET /user", "GET /user/emails", "revoke POST"];
    paths: dict[str, str] = {"token POST": "/login/oauth/access_token", "GET /user": "/user", "GET /user/emails": "/user/emails", "revoke POST": "/revoke"};
    stats: dict[str, dict[str, int]] = {};
    for s in steps {
        stats[s] = {"calls": 0, "new_connections": 0, "failed": 0, "connection_close": 0};
    }
    SEEN.clear();
    with patch("jaclang.scale.sso.provider.arequest", redirect), patch("jaclang.scale.sso.github.arequest", redirect), patch.object(GithubSSOProvider, "revoke_url", fake_revoke_url) {
        for i in range(20) {
            for s in steps {
                before = opened(lb);
                ok = await sso_step(p, s);
                stats[s]["calls"] += 1;
                stats[s]["new_connections"] += opened(lb) - before;
                if not ok {
                    stats[s]["failed"] += 1;
                }
            }
            await asyncio.sleep(0.05);
        }
    }
    for row in SEEN {
        for s in steps {
            if row["path"] == paths[s] and row["connection"] == "close" {
                stats[s]["connection_close"] += 1;
            }
        }
    }
    emit({"test": "sso", "steps": stats, "requests_seen": len(SEEN)});
}

async def stale_test {
    rng = random.Random(11);
    for kind in ADMIN + ["control POST"] {
        failed = 0;
        for i in range(150) {
            if not await call_once(kind) {
                failed += 1;
            }
            await asyncio.sleep(rng.uniform(0.07, 0.11));
        }
        emit({"test": "stale", "fn": kind, "calls": 150, "failed": failed});
    }
}

with entry {
    if MODE == "stale" {
        backend = start_backend(0.1);
        point_admin_at(f"http://127.0.0.1:{backend['port']}");
        asyncio.run(stale_test());
    } else {
        backend = start_backend(65.0);
        lb = start_lb([backend]);
        point_admin_at(f"http://127.0.0.1:{lb['port']}");
        asyncio.run(reuse_test(lb));
        asyncio.run(sso_test(lb));
    }
}
EOF

git -C "${ROOT}" fetch -q --depth=1 origin main || { echo "### fetch main failed"; exit 1; }
BASE="$(git -C "${ROOT}" rev-parse FETCH_HEAD)" || exit 1
HEAD_SHA="$(git -C "${ROOT}" rev-parse HEAD)" || exit 1
echo "### main ${BASE} pr ${HEAD_SHA}"

status=0
for variant in main pr; do
    case "${variant}" in
        main) ref="${BASE}" ;;
        pr) ref="${HEAD_SHA}" ;;
    esac
    git -C "${ROOT}" checkout -q "${ref}" -- "${FILES[@]}" || { echo "### ${variant}: checkout failed"; status=1; continue; }
    ka=$(cat "${FILES[@]/#/${ROOT}/}" | grep -c "keep_alive=True")
    echo "### variant ${variant}: keep_alive=True in ${ka} admin/SSO calls"
    case "${variant}" in
        main) [ "${ka}" -eq 0 ] ;;
        pr) [ "${ka}" -eq 7 ] ;;
    esac || { echo "### ${variant}: loaded code does not match its label"; status=1; continue; }
    for mode in reuse stale; do
        log="${RUNNER_TEMP:-/tmp}/${variant}-${mode}.log"
        BENCH_MODE="${mode}" BENCH_VARIANT="${variant}" timeout 900 jac run "${DRIVER}" > "${log}" 2>&1
        rc=$?
        grep '^RESULT ' "${log}" | sed 's/^RESULT //' | tee -a "${OUT}"
        grep '^sso step' "${log}" | sort | uniq -c | head -20
        if [ "${rc}" -ne 0 ]; then
            echo "### ${variant} ${mode}: driver exited ${rc}"
            grep -E -A1 "error\[E|Traceback|Error:" "${log}" | head -120
            tail -30 "${log}"
            status=1
        fi
    done
done
git -C "${ROOT}" checkout -q "${HEAD_SHA}" -- "${FILES[@]}"
echo "### all results"
cat "${OUT}" 2>/dev/null
exit "${status}"
