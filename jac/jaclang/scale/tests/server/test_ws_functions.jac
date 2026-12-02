"""In-process WebSocket tests for function endpoints and canonical walker paths.

Uses the in-process ServingTestClient transport (no subprocess / dev server),
so it exercises the jac-native serving WebSocket routes directly.
"""

"""A test client whose app carries the WebSocket routes (the scale
extensions register them as part of the one assembly)."""
def _ws_client -> any {
    return make_client("test_api.jac");
}


test "ws function echo returns the function result envelope" {
    client = _ws_client();
    try {
        tc = client.raw_client;
        with tc.websocket_connect("/ws/function/ws_echo") as ws {
            ws.send_json({"message": "hi", "client_id": "c1"});
            resp = ws.receive_json();
            assert resp["ok"] == True , f"expected ok, got {resp}";
            data = resp["data"];
            body = data["result"]
                if isinstance(data, dict) and "result" in data
                else data;
            assert body["echo"] == "hi" , f"got {body}";
            assert body["client_id"] == "c1" , f"got {body}";
            assert body["protocol"] == "websocket" , f"got {body}";
        }
    } finally {
        client.close();
    }
}


test "ws function streaming yields chunk frames then a done frame" {
    client = _ws_client();
    try {
        tc = client.raw_client;
        with tc.websocket_connect("/ws/function/ws_stream") as ws {
            ws.send_json({"count": 3});
            frames = [];
            for _ in range(20) {
                frame = ws.receive_json();
                frames.append(frame);
                if frame.get("type") == "done" {
                    break;
                }
            }
            chunks = [
                f
                for f in frames
                if f.get("type") == "chunk"
            ];
            assert len(chunks) == 3 , f"expected 3 chunks, got {frames}";
            assert frames[-1] == {"ok": True, "type": "done"} , f"got {frames}";
        }
        token = client.register_and_login("wsstream", "Secret123!");
        with tc.websocket_connect(
            f"/ws/function/ws_private_stream?token={token}"
        ) as ws {
            ws.send_json({"count": 2});
            chunks = [ws.receive_json(), ws.receive_json()];
            assert [c.get("data") for c in chunks] == [f"Bearer {token}"] * 2 , f"got {chunks}";
        }
    } finally {
        client.close();
    }
}


test "ws walker canonical path /ws/walker/{name} works" {
    client = _ws_client();
    try {
        tc = client.raw_client;
        with tc.websocket_connect("/ws/walker/EchoMessage") as ws {
            ws.send_json({"message": "cw", "client.id": "c2"});
            resp = ws.receive_json();
            assert resp["ok"] == True , f"expected ok, got {resp}";
            assert resp["data"]["reports"][0]["client_id"] == "c2" , f"{resp}";
        }
    } finally {
        client.close();
    }
}


test "ws private function rejects a message with no token" {
    client = _ws_client();
    try {
        tc = client.raw_client;
        with tc.websocket_connect("/ws/function/ws_private_echo") as ws {
            ws.send_json({"message": "secret"});
            resp = ws.receive_json();
            assert resp["ok"] == False , f"expected rejection, got {resp}";
            assert resp["error"]["code"] == "UNAUTHORIZED" , f"got {resp}";
        }
    } finally {
        client.close();
    }
}


test "ws walker legacy path /ws/{name} still works" {
    client = _ws_client();
    try {
        tc = client.raw_client;
        with tc.websocket_connect("/ws/EchoMessage") as ws {
            ws.send_json({"message": "lw", "client_id": "c3"});
            resp = ws.receive_json();
            assert resp["ok"] == True , f"expected ok, got {resp}";
            assert resp["data"]["reports"][0]["client_id"] == "c3" , f"{resp}";
        }
    } finally {
        client.close();
    }
}
