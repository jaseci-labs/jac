"""Tests for the admin logs endpoints and their Loki and pod-log line readers."""

obj LogsHost(JacAPIServerLogs) {
    has server: any = None;
}


test "register_logs_endpoints adds /admin/logs, /admin/logs/services, /admin/logs/trace/{id}" {
    host = LogsHost();
    host.server = RecordingHost();

    host.register_logs_endpoints();

    paths = [e.path for e in host.server._endpoints];
    # The 3 endpoints the React LogsPage talks to.
    assert "/admin/logs/services" in paths;
    assert "/admin/logs" in paths;
    assert "/admin/logs/trace/{trace_id}" in paths;
}


test "all logs endpoints are GET (read-only surface)" {
    import from jaclang.server.serving.endpoint { HTTPMethod }

    host = LogsHost();
    host.server = RecordingHost();
    host.register_logs_endpoints();

    for ep in host.server._endpoints {
        if ep.path.startswith("/admin/logs") {
            assert ep.method == HTTPMethod.GET , f"{ep.path} should be GET, got {ep.method}";
        }
    }
}


test "logs endpoints are tagged 'Logs' so OpenAPI groups them" {
    host = LogsHost();
    host.server = RecordingHost();
    host.register_logs_endpoints();

    for ep in host.server._endpoints {
        if ep.path.startswith("/admin/logs") {
            assert ep.tags == ["Logs"] , f"{ep.path} should be tagged ['Logs'], got {ep.tags}";
        }
    }
}


test "flatten newest-first vs oldest-first via ascending flag" {
    # Listing wants newest-first (matches `kubectl logs --tail` UX);
    # trace-detail wants oldest-first (causal order). Same flattener,
    # different `ascending=` argument; nanosecond ts_ns is what we
    # sort on, not the lossy ISO string.
    import from jaclang.scale.admin.logs { _flatten_loki_response }

    payload = {
        "data": {
            "result": [
                {
                    "stream": {"namespace": "ns", "pod": "p1"},
                    "values": [
                        ["1716412345000000000", "older"],
                        ["1716412355000000000", "newer"]
                    ]
                }
            ]
        }
    };

    asc = _flatten_loki_response(payload, ascending=True);
    assert asc[0].get("msg") == "older" , f"asc[0] = {asc[0]}";
    assert asc[1].get("msg") == "newer" , f"asc[1] = {asc[1]}";

    desc = _flatten_loki_response(payload, ascending=False);
    assert desc[0].get("msg") == "newer" , f"desc[0] = {desc[0]}";
    assert desc[1].get("msg") == "older" , f"desc[1] = {desc[1]}";

    # ts_ns must survive flattening so the listing endpoint can use
    # it as a `before` cursor for older-page pagination.
    assert desc[0].get("ts_ns") == "1716412355000000000" , f"ts_ns missing: {desc[0]}";

    import from jaclang.scale.admin.logs { _pod_log_lines }

    kubelet = (
        "2024-05-22T21:12:25Z older\n"
        + "not-a-stamp junk\n"
        + "2024-05-22T21:12:35.000000001Z newer\n"
    );
    older = ("older", "1716412345000000000");
    newer = ("newer", "1716412355000000001");
    far = 2_000_000_000_000_000_000;
    for (start_ns, end_ns, expected) in (
        (0, far, [older, newer]),
        (1716412350000000000, far, [newer]),
        (0, 1716412355000000000, [older])
    ) {
        pod = _pod_log_lines(kubelet, {"pod": "p1"}, start_ns, end_ns, "", "", "");
        got = [(line["msg"], line["ts_ns"]) for line in pod];
        assert got == expected , f"window [{start_ns}, {end_ns}] kept {got}";
    }
}


test "trace filter renders bracket escapes Loki's parser accepts" {
    # Regression: pre-fix, the trace_id pipeline produced a LogQL
    # string containing a bare `\[` which Go's strconv.Unquote
    # rejects with "invalid char escape", so Loki returned HTTP 400
    # and the admin UI showed "Log backend unavailable" whenever the
    # user clicked into a trace row. Brackets must be encoded as
    # `\\[` / `\\]` in the LogQL string so unescaping yields `\[` /
    # `\]` for the regex engine.
    import from jaclang.scale.admin.logs { _build_logql }

    q = _build_logql("ns", "", "", "", "abc12345-dead-beef-cafe-000000000001");
    assert "\\\\[trace=" in q , f"expected `\\\\[` in {q}";
    assert "\\\\]" in q , f"expected `\\\\]` in {q}";
    # And no bare `\[` (which would re-introduce the parser error).
    assert "\\[" not in q.replace("\\\\[", "") , f"bare `\\[` found in {q}";

    import json;
    import re;

    tid = "abc12345-dead-beef-cafe-000000000001";
    hex_tid = "0123456789abcdef0123456789abcdef";
    for (trace_id, body, expected) in (
        (tid, json.dumps({"trace_id": tid, "msg": "json"}), True),
        (hex_tid, json.dumps({"trace_id": hex_tid, "msg": "json"}), True),
        (tid, "[trace=abc12345] plain", True),
        (hex_tid, f"[trace={hex_tid}] undashed", True),
        (tid, "[trace=ffffffff] other", False)
    ) {
        pattern = _build_logql("ns", "", "", "", trace_id).split('|~ "', 1)[1][:-1];
        matched = bool(re.search(json.loads('"' + pattern + '"'), body));
        assert matched == expected , f"LogQL for {trace_id!r} on {body!r}: {matched}";
    }

    import from jaclang.scale.admin.logs { _pod_log_lines }

    json_line = json.dumps({"level": "ERROR", "trace_id": tid, "msg": "json"});
    text = (
        "2024-05-22T21:12:25Z [trace=abc12345] plain\n"
        + f"2024-05-22T21:12:26Z {json_line}\n"
        + f"2024-05-22T21:12:27Z [trace={hex_tid}] undashed\n"
        + "2024-05-22T21:12:28Z [trace=ffffffff] other\n"
        + '2024-05-22T21:12:29Z {"trace_id": 123, "msg": "numeric"}\n'
        + "2024-05-22T21:12:30Z INFO - [trace=abc12345] prefixed\n"
    );
    for (level, trace_id, expected) in (
        (
            "",
            tid,
            ["[trace=abc12345] plain", "json", "INFO - [trace=abc12345] prefixed"]
        ),
        ("error", tid, ["json"]),
        ("", hex_tid, [f"[trace={hex_tid}] undashed"]),
        (
            "",
            "",
            [
                "[trace=abc12345] plain",
                "json",
                f"[trace={hex_tid}] undashed",
                "[trace=ffffffff] other",
                "numeric",
                "INFO - [trace=abc12345] prefixed"
            ]
        )
    ) {
        msgs = [
            line["msg"]
            for line in _pod_log_lines(
                text, {"pod": "p1"}, 0, 2_000_000_000_000_000_000, level, "", trace_id
            )
        ];
        assert msgs == expected , f"level={level!r} trace={trace_id!r} kept {msgs}";
    }
}


test "search filter doubles backslashes before escaping quotes" {
    # Regression: pre-fix, the replace order was quotes-first then
    # backslashes, which re-doubled the backslashes the quote-escape
    # had just inserted, delivering stray `\` chars to Loki's
    # substring match. Doubling backslashes first keeps quote
    # escapes intact.
    import from jaclang.scale.admin.logs { _build_logql }

    q = _build_logql("ns", "", "", 'say "hi"', "");
    # The final LogQL fragment must read: |= "say \"hi\""
    assert '|= "say \\"hi\\""' in q , f"unexpected escape shape: {q}";

    import json;
    import from jaclang.scale.admin.logs { _pod_log_lines }

    sep = chr(0x2028);
    json_line = json.dumps({"msg": f"first{sep}second"}, ensure_ascii=False);
    for (text, search, expected) in (
        (
            '2024-05-22T21:12:25Z they say "hi"\n2024-05-22T21:12:26Z they say hi\n',
            'say "hi"',
            ['they say "hi"']
        ),
        (f"2024-05-22T21:12:27Z {json_line}\n", "second", [f"first{sep}second"])
    ) {
        msgs = [
            line["msg"]
            for line in _pod_log_lines(
                text, {"pod": "p1"}, 0, 2_000_000_000_000_000_000, "", search, ""
            )
        ];
        assert msgs == expected , f"search {search!r} kept {msgs}";
    }
}


test "service list collapses to [app_name] in monolith mode" {
    # Regression: pre-fix the dropdown was hard-coded to
    # ['gateway'] + routes.keys(), so monolith deploys offered
    # one bogus entry ('gateway') and no way to pick the actual
    # app's pods.
    import from jaclang.scale.admin.logs { _services_for_mode }

    mono = _services_for_mode(False, [], "jac-builder-dev");
    assert mono == ["jac-builder-dev"] , f"monolith services = {mono}";

    mono_no_name = _services_for_mode(False, [], "");
    assert mono_no_name == [] , f"monolith w/o name = {mono_no_name}";

    micro = _services_for_mode(True, ["jac-coder-sv", "builder-sv"], "jac-builder-dev");
    # Gateway first, then apps sorted - matches kubectl get pods order.
    assert micro == ["gateway", "builder-sv", "jac-coder-sv"] , f"microservice services = {micro}";
}


test "pod regex drops -deployment- infix in monolith mode" {
    # Microservice pods are `<svc>-deployment-<rs>-<rand>`; monolith
    # pods are `<app_name>-<rs>-<rand>` with no `-deployment-` infix.
    # The Loki `pod=~...` filter needs the right shape for each
    # mode or it silently matches zero lines.
    import from jaclang.scale.admin.logs { _service_to_pod_regex_for_mode }

    micro = _service_to_pod_regex_for_mode("builder-sv", True);
    assert micro == "builder-sv-deployment-.*" , f"micro regex = {micro}";

    mono = _service_to_pod_regex_for_mode("jac-builder-dev", False);
    assert mono == "jac-builder-dev-.*" , f"mono regex = {mono}";

    # Underscore-to-hyphen sanity (some users key services with `_`).
    assert _service_to_pod_regex_for_mode("Foo_Bar", True) == "foo-bar-deployment-.*";
    assert _service_to_pod_regex_for_mode("Foo_Bar", False) == "foo-bar-.*";
}
