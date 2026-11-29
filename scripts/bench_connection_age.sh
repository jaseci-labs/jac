#!/usr/bin/env bash
# Temporary test for #10880: does a lower MAX_CONNECTION_AGE let new servers get
# traffic sooner after a scale-up? The gateway's raw_forward drives steady GET
# traffic through a load balancer that picks a backend per new TCP connection
# (like kube-proxy). One server runs at first; two more join at t=20 s.
# Variants: the client before the pool (new connection per call), and today's
# pool with MAX_CONNECTION_AGE set to 120 (today), 60, 30 and 15 seconds.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export JAC_DEV_SOURCE="${ROOT}/jac"
NOPOOL_SHA=7bf092565fb16642af416a285dfce1b9d0f7d2c4
DRIVER="${RUNNER_TEMP:-/tmp}/age_bench.jac"
OUT="${RUNNER_TEMP:-/tmp}/age_bench.jsonl"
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
import socket;
import threading;
import time;
import from jaclang.server.serving.app { ServingApp }
import from jaclang.server.serving.endpoint { HTTPMethod, JEndPoint }
import from jaclang.server.serving.server { ServingServer }
import from jaclang.server.serving.datatypes { Request, Response }
import from jaclang.scale.runtime.transport.http_forward { raw_forward }

glob VARIANT: str = os.environ.get("BENCH_VARIANT", "?");
glob SCALE_AT: int = 20;
glob DURATION: float = 170.0;
glob BUCKET: int = 5;

def emit(row: dict[str, any]) {
    row["variant"] = VARIANT;
    print("RESULT " + json.dumps(row), flush=True);
}

def make_app(srv_name: str) -> ServingApp {
    def echo(request: Request) -> Response {
        return Response(content=srv_name.encode(), headers={"x-srv": srv_name});
    }
    app = ServingApp();
    app.add_endpoint(JEndPoint(method=HTTPMethod.GET, path="/echo", callback=echo));
    return app;
}

def start_backend(srv_name: str) -> dict[str, any] {
    listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM, socket.IPPROTO_TCP);
    listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1);
    listener.bind(("127.0.0.1", 0));
    listener.listen(256);
    listener.setblocking(False);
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

def lower_keys(h: dict[str, any]) -> dict[str, str] {
    out: dict[str, str] = {};
    for (k, v) in h.items() {
        out[str(k).lower()] = str(v);
    }
    return out;
}

async def one_get(base: str) -> str {
    got: any = await raw_forward("GET", base + "/echo", {}, b"", 10);
    if got is None {
        return "failed";
    }
    (status, headers, body) = got;
    if status != 200 {
        return "failed";
    }
    return lower_keys(headers).get("x-srv", "failed");
}

async def scale_up(base: str, lb: dict[str, any]) -> dict[str, any] {
    buckets: dict[int, any] = {};
    t0 = time.monotonic();
    async def worker(wid: int) {
        while time.monotonic() - t0 < DURATION {
            srv = await one_get(base);
            b = int((time.monotonic() - t0) // BUCKET) * BUCKET;
            buckets.setdefault(b, collections.Counter())[srv] += 1;
            await asyncio.sleep(0.005);
        }
    }
    async def scaler {
        await asyncio.sleep(SCALE_AT);
        for n in ("s1", "s2") {
            lb["backends"].append(start_backend(n));
        }
    }
    await asyncio.gather(scaler(), *[worker(w) for w in range(8)]);
    rows: list[dict[str, any]] = [];
    first_new: any = None;
    half: any = None;
    tail_new = 0;
    tail_total = 0;
    failed = 0;
    for (b, c) in sorted(buckets.items()) {
        total = sum(c.values());
        new = c.get("s1", 0) + c.get("s2", 0);
        share = round(new / max(total, 1), 3);
        failed += c.get("failed", 0);
        rows.append({"t": b, "total": total, "new_share": share});
        if b >= SCALE_AT and new > 0 and first_new is None {
            first_new = b - SCALE_AT;
        }
        if b >= SCALE_AT and share >= 0.5 and half is None {
            half = b - SCALE_AT;
        }
        if b >= DURATION - 30 {
            tail_new += new;
            tail_total += total;
        }
    }
    return {
        "first_new_after_s": first_new,
        "half_after_s": half,
        "last_30s_new_share": round(tail_new / max(tail_total, 1), 3),
        "failed": failed,
        "opened": dict(lb["opened"]),
        "buckets": rows
    };
}

async def steady(base: str, lb: dict[str, any], seconds: float) -> dict[str, any] {
    share: any = collections.Counter();
    t_end = time.monotonic() + seconds;
    async def worker(wid: int) {
        while time.monotonic() < t_end {
            share[await one_get(base)] += 1;
        }
    }
    await asyncio.gather(*[worker(w) for w in range(8)]);
    total = sum(share.values());
    return {
        "requests_per_s": round(total / seconds, 1),
        "failed": share.get("failed", 0),
        "share": dict(share),
        "connections_opened": sum(lb["opened"].values())
    };
}

def phase(backend_names: list[str]) -> tuple[dict[str, any], str] {
    pool = [start_backend(n) for n in backend_names];
    lb = start_lb(pool);
    return (lb, f"http://127.0.0.1:{lb['port']}");
}

with entry {
    (lb, base) = phase(["s0", "s1", "s2"]);
    res: any = asyncio.run(steady(base, lb, 30.0));
    row: dict[str, any] = {"test": "steady"};
    row.update(res);
    emit(row);

    (lb, base) = phase(["s0"]);
    res = asyncio.run(scale_up(base, lb));
    row = {"test": "scale_up"};
    row.update(res);
    emit(row);
}
EOF

git -C "${ROOT}" fetch -q --depth=1 origin "${NOPOOL_SHA}" || { echo "### fetch ${NOPOOL_SHA} failed"; exit 1; }
HEAD_SHA="$(git -C "${ROOT}" rev-parse HEAD)" || exit 1
echo "### nopool ${NOPOOL_SHA} pool ${HEAD_SHA}"

status=0
for variant in nopool age120 age60 age30 age15; do
    git -C "${ROOT}" checkout -q "${HEAD_SHA}" -- "${FILES[@]}"
    if [ "${variant}" = nopool ]; then
        git -C "${ROOT}" checkout -q "${NOPOOL_SHA}" -- "${FILES[@]}" || { echo "### nopool: checkout failed"; status=1; continue; }
    else
        age="${variant#age}"
        sed -i "s/MAX_CONNECTION_AGE: float = 120.0/MAX_CONNECTION_AGE: float = ${age}.0/" "${ROOT}/${FILES[0]}"
    fi
    pool=$(grep -c "_take_idle" "${ROOT}/${FILES[1]}")
    ka=$(grep -c "keep_alive=True" "${ROOT}/${FILES[2]}")
    loaded=$(grep -o "MAX_CONNECTION_AGE: float = [0-9.]*" "${ROOT}/${FILES[0]}")
    echo "### variant ${variant}: _take_idle=${pool} forward keep_alive=${ka} ${loaded}"
    if [ "${variant}" = nopool ]; then
        [ "${pool}" -eq 0 ] && [ "${ka}" -eq 0 ]
    else
        [ "${pool}" -gt 0 ] && [ "${ka}" -gt 0 ] && [ "${loaded}" = "MAX_CONNECTION_AGE: float = ${age}.0" ]
    fi || { echo "### ${variant}: loaded client does not match its label"; status=1; continue; }
    BENCH_VARIANT="${variant}" timeout 900 jac run "${DRIVER}" > "${RUNNER_TEMP:-/tmp}/${variant}.log" 2>&1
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
