glob SYSTEM_PERSONA = """\
    This is a task you must complete by returning only the output.
    Do not include explanations, code, or extra text—only the result.
    """,
     INSTRUCTION_TOOL = """
    Use the tools provided to reach the goal. Call one tool at a time with \
    proper args—no explanations, no narration. Think step by step, invoking tools \
    as needed. When done, always call finish_tool(output) to return the final
    output. Only use tools.
    """;

def _media_entries(value: any, semstr: str) -> list[any];

def _with_type_sems(semstr: str, type_info: any) -> str;


impl MTRuntime.factory(mtir: MTIR) -> MTRuntime {
    caller = mtir.caller;
    args = mtir.args;
    call_params = mtir.call_params;
    ir_info = mtir.ir_info;

    if "method" in call_params {
        import warnings;
        warnings.warn(
            "'method' parameter is deprecated and has no effect. "
            "For tool usage, just pass tools=[...] directly to by llm().",
            DeprecationWarning,
            stacklevel=2
        );
        del call_params["method"];
    }

    has_mtir = ir_info is not None;
    fn_info = ir_info if isinstance(ir_info, FunctionInfo) else None;
    ir_tools = fn_info.tools if fn_info else None;

    raw_tools_arg = call_params.get("tools", []);
    raw_tools: list[Callable | Tool | McpTool] = raw_tools_arg
        if isinstance(raw_tools_arg, list)
        else [];
    tools: list[Tool | McpTool] = [];
    local_idx = 0;
    for func in raw_tools {
        if isinstance(func, (Tool, McpTool)) {
            tools.append(func);
            continue;
        }
        if ir_tools is not None and local_idx < len(ir_tools) {
            tools.append(Tool(func, info=ir_tools[local_idx]));
        } else {
            tools.append(Tool(func));
        }
        local_idx += 1;
    }

    inputs_detail: list[str] = [];
    media_inputs: list[any] = [];
    if fn_info is not None and fn_info.params is not None {
        params = [param for param in fn_info.params];
        params_by_name = {param.name: param for param in params};
        for (key, value) in args.items() {
            param = params_by_name.get(key)
                if isinstance(key, str)
                else (params[key] if key < len(params) else None);
            param_sem = _with_type_sems(param.semstr or "", param.type_info)
                if param is not None
                else "";
            media = _media_entries(value, param_sem);
            if media {
                media_inputs.extend(media);
                continue;
            }
            if isinstance(key, str) {
                inputs_detail.append(f"{key} = {(value, param_sem)}");
            } elif param is not None {
                inputs_detail.append(f"{param.name} = {(value, param_sem)}");
            } else {
                inputs_detail.append(f"arg = {(value, param_sem)}");
            }
        }
    } else {
        param_names = list(inspect.signature(caller).parameters.keys());
        for (key, value) in args.items() {
            media = _media_entries(value, "");
            if media {
                media_inputs.extend(media);
                continue;
            }

            if isinstance(key, str) {
                inputs_detail.append(f"{key} = {value}");
            } else {
                if key < len(param_names) {
                    inputs_detail.append(f"{param_names[key]} = {value}");
                } else {
                    inputs_detail.append(f"arg = {value}");
                }
            }
        }
    }
    incl_info = call_params.get("incl_info");
    if incl_info and isinstance(incl_info, dict) {
        for (key, value) in incl_info.items() {
            media = _media_entries(value, "");
            if media {
                media_inputs.extend(media);
            } else {
                if has_mtir {
                    inputs_detail.append(f"{key} = {(value, "")}");
                } else {
                    inputs_detail.append(f"{key} = {value}");
                }
            }
        }
    }
    caller_obj: object = caller;
    if isinstance(caller_obj, MethodType) {
        bound_self = caller_obj.__self__;
        parent_info = fn_info.parent_class if isinstance(fn_info, MethodInfo) else None;
        if has_mtir {
            inputs_detail.insert(
                0, f"self = {(bound_self, _with_type_sems('', parent_info))}"
            );
        } else {
            inputs_detail.insert(0, f"self = {bound_self}");
        }
    }

    return_type = get_type_hints(caller).get("return");
    image_kind = image_resp_kind(return_type);
    system_content = "" if image_kind else SYSTEM_PERSONA;
    try {
        import from jaclang.project.config { find_project_root }
        import from pathlib { Path }

        caller_file = inspect.getfile(caller);
        project_root_result = find_project_root(Path(caller_file).parent);
        project_dir = project_root_result[0] if project_root_result else None;

        config_system_prompt = get_byllm_config(project_dir).get_system_prompt();
        if config_system_prompt {
            system_content = config_system_prompt;
        }
    } except Exception {}

    call_system_prompt = call_params.get("system_prompt");
    if callable(call_system_prompt) {
        try {
            call_system_prompt = call_system_prompt();
        } except Exception {
            call_system_prompt = None;
        }
    }
    if call_system_prompt {
        system_content = f"{system_content}\n\n{call_system_prompt}"
            if system_content
            else str(call_system_prompt);
    }

    conv_arg = call_params.get("conversation");
    conv_msgs: list[MessageType] = [];
    conv_list_ref: object = None;
    if isinstance(conv_arg, list) {
        conv_list_ref = conv_arg;
        for item in conv_arg {
            if _is_system_message(item) {
                continue;
            }
            m: any = item;
            if isinstance(m, Message) {
                conv_msgs.append(m);
            } elif isinstance(m, dict) {
                reconstructed: any = Message.from_dict(m);
                conv_msgs.append(reconstructed);
            } elif hasattr(m, "model_dump") {
                conv_msgs.append(Message.from_dict(m.model_dump(exclude_none=True)));
            } else {
                conv_msgs.append(m);
            }
        }
    }

    sys_msg = Message(
        role=MessageRole.SYSTEM,
        content=system_content + (INSTRUCTION_TOOL if tools else ""),
    );
    user_msg = Message(
        role=MessageRole.USER,
        content=[
            Text(
                (
                    (fn_info.semstr if fn_info else None)
                    or Tool.get_func_description(caller)
                )
                    + "\n\n"
                    + "\n".join(inputs_detail)
            ),
            *media_inputs,

        ],
    );
    messages: list[MessageType] = [sys_msg, *conv_msgs, user_msg];

    is_streaming = bool(call_params.get("stream", False));
    if is_streaming
        and return_type is not str
        and call_params.get("stream_handler") is None {
        raise ConfigurationError(
            "Streaming responses are only supported for str return types. "
            "Pass a stream_handler to receive stream events for a structured "
            "return type (e.g. `visit [-->] by model(stream=True, "
            "stream_handler=fn)`)."
        );
    }
    if image_kind and (is_streaming or len(tools) > 0) {
        raise ConfigurationError(
            "An Image return type is served by one image-generation call, which "
            "takes no tools and does not stream. Drop tools= and stream= from "
            "this `by` call, or return text and generate the image from a tool."
        );
    }
    if len(tools) > 0 {
        if return_type is None {
            tools.append(Tool.make_finish_tool(str));
        } else {
            tools.append(
                Tool.make_finish_tool(
                    return_type, fn_info.return_type if fn_info else None
                )
            );
        }
    }
    mt_run = MTRuntime(
        messages=messages,
        tools=tools,
        resp_type=return_type,
        stream=is_streaming,
        call_params=call_params,
        mtir=mtir
    );

    if conv_list_ref is not None {
        mt_run._conversation_list = conv_list_ref;
    }

    return mt_run;
}

impl MTRuntime.add_message(message: MessageType) -> None {
    self.messages.append(message);
}


impl MTRuntime.add_scaffolding_message(message: MessageType) -> None {
    self.messages.append(message);
    self._scaffolding_ids.append(id(message));
}

impl MTRuntime.get_msg_list -> list[dict[str, object] | LiteLLMMessage] {
    return [
        msg.to_dict() if isinstance(msg, Message) else msg
        for msg in map(_without_blank_text, self.messages)
        if msg is not None
    ];
}


impl MTRuntime.write_back_conversation -> None {
    if self._conversation_list is None {
        return;
    }
    out: list[dict[str, any]] = [];
    for msg in self.get_history_for_persist() {
        m: any = msg;
        if hasattr(m, "to_dict") {
            out.append(m.to_dict());
        } elif isinstance(m, dict) {
            out.append(dict(m));
        } elif hasattr(m, "model_dump") {
            try {
                out.append(m.model_dump());
            } except Exception {
                out.append({"raw": str(m)});
            }
        }
    }
    conv_list = self._conversation_list;
    if conv_list is not None {
        conv_list[:] = out;
    }
}


def _is_system_message(msg: any) -> bool;


def _is_finish_tool_call(tc: any) -> bool;

def _is_finish_result(msg: any) -> bool;

def _tool_calls_of(msg: any) -> list[any];

def _with_tool_calls(msg: any, tool_calls: list[any]) -> any;

def _without_blank_text(msg: any) -> any;

def _drop_unanswered_calls(msgs: list[any]) -> list[any];

def _results_after(msgs: list[any], start: int) -> set[str];

impl MTRuntime.get_history_for_persist -> list[MessageType] {
    scaff_ids = set(self._scaffolding_ids);
    out: list[any] = [];
    for msg in self.messages {
        if id(msg) in scaff_ids or _is_system_message(msg) {
            continue;
        }
        msg = _without_blank_text(msg);
        if msg is None {
            continue;
        }

        if not (
            isinstance(msg, Message)
            or isinstance(msg, dict)
            or hasattr(msg, "to_dict")
            or hasattr(msg, "model_dump")
        ) {
            continue;
        }
        if _is_finish_result(msg) {
            continue;
        }
        tool_calls = _tool_calls_of(msg);
        if tool_calls and all(_is_finish_tool_call(tc) for tc in tool_calls) {
            continue;
        }
        out.append(msg);
    }
    return _drop_unanswered_calls(out);
}

impl MTRuntime.parse_response(response: str) -> any {
    if self.resp_type is None or self.resp_type is str or response.strip() == "" {
        return response;
    }
    if self.resp_type {
        try {
            json_dict = json.loads(response);
            return json_to_instance(json_dict, self.resp_type);
        } except OutputConversionError {
            raise;
        } except Exception as e {
            type_name = type_display_name(self.resp_type);
            err = OutputConversionError(
                f"Failed to convert LLM output to '{type_name}': {e}"
            );
            setattr(err, "raw_output", response);
            raise err from e;
        }
    }
    return response;
}

impl MTRuntime.get_tool(tool_name: str) -> Tool | McpTool | None {
    for tool in self.tools {
        if tool.get_name() == tool_name {
            return tool;
        }
    }
    return None;
}

impl MTRuntime.get_tool_list -> list[dict[str, any]] {
    return [tool.get_json_schema() for tool in self.tools];
}

impl MTRuntime.get_output_schema -> dict[str, any] | None {
    assert (len(self.tools) == 0 or self.get_tool("finish_tool") is not None);
    if len(self.tools) == 0 {
        return self.get_typed_output_schema();
    }

    return None;
}

impl MTRuntime.get_typed_output_schema -> dict[str, any] | None {
    if self.resp_type is None or self.resp_type is str {
        return None;
    }

    owner = self.mtir;
    owner_info = owner.ir_info if owner else None;
    return_type_info = owner_info.return_type
        if isinstance(owner_info, FunctionInfo)
        else None;
    return type_to_schema(resp_type=self.resp_type, info=return_type_info);
}

impl MTIR.runtime.getter -> MTRuntime {
    return MTRuntime.factory(self);
}

impl _is_system_message(msg: any) -> bool {
    role = msg.get("role") if isinstance(msg, dict) else msg?.role;
    return role == MessageRole.SYSTEM;
}


impl _is_finish_tool_call(tc: any) -> bool {
    if tc?.function and hasattr(tc.function, "name") {
        return tc.function.name == "finish_tool";
    }
    if isinstance(tc, dict) {
        return (tc.get("function") or {}).get("name", "") == "finish_tool";
    }
    return False;
}

impl _is_finish_result(msg: any) -> bool {
    role: any = msg.get("role") if isinstance(msg, dict) else msg?.role;
    name: any = msg.get("name") if isinstance(msg, dict) else msg?.name;
    return role == MessageRole.TOOL and name == "finish_tool";
}

impl _tool_calls_of(msg: any) -> list[any] {
    tool_calls: any = msg.get("tool_calls")
        if isinstance(msg, dict)
        else msg?.tool_calls;
    return tool_calls or [];
}

impl _with_tool_calls(msg: any, tool_calls: list[any]) -> any {
    if isinstance(msg, dict) {
        edited = dict(msg);
        if tool_calls {
            edited["tool_calls"] = tool_calls;
        } else {
            edited.pop("tool_calls", None);
        }
        return edited;
    }
    edited = copy.copy(msg);
    setattr(edited, "tool_calls", tool_calls or None);
    return edited;
}

impl _without_blank_text(msg: any) -> any {
    role: any = msg.get("role") if isinstance(msg, dict) else msg?.role;
    content: any = msg.get("content") if isinstance(msg, dict) else msg?.content;
    if role != MessageRole.ASSISTANT
        or not isinstance(content, str)
        or content.strip() {
        return msg;
    }
    if not _tool_calls_of(msg) {
        return None;
    }
    if isinstance(msg, dict) {
        edited = dict(msg);
        edited["content"] = None;
        return edited;
    }
    edited = copy.copy(msg);
    setattr(edited, "content", None);
    return edited;
}

impl _drop_unanswered_calls(msgs: list[any]) -> list[any] {
    out: list[any] = [];
    for (i, msg) in enumerate(msgs) {
        tool_calls = _tool_calls_of(msg);
        if not tool_calls {
            out.append(msg);
            continue;
        }
        answered = _results_after(msgs, i + 1);
        kept: list[any] = [];
        for tc in tool_calls {
            call_id: any = tc.get("id") if isinstance(tc, dict) else tc?.id;
            if str(call_id or "") in answered {
                kept.append(tc);
            }
        }
        if len(kept) == len(tool_calls) {
            out.append(msg);
            continue;
        }
        content: any = msg.get("content") if isinstance(msg, dict) else msg?.content;
        if kept or content {
            out.append(_with_tool_calls(msg, kept));
        }
    }
    return out;
}

impl _results_after(msgs: list[any], start: int) -> set[str] {
    answered: set[str] = set();
    for i in range(start, len(msgs)) {
        msg = msgs[i];
        role: any = msg.get("role") if isinstance(msg, dict) else msg?.role;
        if role != MessageRole.TOOL {
            break;
        }
        result_id: any = msg.get("tool_call_id")
            if isinstance(msg, dict)
            else msg?.tool_call_id;
        answered.add(str(result_id or ""));
    }
    return answered;
}

impl _media_entries(value: any, semstr: str) -> list[any] {
    media = as_media_list(value);
    return [] if media is None else [(media[0], semstr), *media[1:]];
}

impl _with_type_sems(semstr: str, type_info: any) -> str {
    if not isinstance(type_info, ClassInfo) {
        return semstr;
    }
    notes = [semstr, type_info.semstr or ""];
    notes.extend(
        f"{f.name}: {f.semstr}"
        for f in type_info.fields
        if f.semstr
    );
    return "; ".join(
        note
        for note in notes
        if note
    );
}
