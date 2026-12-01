#!/usr/bin/env bash
# Temporary check for #10887: does the pool close idle connections to services the
# gateway stops calling? The gateway's raw_forward calls three in-process services:
#   active   called once a second for the whole run
#   removed  its server stops right after the first calls
#   idle     stays up but is never called again
# Each first gets 16 concurrent calls, so the pool holds 16 connections to each.
# Every 10 s the process counts the sockets it still holds to each service, by TCP
# state, from /proc/self/fd matched against /proc/net/tcp.
# Variants: main (pool without the sweep) and pr (#10887, with the sweep).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export JAC_DEV_SOURCE="${ROOT}/jac"
DRIVER="${RUNNER_TEMP:-/tmp}/sweep_bench.jac"
OUT="${RUNNER_TEMP:-/tmp}/sweep_bench.jsonl"
FILES=(
    jac/jaclang/server/serving/client.jac
    jac/jaclang/server/serving/impl/client.impl.jac
)

cat > "${DRIVER}" <<'EOF'
import asyncio;
import json;
import os;
import time;
import from jaclang.server.serving.app { ServingApp }
import from jaclang.server.serving.endpoint { HTTPMethod, JEndPoint }
import from jaclang.server.serving.server { ServingServer }
import from jaclang.server.serving.datatypes { Request, Response }
import from jaclang.scale.runtime.transport.http_forward { raw_forward }

glob VARIANT: str = os.environ.get("BENCH_VARIANT", "?");
glob STATES: dict[str, str] = {
    "01": "established",
    "02": "syn_sent",
    "04": "fin_wait1",
    "05": "fin_wait2",
    "06": "time_wait",
    "07": "close",
    "08": "close_wait",
    "09": "last_ack"
};

def emit(row: dict[str, any]) {
    row["variant"] = VARIANT;
    print("RESULT " + json.dumps(row), flush=True);
}

def make_app(srv_name: str) -> ServingApp {
    def echo(request: Request) -> Response {
        return Response(content=srv_name.encode());
    }
    app = ServingApp();
    app.add_endpoint(JEndPoint(method=HTTPMethod.GET, path="/echo", callback=echo));
    return app;
}

def start_backend(srv_name: str) -> dict[str, any] {
    server = ServingServer(app=make_app(srv_name), host="127.0.0.1", port=0);
    stop = server.serve_background();
    return {"name": srv_name, "port": server.bound_port, "stop": stop};
}

def held(port: int) -> dict[str, int] {
    inodes: set[str] = set();
    for fd in os.listdir("/proc/self/fd") {
        try {
            link = os.readlink("/proc/self/fd/" + fd);
        } except OSError {
            continue;
        }
        if link.startswith("socket:[") {
            inodes.add(link[8:-1]);
        }
    }
    out: dict[str, int] = {};
    for fname in ("/proc/net/tcp", "/proc/net/tcp6") {
        with open(fname) as f {
            rows = f.read().splitlines()[1:];
        }
        for line in rows {
            parts = line.split();
            if int(parts[2].split(":")[1], 16) == port and parts[9] in inodes {
                st = STATES.get(parts[3], parts[3]);
                out[st] = out.get(st, 0) + 1;
            }
        }
    }
    return out;
}

async def burst(base: str) -> int {
    calls = [raw_forward("GET", base + "/echo", {}, b"", 10) for _ in range(16)];
    res: list[any] = await asyncio.gather(*calls);
    ok = 0;
    for r in res {
        if r is not None and r[0] == 200 {
            ok += 1;
        }
    }
    return ok;
}

async def run_check {
    backends: dict[str, dict[str, any]] = {};
    for n in ("active", "removed", "idle") {
        backends[n] = start_backend(n);
    }
    ok: dict[str, int] = {};
    for (n, b) in backends.items() {
        ok[n] = await burst(f"http://127.0.0.1:{b['port']}");
    }
    emit({"test": "burst", "ok": ok});
    await asyncio.to_thread(backends["removed"]["stop"]);
    active = f"http://127.0.0.1:{backends['active']['port']}/echo";
    t0 = time.monotonic();
    next_sample = 0.0;
    failed = 0;
    while True {
        t = time.monotonic() - t0;
        if t >= next_sample {
            row: dict[str, any] = {"test": "held", "t": round(t)};
            for (n, b) in backends.items() {
                row[n] = held(b["port"]);
            }
            emit(row);
            next_sample += 10.0;
        }
        if t > 100.0 {
            break;
        }
        got: any = await raw_forward("GET", active, {}, b"", 10);
        if got is None or got[0] != 200 {
            failed += 1;
        }
        await asyncio.sleep(1.0);
    }
    emit({"test": "active_calls", "failed": failed});
}

with entry {
    asyncio.run(run_check());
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
    sweep=$(grep -c "_sweep_idle" "${ROOT}/${FILES[1]}")
    pool=$(grep -c "_take_idle" "${ROOT}/${FILES[1]}")
    echo "### variant ${variant}: _sweep_idle=${sweep} _take_idle=${pool}"
    case "${variant}" in
        main) [ "${sweep}" -eq 0 ] && [ "${pool}" -gt 0 ] ;;
        pr) [ "${sweep}" -gt 0 ] && [ "${pool}" -gt 0 ] ;;
    esac || { echo "### ${variant}: loaded client does not match its label"; status=1; continue; }
    BENCH_VARIANT="${variant}" timeout 600 jac run "${DRIVER}" > "${RUNNER_TEMP:-/tmp}/${variant}.log" 2>&1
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
