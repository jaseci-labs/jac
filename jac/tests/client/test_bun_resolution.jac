"""Bun is an artifact the router resolves: the sealed image's, the checkout's
(fetched by `jac native build bun`) or the kit's, each accepted only when it is
the pinned version, read from its record or, with no record, asked of the
binary. Nothing scans PATH."""

import json;
import os;
import from tempfile { TemporaryDirectory }
import from jaclang.artifacts.model { Source }
import from jaclang.client.js_runtime {
    BUN_VERSION,
    RECORD_SUFFIX,
    _probe_bun,
    write_bun_record
}

def _fake_bun(directory: str, reports: str = "") -> str {
    path = os.path.join(directory, "bun");
    with open(path, "w") as f {
        f.write(f"#!/bin/sh\necho {reports}\n" if reports else "#!/bin/sh\nexit 0\n");
    }
    return path;
}

test "a bun carrying the pinned version's record is current, and made executable" {
    with TemporaryDirectory() as td {
        bun = _fake_bun(td);
        write_bun_record(bun);
        found = _probe_bun(bun, Source.CHECKOUT);
        assert found.found is not None and found.found.path == bun;
        assert os.access(bun, os.X_OK);
    }
}

test "a bun of another or unknown version is stale" {
    with TemporaryDirectory() as td {
        bun = _fake_bun(td);
        unrecorded = _probe_bun(bun, Source.CHECKOUT);
        assert unrecorded.found is None and "unknown version" in unrecorded.drift[0];
        with open(bun + RECORD_SUFFIX, "w") as f {
            json.dump({"version": "0.0.1"}, f);
        }
        old = _probe_bun(bun, Source.CHECKOUT);
        assert old.found is None and BUN_VERSION in old.drift[0];
    }
}

test "a missing bun is missing" {
    with TemporaryDirectory() as td {
        assert _probe_bun(os.path.join(td, "bun"), Source.CHECKOUT).absent;
    }
}


test "a bun with no record is current when the binary reports the pinned version" {
    with TemporaryDirectory() as td {
        bun = _fake_bun(td, reports=BUN_VERSION);
        found = _probe_bun(bun, Source.KIT);
        assert found.found is not None and found.found.path == bun;
        assert not os.path.exists(bun + RECORD_SUFFIX);
    }
}


test "a bun with no record that reports another version is stale and names it" {
    with TemporaryDirectory() as td {
        bun = _fake_bun(td, reports="1.2.0");
        stale = _probe_bun(bun, Source.KIT);
        assert stale.found is None and "bun 1.2.0 is not the pinned" in stale.drift[0];
    }
}


test "a bun recorded at another version is rejected without touching its permissions" {
    with TemporaryDirectory() as td {
        bun = _fake_bun(td);
        os.chmod(bun, 0o644);
        with open(bun + RECORD_SUFFIX, "w") as f {
            json.dump({"version": "0.0.1"}, f);
        }
        stale = _probe_bun(bun, Source.CHECKOUT);
        assert stale.found is None and "bun 0.0.1 is not the pinned" in stale.drift[0];
        assert not os.access(bun, os.X_OK);
    }
}


test "a bun whose permissions cannot be repaired is unusable, not an error" {
    import from unittest.mock { patch }
    with TemporaryDirectory() as td {
        bun = _fake_bun(td);
        os.chmod(bun, 0o644);
        write_bun_record(bun);
        with patch(
            "jaclang.client.js_runtime.os.chmod",
            side_effect=PermissionError("not owner")
        ) {
            stale = _probe_bun(bun, Source.CHECKOUT);
        }
        assert stale.found is None and "not executable" in stale.drift[0];
    }
}


test "run_pm gives install and add the project's minimum release age and nothing else" {
    import from unittest.mock { patch }
    import from jaclang.client { js_runtime }
    ran: list[tuple[list[str], (str | None)]] = [];
    def child(argv: list[str], **kwargs: any) -> any {
        bunfig = os.path.join(kwargs["cwd"], "bunfig.toml");
        ran.append((argv, open(bunfig).read() if os.path.exists(bunfig) else None));
        class _Done {
            has returncode: int = 0;

            def communicate(
                self: _Done, timeout: (float | None) = None
            ) -> tuple[str, str] {
                return ("out", "");
            }
        }
        return _Done();
    }
    with TemporaryDirectory() as td {
        with open(os.path.join(td, "jac.toml"), "w") as f {
            f.write(
                '[project]\nname = "p"\n\n[client.npm]\nmin_release_age_days = 2\n'
                'min_release_age_excludes = "react"\n'
            );
        }
        with patch.object(js_runtime, "js_runtime_path", return_value="/opt/bun"), patch(
            "subprocess.Popen", side_effect=child
        ) {
            js_runtime.run_pm(["x", "vite"], td);
            assert js_runtime.run_pm(["add", "vite"], td, capture=True) == (0, "out");
            js_runtime.run_pm(["install"], td, release_age=(0.0, []));
            assert not os.path.exists(os.path.join(td, "bunfig.toml"));
            with open(os.path.join(td, "bunfig.toml"), "w") as f {
                f.write("mine");
            }
            js_runtime.run_pm(["install"], td, release_age=(1.0, ["vite"]));
        }
        assert open(os.path.join(td, "bunfig.toml")).read() == "mine";
    }
    assert ran
        == [
            (["/opt/bun", "x", "vite"], None),
            (
                ["/opt/bun", "add", "--minimum-release-age=172800", "vite"],
                '[install]\nminimumReleaseAgeExcludes = ["react"]\n'
            ),
            (["/opt/bun", "install", "--minimum-release-age=0"], None),
            (["/opt/bun", "install", "--minimum-release-age=86400"], "mine")
        ] , ran;
}


test "run_pm kills a stalled install's process group and runs it once more" {
    import platform;
    import subprocess;
    import time;
    import from unittest.mock { patch }
    import from jaclang.client { js_runtime }
    limit = js_runtime.INSTALL_TIMEOUT_SECONDS;
    timeouts: list[(float | None)] = [];
    killed: list[int] = [];
    stalls: list[int] = [0];
    def child(argv: list[str], **kwargs: any) -> any {
        if platform.system() == "Windows" {
            group = subprocess.CREATE_NEW_PROCESS_GROUP;
            assert kwargs["creationflags"] == group , kwargs;
        } else {
            assert kwargs["start_new_session"] , kwargs;
        }
        class _Bun {
            has pid: int = 4242,
                returncode: int = 0;

            def communicate(
                self: _Bun, timeout: (float | None) = None
            ) -> tuple[str, str] {
                if killed and len(killed) == len(timeouts) and timeout is None {
                    return ("", "");
                }
                timeouts.append(timeout);
                if len(timeouts) <= stalls[0] {
                    raise subprocess.TimeoutExpired(argv, timeout);
                }
                return ("out", "");
            }
        }
        return _Bun();
    }
    with TemporaryDirectory() as td {
        with patch.object(js_runtime, "js_runtime_path", return_value="/opt/bun"), patch(
            "subprocess.Popen", side_effect=child
        ), patch.object(js_runtime, "_kill_group", side_effect=killed.append) {
            for (args, count, expected, limits) in [
                (["install"], 0, (0, "out"), [limit]),
                (["install"], 1, (0, "out"), [limit, limit]),
                (
                    ["add", "vite"],
                    2,
                    (1, f"bun add timed out twice after {limit}s"),
                    [limit, limit]
                ),
                (["x", "vite"], 0, (0, "out"), [None])
            ] {
                timeouts.clear();
                killed.clear();
                stalls[0] = count;
                got = js_runtime.run_pm(args, td, capture=True, release_age=(0.0, []));
                assert (got, timeouts, len(killed)) == (expected, limits, count) , (
                    args,
                    got,
                    timeouts,
                    killed
                );
            }
        }
    }
    if platform.system() != "Windows" {
        with TemporaryDirectory() as td {
            pids = os.path.join(td, "pids");
            script = "sleep 300 & echo $$ $! > pids; wait";
            stalled = js_runtime._run_bun(["sh", "-c", script], td, True, 1.0);
            assert stalled == (None, "") , stalled;
            alive = [int(pid) for pid in open(pids).read().split()];
            deadline = time.monotonic() + 5;
            while alive and time.monotonic() < deadline {
                alive = [
                    pid
                    for pid in alive
                    if _running(pid)
                ];
                time.sleep(0.05);
            }
            assert not alive , f"the timeout left {alive} running";
        }
    }
}


def _running(pid: int) -> bool {
    try {
        os.kill(pid, 0);
    } except ProcessLookupError {
        return False;
    }
    try {
        with open(f"/proc/{pid}/stat") as f {
            return f.read().rsplit(")", 1)[1].split()[0] != "Z";
        }
    } except OSError {
        return True;
    }
}
