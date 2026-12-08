impl serve_ws_connection(
    websocket: WebSocket,
    ws_manager: WebSocketConnectionManager,
    user_manager: any,
    requires_auth: bool,
    target_kind: str,
    target_name: str,
    is_broadcast: bool,
    label: str,
    max_bytes: int,
    target_timeout: float,
    msgs_per_sec: float,
    make_awaitable: any,
    open_scope: Callable[[], RequestScope]
) {
    rate_capacity = max(msgs_per_sec, 1.0);
    user_id: (str | None) = None;
    token_exp: (float | None) = None;
    authorization: str = "";
    token_epoch: (int | None) = None;
    first_data: (dict[str, any] | None) = None;
    pre_auth: (dict[str, any] | None) = None;
    if requires_auth {
        pre_auth = ws_pre_accept_auth(websocket, user_manager);
        if pre_auth is not None and pre_auth['status'] != 'ok' {
            await ws_reject_pre_accept(websocket, pre_auth);
            return;
        }
    }
    await websocket.accept();
    if requires_auth {
        if pre_auth is not None {
            user_id = pre_auth.get('user_id');
            token_exp = pre_auth.get('exp');
            authorization = pre_auth.get('authorization', '');
            token_epoch = pre_auth.get('session_epoch');
        } else {
            (auth_detail, first_data) = await ws_authenticate(
                websocket, user_manager, AUTH_HANDSHAKE_TIMEOUT_SECONDS, max_bytes
            );
            if auth_detail['status'] != 'ok' {
                await ws_reject_auth(websocket, auth_detail);
                return;
            }
            user_id = auth_detail.get('user_id');
            token_exp = auth_detail.get('exp');
            authorization = auth_detail.get('authorization', '');
            token_epoch = auth_detail.get('session_epoch');
        }
    }
    ctx = ConnectionContext(
        websocket=websocket,
        target_kind=target_kind,
        target_name=target_name,
        user_id=user_id,
        exp=token_exp,
        authorization=authorization,
        session_epoch=token_epoch,
        rate_tokens=rate_capacity
    );
    rejection = await ws_manager.register(ctx);
    if rejection {
        await ws_reject_registration(websocket, rejection);
        return;
    }
    heartbeat_task = asyncio.create_task(
        ws_heartbeat_loop(
            ctx,
            HEARTBEAT_SECONDS,
            HEARTBEAT_MISSED_ALLOWED,
            user_manager.session_current if requires_auth else None
        )
    );
    async def send_result(payload: dict[str, any]) {
        if is_broadcast {
            await ws_manager.broadcast_target(target_kind, target_name, payload);
        } else {
            await websocket.send_json(payload);
        }
    }
    try {
        while True {
            if first_data {
                data = first_data;
                first_data = None;
            } else {
                (status, frame) = await ws_receive_frame(websocket, max_bytes);
                if status == 'close' {
                    break;
                }
                if status == 'skip' or frame is None {
                    continue;
                }
                data = frame;
            }
            ctx.last_seen = time.monotonic();
            control = await ws_handle_control(
                websocket,
                ctx,
                data,
                user_manager,
                requires_auth,
                msgs_per_sec,
                rate_capacity
            );
            if control == 'break' {
                break;
            }
            if control == 'continue' {
                continue;
            }
            if requires_auth
                and ctx.user_id
                and not await ws_session_still_current(
                    user_manager.session_current, ctx, reuse_recent=True
                ) {
                await ws_reject_auth(
                    websocket, {'status': 'revoked', 'reason': 'Session has ended'}
                );
                break;
            }
            data.pop('token', None);
            try {
                scope = open_scope();
            } except Exception as scope_err {
                logger.error(
                    f"WS request context unavailable for {label.lower()}="
                    f"'{target_name}': {type(scope_err).__name__}: {scope_err}",
                    exc_info=True
                );
                await websocket.send_json(
                    ws_error_frame(
                        'SERVICE_UNAVAILABLE', 'unable to reach the database'
                    )
                );
                continue;
            }
            auth_binding = set_current_auth(ctx.authorization);
            try {
                async with scope {
                    (ok, result) = await ws_execute_target(
                        websocket,
                        label,
                        target_name,
                        make_awaitable(data, (ctx.user_id or Con.GUEST.value)),
                        target_timeout
                    );
                    if not ok {
                        continue;
                    }
                    if isgenerator(result) or isinstance(result, AsyncGenerator) {
                        await _ws_stream_result(send_result, result, scope.abort);
                    } elif isinstance(result, dict) and 'error' in result {
                        await websocket.send_json(
                            ws_error_frame(
                                'EXECUTION_ERROR',
                                failure_message(result, f"{label} execution failed")
                            )
                        );
                    } else {
                        await send_result({'ok': True, 'data': result});
                    }
                }
            } finally {
                reset_current_auth(auth_binding);
            }
        }
    } except WebSocketDisconnect {
        logger.debug(f"WS client disconnected conn_id={ctx.conn_id}");
    } except Exception as e {
        logger.error(
            f"WS error {label.lower()}='{target_name}' conn_id={ctx.conn_id}: {e}"
        );
    } finally {
        heartbeat_task.cancel();
        try {
            await heartbeat_task;
        } except Exception as e {
            logger.debug(f"WS heartbeat cleanup exception: {e}");
        }
        await ws_manager.unregister(ctx);
    }
}

impl WebSocketExtension.validate(server: JacAPIServer) -> list[str] {
    settings = server.resolved_settings();
    if not settings.workers.multi_process() {
        return [];
    }
    has_ws = bool(self.websocket_targets(server));
    if not has_ws {
        return [];
    }
    try {
        backplane = build_backplane(get_scale_config().get_websocket_config());
    } except ValueError as e {
        return [str(e)];
    }
    if isinstance(backplane, MemoryBackplane) {
        return [
            f"[scale.websocket] backplane resolves to 'memory', which keeps "
            f"broadcasts inside one process; with {settings.workers.count} workers "
            "a client only sees what its own worker publishes. Set backplane = "
            "'pg' (and a database URL), or run with workers = 1."
        ];
    }
    return [];
}

impl WebSocketExtension.ws_manager(server: JacAPIServer) -> WebSocketConnectionManager {
    if self.manager is None {
        ws_cfg = get_scale_config().get_websocket_config();
        manager = WebSocketConnectionManager(
            max_per_target=int(ws_cfg['max_connections_per_target']),
            max_per_user=int(ws_cfg['max_connections_per_user']),
            max_anonymous_per_target=int(ws_cfg['max_anonymous_per_target']),
            send_timeout=SEND_TIMEOUT_SECONDS,
            backplane=build_backplane(ws_cfg),
            metrics=server.metrics
        );
        self.manager = manager;
        async def _shutdown {
            await manager.shutdown();
        }
        server.add_shutdown_hook(_shutdown);
    }
    return self.manager;
}

impl WebSocketExtension.target_handler(
    server: JacAPIServer,
    target_kind: str,
    target_name: str,
    requires_auth: bool,
    execute: Callable
) -> Callable {
    ws_manager = self.ws_manager(server);
    ws_cfg = get_scale_config().get_websocket_config();
    restspec: any = server.introspector.route_spec(target_name);
    is_broadcast: bool = bool(restspec.broadcast) if restspec?.broadcast else False;
    request_keys = restspec?.params or {};
    user_manager = server.user_manager;
    settings = server.resolved_settings();
    max_bytes = settings.websocket.max_message_bytes
        or int(ws_cfg['max_message_bytes']);

    async def websocket_handler(websocket: WebSocket) {
        def make_awaitable(data: dict[str, any], user: str) -> any {
            return execute(
                server.introspector.target(target_name),
                fields_from_request_keys(request_keys, data),
                user
            );
        }
        await serve_ws_connection(
            websocket,
            ws_manager,
            user_manager,
            requires_auth,
            target_kind,
            target_name,
            is_broadcast,
            target_kind.capitalize(),
            max_bytes,
            float(ws_cfg['target_timeout_seconds']),
            float(ws_cfg['messages_per_second']),
            make_awaitable,
            server.request_scope
        );
    }
    return websocket_handler;
}

impl WebSocketExtension.websocket_targets(
    server: JacAPIServer
) -> list[tuple[str, str]] {
    intro = server.introspector;
    found: list[tuple[str, str]] = [];
    for kind in ('walker', 'function') {
        for rec in intro.served(kind) {
            spec = intro.route_spec(rec.name);
            if not intro.is_scheduled(rec.name)
                and spec?.protocol
                and APIProtocol(spec.protocol) == APIProtocol.WEBSOCKET {
                found.append((kind, rec.name));
            }
        }
    }
    return found;
}

impl WebSocketExtension.register(server: JacAPIServer) {
    intro = server.introspector;
    for (kind, name) in self.websocket_targets(server) {
        if kind == 'walker' {
            handler = self.target_handler(
                server,
                'walker',
                name,
                intro.is_auth_required_for_walker(name),
                server.execution_manager.spawn_walker
            );
            server.add_ws_endpoint(f"/ws/walker/{name}", handler);
            server.add_ws_endpoint(f"/ws/{name}", handler);
        } else {
            handler = self.target_handler(
                server,
                'function',
                name,
                intro.is_auth_required_for_function(name),
                server.execution_manager.execute_function
            );
            server.add_ws_endpoint(f"/ws/function/{name}", handler);
        }
    }
}
