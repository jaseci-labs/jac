#!/usr/bin/env bash
# Temporary benchmark for #10886: forwarded GET and POST calls through the fleet
# gateway while the service closes idle keep-alive connections after 0.1 s, so
# some calls land on a connection the service is closing. Compares main's
# serving client (base, pooled, no retry) with this PR's (head, with retry).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export JAC_DEV_SOURCE="${ROOT}/jac"
export JAC_SERVE_KEEPALIVE_TIMEOUT=0.1
WS="${ROOT}/bench10886"
PER_ROUND="${PER_ROUND:-1600}"
FILES=(
    jac/jaclang/server/serving/client.jac
    jac/jaclang/server/serving/impl/client.impl.jac
)

mkdir -p "${WS}"
cat > "${WS}/jac.toml" <<'EOF'
[project]
name = "bench-10886"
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

cat > "${RUNNER_TEMP:-/tmp}/bench_10886_load.py" <<'EOF'
import collections, http.client, json, random, sys, time

variant, total, keepalive = sys.argv[1], int(sys.argv[2]), float(sys.argv[3])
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
        print(json.dumps({"variant": variant, "method": method, "probe_failed": str(status), "body": data.decode("latin-1")}))
        sys.exit(2)

rng = random.Random(10886)
methods = ["GET", "POST"] * (total // 2)
rng.shuffle(methods)
stats = {m: collections.Counter() for m in PATHS}
samples = {m: [] for m in PATHS}
t0 = time.perf_counter()
for method in methods:
    time.sleep(rng.uniform(keepalive - 0.03, keepalive + 0.01))
    status, data = call(method)
    stats[method]["sent"] += 1
    if status == 200:
        stats[method]["ok"] += 1
    else:
        stats[method]["failed"] += 1
        stats[method][f"status {status}"] += 1
        if len(samples[method]) < 3:
            samples[method].append(f"{status} {data.decode('latin-1')}")
for method in PATHS:
    print(json.dumps({"variant": variant, "method": method, **stats[method], "samples": samples[method], "seconds": round(time.perf_counter() - t0, 1)}))
EOF

git -C "${ROOT}" fetch -q --depth=1 origin main
BASE="$(git -C "${ROOT}" rev-parse FETCH_HEAD)"
HEAD_SHA="$(git -C "${ROOT}" rev-parse HEAD)"
echo "### base ${BASE} head ${HEAD_SHA} keepalive ${JAC_SERVE_KEEPALIVE_TIMEOUT}s per_round ${PER_ROUND}"

round() {
    local variant="$1" ref="$2"
    git -C "${ROOT}" checkout -q "${ref}" -- "${FILES[@]}"
    echo "### round ${variant}: _SAFE_METHODS in client.jac = $(grep -c _SAFE_METHODS "${ROOT}/${FILES[0]}")"
    cd "${WS}"
    setsid timeout 1200 jac run --serve --fleet --port 8000 main > "${WS}/${variant}.log" 2>&1 &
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
        echo "### ${variant}: fleet never answered"
        tail -80 "${WS}/${variant}.log"
        kill -TERM -- "-${pid}" 2>/dev/null
        cd "${ROOT}"
        return 1
    fi
    python3 "${RUNNER_TEMP:-/tmp}/bench_10886_load.py" "${variant}" "${PER_ROUND}" "${JAC_SERVE_KEEPALIVE_TIMEOUT}" | tee -a "${WS}/results.jsonl"
    local load_rc=${PIPESTATUS[0]}
    kill -TERM -- "-${pid}" 2>/dev/null
    wait "${pid}" 2>/dev/null
    sleep 5
    cd "${ROOT}"
    if [ "${load_rc}" -ne 0 ]; then
        echo "### ${variant}: load generator failed (${load_rc})"
        tail -80 "${WS}/${variant}.log"
    fi
    return "${load_rc}"
}

status=0
for variant in head base head base; do
    ref="${HEAD_SHA}"
    [ "${variant}" = "base" ] && ref="${BASE}"
    round "${variant}" "${ref}" || status=1
done
git -C "${ROOT}" checkout -q "${HEAD_SHA}" -- "${FILES[@]}"
echo "### results"
cat "${WS}/results.jsonl"
echo "### totals"
python3 - "${WS}/results.jsonl" <<'EOF'
import collections, json, sys
tot = collections.defaultdict(collections.Counter)
for line in open(sys.argv[1]):
    row = json.loads(line)
    if "sent" in row:
        tot[(row["variant"], row["method"])].update({"sent": row["sent"], "ok": row.get("ok", 0), "failed": row.get("failed", 0)})
for (variant, method), c in sorted(tot.items()):
    print(f"{variant:5} {method:5} sent={c['sent']} ok={c['ok']} failed={c['failed']}")
EOF
exit "${status}"
