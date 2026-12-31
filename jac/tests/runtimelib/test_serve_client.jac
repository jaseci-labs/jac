"""Tests for JacAPIServer using JacTestClient (port-free).

This file mirrors the tests in test_serve_client.py but uses native Jac test syntax.
"""

import io;
import json;
import logging;
import os;
import types;
import re;
import shutil;
import uuid;
import from pathlib { Path }
import from tempfile { TemporaryDirectory }
import from jaclang.data.serializer { Serializer }
import from jaclang.testing.testing { JacTestClient }

glob FIXTURES = str(Path(__file__).parent / "fixtures");

# Direct introspection follows the same explicit preparation contract as serving.
def prepare_source(path: str) {
    import from jaclang.compiler.driver.application { prepare_application }
    import from jaclang.runtime.runtime { JacRuntime as Jac }
    prepare_application(path, Jac.get_program(), str(Path(path).parent));
}


def _as_any(v: any) -> any {
    return v;
}

"""Run one execution-manager call the way a transport does: inside a request
scope of its own, on the database the process context uses."""
async def _in_request_scope(call: any) -> any {
    import from jaclang.runtime.runtime { JacRuntime as Jac }
    import from jaclang.server.request_scope { RequestScope }
    ambient = Jac.get_context();
    with RequestScope.open(ambient.base_path_dir, ambient.full_target_path) {
        return await call;
    }
}

"""Persist the system root the way server start-up does. A bare
ExecutionManager skips that step, and concurrent first calls on sessions of
their own would otherwise each try to create it."""
def _persist_system_root {
    import from jaclang.runtime.runtime { JacRuntime as Jac }
    ambient = Jac.get_context();
    assert ambient.system_root is not None;
    ambient.mem.commit();
}

"""Skip a test unless client integration is explicitly enabled.

Rendering a client page now runs the real Vite/Bun pipeline (bun + npm install
+ vite build), so these are integration tests rather than fast unit tests. They
run only when JAC_CLIENT_INTEGRATION is set (and are covered by jac-client's own
suite); core CI skips them.
"""
def _require_client_integration {
    import from jaclang.testing.requires { require_tool }
    require_tool("bun");
}

def fixture_abs_path(filename: str) -> str {
    return str((Path(FIXTURES) / filename).resolve());
}

def make_client(base_path: str) -> JacTestClient {
    return JacTestClient.from_file(
        fixture_abs_path("serve_api.jac"), base_path=base_path
    );
}

def make_imports_client(base_path: str) -> JacTestClient {
    return JacTestClient.from_file(
        fixture_abs_path("serve_api_with_imports.jac"), base_path=base_path
    );
}

def make_access_client(base_path: str) -> JacTestClient {
    return JacTestClient.from_file(
        fixture_abs_path("serve_api_access.jac"), base_path=base_path
    );
}

def make_imported_access_client(base_path: str) -> JacTestClient {
    return JacTestClient.from_file(
        fixture_abs_path("serve_api_with_access_imports.jac"), base_path=base_path
    );
}

"""Create test client for client_app.jac with isolated fixtures."""
def make_client_app_client(tmp_path: str) -> JacTestClient {
    fixtures_src = Path(fixture_abs_path("")).resolve();
    unique_id = uuid.uuid4().hex[:8];
    module_name = f"client_app_{unique_id}";
    fixtures_dest = Path(tmp_path) / module_name;
    fixtures_dest.mkdir(parents=True, exist_ok=True);
    for f in fixtures_src.`glob("*.jac") {
        if f.is_file() {
            dest_name = f.name;
            if f.name == "client_app.jac" {
                dest_name = f"{module_name}.jac";
            }
            shutil.copy(f, fixtures_dest / dest_name);
        }
    }
    return JacTestClient.from_file(
        str(fixtures_dest / f"{module_name}.jac"),
        base_path=str(fixtures_dest),
        module_name=module_name
    );
}

def make_fullstack_app_client(base_path: str) -> JacTestClient {
    return JacTestClient.from_file(
        fixture_abs_path("client_fullstack_app.jac"), base_path=base_path
    );
}

"""Create a client for the multi-file cross-boundary (Path B) app.

The entry module (`crossbound_app.jac`) opens the client but imports no server
endpoint; the endpoints live in `crossbound_server.jac` and are reached only
through the client's `sv import`. Copied into an isolated dir so relative
imports resolve.
"""
def make_crossboundary_client(tmp_path: str) -> JacTestClient {
    fixtures_src = Path(fixture_abs_path("")).resolve();
    unique_id = uuid.uuid4().hex[:8];
    # Unique entry module name so repeated runs in one process do not collide in
    # the program/module cache (mirrors make_client_app_client).
    module_name = f"crossbound_app_{unique_id}";
    dest = Path(tmp_path) / module_name;
    dest.mkdir(parents=True, exist_ok=True);
    shutil.copy(fixtures_src / "crossbound_app.jac", dest / f"{module_name}.jac");
    shutil.copy(fixtures_src / "crossbound_server.jac", dest / "crossbound_server.jac");
    with open(str(dest / "jac.toml"), "w") as tf {
        tf.write(
            "[project]\nname = \"crossbound\"\n\n[placement.pins]\n"
            "\"crossbound_server\" = \"server\"\n"
        );
    }
    shutil.copy(
        fixtures_src / "crossbound_frontend.jac", dest / "crossbound_frontend.jac"
    );
    return JacTestClient.from_file(
        str(dest / f"{module_name}.jac"), base_path=str(dest), module_name=module_name
    );
}

"""Create a client for the cl->sv *dual-role* app (#6507).

`dualrole_guestbook.jac` is reached only through the client's `sv import` (the
cl->sv load path), AND it is itself a server->server consumer: it does its own
relative `sv import from .dualrole_analytics`. Before the fix that outgoing
relative import crashed the guestbook module at load time, silently dropping its
own `sign_guestbook` / `get_guestbook` endpoints. Copied into an isolated dir so
the relative imports resolve.
"""
def make_dualrole_client(tmp_path: str) -> JacTestClient {
    fixtures_src = Path(fixture_abs_path("")).resolve();
    unique_id = uuid.uuid4().hex[:8];
    module_name = f"dualrole_app_{unique_id}";
    dest = Path(tmp_path) / module_name;
    dest.mkdir(parents=True, exist_ok=True);
    shutil.copy(fixtures_src / "dualrole_app.jac", dest / f"{module_name}.jac");
    with open(str(dest / "jac.toml"), "w") as tf {
        tf.write(
            "[project]\nname = \"dualrole\"\n\n"
            f'[apps.web]\nkind = "web-app"\nentry-point = "{module_name}"\n\n[apps.analytics]\nkind = "service"\nentry-point = "dualrole_analytics"\nroute = "/analytics"\n\n[placement.pins]\n"dualrole_guestbook" = "server"\n"dualrole_analytics" = "server"\n'
        );
    }
    for name in [
        "dualrole_frontend.jac",
        "dualrole_guestbook.jac",
        "dualrole_analytics.jac"
    ] {
        shutil.copy(fixtures_src / name, dest / name);
    }
    return JacTestClient.from_file(
        str(dest / f"{module_name}.jac"), base_path=str(dest), module_name=module_name
    );
}

"""Create a client whose cl->sv endpoint provider crashes at import (#6507).

The server module behind `do_thing` raises while executing its module body, so
the serve-side collector cannot resolve the symbol. It must log the failure
rather than silently drop the endpoint. Copied into an isolated dir.
"""
def make_failload_client(tmp_path: str) -> JacTestClient {
    fixtures_src = Path(fixture_abs_path("")).resolve();
    unique_id = uuid.uuid4().hex[:8];
    module_name = f"failload_app_{unique_id}";
    dest = Path(tmp_path) / module_name;
    dest.mkdir(parents=True, exist_ok=True);
    shutil.copy(fixtures_src / "failload_app.jac", dest / f"{module_name}.jac");
    with open(str(dest / "jac.toml"), "w") as tf {
        tf.write(
            "[project]\nname = \"failload\"\n\n[placement.pins]\n"
            "\"failload_server\" = \"server\"\n"
        );
    }
    for name in ["failload_frontend.jac", "failload_server.jac"] {
        shutil.copy(fixtures_src / name, dest / name);
    }
    return JacTestClient.from_file(
        str(dest / f"{module_name}.jac"), base_path=str(dest), module_name=module_name
    );
}

"""Create a cross-boundary client whose app lives UNDER the jaclang package root.

Same fixtures as `make_crossboundary_client`, but the entry/server/client files
are copied into a unique dir inside the jaclang package (where `jac ai --ui` and
other bundled apps live). `SelfHostCache.resolve` routes any file under
the package root to the self-host program, so the cross-boundary
interop facts land in that hub rather than `Jac.program.mod.hub` -- the exact
condition under which the serve endpoint collector missed them. Returns
`(client, cleanup_dir)`; the caller must rmtree `cleanup_dir`.
"""
def make_bundled_crossboundary_client -> tuple[any, ...] {
    import jaclang;
    jaclang_root = Path(jaclang.__file__).resolve().parent;
    fixtures_src = Path(fixture_abs_path("")).resolve();
    unique_id = uuid.uuid4().hex[:8];
    module_name = f"crossbound_bundled_{unique_id}";
    dest = jaclang_root / f"_bundled_serve_test_{unique_id}";
    dest.mkdir(parents=True, exist_ok=True);
    shutil.copy(fixtures_src / "crossbound_app.jac", dest / f"{module_name}.jac");
    shutil.copy(fixtures_src / "crossbound_server.jac", dest / "crossbound_server.jac");
    with open(str(dest / "jac.toml"), "w") as tf {
        tf.write(
            "[project]\nname = \"crossbound-bundled\"\n\n[placement.pins]\n"
            "\"crossbound_server\" = \"server\"\n"
        );
    }
    shutil.copy(
        fixtures_src / "crossbound_frontend.jac", dest / "crossbound_frontend.jac"
    );
    client = JacTestClient.from_file(
        str(dest / f"{module_name}.jac"), base_path=str(dest), module_name=module_name
    );
    return (client, str(dest));
}

"""Create a test client whose served module declares an `app` page: the served
app sits at `/`, so the root and every clean URL render the SPA shell."""
def make_spa_client(tmp_path: str) -> JacTestClient {
    fixtures_src = Path(fixture_abs_path("")).resolve();
    unique_id = uuid.uuid4().hex[:8];
    module_name = f"spa_app_{unique_id}";
    fixtures_dest = Path(tmp_path) / module_name;
    fixtures_dest.mkdir(parents=True, exist_ok=True);
    for f in fixtures_src.`glob("*.jac") {
        if f.is_file() {
            dest_name = f.name;
            if f.name == "client_app.jac" {
                dest_name = f"{module_name}.jac";
            }
            shutil.copy(f, fixtures_dest / dest_name);
        }
    }
    return JacTestClient.from_file(
        str(fixtures_dest / f"{module_name}.jac"),
        base_path=str(fixtures_dest),
        module_name=module_name
    );
}

"""Attach a StringIO handler to logger and return (buf, handler, old_level)."""
def capture_log_start(
    logger: logging.Logger, level: int = logging.DEBUG
) -> tuple[any, ...] {
    buf = io.StringIO();
    handler = logging.StreamHandler(buf);
    handler.setLevel(level);
    logger.addHandler(handler);
    old_level = logger.level;
    logger.setLevel(level);
    return (buf, handler, old_level);
}

"""Remove handler and restore logger level."""
def capture_log_stop(
    logger: logging.Logger, handler: logging.StreamHandler, old_level: int
) {
    logger.removeHandler(handler);
    logger.setLevel(old_level);
}

# =============================================================================
# TestServerClientMigrated (27 tests)
# =============================================================================
test "serve user creation" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        response = client.post(
            "/user/register",
            json={
                "identities": [{"type": "username", "value": "alice"}],
                "credential": {"type": "password", "password": "secret123"}
            }
        );
        assert response.ok;
        data = response.data;
        assert "username" in data;
        assert "token" in data;
        assert "root_id" in data;
        assert data["username"] == "alice";
        client.close();
    }
}

test "serve user login" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        # Create user
        create_response = client.post(
            "/user/register",
            json={
                "identities": [{"type": "username", "value": "bob"}],
                "credential": {"type": "password", "password": "pass456_Secure1"}
            }
        );
        create_data = create_response.data;
        # Login with correct credentials
        login_response = client.post(
            "/user/login",
            json={
                "identity": {"type": "username", "value": "bob"},
                "credential": {"type": "password", "password": "pass456_Secure1"}
            }
        );
        assert login_response.ok;
        login_data = login_response.data;
        assert "token" in login_data;
        assert login_data["username"] == "bob";
        assert login_data["root_id"] == create_data["root_id"];
        # Login with wrong password
        client.clear_auth();
        fail_response = client.post(
            "/user/login",
            json={
                "identity": {"type": "username", "value": "bob"},
                "credential": {"type": "password", "password": "wrongpass"}
            }
        );
        assert not fail_response.ok or "error" in fail_response.json();
        client.close();
    }
}

test "serve register rejects legacy payload" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        response = client.post(
            "/user/register", json={"username": "legacy", "password": "pass123_Secure1"}
        );
        assert not response.ok;
        assert response.status_code == 422;
        client.close();
    }
}

test "serve login with an unknown email identity is refused" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        response = client.post(
            "/user/login",
            json={
                "identity": {"type": "email", "value": "a@b.c"},
                "credential": {"type": "password", "password": "pass_Secure1"}
            }
        );
        assert not response.ok;
        assert response.status_code == 401;
        client.close();
    }
}

test "serve get user info success" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        # Register a new user
        register_response = client.register_user("testuser", "testpass123");
        assert register_response.ok;
        assert register_response.status_code == 201;
        register_data = register_response.data;
        assert "username" in register_data;
        assert "token" in register_data;
        assert "root_id" in register_data;
        assert register_data["username"] == "testuser";
        expected_username = register_data["username"];
        expected_token = register_data["token"];
        expected_root_id = register_data["root_id"];
        # Get user info
        info_response = client.get("/user/info");
        assert info_response.ok;
        assert info_response.status_code == 200;
        info_data = info_response.data;
        assert "username" in info_data;
        assert "token" in info_data;
        assert "root_id" in info_data;
        assert info_data["username"] == expected_username;
        assert info_data["token"] == expected_token;
        assert info_data["root_id"] == expected_root_id;
        client.close();
    }
}

test "serve get user info after login" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        register_response = client.register_user("loginuser", "loginpass456");
        assert register_response.ok;
        register_data = register_response.data;
        expected_username = register_data["username"];
        expected_root_id = register_data["root_id"];
        # Clear auth and login again
        client.clear_auth();
        login_response = client.login("loginuser", "loginpass456");
        assert login_response.ok;
        login_data = login_response.data;
        # Get user info with the login token
        info_response = client.get("/user/info");
        assert info_response.ok;
        assert info_response.status_code == 200;
        info_data = info_response.data;
        assert info_data["username"] == expected_username;
        assert info_data["username"] == login_data["username"];
        assert info_data["root_id"] == expected_root_id;
        assert info_data["root_id"] == login_data["root_id"];
        assert info_data["token"] == login_data["token"];
        client.close();
    }
}

test "serve get user info requires auth" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        client.clear_auth();
        response = client.get("/user/info");
        assert not response.ok;
        assert response.status_code == 401;
        if response.data {
            assert "error" in response.data or "message" in response.data;
        } else {
            assert "error" in response.text.lower()
                or "unauthorized" in response.text.lower();
        }
        client.close();
    }
}

test "serve get user info invalid token" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        client.set_auth_token("invalid_token_12345");
        response = client.get("/user/info");
        assert not response.ok;
        assert response.status_code == 401;
        if response.data {
            assert "error" in response.data or "message" in response.data;
        } else {
            assert "error" in response.text.lower()
                or "unauthorized" in response.text.lower();
        }
        client.close();
    }
}

test "serve get user info different users" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        # Register first user
        client.register_user("user1", "pass1_Secure1");
        user1_info_response = client.get("/user/info");
        assert user1_info_response.ok;
        user1_info = user1_info_response.data;
        user1_token = user1_info["token"];
        # Register second user
        client.clear_auth();
        client.register_user("user2", "pass2_Secure1");
        user2_info_response = client.get("/user/info");
        assert user2_info_response.ok;
        user2_info = user2_info_response.data;
        # Verify they are different users
        assert user1_info["username"] == "user1";
        assert user2_info["username"] == "user2";
        assert user1_info["root_id"] != user2_info["root_id"];
        assert user1_info["token"] != user2_info["token"];
        # Switch back to user1's token
        client.set_auth_token(user1_token);
        user1_info_again_response = client.get("/user/info");
        assert user1_info_again_response.ok;
        user1_info_again = user1_info_again_response.data;
        assert user1_info_again["username"] == "user1";
        assert user1_info_again["root_id"] == user1_info["root_id"];
        assert user1_info_again["token"] == user1_info["token"];
        client.close();
    }
}

test "serve authentication required" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        response = client.get("/user/info");
        assert not response.ok;
        assert response.status_code == 401;
        data = response.data;
        assert "error" in data;
        assert "token" in data["error"].lower();
        client.close();
    }
}

test "serve list functions" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        client.register_user("funcuser", "pass_Secure1");
        response = client.get("/functions");
        assert response.ok;
        data = response.data;
        assert "functions" in data;
        assert "add_numbers" in data["functions"];
        assert "greet" in data["functions"];
        client.close();
    }
}

test "serve get function signature" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        client.register_user("siguser", "pass_Secure1");
        response = client.get("/function/add_numbers");
        assert response.ok;
        data = response.data;
        assert "signature" in data;
        sig = data["signature"];
        assert "parameters" in sig;
        assert "a" in sig["parameters"];
        assert "b" in sig["parameters"];
        assert sig["parameters"]["a"]["required"] is True;
        assert sig["parameters"]["b"]["required"] is True;
        # Every reader of a signature sees the declared default, not its text.
        params = client.get("/function/echo_defaults").data["signature"]["parameters"];
        spec = client.get("/openapi.json").json();
        body_ref = spec["paths"]["/function/echo_defaults"]["post"]["requestBody"][
            "content"
        ]["application/json"]["schema"]["$ref"];
        props = spec["components"]["schemas"][body_ref.rsplit("/", 1)[1]]["properties"];
        for (name, declared) in [
            ("count", 5),
            ("ratio", 0.5),
            ("flag", False),
            ("title", "seed"),
            ("tags", []),
            ("limit", "inf"),
            ("grid", {"(1, 2)": "x"})
        ] {
            for shown in [params[name]["default"], props[name]["default"]] {
                assert shown == declared and type(shown) is type(declared) , (
                    f"{name}: {shown!r}"
                );
            }
        }
        assert params["note"]["default"] is None and not params["note"]["required"];
        # A variadic parameter is not a request field, so neither reader lists it.
        assert {"rest", "extra"}.isdisjoint({** params, ** props});
        client.close();
    }
}

test "serve call function" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        client.register_user("calluser", "pass_Secure1");
        # Call add_numbers
        response = client.post("/function/add_numbers", json={"a": 10, "b": 25});
        assert response.ok;
        data = response.data;
        assert "result" in data;
        assert data["result"] == 35;
        # Call greet
        response2 = client.post("/function/greet", json={"name": "World"});
        assert response2.ok;
        data2 = response2.data;
        assert "result" in data2;
        assert data2["result"] == "Hello, World!";
        # A JSON body binds a datetime from its ISO string and range-checks a u8.
        for (when, seats, status) in [
            ("2026-01-02T10:00:00", 3, 200),
            ("2026-01-02T10:00:00", 300, 422),
            ("next tuesday", 3, 422)
        ] {
            response = client.post(
                "/function/book_slot", json={"when": when, "seats": seats}
            );
            assert response.status_code == status , f"{when} {seats}: {response.json()}";
            if status == 200 {
                assert response.data["result"] == ["datetime", 3];
            }
        }
        client.close();
    }
}

test "serve call function with defaults" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        client.register_user("defuser", "pass_Secure1");
        response = client.post("/function/greet", json={});
        assert response.ok;
        data = response.data;
        assert "result" in data;
        assert data["result"] == "Hello, World!";
        # The binder used to pass str(default): flag arrived as the truthy "False",
        # and appending to tags failed on the string "[]".
        declared = {
            "count": 5,
            "ratio": 0.5,
            "flag": False,
            "title": "seed",
            "tags": ["seen"],
            "note": None,
            "hits": 1,
            "limit": "inf",
            "grid": {"(1, 2)": "x"},
            "pairs": [["seen"]],
            "unset": True
        };
        # The empty body runs twice: no call may see what another did to a default.
        for (body, changed) in [
            ({}, {}),
            ({}, {}),
            ({"flag": True, "count": 7}, {"flag": True, "count": 7}),
            ({"tags": ["sent"]}, {"tags": ["sent", "seen"]})
        ] {
            response = client.post("/function/echo_defaults", json=body);
            assert response.ok , f"{body}: {response.status_code}";
            want = {** declared, ** changed};
            got = response.data["result"];
            assert got == want , f"{body}: {got}";
            assert type(got["flag"]) is bool and type(got["count"]) is int , f"{got}";
        }
        client.close();
    }
}

test "serve list walkers" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        client.register_user("walkuser", "pass_Secure1");
        response = client.get("/walkers");
        assert response.ok;
        data = response.data;
        assert "walkers" in data;
        assert "CreateTask" in data["walkers"];
        assert "ListTasks" in data["walkers"];
        assert "CompleteTask" in data["walkers"];
        client.close();
    }
}

test "serve get walker info" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        client.register_user("infouser", "pass_Secure1");
        response = client.get("/walker/CreateTask");
        assert response.ok;
        data = response.data;
        assert "info" in data;
        info = data["info"];
        assert "fields" in info;
        assert "title" in info["fields"];
        assert "priority" in info["fields"];
        assert "_jac_spawn_node" in info["fields"];
        # Check that priority has a default
        assert info["fields"]["priority"]["required"] is False;
        assert info["fields"]["priority"]["default"] is not None;
        client.close();
    }
}

test "serve spawn walker" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        client.register_user("spawnuser", "pass_Secure1");
        # Spawn CreateTask walker
        response = client.post(
            "/walker/CreateTask", json={"title": "Test Task", "priority": 2}
        );
        assert response.ok;
        data = response.data;
        assert "result" in data or "reports" in data;
        # Get jid from response for later use
        jid = _as_any(data).get("reports", [{}])[0].get("_jac_id", "");
        # Spawn ListTasks walker to verify task was created
        response2 = client.post("/walker/ListTasks", json={});
        assert response2.ok;
        data2 = response2.data;
        assert "result" in data2 or "reports" in data2;
        rpt = _as_any(data2).get("reports", "")[0];
        assert "Test Task" in rpt[0].get("title", "");
        assert rpt[0].get("completed", False) is True;
        # Get Task node using GetTask walker
        if jid {
            response3 = client.post(f"/walker/GetTask/{jid}", json={});
            assert response3.ok;
            data3 = response3.data;
            assert "result" in data3 or "reports" in data3;
        }
        client.close();
    }
}

test "serve user isolation" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        # Create two users
        user1_response = client.post(
            "/user/register",
            json={
                "identities": [{"type": "username", "value": "user1"}],
                "credential": {"type": "password", "password": "pass1_Secure1"}
            }
        );
        user1_data = user1_response.data;
        client.clear_auth();
        user2_response = client.post(
            "/user/register",
            json={
                "identities": [{"type": "username", "value": "user2"}],
                "credential": {"type": "password", "password": "pass2_Secure1"}
            }
        );
        user2_data = user2_response.data;
        # User1 creates a task
        client.set_auth_token(user1_data["token"]);
        client.post(
            "/walker/CreateTask",
            json={"fields": {"title": "User1 Task", "priority": 1}}
        );
        # User2 creates a different task
        client.set_auth_token(user2_data["token"]);
        client.post(
            "/walker/CreateTask",
            json={"fields": {"title": "User2 Task", "priority": 2}}
        );
        # Both users should have different root IDs
        assert user1_data["root_id"] != user2_data["root_id"];
        client.close();
    }
}

test "serve invalid function" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        client.register_user("invaliduser", "pass_Secure1");
        response = client.post("/function/nonexistent", json={});
        assert not response.ok or "error" in response.json();
        client.close();
    }
}

test "serve invalid walker" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        client.register_user("invalidwalk", "pass_Secure1");
        response = client.post("/walker/NonExistentWalker", json={"fields": {}});
        assert not response.ok or "error" in response.json();
        client.close();
    }
}

test "serve root endpoint" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        response = client.get("/");
        assert response.ok;
        data = response.data;
        assert "message" in data;
        assert "endpoints" in data;
        assert "POST /user/register" in data["endpoints"];
        assert "POST /user/login" in data["endpoints"];
        assert "GET /user/info" in data["endpoints"];
        assert "GET /functions" in data["endpoints"];
        assert "GET /walkers" in data["endpoints"];
        client.close();
    }
}

test "serve root app inference follows intent not incidence" {
    import from jaclang.server.server { ModuleIntrospector }
    # Explicit config always wins, regardless of what the manifest exports.
    cfg_intro = ModuleIntrospector("serve_api", FIXTURES);
    assert cfg_intro.resolve_root_app("dashboard") == "dashboard";
    # serve_api exports a single, non-conventionally-named cl page
    # (`client_page`), reachable at /cl/client_page. That is an incidental page,
    # not a declared entry point, so it must NOT be promoted to / -- the root
    # path stays the JSON API index.
    prepare_source(fixture_abs_path("serve_api.jac"));
    api_intro = ModuleIntrospector("serve_api", FIXTURES);
    assert api_intro.resolve_root_app() == "";
    # A conventionally-named entry page (`app`) signals intent and IS inferred.
    prepare_source(fixture_abs_path("client_fullstack_app.jac"));
    app_intro = ModuleIntrospector("client_fullstack_app", FIXTURES);
    assert app_intro.resolve_root_app() == "app";
}

test "serve update username" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        create_response = client.post(
            "/user/register",
            json={
                "identities": [{"type": "username", "value": "olduser"}],
                "credential": {"type": "password", "password": "pass123_Secure1"}
            }
        );
        assert create_response.ok;
        token = create_response.data["token"];
        original_root_id = create_response.data["root_id"];
        # Update username
        client.set_auth_token(token);
        update_response = client.put(
            "/user/username",
            json={"current_username": "olduser", "new_username": "newuser"}
        );
        assert update_response.ok;
        assert update_response.data["username"] == "newuser";
        assert update_response.data["root_id"] == original_root_id;
        assert "token" in update_response.data;
        # Login with new username should work
        client.clear_auth();
        login_response = client.login("newuser", "pass123_Secure1");
        assert login_response.ok;
        assert login_response.data["username"] == "newuser";
        # Login with old username should fail
        client.clear_auth();
        old_login_response = client.login("olduser", "pass123_Secure1");
        assert not old_login_response.ok;
        client.close();
    }
}

test "serve update username requires auth" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        client.post(
            "/user/register",
            json={
                "identities": [{"type": "username", "value": "authtest"}],
                "credential": {"type": "password", "password": "pass123_Secure1"}
            }
        );
        client.clear_auth();
        response = client.put(
            "/user/username",
            json={"current_username": "authtest", "new_username": "newname"}
        );
        assert not response.ok;
        assert response.status_code == 401;
        client.close();
    }
}

test "serve update username cannot update other users" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        user1_response = client.post(
            "/user/register",
            json={
                "identities": [{"type": "username", "value": "user1"}],
                "credential": {"type": "password", "password": "pass1_Secure1"}
            }
        );
        user1_token = user1_response.data["token"];
        client.clear_auth();
        client.post(
            "/user/register",
            json={
                "identities": [{"type": "username", "value": "user2"}],
                "credential": {"type": "password", "password": "pass2_Secure1"}
            }
        );
        # User1 tries to update user2's username
        client.set_auth_token(user1_token);
        response = client.put(
            "/user/username",
            json={"current_username": "user2", "new_username": "hacked"}
        );
        assert not response.ok;
        assert response.status_code == 403;
        client.close();
    }
}

test "serve update username already exists" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        response1 = client.post(
            "/user/register",
            json={
                "identities": [{"type": "username", "value": "user_a"}],
                "credential": {"type": "password", "password": "pass1_Secure1"}
            }
        );
        token = response1.data["token"];
        client.clear_auth();
        client.post(
            "/user/register",
            json={
                "identities": [{"type": "username", "value": "user_b"}],
                "credential": {"type": "password", "password": "pass2_Secure1"}
            }
        );
        # Try to update user_a to user_b (already exists)
        client.set_auth_token(token);
        response = client.put(
            "/user/username",
            json={"current_username": "user_a", "new_username": "user_b"}
        );
        assert not response.ok;
        assert response.status_code == 400;
        client.close();
    }
}

test "serve update password" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        create_response = client.post(
            "/user/register",
            json={
                "identities": [{"type": "username", "value": "passuser"}],
                "credential": {"type": "password", "password": "oldpass_Secure1"}
            }
        );
        assert create_response.ok;
        token = create_response.data["token"];
        # Update password
        client.set_auth_token(token);
        update_response = client.put(
            "/user/password",
            json={
                "username": "passuser",
                "current_password": "oldpass_Secure1",
                "new_password": "newpass_Secure1"
            }
        );
        assert update_response.ok;
        assert update_response.data["username"] == "passuser";
        assert "message" in update_response.data;
        # Login with new password should work
        client.clear_auth();
        login_response = client.login("passuser", "newpass_Secure1");
        assert login_response.ok;
        # Login with old password should fail
        client.clear_auth();
        old_login_response = client.login("passuser", "oldpass_Secure1");
        assert not old_login_response.ok;
        client.close();
    }
}

test "serve update password requires auth" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        client.post(
            "/user/register",
            json={
                "identities": [{"type": "username", "value": "noauthpass"}],
                "credential": {"type": "password", "password": "pass123_Secure1"}
            }
        );
        client.clear_auth();
        response = client.put(
            "/user/password",
            json={
                "username": "noauthpass",
                "current_password": "pass123_Secure1",
                "new_password": "newpass_Secure1"
            }
        );
        assert not response.ok;
        assert response.status_code == 401;
        client.close();
    }
}

test "serve update password wrong current" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        create_response = client.post(
            "/user/register",
            json={
                "identities": [{"type": "username", "value": "wrongpass"}],
                "credential": {"type": "password", "password": "correctpass"}
            }
        );
        token = create_response.data["token"];
        client.set_auth_token(token);
        response = client.put(
            "/user/password",
            json={
                "username": "wrongpass",
                "current_password": "wrongpassword",
                "new_password": "newpass_Secure1"
            }
        );
        assert not response.ok;
        assert response.status_code == 400;
        client.close();
    }
}

test "serve update password cannot update other users" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        user1_response = client.post(
            "/user/register",
            json={
                "identities": [{"type": "username", "value": "pass_user1"}],
                "credential": {"type": "password", "password": "pass1_Secure1"}
            }
        );
        user1_token = user1_response.data["token"];
        client.clear_auth();
        client.post(
            "/user/register",
            json={
                "identities": [{"type": "username", "value": "pass_user2"}],
                "credential": {"type": "password", "password": "pass2_Secure1"}
            }
        );
        # User1 tries to update user2's password
        client.set_auth_token(user1_token);
        response = client.put(
            "/user/password",
            json={
                "username": "pass_user2",
                "current_password": "pass2_Secure1",
                "new_password": "hacked_Secure1"
            }
        );
        assert not response.ok;
        assert response.status_code == 403;
        client.close();
    }
}

# =============================================================================
# TestImportedFunctionsAndWalkers (1 test)
# =============================================================================
test "serve imported functions and walkers" {
    with TemporaryDirectory() as tmpdir {
        imports_client = make_imports_client(tmpdir);
        imports_client.register_user("importuser", "pass_Secure1");
        # Test listing functions - should include both local and imported
        functions_response = imports_client.get("/functions");
        assert functions_response.ok;
        functions_data = functions_response.data;
        assert "functions" in functions_data;
        functions = functions_data["functions"];
        assert "local_add" in functions , "Local function 'local_add' not found";
        assert "local_greet" in functions , "Local function 'local_greet' not found";
        assert "multiply_numbers" in functions , "Imported function 'multiply_numbers' not found";
        assert "format_message" in functions , "Imported function 'format_message' not found";
        # Test listing walkers - should include both local and imported
        walkers_response = imports_client.get("/walkers");
        assert walkers_response.ok;
        walkers_data = walkers_response.data;
        assert "walkers" in walkers_data;
        wlkrs = walkers_data["walkers"];
        assert "LocalCreateTask" in wlkrs , "Local walker 'LocalCreateTask' not found";
        assert "ImportedWalker" in wlkrs , "Imported walker 'ImportedWalker' not found";
        assert "ImportedCounter" in wlkrs , "Imported walker 'ImportedCounter' not found";
        # Test calling local function
        local_add_response = imports_client.post(
            "/function/local_add", json={"x": 5, "y": 3}
        );
        assert local_add_response.ok;
        local_add_data = local_add_response.data;
        assert "result" in local_add_data;
        assert local_add_data["result"] == 8;
        # Test calling imported function
        multiply_response = imports_client.post(
            "/function/multiply_numbers", json={"a": 4, "b": 7}
        );
        assert multiply_response.ok;
        multiply_data = multiply_response.data;
        assert "result" in multiply_data;
        assert multiply_data["result"] == 28;
        # Test calling another imported function
        format_response = imports_client.post(
            "/function/format_message", json={"prefix": "INFO", "message": "test"}
        );
        assert format_response.ok;
        format_data = format_response.data;
        assert "result" in format_data;
        assert format_data["result"] == "INFO: test";
        # Test spawning local walker
        local_walker_response = imports_client.post(
            "/walker/LocalCreateTask", json={"task_title": "My Local Task"}
        );
        assert local_walker_response.ok;
        local_walker_data = local_walker_response.data;
        assert "result" in local_walker_data or "reports" in local_walker_data;
        # Test spawning imported walker
        imported_walker_response = imports_client.post(
            "/walker/ImportedWalker", json={"item_name": "Imported Item 1"}
        );
        assert imported_walker_response.ok;
        imported_walker_data = imported_walker_response.data;
        assert "result" in imported_walker_data or "reports" in imported_walker_data;
        imports_client.close();
    }
}

# =============================================================================
# TestAccessLevels (13 tests)
# =============================================================================
test "serve public function without auth" {
    with TemporaryDirectory() as tmpdir {
        ac = make_access_client(tmpdir);
        response = ac.post("/function/public_function", json={"name": "Test"});
        assert response.ok;
        data = response.data;
        assert "result" in data;
        assert data["result"] == "Hello, Test! (public)";
        ac.close();
    }
}

test "serve public function get info without auth" {
    with TemporaryDirectory() as tmpdir {
        ac = make_access_client(tmpdir);
        response = ac.get("/function/public_function");
        assert response.ok;
        data = response.data;
        assert "signature" in data;
        assert "parameters" in data["signature"];
        ac.close();
    }
}

test "serve protected function requires auth" {
    with TemporaryDirectory() as tmpdir {
        ac = make_access_client(tmpdir);
        response = ac.post("/function/protected_function", json={"message": "test"});
        assert not response.ok;
        data = response.data;
        assert "error" in data;
        assert "Unauthorized" in data["error"];
        ac.close();
    }
}

test "serve protected function with auth" {
    with TemporaryDirectory() as tmpdir {
        ac = make_access_client(tmpdir);
        ac.register_user("authuser", "pass123_Secure1");
        response = ac.post("/function/protected_function", json={"message": "secret"});
        assert response.ok;
        data = response.data;
        assert "result" in data;
        assert data["result"] == "Protected: secret";
        ac.close();
    }
}

test "serve private function is not served without auth" {
    with TemporaryDirectory() as tmpdir {
        ac = make_access_client(tmpdir);
        response = ac.post("/function/private_function", json={"secret": "test"});
        assert not response.ok;
        assert response.status_code in (404, 405) , response.status_code;
        ac.close();
    }
}

test "serve private function is not served even with auth" {
    with TemporaryDirectory() as tmpdir {
        ac = make_access_client(tmpdir);
        ac.register_user("privuser", "pass456_Secure1");
        response = ac.post("/function/private_function", json={"secret": "topsecret"});
        assert not response.ok , ":priv is private, not an authenticated endpoint";
        assert response.status_code in (404, 405) , response.status_code;
        listing = ac.get("/functions");
        assert "private_function" not in str(listing.data);
        assert "protected_function" in str(listing.data);
        ac.close();
    }
}

test "serve public walker without auth" {
    with TemporaryDirectory() as tmpdir {
        ac = make_access_client(tmpdir);
        response = ac.post("/walker/PublicWalker", json={"message": "hello"});
        assert response.ok;
        data = response.data;
        assert "result" in data or "reports" in data;
        ac.close();
    }
}

test "serve protected walker requires auth" {
    with TemporaryDirectory() as tmpdir {
        ac = make_access_client(tmpdir);
        response = ac.post("/walker/ProtectedWalker", json={"data": "test"});
        assert not response.ok;
        data = response.data;
        assert "error" in data;
        assert "Unauthorized" in data["error"];
        ac.close();
    }
}

test "serve protected walker with auth" {
    with TemporaryDirectory() as tmpdir {
        ac = make_access_client(tmpdir);
        ac.register_user("walkuser", "pass789_Secure1");
        response = ac.post("/walker/ProtectedWalker", json={"data": "mydata"});
        assert response.ok;
        data = response.data;
        assert "result" in data or "reports" in data;
        ac.close();
    }
}

test "serve private walker is not served without auth" {
    with TemporaryDirectory() as tmpdir {
        ac = make_access_client(tmpdir);
        response = ac.post("/walker/PrivateWalker", json={"secret": "test"});
        assert not response.ok;
        assert response.status_code in (404, 405) , response.status_code;
        ac.close();
    }
}

test "serve private walker is not served even with auth" {
    with TemporaryDirectory() as tmpdir {
        ac = make_access_client(tmpdir);
        ac.register_user("privwalk", "pass000_Secure1");
        response = ac.post("/walker/PrivateWalker", json={"secret": "verysecret"});
        assert not response.ok , ":priv walkers are private, not authenticated endpoints";
        listing = ac.get("/walkers");
        assert "PrivateWalker" not in str(listing.data);
        assert "ProtectedWalker" in str(listing.data);
        ac.close();
    }
}

test "serve introspection list requires auth" {
    with TemporaryDirectory() as tmpdir {
        ac = make_access_client(tmpdir);
        response = ac.get("/user/info");
        assert not response.ok;
        assert response.status_code == 401;
        data = response.data;
        assert "error" in data;
        assert "token" in data["error"].lower();
        ac.close();
    }
}

test "serve mixed access levels" {
    with TemporaryDirectory() as tmpdir {
        ac = make_access_client(tmpdir);
        ac.register_user("mixeduser", "mixedpass");
        assert ac._auth_token is not None;
        token = str(ac._auth_token);
        # Public function without auth - should work
        ac.clear_auth();
        result1 = ac.post("/function/public_add", json={"a": 5, "b": 10});
        data1 = result1.data;
        assert "result" in data1;
        assert data1["result"] == 15;
        # Protected function without auth - should fail
        result2 = ac.post("/function/protected_function", json={"message": "test"});
        data2 = result2.data;
        assert "error" in data2;
        # Protected function with auth - should work
        ac.set_auth_token(token);
        result3 = ac.post("/function/protected_function", json={"message": "test"});
        data3 = result3.data;
        assert "result" in data3;
        # Private function with auth - not an endpoint at all
        result4 = ac.post("/function/private_function", json={"secret": "test"});
        assert not result4.ok;
        ac.close();
    }
}

# =============================================================================
# TestClientRendering (2 tests)
# =============================================================================
test "serve render client page returns html" {
    _require_client_integration();
    with TemporaryDirectory() as tmpdir {
        client = make_client_app_client(tmpdir);
        client.register_user("tester", "pass_Secure1");
        response = client.get("/cl/client_page");
        html = response.text;
        assert "<!DOCTYPE html>" in html;
        assert '<div id="root">' in html;
        assert "/static/client.js?hash=" in html;
        # Check __jac_init__ script contains expected data
        init_match = re.search(
            r'<script id="__jac_init__" type="application/json">([^<]*)</script>', html
        );
        assert init_match is not None;
        payload = json.loads(init_match.group(1)) if init_match else {};
        assert payload.get("function") == "client_page";
        # Client globals ride the compiled bundle now, not the hydration
        # payload; the value must reach the browser through the JS artifact.
        hash_match = re.search(r'/static/client\.js\?hash=([a-f0-9]+)', html);
        assert hash_match is not None;
        bundle_js = client.get(f"/static/client.js?hash={hash_match.group(1)}").text;
        assert "Runtime Test" in bundle_js;
        client.close();
    }
}

test "serve render unknown page returns error" {
    with TemporaryDirectory() as tmpdir {
        client = make_client_app_client(tmpdir);
        client.register_user("tester", "pass_Secure1");
        response = client.get("/cl/missing");
        assert not response.ok or "error" in response.text.lower();
        client.close();
    }
}

# =============================================================================
# TestFullstackClientApp (1 test)
# =============================================================================
test "serve client page html and bundle" {
    _require_client_integration();
    with TemporaryDirectory() as tmpdir {
        client = make_fullstack_app_client(tmpdir);
        response = client.get("/cl/app");
        html = response.text;
        # HTML skeleton
        assert "<!DOCTYPE html>" in html;
        assert '<div id="root">' in html;
        assert "/static/client.js?hash=" in html;
        # Hydration payload targets the right function
        init_match = re.search(
            r'<script id="__jac_init__" type="application/json">([^<]*)</script>', html
        );
        assert init_match is not None;
        payload = json.loads(init_match.group(1));
        assert payload.get("function") == "app";
        # Fetch JS bundle
        hash_match = re.search(r'/static/client\.js\?hash=([a-f0-9]+)', html);
        assert hash_match is not None;
        bundle_js = client.get(f"/static/client.js?hash={hash_match.group(1)}").text;
        # Vite emits a bundled ESM artifact (React resolved from node_modules);
        # assert the bundle was produced rather than the old inline-concat shape.
        assert bundle_js.strip();
        client.close();
    }
}

# =============================================================================
# TestCrossBoundaryEndpoints (Path B / issue 6221) (3 tests)
# =============================================================================
test "issue 6221: client-called def:pub endpoint registers without entry re-import" {
    with TemporaryDirectory() as tmpdir {
        client = make_crossboundary_client(tmpdir);
        # cross_pub is def:pub and the client calls it via `sv import`, but it is
        # NOT imported into the entry module. Whole-program detection (Path B)
        # must register it anyway, instead of the old silent 404/405.
        response = client.post("/function/cross_pub", json={});
        assert response.ok , f"cross_pub should be callable: {response.data}";
        assert response.data["result"]["msg"] == "pub-ok";
        client.close();
    }
}

test "issue 6221: cross-boundary def:protect endpoint registers but requires auth" {
    with TemporaryDirectory() as tmpdir {
        client = make_crossboundary_client(tmpdir);
        # Reached via the same `sv import`, so it registers -- but its own
        # `:protect` access level must still be honored: rejected without auth,
        # callable with auth (registered, just gated -- never auto-public).
        unauth = client.post("/function/cross_priv", json={});
        assert not unauth.ok , "cross_priv must require auth";
        client.register_user("cb_user", "pw_12345678");
        authed = client.post("/function/cross_priv", json={});
        assert authed.ok , f"cross_priv should be callable with auth: {authed.data}";
        assert authed.data["result"]["msg"] == "priv-ok";
        client.close();
    }
}

test "issue 6221: an uncalled def:pub endpoint is still served (declaration decides)" {
    with TemporaryDirectory() as tmpdir {
        client = make_crossboundary_client(tmpdir);
        # cross_orphan is def:pub: nothing calls it across the boundary and the
        # entry never imports it, but exposure is declared on the definition, not
        # inferred from callers, so it is registered like every other :pub.
        response = client.post("/function/cross_orphan", json={});
        assert response.ok , f"declared :pub must be served: {response.data}";
        assert response.data["result"]["msg"] == "orphan";
        client.close();
    }
}

test "issue 6507: cl->sv endpoint module keeps its endpoints when it is also an sv consumer" {
    with TemporaryDirectory() as tmpdir {
        client = make_dualrole_client(tmpdir);
        # `dualrole_guestbook` is reached only through the client's `sv import`
        # and ALSO does its own `sv import from .dualrole_analytics`. That single
        # outgoing relative import used to crash the module at load time, so its
        # walkers vanished (POST -> 405). Both must register and run.
        listing = client.get("/walkers");
        assert listing.ok , f"/walkers should respond: {listing.data}";
        names = listing.data["walkers"];
        assert "get_guestbook" in names , f"get_guestbook missing from {names}";
        assert "sign_guestbook" in names , f"sign_guestbook missing from {names}";
        signed = client.post("/walker/sign_guestbook", json={"name": "ada"});
        assert signed.ok , f"sign_guestbook should be callable: {signed.data}";
        got = client.post("/walker/get_guestbook", json={});
        assert got.ok , f"get_guestbook should be callable: {got.data}";
        client.close();
    }
}

test "issue 6507: a cross-boundary endpoint module that fails to import is logged, not silently dropped" {
    with TemporaryDirectory() as tmpdir {
        # Capture before building the client: the failing import happens during
        # endpoint collection at load time (inside from_file).
        logger = logging.getLogger("jaclang.serve");
        cap = capture_log_start(logger, logging.WARNING);
        buf = cap[0];
        handler = cap[1];
        old_level = cap[2];
        try {
            client = make_failload_client(tmpdir);
            # The provider module raises at import, so do_thing cannot resolve;
            # it must not be served...
            resp = client.post("/function/do_thing", json={});
            assert not resp.ok , "endpoint from a crashing module must not be callable";
            # ...and the failure must be surfaced on the log (the #6507 trap was
            # that it vanished with no error at all).
            log_text = buf.getvalue();
            assert "failload_server" in log_text , (
                f"module-load failure should be logged, got: {log_text!r}"
            );
            assert "RuntimeError" in log_text;
            client.close();
        } finally {
            capture_log_stop(logger, handler, old_level);
        }
    }
}

test "bundled app: cross-boundary def:pub endpoint registers for jaclang-bundled app" {
    # Regression for `jac ai --ui`: when the app lives under the jaclang package
    # root, its modules route to the self-host program, so the
    # cross-boundary bindings land there -- not in `Jac.program.mod.hub`. The
    # serve collector must span both hubs (`execution_hubs`); before the fix it
    # scanned only `Jac.program.mod.hub` (empty for a bundled app), so cross_pub
    # went unregistered and the client got a 404/405 instead of "pub-ok".
    bundled = make_bundled_crossboundary_client();
    client = bundled[0];
    cleanup_dir = bundled[1];
    try {
        response = client.post("/function/cross_pub", json={});
        assert response.ok , f"bundled cross_pub should be callable: {response.data}";
        assert response.data["result"]["msg"] == "pub-ok";
    } finally {
        client.close();
        shutil.rmtree(cleanup_dir, ignore_errors=True);
    }
}

# =============================================================================
# TestImportedWalkerAccessLevels (7 tests)
# =============================================================================
test "serve imported public walker without auth" {
    with TemporaryDirectory() as tmpdir {
        iac = make_imported_access_client(tmpdir);
        response = iac.post(
            "/walker/PublicImportedWalker",
            json={"message": "test from imported public walker"}
        );
        assert response.ok , f"Expected success but got: {response.data}";
        data = response.data;
        assert "result" in data or "reports" in data;
        iac.close();
    }
}

test "serve imported protected walker requires auth" {
    with TemporaryDirectory() as tmpdir {
        iac = make_imported_access_client(tmpdir);
        response = iac.post("/walker/ProtectedImportedWalker", json={"data": "test"});
        assert not response.ok;
        data = response.data;
        assert "error" in data;
        assert "Unauthorized" in data["error"];
        iac.close();
    }
}

test "serve imported protected walker with auth" {
    with TemporaryDirectory() as tmpdir {
        iac = make_imported_access_client(tmpdir);
        iac.register_user("importuser", "pass123_Secure1");
        response = iac.post(
            "/walker/ProtectedImportedWalker", json={"data": "authenticated data"}
        );
        assert response.ok;
        data = response.data;
        assert "result" in data or "reports" in data;
        iac.close();
    }
}

test "serve imported plain walker is private and not served" {
    with TemporaryDirectory() as tmpdir {
        iac = make_imported_access_client(tmpdir);
        response = iac.post("/walker/DefaultImportedWalker", json={"value": 100});
        assert not response.ok;
        assert response.status_code in (404, 405) , f"plain walker must not be served: {response.status_code}";
        iac.register_user("plainuser", "plainpass");
        authed = iac.post("/walker/DefaultImportedWalker", json={"value": 100});
        assert not authed.ok , f"plain walker stays unserved with auth: {authed.data}";
        iac.close();
    }
}

test "serve local public walker without auth" {
    with TemporaryDirectory() as tmpdir {
        iac = make_imported_access_client(tmpdir);
        response = iac.post("/walker/LocalPublicWalker", json={"msg": "local test"});
        assert response.ok;
        data = response.data;
        assert "result" in data or "reports" in data;
        iac.close();
    }
}

test "serve local plain walker is private and not served" {
    with TemporaryDirectory() as tmpdir {
        iac = make_imported_access_client(tmpdir);
        response = iac.post("/walker/LocalDefaultWalker", json={"msg": "test"});
        assert not response.ok;
        assert response.status_code in (404, 405) , f"plain walker must not be served: {response.status_code}";
        iac.register_user("plainuser", "plainpass");
        authed = iac.post("/walker/LocalDefaultWalker", json={"msg": "test"});
        assert not authed.ok , f"plain walker stays unserved with auth: {authed.data}";
        iac.close();
    }
}

test "serve mixed local and imported access" {
    with TemporaryDirectory() as tmpdir {
        iac = make_imported_access_client(tmpdir);
        iac.register_user("mixeduser", "mixedpass");
        assert iac._auth_token is not None;
        token = str(iac._auth_token);
        # Imported public walker without auth - should work
        iac.clear_auth();
        result1 = iac.post(
            "/walker/PublicImportedWalker", json={"message": "public test"}
        );
        assert result1.ok , f"Imported public walker should work without auth: {result1.data}";
        # Local public walker without auth - should work
        result2 = iac.post(
            "/walker/LocalPublicWalker", json={"msg": "local public test"}
        );
        assert result2.ok , f"Local public walker should work without auth: {result2.data}";
        # Imported protected walker without auth - should fail
        result3 = iac.post("/walker/ProtectedImportedWalker", json={"data": "test"});
        assert not result3.ok , "Imported protected walker should require auth";
        # Local default walker without auth - should fail
        result4 = iac.post("/walker/LocalDefaultWalker", json={"msg": "test"});
        assert not result4.ok , "Local default walker should require auth";
        # With auth, all walkers should work
        iac.set_auth_token(token);
        result5 = iac.post(
            "/walker/ProtectedImportedWalker", json={"data": "auth test"}
        );
        assert result5.ok , f"Imported protected walker should work with auth: {result5.data}";
        result6 = iac.post("/walker/DefaultImportedWalker", json={"value": 42});
        assert not result6.ok , f"Imported plain walker is private even with auth: {result6.data}";
        result7 = iac.post("/walker/LocalDefaultWalker", json={"msg": "auth test"});
        assert not result7.ok , f"Local plain walker is private even with auth: {result7.data}";
        iac.close();
    }
}

# =============================================================================
# TestImportedFunctionAccessLevels (7 tests)
# =============================================================================
test "serve imported public function without auth" {
    with TemporaryDirectory() as tmpdir {
        iac = make_imported_access_client(tmpdir);
        response = iac.post("/function/publicImportedFunc", json={});
        assert response.ok , f"Expected success but got: {response.data}";
        data = response.data;
        assert "result" in data;
        assert data["result"]["auth_required"] is False;
        iac.close();
    }
}

test "serve imported protected function requires auth" {
    with TemporaryDirectory() as tmpdir {
        iac = make_imported_access_client(tmpdir);
        response = iac.post("/function/protectedImportedFunc", json={});
        assert not response.ok;
        data = response.data;
        assert "error" in data;
        assert "Unauthorized" in data["error"];
        iac.close();
    }
}

test "serve imported protected function with auth" {
    with TemporaryDirectory() as tmpdir {
        iac = make_imported_access_client(tmpdir);
        iac.register_user("importfuncuser", "pass123_Secure1");
        response = iac.post("/function/protectedImportedFunc", json={});
        assert response.ok;
        data = response.data;
        assert "result" in data;
        assert data["result"]["auth_required"] is True;
        iac.close();
    }
}

test "serve imported plain function is private and not served" {
    with TemporaryDirectory() as tmpdir {
        iac = make_imported_access_client(tmpdir);
        response = iac.post("/function/defaultImportedFunc", json={});
        assert not response.ok;
        assert response.status_code in (404, 405) , f"plain function must not be served: {response.status_code}";
        iac.register_user("plainuser", "plainpass");
        authed = iac.post("/function/defaultImportedFunc", json={});
        assert not authed.ok , f"plain function stays unserved with auth: {authed.data}";
        iac.close();
    }
}

test "serve local public function without auth" {
    with TemporaryDirectory() as tmpdir {
        iac = make_imported_access_client(tmpdir);
        response = iac.post("/function/localPublicFunc", json={});
        assert response.ok;
        data = response.data;
        assert "result" in data;
        iac.close();
    }
}

test "serve local plain function is private and not served" {
    with TemporaryDirectory() as tmpdir {
        iac = make_imported_access_client(tmpdir);
        response = iac.post("/function/localDefaultFunc", json={});
        assert not response.ok;
        assert response.status_code in (404, 405) , f"plain function must not be served: {response.status_code}";
        iac.register_user("plainuser", "plainpass");
        authed = iac.post("/function/localDefaultFunc", json={});
        assert not authed.ok , f"plain function stays unserved with auth: {authed.data}";
        iac.close();
    }
}

test "serve mixed local and imported function access" {
    with TemporaryDirectory() as tmpdir {
        iac = make_imported_access_client(tmpdir);
        iac.register_user("mixedfuncuser", "mixedpass");
        assert iac._auth_token is not None;
        token = str(iac._auth_token);
        # Imported public function without auth - should work
        iac.clear_auth();
        result1 = iac.post("/function/publicImportedFunc", json={});
        assert result1.ok , f"Imported public function should work without auth: {result1.data}";
        # Local public function without auth - should work
        result2 = iac.post("/function/localPublicFunc", json={});
        assert result2.ok , f"Local public function should work without auth: {result2.data}";
        # Imported protected function without auth - should fail
        result3 = iac.post("/function/protectedImportedFunc", json={});
        assert not result3.ok , "Imported protected function should require auth";
        # Local default function without auth - should fail
        result4 = iac.post("/function/localDefaultFunc", json={});
        assert not result4.ok , "Local default function should require auth";
        # With auth, all functions should work
        iac.set_auth_token(token);
        result5 = iac.post("/function/protectedImportedFunc", json={});
        assert result5.ok , f"Imported protected function should work with auth: {result5.data}";
        result6 = iac.post("/function/defaultImportedFunc", json={});
        assert not result6.ok , f"Imported plain function is private even with auth: {result6.data}";
        result7 = iac.post("/function/localDefaultFunc", json={});
        assert not result7.ok , f"Local plain function is private even with auth: {result7.data}";
        iac.close();
    }
}

# =============================================================================
# TestSPACatchAll (7 tests)
# =============================================================================
test "serve spa catchall serves html for clean urls" {
    _require_client_integration();
    with TemporaryDirectory() as tmpdir {
        spa = make_spa_client(tmpdir);
        response = spa.get("/about");
        assert response.ok;
        assert response.status_code == 200;
        html = response.text;
        assert "<!DOCTYPE html>" in html;
        assert '<div id="root">' in html;
        assert "/static/client.js?hash=" in html;
        spa.close();
    }
}

test "serve spa catchall root serves html" {
    _require_client_integration();
    with TemporaryDirectory() as tmpdir {
        spa = make_spa_client(tmpdir);
        response = spa.get("/");
        assert response.ok;
        html = response.text;
        assert "<!DOCTYPE html>" in html;
        assert '<div id="root">' in html;
        spa.close();
    }
}

test "serve spa catchall nested path" {
    _require_client_integration();
    with TemporaryDirectory() as tmpdir {
        spa = make_spa_client(tmpdir);
        response = spa.get("/dashboard/settings");
        assert response.ok;
        html = response.text;
        assert "<!DOCTYPE html>" in html;
        spa.close();
    }
}

test "serve spa catchall api paths unaffected" {
    with TemporaryDirectory() as tmpdir {
        spa = make_spa_client(tmpdir);
        functions_response = spa.get("/functions");
        assert functions_response.ok;
        data = functions_response.data;
        assert "functions" in data;
        walkers_response = spa.get("/walkers");
        assert walkers_response.ok;
        data = walkers_response.data;
        assert "walkers" in data;
        spa.close();
    }
}

test "serve spa catchall cl route still works" {
    _require_client_integration();
    with TemporaryDirectory() as tmpdir {
        spa = make_spa_client(tmpdir);
        response = spa.get("/cl/client_page");
        assert response.ok;
        html = response.text;
        assert "<!DOCTYPE html>" in html;
        assert '<div id="root">' in html;
        spa.close();
    }
}

test "serve spa catchall static files unaffected" {
    with TemporaryDirectory() as tmpdir {
        spa = make_spa_client(tmpdir);
        response = spa.get("/static/nonexistent.js");
        assert not response.ok;
        spa.close();
    }
}

test "serve unknown path returns 404 without base route app" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        response = client.get("/some-unknown-path");
        assert not response.ok;
        data = response.data;
        assert "error" in data;
        client.close();
    }
}

# =============================================================================
# TestSyncAccessControl (1 test)
# =============================================================================
test "serve sync skips write access check on unchanged anchors" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        client.register_user("syncuser", "pass_Secure1");
        # Simulate server-restart conditions
        import from jaclang.runtime.runtime { JacRuntimeInterface as Jac }
        ctx = Jac.get_context();
        sys_root = ctx.system_root;
        sys_root.persistent = True;
        # Simulate a post-restart state: anchor has been through a
        # serialize/deserialize round-trip, so its hash matches its canonical
        # form on disk. l3.put() re-persists with the same canonical form,
        # so a subsequent sync() should detect no drift and skip the
        # write-access check.
        import from typing { cast }
        import from jaclang.server.session { RowState, Session }
        serialized = cast(dict, Serializer.serialize(sys_root, include_type=True));
        sys_root_copy = Serializer.deserialize(serialized);
        if sys_root_copy is not None {
            sys_root.__dict__.update(sys_root_copy.__dict__);
        }
        sys_root.persistent = True;
        sys_root.hash = Serializer.stored_hash(sys_root);
        # Seed the session exactly as a load would: identity-mapped, flushed
        # hash recorded, not dirty -- i.e. an unchanged anchor.
        sess = cast(Session, ctx.mem);
        sys_root_id = sys_root.ensure_id();
        sess.__mem__[sys_root_id] = sys_root;
        sess._rows.loaded(sys_root_id, RowState(hash=sys_root.hash, version=0));
        sess._dirty.pop(sys_root_id, None);
        # Capture logs
        logger = logging.getLogger("jaclang.runtime.runtime");
        cap = capture_log_start(logger);
        buf = cap[0];
        handler = cap[1];
        old_level = cap[2];
        try {
            client.post(
                "/walker/CreateTask", json={"title": "Sync Test", "priority": 1}
            );
            client.post("/walker/ListTasks", json={});
        } finally {
            capture_log_stop(logger, handler, old_level);
        }
        assert "Current root doesn't have write access" not in buf.getvalue() , "Session.flush() should not check write access on unchanged anchors";
        client.close();
    }
}

test "serve blocking sync walkers run concurrently via to_thread" {
    import asyncio;
    import from time { time }
    import from jaclang.runtime.runtime { JacRuntimeInterface as Jac }
    import from jaclang.server.server {
        ExecutionManager,
        UserManager,
        ModuleIntrospector
    }

    with TemporaryDirectory() as tmpdir {
        # Load the blocking IO fixture
        jac_file = fixture_abs_path("serve_blocking_io.jac");
        introspector = ModuleIntrospector(
            module_name="serve_blocking_io", base_path=str(Path(jac_file).parent)
        );
        prepare_source(jac_file);
        introspector.load();
        walkers = introspector.get_walkers();
        assert "slow_blocking" in walkers , "slow_blocking walker not found";
        walker_cls = walkers["slow_blocking"];
        user_mgr = UserManager(base_path=tmpdir);
        exec_mgr = ExecutionManager(base_path=tmpdir, user_manager=user_mgr);
        # Create a test user so spawn_walker can resolve a root
        user_mgr.create_internal_user("testuser", "testpass");
        _persist_system_root();
        # Each walker sleeps for 1 second. Launch 3 concurrently.
        # If they run in threads (concurrent): ~1s total.
        # If they run serially on event loop: ~3s total.
        async def run_concurrent_walkers -> float {
            start = time();
            tasks = [
                _in_request_scope(
                    exec_mgr.spawn_walker(walker_cls, {"duration": 1.0}, "testuser")
                ) for _ in range(3)
            ];
            results = await asyncio.gather(*tasks);
            elapsed = time() - start;
            # Verify all walkers completed successfully
            for r in results {
                assert "error" not in r , f"Walker failed: {r}";
            }
            return elapsed;
        }
        elapsed = asyncio.run(run_concurrent_walkers());
        # With to_thread fix: ~1s. Without: ~3s. Use 2.5s as threshold.
        assert elapsed < 2.5 , f"Blocking walkers took {elapsed:.2f}s (expected < 2.5s for concurrent execution)";
    }
}

test "a served walker's reports go to the response, not the server's stdout" {
    import asyncio;
    import io;
    import from contextlib { redirect_stdout }
    import from jaclang.server.server {
        ExecutionManager,
        UserManager,
        ModuleIntrospector
    }

    with TemporaryDirectory() as tmpdir {
        jac_file = fixture_abs_path("serve_blocking_io.jac");
        introspector = ModuleIntrospector(
            module_name="serve_blocking_io", base_path=str(Path(jac_file).parent)
        );
        prepare_source(jac_file);
        introspector.load();
        walkers = introspector.get_walkers();
        user_mgr = UserManager(base_path=tmpdir);
        exec_mgr = ExecutionManager(base_path=tmpdir, user_manager=user_mgr);
        user_mgr.create_internal_user("testuser", "testpass");
        _persist_system_root();
        served = io.StringIO();
        with redirect_stdout(served) {
            result = _as_any(
                asyncio.run(
                    _in_request_scope(
                        exec_mgr.spawn_walker(
                            walkers["slow_blocking"], {"duration": 0.0}, "testuser"
                        )
                    )
                )
            );
        }
        reports = result.get("reports") or [];
        assert reports and "duration" in reports[0] , f"report missing: {result}";
        assert "duration" not in served.getvalue() , (
            "a served request printed its report to the server's stdout, which "
            f"copies response data into the server log: {served.getvalue()[:200]!r}"
        );
    }
    script = io.StringIO();
    with redirect_stdout(script) {
        report {"printed_in": "script mode"};
    }
    assert "script mode" in script.getvalue() , (
        "with no request collecting it, a report is printed (jac run)"
    );
}

test "endpoint effect classifier follows helper calls" {
    # A walker whose only graph mutation happens inside a plain `def` helper
    # must still be classified as a writer -- otherwise the client cache is
    # never invalidated after the mutation. The classifier has to follow the
    # call into the helper to see the write.
    import from jaclang.server.server { ModuleIntrospector }

    jac_file = fixture_abs_path("serve_helper_effects.jac");
    introspector = ModuleIntrospector(
        module_name="serve_helper_effects", base_path=str(Path(jac_file).parent)
    );
    prepare_source(jac_file);
    introspector.load();
    effects = introspector._client_manifest.get("endpoint_effects", {});
    import json;
    for (identity, info) in effects.items() {
        assert json.loads(identity)
            == [info["app"], info["module"], info["kind"], info["name"]];
    }
    effects = {info["kind"] + ":" + info["name"]: info for info in effects.values()};

    assert "walker:tag_item" in effects , "tag_item should be classified";
    assert effects["walker:tag_item"]["writes"] , "tag_item mutates the graph via the _add_tag helper -- must be a writer";

    assert "walker:list_items" in effects , "list_items should be classified";
    assert not effects["walker:list_items"]["writes"] , "list_items only reports -- must be a reader";
}

test "spawn_walker_sync and spawn_walker_async dispatch to explicit paths" {
    # Verifies the explicit sync/async entrypoints on ExecutionManager work
    # standalone (not via the back-compat dispatcher). The handler seam
    # picks between these based on walker metadata.
    import asyncio;
    import from time { time }
    import from jaclang.server.server {
        ExecutionManager,
        UserManager,
        ModuleIntrospector
    }

    with TemporaryDirectory() as tmpdir {
        jac_file = fixture_abs_path("serve_blocking_io.jac");
        introspector = ModuleIntrospector(
            module_name="serve_blocking_io", base_path=str(Path(jac_file).parent)
        );
        prepare_source(jac_file);
        introspector.load();
        walker_cls = introspector.get_walkers()["slow_blocking"];
        user_mgr = UserManager(base_path=tmpdir);
        exec_mgr = ExecutionManager(base_path=tmpdir, user_manager=user_mgr);
        user_mgr.create_internal_user("testuser", "testpass");
        _persist_system_root();
        async def run -> tuple[any, ...] {
            # Explicit sync path: must still run concurrently via to_thread.
            start = time();
            tasks = [
                _in_request_scope(
                    exec_mgr.spawn_walker_sync(
                        walker_cls, {"duration": 0.5}, "testuser"
                    )
                ) for _ in range(3)
            ];
            results = await asyncio.gather(*tasks);
            sync_elapsed = time() - start;
            for r in results {
                assert "error" not in r , f"sync walker failed: {r}";
            }
            return (sync_elapsed, results);
        }
        (sync_elapsed, results) = asyncio.run(run());
        assert sync_elapsed < 1.5 , f"spawn_walker_sync not concurrent: {sync_elapsed:.2f}s";
        assert len(results) == 3 , "expected 3 results";
    }
}

test "concurrent async walkers run concurrently end-to-end" {
    # Direct response to amadolid's `async_long_cpu_process` observation:
    # before end-to-end async wiring, concurrent async walkers all returned
    # at the same time because the post-walker Jac.commit() ran sync on the
    # event loop. With Jac.acommit + async context setup, they interleave
    # through their awaits (asyncio.sleep) and finish concurrently.
    import asyncio;
    import from time { time }
    import from jaclang.server.server {
        ExecutionManager,
        UserManager,
        ModuleIntrospector
    }

    with TemporaryDirectory() as tmpdir {
        jac_file = fixture_abs_path("serve_blocking_io.jac");
        introspector = ModuleIntrospector(
            module_name="serve_blocking_io", base_path=str(Path(jac_file).parent)
        );
        prepare_source(jac_file);
        introspector.load();
        walker_cls = introspector.get_walkers()["slow_async"];
        assert getattr(walker_cls, "__jac_async__", False) , "slow_async walker must be async";
        user_mgr = UserManager(base_path=tmpdir);
        exec_mgr = ExecutionManager(base_path=tmpdir, user_manager=user_mgr);
        user_mgr.create_internal_user("testuser", "testpass");
        _persist_system_root();
        async def run -> float {
            start = time();
            tasks = [
                _in_request_scope(
                    exec_mgr.spawn_walker_async(
                        walker_cls, {"duration": 0.5}, "testuser"
                    )
                ) for _ in range(3)
            ];
            results = await asyncio.gather(*tasks);
            for r in results {
                assert "error" not in r , f"async walker failed: {r}";
            }
            return time() - start;
        }
        elapsed = asyncio.run(run());
        # 3 concurrent sleep(0.5) async walkers on the event loop: ~0.5s.
        # If commit or context setup blocked the loop: 3*0.5 = ~1.5s.
        assert elapsed < 1.2 , f"async walkers serialized on commit/setup: {elapsed:.2f}s (expected < 1.2s)";
    }
}

test "Session async mirrors (aget/aput/adelete/ahas/acommit) work" {
    # Every Memory backend gets async mirrors by default.
    # This verifies the impls round-trip correctly for both the volatile
    # (store-less) and Postgres-backed session.
    import asyncio;
    import from jaclang.runtime.archetype { NodeAnchor, Root }
    import from jaclang.server.session { Session }
    import from uuid { uuid4 }

    with TemporaryDirectory() as tmpdir {
        # Store-less session (pure in-memory).
        vol = Session();
        anchor = NodeAnchor(archetype=Root(), edges=[]);
        aid = anchor.ensure_id();
        async def exercise_volatile -> bool {
            await vol.aput(anchor);
            assert await vol.ahas(aid);
            got = await vol.aget(aid);
            assert got is anchor;
            await vol.acommit(anchor);
            await vol.adelete(aid);
            assert not await vol.ahas(aid);
            return True;
        }
        assert asyncio.run(exercise_volatile());
        # Postgres-backed session on the project database.
        sess = Session(base_path=tmpdir);
        persist_anchor = NodeAnchor(archetype=Root(), edges=[]);
        persist_anchor.persistent = True;
        pid = persist_anchor.ensure_id();
        async def exercise_store -> bool {
            await sess.aput(persist_anchor);
            assert await sess.ahas(pid);
            got = await sess.aget(pid);
            assert got is not None;
            assert got.id == pid;
            await sess.acommit(persist_anchor);
            await sess.adelete(pid);
            return True;
        }
        assert asyncio.run(exercise_store());
        sess.close();
    }
}

test "Session concurrent commits from worker threads do not race" {
    # Regression guard for racing commits on one shared session.
    #
    # When sync walkers finish, Jac.acommit offloads Session.commit()
    # to a worker thread. Multiple concurrent walker calls from one user
    # can share one Session and therefore one store connection; two
    # racing flush/commit cycles must not interleave on it. The
    # session-level RLock serializes put/flush/commit; this test drives
    # many concurrent commits and asserts both (a) no exceptions
    # propagate and (b) every anchor reads back cleanly from a fresh
    # session over the same project database.
    import asyncio;
    import os;
    import from uuid { uuid4 }
    import from jaclang.runtime.archetype { NodeAnchor, Root }
    import from jaclang.server.session { Session }

    with TemporaryDirectory() as tmpdir {
        mem = Session(base_path=tmpdir);
        n_threads = 32;
        # Pre-build anchor ids on the main thread so the assertion loop
        # below knows exactly what to expect.
        anchor_ids = [uuid4() for _ in range(n_threads)];
        def worker(idx: int) {
            a = NodeAnchor(archetype=Root(), edges=[]);
            a.id = anchor_ids[idx];
            a.persistent = True;
            mem.put(a);
            mem.commit(a);
        }
        async def run_concurrent {
            await asyncio.gather(
                *[asyncio.to_thread(worker, i) for i in range(n_threads)]
            );
        }
        asyncio.run(run_concurrent());
        # A fresh session reads through the store, bypassing the writer's
        # identity map, so this genuinely exercises the committed rows.
        reader = Session(base_path=tmpdir);
        for id in anchor_ids {
            got = reader.get(id);
            assert got is not None , f"anchor {id} missing after concurrent commit";
        }
        reader.close();
        mem.close();
    }
}

test "CallState.reports is thread-safe (sync walker worker threads put safely)" {
    # Sync walkers run inside asyncio.to_thread; their `report` statements
    # call log_report from a worker thread, which calls put_nowait on
    # CallState.reports. asyncio.Queue.put_nowait is not safe to call from
    # a non-event-loop thread (its internal Future wakeup path relies on
    # loop-affine state). The production flow "works" only because the
    # drain runs strictly after the walker joins, so no getter is ever
    # waiting - but that is a latent invariant. Use a thread-safe queue
    # so the type itself documents and enforces cross-thread put.
    import asyncio;
    import from jaclang.runtime.context { CallState }

    call_state = CallState();

    # Type guard - fails today (asyncio.Queue), passes after fix.
    assert not isinstance(call_state.reports, asyncio.Queue) , (
        "CallState.reports must not be an asyncio.Queue: put_nowait from "
        "a worker thread is thread-unsafe. Use queue.Queue (or another "
        "thread-safe primitive) so sync-walker log_report calls are correct "
        "by construction, not by relying on drain-after-join ordering."
    );

    # Behavioral guard - the invariant we want preserved after the fix:
    # many worker threads put concurrently, event loop drains afterward,
    # no lost or duplicated reports.
    total_threads = 50;
    items_per_thread = 100;
    expected_count = total_threads * items_per_thread;

    received: list[any] = [];

    def worker(tid: int) {
        for i in range(items_per_thread) {
            call_state.reports.put_nowait((tid, i));
        }
    }

    async def run_and_drain -> int {
        tasks = [asyncio.to_thread(worker, tid) for tid in range(total_threads)];
        await asyncio.gather(*tasks);
        call_state.reports.put_nowait(call_state._sentinel);
        while True {
            try {
                item = call_state.reports.get_nowait();
            } except Exception {
                break;
            }
            if item is call_state._sentinel {
                break;
            }
            received.append(item);
        }
        return len(received);
    }

    count = asyncio.run(run_and_drain());
    assert count == expected_count , (
        f"Expected {expected_count} reports from {total_threads} concurrent "
        f"worker threads, got {count}"
    );
    expected_set = {
        (t, i) for t in range(total_threads) for i in range(items_per_thread)
    };
    missing = len(expected_set - set(received));
    extra = len(set(received) - expected_set);
    assert set(received) == expected_set , (
        f"Report set mismatch. Missing: {missing}, extra: {extra}"
    );
}

test "concurrent multi-user requests do not race on ctx.user_root" {
    # Regression guard for per-request ExecutionContext isolation.
    #
    # Before the fix, the server mutated `ctx.user_root` directly on the
    # process-global ExecutionContext. Under N concurrent requests from
    # *different* users, the `await ctx.aset_user_root(...)` calls
    # interleave on the event loop and the last writer wins - so an
    # in-flight walker launched by user A could end up executing against
    # user B's root. This test would fail in that world.
    #
    # With per-request context forking (each request pushes its own
    # ExecutionContext into the `_request_context` ContextVar), each
    # asyncio Task gets a task-local view, so the start/end user_root
    # observed inside a walker must match the user that spawned it.
    import asyncio;
    import from jaclang.server.server {
        ExecutionManager,
        UserManager,
        ModuleIntrospector
    }

    with TemporaryDirectory() as tmpdir {
        jac_file = fixture_abs_path("serve_blocking_io.jac");
        introspector = ModuleIntrospector(
            module_name="serve_blocking_io", base_path=str(Path(jac_file).parent)
        );
        prepare_source(jac_file);
        introspector.load();
        walkers = introspector.get_walkers();
        async_walker = walkers["whoami_async"];
        sync_walker = walkers["whoami_sync"];
        user_mgr = UserManager(base_path=tmpdir);
        exec_mgr = ExecutionManager(base_path=tmpdir, user_manager=user_mgr);
        # Three distinct users with distinct roots.
        users = [f"user_{i}" for i in range(3)];
        root_ids = {};
        for uname in users {
            info = user_mgr.create_internal_user(uname, "pw");
            root_ids[uname] = info["root_id"];
        }
        # Sanity: each user got a unique root.
        assert len(set(root_ids.values())) == 3;
        _persist_system_root();
        async def run_probe(walker_cls: any) -> list[any] {
            tasks = [
                _in_request_scope(
                    exec_mgr.spawn_walker(walker_cls, {"sleep_s": 0.1}, uname)
                ) for uname in users
            ];
            gathered = await asyncio.gather(*tasks);
            return _as_any(gathered);
        }
        # Async walker path - most sensitive: the await inside the walker
        # guarantees interleaving at the point a shared-ctx bug would
        # manifest. Each task must still observe its own user_root.
        async_results = _as_any(asyncio.run(run_probe(async_walker)));
        for (uname, result) in zip(users, async_results) {
            assert "error" not in result , f"async whoami failed for {uname}: {result}";
            reports = result["reports"];
            assert len(reports) == 1 , f"expected 1 report, got {reports}";
            got = reports[0];
            expected = root_ids[uname];
            assert got["start_root_id"] == expected , (
                f"async: {uname} saw start_root_id={got['start_root_id']}, "
                f"expected {expected} - ctx.user_root race regression"
            );
            assert got["end_root_id"] == expected , (
                f"async: {uname} saw end_root_id={got['end_root_id']} after "
                f"await, expected {expected} - another request overwrote "
                f"user_root during the await"
            );
        }
        # Sync walker path - proves isolation propagates across the
        # asyncio.to_thread boundary (ContextVars copy into the worker).
        sync_results = _as_any(asyncio.run(run_probe(sync_walker)));
        for (uname, result) in zip(users, sync_results) {
            assert "error" not in result , f"sync whoami failed for {uname}: {result}";
            reports = result["reports"];
            assert len(reports) == 1;
            got = reports[0];
            expected = root_ids[uname];
            assert got["start_root_id"] == expected , (
                f"sync: {uname} saw start_root_id={got['start_root_id']}, "
                f"expected {expected}"
            );
            assert got["end_root_id"] == expected , (
                f"sync: {uname} saw end_root_id={got['end_root_id']}, "
                f"expected {expected}"
            );
        }
    }
}

"""A request whose setup fails before the walker runs (here: the user's
persisted root anchor is gone from the anchor store, e.g. stale state written
by an older runtime) must fail closed with a JSON error response that names
the problem - never continue on another root, and never drop the connection
with no HTTP response at all."""
test "orphaned user root is refused with a json error instead of dropping the connection" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        reg = client.register_user("orphan_user", "pw12345_Secure1");
        assert reg.ok , f"register should succeed: {reg.text}";
        # Point the users row at a root anchor id that does not exist in the
        # anchor store, simulating a store that was reset or migrated out from
        # under the users db.
        um = client.user_manager;
        orphan = um.find_user_by_identity("orphan_user");
        assert orphan is not None;
        assert um.update_user_fields(
            str(orphan["user_id"]), {"root_id": "deadbeefdeadbeefdeadbeefdeadbeef"}
        );
        resp = client.post("/walker/CreateTask", json={"title": "x"});
        assert resp.status_code == 401 , f"expected a fail-closed error envelope, got {resp.status_code}: {resp.text}";
        body = resp.json();
        assert "error" in body , f"the body should carry an error: {resp.text}";
        # Registered users are NOT healed: silently minting a new root would
        # mask real data loss. The error names the problem instead.
        assert body["error"]["code"] == "IDENTITY_UNRESOLVABLE" , resp.text;
        assert "does not exist in the anchor store"
            in str(body["error"].get("message")) , f"error should explain the missing root anchor: {resp.text}";
        client.close();
    }
}

"""The guest account is anonymous: when its persisted root anchor is gone
from the anchor store (stale state from an older runtime), the server heals
it in place by minting a fresh guest root instead of failing every
unauthenticated request."""
test "missing guest root anchor is healed with a fresh root" {
    with TemporaryDirectory() as tmpdir {
        client = JacTestClient.from_file(
            fixture_abs_path("serve_shared_root.jac"), base_path=tmpdir
        );
        # Anonymous call creates the __guest__ user with a valid root.
        first = client.post("/walker/whereami", json={});
        assert first.ok , f"anonymous walker call should work: {first.text}";
        # Point the guest row at a root anchor that does not exist.
        um = client.user_manager;
        guest = um.find_user_by_identity("__guest__");
        assert guest is not None;
        assert um.update_user_fields(
            str(guest["user_id"]), {"root_id": "feedfacefeedfacefeedfacefeedface"}
        );
        healed = client.post("/walker/whereami", json={});
        assert healed.ok , f"guest request should heal, got {healed.status_code}: {healed.text}";
        after = um.find_user_by_identity("__guest__");
        assert after is not None;
        assert after["root_id"] != "feedfacefeedfacefeedfacefeedface" , "guest root_id should have been replaced by the heal";
        # And the healed root keeps working on subsequent requests.
        again = client.post("/walker/whereami", json={});
        assert again.ok , f"healed guest root should persist: {again.text}";
        client.close();
    }
}

"""/healthz must answer on the stdlib server: the sv sibling orchestration
polls it to decide a spawned service is up, and on k8s it doubles as the
liveness/readiness probe surface."""
test "stdlib server answers health endpoints" {
    with TemporaryDirectory() as tmpdir {
        client = make_client(tmpdir);
        for (path, status) in [
            ("/healthz", "ok"),
            ("/healthz/live", "alive"),
            ("/healthz/ready", "ready")
        ] {
            resp = client.get(path);
            assert resp.status_code == 200 , f"{path} should be 200: {resp.text}";
            assert resp.json().get("status") == status , f"{path} body: {resp.text}";
        }
        client.close();
    }
}

"""A missing bun is an environmental precondition, cheap to re-check - the
bundle layer must retry it on every request (so fetching bun fixes serving
without a restart), while genuine build failures stay memoized."""
test "ensure_bundle retries a missing-bun failure and a build error alike" {
    import from unittest.mock { MagicMock }
    import from jaclang.server.server { ModuleIntrospector }
    import from jaclang.artifacts.model { ArtifactUnavailable }
    import from jaclang.client.client_bundle { ClientBundleError }
    intro = ModuleIntrospector("serve_api", FIXTURES);
    intro._module = types.ModuleType("serve_api");
    intro._module.__file__ = fixture_abs_path("serve_api.jac");
    bun_missing = MagicMock();
    bun_missing.build.side_effect = ArtifactUnavailable("bun is not available");
    intro._bundle_builder = bun_missing;
    for _ in range(2) {
        try {
            intro.ensure_bundle();
            assert False , "ensure_bundle should raise while bun is missing";
        } except ArtifactUnavailable {}
    }
    assert bun_missing.build.call_count == 2 , "missing bun must be re-checked on every call, not memoized";

    intro2 = ModuleIntrospector("serve_api", FIXTURES);
    intro2._module = types.ModuleType("serve_api");
    intro2._module.__file__ = fixture_abs_path("serve_api.jac");
    broken = MagicMock();
    broken.build.side_effect = RuntimeError("vite exploded");
    intro2._bundle_builder = broken;
    for _ in range(2) {
        try {
            intro2.ensure_bundle();
            assert False , "ensure_bundle should raise for a broken build";
        } except ClientBundleError {}
    }
    assert broken.build.call_count == 2 , (
        "a build failure must be retried on the next call: the serving core builds "
        "at boot and keeps serving when that fails, so memoizing the error left "
        "every client page 503 until the process restarted"
    );
}

"""A deliberately slow real builder: holds each build open long enough for
other threads to pile in, then returns a distinct real bundle per call."""
obj _SlowRealBuilder {
    has hold: float = 0.4,
        calls: int = 0;

    def build(module: object, force: bool = False) -> object {
        import time;
        import from jaclang.client.client_bundle { ClientBundle }
        self.calls += 1;
        mine = self.calls;
        time.sleep(self.hold);
        return ClientBundle(
            module_name="race_probe",
            code=f"export const page = {mine};",
            client_functions=[],
            client_globals=[],
            hash=f"hash-{mine}"
        );
    }
}

test "concurrent ensure_bundle callers share one build instead of each running their own" {
    import from concurrent.futures { ThreadPoolExecutor }
    import from jaclang.server.server { ModuleIntrospector }
    intro = ModuleIntrospector("serve_api", FIXTURES);
    intro._module = types.ModuleType("serve_api");
    intro._module.__file__ = fixture_abs_path("serve_api.jac");
    builder = _SlowRealBuilder();
    intro._bundle_builder = builder;

    def _one(_i: int) -> str {
        return intro.ensure_bundle();
    }
    executor = ThreadPoolExecutor(max_workers=6);
    try {
        results = list(executor.map(_one, range(6)));
    } finally {
        executor.shutdown(`wait=True);
    }
    assert builder.calls == 1 , (
        f"the bundle was built {builder.calls} times for 6 concurrent callers; "
        "unlocked entry runs parallel builds into the same client tree"
    );
    assert set(results) == {"hash-1"} , (
        f"concurrent callers got different bundles: {sorted(set(results))}"
    );
}

test "a module reload during a build wins over the build's result" {
    import threading;
    import time;
    import from jaclang.server.server { ModuleIntrospector }
    intro = ModuleIntrospector("serve_api", FIXTURES);
    intro._module = types.ModuleType("serve_api");
    intro._module.__file__ = fixture_abs_path("serve_api.jac");
    builder = _SlowRealBuilder();
    intro._bundle_builder = builder;

    build_thread = threading.Thread(target=intro.ensure_bundle);
    build_thread.start();
    time.sleep(0.1);
    # A reload arriving mid-build (load()/_check_module_freshness path) must not
    # be overwritten when the in-flight build lands: it queues on the lock and
    # then clears, so the next request rebuilds from the new module.
    intro._invalidate_bundle();
    build_thread.join(timeout=30);
    assert not build_thread.is_alive() , "build thread never finished";

    assert intro._bundle is None , (
        "a bundle compiled from the pre-reload module survived the reload; "
        "stale client code would be served until the next restart"
    );
    assert intro.ensure_bundle() == "hash-2" , (
        "the request after the reload did not rebuild"
    );
}

glob _GRAPH_LOGIN_HARNESS: str = """
import { JSDOM } from "jsdom";

const [base, username, password] = process.argv.slice(2);
const html = await (await fetch(base + "/graph")).text();
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const until = async (ok) => { for (let i = 0; i < 400 && !ok(); i++) await sleep(25); };

// `send` replaces the body on the wire, so the server's own rejection reaches the modal.
const ROWS = [
  { name: "valid credentials", password, token: true, badge: "User Graph", error: null },
  { name: "wrong password", password: password + "x", token: false, badge: "Public Graph", error: "Invalid credentials" },
  { name: "rejected body", password, send: { username, password }, token: false, badge: "Public Graph", error: "identity is required" },
];

let failed = 0;
for (const row of ROWS) {
  const calls = [];
  const dom = new JSDOM(html, {
    url: base + "/graph",
    runScripts: "dangerously",
    beforeParse(window) {
      window.fetch = (url, init = {}) => {
        calls.push({ url, auth: (init.headers || {}).Authorization });
        const body = row.send && url.endsWith("/user/login") ? JSON.stringify(row.send) : init.body;
        return fetch(url, { ...init, body });
      };
    },
  });
  const { document, localStorage } = dom.window;
  const button = document.getElementById("login-btn");
  document.getElementById("login-username").value = username;
  document.getElementById("login-password").value = row.password;
  button.click();
  await until(() => !button.disabled);
  const errorEl = document.getElementById("login-error");
  const seen = {
    token: Boolean(localStorage.getItem("jac_token")),
    badge: document.getElementById("mode-badge").textContent,
    error: errorEl.style.display === "block" ? errorEl.textContent : null,
    authedGraph: calls.some((c) => c.url.includes("/graph/node?") && Boolean(c.auth)),
  };
  const want = { token: row.token, badge: row.badge, error: row.error, authedGraph: row.token };
  const ok = JSON.stringify(seen) === JSON.stringify(want);
  console.log((ok ? "PASS  " : "FAIL  ") + row.name + ": " + JSON.stringify(seen) + (ok ? "" : " want " + JSON.stringify(want)));
  failed += ok ? 0 : 1;
}
process.exit(failed ? 1 : 0);
""";

"""Serve settings for `base` as if JAC_SERVE_WORKERS were unset."""
def _settings_without_worker_env(
    base: str, overrides: (dict[str, any] | None) = None, config: any = None
) -> any {
    import from jaclang.server.settings { ServeSettings }
    saved = os.environ.pop("JAC_SERVE_WORKERS", None);
    try {
        return ServeSettings.load(base, overrides, config=config);
    } finally {
        if saved is not None {
            os.environ["JAC_SERVE_WORKERS"] = saved;
        }
    }
}


test "an unset worker count picks as many as fit; an explicit one is kept" {
    import from jaclang.server.settings {
        ServeSettings,
        WORKER_MEMORY_BUDGET,
        default_worker_count
    }
    budget = WORKER_MEMORY_BUDGET;
    cases = [
        (8, 64 * budget, False, True, 8, "ample memory gives one worker per core"),
        (8, 2 * budget, False, True, 2, "two budgets of memory give two workers"),
        (8, 2 * budget - 1, False, True, 1, "just under two budgets gives one"),
        (8, budget // 2, False, True, 1, "less than one budget gives one"),
        (8, 0, False, True, 1, "no free memory gives one"),
        (8, 64 * budget, True, True, 1, "a cluster pod gives one"),
        (8, 64 * budget, False, False, 1, "no fork gives one"),
        (1, 64 * budget, False, True, 1, "one core gives one")
    ];
    for (quota, headroom, clustered, can_fork, expected, why) in cases {
        got = default_worker_count(quota, headroom, clustered, can_fork);
        assert got == expected , f"{why}: expected {expected}, got {got}";
    }
    with TemporaryDirectory() as tmpdir {
        unset = _settings_without_worker_env(tmpdir, {"workers": ""});
        assert unset.workers.count_by_default;
        assert unset.workers.count >= 1;
        pinned = ServeSettings.load(tmpdir, {"workers": "3"});
        assert not pinned.workers.count_by_default;
        assert pinned.workers.count == 3;
    }
}


test "a [serve] table stands where it omits a key or a JAC_SERVE_* variable is blank" {
    import from unittest.mock { patch }
    import from jaclang.project.config { JacConfig }
    import from jaclang.server.settings { ServeConfigError }
    with TemporaryDirectory() as tmpdir {
        manifest = Path(tmpdir) / "jac.toml";
        manifest.write_text(
            '[project]\nname = "workers-unset"\n\n'
            '[serve]\nport = 9123\ngraph_enabled = false\n'
            'cors_origins = ["https://app.example"]\n'
        );
        config = JacConfig.load(manifest);
        assert config.serve.port == 9123;
        assert config.serve.workers.count == "" , (
            f"an absent worker count loaded as {config.serve.workers.count!r}"
        );
        settings = _settings_without_worker_env(tmpdir, config=config);
        assert settings.workers.count_by_default , (
            "a [serve] port pinned the app to an explicit worker count"
        );
        blank = {
            name: ""
            for name in ["JAC_SERVE_GRAPH", "JAC_SERVE_PORT", "JAC_SERVE_CORS_ORIGINS"]
        };
        with patch.dict(os.environ, blank) {
            loaded = _settings_without_worker_env(tmpdir, config=config);
        }
        seen = (loaded.graph_enabled, loaded.port, loaded.cors_origins);
        assert seen == (False, 9123, ["https://app.example"]) , (
            f"a blank JAC_SERVE_* variable overrode jac.toml: {seen}"
        );
        with patch.dict(os.environ, {"JAC_SERVE_GRAPH": "disabled"}) {
            try {
                _settings_without_worker_env(tmpdir, config=config);
                assert False , "JAC_SERVE_GRAPH=disabled was read as a boolean";
            } except ServeConfigError as refused {
                assert "JAC_SERVE_GRAPH must be true or false" in str(refused) , (
                    str(refused)
                );
            }
        }
    }
}


test "an unset worker count falls back to one worker where more would be refused" {
    import from jaclang.server.settings { ServeConfigError, ServeSettings }
    with TemporaryDirectory() as tmpdir {
        client = JacTestClient.from_file(
            fixture_abs_path("serve_shared_root.jac"), base_path=tmpdir
        );
        try {
            chosen = _settings_without_worker_env(tmpdir, {"workers": ""});
            chosen.workers.count = 4;
            chosen.dev = True;
            client.server.settings = chosen;
            client.server._validate_or_raise();
            assert chosen.workers.count == 1 , (
                f"--dev kept {chosen.workers.count} default workers"
            );
            pinned = ServeSettings.load(tmpdir, {"workers": "2"});
            pinned.dev = True;
            client.server.settings = pinned;
            refused = "";
            try {
                client.server._validate_or_raise();
            } except ServeConfigError as e {
                refused = str(e);
            }
            assert "workers = 1 for development" in refused , (
                f"an explicit count of 2 with --dev was not refused: {refused!r}"
            );
            assert pinned.workers.count == 2 , "an explicit count was lowered";
        } finally {
            client.close();
        }
    }
}


"""The stdlib server serves /graph, the explorer's /graph/node and
/graph/neighbors, and /docs, and the /graph login modal signs in against it
(#8951)."""
test "stdlib server serves graph visualizer and docs" {
    import from tests.support { js_runtime_or_none }
    import from jaclang.server.settings { ServeSettings }
    import from .react_jsdom_harness { REACT_JSDOM_DEPS, bun_install, run_harness }

    with TemporaryDirectory() as tmpdir {
        client = JacTestClient.from_file(
            fixture_abs_path("serve_shared_root.jac"), base_path=tmpdir
        );
        page = client.get("/graph");
        assert page.status_code == 200 , f"/graph: {page.status_code}";
        assert "<html" in page.text.lower() , "/graph should serve the visualizer html";
        seeded = client.post("/walker/leave_note", json={"text": "hi"});
        assert seeded.ok , f"seed walker failed: {seeded.text}";
        opened = client.get("/graph/node");
        assert opened.status_code == 200 , f"/graph/node: {opened.text}";
        assert opened.json()["root"] is True , f"/graph/node opens on the root: {opened.text}";
        page = client.get(f"/graph/neighbors?id={opened.json()['id']}");
        assert page.status_code == 200 , f"/graph/neighbors: {page.text}";
        payload = page.json();
        assert "nodes" in payload and "edges" in payload , f"payload: {page.text}";
        docs = client.get("/docs");
        assert docs.status_code == 200 , f"/docs: {docs.status_code}";
        assert "swagger-ui" in docs.text.lower() , "/docs should serve the API explorer";
        spec = client.get("/openapi.json");
        assert spec.status_code == 200 , f"/openapi.json: {spec.status_code}";
        paths = spec.json()["paths"];
        assert "/walker/leave_note" in paths , "openapi should list the module's walkers";
        assert "/user/login" in paths , "openapi should list auth endpoints";
        _require_client_integration();
        bun = js_runtime_or_none();
        assert bun is not None , "bun is on PATH but js_runtime_or_none() could not locate it";
        registered = client.register_user("graph_viewer", "pw12345678");
        assert registered.ok , f"register failed: {registered.text}";
        client.server.settings = ServeSettings.load(
            tmpdir, {"host": "127.0.0.1", "port": 0}
        );
        stop = client.server.serve_background(no_client=True);
        try {
            work = Path(tmpdir) / "graph_login";
            work.mkdir();
            bun_install(bun, work, "graph-login", {"jsdom": REACT_JSDOM_DEPS["jsdom"]});
            (work / "harness.mjs").write_text(_GRAPH_LOGIN_HARNESS, encoding="utf-8");
            run_harness(
                bun,
                work,
                [
                    f"http://127.0.0.1:{client.server.port}",
                    "graph_viewer",
                    "pw12345678"
                ],
                "graph login"
            );
        } finally {
            stop();
        }
        client.close();
    }
}

# =============================================================================
# Route-aware SPA fallback (honest 404s for paths no client route serves)
# =============================================================================
"""Write a minimal file-based routing tree into `dest`/pages for fallback tests."""
def write_routed_pages(dest: Path) {
    page_src = "def:pub View() -> JsxPage {\n    return <div>page</div>;\n}\n";
    pages = dest / "pages";
    (pages / "posts").mkdir(parents=True, exist_ok=True);
    (pages / "(auth)").mkdir(parents=True, exist_ok=True);
    (pages / "docs").mkdir(parents=True, exist_ok=True);
    (pages / "index.jac").write_text(page_src);
    (pages / "about.jac").write_text(page_src);
    (pages / "posts" / "[slug].jac").write_text(page_src);
    (pages / "(auth)" / "dashboard.jac").write_text(page_src);
    (pages / "docs" / "[...rest].jac").write_text(page_src);
    (pages / "[...notFound].jac").write_text(page_src);
}

"""The fallback answers 200 only for paths a scanned client route can serve;
everything else is an honest 404. A stale long-poll client (e.g. a docs-site
livereload tab) previously got 200 in ~3ms and busy-looped at ~300 req/s -
non-200 is what flips such clients into their backoff path."""
test "spa fallback status is route aware when pages exist" {
    import from jaclang.server.server { ModuleIntrospector }
    with TemporaryDirectory() as tmpdir {
        proj = Path(tmpdir);
        shutil.copy(fixture_abs_path("client_app.jac"), proj / "routed_app.jac");
        write_routed_pages(proj);
        if not (proj / "routed_app.jac").exists() {
            (proj / "routed_app.jac").write_text("def:pub app -> int { return 1; }\n");
        }
        prepare_source(str(proj / "routed_app.jac"));
        intro = ModuleIntrospector("routed_app", str(proj));
        assert intro.spa_fallback_status("/") == 200;
        assert intro.spa_fallback_status("/about") == 200;
        assert intro.spa_fallback_status("/about/") == 200;
        assert intro.spa_fallback_status("/posts/anything") == 200;
        assert intro.spa_fallback_status("/dashboard") == 200;
        assert intro.spa_fallback_status("/docs/a/b/c") == 200;
        assert intro.spa_fallback_status("/livereload/179920204/179926361") == 404 , f"patterns={intro._load_spa_routes()}";
        assert intro.spa_fallback_status("/no/such/route") == 404;
        assert intro.spa_fallback_status("/posts") == 404;
        assert intro.spa_fallback_status("/posts/a/b") == 404;
        assert intro.spa_fallback_status("/wp-admin") == 404;
    }
}

"""Without a pages/ directory the route table is unknowable (manual <Router>
apps declare routes in JSX), so the fallback must stay permissive."""
test "spa fallback status stays permissive without pages dir" {
    import from jaclang.server.server { ModuleIntrospector }
    intro = ModuleIntrospector("client_app", FIXTURES);
    assert intro.spa_fallback_status("/anything/at/all") == 200;
    assert intro.spa_fallback_status("/livereload/1/2") == 200;
}

"""End-to-end: the fallback handler must pass the route-aware status through
to the HTTP response while still serving the app shell (so the client-side 404
page renders). Route patterns are pinned on the introspector directly - adding
a real pages/ tree would flip the test fixture into the full project bundle
pipeline, which this suite's lightweight fixtures cannot build."""
def pin_routes(spa: JacTestClient) {
    intro = spa.server.introspector;
    intro._spa_route_patterns = ["/", "/about", "/posts/:slug"];
    intro._spa_routes_loaded = True;
}

test "serve spa fallback 404s unknown paths but still serves the app html" {
    _require_client_integration();
    with TemporaryDirectory() as tmpdir {
        spa = make_spa_client(tmpdir);
        pin_routes(spa);
        response = spa.get("/livereload/179920204/179926361");
        assert response.status_code == 404 , f"expected 404, got {response.status_code}";
        html = response.text;
        assert "<!DOCTYPE html>" in html , "404 should still serve the app shell";
        assert '<div id="root">' in html;
        spa.server.introspector._spa_route_patterns = ["/about"];
        response = spa.get("/");
        assert response.status_code == 404 , f"index-less root: expected 404, got {response.status_code}";
        assert "<!DOCTYPE html>" in response.text;
        spa.close();
    }
}

test "serve spa fallback keeps 200 for known page routes" {
    _require_client_integration();
    with TemporaryDirectory() as tmpdir {
        spa = make_spa_client(tmpdir);
        pin_routes(spa);
        response = spa.get("/posts/hello-world");
        assert response.status_code == 200 , f"expected 200, got {response.status_code}";
        assert "<!DOCTYPE html>" in response.text;
        response = spa.get("/");
        assert response.status_code == 200 , f"root with index route: expected 200, got {response.status_code}";
        response = spa.get("/nope");
        assert response.status_code == 404 , f"expected 404, got {response.status_code}";
        spa.close();
    }
}

"""The route table must follow the app across reloads: every reload path goes
through preparation followed by _load_manifest, which clears the cached patterns
so the next fallback request reads the newly prepared route table. Without the reset, a page added after first request
404s until restart and a deleted page keeps answering 200."""
test "spa fallback route table refreshes on manifest reload" {
    import from jaclang.server.server { ModuleIntrospector }
    with TemporaryDirectory() as tmpdir {
        proj = Path(tmpdir);
        shutil.copy(fixture_abs_path("client_app.jac"), proj / "routed_app.jac");
        write_routed_pages(proj);
        if not (proj / "routed_app.jac").exists() {
            (proj / "routed_app.jac").write_text("def:pub app -> int { return 1; }\n");
        }
        prepare_source(str(proj / "routed_app.jac"));
        intro = ModuleIntrospector("routed_app", str(proj));
        assert intro.spa_fallback_status("/pricing") == 404;
        page_src = "def:pub View() -> JsxPage {\n    return <div>p</div>;\n}\n";
        (proj / "pages" / "pricing.jac").write_text(page_src);
        assert intro.spa_fallback_status("/pricing") == 404 , "table is cached until a reload";
        prepare_source(str(proj / "routed_app.jac"));
        intro._load_manifest();
        assert intro.spa_fallback_status("/pricing") == 200 , f"patterns={intro._load_spa_routes()}";
        (proj / "pages" / "about.jac").unlink();
        prepare_source(str(proj / "routed_app.jac"));
        intro._load_manifest();
        assert intro.spa_fallback_status("/about") == 404;
        assert intro.spa_fallback_status("/pricing") == 200;
    }
}

"""A pages-routed project with no index page has no client route for '/', so
the root must be an honest 404 too (the client renders its catch-all there)."""
test "spa fallback root is route aware without an index page" {
    import from jaclang.server.server { ModuleIntrospector }
    with TemporaryDirectory() as tmpdir {
        proj = Path(tmpdir);
        pages = proj / "pages";
        pages.mkdir(parents=True, exist_ok=True);
        page_src = "def:pub View() -> JsxPage {\n    return <div>p</div>;\n}\n";
        (pages / "dashboard.jac").write_text(page_src);
        if not (proj / "routed_app.jac").exists() {
            (proj / "routed_app.jac").write_text("def:pub app -> int { return 1; }\n");
        }
        prepare_source(str(proj / "routed_app.jac"));
        intro = ModuleIntrospector("routed_app", str(proj));
        assert intro.spa_fallback_status("/") == 404;
        assert intro.spa_fallback_status("/dashboard") == 200;
    }
}

# =============================================================================
# sv_client: app-keyed bridge runtime (#8823)
# =============================================================================
import asyncio;
import from jaclang.server { sv_client }
import from jaclang.server.bridge {
    BridgeError,
    BridgeRejected,
    BridgeTimeout,
    BridgeUnavailable,
    bridge_error_from
}
import from jaclang.runtime.constants { Constants as Con }
import from jaclang.server.outbox {
    SqliteOutboxStore,
    cached_result,
    scoped_idempotency_key,
    use_store
}
import from jaclang.server.serving.client {
    ClientConnectionError,
    ClientReadTimeout,
    ClientRequestNotSent
}

obj _BridgeStubResponse {
    has payload: dict[str, any],
        headers: dict[str, any] = {},
        text: str = "";

    def json -> dict[str, any] {
        return self.payload;
    }
}

obj _BridgeStubClient {
    has calls: list[any] = [],
        payload: dict[str, any] = {},
        headers_seen: list[any] = [];

    def post(
        path: str, json: dict[str, any], headers: (dict[str, any] | None) = None
    ) -> _BridgeStubResponse {
        self.calls.append((path, json));
        self.headers_seen.append(dict(headers or {}));
        return _BridgeStubResponse(payload=self.payload);
    }
}

obj _LocalProviderModule {
    has seen: list[str] = [];

    def greet(name: str) -> str {
        self.seen.append(name);
        return "hi " + name;
    }

    async def greet_async(name: str) -> str {
        return "async hi " + name;
    }
}

def _reset_bridge_state {
    sv_client.clear_test_clients();
    sv_client.clear_local_providers();
    sv_client.clear_consumer_providers();
    sv_client.clear_read_cache();
    sv_client.set_consumer_app("");
    for app in list(sv_client._registry.keys()) {
        sv_client.unregister(app);
    }
}

test "sv_client: peer url env key is app-keyed" {
    assert sv_client.peer_url_env_key("social_graph") == "JAC_APP_SOCIAL_GRAPH_URL";
    assert sv_client.peer_url_env_key("scoring-svc") == "JAC_APP_SCORING_SVC_URL";
    assert sv_client.peer_route_env_key("social_graph") == "JAC_APP_SOCIAL_GRAPH_ROUTE";
}

test "sv_client: resolve_url appends the provider route to a gateway base" {
    _reset_bridge_state();
    try {
        sv_client.register("social", "http://gateway:8000/", route="/api/social");
        assert sv_client.resolve_url("social") == "http://gateway:8000/api/social";
        sv_client._declare_consumer_provider("web", "scoring", "/api/scoring");
        sv_client.register("scoring", "http://gateway:8000");
        # A peer URL is used as given: the route a consumer declares is what
        # the gateway and colocated mounts serve, and a direct member serves
        # its endpoints at the root. Only a route registered with the URL is
        # appended, which is how a consumer is pointed at a public gateway.
        assert sv_client.resolve_url("scoring") == "http://gateway:8000";
        assert sv_client.provider_route("scoring") == "/api/scoring";
        assert sv_client.get_consumer_providers("web") == ["scoring"];
    } finally {
        _reset_bridge_state();
    }
}

test "sv_client: unregistered app is BridgeUnavailable, not RuntimeError" {
    _reset_bridge_state();
    os.environ.pop(sv_client.peer_url_env_key("ghost"), None);
    try {
        asyncio.run(sv_client.call("ghost", "anything", {}));
        assert False , "call to an unregistered app must raise";
    } except BridgeUnavailable as e {
        assert e.app == "ghost";
        assert "JAC_APP_GHOST_URL" in str(e);
    } finally {
        _reset_bridge_state();
    }
}

test "sv_client: call is awaitable and routes through the app-keyed test client" {
    _reset_bridge_state();
    stub = _BridgeStubClient(payload={"ok": True, "data": {"result": 41}});
    sv_client.register_test_client("scoring", stub);
    try {
        got = asyncio.run(sv_client.call("scoring", "score", {"x": 1}));
        assert got == 41 , f"unexpected result {got}";
        assert stub.calls[0][0] == "/function/score";
        assert stub.calls[0][1] == {"x": 1};
        asyncio.run(sv_client.call("scoring", "score", {}, route="maths.score"));
        assert stub.calls[1][0] == "/function/maths.score" , (
            "a compiled stub's route is the URL it calls"
        );
    } finally {
        _reset_bridge_state();
    }
}

test "sv_client: provider-side failure envelope maps to the BridgeError family" {
    _reset_bridge_state();
    stub = _BridgeStubClient(
        payload={"ok": False, "error": {"message": "score exploded"}}
    );
    sv_client.register_test_client("scoring", stub);
    try {
        asyncio.run(sv_client.call("scoring", "score", {}));
        assert False , "failed envelope must raise";
    } except BridgeError as e {
        assert e.app == "scoring";
        assert e.name == "score";
        assert "score exploded" in e.detail;
    } finally {
        _reset_bridge_state();
    }
}

test "sv_client: register_local short-circuits function calls in-process" {
    _reset_bridge_state();
    module = _LocalProviderModule();
    sv_client.register_local("social", module);
    try {
        assert sv_client.is_local("social");
        got = asyncio.run(
            sv_client.call("social", "greet", {"name": "ada"}, route="people.greet")
        );
        assert got == "hi ada" , "an in-process call finds the function by name";
        assert module.seen == ["ada"];
        got_async = asyncio.run(
            sv_client.call("social", "greet_async", {"name": "bob"})
        );
        assert got_async == "async hi bob";
        try {
            asyncio.run(sv_client.call("social", "missing", {}));
            assert False , "unknown local function must raise";
        } except BridgeError as e {
            assert e.status == 404;
        }
    } finally {
        _reset_bridge_state();
    }
}

glob _READ_CACHE_TOML: str = (
         '[project]\nname = "rc"\n\n[apps.web]\nkind = "web-app"\nentry-point = "web.main"\n\n[apps.cli]\nkind = "cli"\nentry-point = "cli.main"\n\n[apps.social]\nkind = "service"\nentry-point = "social"\n\n[apps.web.scale]\nread_cache = true\n'
     );

test "sv_client: read_cache serves effect-free bridged calls from memory" {
    import from jaclang.project.config { JacConfig, get_config, set_config }
    previous = get_config();
    set_config(JacConfig.from_toml_str(_READ_CACHE_TOML));
    _reset_bridge_state();
    module = _LocalProviderModule();
    sv_client.register_local("social", module);
    sv_client.set_consumer_app("web");
    try {
        first = asyncio.run(
            sv_client.call("social", "greet", {"name": "ada"}, effects=[])
        );
        second = asyncio.run(
            sv_client.call("social", "greet", {"name": "ada"}, effects=[])
        );
        assert first == "hi ada" and second == "hi ada";
        assert module.seen == ["ada"] , f"a cached read must not re-invoke: {module.seen}";
        asyncio.run(sv_client.call("social", "greet", {"name": "bob"}, effects=[]));
        assert module.seen == ["ada", "bob"] , "different kwargs are a different key";
        for route in ["a.greet", "b.greet"] {
            asyncio.run(
                sv_client.call(
                    "social", "greet", {"name": "cy"}, effects=[], route=route
                )
            );
        }
        assert module.seen == ["ada", "bob", "cy", "cy"] , "different routes are a different key";
        sv_client.set_consumer_app("cli");
        asyncio.run(sv_client.call("social", "greet", {"name": "ada"}, effects=[]));
        assert module.seen == ["ada", "bob", "cy", "cy", "ada"] , (
            "an app without read_cache goes to the owner every time"
        );
    } finally {
        set_config(previous);
        _reset_bridge_state();
    }
}

test "sv_client: an effectful call to the provider app invalidates its cached reads" {
    import from jaclang.project.config { JacConfig, get_config, set_config }
    previous = get_config();
    set_config(JacConfig.from_toml_str(_READ_CACHE_TOML));
    _reset_bridge_state();
    module = _LocalProviderModule();
    sv_client.register_local("social", module);
    sv_client.set_consumer_app("web");
    try {
        asyncio.run(sv_client.call("social", "greet", {"name": "ada"}, effects=[]));
        asyncio.run(sv_client.call("social", "greet", {"name": "ada"}, effects=[]));
        assert module.seen == ["ada"];
        asyncio.run(
            sv_client.call("social", "greet", {"name": "eve"}, effects=["Profile"])
        );
        asyncio.run(sv_client.call("social", "greet", {"name": "ada"}, effects=[]));
        assert module.seen == ["ada", "eve", "ada"] , (
            f"an effectful call must clear the provider's cached reads: {module.seen}"
        );
        asyncio.run(sv_client.call("social", "greet", {"name": "ada"}, effects=[]));
        assert module.seen == ["ada", "eve", "ada"] , "and the re-read is cached again";
    } finally {
        set_config(previous);
        _reset_bridge_state();
    }
}

test "bridge_error_from: transport failures map by kind" {
    unavailable = bridge_error_from(
        ClientRequestNotSent(detail="connect refused"), "social", "greet"
    );
    assert isinstance(unavailable, BridgeUnavailable);
    assert unavailable.app == "social" and unavailable.name == "greet";

    timeout = bridge_error_from(ClientReadTimeout(detail="stalled"), "social", "greet");
    assert isinstance(timeout, BridgeTimeout);

    rejected = bridge_error_from(
        ClientConnectionError(detail="HTTP 403", status_code=403), "social", "greet"
    );
    assert isinstance(rejected, BridgeRejected);
    assert rejected.status == 403;

    server_side = bridge_error_from(
        ClientConnectionError(detail="HTTP 503", status_code=503), "social", "greet"
    );
    assert isinstance(server_side, BridgeError);
    assert not isinstance(server_side, BridgeRejected);
    assert server_side.status == 503;

    generic = bridge_error_from(RuntimeError("boom"), "social", "greet");
    assert isinstance(generic, BridgeError);
    assert generic.detail == "boom";

    passthrough = BridgeTimeout(app="a", name="b", detail="c");
    assert bridge_error_from(passthrough, "x", "y") is passthrough;
}

test "serve: X-Jac-Idempotency-Key replays the first response for a repeated call" {
    with TemporaryDirectory() as tmpdir {
        use_store(SqliteOutboxStore(path=os.path.join(tmpdir, "outbox.sqlite")));
        try {
            client = make_client(tmpdir);
            headers = {"X-Jac-Idempotency-Key": "outbox-entry-1"};
            first = client.post(
                "/function/greet", json={"name": "ada"}, headers=headers
            );
            assert first.ok , f"greet should be callable: {first.data}";
            scoped = scoped_idempotency_key(
                "outbox-entry-1", Con.GUEST.value, client.server.module_name, "greet"
            );
            assert cached_result(scoped) is not None , (
                "a successful keyed call is remembered in the outbox seen-table "
                "under the caller, app and function it was made for"
            );
            second = client.post(
                "/function/greet", json={"name": "bob"}, headers=headers
            );
            assert second.ok;
            assert second.data == first.data , (
                "a repeated idempotency key must replay the first response, "
                f"got {second.data} vs {first.data}"
            );
            fresh = client.post(
                "/function/greet",
                json={"name": "bob"},
                headers={"X-Jac-Idempotency-Key": "outbox-entry-2"}
            );
            assert fresh.ok;
            assert fresh.data != first.data;
            client.close();
        } finally {
            use_store(None);
        }
    }
}

test "sv_client: bearer token is sent on bridged calls and falls back to JAC_BRIDGE_TOKEN" {
    _reset_bridge_state();
    stub = _BridgeStubClient(payload={"ok": True, "data": {"result": 1}});
    sv_client.register_test_client("social", stub);
    saved = os.environ.pop(sv_client.BRIDGE_TOKEN_ENV, None);
    try {
        sv_client.set_bearer_token("");
        asyncio.run(sv_client.call("social", "load_feed", {}));
        assert stub.headers_seen[-1] == {} , "no token means no Authorization header";

        os.environ[sv_client.BRIDGE_TOKEN_ENV] = "env-token";
        asyncio.run(sv_client.call("social", "load_feed", {}));
        assert stub.headers_seen[-1] == {"Authorization": "Bearer env-token"};

        sv_client.set_bearer_token("explicit-token");
        asyncio.run(sv_client.call("social", "load_feed", {}));
        assert stub.headers_seen[-1] == {"Authorization": "Bearer explicit-token"} , (
            "an explicit token wins over the environment"
        );
    } finally {
        sv_client.set_bearer_token("");
        os.environ.pop(sv_client.BRIDGE_TOKEN_ENV, None);
        if saved is not None {
            os.environ[sv_client.BRIDGE_TOKEN_ENV] = saved;
        }
        _reset_bridge_state();
    }
}

obj _StubWalker {
    has name: str = "",
        reports: list[any] = [];

    static def _from_wire(d: any) -> any {
        inst = _StubWalker();
        if isinstance(d, dict) {
            for (k, v) in d.items() {
                setattr(inst, k, v);
            }
        }
        return inst;
    }
}

test "sv_client: awaited walker spawn rehydrates the stub with reports" {
    _reset_bridge_state();
    stub = _BridgeStubClient(
        payload={
            "ok": True,
            "data": {"result": {"name": "ada"}, "reports": [{"msg": "hi ada"}]}
        }
    );
    sv_client.register_test_client("social", stub);
    try {
        got = asyncio.run(
            sv_client.spawn_walker(
                "social",
                "greet_walker",
                {"name": "ada"},
                _StubWalker,
                idempotency_key="entry-42"
            )
        );
        assert isinstance(got, _StubWalker);
        assert got.name == "ada";
        assert got.reports == [{"msg": "hi ada"}];
        assert stub.calls[0][0] == "/walker/greet_walker";
        assert stub.headers_seen[-1].get("X-Jac-Idempotency-Key") == "entry-42" , (
            "a deferred delivery forwards its idempotency key on the wire"
        );
    } finally {
        _reset_bridge_state();
    }
}

test "sv_client: a walker spawn without a stub class is refused before the provider runs" {
    _reset_bridge_state();
    stub = _BridgeStubClient(
        payload={"ok": True, "data": {"result": {"name": "ada"}, "reports": []}}
    );
    sv_client.register_test_client("social", stub);
    try {
        try {
            asyncio.run(
                sv_client.spawn_walker("social", "greet_walker", {"name": "ada"}, None)
            );
            assert False , "a spawn with no boundary contract must raise";
        } except BridgeError as e {
            assert "no declared boundary contract" in str(e);
        }
        assert stub.calls == [] , "the provider must not have been asked to run the walker";
    } finally {
        _reset_bridge_state();
    }
}

import from jaclang.client.client_bundle { ClientBundle, ClientBundleBuilder }

"""A real builder whose bundler step only counts its runs."""
obj _CountingBundleBuilder(ClientBundleBuilder) {
    has bundles: int = 0;

    def _compile_bundle(module: types.ModuleType, module_path: Path) -> ClientBundle {
        self.bundles += 1;
        return ClientBundle(
            module_name=module.__name__,
            code=f"export const build = {self.bundles};",
            client_functions=[],
            client_globals=[],
            hash=f"hash-{self.bundles}"
        );
    }
}

test "client bundles are rebuilt by content, not by timestamp" {
    import time;
    with TemporaryDirectory() as tmp {
        base = Path(tmp).resolve();
        (base / "jac.toml").write_text('[project]\nname = "sig"\nkind = "web-app"\n');
        page = base / "page.jac";
        annex = base / "page.impl.jac";
        page.write_text(
            'def label -> str;\n\n'
            'def:pub App -> any {\n    return <div>{label()}</div>;\n}\n'
        );
        annex.write_text('impl label -> str {\n    return "one";\n}\n');
        module = types.ModuleType("sig_page");
        module.__file__ = str(page);
        builder = _CountingBundleBuilder();
        builder.build(module);
        moved = time.time_ns() - 3_600_000_000_000;
        for source in (page, annex) {
            os.utime(source, ns=(moved, moved));
        }
        builder.build(module);
        assert builder.bundles == 1 , "identical bytes under a new timestamp rebuilt the bundle";
        page.write_text(
            page.read_text().replace("<div>", "<p>").replace("</div>", "</p>")
        );
        builder.build(module);
        assert builder.bundles == 2 , "a content change reused the stale bundle";
        annex.unlink();
        builder.build(module);
        assert builder.bundles == 3 , "an annex deletion reused the stale bundle";
    }
}

"""Boot used to resolve every served walker class only to read its `@restspec`,
so readiness grew with the program instead of the route count. Routes now come
from the surface manifest: boot resolves only targets whose decorator arguments
are not literals, and a walker class is resolved on the first request to it."""
test "routes come from the manifest and a walker resolves on its first request" {
    import sys;
    with TemporaryDirectory() as tmp {
        app = os.path.join(tmp, "main.jac");
        walkers = ''.join(
            f'walker:pub w{i} {{\n    can go with Root entry {{\n        report {i};\n    }}\n}}\n\n'
            for i in range(20)
        );
        Path(app).write_text(
            'import from http { HTTPMethod }\n\n'
                + 'glob DYNAMIC_PATH = "/dynamic";\n\n'
                + walkers
                + '@restspec(method=HTTPMethod.GET, path="/hello")\n'
                + 'walker:pub Hello {\n    can go with Root entry {\n        report "hi";\n    }\n}\n\n'
                + '@restspec(path=DYNAMIC_PATH)\n'
                + 'walker:pub Dynamic {\n    can go with Root entry {\n        report "dyn";\n    }\n}\n'
        );
        resolved: list[str] = [];
        def tally(frame: any, event: str, arg: any) {
            if event == 'call' and frame.f_code.co_name == '_resolve_declared' {
                resolved.append(str(frame.f_locals.get('name')));
            }
        }
        client = JacTestClient.from_file(app, base_path=tmp);
        sys.setprofile(tally);
        try {
            client.server;
        } finally {
            sys.setprofile(None);
        }
        try {
            assert resolved == ['Dynamic'] , f"boot resolved {resolved}";
            resolved.clear();
            sys.setprofile(tally);
            try {
                response = client.post("/walker/w3", json={});
            } finally {
                sys.setprofile(None);
            }
            assert response.status_code == 200 , response.text;
            assert set(resolved) == {'w3'} , f"the first request resolved {resolved}";
            hello = client.get("/hello");
            assert hello.status_code == 200 , hello.text;
            assert "hi" in hello.text;
            dynamic = client.post("/dynamic", json={});
            assert dynamic.status_code == 200 , dynamic.text;
            assert "dyn" in dynamic.text;
        } finally {
            client.close();
        }
    }
}
