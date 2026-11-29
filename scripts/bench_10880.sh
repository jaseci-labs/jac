#!/usr/bin/env bash
# Temporary benchmark for the #10880 series: forwarded GET and POST calls through
# the fleet gateway with three serving clients:
#   nopool  the client before #10882..#10884 (new connection, Connection: close)
#   main    today's main (pooled, no retry)
#   pr      #10886 (pooled, retry)
# in two scenarios: the service closing idle connections after 0.1 s (race), and
# Jac's default keep-alive (normal).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export JAC_DEV_SOURCE="${ROOT}/jac"
WS="${ROOT}/bench10880"
PER_ROUND="${PER_ROUND:-1600}"
NOPOOL_SHA=7bf092565fb16642af416a285dfce1b9d0f7d2c4
FILES=(
    jac/jaclang/server/serving/client.jac
    jac/jaclang/server/serving/impl/client.impl.jac
    jac/jaclang/scale/runtime/transport/impl/http_forward.impl.jac
)

mkdir -p "${WS}"
cat > "${WS}/jac.toml" <<'EOF'
[project]
name = "bench-10880"
default-app = "main"

[apps.main]
kind = "web-app"
entry-point = "main"

[apps.svc]
kind = "service"
entry-point = "svc"
route = "/svc"

[scale.gateway]
colocate = false
EOF
cat > "${WS}/svc.jac" <<'EOF'
import from jaclang.runtime.builtin { restspec }
import from http { HTTPMethod }

def:pub ping -> str {
    return "pong";
}

@restspec(method=HTTPMethod.GET)
def:pub ping_get -> str {
    return "pong";
}
EOF
cat > "${WS}/main.jac" <<'EOF'
def:pub greet -> str {
    return "hi";
}
EOF

cat > "${RUNNER_TEMP:-/tmp}/bench_10880_load.py" <<'EOF'
import collections, http.client, json, random, sys, time

variant, scenario, total = sys.argv[1], sys.argv[2], int(sys.argv[3])
PATHS = {"GET": "/svc/function/ping_get", "POST": "/svc/function/ping"}


def call(method):
    conn = http.client.HTTPConnection("127.0.0.1", 8000, timeout=30)
    try:
        headers = {"Connection": "close"}
        body = None
        if method == "POST":
            headers["Content-Type"] = "application/json"
            body = b"{}"
        conn.request(method, PATHS[method], body=body, headers=headers)
        resp = conn.getresponse()
        data = resp.read()
        return resp.status, data[:120]
    except Exception as e:
        return repr(e), b""
    finally:
        conn.close()


for method in PATHS:
    status, data = call(method)
    if status != 200:
        print(json.dumps({"variant": variant, "scenario": scenario, "method": method, "probe_failed": str(status), "body": data.decode("latin-1")}))
        sys.exit(2)

rng = random.Random(10880)
methods = ["GET", "POST"] * (total // 2)
rng.shuffle(methods)
stats = {m: collections.Counter() for m in PATHS}
lat = {m: [] for m in PATHS}
samples = {m: [] for m in PATHS}
for method in methods:
    time.sleep(rng.uniform(0.07, 0.11))
    t = time.perf_counter()
    status, data = call(method)
    took = time.perf_counter() - t
    stats[method]["sent"] += 1
    if status == 200:
        stats[method]["ok"] += 1
        lat[method].append(took)
    else:
        stats[method]["failed"] += 1
        if len(samples[method]) < 2:
            samples[method].append(f"{status} {data.decode('latin-1')}")
for method in PATHS:
    xs = sorted(lat[method])
    print(json.dumps({
        "variant": variant, "scenario": scenario, "method": method,
        "sent": stats[method]["sent"], "ok": stats[method]["ok"], "failed": stats[method]["failed"],
        "p50_ms": round(xs[len(xs) // 2] * 1000, 2) if xs else None,
        "p95_ms": round(xs[int(len(xs) * 0.95)] * 1000, 2) if xs else None,
        "samples": samples[method],
    }))
EOF

git -C "${ROOT}" fetch -q --depth=1 origin main || { echo "### fetch main failed"; exit 1; }
BASE="$(git -C "${ROOT}" rev-parse FETCH_HEAD)" || exit 1
git -C "${ROOT}" fetch -q --depth=1 origin "${NOPOOL_SHA}" || { echo "### fetch ${NOPOOL_SHA} failed"; exit 1; }
HEAD_SHA="$(git -C "${ROOT}" rev-parse HEAD)" || exit 1
echo "### nopool ${NOPOOL_SHA} main ${BASE} pr ${HEAD_SHA} per_round ${PER_ROUND}"

round() {
    local variant="$1" scenario="$2" ref="$3"
    if ! git -C "${ROOT}" checkout -q "${ref}" -- "${FILES[@]}"; then
        echo "### ${variant}: checkout of ${ref} failed, round skipped"
        return 1
    fi
    local pool safe ka
    pool=$(grep -c "_take_idle" "${ROOT}/${FILES[1]}")
    safe=$(grep -c "_SAFE_METHODS" "${ROOT}/${FILES[0]}")
    ka=$(grep -c "keep_alive=True" "${ROOT}/${FILES[2]}")
    echo "### round ${variant} ${scenario}: _take_idle=${pool} _SAFE_METHODS=${safe} forward keep_alive=${ka}"
    case "${variant}" in
        nopool) [ "${pool}" -eq 0 ] && [ "${ka}" -eq 0 ] ;;
        main) [ "${pool}" -gt 0 ] && [ "${ka}" -gt 0 ] && [ "${safe}" -eq 0 ] ;;
        pr) [ "${pool}" -gt 0 ] && [ "${ka}" -gt 0 ] && [ "${safe}" -gt 0 ] ;;
    esac || { echo "### ${variant}: loaded client does not match its label, round skipped"; return 1; }
    if [ "${scenario}" = "race" ]; then
        export JAC_SERVE_KEEPALIVE_TIMEOUT=0.1
    else
        unset JAC_SERVE_KEEPALIVE_TIMEOUT
    fi
    cd "${WS}"
    setsid timeout 1200 jac run --serve --fleet --port 8000 main > "${WS}/${variant}-${scenario}.log" 2>&1 &
    local pid=$!
    local ready=0
    for _ in $(seq 1 120); do
        if curl -sf -o /dev/null -X POST -H 'Content-Type: application/json' -d '{}' \
            http://127.0.0.1:8000/svc/function/ping; then
            ready=1
            break
        fi
        kill -0 "${pid}" 2>/dev/null || break
        sleep 5
    done
    if [ "${ready}" -ne 1 ]; then
        echo "### ${variant} ${scenario}: fleet never answered"
        tail -80 "${WS}/${variant}-${scenario}.log"
        kill -TERM -- "-${pid}" 2>/dev/null
        cd "${ROOT}"
        return 1
    fi
    python3 "${RUNNER_TEMP:-/tmp}/bench_10880_load.py" "${variant}" "${scenario}" "${PER_ROUND}" | tee -a "${WS}/results.jsonl"
    local load_rc=${PIPESTATUS[0]}
    kill -TERM -- "-${pid}" 2>/dev/null
    wait "${pid}" 2>/dev/null
    sleep 5
    cd "${ROOT}"
    if [ "${load_rc}" -ne 0 ]; then
        echo "### ${variant} ${scenario}: load generator failed (${load_rc})"
        tail -80 "${WS}/${variant}-${scenario}.log"
    fi
    return "${load_rc}"
}

status=0
for scenario in race normal; do
    for variant in nopool main pr; do
        case "${variant}" in
            nopool) ref="${NOPOOL_SHA}" ;;
            main) ref="${BASE}" ;;
            pr) ref="${HEAD_SHA}" ;;
        esac
        round "${variant}" "${scenario}" "${ref}" || status=1
    done
done
git -C "${ROOT}" checkout -q "${HEAD_SHA}" -- "${FILES[@]}"
echo "### results"
cat "${WS}/results.jsonl"
echo "### table"
python3 - "${WS}/results.jsonl" <<'EOF'
import json, sys
for line in open(sys.argv[1]):
    r = json.loads(line)
    if "sent" in r:
        print(f"{r['scenario']:6} {r['variant']:6} {r['method']:4} sent={r['sent']} failed={r['failed']} p50={r['p50_ms']}ms p95={r['p95_ms']}ms")
EOF
exit "${status}"
