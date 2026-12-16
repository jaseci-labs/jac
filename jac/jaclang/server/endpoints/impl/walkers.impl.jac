impl _unauthorized -> TransportResponse {
    return TransportResponse.fail(
        code='UNAUTHORIZED',
        message='Unauthorized',
        meta=Meta(extra={'http_status': 401})
    );
}

impl _unavailable(kind: str, name: str) -> TransportResponse {
    return TransportResponse.fail(
        code='TARGET_UNAVAILABLE',
        message=f"{kind} '{name}' could not be loaded; see the server log",
        meta=Meta(extra={'http_status': 500})
    );
}

impl request_caller(server: JacAPIServer, request: Request) -> (str | None) {
    username: (str | None) = request.state?.username;
    if username {
        return username;
    }
    ident = bridge_identity(request.headers.get('Authorization'));
    if not ident {
        return None;
    }
    if not server.user_manager.user_exists(ident) {
        server.user_manager.create_internal_user(ident, '__no_password__');
    }
    return ident;
}

impl unknown_caller(request: Request) -> (TransportResponse | None) {
    if not request.state?.unknown_subject {
        return None;
    }
    return TransportResponse.fail(
        code='UNAUTHORIZED',
        message='Unauthorized: unknown user',
        meta=Meta(extra={'http_status': 401})
    );
}

impl idempotency_key(request: Request, username: str, app: str, target: str) -> str {
    return scoped_idempotency_key(
        str(request.headers.get(IDEMPOTENCY_HEADER) or ''), username, app, target
    );
}

impl _stream(result: any) -> StreamingResponse {
    return StreamingResponse(
        sse_frame_stream(result),
        media_type='text/event-stream',
        headers={
            'Cache-Control': 'no-cache',
            'Connection': 'close',
            'X-Accel-Buffering': 'no'
        }
    );
}

impl _failure(result: dict[str, any], fallback: str) -> TransportResponse {
    return TransportResponse.fail(
        code=str(result.get('error_code') or 'EXECUTION_ERROR').upper(),
        message=result.get('error', fallback),
        meta=Meta(
            extra={
                'http_status': int(result.get('http_status') or refusal_status() or 500)
            }
        )
    );
}

impl _single_line(text: str) -> bool {
    return '\r' not in text and '\n' not in text and '\x00' not in text;
}

impl _raw_response(
    request: Request, payload: any, declared_media_type: str
) -> (Response | TransportResponse) {
    media_type = declared_media_type;
    if isinstance(payload, Response) {
        if has_response_choice() {
            return TransportResponse.fail(
                code='CONFLICTING_RESPONSE',
                message='A function that returns a Response must not also call respond()',
                meta=Meta(extra={'http_status': 500})
            );
        }
        header_text = [payload.media_type or ''];
        for (name, value) in payload.headers.items() {
            header_text.append(name);
            header_text.append(value);
        }
        if not all(_single_line(str(text)) for text in header_text) {
            return TransportResponse.fail(
                code='INVALID_RESPONSE_HEADER',
                message='A response header must not contain a line break',
                meta=Meta(extra={'http_status': 500})
            );
        }
        if isinstance(payload, FileResponse) {
            file_headers = dict(payload.headers.items());
            cache_control = 'no-cache';
            for name in list(file_headers) {
                if name.lower() == 'cache-control' {
                    cache_control = file_headers.pop(name);
                }
            }
            return file_response(
                request,
                payload.path,
                cache_control=cache_control,
                media_type=payload.media_type,
                extra_headers=file_headers
            );
        }
        return payload;
    }
    if isinstance(payload, tuple)
        and len(payload) == 2
        and isinstance(payload[1], str) {
        (payload, media_type) = payload;
        if not media_type or not _single_line(media_type) {
            return TransportResponse.fail(
                code='INVALID_RESPONSE_HEADER',
                message='A response media type must be one non-empty line',
                meta=Meta(extra={'http_status': 500})
            );
        }
    }
    if isinstance(payload, (bytes, bytearray, memoryview)) {
        body = bytes(payload);
    } elif isinstance(payload, str) {
        body = payload.encode('utf-8');
    } elif payload is None {
        body = b"";
    } else {
        body = json.dumps(Serializer.serialize(payload, api_mode=True)).encode('utf-8');
    }
    return apply_response_choice(Response(content=body, media_type=media_type));
}

impl _param_kind(
    field_name: str,
    field_type: str,
    path_names: list[str],
    method: HTTPMethod,
    type_obj: any = None
) -> ParameterType {
    if field_name in path_names {
        return ParameterType.PATH;
    }
    if type_obj is not None and not isinstance(type_obj, str) {
        if is_upload_type(type_obj) {
            return ParameterType.FILE;
        }
    } elif 'UploadFile' in field_type or 'uploadfile' in field_type.lower() {
        return ParameterType.FILE;
    }
    if method == HTTPMethod.GET {
        return ParameterType.QUERY;
    }
    return ParameterType.BODY;
}

impl walker_parameters(
    server: JacAPIServer,
    walker_name: str,
    walker_cls: type,
    invoke_on_root: bool,
    method: HTTPMethod = HTTPMethod.POST
) -> list[APIParameter] {
    restspec: any = target_restspec(walker_cls);
    path_names = path_param_names(str(restspec.path) if restspec?.path else None);
    request_keys = restspec?.params or {};
    fields = server.introspector.introspect_walker(walker_cls)['fields'];
    try {
        hints = get_type_hints(walker_cls.init);
    } except Exception {
        hints = {};
    }
    parameters: list[APIParameter] = [];
    for field_name in fields {
        if field_name == '_jac_spawn_node' and invoke_on_root {
            continue;
        }
        field_type = fields[field_name]['type'];
        type_obj = fields[field_name].get('type_obj')
            if isinstance(fields[field_name], dict)
            else None;
        if type_obj is None {
            type_obj = hints.get(field_name);
        }
        key = 'nd'
            if field_name == '_jac_spawn_node'
            else request_keys.get(field_name) or field_name;
        kind = ParameterType.PATH
            if field_name == '_jac_spawn_node'
            else _param_kind(key, field_type, path_names, method, type_obj);
        parameters.append(
            APIParameter(
                name=key,
                field=field_name if field_name in request_keys else '',
                data_type=field_type,
                type_obj=type_obj,
                required=fields[field_name]['required'],
                default_value=fields[field_name]['default'],
                description=f"Field {field_name} for walker {walker_name}",
                kind=kind
            )
        );
    }
    return parameters;
}

impl walker_callback(
    server: JacAPIServer, walker_name: str
) -> Callable[..., (TransportResponse | StreamingResponse | Response)] {
    requires_auth = server.introspector.is_auth_required_for_walker(walker_name);

    async def callback(
        request: Request, /, nd: (str | None) = None, **kwargs: JsonValue
    ) -> (TransportResponse | StreamingResponse | Response) {
        refused = unknown_caller(request);
        if refused is not None {
            return refused;
        }
        username = request_caller(server, request);
        if requires_auth and not username {
            return _unauthorized();
        }
        if nd {
            kwargs['_jac_spawn_node'] = nd;
        }

        walker_cls = server.introspector.target(walker_name);
        if walker_cls is None {
            return _unavailable('Walker', walker_name);
        }
        mismatch = check_endpoint_contract(
            request, walker_cls, "walker", walker_name, consumer_app()
        );
        if mismatch is not None {
            return mismatch;
        }
        caller = username or Con.GUEST.value;
        idem = idempotency_key(request, caller, server.module_name, walker_name);
        replay = replay_cached(idem);
        if replay is not None {
            return replay;
        }
        result = await server.execution_manager.spawn_walker(
            walker_cls, kwargs, caller
        );
        if isgenerator(result) or isinstance(result, AsyncGenerator) {
            return _stream(result);
        }
        if isinstance(result, dict) and 'error' in result {
            return remember_response(
                idem,
                _failure(result, 'Walker execution failed'),
                committed=bool(result.get('final'))
            );
        }
        return remember_response(
            idem,
            settle_envelope(
                TransportResponse.success(
                    data=result, meta=Meta(extra={'http_status': 200})
                )
            ),
            committed=True
        );
    }
    return callback;
}

impl register_walker_endpoints(server: JacAPIServer) {
    introspector = server.introspector;
    for rec in introspector.served('walker') {
        walker_name = rec.name;
        if introspector.is_scheduled(walker_name) {
            continue;
        }
        restspec: any = introspector.route_spec(walker_name);
        if restspec?.protocol
            and APIProtocol(restspec.protocol)
                in (APIProtocol.WEBHOOK, APIProtocol.WEBSOCKET) {
            continue;
        }
        method: HTTPMethod = (
            HTTPMethod(restspec.method) if restspec?.method else HTTPMethod.POST
        );
        path: str = str(restspec.path) if restspec?.path else f"/walker/{walker_name}";
        requires_auth = introspector.is_auth_required_for_walker(walker_name);
        callback = walker_callback(server, walker_name);
        server.add_endpoint(
            JEndPoint(
                method=method,
                path=f"{path}/{{nd}}",
                callback=callback,
                parameter_source=_walker_parameter_source(
                    server, walker_name, False, method
                ),
                tags=['Walkers'],
                summary=f"Spawn {walker_name} on a node",
                description=f"Spawn the {walker_name} walker on the node named by `nd`.",
                requires_auth=requires_auth,
                forward_undeclared_query_params=False,
                yields_to_declared=True
            )
        );
        server.add_endpoint(
            JEndPoint(
                method=method,
                path=path,
                callback=callback,
                parameter_source=_walker_parameter_source(
                    server, walker_name, True, method
                ),
                tags=['Walkers'],
                summary=f"Spawn {walker_name}",
                description=f"Spawn the {walker_name} walker on the caller's root.",
                requires_auth=requires_auth,
                forward_undeclared_query_params=False
            )
        );
    }
}

impl _walker_parameter_source(
    server: JacAPIServer, walker_name: str, invoke_on_root: bool, method: HTTPMethod
) -> Callable[[], list[APIParameter]] {
    def source -> list[APIParameter] {
        walker_cls = server.introspector.target(walker_name);
        if walker_cls is None {
            return [];
        }
        return walker_parameters(
            server,
            walker_name,
            walker_cls,
            invoke_on_root=invoke_on_root,
            method=method
        );
    }
    return source;
}

impl function_parameters(
    server: JacAPIServer,
    func_name: str,
    func_obj: Callable,
    method: HTTPMethod = HTTPMethod.POST
) -> list[APIParameter] {
    restspec: any = target_restspec(func_obj);
    path_names = path_param_names(str(restspec.path) if restspec?.path else None);
    request_keys = restspec?.params or {};
    fields = server.introspector.introspect_callable(func_obj)['parameters'];
    try {
        hints = get_type_hints(func_obj);
    } except Exception {
        hints = {};
    }
    parameters: list[APIParameter] = [];
    for field_name in fields {
        field_type = fields[field_name]['type'];
        type_obj = fields[field_name].get('type_obj')
            if isinstance(fields[field_name], dict)
            else None;
        if type_obj is None {
            type_obj = hints.get(field_name);
        }
        key = request_keys.get(field_name) or field_name;
        parameters.append(
            APIParameter(
                name=key,
                field=field_name if field_name in request_keys else '',
                data_type=field_type,
                type_obj=type_obj,
                required=fields[field_name]['required'],
                default_value=fields[field_name]['default'],
                description=f"Field {field_name} for function {func_name}",
                kind=_param_kind(key, field_type, path_names, method, type_obj)
            )
        );
    }
    return parameters;
}

impl function_callback(
    server: JacAPIServer, func_name: str, restspec: any
) -> Callable[..., (TransportResponse | StreamingResponse | Response)] {
    requires_auth = server.introspector.is_auth_required_for_function(func_name);
    raw_body: bool = restspec is not None and not restspec.envelope;
    raw_media: str = str(restspec.produces or 'text/plain')
        if restspec
        else 'text/plain';

    async def callback(
        request: Request, /, **kwargs: JsonValue
    ) -> (TransportResponse | StreamingResponse | Response) {
        refused = unknown_caller(request);
        if refused is not None {
            return refused;
        }
        username = request_caller(server, request);
        if requires_auth and not username {
            return _unauthorized();
        }

        func_obj = server.introspector.target(func_name);
        if func_obj is None {
            return _unavailable('Function', func_name);
        }
        mismatch = check_endpoint_contract(
            request, func_obj, "func", func_name, consumer_app()
        );
        if mismatch is not None {
            return mismatch;
        }
        caller = username or Con.GUEST.value;
        idem = idempotency_key(request, caller, server.module_name, func_name);
        replay = replay_cached(idem);
        if replay is not None {
            return replay;
        }
        logger.debug(f"function {func_name}: {sorted(kwargs)}");
        result = await server.execution_manager.execute_function(
            func_obj, kwargs, caller, serialize_result=not raw_body
        );
        if isgenerator(result) or isinstance(result, AsyncGenerator) {
            return _stream(result);
        }
        if isinstance(result, dict) and 'error' in result {
            return remember_response(
                idem,
                _failure(result, 'Function execution failed'),
                committed=bool(result.get('final'))
            );
        }
        if raw_body {
            payload = result.get('result') if isinstance(result, dict) else result;
            return _raw_response(request, payload, raw_media);
        }
        return remember_response(
            idem,
            settle_envelope(
                TransportResponse.success(
                    data=result, meta=Meta(extra={'http_status': 200})
                )
            ),
            committed=True
        );
    }
    return callback;
}

impl register_function_endpoints(server: JacAPIServer) {
    introspector = server.introspector;
    claimed = {
        (HTTPMethod(spec.method or HTTPMethod.POST), str(spec.path))
        for (_name, _kind, spec) in introspector.restspec_routes()
        if spec.path
    };
    for rec in introspector.served('function') {
        func_name = rec.name;
        if introspector.is_scheduled(func_name) {
            continue;
        }
        restspec: any = introspector.route_spec(func_name);
        if restspec?.protocol
            and APIProtocol(restspec.protocol) == APIProtocol.WEBSOCKET {
            continue;
        }
        method: HTTPMethod = (
            HTTPMethod(restspec.method) if restspec?.method else HTTPMethod.POST
        );
        declared = str(restspec.path) if restspec?.path else '';
        default_path = f"/function/{func_name}";
        module_path = f"/function/{rec.qualified or func_name}";
        paths = {declared or default_path};
        if declared in ('', default_path) and (method, module_path) not in claimed {
            paths.add(module_path);
        }
        raw_body: bool = restspec is not None and not restspec.envelope;
        raw_media: (str | None) = (
            str(restspec.produces or 'text/plain') if raw_body else None
        );
        for path in sorted(paths) {
            server.add_endpoint(
                JEndPoint(
                    method=method,
                    path=path,
                    callback=function_callback(server, func_name, restspec),
                    parameter_source=_function_parameter_source(
                        server, func_name, method
                    ),
                    media_type=raw_media,
                    tags=['Functions'],
                    summary=f"Call {func_name}",
                    description=f"Call the {func_name} function.",
                    requires_auth=introspector.is_auth_required_for_function(func_name),
                    forward_undeclared_query_params=False
                )
            );
        }
    }
}

impl _function_parameter_source(
    server: JacAPIServer, func_name: str, method: HTTPMethod
) -> Callable[[], list[APIParameter]] {
    def source -> list[APIParameter] {
        func_obj = server.introspector.target(func_name);
        if func_obj is None {
            return [];
        }
        return function_parameters(server, func_name, func_obj, method=method);
    }
    return source;
}
