#!/usr/bin/env bash
# Temporary probe for #11078 (do not merge). Puts a local registry proxy in
# front of bun that can stall or cut off the use-sync-external-store manifest,
# then times an install of the client build's dependencies.
#   variant:  base (main: bun with no time limit), head (this PR's run_pm),
#             bun1314 (bun 1.3.14 with BUN_CONFIG_HTTP_IDLE_TIMEOUT=30)
#   scenario: direct (real registry, 3 runs), pass, stall_once, stall_always,
#             truncate_once
set -uo pipefail

VARIANT="$1"
SCENARIO="$2"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export JAC_DEV_SOURCE="${ROOT}/jac"
WS="${RUNNER_TEMP:-/tmp}/probe11078"
PORT=4873
TARGET="use-sync-external-store"
rm -rf "${WS}"
mkdir -p "${WS}/project"

cat > "${WS}/proxy.py" <<'EOF'
import http.client, http.server, os, sys, threading, time

MODE, TARGET, PORT = sys.argv[1], sys.argv[2], int(sys.argv[3])
UPSTREAM = "registry.npmjs.org"
hits = {"n": 0}
lock = threading.Lock()


def log(msg):
    print(f"{time.strftime('%H:%M:%S')} {msg}", file=sys.stderr, flush=True)


def fetch(path, headers):
    conn = http.client.HTTPSConnection(UPSTREAM, timeout=60)
    keep = {k: v for k, v in headers.items() if k.lower() in ("accept", "if-none-match", "if-modified-since", "user-agent", "npm-auth-type")}
    conn.request("GET", path, headers=keep)
    resp = conn.getresponse()
    body = resp.read()
    conn.close()
    return resp.status, resp.getheaders(), body


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def do_GET(self):
        is_target = self.path.strip("/") == TARGET
        if is_target:
            with lock:
                hits["n"] += 1
                n = hits["n"]
            accept = self.headers.get("Accept", "")
            log(f"target request {n} accept={accept!r}")
            hold = MODE == "stall_always" or (MODE == "stall_once" and n == 1)
            if hold:
                log(f"target request {n}: holding without answering")
                time.sleep(3600)
                return
            if MODE == "truncate_once" and n == 1:
                status, headers, body = fetch(self.path, self.headers)
                self.send_response(status)
                for k, v in headers:
                    if k.lower() in ("content-type", "etag", "last-modified", "cache-control"):
                        self.send_header(k, v)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body[: len(body) // 2])
                self.wfile.flush()
                log(f"target request {n}: sent {len(body) // 2} of {len(body)} bytes, holding")
                time.sleep(3600)
                return
        try:
            status, headers, body = fetch(self.path, self.headers)
        except Exception as e:
            log(f"upstream error {self.path}: {e!r}")
            self.send_response(502)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        self.send_response(status)
        for k, v in headers:
            if k.lower() in ("content-type", "etag", "last-modified", "cache-control"):
                self.send_header(k, v)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
        if is_target:
            log(f"target request answered {status} with {len(body)} bytes")


server = http.server.ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
server.daemon_threads = True
log(f"proxy mode={MODE} target={TARGET} port={PORT}")
server.serve_forever()
EOF

cat > "${WS}/driver.jac" <<'EOF'
import json;
import os;
import time;
import from jaclang.client.js_runtime { js_runtime_path, run_pm }
import from jaclang.client.npm_provider {
    CORE_DEV_DEPS,
    CORE_RUNTIME_DEPS,
    OPTIONAL_RUNTIME_DEPS
}

with entry {
    action = os.environ["PROBE_ACTION"];
    if action == "bun" {
        print("BUN=" + js_runtime_path());
    } elif action == "package" {
        deps = dict(CORE_RUNTIME_DEPS);
        deps.update(OPTIONAL_RUNTIME_DEPS);
        deps.update({"react": "^19.2.0", "react-dom": "^19.2.0"});
        pkg = {
            "name": "probe",
            "private": True,
            "dependencies": deps,
            "devDependencies": dict(CORE_DEV_DEPS)
        };
        with open(os.environ["PROBE_DIR"] + "/package.json", "w") as f {
            f.write(json.dumps(pkg, indent=2));
        }
    } else {
        t0 = time.monotonic();
        (rc, out) = run_pm(["install"], os.environ["PROBE_DIR"], capture=True);
        print(f"HEAD_RC={rc} HEAD_SECONDS={round(time.monotonic() - t0, 1)}");
        print(out[-1500:]);
    }
}
EOF

cd "${WS}"
BUN="$(PROBE_ACTION=bun jac run driver.jac | sed -n 's/^BUN=//p' | tail -1)"
PROBE_ACTION=package PROBE_DIR="${WS}/project" jac run driver.jac
echo "### bun ${BUN} ($("${BUN}" --version)); package.json:"
cat "${WS}/project/package.json"

if [ "${VARIANT}" = "bun1314" ]; then
    curl -fsSL -o "${WS}/bun.zip" https://github.com/oven-sh/bun/releases/download/bun-v1.3.14/bun-linux-x64.zip
    unzip -q -o "${WS}/bun.zip" -d "${WS}/bun1314"
    BUN="${WS}/bun1314/bun-linux-x64/bun"
    export BUN_CONFIG_HTTP_IDLE_TIMEOUT=30
    echo "### using bun $("${BUN}" --version) with BUN_CONFIG_HTTP_IDLE_TIMEOUT=30"
fi

if [ "${SCENARIO}" != "direct" ]; then
    python3 "${WS}/proxy.py" "${SCENARIO}" "${TARGET}" "${PORT}" 2> "${WS}/proxy.log" &
    PROXY=$!
    sleep 2
    export BUN_CONFIG_REGISTRY="http://127.0.0.1:${PORT}/"
fi

attempt() {
    rm -rf "${WS}/project/node_modules" "${WS}/project/bun.lock" "${WS}/cache"
    export BUN_INSTALL_CACHE_DIR="${WS}/cache"
    local t0 rc t1
    t0=$(date +%s)
    if [ "${VARIANT}" = "head" ]; then
        PROBE_ACTION=install PROBE_DIR="${WS}/project" jac run "${WS}/driver.jac" > "${WS}/out.txt" 2>&1
        rc=$(sed -n 's/.*HEAD_RC=\([0-9-]*\).*/\1/p' "${WS}/out.txt" | tail -1)
        rc="${rc:-crashed}"
    else
        (cd "${WS}/project" && timeout 2400 "${BUN}" install --minimum-release-age=86400) > "${WS}/out.txt" 2>&1
        rc=$?
    fi
    t1=$(date +%s)
    echo "### RESULT variant=${VARIANT} scenario=${SCENARIO} rc=${rc} seconds=$((t1 - t0))"
    echo "### RESULT variant=${VARIANT} scenario=${SCENARIO} rc=${rc} seconds=$((t1 - t0))" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
    tail -40 "${WS}/out.txt"
}

runs=1
[ "${SCENARIO}" = "direct" ] && runs=3
for _ in $(seq 1 "${runs}"); do
    attempt
done

if [ -n "${PROXY:-}" ]; then
    echo "### proxy log"
    cat "${WS}/proxy.log"
    kill "${PROXY}" 2>/dev/null
fi
exit 0
