#!/usr/bin/env bash
# Temporary risk tests for the #10880 connection pool. Three serving clients:
#   nopool  the client before #10882..#10884 (new connection per forward)
#   main    today's main (pooled, no retry)
#   pr      #10886 (pooled, retry)
# Each drives the gateway's own forwarders (raw_forward, stream_forward) through
# a connection-level load balancer that picks a backend per new TCP connection,
# like kube-proxy, in front of real Jac servers.
#   1 correctness: concurrent mixed requests, every reply must carry its own id
#   2 distribution: per-server share at steady load, and after scaling 1 -> 3
#   3 restarts: rolling restarts of the servers under steady GET/POST traffic
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export JAC_DEV_SOURCE="${ROOT}/jac"
NOPOOL_SHA=7bf092565fb16642af416a285dfce1b9d0f7d2c4
DRIVER="${RUNNER_TEMP:-/tmp}/pool_bench.jac"
OUT="${RUNNER_TEMP:-/tmp}/pool_bench.jsonl"
FILES=(
    jac/jaclang/server/serving/client.jac
    jac/jaclang/server/serving/impl/client.impl.jac
    jac/jaclang/scale/runtime/transport/impl/http_forward.impl.jac
)

cat > "${DRIVER}" <<'EOF'
import asyncio;
import collections;
import json;
import os;
import random;
import re;
import socket;
import threading;
import time;
import uuid;
import from jaclang.server.serving.app { ServingApp }
import from jaclang.server.serving.endpoint { HTTPMethod, JEndPoint }
import from jaclang.server.serving.server { ServingServer }
import from jaclang.server.serving.datatypes { Request, Response, StreamingResponse }
import from jaclang.scale.runtime.transport.http_forward { raw_forward, stream_forward }

glob VARIANT: str = os.environ.get("BENCH_VARIANT", "?");
glob RID_RE: any = re.compile(b"r[0-9a-f]{12}");

def emit(row: dict[str, any]) {
    row["variant"] = VARIANT;
    print("RESULT " + json.dumps(row), flush=True);
}

def make_app(srv_name: str) -> ServingApp {
    def tags(request: Request) -> dict[str, str] {
        return {"x-rid": request.headers.get("x-rid") or "", "x-srv": srv_name};
    }
    def echo(request: Request) -> Response {
        h = tags(request);
        return Response(content=f"{h['x-rid']} {srv_name}".encode(), headers=h);
    }
    def nocontent(request: Request) -> Response {
        return Response(content=b"", status_code=204, headers=tags(request));
    }
    def big(request: Request) -> Response {
        h = tags(request);
        return Response(content=(("x" * 200000) + f" {h['x-rid']} {srv_name}").encode(), headers=h);
    }
    def fail(request: Request) -> Response {
        h = tags(request);
        return Response(content=f"{h['x-rid']} {srv_name}".encode(), status_code=500, headers=h);
    }
    def stream(request: Request) -> any {
        h = tags(request);
        line = f"{h['x-rid']} {srv_name}\n" * 40;
        def gen -> any {
            for i in range(40) {
                yield line.encode();
            }
        }
        return StreamingResponse(gen(), headers=h);
    }
    app = ServingApp();
    for m in (HTTPMethod.GET, HTTPMethod.POST, HTTPMethod.PUT, HTTPMethod.DELETE) {
        app.add_endpoint(JEndPoint(method=m, path="/echo", callback=echo));
    }
    app.add_endpoint(JEndPoint(method=HTTPMethod.GET, path="/nocontent", callback=nocontent));
    app.add_endpoint(JEndPoint(method=HTTPMethod.GET, path="/big", callback=big));
    app.add_endpoint(JEndPoint(method=HTTPMethod.GET, path="/fail", callback=fail));
    app.add_endpoint(JEndPoint(method=HTTPMethod.GET, path="/stream", callback=stream));
    return app;
}

def start_backend(srv_name: str, nodelay: bool = False) -> dict[str, any] {
    listener: any = None;
    if nodelay {
        listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM, socket.IPPROTO_TCP);
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1);
        listener.bind(("127.0.0.1", 0));
        listener.listen(256);
        listener.setblocking(False);
    }
    server = ServingServer(app=make_app(srv_name), host="127.0.0.1", port=0, sock=listener);
    stop = server.serve_background();
    return {"name": srv_name, "port": server.bound_port, "stop": stop};
}

def start_lb(pool: list[dict[str, any]]) -> dict[str, any] {
    lb: dict[str, any] = {"backends": pool, "opened": collections.Counter(), "port": 0};
    rng = random.Random(7);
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
        choices = list(lb["backends"]);
        if not choices {
            cwriter.close();
            return;
        }
        target = rng.choice(choices);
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

def new_rid -> str {
    return "r" + uuid.uuid4().hex[:12];
}

def lower_keys(h: dict[str, any]) -> dict[str, str] {
    out: dict[str, str] = {};
    for (k, v) in h.items() {
        out[str(k).lower()] = str(v);
    }
    return out;
}

def expected_body(method: str, path: str, rid: str, srv: str) -> bytes {
    if method == "HEAD" or path == "/nocontent" {
        return b"";
    }
    if path == "/big" {
        return (("x" * 200000) + f" {rid} {srv}").encode();
    }
    if path == "/stream" {
        return (f"{rid} {srv}\n" * 1600).encode();
    }
    return f"{rid} {srv}".encode();
}

def judge(rid: str, h: dict[str, str], data: bytes, expected: bytes, prefix: bool) -> tuple[str, str] {
    ids = set(RID_RE.findall(data));
    if any(i != rid.encode() for i in ids) or h.get("x-rid", rid) != rid {
        return ("mismatch", f"sent {rid} got header {h.get('x-rid')} body {sorted(ids)[:3]}");
    }
    if "x-rid" not in h {
        return ("incomplete", "no x-rid header");
    }
    whole = expected.startswith(data) and len(data) > 0 if prefix else data == expected;
    if not whole {
        return ("incomplete", f"body {len(data)} bytes, expected {len(expected)}");
    }
    return ("ok", "");
}

async def one_buffered(base: str, method: str, path: str, want: int) -> tuple[str, str, str] {
    rid = new_rid();
    payload = rid.encode() if method in ("POST", "PUT") else b"";
    got: any = await raw_forward(method, base + path, {"x-rid": rid}, payload, 10);
    if got is None {
        return ("failed", "", "none");
    }
    (status, headers, body) = got;
    h = lower_keys(headers);
    srv = h.get("x-srv", "");
    data: bytes = body or b"";
    (verdict, note) = judge(rid, h, data, expected_body(method, path, rid, srv), False);
    if verdict == "ok" and status != want {
        return ("failed", srv, f"{method} {path} status {status}");
    }
    return (verdict, srv, f"{method} {path} {note}");
}

async def one_stream(base: str, abort: bool) -> tuple[str, str, str] {
    rid = new_rid();
    try {
        res: any = await stream_forward("GET", base + "/stream", {"x-rid": rid}, b"", 10);
    } except Exception as e {
        return ("failed", "", type(e).__name__);
    }
    if res is None {
        return ("failed", "", "none");
    }
    h = lower_keys(res.headers);
    srv = h.get("x-srv", "");
    parts: list[bytes] = [];
    try {
        async for chunk in res._resp.aiter_raw() {
            parts.append(chunk);
            if abort {
                break;
            }
        }
    } except Exception as e {
        await res.cleanup();
        return ("failed", srv, type(e).__name__);
    }
    await res.cleanup();
    data = b"".join(parts);
    (verdict, note) = judge(rid, h, data, expected_body("GET", "/stream", rid, srv), abort);
    if verdict == "ok" and res.status != 200 {
        return ("failed", srv, f"stream status {res.status}");
    }
    return (verdict, srv, f"stream {note}");
}

glob KINDS: list[tuple[str, str, int]] = [
    ("GET", "/echo", 200),
    ("POST", "/echo", 200),
    ("PUT", "/echo", 200),
    ("DELETE", "/echo", 200),
    ("HEAD", "/echo", 200),
    ("GET", "/nocontent", 204),
    ("GET", "/big", 200),
    ("GET", "/fail", 500),
    ("STREAM", "full", 200),
    ("STREAM", "abort", 200)
];

async def run_kind(base: str, k: tuple[str, str, int]) -> tuple[str, str, str] {
    if k[0] == "STREAM" {
        return await one_stream(base, k[1] == "abort");
    }
    return await one_buffered(base, k[0], k[1], k[2]);
}

async def correctness(base: str) -> dict[str, any] {
    stats: any = collections.Counter();
    samples: list[str] = [];
    async def worker(wid: int) {
        rng = random.Random(wid);
        for i in range(150) {
            k = rng.choice(KINDS);
            (verdict, srv, note) = await run_kind(base, k);
            stats[verdict] += 1;
            stats[f"{k[0]} {k[1]} {verdict}"] += 1;
            if verdict != "ok" and len(samples) < 5 {
                samples.append(note);
            }
            await asyncio.sleep(rng.uniform(0, 0.003));
        }
    }
    await asyncio.gather(*[worker(w) for w in range(32)]);
    return {"stats": dict(stats), "samples": samples};
}

async def steady(base: str, workers: int, seconds: float) -> dict[str, int] {
    share: any = collections.Counter();
    t_end = time.monotonic() + seconds;
    async def worker(wid: int) {
        while time.monotonic() < t_end {
            (verdict, srv, note) = await one_buffered(base, "GET", "/echo", 200);
            share[srv if verdict == "ok" else verdict] += 1;
            await asyncio.sleep(0.002);
        }
    }
    await asyncio.gather(*[worker(w) for w in range(workers)]);
    return dict(share);
}

async def scale_up(base: str, lb: dict[str, any], scale_at: float, seconds: float) -> dict[str, any] {
    buckets: dict[int, any] = {};
    t0 = time.monotonic();
    added: dict[str, bool] = {"done": False};
    async def worker(wid: int) {
        while time.monotonic() - t0 < seconds {
            (verdict, srv, note) = await one_buffered(base, "GET", "/echo", 200);
            b = int((time.monotonic() - t0) // 10) * 10;
            buckets.setdefault(b, collections.Counter())[srv if verdict == "ok" else verdict] += 1;
            await asyncio.sleep(0.005);
        }
    }
    async def scaler {
        await asyncio.sleep(scale_at);
        for n in ("s1", "s2") {
            lb["backends"].append(start_backend(n));
        }
        added["done"] = True;
    }
    await asyncio.gather(scaler(), *[worker(w) for w in range(8)]);
    rows: list[dict[str, any]] = [];
    for (b, c) in sorted(buckets.items()) {
        total = sum(c.values());
        rows.append({"t": b, "total": total, "new_share": round((c.get("s1", 0) + c.get("s2", 0)) / max(total, 1), 3), "failed": total - c.get("s0", 0) - c.get("s1", 0) - c.get("s2", 0)});
    }
    return {"buckets": rows, "opened": dict(lb["opened"])};
}

async def restarts(base: str, lb: dict[str, any], rounds: int, every: float) -> dict[str, any] {
    stats: any = collections.Counter();
    samples: list[str] = [];
    state: dict[str, any] = {"running": True, "restarted": 0};
    async def worker(wid: int) {
        rng = random.Random(100 + wid);
        while state["running"] {
            method = rng.choice(["GET", "POST"]);
            (verdict, srv, note) = await one_buffered(base, method, "/echo", 200);
            stats[f"{method} {verdict}"] += 1;
            if verdict != "ok" and len(samples) < 5 {
                samples.append(f"{method} {note}");
            }
            await asyncio.sleep(rng.uniform(0, 0.01));
        }
    }
    def restart_one(i: int) {
        old = lb["backends"][0];
        lb["backends"].remove(old);
        old["stop"]();
        lb["backends"].append(start_backend(f"r{i}"));
    }
    async def roller {
        await asyncio.sleep(3);
        for i in range(rounds) {
            await asyncio.to_thread(restart_one, i);
            state["restarted"] += 1;
            await asyncio.sleep(every);
        }
        state["running"] = False;
    }
    await asyncio.gather(roller(), *[worker(w) for w in range(8)]);
    return {"stats": dict(stats), "restarts": state["restarted"], "samples": samples};
}

def phase(backend_names: list[str], nodelay: bool = False) -> tuple[dict[str, any], str] {
    pool = [start_backend(n, nodelay) for n in backend_names];
    lb = start_lb(pool);
    return (lb, f"http://127.0.0.1:{lb['port']}");
}

def nodelay_check {
    for nodelay in (False, True) {
        for w in (1, 8) {
            (lb, base) = phase(["s0", "s1", "s2"], nodelay);
            share: any = asyncio.run(steady(base, w, 20.0));
            emit({"test": "nodelay", "server_nodelay": nodelay, "workers": w, "requests": sum(share.values()), "share": share});
        }
    }
}

def full_suite {
    (lb, base) = phase(["s0", "s1", "s2"]);
    t = time.monotonic();
    res: any = asyncio.run(correctness(base));
    row: dict[str, any] = {"test": "correctness", "seconds": round(time.monotonic() - t, 1)};
    row.update(res);
    emit(row);

    for w in (1, 8) {
        (lb, base) = phase(["s0", "s1", "s2"]);
        share: any = asyncio.run(steady(base, w, 20.0));
        emit({"test": "steady", "workers": w, "share": share, "opened": dict(lb["opened"])});
    }

    (lb, base) = phase(["s0"]);
    res = asyncio.run(scale_up(base, lb, 20.0, 170.0));
    row = {"test": "scale_up"};
    row.update(res);
    emit(row);

    (lb, base) = phase(["s0", "s1", "s2"]);
    res = asyncio.run(restarts(base, lb, 9, 6.0));
    row = {"test": "restarts"};
    row.update(res);
    emit(row);
}

with entry {
    if os.environ.get("BENCH_MODE", "") == "nodelay" {
        nodelay_check();
    } else {
        full_suite();
    }
}
EOF

git -C "${ROOT}" fetch -q --depth=1 origin main || { echo "### fetch main failed"; exit 1; }
BASE="$(git -C "${ROOT}" rev-parse FETCH_HEAD)" || exit 1
git -C "${ROOT}" fetch -q --depth=1 origin "${NOPOOL_SHA}" || { echo "### fetch ${NOPOOL_SHA} failed"; exit 1; }
HEAD_SHA="$(git -C "${ROOT}" rev-parse HEAD)" || exit 1
echo "### nopool ${NOPOOL_SHA} main ${BASE} pr ${HEAD_SHA}"

status=0
for variant in nopool main pr; do
    case "${variant}" in
        nopool) ref="${NOPOOL_SHA}" ;;
        main) ref="${BASE}" ;;
        pr) ref="${HEAD_SHA}" ;;
    esac
    if ! git -C "${ROOT}" checkout -q "${ref}" -- "${FILES[@]}"; then
        echo "### ${variant}: checkout failed"; status=1; continue
    fi
    pool=$(grep -c "_take_idle" "${ROOT}/${FILES[1]}")
    safe=$(grep -c "_SAFE_METHODS" "${ROOT}/${FILES[0]}")
    ka=$(grep -c "keep_alive=True" "${ROOT}/${FILES[2]}")
    echo "### variant ${variant}: _take_idle=${pool} _SAFE_METHODS=${safe} forward keep_alive=${ka}"
    case "${variant}" in
        nopool) [ "${pool}" -eq 0 ] && [ "${ka}" -eq 0 ] ;;
        main) [ "${pool}" -gt 0 ] && [ "${ka}" -gt 0 ] && [ "${safe}" -eq 0 ] ;;
        pr) [ "${pool}" -gt 0 ] && [ "${ka}" -gt 0 ] && [ "${safe}" -gt 0 ] ;;
    esac || { echo "### ${variant}: loaded client does not match its label"; status=1; continue; }
    BENCH_MODE="${BENCH_MODE:-nodelay}" BENCH_VARIANT="${variant}" timeout 1500 jac run "${DRIVER}" > "${RUNNER_TEMP:-/tmp}/${variant}.log" 2>&1
    rc=$?
    grep '^RESULT ' "${RUNNER_TEMP:-/tmp}/${variant}.log" | sed 's/^RESULT //' | tee -a "${OUT}"
    if [ "${rc}" -ne 0 ]; then
        echo "### ${variant}: driver exited ${rc}"
        grep -E -A1 "error\[E|Traceback|Error:" "${RUNNER_TEMP:-/tmp}/${variant}.log" | head -120
        tail -30 "${RUNNER_TEMP:-/tmp}/${variant}.log"
        status=1
    fi
done
git -C "${ROOT}" checkout -q "${HEAD_SHA}" -- "${FILES[@]}"
echo "### all results"
cat "${OUT}" 2>/dev/null
exit "${status}"
