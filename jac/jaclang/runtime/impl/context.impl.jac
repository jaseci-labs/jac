import os;
import from typing { cast }
import from uuid { UUID }

impl ExecutionContext.postinit -> None {
    if self._parent is not None {
        self.base_path_dir = self._parent.base_path_dir;
        self.full_target_path = self.full_target_path or self._parent.full_target_path;
        self.mem = self._parent.mem.new_session(self.full_target_path or '')
            if self._own_session
            else self._parent.mem;
        return;
    }

    if self.base_path_dir is None {
        self.base_path_dir = JacRuntime.get_base_path_dir();
    }
    if self.full_target_path is None {
        self.full_target_path = JacRuntime.get_full_target_path();
    }

    if self.base_path_dir is None {
        self.mem = Memory();
        return;
    }

    self.mem = Session(base_path=self.base_path_dir, target_path=self.full_target_path);
}


impl ExecutionContext.system_root.getter -> NodeAnchor {
    self._resolve_roots();
    return cast(NodeAnchor, self._system_root);
}

impl ExecutionContext.user_root.getter -> NodeAnchor {
    self._resolve_roots();
    return cast(NodeAnchor, self._user_root);
}

impl ExecutionContext.entry_node.getter -> NodeAnchor {
    self._resolve_roots();
    return cast(NodeAnchor, self._entry_node);
}

impl ExecutionContext._resolve_roots -> None {
    if self._system_root is not None {
        return;
    }
    outer = self._parent;
    if outer is not None and self.mem is outer.mem {
        self._system_root = outer.system_root;
        self._user_root = outer.user_root;
        self._entry_node = outer.entry_node;
        return;
    }
    seed = cast(NodeAnchor, Root().__jac__);
    seed.id = UUID(Con.SUPER_ROOT_UUID);
    self._system_root = seed;
    self._user_root = seed;
    self._entry_node = seed;
    stored = cast((NodeAnchor | None), self.mem.get(UUID(Con.SUPER_ROOT_UUID)));
    if not isinstance(stored, NodeAnchor) {
        self.mem.put(seed);
        return;
    }
    self._system_root = stored;
    if self._user_root is seed {
        self._user_root = stored;
    }
    if self._entry_node is seed {
        self._entry_node = stored;
    }
}

impl ExecutionContext._get_anchor(anchor_id: str) -> NodeAnchor {
    id = UUID(anchor_id);

    anchor = self.mem.get(id);
    if not isinstance(anchor, NodeAnchor) {
        raise MissingAnchorError(anchor_id=anchor_id);
    }
    return anchor;
}

impl ExecutionContext.set_user_root(root_id: str) -> None {
    self._resolve_roots();
    self._user_root = self._get_anchor(root_id);
    self._principals = None;
    self._entry_node = self._user_root;
}

impl ExecutionContext.set_entry_node(entry_node: (str | None)) -> None {
    self._resolve_roots();
    self._entry_node = self._get_anchor(entry_node) if entry_node else self.user_root;
}

impl ExecutionContext.close -> None {
    if self._parent is not None and self.mem is self._parent.mem {
        return;
    }

    self.mem.close();

    self.run_pending_effects();
}

impl ExecutionContext.aclose -> None {
    if self._parent is not None and self.mem is self._parent.mem {
        return;
    }

    try {
        await self.mem.aclose();
    } except asyncio.CancelledError {
        self.run_pending_effects();
        raise;
    }

    self.run_pending_effects();
}

impl ExecutionContext.on_commit(callback: Callable) -> None {
    self.pending_effects.append(callback);
}

impl ExecutionContext.run_pending_effects -> None {
    if not self.pending_effects {
        return;
    }
    effects = self.pending_effects;
    self.pending_effects = [];
    self.mem.unseal_scan();
    try {
        for effect in effects {
            try {
                effect();
            } except Exception as e {
                logger.error(f"on_commit effect failed: {e}");
                state = self.call_state.get(None);
                if state is not None and state.committed {
                    self.mem.note_effect_failure(e);
                }
            }
        }
    } finally {
        self.mem.unseal_scan();
    }
}

impl ExecutionContext.note_traversal_reads(origins: list[NodeAnchor]) -> None {
    for anchor in origins {
        if isinstance(anchor, NodeAnchor) and anchor.id is not None {
            self.read_versions.setdefault(anchor.id, anchor.version);
        }
    }
}

impl ExecutionContext.get_root -> Root {
    return cast(Root, self.user_root.archetype);
}

impl ExecutionContext._aget_anchor(anchor_id: str) -> NodeAnchor {
    id = UUID(anchor_id);
    anchor = await self.mem.aget(id);
    if not isinstance(anchor, NodeAnchor) {
        raise MissingAnchorError(anchor_id=anchor_id);
    }
    return anchor;
}

impl ExecutionContext.aset_user_root(root_id: str) -> None {
    self._resolve_roots();
    self._user_root = await self._aget_anchor(root_id);
    self._principals = None;
    self._entry_node = self._user_root;
}


impl ExecutionContext.bind_stream(value: any) -> any {
    import inspect;

    context = self;
    if inspect.isgenerator(value) {
        def stream -> Generator[any, None, None] {
            entered = False;
            try {
                yield None;
                context.mem.unit_enter();
                entered = True;
                while True {
                    token = JacRuntime.push_request_context(context);
                    try {
                        item = next(value);
                    } except StopIteration {
                        if context.mem.unit_depth() == 1 {
                            context.mem.commit();
                        }
                        entered = False;
                        context.mem.unit_exit();
                        return;
                    } finally {
                        JacRuntime.reset_request_context(token);
                    }
                    yield item;
                }
            } except BaseException {
                if entered {
                    entered = False;
                    if context.mem.unit_depth() == 1 {
                        context.mem.abort();
                    }
                    context.mem.unit_exit();
                }
                raise;
            } finally {
                token = JacRuntime.push_request_context(context);
                try {
                    try {
                        value.close();
                    } finally {
                        context.close();
                    }
                } finally {
                    JacRuntime.reset_request_context(token);
                }
            }
        }
        wrapped: Generator[any, None, None] = stream();
        next(wrapped);
        return wrapped;
    }
    if inspect.isasyncgen(value) {
        async def astream -> AsyncGenerator[any, None] {
            entered = False;
            try {
                yield None;
                context.mem.unit_enter();
                entered = True;
                while True {
                    token = JacRuntime.push_request_context(context);
                    try {
                        item = await value.__anext__();
                    } except StopAsyncIteration {
                        if context.mem.unit_depth() == 1 {
                            await context.mem.acommit();
                        }
                        entered = False;
                        await context.mem.aunit_exit();
                        return;
                    } finally {
                        JacRuntime.reset_request_context(token);
                    }
                    yield item;
                }
            } except BaseException {
                if entered {
                    entered = False;
                    if context.mem.unit_depth() == 1 {
                        await context.mem.aabort();
                    }
                    await context.mem.aunit_exit();
                }
                raise;
            } finally {
                token = JacRuntime.push_request_context(context);
                try {
                    try {
                        await value.aclose();
                    } finally {
                        await context.aclose();
                    }
                } finally {
                    JacRuntime.reset_request_context(token);
                }
            }
        }
        wrapped_async: AsyncGenerator[any, None] = astream();
        await wrapped_async.__anext__();
        return wrapped_async;
    }
    return value;
}

impl ExecutionContext.for_target(
    target: object, parent: ExecutionContext, user_root_id: str
) -> ExecutionContext {
    application = application_of(target);
    caller = application_for(parent.full_target_path or '');
    if application is None or caller is None or application is caller {
        context = ExecutionContext(_parent=parent);
    } else {
        context = ExecutionContext(
            _parent=parent, _own_session=True, full_target_path=application.entry
        );
    }
    try {
        await context.aset_user_root(user_root_id);
    } except BaseException {
        context.mem.abort();
        context.close();
        raise;
    }
    return context;
}
