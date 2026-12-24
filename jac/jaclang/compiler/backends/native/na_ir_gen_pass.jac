import os;
import sys;

glob GEN_PENDING_FLAG_OFF: int = 8,
     GEN_PENDING_TYPE_OFF: int = 16,
     GEN_PENDING_OBJ_OFF: int = 24,
     GEN_PENDING_MSG_OFF: int = 32,
     GEN_FRAME_HEADER: int = 40,
     CALLING_CONVENTIONS: dict[str, str] = {"__preserve_none": "preserve_nonecc"};

glob UTF8_CURSOR_MIN_BYTES: int = 64,
     UTF8_CURSOR_WAYS: int = 4,
     UTF8_CURSOR_WORDS: int = 8,
     UTF8_CURSOR_BASE: int = 0,
     UTF8_CURSOR_DATA: int = 1,
     UTF8_CURSOR_LEN: int = 2,
     UTF8_CURSOR_EPOCH: int = 3,
     UTF8_CURSOR_TOTAL: int = 4,
     UTF8_CURSOR_K: int = 5,
     UTF8_CURSOR_OFF: int = 6,
     UTF8_CURSOR_USED: int = 7;

glob UNBOUND_ROLE_READ: int = 0,
     UNBOUND_ROLE_ASSIGN: int = 1,
     UNBOUND_ROLE_AUG: int = 2,
     UNBOUND_ROLE_SKIP: int = 3,
     UNBOUND_ROLE_EXCLUDE: int = 4;

def _jc_optional_payload(semantic: (TypeBase | None)) -> (TypeBase | None);

def _restore_entry[V](table: dict[str, V], key: str, prior: (V | None));

obj NativeFinalizer {
    has body: uni.FinallyStmt | None,
        function: ir.Function,
        loop_depth: int,
        handler_depth: int,
        pop_handler: bool = False,
        context_exit: tuple[ir.Value, ir.Function] | None = None,
        gen_exit: tuple[ir.Value, ir.Type] | None = None,
        exc_drop: tuple[ir.Value, ir.Value] | None = None;
}

obj NativeErrorHandler {
    has dispatch: ir.Block;
}

obj NativeGeneratorHandler(NativeErrorHandler) {
    has state: ir.Value,
        depth: ir.Value | None = None;
}

obj NativeGeneratorCellInit {
    has name: str,
        cell_name: str,
        slot_off: int,
        val_type: ir.Type,
        param_index: int | None = None;
}

obj NativeSpreadArg {
    has value: ir.Value,
        is_list: bool = False;
}

obj NativeCtorParam {
    has name: str,
        type: ir.Type,
        fallback: uni.Expr | None = None,
        positional: bool = True;
}

obj NativeComprehension {
    has comprs: list[uni.InnerCompr],
        kind: str,
        acc: ir.Value,
        key_expr: uni.UniNode,
        val_expr: uni.UniNode | None = None,
        spec: str = "";
}

obj NativeIterCallback {
    has function: ir.Value,
        function_type: ir.FunctionType,
        env: ir.Value | None = None;
}

obj NativeGeneratorState {
    has resume_fn: ir.Function,
        frame_i8: ir.Value,
        out_i8: ir.Value,
        elem_type: ir.Type,
        func_name: str,
        cursor: int = GEN_FRAME_HEADER,
        slots: list[tuple[str, int, ir.Type]] = [],
        resume_blocks: list[ir.Block] = [],
        cell_inits: list[NativeGeneratorCellInit] = [];
}

obj NativeBindingState {
    has local_vars: dict[str, ir.Value],
        param_vars: set[str],
        borrowed_vars: set[str],
        owned_tuple_vars: set[str],
        nogc_owned_str_vars: set[str],
        region_handle_vars: set[str],
        var_list_elem_struct: dict[str, ir.Type | None],
        closure_cell_vars: set[str],
        closure_cell_handles: dict[str, ir.Value];
}

obj NativeUnboundFacts {
    has frame: uni.UniNode,
        guarded: set[str],
        reads: set[int],
        augs: set[int];
}

obj NativeFunctionState {
    has bindings: NativeBindingState,
        _builder: ir.IRBuilder | None,
        scope: LexicalScope,
        region_open_stack: list[int],
        loop_stack: list[tuple[ir.Block, ir.Block]],
        _self_owned: bool,
        _self_arch: str | None,
        _di_current_sp: ir.DIValue | None,
        _gen_ctx: NativeGeneratorState | None,
        _gen_try_stack: list[NativeGeneratorHandler],
        _slot_try_stack: list[NativeErrorHandler],
        _finally_stack: list[NativeFinalizer],
        _caught_error_stack:
            list[tuple[ir.Function, tuple[ir.Value, ir.Value, ir.Value]]];
}

obj PendingImport {
    has decl: uni.Ability,
        layout: (NativeModuleLayout | None),
        module_key: tuple[str, str],
        binds_bare: bool;
}

obj ImportedFunctions(FunctionSource) {
    has lowering: NaIRGenPass,
        by_name: dict[str, PendingImport] = {},
        by_key: dict[tuple[str, str], PendingImport] = {};

    override def provides(name: str) -> bool;
    override def resolve(name: str) -> (ir.Function | None);
    def forget(pending: PendingImport, owner_name: str);
}

walker NaIRGenPass(CompilerPass) {
    static has contract: PassContract = PassContract(
        requires=(
            AnalysisFact.TYPE_OF,
            AnalysisFact.CFG_SUCC,
            AnalysisFact.OWNERSHIP,
            AnalysisFact.CAPABILITY,
            AnalysisFact.RC_FACTS,

        )
    );

    has module: uni.Module,
        _llvm_module: (ir.Module | None) = None,
        _type_map: (dict[str, ir.Type] | None) = None,
        _complex_struct_type: (ir.IdentifiedStructType | None) = None,
        _range_struct_type: (ir.IdentifiedStructType | None) = None,
        _slice_struct_type: (ir.IdentifiedStructType | None) = None,
        _jacval_type: (ir.IdentifiedStructType | None) = None,
        _builder: (ir.IRBuilder | None) = None,
        scope: LexicalScope = LexicalScope(),
        borrow_param_args: dict[str, set[int]] = {},
        local_vars: dict[str, ir.Value] = {},
        param_vars: set[str] = set(),
        _unlowered_locals: dict[str, set[str]] = {},
        _unbound_memo: dict[int, NativeUnboundFacts] = {},
        _unbound_flags: dict[str, ir.Value] = {},
        _unbound_early: dict[str, ir.Value] = {},
        flow_future_meta: dict[int, tuple[ir.Type, ir.Type]] = {},
        drop_fn_registry: dict[str, ir.Function] = {},
        has_native_code: bool = False,
        native_tests: list[tuple[str, str, str, int]] = [],
        _fmt_strings: dict[str, ir.GlobalVariable] = {},
        _interned_strs: dict[str, ir.GlobalVariable] = {},
        _str_literal_text: dict[int, str] = {},
        extern_funcs: dict[str, ir.Function] = {},
        clib_extern_names: set[str] = set(),
        clib_extern_fns: dict[str, ir.Function] = {},
        _pending_clib_abilities: list[uni.Ability] = [],
        _pending_clib_globals: list[tuple[uni.Assignment, (str | None), uni.Module]] = [],
        clib_struct_names: set[str] = set(),
        clib_struct_abi_types: dict[str, ir.Type] = {},
        clib_globals: dict[str, tuple[ir.GlobalVariable, any]] = {},
        _clib_definitions: dict[str, uni.Ability] = {},
        _foreign_clib_abilities: dict[str, uni.Ability] = {},
        _shared_raise_blocks: dict[str, ir.Block] = {},
        _clib_exports: dict[str, ir.Function] = {},
        _direct_c_entries: list[tuple[ir.Function, ir.Function]] = [],
        _static_closure_fns: dict[str, ir.Function] = {},
        _clib_data_inits: list[tuple[ir.GlobalVariable, uni.Expr, any]] = [],
        _c_strings: dict[str, ir.GlobalVariable] = {},
        _foreign_modules: list[uni.Module] = [],
        _foreign_structs: (dict[str, list[tuple[str, str | None]]] | None) = None,
        _foreign_model_nmods: int = -1,
        _foreign_fn_decls: (dict[str, dict[str, any]] | None) = None,
        _foreign_fns_nmods: int = -1,
        clib_fn_abi: dict[str, dict[str, any]] = {},
        clib_vtable_structs: set[str] = set(),
        clib_fnptr_str_ret: dict[str, set[str]] = {},
        clib_trampoline_funcs: dict[str, ir.Function] = {},
        enum_values: dict[str, ir.Constant] = {},
        enum_types: dict[str, ir.IntType] = {},
        enum_string_values: dict[str, list[tuple[str, str, int]]] = {},
        enum_value_arrays: dict[str, ir.GlobalVariable] = {},
        enum_name_arrays: dict[str, ir.GlobalVariable] = {},
        enum_member_ordinal: dict[str, int] = {},
        enum_int_values: dict[str, list[tuple[int, int]]] = {},
        enum_ordinal_fns: dict[str, ir.Function] = {},
        _unencodable_enums: set[str] = set(),
        struct_field_enum_type: dict[str, dict[str, str]] = {},
        struct_field_elem_keys: dict[str, dict[str, list[str | None]]] = {},
        loop_stack: list[tuple[ir.Block, ir.Block]] = [],
        _loop_coll_seq: int = 0,
        _str_count: int = 0,
        struct_types: dict[str, ir.IdentifiedStructType] = {},
        struct_field_indices: dict[str, dict[str, int]] = {},
        struct_field_order: dict[str, list[str]] = {},
        struct_field_types: dict[str, dict[str, ir.Type]] = {},
        struct_field_defaults: dict[str, dict[str, uni.Expr]] = {},
        struct_constructor_order: dict[str, list[str]] = {},
        struct_field_foreign: dict[str, set[str]] = {},
        struct_field_opaque: dict[str, dict[str, str]] = {},
        struct_field_erased_tv: dict[str, dict[str, list[str]]] = {},
        arch_type_params: dict[str, list[str]] = {},
        struct_field_inline: dict[str, set[str]] = {},
        struct_field_borrow: dict[str, set[str]] = {},
        struct_field_text: dict[str, dict[str, str]] = {},
        _subclassed_arch_names: (set[str] | None) = None,
        _aos_deciding: set[str] = set(),
        _self_owned: bool = False,
        _slot_try_stack: list[NativeErrorHandler] = [],
        _tail_call_site: (uni.UniNode | None) = None,
        _finally_stack: list[NativeFinalizer] = [],
        _caught_error_stack:
            list[tuple[ir.Function, tuple[ir.Value, ir.Value, ir.Value]]] = [],
        _exc_bindings:
            list[
                tuple[
                    ir.Function,
                    str,
                    ir.Value,
                    ir.Value,
                    tuple[ir.Value, ir.Value, ir.Value]
                ]
            ] = [],
        _slot_caught_drops: dict[int, tuple[ir.Value, ir.Value]] = {},
        _unbound_caught_slots: dict[int, ir.Value] = {},
        _exc_context_fn: (ir.Function | None) = None,
        _exc_context_inl_fn: (ir.Function | None) = None,
        method_funcs: dict[str, ir.Function] = {},
        static_methods: dict[str, bool] = {},
        static_fields: dict[str, ir.GlobalVariable] = {},
        static_field_types: dict[str, ir.Type] = {},
        _global_init_nodes: list[tuple[str, uni.Expr, ir.Type]] = [],
        func_ret_type_key: dict[str, str] = {},
        func_ret_elem_keys: dict[str, list[str | None]] = {},
        list_types: dict[str, ir.IdentifiedStructType] = {},
        list_helpers: dict[str, dict[str, any]] = {},
        var_list_elem_struct: dict[str, ir.Type | None] = {},
        _pending_list_elem_struct: (ir.Type | None) = None,
        _self_arch: (str | None) = None,
        parent_field_start: dict[str, dict[str, int]] = {},
        arch_ast_map: dict[str, uni.Archetype] = {},
        vtable_layouts: dict[str, list[str]] = {},
        vtable_method_indices: dict[str, dict[str, int]] = {},
        vtable_globals: dict[str, ir.GlobalVariable] = {},
        _non_overridden_methods: dict[str, set[str]] = {},
        _struct_source_mod: dict[str, str] = {},
        _enum_source_name: dict[str, str] = {},
        _native_skipped_methods: set[str] = set(),
        _native_skipped_import_origin: dict[str, set[str]] = {},
        _legality: (NativeLegality | None) = None,
        _claimed_units: set[int] = set(),
        _internal_errors: list[Alert] = [],
        _deps_deferred: bool = False,
        _native_import_walk: list[tuple[str, uni.Module]] = [],
        _native_imports_walked: bool = False,
        _sig_decl_kind: (str | None) = None,
        _class_name_consts: dict[str, ir.Constant] = {},
        _isa_fn: (ir.Function | None) = None,
        _isa_seq_fn: (ir.Function | None) = None,
        _isa_h_fn: (ir.Function | None) = None,
        _isa_vt_fn: (ir.Function | None) = None,
        _isa_mro_fn: (ir.Function | None) = None,
        _isa_miss_sites: int = 0,
        _isa_vtobj_fn: (ir.Function | None) = None,
        _vtable_nodes: list[ir.GlobalVariable] = [],
        _cstr_hash_fn: (ir.Function | None) = None,
        _fmt_int_fn: (ir.Function | None) = None,
        _runtime_class_name_fn: (ir.Function | None) = None,
        _class_ctor_lookup_fn: (ir.Function | None) = None,
        _class_record_lookup_fn: (ir.Function | None) = None,
        _class_static_lookup_fn: (ir.Function | None) = None,
        _class_ctor_records: list[tuple[ir.GlobalVariable, int]] = [],
        _class_display_fn: (ir.Function | None) = None,
        _vtable_less_reach: (set[str] | None) = None,
        _short_mro_reach: (dict[str, list[str]] | None) = None,
        osp_type_tag_field: dict[str, int] = {},
        osp_reports_field: dict[str, int] = {},
        osp_thunk_funcs: dict[str, ir.Function] = {},
        _osp_thunk_uid: int = 0,
        imported_osp_archs: dict[str, tuple[str, str]] = {},
        _osp_kernel_mod: (uni.Module | None) = None,
        _osp_graph_mod: (uni.Module | None) = None,
        _fmt_kernel_mod: (object | None) = None,
        _osp_rt_global: (ir.GlobalVariable | None) = None,
        _osp_setup_fn: (ir.Function | None) = None,
        _osp_ensure_fn: (ir.Function | None) = None,
        _osp_sync_fn: (ir.Function | None) = None,
        _osp_reclaim_fn: (ir.Function | None) = None,
        _osp_edge_reclaim_fn: (ir.Function | None) = None,
        _osp_visit_temps: list[ir.Value] = [],
        _osp_reclaim_done: bool = False,
        _unit_prefix: str = "",
        _unit_prefixes: dict[str, str] = {},
        _native_dep_paths: list[str] = [],
        _typed_only_imports: set[str] = set(),
        _full_ast_cache: dict[str, uni.Module] = {},
        _pub_symbols: set[str] = set(),
        _unit_exports: dict[str, NativeExport] = {},
        _demoted_names: set[str] = set(),
        _seam_stub_ids: set[int] = set(),
        _native_test_nodes: dict[str, uni.Test] = {},
        _lowering_issues: list[NativeLoweringIssue] = [],
        tuple_types: dict[str, ir.LiteralStructType] = {},
        global_vars: dict[str, ir.GlobalVariable] = {},
        global_var_types: dict[str, ir.Type] = {},
        dict_types: dict[str, ir.IdentifiedStructType] = {},
        dict_helpers: dict[str, dict[str, any]] = {},
        set_types: dict[str, ir.IdentifiedStructType] = {},
        set_helpers: dict[str, dict[str, any]] = {},
        _peer_container_ty: (ir.Type | None) = None,
        _bound_expr_node: (uni.UniNode | None) = None,
        _bound_expr_value: (ir.Value | None) = None,
        _null_safe_trailer: (uni.AtomTrailer | None) = None,
        _exc_state_type: (ir.Type | None) = None,
        _setjmp_functions: list[ir.Function] = [],
        _exc_context_cache: dict[int, ir.Value] = {},
        _exc_push_fn: (ir.Function | None) = None,
        _exc_pop_fn: (ir.Function | None) = None,
        _exc_raise_fn: (ir.Function | None) = None,
        _exc_type_registry: dict[str, int] = {"Exception": 0},
        _exc_type_counter: int = 1,
        _rt_error_msgs: dict[str, ir.GlobalVariable] = {},
        _file_struct_type: (ir.Type | None) = None,
        _file_helpers_emitted: bool = False,
        _binary_file_struct_type: (ir.Type | None) = None,
        _binary_file_helpers_emitted: bool = False,
        _bytes_struct_type: (ir.Type | None) = None,
        _bytes_repr_function: (ir.Function | None) = None,
        _bytes_search_function: (ir.Function | None) = None,
        _bytes_decode_function: (ir.Function | None) = None,
        _name_lookup_function: (ir.Function | None) = None,
        _codec_lookup_function: (ir.Function | None) = None,
        _float_repr_function: (ir.Function | None) = None,
        _repr_fns: dict[str, ir.Function] = {},
        _eq_fns: dict[str, ir.Function] = {},
        _jac_iter_type: (ir.Type | None) = None,
        _iter_structs_registered: bool = False,
        _iter_next_fns: dict[str, ir.Function] = {},
        _iter_uid: int = 0,
        _native_emitters: (dict[str, object] | None) = None,
        _native_builtin_emitter: (object | None) = None,
        _primitive_method_name_cache: (dict[str, set[str]] | None) = None,
        _rc_debug_codegen: bool = False,
        rc_helpers_emitted: bool = False,
        rc_alloc_fn: (ir.Function | None) = None,
        rc_retain_fn: (ir.Function | None) = None,
        rc_release_simple_fn: (ir.Function | None) = None,
        rc_release_impl_fn: (ir.Function | None) = None,
        rc_release_acyclic_fn: (ir.Function | None) = None,
        rc_possible_root_fn: (ir.Function | None) = None,
        rc_set_type_fn: (ir.Function | None) = None,
        rc_gc_disable_fn: (ir.Function | None) = None,
        rc_gc_enable_fn: (ir.Function | None) = None,
        rc_gc_disabled_gv: (ir.GlobalVariable | None) = None,
        rc_cycles_enable_fn: (ir.Function | None) = None,
        rc_release_depth_gv: (ir.GlobalVariable | None) = None,
        rc_cycles_enabled_gv: (ir.GlobalVariable | None) = None,
        rc_debug_gv: (ir.GlobalVariable | None) = None,
        rc_alloc_id_gv: (ir.GlobalVariable | None) = None,
        rc_threaded_gv: (ir.GlobalVariable | None) = None,
        rc_live_head_gv: (ir.GlobalVariable | None) = None,
        rc_ctx_op_gv: (ir.GlobalVariable | None) = None,
        rc_ctx_loc_gv: (ir.GlobalVariable | None) = None,
        malloc_fn: (ir.Function | None) = None,
        free_fn: (ir.Function | None) = None,
        rc_safe_free_fn: (ir.Function | None) = None,
        rc_free_block_fn: (ir.Function | None) = None,
        _list_anchors: dict[int, tuple[ir.Value, ir.Value]] = {},
        str_len_fn: (ir.Function | None) = None,
        str_truthy_fn: (ir.Function | None) = None,
        str_stamp_fn: (ir.Function | None) = None,
        str_new_fn: (ir.Function | None) = None,
        str_cmp_fn: (ir.Function | None) = None,
        str_cmp3_fn: (ir.Function | None) = None,
        str_fnv_fn: (ir.Function | None) = None,
        str_dup_fn: (ir.Function | None) = None,
        str_len_raw_fn: (ir.Function | None) = None,
        str_wrap_fn: (ir.Function | None) = None,
        str_wrap_raw_fn: (ir.Function | None) = None,
        str_import_fn: (ir.Function | None) = None,
        str_unwrap_fn: (ir.Function | None) = None,
        str_materialize_fn: (ir.Function | None) = None,
        str_isascii_fn: (ir.Function | None) = None,
        utf8_cplen_fn: (ir.Function | None) = None,
        utf8_cp_off_fn: (ir.Function | None) = None,
        utf8_cp_count_fn: (ir.Function | None) = None,
        utf8_cp_len_at_fn: (ir.Function | None) = None,
        utf8_char_at_fn: (ir.Function | None) = None,
        utf8_advance_fn: (ir.Function | None) = None,
        utf8_prev_fn: (ir.Function | None) = None,
        utf8_decode_fn: (ir.Function | None) = None,
        utf8_unit_in_fn: (ir.Function | None) = None,
        utf8_gather_fn: (ir.Function | None) = None,
        _str_desc_ty: (ir.IdentifiedStructType | None) = None,
        _last_inplace_handled: bool = False,
        rc_roots_buf_gv: (ir.GlobalVariable | None) = None,
        rc_roots_cap_gv: (ir.GlobalVariable | None) = None,
        rc_roots_count_gv: (ir.GlobalVariable | None) = None,
        rc_roots_threshold_gv: (ir.GlobalVariable | None) = None,
        rc_traced_gv: (ir.GlobalVariable | None) = None,
        rc_collecting_gv: (ir.GlobalVariable | None) = None,
        rc_push_root_fn: (ir.Function | None) = None,
        rc_garbage_buf_gv: (ir.GlobalVariable | None) = None,
        rc_garbage_cap_gv: (ir.GlobalVariable | None) = None,
        rc_garbage_count_gv: (ir.GlobalVariable | None) = None,
        rc_push_garbage_fn: (ir.Function | None) = None,
        rc_collect_cycles_fn: (ir.Function | None) = None,
        rc_trace_lookup_fn: (ir.Function | None) = None,
        rc_trace_pairs: dict[str, tuple[ir.Function, ir.Function]] = {},
        rc_treg_find_fn: (ir.Function | None) = None,
        rc_treg_register_fn: (ir.Function | None) = None,
        rc_treg_final: bool = False,
        rc_retains_emitted: int = 0,
        rc_releases_emitted: int = 0,
        rc_ops_elided: int = 0,
        rc_stack_promotions: int = 0,
        struct_trace_fns: dict[str, ir.Function] = {},
        struct_release_fns: dict[str, ir.Function] = {},
        tuple_release_fns: dict[str, ir.Function] = {},
        tuple_trace_fns: dict[str, ir.Function] = {},
        struct_drop_fns: dict[str, ir.Function] = {},
        struct_drop_body_fns: dict[str, ir.Function] = {},
        container_drop_fns: dict[str, ir.Function] = {},
        container_layouts: dict[str, dict[str, any]] = {},
        struct_drop_hooks: dict[str, ir.Function] = {},
        struct_drop_fields_fns: dict[str, ir.Function] = {},
        region_handle_vars: set[str] = set(),
        region_open_stack: list[int] = [],
        rc_region_allocs: int = 0,
        _region_kernel_registered: bool = False,
        _managed_ctor_node: int = 0,
        clib_declared_sigs: dict[str, tuple[ir.Type, list[ir.Type]]] = {},
        borrowed_vars: set[str] = set(),
        owned_tuple_vars: set[str] = set(),
        nogc_owned_str_vars: set[str] = set(),
        list_release_fns: dict[str, ir.Function] = {},
        dict_release_fns: dict[str, ir.Function] = {},
        set_release_fns: dict[str, ir.Function] = {},
        _struct_bodies_done: set[str] = set(),
        _native_stdlib_modules: set[str] = set(),
        _native_module_imports: set[str] = set(),
        _stdlib_helpers_emitted: set[str] = set(),
        _global_origins: dict[str, str] = {},
        _glob_import_sources: dict[str, str] = {},
        _native_import_items: list[tuple[uni.ModuleItem, str, str]] = [],
        _clib_paths: list[str] = [],
        _clib_symbol_lib: dict[str, str] = {},
        _lowered_type_cache: dict[tuple[TypeBase, str], ir.Type] = {},
        di_file: (ir.DIValue | None) = None,
        di_cu: (ir.DIValue | None) = None,
        _di_current_sp: (ir.DIValue | None) = None,
        _func_loc: dict[str, int] = {},
        _func_def_mod: dict[str, str] = {},
        _module_functions: dict[tuple[str, str], ir.Function] = {},
        _imports: (ImportedFunctions | None) = None,
        _linked_fn_decls: dict[int, tuple[ir.Function | None, uni.Ability]] = {},
        _pyb_base_memo: dict[str, tuple[str, str] | None] = {},
        _pyb_helper_fns: dict[str, ir.Function] = {},
        _pending_lambda_captures: (list[tuple[str, ir.Value]] | None) = None,
        _nested_predecl:
            dict[
                uni.Ability,
                tuple[ir.Function, list[tuple[str, str, ir.Type]], list[str], ir.Type]
            ] = {},
        _bytearray_fns: dict[str, ir.Function] = {},
        generator_fns: dict[str, uni.Ability] = {},
        generic_fns: dict[str, uni.Ability] = {},
        _generic_methods: dict[str, uni.Ability] = {},
        _mono_fns: dict[str, ir.Function] = {},
        _mono_solution: (dict[str, TypeBase] | None) = None,
        _mono_mangle_map: (dict[str, str] | None) = None,
        _ct_bindings: dict[str, CtValue] = {},
        _gen_ctx: NativeGeneratorState | None = None,
        _gen_try_stack: list[NativeGeneratorHandler] = [],
        _ctxmgr_call_ok: int = 0,
        _copy_fns: dict[str, ir.Function] = {},
        decorated_fns:
            dict[
                str,
                tuple[ir.Function, ir.GlobalVariable, list[str], ir.FunctionType]
            ] = {},
        closure_cell_vars: set[str] = set(),
        closure_cell_handles: dict[str, ir.Value] = {},
        closure_sig_registry:
            dict[str, tuple[ir.IdentifiedStructType, ir.FunctionType]] = {},
        _closure_sig_keys: dict[str, str] = {},
        _closure_cell_structs: dict[str, str] = {},
        loop_links: LoopLinks = LoopLinks(),
        closure_pass_links: dict[str, dict[str, PassLink]] = {},
        closure_rebinds: dict[str, set[str]] = {},
        _pass_link_structs: dict[str, str] = {},
        _pass_link_slots: dict[str, tuple[ir.Value, str, str]] = {},
        _helper_structs: set[str] = set(),
        closure_thunks: dict[str, ir.Function] = {},
        _closure_boxed_fns: dict[str, ir.Function] = {},
        _gradual_closure_sigs: set[str] = set(),
        _closure_boxed_specs: dict[str, tuple[str, str]] = {},
        _fn_def_nodes: dict[str, uni.UniNode] = {},
        _closure_uid: int = 0,
        _fresh_fn_values: set[str] = set(),
        _nested_fn_frames: dict[str, ir.Function] = {},
        _opt_struct_types: dict[str, ir.IdentifiedStructType] = {},
        _loop_rebind_memo: dict[tuple[int, str], bool] = {};

    has builder: ir.IRBuilder { getter; }
    has llvm_module: ir.Module { getter; }
    has type_map: dict[str, ir.Type] { getter; }
    has complex_struct_type: ir.IdentifiedStructType { getter; }
    has range_struct_type: ir.IdentifiedStructType { getter; }
    has slice_struct_type: ir.IdentifiedStructType { getter; }
    has jacval_type: ir.IdentifiedStructType { getter; }

    def _register_region_kernel -> None;
    def _region_kernel_fn(name: str) -> ir.Function;
    def _emit_region_tls_slot -> None;
    def _emit_tls_slot(
        slot_name: str,
        get_name: str,
        set_name: str,
        destructor: ir.Function | None = None
    ) -> tuple[ir.Function, ir.Function];

    def _emit_tls_ready_key(
        accessor: ir.Function,
        state_gv: ir.GlobalVariable,
        key_gv: ir.GlobalVariable,
        init_fn: ir.Function
    ) -> ir.Value;

    def _get_exception_context_fn -> ir.Function;
    def _get_exception_context_inl_fn -> ir.Function;
    def _exception_handler_slot(
        b: ir.IRBuilder, context: (ir.Value | None) = None
    ) -> ir.Value;

    def _region_i64(val: ir.Value, name: str = "rgn.i64") -> ir.Value;
    def _region_ptr(val: ir.Value, name: str = "rgn.p") -> ir.Value;
    def _region_new_handle -> ir.Value;
    def _region_current -> ir.Value;
    def _region_of_value(val: ir.Value) -> ir.Value;
    def _region_enter(hdl: ir.Value) -> None;
    def _region_leave -> None;
    def _emit_region_leaves(count: int) -> None;
    def _region_depth -> ir.Value;
    def _region_depth_if_used -> ir.Value;
    def _region_unwind(depth: ir.Value) -> None;
    def _region_open_test -> ir.Value;
    def _region_c_entry_escape -> (ir.Value | None);
    def _region_c_entry_restore(saved: (ir.Value | None)) -> None;
    def _region_alloc_object(
        hdl: ir.Value, size: ir.Value, type_name: (str | None)
    ) -> ir.Value;

    def _region_partition(hdl: ir.Value) -> ir.Value;
    def _region_owns(ptr: ir.Value) -> ir.Value;
    def _emit_region_handle_drop(alloca: ir.Value, var_name: str) -> None;
    def _register_region_handle_var(nd: uni.Assignment, var_name: str) -> None;
    def _lower_partition_unpack(nd: uni.Assignment) -> bool;
    def _emit_struct_drop_fields_fn(type_name: str) -> (ir.Function | None);
    def _get_or_declare_extern(
        name: str, ret_type: ir.Type, arg_types: list[ir.Type], var_arg: bool = False
    ) -> ir.Function;

    def _extern_address_cast(
        builder: ir.IRBuilder, value: ir.Value, target: ir.Type
    ) -> ir.Value;

    def _get_printf -> ir.Function;
    def _emit_print(nd: uni.FuncCall) -> (ir.Value | None);
    def _get_fmt_string(fmt: str) -> ir.GlobalVariable;
    def _get_snprintf_fmt(fmt: str) -> ir.GlobalVariable;
    def _codegen_multistring(nd: uni.MultiString) -> (ir.Value | None);
    def _codegen_string(nd: uni.String) -> (ir.Value | None);
    def _codegen_fstring(nd: uni.FString) -> (ir.Value | None);
    def _fstr_none_select(val: ir.Value) -> ir.Value;
    def _fstring_spec_text(spec: uni.Expr) -> (str | None);
    def _fstring_spec_to_printf(spec: str, kind: str) -> (tuple[str, str] | None);
    def _bool_text(b: ir.IRBuilder, flag: ir.Value, name: str) -> ir.Value;
    def _int_text_arg(val: ir.Value, unsigned: bool) -> ir.Value;
    def _get_fmt_int_fn -> ir.Function;
    def _emit_fmt_int(
        b: ir.IRBuilder, val: ir.Value, out: ir.Value, unsigned: bool
    ) -> ir.Value;

    def _fstring_direct(
        fmt_parts: list[str], args: list[ir.Value]
    ) -> (ir.Value | None);

    def _emit_value_repr(
        val: ir.Value, type_node: (uni.UniNode | None)
    ) -> (ir.Value | None);

    def _emit_dyn_spec_format(
        val: ir.Value, spec_val: ir.Value, part: uni.FormattedValue
    ) -> (ir.Value | None);

    def _static_str_struct_const(data: bytes) -> tuple[ir.Type, ir.Constant];
    def _make_global_string(text: str, name_prefix: str = ".str") -> ir.Value;
    def _emit_optional_str(
        val: ir.Value, part: (uni.UniNode | None), repr_mode: bool = False
    ) -> (ir.Value | None);

    def _codegen_string_index(
        target_val: ir.Value,
        index_val: ir.Value,
        len_val: (ir.Value | None) = None,
        root_val: (ir.Value | None) = None
    ) -> (ir.Value | None);

    def _fstring_str_fit(val: ir.Value, directive: str) -> tuple[str, list[ir.Value]];
    def _emit_is_strip_char(ch: ir.Value, charset: (ir.Value | None)) -> ir.Value;
    def _codegen_str_strip_chars(
        str_val: ir.Value, charset: (ir.Value | None), do_left: bool, do_right: bool
    ) -> (ir.Value | None);

    def _codegen_str_strip_units(
        str_val: ir.Value,
        slen: ir.Value,
        charset: ir.Value,
        do_left: bool,
        do_right: bool
    ) -> ir.Value;

    def _emit_whitespace_width(
        text: ir.Value, cursor: ir.Value, length: ir.Value, reverse: bool
    ) -> ir.Value;

    def _codegen_str_split_whitespace(
        text: ir.Value, maxsplit: ir.Value | None = None, reverse: bool = False
    ) -> ir.Value;

    def _codegen_str_splitlines(
        text: ir.Value, keepends: ir.Value | None = None
    ) -> ir.Value;

    def _codegen_str_split(
        str_val: ir.Value,
        sep_val: ir.Value,
        maxsplit: ir.Value | None = None,
        reverse: bool = False
    ) -> (ir.Value | None);

    def _emit_norm_slice_bounds(
        slice_node: uni.Slice, src_len: ir.Value
    ) -> (tuple[ir.Value, ir.Value, ir.Value, ir.Value] | None);

    def _codegen_list_slice(
        target_val: ir.Value, slice_node: uni.Slice, elem_type_name: str
    ) -> (ir.Value | None);

    def _codegen_string_slice(
        target_val: ir.Value, slice_node: uni.Slice, base_node: object = None
    ) -> (ir.Value | None);

    def _hl_view_base_licensed(base_node: object) -> bool;
    def _emit_sys_argv -> (ir.Value | None);
    def _emit_sys_stream(stream: str) -> (ir.Value | None);
    def _emit_sys_exit(args: list[ir.Value]) -> (ir.Value | None);
    def _emit_float_repr(fv: ir.Value) -> ir.Value;
    def _emit_opt_repr(opt_val: ir.Value) -> (ir.Value | None);
    def _float_repr_fn -> ir.Function;
    def _ensure_bytearray_type -> ir.Type;
    def _bytearray_runtime_fns -> dict[str, ir.Function];
    def _bytearray_src_of(val: ir.Value) -> (tuple[ir.Value, ir.Value] | None);
    def _dispatch_bytearray_method(
        method_name: str, recv: ir.Value, nd: uni.FuncCall
    ) -> (ir.Value | None);

    def _emit_struct_pack_into(
        nd: uni.FuncCall,
        params: Sequence[uni.Expr | uni.KWPair],
        fields: list[tuple[str, int, bool]],
        total: int,
        little: bool
    ) -> (ir.Value | None);

    def _get_bytes_struct_type -> ir.Type;
    def _bytes_alloc(n: ir.Value) -> ir.Value;
    def _bytes_data_ptr(bv: ir.Value) -> ir.Value;
    def _bytes_len_val(bv: ir.Value) -> ir.Value;
    def _bytes_from_raw(src: ir.Value, n: ir.Value) -> ir.Value;
    def _make_global_bytes(data: bytes) -> ir.Value;
    def _is_bytes_value(v: ir.Value) -> bool;
    def _codegen_bytes_index(bv: ir.Value, idx: ir.Value) -> (ir.Value | None);
    def _codegen_bytes_slice(bv: ir.Value, slice_node: uni.Slice) -> (ir.Value | None);
    def _emit_bytes_eq(left: ir.Value, right: ir.Value, negate: bool) -> ir.Value;
    def _is_bytes_type(t: ir.Type) -> bool;
    def _emit_bytes_truthy(bv: ir.Value) -> ir.Value;
    def _emit_bytes_repeat(bv: ir.Value, count: ir.Value) -> ir.Value;
    def _enter_bindings(inherit: bool = False) -> NativeBindingState;
    def _leave_bindings(state: NativeBindingState, release: bool = False) -> None;
    def _shadow_bindings(names: list[str]) -> None;
    def _enter_function(func: ir.Function) -> NativeFunctionState;
    def _bind_function_parameter(
        name: str, value: ir.Value, borrowed: bool = True, rebound: bool = False
    ) -> None;

    def _leave_function(state: NativeFunctionState) -> None;
    def _emit_bytes_contains(needle: ir.Value, haystack: ir.Value) -> ir.Value;
    def _emit_bytes_cmp(left: ir.Value, right: ir.Value, op_sym: str) -> ir.Value;
    def _emit_bytes_repr(bv: ir.Value) -> ir.Value;
    def _bytes_repr_fn -> ir.Function;
    def _bytes_search_fn -> ir.Function;
    def _emit_bytes_needle(
        needle: ir.Value
    ) -> (tuple[ir.Value, ir.Value, ir.Value] | None);

    def _emit_bytes_search(
        target: ir.Value, args: list[ir.Value], mode: str, missing: str = ""
    ) -> (ir.Value | None);

    def _decode_literal(arg_node: (uni.UniNode | None)) -> (str | None);
    def _private_cstr(data: bytes, name: str) -> ir.Value;
    def _name_lookup_fn -> ir.Function;
    def _codec_lookup_fn -> ir.Function;
    def _bytes_decode_fn -> ir.Function;
    def _emit_bytes_decode(
        target: ir.Value,
        args: list[ir.Value],
        kwargs: dict[str, uni.UniNode],
        call_node: (uni.UniNode | None)
    ) -> (ir.Value | None);

    def _emit_decode_failure(
        data: ir.Value,
        codec: ir.Value,
        errors: ir.Value,
        info: ir.Value,
        errors_name: (ir.Value | None),
        errors_literal: (str | None)
    ) -> None;

    def _codegen_call(nd: uni.FuncCall) -> (ir.Value | None);
    def _codegen_callable_value(
        nd: uni.FuncCall, value: ir.Value, captures: list[tuple[str, ir.Value]]
    ) -> (ir.Value | None);

    def _codegen_synthetic_call(
        target: uni.Expr,
        params: list[uni.Expr | uni.KWPair],
        origin: uni.Expr,
        result_type: TypeBase | None
    ) -> (ir.Value | None);

    def _codegen_sized_builtin_call(
        nd: uni.FuncCall, func_name: (str | None), call_kind: str
    ) -> (ir.Value | None);

    def _codegen_intrinsic(
        nd: uni.FuncCall, intr: IntrinsicEntry
    ) -> (ir.Value | None);

    def _emit_intrinsic_misuse(
        nd: uni.FuncCall, intr: IntrinsicEntry, reason: str
    ) -> None;

    def _intrinsic_operand(
        nd: uni.FuncCall, intr: IntrinsicEntry, arg: uni.Expr, spec: str
    ) -> (ir.Value | None);

    def _emit_intrinsic_rc_runtime(
        nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
    ) -> (ir.Value | None);

    def _emit_intrinsic_float_bits(
        nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
    ) -> (ir.Value | None);

    def _emit_intrinsic_bits_float(
        nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
    ) -> (ir.Value | None);

    def _emit_intrinsic_mem_load(
        nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
    ) -> (ir.Value | None);

    def _emit_intrinsic_mem_store(
        nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
    ) -> (ir.Value | None);

    def _emit_intrinsic_atomic_xchg(
        nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
    ) -> (ir.Value | None);

    def _calling_convention_of(decorators: (Sequence[uni.Expr] | None)) -> str;
    def _field_call_convention(nd: uni.FuncCall) -> str;
    def _emit_intrinsic_c_thread_local(
        nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
    ) -> (ir.Value | None);

    def _intrinsic_memory_order(
        nd: uni.FuncCall, intr: IntrinsicEntry, arg: uni.Expr, kind: str
    ) -> (str | None);

    def _emit_intrinsic_atomic(
        nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
    ) -> (ir.Value | None);

    def _emit_intrinsic_call_dtor(
        nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
    ) -> (ir.Value | None);

    def _emit_intrinsic_region_tls(
        nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
    ) -> (ir.Value | None);

    def _emit_intrinsic_buffer_data(
        nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
    ) -> (ir.Value | None);

    def _emit_intrinsic_str_data(
        nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
    ) -> (ir.Value | None);

    def _emit_intrinsic_ref_addr(
        nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
    ) -> (ir.Value | None);

    def _emit_intrinsic_alloca(
        nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
    ) -> (ir.Value | None);

    def _emit_intrinsic_list_data(
        nd: uni.FuncCall, intr: IntrinsicEntry, args: list[uni.Expr]
    ) -> (ir.Value | None);

    def _native_module_call_target(nd: uni.FuncCall) -> tuple[str, str] | None;
    def _builtin_getattr_call(nd: uni.FuncCall) -> bool;
    def _native_getattr_alias_for_symbol(sym: uni.Symbol) -> tuple[str, str] | None;
    def _native_getattr_alias_target(nd: uni.FuncCall) -> tuple[str, str] | None;
    def _native_module_member_ability(
        module_name: str, member_name: str, nd: uni.FuncCall
    ) -> (uni.Ability | None);

    def _native_getattr_alias_scope(nd: uni.UniNode) -> (uni.UniNode | None);
    def _stdlib_intercept_covers(module_name: str, func_name: str) -> bool;
    def _emit_stdlib_intercept(
        module_name: str, func_name: str, nd: uni.FuncCall
    ) -> (ir.Value | None);

    def _from_imported_intercept(nd: uni.FuncCall) -> tuple[str, str] | None;
    def _emit_unsupported_builtin_call(nd: uni.FuncCall, func_name: str) -> None;
    def _empty_ctor_args_of(nd: uni.FuncCall) -> list[TypeBase];
    def _container_type_args(t: any) -> list[TypeBase];
    def _unwrap_cfg_expr(e: any) -> any;
    def _spec_from_container_ptr(t: (ir.Type | None)) -> (str | None);
    def _call_args_lowered(
        nd: uni.UniNode, func: ir.Function, func_name: str, coerced: list[ir.Value]
    ) -> bool;

    def _emit_new(nd: uni.FuncCall) -> (ir.Value | None);
    def _codegen_decorated_call(nd: uni.FuncCall, func_name: str) -> (ir.Value | None);
    def _emit_isinstance(nd: uni.FuncCall) -> (ir.Value | None);
    def _emit_buffer_isinstance(
        tag: ir.Value, payload: ir.Value, names: list[str]
    ) -> (ir.Value | None);

    def _source_may_hold_bytes(source_type: (TypeBase | None)) -> bool;
    def _emit_isinstance_ptr_tags(operand: ir.Value, tags: list[int]) -> ir.Value;
    def _isinstance_type_name(nd: uni.UniNode) -> (str | None);
    def _isinstance_target_names(
        nd: uni.FuncCall, operand: ir.Value, type_arg: uni.UniNode
    ) -> (list[str] | None);

    def _isinstance_operand_is_pyb(nd: uni.FuncCall, operand: ir.Value) -> bool;
    def _isinstance_abc_reduction(
        type_expr: uni.UniNode, name: str
    ) -> (list[str] | None);

    def _isinstance_static_verdict(name: str, operand: ir.Value) -> (bool | None);
    def _enum_union_tags(
        operand_expr: uni.UniNode, names: list[str]
    ) -> tuple[list[int], list[str]];

    def _arch_alias_target(nd: (uni.UniNode | None)) -> (str | None);
    def _emit_isinstance_user(
        nd: uni.FuncCall, operand: ir.Value, names: list[str]
    ) -> (ir.Value | None);

    def _emit_isinstance_core(
        nd: uni.FuncCall, operand: ir.Value
    ) -> (ir.Value | None);

    def _emit_isinstance_mixed(
        nd: uni.FuncCall, operand: ir.Value, tags: list[int], names: list[str]
    ) -> (ir.Value | None);

    def _jacval_tags_for_type(name: str) -> list[int];
    def _erased_generic_ctor(nd: uni.FuncCall) -> (str | None);
    def _linked_callee_decl(func: (ir.Function | None)) -> (uni.Ability | None);
    def _callee_sig_of(
        nd: uni.FuncCall, func: (ir.Function | None) = None
    ) -> (uni.FuncSignature | None);

    def _arch_init_sig_of(type_name: str) -> (uni.FuncSignature | None);
    def _arch_init_params_of(type_name: str) -> (list[uni.ParamVar] | None);
    def _codegen_call_args(nd: uni.FuncCall) -> list[ir.Value];
    def _coerce_narrowed_arg(
        nd: (uni.UniNode | None), val: (ir.Value | None)
    ) -> (ir.Value | None);

    def _codegen_receiver(nd: (uni.UniNode | None)) -> (ir.Value | None);
    def _emit_take_ref(value: ir.Value, op: str, loc: str = "") -> None;
    def _codegen_bound_args(
        nd: uni.FuncCall, func: ir.Function, self_offset: int = 0
    ) -> list[ir.Value];

    def _emit_pack_slot_refusal(nd: uni.FuncCall, star: str) -> None;
    def _codegen_varargs_list(
        nd: uni.FuncCall,
        extras: list[uni.Expr | NativeSpreadArg],
        expected: (ir.Type | None)
    ) -> (ir.Value | None);

    def _codegen_kwargs_dict(
        nd: uni.FuncCall,
        leftover: dict[str, uni.Expr],
        expected: (ir.Type | None),
        order: (list[str | uni.Expr] | None) = None,
        bind_records: (list[dict[str, any]] | None) = None
    ) -> (ir.Value | None);

    def _merge_dict_into(
        dst: ir.Value,
        src: ir.Value,
        helpers: dict[str, any],
        dict_key: str,
        loc: str,
        skip_keys: (ir.Value | None) = None
    ) -> bool;

    def _prep_kwbind_record(
        name: str,
        slot_type: ir.Type,
        args_idx: int,
        stored: ir.Value,
        bound_kind: (str | None),
        required_kind: (str | None),
        erased: bool = False,
        erased_want: (ir.Type | None) = None
    ) -> dict[str, any];

    def _emit_kw_spread_refusal(nd: uni.FuncCall) -> None;
    def _str_dict_helpers_of(value: ir.Value) -> (dict[str, any] | None);
    def _bind_kw_spread(
        spread: ir.Value,
        helpers: dict[str, any],
        bind_records: list[dict[str, any]],
        loc: str,
        deferred: (list[tuple[ir.Value, str]] | None) = None
    ) -> ir.Value;

    def _kw_spread_fail(
        is_error: ir.Value, msg: str, deferred: (list[tuple[ir.Value, str]] | None)
    ) -> None;

    def _kw_spread_value_fits(value_type: ir.Type, slot_type: ir.Type) -> bool;
    def _consume_kw_spreads(
        nd: uni.FuncCall,
        order: list[str | uni.Expr],
        bind_records: list[dict[str, any]]
    ) -> None;

    def _default_arg_fallback(t: ir.Type) -> ir.Value;
    def _try_flow_future(nd: uni.ConcurrentExpr) -> (ir.Value | None);
    def _flow_future_licensed(nd: uni.ConcurrentExpr) -> (uni.Name | None);
    def _clib_struct_layout(name: str) -> tuple[int, int, list[tuple[int, bool, int]]];
    def _foreign_model -> dict[str, list[tuple[str, str | None]]];
    def _foreign_fns -> dict[str, dict[str, any]];
    def _clib_c_type(name: str) -> ir.Type;
    def _clib_materialize_c_ptr(jac_ptr: ir.Value, name: str) -> ir.Value;
    def _clib_box_c_ptr(c_ptr: ir.Value, name: str) -> ir.Value;
    def _clib_alloc_box(name: str) -> ir.Value;
    def _codegen_clib_call(
        func: ir.Function,
        func_name: str,
        args: list[ir.Value],
        copybacks: (list[tuple[ir.Value, ir.Value, any]] | None) = None
    ) -> (ir.Value | None);

    def _clib_reinterpret(val: ir.Value, want: ir.Type, name: str) -> ir.Value;
    def _foreign_struct_name_of_type(t: any) -> (str | None);
    def _lower_c_interop_type(t: any) -> (ir.Type | None);
    def _ptr_view_type -> ir.Type;
    def _c_scalar_llvm(t: any) -> (ir.Type | None);
    def _c_load_scalar(slot: ir.Value, t: any, name: str) -> ir.Value;
    def _c_store_scalar(value: ir.Value, slot: ir.Value, t: any) -> None;
    def _pinned_scalar_box(elem: any) -> (str | None);
    def _foreign_copy_box(src_ptr: ir.Value, name: str) -> ir.Value;
    def _c_elem_info(elem: any) -> (tuple[ir.Type, (str | None)] | None);
    def _c_view_elem_ptr(
        view_val: ir.Value, idx_val: ir.Value, elem_llt: ir.Type
    ) -> ir.Value;

    def _c_view_elem_of(
        nd: uni.AtomTrailer
    ) -> (tuple[ir.Value, any, ir.Type, (str | None)] | None);

    def _codegen_c_interop_trailer(
        nd: uni.AtomTrailer
    ) -> tuple[bool, (ir.Value | None)];

    def _c_interop_store(
        target: uni.AtomTrailer, value: ir.Value, nd: uni.Assignment
    ) -> bool;

    def _foreign_store_bytes(slot: ir.Value, value: ir.Value, sname: str) -> None;
    def _pinned_value_slot(box: ir.Value) -> ir.Value;
    def _codegen_c_interop_call(nd: uni.FuncCall) -> tuple[bool, (ir.Value | None)];
    def _c_vararg(arg: uni.Expr) -> (ir.Value | None);
    def _c_vararg_address(arg: uni.UnaryExpr) -> (ir.Value | None);
    def _c_lent_address(arg: uni.UnaryExpr, elem: any) -> (ir.Value | None);
    def _final_variant_value(nd: uni.Name, value: uni.Expr) -> (uni.Expr | None);
    def _final_scalar_value(nd: uni.Name, value_type: ir.Type) -> (ir.Value | None);
    def _c_va_start(nd: uni.UniNode) -> (ir.Value | None);
    def _c_va_arg(nd: uni.FuncCall, recv: uni.Expr) -> (ir.Value | None);
    def _c_vararg_value(val: ir.Value, arg: uni.Expr) -> (ir.Value | None);
    def _c_ptr_elem_llvm(ptr_type: any) -> (ir.Type | None);
    def _c_ptr_step(
        addr: ir.Value, delta: ir.Value, ptr_type: any, backward: bool
    ) -> ir.Value;

    def _codegen_c_ptr_arith(
        nd: uni.BinaryExpr, op: str
    ) -> tuple[bool, (ir.Value | None)];

    def _is_c_ptr_node(nd: (uni.UniNode | None)) -> bool;
    def _declare_clib_global(
        assign: uni.Assignment, lib: (str | None), owner: uni.Module
    ) -> None;

    def _emit_clib_data_inits -> None;
    def _c_string_global(text: str) -> ir.GlobalVariable;
    def _c_const_init(
        expr: uni.Expr, ctype: any, llt: ir.Type
    ) -> (ir.Constant | None);

    def _c_const_struct(expr: uni.Expr, sname: str) -> (ir.Constant | None);
    def _c_const_address(expr: uni.Expr) -> (ir.Constant | None);
    def _c_function_address(expr: uni.Expr) -> tuple[bool, (ir.Constant | None)];
    def _c_abi_same(have: ir.FunctionType, want: ir.FunctionType) -> bool;
    def _c_calls_directly(target: ir.Function) -> bool;
    def _c_address_of_value(value: (ir.Value | None)) -> (ir.Value | None);
    def _c_const_offset_address(call: uni.UniNode, count: int) -> (ir.Constant | None);
    def _c_literal_address(arg: uni.UniNode) -> (ir.Constant | None);
    def _literal_destination(nd: uni.Int) -> (str | None);
    def _reads_c_callback(nd: uni.Expr) -> bool;
    def _c_const_scalar(expr: uni.Expr, llt: ir.Type) -> (ir.Constant | None);
    def _clib_global_of(nd: uni.Name) -> (tuple[ir.GlobalVariable, any] | None);
    def _c_global_store(target: uni.Name, value: ir.Value, nd: uni.Assignment) -> None;
    def _c_ptr_aug(
        current: ir.Value, rhs: ir.Value, aug_op: str, target_type: any
    ) -> tuple[bool, (ir.Value | None)];

    def _codegen_pin(arg: uni.Expr) -> (ir.Value | None);
    def _c_release_temp(val: ir.Value) -> None;
    def _clib_param_info(p: uni.ParamVar) -> dict[str, any];
    def _clib_param_borrowed(p: uni.ParamVar) -> bool;
    def _clib_ret_is_cptr(sig: uni.FuncSignature) -> bool;
    def _c_decl_type_of(type_expr: uni.UniNode) -> any;
    def _clib_place_ptr(expr: uni.Expr) -> (ir.Value | None);
    def _codegen_clib_args(
        nd: uni.FuncCall,
        func_name: str,
        copybacks: list[tuple[ir.Value, ir.Value, any]]
    ) -> (list[ir.Value] | None);

    def _clib_pointer_arg(val: ir.Value) -> ir.Value;
    def _clib_struct_has_fn_ptr(name: str) -> bool;
    def _clib_detect_vtable_structs -> None;
    def _clib_coerce_callback(val: ir.Value, c_fn_ty: ir.PointerType) -> ir.Value;
    def _clib_cb_coerce_scalar(val: ir.Value, target_type: ir.Type) -> ir.Value;
    def _c_abi_key(sig: ir.FunctionType) -> str;
    def _emit_clib_c_trampoline(
        jac_fn: ir.Function, c_fn_ty: ir.PointerType
    ) -> ir.Function;

    def _emit_clib_trampoline_call(
        tramp: ir.Function, jac_fn: ir.Function, bracket: bool
    ) -> None;

    def _lower_clib_function_type(arch_name: str, fname: str, t: any) -> ir.Type;
    def _clib_fnptr_arg(val: ir.Value, target: ir.Type) -> ir.Value;
    def _clib_fnptr_ret(arch_name: str, fname: str, result: ir.Value) -> ir.Value;
    def _scan_closure_escapes(nd: uni.UniNode, body: Sequence[uni.UniNode]) -> None;
    def _closure_sig_struct(
        fnty: ir.FunctionType
    ) -> tuple[str, ir.IdentifiedStructType, ir.FunctionType];

    def _closure_struct_of(val_type: ir.Type) -> (str | None);
    def _closure_boxed_fn(sig_name: str, target: str = "") -> (ir.Function | None);
    def _closure_boxed_slot_value(sig_name: str, target: str = "") -> ir.Value;
    def _fn_param_defaults(fn_name: str) -> (list[(uni.Expr | None)] | None);
    def _emit_closure_boxed_adapters -> None;
    def _emit_closure_boxed_body(
        sig_name: str, target: str, adapter: ir.Function
    ) -> None;

    def _hold_owned_temp(value: ir.Value, prefix: str) -> (str | None);
    def _drop_held_temp(name: str) -> None;
    def _jacval_crosses(t: ir.Type) -> bool;
    def _codegen_boxed_call(nd: uni.FuncCall, callee: ir.Value) -> (ir.Value | None);
    def _boxed_call_fn -> ir.Function;
    def _static_fn_closure(
        closure_name: str, fn: ir.Function, boxed_sig: str = ""
    ) -> ir.Value;

    def _adapt_closure(val: ir.Value, src_name: str, dst_name: str) -> ir.Value;
    def _fn_identity_struct -> str;
    def _fn_identity_slot(fn: ir.Function) -> (str | None);
    def _fn_value_env(fn: ir.Function) -> (ir.Value | None);
    def _wrap_fn_as_closure_value(val: ir.Value) -> ir.Value;
    def _is_bare_function_value(val: ir.Value) -> bool;
    def _closure_like_type(val_type: ir.Type) -> bool;
    def _callable_signature_of(val_type: ir.Type) -> (ir.FunctionType | None);
    def _closure_cell_struct(slot_type: ir.Type) -> str;
    def _emit_closure_cell(var_name: str, slot_type: ir.Type) -> ir.Value;
    def _register_pass_links(closure: uni.UniNode, target_fn: ir.Function) -> None;
    def _pass_link_struct(cell_name: str) -> str;
    def _current_pass_link(link: PassLink) -> (ir.Value | None);
    def _emit_pass_link_detaches(loop: (LoopStmt | None)) -> None;
    def _codegen_pass_body(loop: LoopStmt) -> None;
    def _binding_slot(var_type: ir.Type, var_name: str) -> ir.Value;
    def _emit_closure_thunk(
        target_fn: ir.Function,
        declared_count: int,
        cap_info: list[tuple[str, str, ir.Type]]
    ) -> ir.Function;

    def _emit_closure_pair(
        target_fn: ir.Function,
        declared_fnty: ir.FunctionType,
        cap_info: list[tuple[str, str, ir.Type]]
    ) -> (ir.Value | None);

    def _emit_closure_value(var_name: str, nd: uni.UniNode) -> (ir.Value | None);
    def _emit_closure_escape_error(var_name: str, nd: uni.UniNode) -> None;
    def _codegen_closure_call(
        nd: uni.FuncCall,
        clos_val: ir.Value,
        struct_name: str,
        none_guard: (ir.Value | None) = None
    ) -> (ir.Value | None);

    def _codegen_list_compr(nd: uni.ListCompr) -> (ir.Value | None);
    def _is_boolean_result_expr(nd: (uni.UniNode | None)) -> bool;
    def _codegen_dict_compr(nd: uni.DictCompr) -> (ir.Value | None);
    def _codegen_set_compr(nd: uni.SetCompr) -> (ir.Value | None);
    def _emit_compr_element(compr: NativeComprehension) -> None;
    def _codegen_compr_walk(compr: NativeComprehension, idx: int) -> None;
    def _codegen_compr_step(
        compr: NativeComprehension, idx: int, next_bb: ir.Block
    ) -> None;

    def _codegen_compr_walk_body(compr: NativeComprehension, idx: int) -> None;
    def _codegen_compr_iter_walk(
        compr: NativeComprehension, idx: int, source: tuple[ir.Value, ir.Type, bool]
    ) -> None;

    def _codegen_compr_range_walk(compr: NativeComprehension, idx: int) -> None;
    def _emit_key_comparison(
        b: ir.IRBuilder,
        key_type: ir.Type,
        stored_val: ir.Value,
        search_val: ir.Value,
        key_size: int = 0
    ) -> ir.Value;

    def _elem_kind(elem_type: ir.Type) -> str;
    def _is_reference_type(ty: ir.Type) -> bool;
    def _emit_jacval_retain_fn -> ir.Function;
    def _emit_jacval_release_fn -> ir.Function;
    def _emit_jacval_rc_fn(fn_name: str, is_retain: bool) -> ir.Function;
    def _container_managed_fields(
        layout: dict[str, any]
    ) -> list[tuple[int, ir.Type, str]];

    def _reject_ptr_into_raw_slot(
        nd: (uni.UniNode | None), value: ir.Value, elem_type: ir.Type, what: str
    ) -> bool;

    def _spread_operand(nd: (uni.UniNode | None)) -> (uni.Expr | None);
    def _container_src_info(val: (ir.Value | None)) -> (dict[str, any] | None);
    def _spread_elem_storage(
        src_info: dict[str, any], operand: (uni.Expr | None)
    ) -> (ir.Type | None);

    def _reject_spread_slot_mismatch(
        nd: (uni.UniNode | None), src_elem: ir.Type, dest_elem: ir.Type, what: str
    ) -> bool;

    def _emit_spread_copy(
        src: ir.Value,
        src_helpers: dict[str, any],
        dest: ir.Value,
        dest_helpers: dict[str, any],
        dest_kind: str,
        loc: str
    ) -> None;

    def _emit_elem_retain(b: ir.IRBuilder, elem_type: ir.Type, val: ir.Value) -> None;
    def _emit_elem_release(b: ir.IRBuilder, elem_type: ir.Type, val: ir.Value) -> None;
    def _emit_elem_trace(
        b: ir.IRBuilder, val: ir.Value, visitor: ir.Value
    ) -> ir.IRBuilder;

    def _container_layout_dense(data_types: list[ir.Type]) -> dict[str, any];
    def _container_layout_hash(
        key_type: ir.Type, val_type: (ir.Type | None)
    ) -> dict[str, any];

    def _container_struct_fields(layout: dict[str, any]) -> list[ir.Type];
    def _emit_live_slot_loop(
        fn: ir.Function,
        b: ir.IRBuilder,
        cont: ir.Value,
        layout: dict[str, any],
        tag: str,
        body_cb: Callable[[ir.IRBuilder, ir.Value, list[ir.Value]], ir.IRBuilder],
        fields: (list[tuple[int, ir.Type]] | None) = None,
        reverse: bool = False
    ) -> ir.IRBuilder;

    def _emit_rc_alloc_container(
        b: ir.IRBuilder,
        container_ptr_type: ir.Type,
        layout: dict[str, any],
        initial_cap: int = 8
    ) -> list[ir.Value];

    def _emit_grow_array(
        b: ir.IRBuilder,
        arr_ptr: ir.Value,
        elem_type: ir.Type,
        cur_len: ir.Value,
        cap_ptr: ir.Value,
        cur_cap: ir.Value
    ) -> ir.Value;

    def _emit_rc_destructor_preamble(
        release_fn: ir.Function, ptr_type: ir.Type
    ) -> tuple[ir.IRBuilder, ir.Block];

    def _emit_container_new_fn(
        fn_name: str,
        container_ptr_type: ir.Type,
        layout: dict[str, any],
        dtor_fn: (ir.Function | None) = None
    ) -> ir.Function;

    def _emit_container_len_fn(
        fn_name: str, container_ptr_type: ir.Type
    ) -> ir.Function;

    def _emit_container_release_fn(
        fn_name: str, container_ptr_type: ir.Type, layout: dict[str, any]
    ) -> ir.Function;

    def _emit_release_header_free(
        release_fn: ir.Function, b: ir.IRBuilder, done_bb: ir.Block
    ) -> None;

    def _emit_array_get_fn(
        fn_name: str,
        container_ptr_type: ir.Type,
        elem_type: ir.Type,
        data_field_idx: int
    ) -> ir.Function;

    def _tuple_box_release_fn(
        struct_type: ir.LiteralStructType
    ) -> (ir.Function | None);

    def _tuple_box_trace_fn(struct_type: ir.LiteralStructType) -> (ir.Function | None);
    def _emit_tuple_box_lifecycle(
        raw: ir.Value, struct_type: ir.LiteralStructType
    ) -> None;

    def _container_type_name(dtor_fn: (ir.Function | None)) -> str;
    def _emit_container_trace_fn(
        trace_fn_name: str, container_ptr_type: ir.Type, layout: dict[str, any]
    ) -> ir.Function;

    def _emit_context_exit(cm: ir.Value, exit_fn: ir.Function) -> ir.Value;
    def _codegen_with(nd: uni.WithStmt) -> None;
    def _codegen_with_recursive(
        exprs: Sequence[uni.ExprAsItem], idx: int, body: Sequence[uni.CodeBlockStmt]
    ) -> None;

    def _ctxmgr_callee(expr: (uni.UniNode | None)) -> (uni.Ability | None);
    def _codegen_with_ctxmgr(
        exprs: Sequence[uni.ExprAsItem],
        idx: int,
        body: Sequence[uni.CodeBlockStmt],
        callee: uni.Ability
    ) -> None;

    def _emit_gen_context_exit(owner: ir.Value, out_type: ir.Type) -> None;
    def _emit_gen_throw(
        owner: ir.Value, out_type: ir.Type, values: tuple[ir.Value, ir.Value, ir.Value]
    ) -> ir.Value;

    def _emit_gen_pending_raise -> None;
    def postinit -> None;
    def _run_impl(ir_in: uni.Module) -> uni.Module;
    can run_walk with uni.Module entry;
    def _publish_lowering_failure(here: uni.Module) -> None;
    def _register_imported_struct_types -> None;
    def _native_imports(transitive: bool = True) -> list[tuple[str, uni.Module]];
    def _settle_dep_ifaces -> None;
    def _has_own_code(mod: (uni.Module | None)) -> bool;
    def _declares_native_visible(mod: uni.Module) -> bool;
    def _defer_missing_deps -> bool;
    def _permuted_walk_order(
        mods: list[tuple[str, uni.Module]]
    ) -> list[tuple[str, uni.Module]];

    def _extract_import_module_name(imp: uni.Import) -> (str | None);
    def _walk_imported_module_types(imported_mod: uni.Module) -> None;
    def _walk_imported_module_type_names(imported_mod: uni.Module) -> None;
    def _walk_imported_module_abilities(
        imported_mod: uni.Module, with_fn_verdicts: bool = True
    ) -> None;

    def _register_imported_hierarchy(imported_mod: uni.Module) -> None;
    def _report_unreachable_overrides -> None;
    def _own_prefix -> str;
    def _prefix_of_module(mod: (uni.Module | None)) -> str;
    def _prefix_of_path(path: str) -> str;
    def _symbol_for(
        name: str, owner: (uni.Module | None) = None, is_pub: bool = False
    ) -> str;

    def _exports_bare(owner: (uni.Module | None), is_pub: bool) -> bool;
    def _record_export(
        name: str, symbol: str, kind: str, is_pub: bool = False
    ) -> None;

    def _note_native_dep(path: str) -> None;
    def _glob_init_symbols -> tuple[list[str], list[str]];
    def _is_catalog_module(mod: uni.Module) -> bool;
    def _full_ast_of(full_path: str) -> (uni.Module | None);
    def _dep_iface(imported_mod: uni.Module) -> (NativeIface | None);
    def _discover_kernel_deps(imported_mods: list[tuple[str, uni.Module]]) -> None;
    def _dep_is_native_unit(imported_mod: uni.Module, path: str) -> bool;
    def _load_native_unit_module(path: str) -> (uni.Module | None);
    def _is_kernel_unit -> bool;
    def _record_lowering_issue(issue: NativeLoweringIssue) -> None;
    def _export_native_iface -> None;
    def _build_class_layouts -> dict[str, any];
    def _osp_kernel_init_fns -> list[ir.Function];
    def _vtable_symbol(arch_name: str) -> str;
    def emit(
        diag: DiagnosticInfo,
        node_override: (uni.UniNode | None) = None,
        related: (list[tuple[str, uni.UniNode]] | None) = None,
        help_text: (str | None) = None,
        **kwargs: any
    ) -> bool;

    def _register_imported_archetype(arch: uni.Archetype) -> None;
    def _forward_declare_archetype_methods(arch: uni.Archetype) -> None;
    def _register_imported_globals(nd: uni.GlobalVars, source_path: str = "") -> None;
    def _forward_declare_imported_ability(
        nd: uni.Ability, unavailable: (set | None) = None, imp_layout: any = None
    ) -> None;

    def _declares_lazily(nd: uni.Ability) -> bool;
    def _defer_import(pending: PendingImport, owner_name: str) -> None;
    def _declare_import(pending: PendingImport) -> (ir.Function | None);
    def _module_function(key: tuple[str, str]) -> (ir.Function | None);
    def _module_function_known(key: tuple[str, str]) -> bool;
    def _record_linked_decl(func: (ir.Function | None), decl: uni.Ability) -> None;
    def _ensure_dep_inference(dep_mod: uni.Module) -> None;
    def _ensure_body_inference(method: uni.Ability) -> None;
    def _imported_function_demotions(imported_mod: uni.Module) -> (set | None);
    def _lower_module -> None;
    def _settle_module -> None;
    def _static_refusals(owner: uni.UniNode) -> (list[NativeRefusal] | None);
    def _stub_refused_unit(
        full_name: str,
        func: ir.Function,
        refusals: list[NativeRefusal],
        keep_func: bool = False
    ) -> bool;

    def _place_unit_python(
        full_name: str,
        func: ir.Function,
        refusals: list[NativeRefusal],
        keep_func: bool = False,
        stub_body: bool = True
    ) -> None;

    def _internal_error(
        nd: uni.UniNode, kind: str, name: str, exc: Exception, mark: int = 0
    ) -> None;

    def _rename_demoted_symbol(name: str, func: ir.Function) -> None;
    def _propagate_seam_demotions -> None;
    def _reaches_seam_stub(func: ir.Function, seen: set[int]) -> (str | None);
    def _check_native_import_names(
        imported_mods: list[tuple[str, uni.Module]]
    ) -> None;

    def _process_clib_imports(module: uni.Module) -> None;
    def _declare_pending_clib_globals -> None;
    def _declare_clib_struct(decl: uni.Archetype) -> (str | None);
    def _define_clib_struct(decl: uni.Archetype) -> None;
    def _ensure_clib_struct(t: any) -> (str | None);
    def _declare_pending_clib_abilities -> None;
    def _declare_clib_definitions -> None;
    def _clib_abi_signature(decl: uni.Ability) -> str;
    def _emit_clib_definitions -> None;
    def _emit_clib_export_thunk(name: str) -> None;
    def _resolve_clib_lib_name(components: list[str], level: int) -> str;
    def _llvm_type_str(ty: ir.Type, pointee_names: dict[str, str]) -> str;
    def _layout_pointee_names -> dict[str, str];
    def _export_native_layout -> None;
    def _exported_accessors(arch_name: str) -> dict[(str, dict[(str, str)])];
    def _ret_tuple_hints(fname: str, ret_tuple: any) -> (list[str | None] | None);
    def _ensure_emitters -> dict[str, object];
    def _primitive_method_names(type_name: str) -> set[str];
    def _primitive_method_takes_kwargs(type_name: str, method_name: str) -> bool;
    def _dispatch_primitive_method(
        type_name: str,
        method_name: str,
        target: ir.Value,
        args: list[ir.Value],
        type_key: str,
        kwargs: (dict[str, uni.UniNode] | None) = None,
        kw_node: (uni.UniNode | None) = None
    ) -> (ir.Value | None);

    def _dispatch_builtin(
        func_name: str,
        args: list[ir.Value],
        kwargs: (dict[str, uni.UniNode] | None) = None,
        kw_node: (uni.UniNode | None) = None,
        type_key: str = "",
        arg_nodes: (list[uni.UniNode] | None) = None
    ) -> (ir.Value | None);

    def _split_call_kwargs(nd: uni.FuncCall) -> dict[str, uni.UniNode];
    def _ct_ctor_slots(target: uni.UniNode) -> list[tuple[str, uni.UniNode]];
    def _emit_rc_roots_globals -> None;
    def _emit_rc_collect_cycles -> None;
    def _emit_rc_color_load(
        b: ir.IRBuilder, obj_i8: ir.Value
    ) -> tuple[ir.Value, ir.Value];

    def _emit_rc_color_store(
        b: ir.IRBuilder, csp: ir.Value, cb: ir.Value, color: int
    ) -> None;

    def _emit_rc_color_reset(b: ir.IRBuilder, csp: ir.Value) -> None;
    def _emit_rc_mark_untraced(b: ir.IRBuilder, csp: ir.Value) -> None;
    def _emit_rc_clear_buffered(b: ir.IRBuilder, csp: ir.Value) -> None;
    def _emit_rc_is_buffered(
        b: ir.IRBuilder, obj_i8: ir.Value, name_prefix: str = "buf"
    ) -> ir.Value;

    def _emit_rc_trace_registry -> None;
    def _rc_treg_register -> ir.Function;
    def _fill_rc_treg_register -> None;
    def _emit_rc_trace_dispatch(
        fn: ir.Function,
        b: ir.IRBuilder,
        obj_i8: ir.Value,
        visitor_fn: ir.Function,
        done_block: ir.Block
    ) -> None;

    def _emit_rc_simple_visitor(name: str, phase_fn: ir.Function) -> ir.Function;
    def _emit_rc_mark_gray_phase -> ir.Function;
    def _emit_rc_scan_black_phase -> ir.Function;
    def _emit_rc_scan_phase(scan_black_fn: ir.Function) -> ir.Function;
    def _emit_rc_collect_white_phase -> ir.Function;
    def _emit_rc_garbage_buffer -> None;
    def _emit_rc_reclaim_garbage_fn -> ir.Function;
    def _emit_rc_collect_white_reclaim(
        fn: ir.Function, done_bb: ir.Block, ptr: ir.Value
    ) -> ir.Block;

    def _emit_rc_root_pass(
        prefix: str,
        count: ir.Value,
        next_bb: ir.Block,
        phase_fn: ir.Function,
        clear_purple: bool
    ) -> ir.Block;

    def _emit_rc_collect_loop(
        mark_gray_fn: ir.Function, scan_fn: ir.Function, collect_white_fn: ir.Function
    ) -> None;

    def _na_debug_on -> bool;
    def _attach_di_subprogram(func: ir.Function, name: str, line: int) -> None;
    def _finalize_di_locations(func: ir.Function, fallback_line: int) -> None;
    can finish with exit;
    def _save_debug_ir(ir_str: str) -> None;
    def _peer_dict_key -> (str | None);
    def _hash_key_spec(key_type: ir.Type) -> tuple[str, int];
    def _dict_val_spec(val_type: ir.Type) -> str;
    def _unwrap_opt_container(val: ir.Value) -> ir.Value;
    def _emit_dict_helpers(
        key_type_name: str,
        val_type_name: str,
        key_type: ir.Type,
        val_type: ir.Type,
        key_size: int = 0
    ) -> None;

    def _hash_order_extent_ptr(
        b: ir.IRBuilder, order: ir.Value, capacity: ir.Value
    ) -> ir.Value;

    def _hash_order_position_ptr(
        b: ir.IRBuilder, order: ir.Value, capacity: ir.Value, slot: ir.Value
    ) -> ir.Value;

    def _hash_order_alloc(b: ir.IRBuilder, capacity: ir.Value) -> ir.Value;
    def _emit_hash_order_compact_fn(
        name: str, container_type: ir.Type, layout: dict[str, any]
    ) -> ir.Function;

    def _emit_hash_order_remove_fn(
        name: str, container_type: ir.Type, layout: dict[str, any]
    ) -> ir.Function;

    def _box_to_jacval(value: ir.Value) -> ir.Value;
    def _ellipsis_jacval -> (ir.Value | None);
    def _jacval_pointer_tag(pointer_type: ir.Type) -> int;
    def _reject_any_key(nd: uni.UniNode, key: ir.Value, key_type: ir.Type) -> bool;
    def _unbox_from_jacval(jv: ir.Value, target_type: ir.Type) -> ir.Value;
    def _any_view_target(target_type: ir.Type) -> (tuple[str, str] | None);
    def _typed_container_target(target_type: ir.Type) -> (tuple[str, str, str] | None);
    def _unbox_any_container(jv: ir.Value, target_type: ir.Type) -> (ir.Value | None);
    def _retype_boxed_tuple_fields(
        targets: list[uni.Expr], packed: ir.Value
    ) -> ir.Value;

    def _adopt_any_view(
        view: ir.Value, payload: ir.Value, target_type: ir.Type, message: str
    ) -> ir.Value;

    def _binding_function_active -> bool;
    def _heap_ref_jacval_tag_fn -> ir.Function;
    def _any_view_fn(target_type: ir.Type) -> (ir.Function | None);
    def _codegen_dict_val(nd: uni.DictVal) -> (ir.Value | None);
    def _codegen_dict_unpack(nd: uni.DictVal) -> (ir.Value | None);
    def _codegen_dict_access(
        target_val: ir.Value,
        key_val: ir.Value,
        key_type_name: str,
        val_type_name: str,
        key_node: (uni.UniNode | None) = None,
        collection: (uni.UniNode | None) = None
    ) -> (ir.Value | None);

    def _codegen_dict_set(
        target_val: ir.Value,
        key_val: ir.Value,
        value: ir.Value,
        key_type_name: str,
        val_type_name: str,
        key_node: (uni.UniNode | None) = None
    ) -> None;

    def _dict_key_reconcile(dk: (str | None), val: (ir.Value | None)) -> (str | None);
    def _ensure_enum_lowered(t: any) -> (ir.Type | None);
    def _method_receiver_type(arch_name: str) -> ir.Type | None;
    def _enum_methods(nd: uni.Enum) -> list[uni.Ability];
    def _register_enum_methods(module: uni.Module, declare: bool) -> None;
    def _codegen_class_form_enum_member(nd: uni.Expr) -> (ir.Value | None);
    def _codegen_enum(nd: (uni.Enum | uni.Archetype), quiet: bool = False) -> None;
    def _codegen_enum_layout(
        enum_name: str,
        owner: (uni.Module | None),
        decl: (uni.Enum | None) = None,
        quiet: bool = False
    ) -> None;

    def _enum_ctor_layout(enum_name: str) -> (EnumLayout | None);
    def _enum_class_target(target: (uni.Expr | None)) -> (str | None);
    def _enum_member_value(
        enum_name: str, lay: EnumLayout, idx: int
    ) -> (ir.Value | None);

    def _codegen_enum_subscript(
        nd: uni.AtomTrailer, enum_name: str
    ) -> (ir.Value | None);

    def _emit_enum_ctor_refusal(nd: uni.FuncCall, enum_name: str, why: str) -> None;
    def _codegen_enum_ctor(nd: uni.FuncCall, enum_name: str) -> (ir.Value | None);
    def _build_enum_string_table(
        enum_name: str, entries: list[tuple[str, str, int]], with_values: bool = True
    ) -> None;

    def _wrap_enum_str(raw: (ir.Value | None)) -> (ir.Value | None);
    def _codegen_enum_value_lookup(
        enum_name: str, ordinal_val: ir.Value, use_name: bool = False
    ) -> (ir.Value | None);

    def _enum_is_string_valued(enum_name: str) -> bool;
    def _enum_ordinal_fn(enum_name: str) -> (ir.Function | None);
    def _codegen_enum_ordinal_of(
        enum_name: str, runtime_val: ir.Value
    ) -> (ir.Value | None);

    def _codegen_enum_attr_runtime(
        enum_name: str, runtime_val: ir.Value, use_name: bool
    ) -> (ir.Value | None);

    def _get_exception_state_type -> ir.Type;
    def _declare_exception_runtime -> None;
    def _exc_jmp_symbols -> tuple[str, str];
    def _exc_setjmp_fn -> ir.Function;
    def _exc_longjmp_fn -> ir.Function;
    def _heap_extern(kind: str) -> ir.Function;
    def _heap_usable_size(b: ir.IRBuilder, block: ir.Value, name: str) -> ir.Value;
    def _direct_c_entry(fn: ir.Function) -> bool;
    def _fold_direct_c_entries -> None;
    def _region_live_flag -> ir.Value;
    def _is_address_word(value: ir.Value) -> bool;
    def _address_sum(left: ir.Value, right: ir.Value, op: str) -> bool;
    def _emit_exc_arm(b: ir.IRBuilder, env: ir.Value, name: str = "") -> ir.Value;
    def _emit_exc_push_helper -> None;
    def _emit_exc_pop_helper -> None;
    def _emit_exc_raise_helper -> None;
    def _emit_runtime_raise(
        is_error: ir.Value,
        exc_type_name: str,
        msg: str,
        release_on_error: list[ir.Value] = []
    ) -> None;

    def _emit_raise_value(exc_type_name: str, msg_val: ir.Value) -> None;
    def _get_or_register_exc_type(exc_name: str) -> int;
    def _get_exc_descendants(type_name: str) -> list[str];
    def _exception_member_name(member: uni.UniNode) -> (str | None);
    def _exception_handler_targets(ex: uni.Expr | None) -> (list[str] | None);
    def _emit_exception_match(
        type_val: ir.Value,
        obj_val: ir.Value,
        msg_val: ir.Value,
        targets: list[str],
        id_bias: int,
        on_match: ir.Block,
        on_miss: ir.Block
    ) -> None;

    def _exc_message_slot(type_name: str) -> (int | None);
    def _ctor_arg_value(
        arg: uni.UniNode, pre: dict[int, ir.Value]
    ) -> (ir.Value | None);

    def _store_exc_message(
        obj_ptr: ir.Value,
        type_name: str,
        args: list[uni.Expr],
        pre: dict[int, ir.Value],
        shared: bool
    ) -> bool;

    def _exc_args_text(
        values: list[ir.Value], nodes: list[uni.Expr], shared: bool
    ) -> (ir.Value | None);

    def _exc_stored_message(obj_val: ir.Value, type_name: str) -> ir.Value;
    def _emit_exc_message_str(obj_val: ir.Value, type_name: str) -> ir.Value;
    def _exc_state_message(obj_val: ir.Value, type_name: str) -> ir.Value;
    def _exc_bound_struct(ex: (uni.Expr | None)) -> (str | None);
    def _reraise_caught(values: tuple[ir.Value, ir.Value, ir.Value]) -> None;
    def _exc_binding_escapes(handler: uni.Except) -> bool;
    def _raise_payload_drop(
        payload: (ir.Value | None), msg: ir.Value, type_name: str
    ) -> (ir.Value | None);

    def _emit_caught_drop(drop_slot: ir.Value, obj_slot: ir.Value) -> None;
    def _reraise_if_bound(cause: uni.Expr) -> None;
    def _exc_lineage_fns -> tuple[ir.Function, ir.Function];
    def _emit_exc_lineage_probe(
        b: ir.IRBuilder, table: ir.GlobalVariable, key: ir.Value, atomic: bool
    ) -> tuple[ir.Value, ir.Value, ir.Block, ir.Block, ir.Block];

    def _emit_exc_lineage_match(type_val: ir.Value, bases: list[int]) -> ir.Value;
    def _register_exc_lineage(cause: (uni.Expr | None), type_id: int) -> None;
    def _codegen_raise(nd: uni.RaiseStmt) -> None;
    def _exc_arg_message(arg: uni.Expr) -> (ir.Value | None);
    def _raise_has_frame_handler(nd: uni.RaiseStmt) -> bool;
    def _codegen_try(nd: uni.TryStmt) -> None;
    def _codegen_expr(nd: (uni.UniNode | None)) -> (ir.Value | None);
    def _codegen_required(nd: (uni.UniNode | None)) -> (ir.Value | None);
    def _current_fn_key -> (str | None);
    def _mark_local_unlowered(name: str) -> None;
    def _mark_targets_unlowered(targets: list[uni.UniNode]) -> None;
    def _reads_unlowered_local(nd: uni.UniNode) -> bool;
    def _binds_variable(nd: uni.Expr) -> bool;
    def _codegen_name(nd: uni.Name) -> (ir.Value | None);
    def _ct_type_param_owner(nd: uni.Name) -> (str | None);
    def _codegen_binary(nd: uni.BinaryExpr) -> (ir.Value | None);
    def _codegen_pipe_fwd(nd: uni.BinaryExpr) -> (ir.Value | None);
    def _codegen_walrus(nd: uni.BinaryExpr) -> (ir.Value | None);
    def _codegen_compare(nd: uni.CompareExpr) -> (ir.Value | None);
    def _codegen_compare_chain(
        nd: uni.CompareExpr, left: ir.Value
    ) -> (ir.Value | None);

    def _codegen_compare_link(
        op: str,
        left: ir.Value,
        right: ir.Value,
        left_node: uni.UniNode,
        right_node: uni.UniNode,
        release_operands: bool = True
    ) -> (ir.Value | None);

    def _identity_over_optional(
        left: ir.Value, right: ir.Value, negate: bool
    ) -> (ir.Value | None);

    def _value_identity(left: ir.Value, right: ir.Value) -> (ir.Value | None);
    def _word_identity(left: ir.Value, right: ir.Value) -> (ir.Value | None);
    def _codegen_unary(nd: uni.UnaryExpr) -> (ir.Value | None);
    def _codegen_yield(nd: uni.YieldExpr) -> (ir.Value | None);
    def _codegen_yield_from(nd: uni.YieldExpr) -> (ir.Value | None);
    def _emit_yield_suspend(v: ir.Value) -> None;
    def _codegen_lambda(nd: uni.LambdaExpr) -> (ir.Value | None);
    def _ternary_keep(value: ir.Value) -> ir.Value;
    def _codegen_atom_trailer(nd: uni.AtomTrailer) -> (ir.Value | None);
    def _codegen_plain_trailer(nd: uni.AtomTrailer) -> (ir.Value | None);
    def _codegen_null_safe_trailer(nd: uni.AtomTrailer) -> (ir.Value | None);
    def _null_safe_on_value(target: uni.Expr) -> bool;
    def _null_safe_type(found: ir.Type) -> ir.Type;
    def _null_safe_none(result_type: ir.Type) -> ir.Value;
    def _null_safe_field_load(field_ptr: ir.Value, field_name: str) -> ir.Value;
    def _codegen_bool_expr(nd: uni.BoolExpr) -> (ir.Value | None);
    def _bool_expr_unify_type(a: ir.Type, b: ir.Type) -> (ir.Type | None);
    def _codegen_if_else_expr(nd: uni.IfElseExpr) -> (ir.Value | None);
    def _object_meet_type(nd: uni.Expr) -> (ir.Type | None);
    def _recast_object(value: ir.Value, target: ir.Type) -> ir.Value;
    def _optional_tuple_meet_type(
        nd: uni.Expr, then_val: ir.Value, else_val: ir.Value
    ) -> (ir.Type | None);

    def _meet_optional_tuple_side(value: ir.Value, target: ir.Type) -> ir.Value;
    def _codegen_spawn(nd: uni.BinaryExpr) -> (ir.Value | None);
    def _codegen_kernel_spawn(
        walker_name: str,
        walker_val: ir.Value,
        loc_val: ir.Value,
        walker_tag: (ir.Value | None) = None
    ) -> (ir.Value | None);

    def _spawn_operand_name(nd: uni.UniNode) -> (str | None);
    def _is_root_walker_operand(nd: uni.UniNode) -> bool;
    def _is_walker_arch(name: str) -> bool;
    def _infer_dict_type(val: ir.Value) -> (tuple[str, str] | None);
    def _get_file_struct_type -> ir.Type;
    def _get_binary_file_struct_type -> ir.Type;
    def _register_file_like_struct(name: str) -> ir.Type;
    def _emit_read_to_eof(
        b: ir.IRBuilder, fn: ir.Function, handle: ir.Value
    ) -> tuple[ir.Value, ir.Value];

    def _emit_file_helpers -> None;
    def _emit_binary_file_helpers -> None;
    def _emit_file_like_helpers(
        struct_name: str, struct_type: ir.Type, binary: bool
    ) -> None;

    def _emit_open(nd: uni.FuncCall) -> (ir.Value | None);
    def _ensure_fmt_kernel -> bool;
    def _get_fmt_kernel_fn(name: str) -> (ir.Function | None);
    def _forward_declare_functions(module: uni.Module) -> None;
    def _maybe_declare_ability(
        nd: uni.ElementStmt, imp_layout: any = None, symbol: (str | None) = None
    ) -> None;

    def _imported_string_adapter(
        func: ir.Function, local_type: ir.FunctionType
    ) -> ir.Function;

    def _carries_jac_str(fnty: ir.FunctionType) -> bool;
    def _emit_c_string_entry(body: ir.Function, c_name: str) -> None;
    def _apply_ownership_param_attrs(
        func: ir.Function, params: list[uni.ParamVar], base: int
    ) -> None;

    def _clib_param_type(p: uni.ParamVar) -> ir.Type;
    def _codegen_ability(nd: uni.Ability) -> None;
    def _codegen_nested_ability(nd: uni.Ability) -> None;
    def _predeclare_nested_siblings(nd: uni.Ability) -> None;
    def _codegen_test(nd: uni.Test) -> None;
    def _demote_native_test(nd: uni.Test, func: ir.Function, local_mark: int) -> None;
    def _apply_static_decorators -> None;
    def _ability_is_generator(nd: uni.Ability) -> bool;
    def _generator_elem_type(nd: uni.Ability) -> (ir.Type | None);
    def _codegen_generator(
        nd: uni.Ability, func: ir.Function, self_arch: (str | None) = None
    ) -> None;

    def _emit_generator_drop_fn(
        name: str, slots: list[tuple[str, int, ir.Type]], bindings: set[str]
    ) -> ir.Function;

    def _define_function(name: str, fnty: ir.FunctionType) -> ir.Function;
    def _codegen_entry(nodes: list[uni.ModuleCode]) -> None;
    def _declare_clib_ability(nd: uni.Ability) -> None;
    def _normalize_type_key(key: str) -> str;
    def _elem_keys_of_annotation(
        ann: (uni.UniNode | None)
    ) -> (list[str | None] | None);

    def _record_ret_facts(
        name: str, sig: uni.FuncSignature, imported: (NativeFuncLayout | None) = None
    ) -> None;

    def _emit_glob_init_func -> None;
    def _set_rc_ctx(op: str, loc: str) -> None;
    def _clear_rc_ctx -> None;
    def _emit_live_list_remove(
        b: ir.IRBuilder,
        target_ptr: ir.Value,
        i8_ptr: ir.Type,
        i64_ptr: ir.Type,
        done_bb: ir.Block,
        free_bb: ir.Block
    ) -> None;

    def _emit_rc_live_dump -> None;
    def _emit_rc_debug_globals -> None;
    def _emit_ctx_load(b: ir.IRBuilder) -> tuple[ir.Value, ir.Value];
    def _emit_live_node_insert(
        b: ir.IRBuilder, aid: ir.Value, user: ir.Value, tag_raw: ir.Value
    ) -> None;

    def _emit_alloc_log_bb(
        func: ir.Function,
        ret_bb: ir.Block,
        aid: ir.Value,
        user: ir.Value,
        size_arg: ir.Value,
        tag_raw: ir.Value
    ) -> ir.Block;

    def _emit_retain_log_bb(
        func: ir.Function,
        done_bb: ir.Block,
        ptr: ir.Value,
        old_rc: ir.Value,
        new_rc: ir.Value
    ) -> ir.Block;

    def _emit_dbl_free_log_bb(
        func: ir.Function, done_bb: ir.Block, ptr: ir.Value
    ) -> ir.Block;

    def _emit_release_log_bb(
        func: ir.Function,
        done_bb: ir.Block,
        ptr: ir.Value,
        old_rc: ir.Value,
        new_rc: ir.Value
    ) -> ir.Block;

    def _emit_raw_free_bbs(
        func: ir.Function, done_bb: ir.Block, ptr: ir.Value
    ) -> ir.Block;

    def _emit_struct_free_log(
        func: ir.Function,
        log_free_struct_bb: ir.Block,
        actual_free_struct_bb: ir.Block,
        obj_i8: ir.Value,
        obj_raw: ir.Value,
        aid: ir.Value,
        tag: ir.Value
    ) -> None;

    def _ct_eval -> CtEvaluator;
    def _ct_value_with_bindings(nd: uni.Expr) -> tuple[bool, (CtValue | None)];
    def _ct_native_const(v: CtValue, nd: uni.Expr) -> (ir.Value | None);
    def _ct_fold(nd: (uni.UniNode | None)) -> (ir.Value | None);
    def _ct_origin(nd: uni.Expr) -> bool;
    def _ct_only_name(nd: uni.Name) -> bool;
    def _ability_has_ct_params(ability: uni.Ability) -> bool;
    def _solve_ct_args(
        ability: uni.Ability, nd: uni.FuncCall
    ) -> (dict[str, CtValue] | None);

    def _bind_ct_target(tgt: uni.UniNode, v: CtValue) -> None;
    def _mangled_of(t: any) -> (str | None);
    def _syntactic_bind_type_params(
        tag_node: (uni.UniNode | None),
        actual: any,
        tp_names: list[str],
        solution: dict[str, TypeBase]
    ) -> None;

    def _solve_generic_call(
        ability: uni.Ability, nd: uni.FuncCall
    ) -> (dict[str, TypeBase] | None);

    def _instantiate_generic(nd: uni.FuncCall, func_name: str) -> (ir.Function | None);
    def _record_generic_definition(ability: uni.Ability) -> None;
    def _stamp_mono_fn(
        ability: uni.Ability, spec_name: str, memo_key: str
    ) -> (ir.Function | None);

    def _instantiate_generic_method(
        nd: uni.FuncCall, owner_arch: str, method_name: str
    ) -> (ir.Function | None);

    def _instantiate_generic_for_target(
        func_name: str, tag_node: uni.UniNode
    ) -> (ir.Function | None);

    def _stamp_mono_method(
        ability: uni.Ability,
        arch_name: str,
        method_name: str,
        spec_name: str,
        memo_key: str
    ) -> (ir.Function | None);

    def _find_source_ability(mod_name: str, func_name: str) -> (uni.Ability | None);
    static def _module_ability(
        mod: uni.Module, func_name: str
    ) -> (uni.Ability | None);

    def _register_enums(module: uni.Module) -> None;
    def _register_globals(module: uni.Module) -> None;
    def _quiet_glob_type(type_expr: (uni.UniNode | None)) -> (ir.Type | None);
    def _glob_native_use_exists(target: uni.UniNode) -> bool;
    def _register_entry_globals(module: uni.Module) -> None;
    def _glob_storage_type(
        assign: uni.Assignment, target: uni.UniNode
    ) -> (ir.Type | None);

    def _decl_storage_type(
        type_tag: (uni.UniNode | None), value: (uni.UniNode | None)
    ) -> ir.Type;

    def _codegen_global_vars(nd: uni.GlobalVars) -> None;
    def _infer_global_init_type(value_node: uni.UniNode) -> (ir.Type | None);
    def _codegen_const_expr(
        nd: uni.UniNode, target_type: ir.Type
    ) -> (ir.Constant | None);

    def _emit_hash_core_helpers(
        family: str,
        type_key: str,
        cont_ptr_type: ir.Type,
        key_type: ir.Type,
        val_type: (ir.Type | None),
        key_type_name: str,
        key_size: int,
        layout: dict[str, any]
    ) -> dict[str, any];

    def _str_fnv_fn -> ir.Function;
    def _tuple_key_fields(key_type: ir.Type) -> list[tuple[int, str]] | None;
    def _emit_tuple_key_hash(b: ir.IRBuilder, value: ir.Value) -> ir.Value;
    def _tuple_spec_name(struct_type: ir.LiteralStructType) -> str;
    def _tuple_key_field_val(
        b: ir.IRBuilder, key_ptr: ir.Value, idx: int, kind: str
    ) -> ir.Value;

    def _static_str_hash(key: str) -> int;
    def _static_key_hash_of(key_node: (uni.UniNode | None)) -> (int | None);
    def _static_key_op(
        helpers: dict[str, any], op: str, key_node: (uni.UniNode | None)
    ) -> tuple[ir.Function, ir.Value | None];

    def _adapter_callee(fn_expr: uni.UniNode) -> (NativeIterCallback | None);
    def _adapter_clos_parts(clos: ir.Value) -> (NativeIterCallback | None);
    def _make_bytes_iter(bytes_val: ir.Value) -> ir.Value;
    def _bytes_iter_next_fn -> ir.Function;
    def _ensure_iter_types -> None;
    def _register_iter_struct(
        name: str, field_names: list[str], field_types: list[ir.Type]
    ) -> None;

    def _alloc_iter_struct(name: str) -> ir.Value;
    def _make_jac_iter(next_fn: ir.Function, state_ptr: ir.Value) -> ir.Value;
    def _make_collection_iter(
        next_fn: ir.Function, state_name: str, collection: ir.Value
    ) -> ir.Value;

    def _emit_iter_advance(
        b: ir.IRBuilder, iter_val: ir.Value, out_ptr: ir.Value
    ) -> ir.Value;

    def _list_iter_next_fn(elem_type_name: str, elem_type: ir.Type) -> ir.Function;
    def _str_iter_next_fn -> ir.Function;
    def _get_char_cache_gv -> ir.Value;
    def _make_list_iter(
        list_val: ir.Value, elem_type_name: str, elem_type: ir.Type
    ) -> ir.Value;

    def _make_str_iter(str_val: ir.Value) -> ir.Value;
    def _dict_iter_next_fn(dict_key: str) -> ir.Function;
    def _make_dict_iter(dict_val: ir.Value, dict_key: str) -> ir.Value;
    def _set_iter_next_fn(elem_type_name: str, elem_type: ir.Type) -> ir.Function;
    def _make_set_iter(
        set_val: ir.Value, elem_type_name: str, elem_type: ir.Type
    ) -> ir.Value;

    def _range_iter_next_fn -> ir.Function;
    def _make_range_iter(range_val: ir.Value) -> ir.Value;
    def _list_from_iter(
        iter_val: ir.Value, iter_elem_type: ir.Type, list_elem_type: ir.Type
    ) -> (ir.Value | None);

    def _emit_range_len(range_val: ir.Value) -> ir.Value;
    def _make_iter_from_value(
        val: ir.Value, expr: uni.UniNode
    ) -> (tuple[ir.Value, str, ir.Type] | None);

    def _iter_yield_llvm(storage: ir.Type, expr: uni.UniNode) -> ir.Type;
    def _build_iter_from_expr(
        expr: uni.UniNode
    ) -> (tuple[ir.Value, str, ir.Type] | None);

    def _codegen_next(nd: uni.FuncCall) -> (ir.Value | None);
    def _next_loaded(out_slot: ir.Value, elem_type: ir.Type) -> ir.Value;
    def _make_map_iter(
        up: tuple[ir.Value, str, ir.Type], callee: NativeIterCallback
    ) -> (tuple[ir.Value, str, ir.Type] | None);

    def _make_filter_iter(
        up: tuple[ir.Value, str, ir.Type], callee: NativeIterCallback
    ) -> (tuple[ir.Value, str, ir.Type] | None);

    def _make_enumerate_iter(
        up: tuple[ir.Value, str, ir.Type]
    ) -> (tuple[ir.Value, str, ir.Type] | None);

    def _make_zip_iter(
        up_a: tuple[ir.Value, str, ir.Type], up_b: tuple[ir.Value, str, ir.Type]
    ) -> (tuple[ir.Value, str, ir.Type] | None);

    def _resolve_method_owner(arch_name: str, method_name: str) -> (str | None);
    def _resolve_method(arch_name: str, method_name: str) -> (ir.Function | None);
    def _arch_implements_iter(arch_name: str) -> bool;
    def _user_iter_next_fn(
        iter_struct: str, next_method_fn: ir.Function, elem_type: ir.Type
    ) -> ir.Function;

    def _make_user_iter(
        it_obj: ir.Value, iter_struct: str
    ) -> (tuple[ir.Value, str, ir.Type] | None);

    def _make_user_iter_from_obj(
        obj_val: ir.Value, struct_name: str, expr: uni.UniNode
    ) -> (tuple[ir.Value, str, ir.Type] | None);

    def _iter_source(coll: uni.Expr) -> (tuple[ir.Value, ir.Type, bool] | None);
    def _try_iter_protocol_for(nd: uni.InForStmt) -> bool;
    def _spec_from_list_slot_type(t: (ir.Type | None)) -> (str | None);
    def _reflavor_list(
        val: ir.Value, src_spec: str, dst_spec: str
    ) -> (ir.Value | None);

    def _cast_to_list_elem(
        b: ir.IRBuilder, val: ir.Value, elem_type: ir.Type, name: str
    ) -> ir.Value;

    def _empty_list_dest_spec(nd: uni.ListVal) -> (str | None);
    def _emit_list_helpers(elem_type_name: str, elem_type: ir.Type) -> None;
    def _emit_aos_list_helpers(tname: str) -> ir.Type;
    def _codegen_list_val(nd: uni.ListVal) -> (ir.Value | None);
    def _coerce_container_element(value: ir.Value, element_type: ir.Type) -> ir.Value;
    def _emit_list_index_check(
        index_val: ir.Value,
        len_val: ir.Value,
        msg: str,
        release_on_error: list[ir.Value],
        tag: str
    ) -> ir.Value;

    def _codegen_index(
        target_val: ir.Value, index_val: ir.Value, elem_type_name: str
    ) -> (ir.Value | None);

    def _codegen_any_subscript(
        jacval: ir.Value, key_val: ir.Value
    ) -> (ir.Value | None);

    def _codegen_any_len(jacval: ir.Value) -> ir.Value;
    def _codegen_index_set(
        target_val: ir.Value, index_val: ir.Value, value: ir.Value, elem_type_name: str
    ) -> None;

    def _codegen_int_pow(
        base: ir.Value, exp: ir.Value, unsigned: bool = False
    ) -> ir.Value;

    def _emit_float_pow(
        base: ir.Value, exp: ir.Value, unsigned: bool = False
    ) -> ir.Value;

    def _emit_pow_zero_guard(base: ir.Value) -> None;
    def _emit_make_complex(v: ir.Value) -> (ir.Value | None);
    def _emit_complex_value(re: ir.Value, im: ir.Value) -> ir.Value;
    def _load_complex_parts(ptr: ir.Value) -> tuple[(ir.Value, ir.Value)];
    def _skip_is_other_module(
        nd: uni.FuncCall, func_name: str, mod_qual: (str | None)
    ) -> bool;

    def _target_is_wasm -> bool;
    def _floor_call(
        name: str,
        ret: ir.Type,
        args: list[ir.Value],
        call_name: str = "",
        builder: (ir.IRBuilder | None) = None
    ) -> ir.Value;

    def _emit_stdio_handle(
        fd: int, name: str, builder: (ir.IRBuilder | None) = None
    ) -> ir.Value;

    def _emit_platform_name -> ir.Value;
    def _emit_stat_fields(
        path: ir.Value, prefix: str
    ) -> tuple[ir.Value, ir.Value, ir.Value, ir.Value, ir.Value];

    def _emit_fmadd(a: ir.Value, b: ir.Value, c: ir.Value) -> ir.Value;
    def _fp_fabs(v: ir.Value) -> ir.Value;
    def _fp_copysign(mag: ir.Value, sgn: ir.Value) -> ir.Value;
    def _fp_isnan(v: ir.Value) -> ir.Value;
    def _fp_isinf(v: ir.Value) -> ir.Value;
    def _fp_isfinite(v: ir.Value) -> ir.Value;
    def _emit_c_prod(
        ar: ir.Value, ai: ir.Value, br: ir.Value, bi: ir.Value
    ) -> tuple[(ir.Value, ir.Value)];

    def _emit_c_quot(
        ar: ir.Value, ai: ir.Value, br: ir.Value, bi: ir.Value
    ) -> tuple[(ir.Value, ir.Value)];

    def _emit_rc_quot(
        x: ir.Value, br: ir.Value, bi: ir.Value
    ) -> tuple[(ir.Value, ir.Value)];

    def _emit_complex_binop(
        op: str, left: ir.Value, right: ir.Value
    ) -> (ir.Value | None);

    def _codegen_complex_pow(base: ir.Value, exp: ir.Value) -> (ir.Value | None);
    def _complex_aug_token(aug_op: str) -> (str | None);
    def _codegen_pow(
        base: ir.Value,
        exp: ir.Value,
        exp_node: (uni.Expr | None) = None,
        unsigned: bool = False
    ) -> (ir.Value | None);

    def _emit_heap_object_alloc(
        nd: uni.UniNode, type_name: str, size: ir.Value, headerless: bool
    ) -> ir.Value;

    def _erased_sig_typevars(nd: uni.Archetype) -> dict[str, list[str]];
    def _reject_scalar_type_args(nd: uni.UniNode, type_name: str) -> bool;
    def _emit_scalar_type_arg_refusal(
        nd: uni.UniNode, type_name: str, fname: str, tv_name: str, arg: any
    ) -> bool;

    def _empty_container_for_field(
        ftype: (ir.Type | None), label: str
    ) -> (ir.Value | None);

    def _codegen_field_default(
        expr: uni.Expr, ftype: (ir.Type | None), fname: str
    ) -> (ir.Value | None);

    def _opt_unwrap_attr(obj_val: ir.Value) -> ir.Value;
    def _opt_unwrap_guarded(
        val: (ir.Value | None), what: str, msg: str
    ) -> (ir.Value | None);

    def _opt_unwrap_iterable(coll_val: (ir.Value | None)) -> (ir.Value | None);
    def _opt_unwrap_subscript(val: (ir.Value | None)) -> (ir.Value | None);
    def _forward_declare_archetype_names(module: uni.Module) -> None;
    def _arch_key(arch: uni.Archetype) -> str;
    def _arch_ref_key(nd: (uni.UniNode | None)) -> (str | None);
    def _arch_display(arch_name: str) -> str;
    def _native_archetypes(module: uni.Module) -> list[uni.Archetype];
    def _register_archetypes(module: uni.Module) -> None;
    def _codegen_archetype(nd: uni.Archetype, imported: bool = False) -> None;
    def _register_static_fields(
        arch_name: str,
        archhas: uni.ArchHas,
        owner: (uni.Module | None) = None,
        imported: bool = False
    ) -> None;

    def _register_class_consts(
        nd: uni.Archetype, arch_name: str, block: uni.ModuleCode
    ) -> None;

    def _build_jc_layout -> dict[str, any];
    def _register_one_class_const(
        arch_name: str,
        fname: str,
        target: uni.UniNode,
        assign: uni.Assignment,
        owns: bool
    ) -> None;

    def _class_const_enum_init(
        value: uni.UniNode, ftype: ir.Type
    ) -> (ir.Constant | None);

    def _forward_declare_method(
        arch_name: str,
        method: uni.Ability,
        field: (uni.HasVar | None) = None,
        imported: bool = False
    ) -> None;

    def _visit_nonprimary_ancestor_methods(arch: uni.Archetype, declare: bool) -> None;
    def _codegen_method(
        arch_name: str,
        method: uni.Ability,
        symbol_override: (str | None) = None,
        field: (uni.HasVar | None) = None
    ) -> None;

    def _method_slot_name(method: uni.Ability, field: (uni.HasVar | None)) -> str;
    def _accessor_slot_of(type_name: str, field_name: str, kind: str) -> (str | None);
    def _mark_reference_owned(result: ir.Value) -> ir.Value;
    def _codegen_accessor_call(
        obj_val: ir.Value, type_name: str, slot: str, args: list[ir.Value]
    ) -> (ir.Value | None);

    def _emit_dispatched_field_ptr(
        obj_val: ir.Value,
        type_name: str,
        field_name: str,
        ftype: (ir.Type | None),
        parts: (list[str] | None) = None,
        missing_ok: bool = False
    ) -> (ir.Value | None);

    def _receiver_union_parts(nd: (uni.UniNode | None)) -> (list[str] | None);
    def _jc_reference_schema(
        ft: ir.Type,
        layouts: dict[str, tuple[list[int], int]],
        semantic: TypeBase | None = None
    ) -> (dict[str, any] | None);

    def _codegen_union_member(
        obj_val: ir.Value, field_name: str, nd: uni.AtomTrailer, parts: list[str]
    ) -> (ir.Value | None);

    def _narrow_receiver_ptr(obj_val: ir.Value, type_name: str) -> (ir.Value | None);
    def _class_const_global(
        arch_name: str, field_name: str
    ) -> (ir.GlobalVariable | None);

    def _class_const_variants(
        arch_name: str, field_name: str
    ) -> tuple[list[tuple[str, ir.GlobalVariable, ir.GlobalVariable]], bool];

    def _codegen_class_const_read(
        obj_val: ir.Value, type_name: str, field_name: str
    ) -> (ir.Value | None);

    def _class_const_declarer(arch_name: str, field_name: str) -> (str | None);
    def _emit_class_routed_call(
        nd: uni.FuncCall,
        _sfull: str,
        _mnames: list[str],
        _given_recv: (ir.Value | None),
        _given_recv_cls: (str | None)
    ) -> (ir.Value | None);

    def _codegen_super_field_init(nd: uni.FuncCall) -> (ir.Value | None);
    def _receiver_routed_method_fn(
        nd: uni.UniNode, _sfull: str, _mnames: list[str], _recv_cls: (str | None)
    ) -> (ir.Function | None);

    def _demote_method_if_unlowerable(
        full_name: str,
        func: ir.Function,
        local_mark: int,
        keep_func: bool = False,
        stub_body: bool = True
    ) -> bool;

    def _owner_element(full_name: str) -> (uni.UniNode | None);
    def _owner_required(full_name: str) -> bool;
    def _lacks_python_body(full_name: str) -> bool;
    def _seam_warnings_on -> bool;
    def _opaque_field_if_unlowerable(
        arch_name: str, fname: str, local_mark: int
    ) -> (ir.Type | None);

    def _refuse_opaque_field(
        nd: (uni.UniNode | None), type_name: (str | None), fname: str
    ) -> bool;

    def _constructor_slots -> tuple[str, ...];
    def _constructor_ability_for(cls: str, slot: str) -> (uni.Ability | None);
    def _predemote_capability_constructors -> None;
    def _codegen_constructors_first(archetypes: list[uni.Archetype]) -> None;
    def _demoted_init_of(type_name: str) -> (str | None);
    def _codegen_no_sig_method(arch_name: str, method: uni.Ability) -> None;
    def _event_from_walker(method: uni.Ability) -> bool;
    def _forward_declare_event_method(arch_name: str, method: uni.Ability) -> None;
    def _codegen_event_method(arch_name: str, method: uni.Ability) -> None;
    def _trigger_member_structs(tag: (uni.UniNode | None)) -> list[str];
    def _trigger_struct_names(method: uni.Ability) -> list[str];
    def _union_layout_conflict(members: list[str]) -> (str | None);
    def _codegen_instantiation(
        nd: (uni.FuncCall | uni.Name),
        type_name_override: (str | None) = None,
        ctor_params: (list[uni.Expr | uni.KWPair] | None) = None,
        ctor_values: (dict[str, ir.Value] | None) = None,
        ctor_pre: (dict[int, ir.Value] | None) = None
    ) -> (ir.Value | None);

    def _codegen_method_call(nd: uni.FuncCall) -> (ir.Value | None);
    def _unregistered_class_target(target: uni.UniNode) -> (str | None);
    def _emit_obj_str(val: ir.Value) -> (ir.Value | None);
    def _emit_subclass_str(val: ir.Value, type_name: str) -> ir.Value;
    def _emit_default_obj_repr(val: ir.Value, type_name: str) -> ir.Value;
    def _codegen_field_access(
        obj_val: ir.Value,
        field_name: str,
        type_name: str,
        nd: (uni.UniNode | None) = None
    ) -> (ir.Value | None);

    def _codegen_field_aug_assign(
        target: uni.AtomTrailer,
        rhs: ir.Value,
        aug_op: str,
        rhs_node: (uni.Expr | None) = None
    ) -> (ir.Value | None);

    def _codegen_field_assign(
        target: uni.AtomTrailer,
        value: ir.Value,
        skip_narrow_coerce: bool = False,
        value_node: (uni.Expr | None) = None
    ) -> None;

    def _emit_field_store(
        nd: uni.UniNode,
        obj_val: ir.Value,
        type_name: str,
        field_name: str,
        value: ir.Value,
        skip_narrow_coerce: bool = False,
        value_node: (uni.Expr | None) = None,
        union_parts: (list[str] | None) = None
    ) -> None;

    def _read_field_or_refuse(
        nd: uni.UniNode, obj_val: ir.Value, field_name: str, arch_name: str
    ) -> (ir.Value | None);

    def _unadopted_field_owner(arch_name: str, field_name: str) -> (str | None);
    def _emit_field_access_refusal(
        nd: uni.UniNode, arch_name: str, field_name: str
    ) -> None;

    def _mro_of(arch_name: str) -> list[str];
    def _arch_layout(arch_name: str) -> (ArchetypeLayout | None);
    def _arch_has_vtable(arch_name: str) -> bool;
    def _devirt_closed_world(arch_name: str) -> bool;
    def _hasvar_is_own(var: uni.UniNode) -> bool;
    def _nogc_drop_replaced_field(
        ftype: ir.Type, old_val: ir.Value, new_val: ir.Value, type_name: str
    ) -> None;

    def _store_inline_field(
        type_name: str,
        fname: str,
        field_ptr: ir.Value,
        value: (ir.Value | None),
        drop_old: bool
    ) -> None;

    def _stack_alloc_target_ok(nd: uni.UniNode) -> bool;
    def _stack_only_bound(sym: uni.Symbol, type_name: str) -> bool;
    def _emit_os_call(name: str, nd: uni.FuncCall) -> (ir.Value | None);
    def _emit_os_const(name: str) -> (ir.Value | None);
    def _emit_os_environ_call(name: str, nd: uni.FuncCall) -> (ir.Value | None);
    def _emit_ospath_call(name: str, nd: uni.FuncCall) -> (ir.Value | None);
    def _codegen_chained_filter(nd: uni.AtomTrailer) -> (ir.Value | None);
    def _compute_osp_model(archetypes: list[uni.Archetype]) -> None;
    def _osp_static_edge_name(expr: uni.UniNode) -> (str | None);
    def _osp_edge_class_name(expr: uni.UniNode) -> (str | None);
    def _osp_edge_descriptor(expr: uni.UniNode, nd: uni.UniNode) -> (ir.Value | None);
    def _osp_edge_tag(
        expr: (uni.UniNode | None),
        nd: uni.UniNode,
        descriptor: (ir.Value | None) = None
    ) -> (ir.Value | None);

    def _osp_edge_factory(name: str) -> ir.Function;
    def _osp_edge_ctor_args(name: str) -> list[str];
    def _osp_edge_ctor_assigns(co: uni.ConnectOp, name: str) -> list[uni.KWPair];
    def _osp_edge_build_with(
        co: uni.ConnectOp,
        name: str,
        ctor_kws: list[uni.KWPair],
        held: (list[tuple[ir.Value, ir.Value]] | None),
        early: (dict[int, ir.Value] | None),
        nd: uni.UniNode
    ) -> (ir.Value | None);

    def _emit_osp_edge_factories -> None;
    def _derived_field_decls(nd: uni.Archetype) -> dict[str, uni.HasVar];
    def _class_expr_bound(
        expr: (uni.UniNode | None), unbounded: (str | None) = None
    ) -> (str | None);

    def _class_ancestors(type_name: str) -> list[str];
    def _class_init_owner(type_name: str) -> (str | None);
    def _class_takes_no_ctor_args(type_name: str) -> bool;
    def _class_ctor_params(type_name: str) -> (list[NativeCtorParam] | None);
    def _class_ctor_fn_type(params: list[NativeCtorParam]) -> ir.FunctionType;
    def _is_runtime_class_value(target: (uni.UniNode | None)) -> bool;
    def _class_value_ctor_bound(
        target: (uni.UniNode | None), direct: bool = False
    ) -> (str | None);

    def _has_kw_spread(nd: uni.FuncCall) -> bool;
    def _codegen_class_value_call(
        nd: uni.FuncCall,
        target: uni.Expr,
        args: list[uni.Expr | uni.KWPair],
        bound: str
    ) -> (ir.Value | None);

    def _bind_class_ctor_args(
        nd: uni.FuncCall,
        args: list[uni.Expr | uni.KWPair],
        params: list[NativeCtorParam],
        bound: str
    ) -> (list[tuple[int, uni.Expr]] | None);

    def _bind_class_ctor_spread(
        nd: uni.FuncCall,
        mapping: ir.Value,
        params: list[NativeCtorParam],
        values: dict[int, ir.Value],
        explicit: set[int],
        mask: ir.Value,
        bound: str,
        deferred: list[tuple[ir.Value, str]]
    ) -> (ir.Value | None);

    def _class_record_type -> ir.LiteralStructType;
    def _class_ctor_entry_type -> ir.LiteralStructType;
    def _class_static_entry_type -> ir.LiteralStructType;
    def _static_type_key(t: ir.Type) -> str;
    def _static_field_name_const(field: str) -> ir.Constant;
    def _class_static_table(name: str) -> tuple[int, ir.Value];
    def _emit_class_static_lookup_fn -> ir.Function;
    def _codegen_class_value_static(
        target: uni.UniNode, bound: str, field: str
    ) -> (ir.Value | None);

    def _emit_class_record_lookup_fn -> ir.Function;
    def _emit_class_ctor_lookup_fn -> ir.Function;
    def _codegen_class_osp_tag(instance: ir.Value) -> (ir.Value | None);
    def _class_tagless_record -> ir.GlobalVariable;
    def _class_ctor_registry -> ir.GlobalVariable;
    def _emit_class_ctor_entries(archetypes: list[uni.Archetype]) -> None;
    def _emit_class_boxed_ctor(
        name: str, params: list[NativeCtorParam], ctor: ir.Function
    ) -> (ir.Function | None);

    def _emit_class_ctor(
        arch: uni.Archetype, params: list[NativeCtorParam], symbol: str = ""
    ) -> (ir.Function | None);

    def _emit_wide_class_ctor(
        arch: uni.Archetype, bound: str, signature: list[NativeCtorParam]
    ) -> (ir.Function | None);

    def _emit_class_ctor_bridge(
        name: str, bound: str, signature: list[NativeCtorParam], fn: ir.Function
    ) -> (ir.Function | None);

    def _emit_class_ctor_registrations -> None;
    def _osp_typed_refs(value: ir.Value, nd: uni.Expr) -> ir.Value;
    def _osp_pins_refs -> bool;
    def _osp_handle_ptr(value: ir.Value, i8p: ir.Type) -> ir.Value;
    def _osp_own_handles(typed: ir.Value) -> None;
    def _osp_handle_loop(b: ir.IRBuilder, lst: ir.Value, retain: bool) -> None;
    def _osp_sync -> None;
    def _osp_reclaim_hook -> ir.Function;
    def _osp_edge_reclaim_hook -> ir.Function;
    def _finish_osp_reclaim_hook -> None;
    def _fill_osp_reclaim_hook -> None;
    def _emit_osp_sync_fn -> (ir.Function | None);
    def _osp_handle_list(value: ir.Value, nd: uni.Expr) -> (ir.Value | None);
    def _osp_endpoint_handles(
        endpoint: uni.Expr, value: ir.Value, nd: uni.Expr
    ) -> (ir.Value | None);

    def _emit_jid(nd: uni.FuncCall) -> (ir.Value | None);
    def _osp_active -> bool;
    def _xmod_osp_help(names: list[str | None]) -> (str | None);
    def _register_osp_kernel_module -> None;
    def _emit_osp_thunk(arch_name: str, method: uni.Ability) -> None;
    def _emit_osp_setup -> None;
    def _osp_rc_new(struct_name: str) -> (ir.Value | None);
    def _osp_make_immortal(ptr: ir.Value) -> None;
    def _osp_build_slot(trig_tag: int, thunk: ir.Function) -> (ir.Value | None);
    def _osp_build_descriptor(
        struct_name: str,
        type_tag: int,
        entry_slots: list[tuple[int, ir.Function]],
        exit_slots: list[tuple[int, ir.Function]]
    ) -> (ir.Value | None);

    def _osp_build_slot_list(pairs: list[tuple[int, ir.Function]]) -> ir.Value;
    def _osp_collect_slots(
        arch_name: str, is_entry: bool
    ) -> list[tuple[int, ir.Function]];

    def _osp_emit_callbacks -> dict[str, any];
    def _osp_pred_pair(
        arch_name: str, compares: list[uni.CompareExpr], nd: uni.UniNode
    ) -> (ir.Value | None);

    def _osp_type_pair(ntag: int) -> (ir.Value | None);
    def _codegen_visit(nd: uni.VisitStmt) -> None;
    def _codegen_disengage(nd: uni.DisengageStmt) -> None;
    def _codegen_report(nd: uni.ReportStmt) -> None;
    def _codegen_connect(nd: uni.BinaryExpr) -> (ir.Value | None);
    def _osp_connect_assign(
        co: uni.ConnectOp,
        edge_obj: ir.Value,
        edge_arch: (str | None),
        held: (list[tuple[ir.Value, ir.Value]] | None) = None,
        built_with: (set[str] | None) = None,
        early: (dict[int, ir.Value] | None) = None
    ) -> bool;

    def _osp_connect_assign_early(
        co: uni.ConnectOp, edge_arch: (str | None)
    ) -> (dict[int, ir.Value] | None);

    def _osp_connect_assign_hold(
        co: uni.ConnectOp, edge_arch: (str | None)
    ) -> (list[tuple[ir.Value, ir.Value]] | None);

    def _osp_connect_assign_field(
        kw: uni.KWPair, edge_arch: (str | None)
    ) -> (str | None);

    def _osp_connect_assign_value(
        kw: uni.KWPair, keep: bool = False
    ) -> (ir.Value | None);

    def _codegen_disconnect(nd: uni.BinaryExpr) -> (ir.Value | None);
    def _osp_disc_list_operand(expr: (uni.UniNode | None)) -> bool;
    def _codegen_edge_ref_trailer(nd: uni.EdgeRefTrailer) -> (ir.Value | None);
    def _elem_arch_name_of(expr: (uni.UniNode | None)) -> (str | None);
    def _osp_visit_targets(target: uni.UniNode) -> (ir.Value | None);
    def _osp_generic_edge -> (ir.Value | None);
    def _pyb_base_of(arch_name: str) -> (tuple[str, str] | None);
    def _pyb_shadow_postinit_owner(arch_name: str) -> (str | None);
    def _pyb_native_override_owner(arch_name: str, meth: str) -> (str | None);
    def _pyb_shadowed_dispatch(
        arch_name: str, method_name: str
    ) -> (tuple[str, str, str] | None);

    def _pyb_helper(name: str) -> ir.Function;
    def _pyb_emit_conv1(
        name: str,
        cfn: ir.Function,
        arg_ty: ir.Type,
        ret_ty: ir.Type,
        gil_on: ir.Function,
        gil_off: ir.Function
    ) -> ir.Function;

    def _pyb_cstr(text: str) -> ir.Value;
    def _pyb_owner_addr(obj_val: ir.Value) -> ir.Value;
    def _pyb_shadow_of_val(obj_val: ir.Value) -> ir.Value;
    def _pyb_to_py(nd: (uni.UniNode | None), val: ir.Value) -> (ir.Value | None);
    def _pyb_ret_key(nd: uni.FuncCall) -> (str | None);
    def _pyb_from_py(handle: ir.Value, type_key: (str | None)) -> (ir.Value | None);
    def _pyb_build_args(
        params: Sequence[uni.Expr | uni.KWPair], skip_kwargs: bool = False
    ) -> (tuple[ir.Value, ir.Value | None] | None);

    def _pyb_bridge_call(fn_name: str, args: list[ir.Value]) -> ir.Value;
    def _codegen_pyb_field_load(
        nd: uni.AtomTrailer, obj_val: ir.Value, field_name: str
    ) -> (ir.Value | None);

    def _codegen_pyb_field_assign(
        target: uni.AtomTrailer, value: ir.Value, obj_val: ir.Value
    ) -> (ir.Value | None);

    def _codegen_pyb_method_call(
        nd: uni.FuncCall, type_name: str, method_name: str
    ) -> (ir.Value | None);

    def _codegen_pyb_super_call(
        nd: uni.FuncCall, method_name: str
    ) -> (ir.Value | None);

    def _codegen_pyb_shadow_init(
        nd: (uni.FuncCall | uni.Name),
        type_name: str,
        obj_ptr: ir.Value,
        params: Sequence[uni.Expr | uni.KWPair],
        native_fields: dict[str, int]
    ) -> bool;

    def _mt_ensure -> None;
    def _emit_random_call(name: str, nd: uni.FuncCall) -> (ir.Value | None);
    def _copy_call_kind(nd: uni.FuncCall) -> (str | None);
    def _emit_copy_refusal(nd: uni.UniNode, kind: str, why: str) -> None;
    def _emit_copy_call(kind: str, nd: uni.FuncCall) -> (ir.Value | None);
    def _copy_memo_helpers -> dict[str, any];
    def _copy_hint_name(hint: (TypeBase | None)) -> str;
    def _copy_concrete(ty: ir.Type, hint: (TypeBase | None)) -> ir.Type;
    def _copy_shape(ty: ir.Type, hint: (TypeBase | None)) -> tuple[str, any];
    def _copy_is_atomic(ty: ir.Type, hint: (TypeBase | None), deep: bool) -> bool;
    def _copy_type_label(ty: ir.Type, hint: (TypeBase | None)) -> str;
    def _copy_refusal(
        ty: ir.Type, hint: (TypeBase | None), deep: bool, seen: set[str], top: bool
    ) -> (str | None);

    def _copy_candidates(arch: str) -> list[str];
    def _copy_field_hints(arch: str) -> dict[str, (TypeBase | None)];
    def _copy_class_refusal(arch: str, deep: bool, seen: set[str]) -> (str | None);
    def _copy_retain(ty: ir.Type, val: ir.Value) -> None;
    def _copy_release(ty: ir.Type, val: ir.Value) -> None;
    def _copy_value(
        val: ir.Value,
        hint: (TypeBase | None),
        deep: bool,
        memo: (ir.Value | None),
        nd: uni.UniNode,
        kind: str
    ) -> ir.Value;

    def _copy_optional(
        val: ir.Value,
        payload_ty: ir.Type,
        hint: (TypeBase | None),
        deep: bool,
        memo: (ir.Value | None),
        nd: uni.UniNode,
        kind: str
    ) -> ir.Value;

    def _emit_copy_dispatch(
        val: ir.Value,
        arch: str,
        deep: bool,
        memo: (ir.Value | None),
        nd: uni.UniNode,
        kind: str
    ) -> ir.Value;

    def _copy_body_fn(arch: str, deep: bool, nd: uni.UniNode) -> ir.Function;
    def _copy_memo_record(memo: ir.Value, src: ir.Value, dst: ir.Value) -> None;
    def _deepcopy_fn(
        ty: ir.Type, hint: (TypeBase | None), nd: uni.UniNode
    ) -> ir.Function;

    def _deepcopy_container(
        shape: str,
        spec: str,
        src: ir.Value,
        memo: ir.Value,
        type_args: list[TypeBase],
        nd: uni.UniNode
    ) -> ir.Value;

    def _emit_jacval_slot_drop_fn(elem_mangle: str) -> (ir.Function | None);
    def _drop_fn_for(mangle: str) -> (ir.Function | None);
    def _drop_spec_for_mangle(mangle: str) -> (tuple[str, ir.Type] | None);
    def _nogc_type_arg_mangles_of_str(m: str) -> list[str];
    def _gc_mode -> str;
    def _emit_rc_helpers -> None;
    def _emit_str_len_helpers -> None;
    def _emit_str_stamp_and_new -> None;
    def _call_str_len(b: ir.IRBuilder, ptr: ir.Value, name: str = "s.len") -> ir.Value;
    def _call_str_truthy(
        b: ir.IRBuilder, ptr: ir.Value, name: str = "s.truthy"
    ) -> ir.Value;

    def _stamp_str_len(
        b: ir.IRBuilder,
        ptr: ir.Value,
        len_val: ir.Value,
        ascii: (ir.Value | None) = None
    ) -> None;

    def _emit_str_cmp_helper -> None;
    def _one_byte_literal(val: ir.Value) -> (int | None);
    def _emit_str_cmp_one_byte(val: ir.Value, byte: int) -> ir.Value;
    def _call_str_cmp(
        b: ir.IRBuilder, lhs: ir.Value, rhs: ir.Value, name: str = "s.cmp"
    ) -> ir.Value;

    def _emit_str_cmp3_helper -> None;
    def _call_str_cmp3(
        b: ir.IRBuilder,
        l_data: ir.Value,
        l_len: ir.Value,
        r_data: ir.Value,
        r_len: ir.Value,
        name: str = "s.cmp3"
    ) -> ir.Value;

    def _str_cmp_parts_of(val: ir.Value) -> (tuple[ir.Value, ir.Value] | None);
    def _emit_memcmp_nz(a: ir.Value, b: ir.Value, n: ir.Value, name: str) -> ir.Value;
    def _emit_str_parts_cmp(
        op: str, l_data: ir.Value, l_len: ir.Value, r_data: ir.Value, r_len: ir.Value
    ) -> ir.Value;

    def _emit_str_dup_helper -> None;
    def _call_str_dup(b: ir.IRBuilder, ptr: ir.Value, name: str = "s.dup") -> ir.Value;
    def _emit_str_len_raw_helper -> None;
    def _call_str_len_raw(
        b: ir.IRBuilder, ptr: ir.Value, name: str = "s.rlen"
    ) -> ir.Value;

    def _call_str_isascii(
        b: ir.IRBuilder,
        base: ir.Value,
        ptr: ir.Value,
        nbytes: ir.Value,
        name: str = "s.isascii"
    ) -> ir.Value;

    def _emit_utf8_helpers -> None;
    def _call_utf8_cplen(
        b: ir.IRBuilder,
        ptr: ir.Value,
        nbytes: ir.Value,
        ascii: ir.Value,
        name: str = "u8.cplen",
        base: (ir.Value | None) = None
    ) -> ir.Value;

    def _call_utf8_cp_off(
        b: ir.IRBuilder,
        ptr: ir.Value,
        nbytes: ir.Value,
        cp_index: ir.Value,
        ascii: ir.Value,
        name: str = "u8.cpoff",
        base: (ir.Value | None) = None
    ) -> ir.Value;

    def _call_utf8_cp_count(
        b: ir.IRBuilder,
        ptr: ir.Value,
        nbytes: ir.Value,
        upto: ir.Value,
        ascii: ir.Value,
        name: str = "u8.cpcount",
        base: (ir.Value | None) = None
    ) -> ir.Value;

    def _utf8_base_arg(b: ir.IRBuilder, base: (ir.Value | None)) -> ir.Value;
    def _utf8_cursor_state -> tuple[ir.Function, ir.Function, ir.GlobalVariable];
    def _utf8_cursor_keyed(b: ir.IRBuilder, base: ir.Value) -> ir.Value;
    def _utf8_cursor_tag_keyed(b: ir.IRBuilder, tag: ir.Value, name: str) -> ir.Value;
    def _utf8_cursor_fn -> ir.Function;
    def _utf8_forget_fn -> ir.Function;
    def _utf8_forget_on_free(b: ir.IRBuilder, ptr: ir.Value) -> ir.IRBuilder;
    def _utf8_pick_anchor(
        b: ir.IRBuilder,
        want: ir.Value,
        spots: tuple[ir.Value, ir.Value],
        cursor: tuple[ir.Value, ir.Value],
        tail: tuple[ir.Value, ir.Value],
        known: ir.Value,
        name: str
    ) -> tuple[ir.Value, ir.Value, ir.Value];

    def _call_utf8_cp_len_at(
        b: ir.IRBuilder,
        ptr: ir.Value,
        nbytes: ir.Value,
        off: ir.Value,
        name: str = "u8.cplenat"
    ) -> ir.Value;

    def _call_utf8_char_at(
        b: ir.IRBuilder,
        ptr: ir.Value,
        nbytes: ir.Value,
        off: ir.Value,
        name: str = "u8.char"
    ) -> ir.Value;

    def _call_utf8_prev(
        b: ir.IRBuilder, ptr: ir.Value, off: ir.Value, name: str = "u8.prev"
    ) -> ir.Value;

    def _call_utf8_advance(
        b: ir.IRBuilder,
        ptr: ir.Value,
        nbytes: ir.Value,
        off: ir.Value,
        delta: ir.Value,
        ascii: ir.Value,
        name: str = "u8.adv"
    ) -> ir.Value;

    def _call_utf8_decode(
        b: ir.IRBuilder, ptr: ir.Value, nbytes: ir.Value, name: str = "u8.decode"
    ) -> ir.Value;

    def _call_utf8_gather(
        b: ir.IRBuilder,
        ptr: ir.Value,
        nbytes: ir.Value,
        start: ir.Value,
        stop: ir.Value,
        step: ir.Value,
        ascii: ir.Value,
        out: ir.Value,
        cap: ir.Value,
        name: str = "u8.gather"
    ) -> ir.Value;

    def _call_utf8_unit_in(
        b: ir.IRBuilder,
        charset: ir.Value,
        charset_len: ir.Value,
        unit: ir.Value,
        width: ir.Value,
        name: str = "u8.unitin"
    ) -> ir.Value;

    def _emit_u8_lone_ascii(
        b: ir.IRBuilder,
        s: ir.Value,
        n: ir.Value,
        off: ir.Value,
        byte: ir.Value,
        name: str = "u8.lone"
    ) -> ir.Value;

    def _emit_wrap_clamp(
        b: ir.IRBuilder,
        value: ir.Value,
        length: ir.Value,
        lo: ir.Value,
        hi: ir.Value,
        name: str = "wc"
    ) -> ir.Value;

    def _str_desc_type -> ir.IdentifiedStructType;
    def _str_desc_kind -> str;
    def _str_norm(val: ir.Value) -> ir.Value;
    def _str_view(val: ir.Value) -> ir.Value;
    def _str_borrow(val: ir.Value) -> ir.Value;
    def _consume_str_args(values: list[ir.Value]) -> None;
    def _str_materialize(val: ir.Value) -> ir.Value;
    def _str_norm_optional(val: ir.Value | None) -> (ir.Value | None);
    def _str_arg(val: ir.Value | None) -> (ir.Value | None);
    def _emit_str_desc_helpers -> None;
    def _membrane_str_out(b: ir.IRBuilder, val: ir.Value) -> ir.Value;
    def _membrane_str_in(b: ir.IRBuilder, val: ir.Value) -> ir.Value;
    def _str_alloc(b: ir.IRBuilder, size: ir.Value, name: str = "s.buf") -> ir.Value;
    def _str_finish(
        b: ir.IRBuilder,
        buf: ir.Value,
        len_val: ir.Value,
        ascii: (ir.Value | None) = None
    ) -> None;

    def _rc_alloc(size: ir.Value, name: str = "rc.alloc") -> ir.Value;
    def _emit_rc_count_update(
        fn: ir.Function,
        b: ir.IRBuilder,
        cnt_ptr: ir.Value,
        old_cnt: (ir.Value | None),
        op: str,
        ordering: str,
        tag: str
    ) -> tuple[ir.IRBuilder, ir.Value];

    def _emit_rc_mark_threaded -> None;
    def _emit_rc_retain(ptr: ir.Value, op: str = "", loc: str = "") -> None;
    def _emit_rc_release_simple(ptr: ir.Value, op: str = "", loc: str = "") -> None;
    def _emit_rc_release_typed(val: ir.Value, op: str = "", loc: str = "") -> None;
    def _arch_is_acyclic(arch_name: str) -> bool;
    def _nogc_osp_skip(val: ir.Value) -> bool;
    def _nogc_headerless -> bool;
    def _arch_is_osp_name(arch_name: str) -> bool;
    def _arch_is_walker_name(arch_name: str) -> bool;
    def _emit_struct_drop_fn(type_name: str) -> (ir.Function | None);
    def _emit_struct_drop_body_fn(type_name: str) -> (ir.Function | None);
    def _drop_dispatches(type_name: str) -> bool;
    def _emit_nogc_field_drops(
        b: ir.IRBuilder, type_name: str, _dobj: ir.Value
    ) -> None;

    def _emit_container_drop_fn(cont_name: str) -> (ir.Function | None);
    def _nogc_elem_drop_slot_ty -> ir.Type;
    def _nogc_stamp_elem_drops(cont: ir.Value | None, elem_mangles: list[str]) -> None;
    def _nogc_elem_prep(
        expr: uni.UniNode | None, val: ir.Value | None
    ) -> (ir.Value | None);

    def _nogc_type_arg_mangles(expr: uni.UniNode | None) -> list[str];
    def _nogc_emit_drop(val: ir.Value, op: str = "", loc: str = "") -> bool;
    def _nogc_str_free_owned(val: ir.Value) -> None;
    def _nogc_free_scratch(val: ir.Value, op: str) -> None;
    def _emit_set_type_tag(b: ir.IRBuilder, ptr_i8: ir.Value, type_name: str) -> None;
    def _emit_magic_check(
        b: ir.IRBuilder, ptr: ir.Value, name_prefix: str = "mc"
    ) -> ir.Value;

    def _emit_hdr_tag_is(
        b: ir.IRBuilder,
        raw: ir.Value,
        names: list[str],
        exact: bool = True,
        untagged: bool = False
    ) -> ir.Value;

    def _emit_rc_retain_fast(retain_fn: ir.Function) -> None;
    def _emit_rc_release_fast(
        fn: ir.Function, release_fn: ir.Function, may_cycle: bool
    ) -> None;

    def _emit_rc_possible_root_fn -> ir.Function;
    def _mark_owned(val: ir.Value) -> ir.Value;
    def _is_owned(val: ir.Value) -> bool;
    def _is_null_ptr_const(val: ir.Value) -> bool;
    def _sys_stream_of(value: uni.Expr) -> (str | None);
    def _emit_print_call(stream: str, fmt_ptr: ir.Value, args: list[ir.Value]) -> None;
    def _opt_result_owned(val: ir.Value, expr: object) -> bool;
    def _can_native_move_lower(nd: object) -> bool;
    def _nogc_consume_assigned_local(nd: uni.Assignment) -> bool;
    def _bind_borrowed(nd: uni.Assignment, var_name: str, slot_ty: ir.Type) -> bool;
    def _release_owned_operands(
        left_orig: ir.Value, right_orig: ir.Value, op: str = ""
    ) -> None;

    def _dispatch_receiver_method(
        type_name: str,
        method_name: str,
        receiver: ir.Value,
        original: ir.Value,
        nd: uni.FuncCall
    ) -> (ir.Value | None);

    def _compare_result(
        result: ir.Value,
        left_orig: ir.Value,
        right_orig: ir.Value,
        release_operands: bool,
        op: str
    ) -> ir.Value;

    def _release_owned_args(call_args: list[ir.Value], op: str = "call_arg") -> None;
    def _rc_call_with_ctx(
        fn: ir.Function, args: list[ir.Value], op: str, loc: str = "", name: str = ""
    ) -> ir.Value;

    def _is_raw_int_ptr(value: ir.Value) -> bool;
    def _emit_slot_release(value: ir.Value, op: str, loc: str = "") -> None;
    def _emit_slot_rebind(
        slot: ir.Value, value: ir.Value, owned: bool, op: str, loc: str = ""
    ) -> None;

    def _emit_slot_clear(slot: ir.Value, op: str, loc: str = "") -> None;
    def _release_after_store(value: ir.Value, op: str) -> None;
    def _emit_scope_cleanup(
        skip_var: (str | None) = None, ret_val: object = None, loc: str = ""
    ) -> None;

    def _emit_loop_iter_cleanup(body_locals: list[str], loc: str = "") -> None;
    def _emit_iter_slot_release(alloca: ir.Value, var_name: str, loc: str) -> None;
    def _bind_loop_coll_slot(val: ir.Value) -> (str | None);
    def _release_loop_coll_slot(var_name: str, op: str = "", loc: str = "") -> None;
    def _rc_strdup(ptr: ir.Value, name: str = "rc.str", raw: bool = False) -> ir.Value;
    def _emit_struct_release_fn(arch_name: str) -> None;
    def _emit_container_repr(
        val: ir.Value, type_key: (str | None)
    ) -> (ir.Value | None);

    def _repr_fn_for_type_key(type_key: str) -> (ir.Function | None);
    def _repr_str_fn -> ir.Function;
    def _repr_leaf_fn(kind: str) -> (ir.Function | None);
    def _repr_jacval_fn -> (ir.Function | None);
    def _str_jacval_fn -> (ir.Function | None);
    def _runtime_repr_key(val: ir.Value) -> (str | None);
    def _repr_obj_fn(arch_name: str) -> ir.Function;
    def _repr_list_fn(type_key: str) -> (ir.Function | None);
    def _repr_dict_fn(type_key: str) -> (ir.Function | None);
    def _repr_set_fn(type_key: str) -> (ir.Function | None);
    def _repr_tuple_fn(type_key: str) -> (ir.Function | None);
    def _repr_seq_fn(
        fn_name: str,
        cont_ptr_ty: ir.Type,
        elem_fn: ir.Function,
        open_text: str,
        close_text: str,
        empty_text: (str | None),
        get_fn: (ir.Function | None) = None
    ) -> ir.Function;

    def _repr_elem_spec_of_key(elem_key: str) -> (tuple[str, ir.Type] | None);
    def _repr_field_llvm_of_key(field_key: str) -> (ir.Type | None);
    def _split_type_args(s: str, sep: str = ",") -> list[str];
    def _repr_const_str(text: str) -> ir.Value;
    def _repr_acc_concat(acc_slot: ir.Value, piece: ir.Value, own_piece: bool) -> None;
    def _repr_maybe_sep(
        fn: ir.Function, i_val: ir.Value, acc_slot: ir.Value, sep_g: ir.Value
    ) -> None;

    def _repr_call_elem_fn(elem_fn: ir.Function, elem: ir.Value) -> ir.Value;
    def _emit_set_helpers(
        elem_type_name: str, elem_type: ir.Type, elem_size: int = 0
    ) -> None;

    def _codegen_set_val(nd: uni.SetVal) -> (ir.Value | None);
    def _int_width_of(val: ir.Value) -> int;
    def _scalar_shape(nd: (uni.UniNode | None)) -> (ScalarShape | None);
    def _scalar_shape_named(name: (str | None)) -> (ScalarShape | None);
    def _is_unsigned_node(nd: (uni.UniNode | None)) -> bool;
    def _is_sized_node(nd: (uni.UniNode | None)) -> bool;
    def _is_signed_sized_node(nd: (uni.UniNode | None)) -> bool;
    def _scalar_llvm(shape: ScalarShape) -> ir.Type;
    def _lower_coercion(nd: uni.Expr, val: ir.Value) -> ir.Value;
    def _convert_scalar(val: ir.Value, src: ScalarShape, dst: ScalarShape) -> ir.Value;
    def _codegen_sized_cast(nd: uni.FuncCall, name: str) -> (ir.Value | None);
    def _names_user_symbol(target: uni.UniNode) -> bool;
    def _codegen_sized_wrap(nd: uni.FuncCall, name: str) -> (ir.Value | None);
    def _codegen_sized_bound(name: str, attr: str) -> (ir.Value | None);
    def _codegen_wrapping(nd: uni.FuncCall, name: str) -> (ir.Value | None);
    def _codegen_type_name_str(name: str) -> ir.Value;
    def _emit_checked_int_cast(
        val: ir.Value, src: ScalarShape, dst: ScalarShape
    ) -> ir.Value;

    def _emit_float_to_int_cast(
        val: ir.Value, src: ScalarShape, dst: ScalarShape
    ) -> ir.Value;

    def _emit_wrap_to(val: ir.Value, src: ScalarShape, dst: ScalarShape) -> ir.Value;
    def _emit_overflow_op(
        op: str, left: ir.Value, right: ir.Value, unsigned: bool
    ) -> ir.Value;

    def _emit_checked_neg(val: ir.Value) -> ir.Value;
    def _emit_checked_abs(val: ir.Value) -> ir.Value;
    def _emit_shift_count_check(count: ir.Value, width: int) -> None;
    def _shift_count_as(count: ir.Value, target: ir.IntType) -> ir.Value;
    def _emit_plain_int_shl(left: ir.Value, right: ir.Value) -> ir.Value;
    def _emit_plain_int_shr(left: ir.Value, right: ir.Value) -> ir.Value;
    def _emit_checked_shl(left: ir.Value, right: ir.Value, unsigned: bool) -> ir.Value;
    def _emit_shr(left: ir.Value, right: ir.Value, unsigned: bool) -> ir.Value;
    def _emit_int_divmod(
        left: ir.Value, right: ir.Value, unsigned: bool, trap_min: bool = True
    ) -> tuple[(ir.Value, ir.Value)];

    def _codegen_body(stmts: Sequence[uni.UniNode]) -> None;
    def _loop_exit_blocks(
        func: ir.Function,
        nd: (uni.WhileStmt | uni.InForStmt | uni.IterForStmt),
        prefix: str
    ) -> tuple[(ir.Block | None), ir.Block];

    def _emit_loop_else(
        nd: (uni.WhileStmt | uni.InForStmt | uni.IterForStmt),
        else_bb: (ir.Block | None),
        end_bb: ir.Block
    ) -> None;

    def _release_iter_end(
        spill: (ir.Value | None),
        slot_var: (str | None),
        owns_iter: bool,
        iter_val: ir.Value,
        loc: str
    ) -> None;

    def _release_for_coll(
        spill: (ir.Value | None),
        slot_var: (str | None),
        release_op: str,
        collection_val: ir.Value,
        loc: str
    ) -> None;

    def _codegen_stmt(nd: uni.UniNode) -> None;
    def _codegen_return(nd: uni.ReturnStmt) -> None;
    def _codegen_assert_computed(
        nd: uni.AssertStmt, is_false: ir.Value, where: str
    ) -> None;

    def _exc_binding_slot(var_name: str, slot_type: ir.Type) -> ir.Value;
    def _unwind_top_slot(
        b: ir.IRBuilder, context: (ir.Value | None) = None
    ) -> ir.Value;

    def _unwind_node_type -> ir.Type;
    def _register_unwind_cleanup -> None;
    def _unwind_shadow_slots(
        func: ir.Function, slots: list[tuple[str, ir.Value]]
    ) -> dict[int, ir.Value];

    def _unwind_nothrow_callee(name: str) -> bool;
    def _drop_guard_fn(hook: ir.Function, owner: str) -> ir.Function;
    def _unwind_raise_sites(
        func: ir.Function, slots: list[tuple[str, ir.Value]]
    ) -> (list[tuple[ir.Instruction, set[int]]] | None);

    def _unwind_release_at_raises(
        func: ir.Function,
        slots: list[tuple[str, ir.Value]],
        sites: list[tuple[ir.Instruction, set[int]]]
    ) -> None;

    def _hoist_entry_allocas(entry_blk: ir.Block) -> None;
    def _codegen_tail_return(nd: uni.ReturnStmt) -> None;
    def _thunk_tail_callable(cfunc: ir.Function, jac_fn: ir.Function) -> bool;
    def _thunk_tail_call(cfunc: ir.Function, jac_fn: ir.Function) -> None;
    def _c_entry_tail_or_escape(c_entry: ir.Function, jac_fn: ir.Function) -> bool;
    def _c_entry_escape_fn(c_entry: ir.Function, jac_fn: ir.Function) -> ir.Function;
    def _c_entry_escape_shell(c_entry: ir.Function) -> ir.Function;
    def _tail_frame_blocker -> (str | None);
    def _retype_tail_call(blk: ir.Block, func: ir.Function) -> (ir.CallInstr | None);
    def _tail_call_mismatch(call: ir.CallInstr, func: ir.Function) -> (str | None);
    def _codegen_delete(nd: uni.DeleteStmt) -> None;
    def _codegen_destroy_target(target: uni.Expr, nd: uni.DeleteStmt) -> None;
    def _del_target_holds_graph(target: uni.Expr) -> bool;
    def _codegen_delete_list_slice(
        target: uni.AtomTrailer, slice_node: uni.Slice, nd: uni.DeleteStmt
    ) -> None;

    def _codegen_delete_location(target: uni.AtomTrailer, nd: uni.DeleteStmt) -> None;
    def _codegen_if(nd: uni.IfStmt) -> None;
    def _codegen_switch(nd: uni.SwitchStmt) -> None;
    def _codegen_while(nd: uni.WhileStmt) -> None;
    def _codegen_open_stmt(nd: uni.OpenStmt) -> None;
    def _codegen_forever(nd: uni.ForeverStmt) -> None;
    def _none_initialized_local_type(nd: uni.Assignment) -> (ir.Type | None);
    def _codegen_assignment(nd: uni.Assignment) -> None;
    def _codegen_assignment_core(nd: uni.Assignment) -> None;
    def _unbound_root(nd: uni.UniNode) -> (uni.UniNode | None);
    def _unbound_facts(nd: uni.UniNode) -> (NativeUnboundFacts | None);
    def _unbound_scan(frame: uni.UniNode) -> NativeUnboundFacts;
    def _unbound_is_nested(frame: uni.UniNode) -> bool;
    def _unbound_params(frame: uni.UniNode) -> set[str];
    def _unbound_block(nd: uni.UniNode) -> (Sequence[uni.UniNode] | None);
    def _unbound_role(nm: uni.Name, frame: uni.UniNode, top: set[int]) -> int;
    def _unbound_target_names(target: uni.UniNode, out: list[uni.Name]) -> None;
    def _unbound_is_flow(nd: uni.InForStmt) -> bool;
    def _unbound_inside(nd: (uni.UniNode | None), frame: uni.UniNode) -> bool;
    def _unbound_dominated(
        start: uni.UniNode,
        name: str,
        frame: uni.UniNode,
        firsts: dict[int, dict[str, int]],
        places: dict[int, int]
    ) -> bool;

    def _unbound_firsts(
        owner: uni.UniNode, firsts: dict[int, dict[str, int]], places: dict[int, int]
    ) -> dict[str, int];

    def _unbound_key(name: str) -> str;
    def _unbound_flag(name: str) -> ir.Value;
    def _guard_unbound_read(nd: uni.Name) -> None;
    def _guard_unbound_aug(nd: uni.Assignment) -> None;
    def _emit_unbound_check(name: str, typed: uni.UniNode) -> None;
    def _mark_unbound_targets(nd: uni.Assignment) -> None;
    def _mark_target_bound(target: uni.UniNode) -> None;
    def _mark_bound(name: str, at: uni.UniNode) -> None;
    def _codegen_dict_counter_update(nd: uni.Assignment) -> bool;
    def _same_pure_key(a: uni.UniNode, b: uni.UniNode) -> bool;
    def _codegen_ctrl(nd: uni.CtrlStmt) -> None;
    def _codegen_for(nd: uni.InForStmt) -> None;
    def _codegen_for_indexed(
        nd: uni.InForStmt,
        kind: str,
        collection_val: ir.Value,
        helpers: (dict[str, any] | None),
        var_names: list[str],
        var_types: list[ir.Type],
        rc_vars: bool,
        coll_release_op: str,
        range_start: (ir.Value | None) = None,
        elem_cast: (ir.Type | None) = None,
        unpack_target: (uni.TupleVal | None) = None,
        range_step: (ir.Value | None) = None,
        items_source: (uni.Expr | None) = None
    ) -> None;

    def _codegen_iter_for(nd: uni.IterForStmt) -> None;
    def _codegen_match(nd: uni.MatchStmt) -> None;
    def _match_pattern_cond(
        pat: uni.MatchPattern, subj: ir.Value, subj_ty: (TypeBase | None) = None
    ) -> (ir.Value | None);

    def _match_seq_cond(
        pat: uni.MatchSequence, subj: ir.Value, subj_ty: (TypeBase | None) = None
    ) -> (ir.Value | None);

    def _match_tuple_seq_cond(
        pat: uni.MatchSequence, subj: ir.Value, subj_ty: (TypeBase | None) = None
    ) -> (ir.Value | None);

    def _match_map_cond(
        pat: uni.MatchMapping, subj: ir.Value, subj_ty: (TypeBase | None) = None
    ) -> (ir.Value | None);

    def _match_arch_cond(
        pat: uni.MatchArch, subj: ir.Value, subj_ty: (TypeBase | None) = None
    ) -> (ir.Value | None);

    def _match_seq_parts(
        pat: uni.MatchSequence
    ) -> tuple[list[uni.MatchPattern], uni.MatchStar | None, list[uni.MatchPattern]];

    def _match_subj_ty(expr: (uni.UniNode | None)) -> (TypeBase | None);
    def _match_elem_ty_of(
        subj_ty: (TypeBase | None), prefix: str, idx: int
    ) -> (TypeBase | None);

    def _match_cast_elem(elem: ir.Value, elem_ty: (TypeBase | None)) -> ir.Value;
    def _match_map_key(
        kv: uni.MatchKVPair, helpers: dict[str, any]
    ) -> (ir.Value | None);

    def _match_arch_name(pat: uni.MatchArch) -> (str | None);
    def _match_arch_fields(
        pat: uni.MatchArch, arch_name: str
    ) -> (list[tuple[str, uni.MatchPattern]] | None);

    def _match_value_eq(subj: ir.Value, value_node: uni.UniNode) -> (ir.Value | None);
    def _bind_match_pattern(
        pat: uni.MatchPattern, subj: ir.Value, subj_ty: (TypeBase | None) = None
    ) -> None;

    def _bind_match_capture(cap_name: str, val: ir.Value, owned: bool = False) -> None;
    def _bind_match_seq(
        pat: uni.MatchSequence, subj: ir.Value, subj_ty: (TypeBase | None) = None
    ) -> None;

    def _bind_match_map(
        pat: uni.MatchMapping, subj: ir.Value, subj_ty: (TypeBase | None) = None
    ) -> None;

    def _bind_match_arch(
        pat: uni.MatchArch, subj: ir.Value, subj_ty: (TypeBase | None) = None
    ) -> None;

    def _apply_scalar_aug_op(
        current: ir.Value,
        rhs: ir.Value,
        aug_op: str,
        rhs_node: (uni.Expr | None) = None,
        unsigned: bool = False,
        target_type: any = None,
        sized: bool = True
    ) -> (ir.Value | None);

    def _compute_aug_value(
        nd: uni.Assignment,
        target_expr: uni.Expr,
        current: ir.Value,
        rhs: ir.Value,
        inplace_slot: (ir.Value | None)
    ) -> tuple[(ir.Value | None), bool, bool];

    def _try_flow_for_parallel(nd: uni.InForStmt) -> bool;
    def _na_chunks_shape(expr: object) -> (tuple[uni.Expr, uni.Expr] | None);
    def _try_chunked_for(nd: uni.InForStmt) -> bool;
    def _emit_chunk_header(
        coll: ir.Value,
        n_val: ir.Value,
        ci: ir.Value,
        hdr: ir.Value,
        len_fn: ir.Function
    ) -> None;

    def _emit_last_use_releases(stmt: uni.UniNode) -> None;
    def _emit_struct_call(name: str, nd: uni.FuncCall) -> (ir.Value | None);
    def _emit_struct_pack(
        nd: uni.FuncCall,
        params: Sequence[uni.Expr | uni.KWPair],
        fields: list[tuple[str, int, bool]],
        total: int,
        little: bool
    ) -> (ir.Value | None);

    def _emit_struct_unpack(
        nd: uni.FuncCall,
        params: Sequence[uni.Expr | uni.KWPair],
        fields: list[tuple[str, int, bool]],
        total: int,
        little: bool
    ) -> (ir.Value | None);

    def _emit_struct_decode(
        fields: list[tuple[str, int, bool]], little: bool, data: ir.Value
    ) -> tuple[list[ir.Value], list[ir.Type]];

    def _emit_struct_tuple(
        values: list[ir.Value], elem_types: list[ir.Type]
    ) -> ir.Value;

    def _emit_struct_unpack_from(
        nd: uni.FuncCall,
        params: Sequence[uni.Expr | uni.KWPair],
        fields: list[tuple[str, int, bool]],
        total: int,
        little: bool
    ) -> (ir.Value | None);

    def _emit_trace_fn(arch_name: str) -> None;
    def _register_trace_pair(
        dtor_fn: (ir.Function | None), trace_fn: ir.Function
    ) -> bool;

    def _finalize_trace_lookup -> None;
    def _require_trace_fn(type_name: str, participates: bool, has_trace: bool) -> None;
    def _struct_has_ref_fields(arch_name: str) -> bool;
    def _codegen_tuple_val(nd: uni.TupleVal) -> (ir.Value | None);
    def _codegen_tuple_unpack(
        targets: Sequence[uni.UniNode],
        tuple_val: ir.Value,
        tuple_node: (uni.UniNode | None)
    ) -> bool;

    def _unpack_target_ok(target: uni.UniNode) -> bool;
    def _unpack_into(
        targets: Sequence[uni.UniNode],
        tuple_val: ir.Value,
        tuple_node: (uni.UniNode | None),
        replaced: list[tuple[str, ir.Value]]
    ) -> bool;

    def _value_kind(ty: ir.Type) -> str;
    def _rebinds_slot(
        slot_type: ir.Type, target_type: (ir.Type | None), value_type: ir.Type
    ) -> bool;

    def _unpack_store_global(
        var_name: str,
        value: ir.Value,
        moved: bool,
        at: uni.UniNode,
        replaced: list[tuple[str, ir.Value]]
    ) -> bool;

    def _codegen_tuple_index(
        tuple_val: ir.Value, idx_val: ir.Value, struct_type: ir.LiteralStructType
    ) -> (ir.Value | None);

    def _variadic_elem_coerce(
        val: ir.Value, container: (uni.UniNode | None)
    ) -> ir.Value;

    def _list_get_of_value(value: ir.Value) -> (ir.Function | None);
    def _tuple_struct_of_value(
        val: (ir.Value | None)
    ) -> (ir.LiteralStructType | None);

    def _tuple_iter_shape(expr: (uni.UniNode | None), val: (ir.Value | None)) -> bool;
    def _tuple_seq_flavor(elem_types: list[ir.Type]) -> tuple[str, ir.Type] | None;
    def _tuple_iter_seq(
        expr: uni.UniNode | None,
        val: ir.Value | None,
        consume_source: bool = True,
        element_type: ir.Type | None = None,
        own_elements: bool = False
    ) -> tuple[ir.Value, str, ir.Type, ir.Type | None] | None;

    def _variadic_tuple_seq_type(type_args: list[TypeBase]) -> (ir.Type | None);
    def _tuple_seq_coerce(val: ir.Value, target_type: ir.Type) -> (ir.Value | None);
    def _get_struct_size(struct_type: ir.LiteralStructType) -> int;
    def _sizeof_llvm(ty: ir.Type) -> ir.Value;
    def _box_value_tuple(val: ir.Value, loc: str = "") -> ir.Value;
    def _tuple_managed_fields(struct_type: ir.LiteralStructType) -> list[int];
    def _tuple_slot_owns(nd: uni.Assignment, var_name: str, slot_ty: ir.Type) -> bool;
    def _bind_owned_tuple_slot(
        var_name: str, slot: ir.Value, value: ir.Value, loc: str = ""
    ) -> None;

    def _release_tuple_slot(slot: ir.Value, op: str) -> None;
    def _coerce_tuple_to_struct(val: ir.Value, target_struct: ir.Type) -> ir.Value;
    def _jac_optional_type(payload: ir.Type) -> ir.Type;
    def _opt_payload_of(t: ir.Type) -> (ir.Type | None);
    def _opt_ptr_payload_of(t: ir.Type) -> (ir.Type | None);
    def _flow_narrowed_type_of(expr: (uni.UniNode | None)) -> (TypeBase | None);
    def _narrowed_flow_type(nd: uni.UniNode) -> (TypeBase | None);
    def _narrowing_blocked_by_none_test(nd: uni.UniNode) -> bool;
    def _narrowing_stable_in_loops(nd: uni.UniNode, name: str) -> bool;
    def _loop_rebinds_name(loop: uni.UniNode, name: str) -> bool;
    def _target_bound_names(target: uni.UniNode) -> list[uni.Name];
    def _body_assigns_before(
        loop: uni.WhileStmt | uni.ForeverStmt | uni.InForStmt | uni.IterForStmt,
        child: (uni.UniNode | None),
        name: str
    ) -> bool;

    def _apply_flow_narrowing(nd: uni.UniNode, val: ir.Value) -> ir.Value;
    def _unbox_narrowed_member(nd: uni.AtomTrailer, val: ir.Value) -> ir.Value;
    def _bare_any_container_type(nt: ClassType) -> (ir.Type | None);
    def _lower_function_signature(t: SemanticFunctionType) -> ir.FunctionType;
    def _lower_function_type_raw(t: SemanticFunctionType) -> ir.PointerType;
    def _stack_entry_alloca(var_type: ir.Type, name: str) -> ir.Value;
    def _abi_sizeof(t: ir.Type) -> int;
    def _resolve_jac_type(type_expr: (uni.UniNode | None)) -> ir.Type;
    def _lower_type_by_name(name: (str | None)) -> (ir.Type | None);
    def _lower_untyped_annotation(nd: uni.UniNode) -> (ir.Type | None);
    def _lower_list_for_elem(elem_llvm: ir.Type) -> ir.Type;
    def _resolve_decl_type(
        type_expr: (uni.UniNode | None), value: (uni.UniNode | None)
    ) -> ir.Type;

    def _widened_tuple_decl_type(
        type_expr: (uni.UniNode | None), value: (uni.UniNode | None)
    ) -> (ir.Type | None);

    def _tuple_struct_of(elem_types: list[ir.Type]) -> ir.LiteralStructType;
    def _byvalue_ret_type(ret_type: ir.Type) -> ir.Type;
    def _resolve_sig_type(type_expr: (uni.UniNode | None)) -> ir.Type;
    def _resolve_return_type(
        type_expr: (uni.UniNode | None), method: bool = False
    ) -> ir.Type;

    def _resolve_field_type(var: uni.UniNode) -> ir.Type;
    def _foreign_optional_field(tb: any) -> bool;
    def _typevar_optional_field(tb: any) -> bool;
    def _erased_typevar_names(tb: any) -> list[str];
    def _erased_seq_type(tb: any) -> (ir.Type | None);
    def _erased_decl(tb: any) -> bool;
    def _erased_field(type_name: str, fname: str) -> bool;
    def _erased_field_owner(type_name: str, fname: str) -> (str | None);
    def _erased_boxable(t: (ir.Type | None), want: (ir.Type | None) = None) -> bool;
    def _erased_box(val: ir.Value, want: (ir.Type | None) = None) -> ir.Value;
    def _erased_want(
        tv_names: list[str], owner: any, decl: (str | None) = None
    ) -> (ir.Type | None);

    def _erased_slot(sp: uni.ParamVar, slot_type: ir.Type) -> bool;
    def _erased_arg_want(nd: uni.FuncCall, sp: uni.ParamVar) -> (ir.Type | None);
    def _box_erased_arg(
        nd: uni.FuncCall, sp: uni.ParamVar, val: ir.Value, slot_type: ir.Type
    ) -> ir.Value;

    def _erased_decl_names(tb: any) -> list[str];
    def _erased_unbox(
        ptr: ir.Value, want: (ir.Type | None), owned: bool = False
    ) -> (ir.Value | None);

    def _erased_call_result(
        nd: uni.FuncCall, func: ir.Function, result: ir.Value
    ) -> ir.Value;

    def _type_base_is_unknown(tb: any) -> bool;
    def _emit_unlowerable_type(type_expr: uni.UniNode, tb: any) -> ir.Type;
    def _lower_type(t: any) -> (ir.Type | None);
    def _unify_repr_lowering(reprs: list[ir.Type | None]) -> (ir.Type | None);
    def _lower_class_type(t: ClassType) -> (ir.Type | None);
    def _lower_function_type(t: SemanticFunctionType) -> ir.PointerType;
    def _type_key_of(expr: (uni.UniNode | None)) -> (str | None);
    def _enum_name_of(expr: (uni.UniNode | None)) -> (str | None);
    def _tuple_key_of(expr: (uni.UniNode | None)) -> (str | None);
    def _set_spec_of(expr: (uni.UniNode | None)) -> (str | None);
    def _dict_key_of(expr: (uni.UniNode | None)) -> (str | None);
    def _list_spec_of(expr: (uni.UniNode | None)) -> (str | None);
    def _spec_of(
        expr: (uni.UniNode | None),
        names: tuple[str, ...],
        registry: dict[str, ir.IdentifiedStructType]
    ) -> (str | None);

    def _typevar_bound_struct(t: (TypeBase | None)) -> (str | None);
    def _struct_name_of(expr: (uni.UniNode | None)) -> (str | None);
    def _struct_name_for_key(tk: (str | None)) -> (str | None);
    def _common_struct_ancestor(
        parts: list[str], member: (str | None) = None
    ) -> (str | None);

    def _declares_member(type_name: str, member: str) -> bool;
    def _struct_owning_member(expr: (uni.UniNode | None), member: str) -> (str | None);
    def _erased_arch_base(tk: str) -> (str | None);
    def _split_union_key(tk: str) -> list[str];
    def _ptr_box_kind(rt: any) -> int;
    def _struct_ptr_pointee_name(val: ir.Value) -> (str | None);
    def _struct_array_elem_ptr(ptr: ir.Value, idx_val: ir.Value) -> ir.Value;
    def _restore_list_read(
        value: (ir.Value | None), collection: uni.UniNode
    ) -> (ir.Value | None);

    def _restore_dict_read(
        value: ir.Value, collection: (uni.UniNode | None)
    ) -> ir.Value;

    def _dict_read_llvm(storage: ir.Type, collection: (uni.UniNode | None)) -> ir.Type;
    def _list_elem_llvm_of(expr: (uni.UniNode | None)) -> (ir.Type | None);
    def _dict_val_llvm_of(expr: (uni.UniNode | None)) -> (ir.Type | None);
    def _iter_elem_llvm_of(expr: (uni.UniNode | None)) -> (ir.Type | None);
    def _typed_elem_llvm_of(
        expr: (uni.UniNode | None), prefix: str, arg_index: int = 0
    ) -> (ir.Type | None);

    def _static_elem_llvm_of(expr: (uni.UniNode | None)) -> (ir.Type | None);
    def _elem_spec_of(expr: (uni.UniNode | None)) -> (str | None);
    def _get_name(nd: (uni.UniNode | None)) -> (str | None);
    def _to_bool(val: ir.Value) -> ir.Value;
    def _consume_bool(val: ir.Value) -> ir.Value;
    def _finish_borrowed_read(
        owner: ir.Value, value: (ir.Value | None)
    ) -> (ir.Value | None);

    def _jacval_text_len(tag: ir.Value, payload: ir.Value, label: str) -> ir.Value;
    def _jacval_truthy(jv: ir.Value) -> ir.Value;
    def _jacval_is_none(jv: ir.Value, negate: bool) -> ir.Value;
    def _entry_alloca(var_type: ir.Type, name: str) -> ir.Value;
    def _zero_const(ty: ir.Type) -> ir.Constant;
    def _coerce_type(val: ir.Value, target_type: ir.Type) -> ir.Value;
    def _coerce_type_inner(val: ir.Value, target_type: ir.Type) -> ir.Value;
    def _promote_to_float(
        left: ir.Value, right: ir.Value, unsigned: bool = False
    ) -> tuple[(ir.Value, ir.Value)];

    def _emit_binary_op(
        op: str,
        left: ir.Value,
        right: ir.Value,
        unsigned: bool = False,
        inplace_slot: (ir.Value | None) = None,
        sized: bool = True
    ) -> (ir.Value | None);

    def _str_concat_fresh(
        left: ir.Value, right: ir.Value, len1: ir.Value, len2: ir.Value, total: ir.Value
    ) -> ir.Value;

    def _emit_str_concat_inplace(
        left: ir.Value, right: ir.Value, slot: ir.Value
    ) -> (ir.Value | None);

    def _unify_int_widths(
        left: ir.Value, right: ir.Value
    ) -> tuple[(ir.Value, ir.Value)];

    def _emit_int_bitwise(op: str, left: ir.Value, right: ir.Value) -> ir.Value;
    def _to_float_type(val: ir.Value, target: ir.Type, unsigned: bool) -> ir.Value;
    def _emit_arch_dunder_binop(
        op: str, left: ir.Value, right: ir.Value
    ) -> (ir.Value | None);

    def _emit_comparison(
        op: str,
        left: ir.Value,
        right: ir.Value,
        is_float: bool,
        unsigned: bool = False,
        key_ret: (TypeBase | None) = None,
        tuple_elems: (list[TypeBase] | None) = None
    ) -> (ir.Value | None);

    def _int_lt_gt_pair(
        left: ir.Value, right: ir.Value, unsigned: bool, name: str
    ) -> tuple[(ir.Value, ir.Value)];

    def _emit_order_pair(
        left: ir.Value,
        right: ir.Value,
        is_float: bool,
        unsigned: bool,
        name: str,
        key_ret: (TypeBase | None) = None
    ) -> (tuple[(ir.Value, ir.Value)] | None);

    def _is_static_method_func(func: ir.Function) -> bool;
    def _bound_method_owner(
        type_name: str, method_name: str, fnty: ir.FunctionType
    ) -> str;

    def _emit_bound_method_value(
        receiver: ir.Value, type_name: str, method_name: str
    ) -> (ir.Value | None);

    def _is_jacval_ty(t: ir.Type) -> bool;
    def _is_jacval_boxable(t: ir.Type) -> bool;
    def _sort_key_supported(ty: ir.Type) -> bool;
    def _sort_key_supported_d(ty: ir.Type, depth: int) -> bool;
    def _sort_key_return_type(nd: (uni.UniNode | None)) -> (TypeBase | None);
    def _sort_key_orderable(ty: (TypeBase | None)) -> (bool | None);
    def _sort_key_unsigned(nd: (uni.UniNode | None)) -> bool;
    def _agg_key_args(
        key_ret: (TypeBase | None), agg_name: str
    ) -> (list[TypeBase] | None);

    def _key_elem_unsigned(et: (TypeBase | None)) -> bool;
    def _container_class_name(ty: (TypeBase | None)) -> (str | None);
    def _emit_jacval_ordering(
        op: str, jv: ir.Value, peer: ir.Value, jv_on_left: bool
    ) -> (ir.Value | None);

    def _jacval_numeric_parts(
        v: ir.Value, label: str
    ) -> tuple[ir.Value, ir.Value, ir.Value, ir.Value];

    def _emit_jacval_arith(
        op: str, left: ir.Value, right: ir.Value
    ) -> (ir.Value | None);

    def _emit_jacval_sign(op: str, operand: ir.Value) -> (ir.Value | None);
    def _emit_any_arch_eq(
        op: str, typed: ir.Value, boxed: ir.Value
    ) -> (ir.Value | None);

    def _emit_mixed_jacval_comparison(
        op: str, left: ir.Value, right: ir.Value
    ) -> (ir.Value | None);

    def _emit_optional_eq(
        op: str,
        left: ir.Value,
        right: ir.Value,
        is_float: bool,
        unsigned: bool = False,
        key_ret: (TypeBase | None) = None
    ) -> (ir.Value | None);

    def _emit_jacval_eq(left: ir.Value, right: ir.Value) -> ir.Value;
    def _is_graph_type(ty: (TypeBase | None)) -> bool;
    def _cmp_static_type(
        left_node: uni.UniNode, right_node: uni.UniNode
    ) -> (TypeBase | None);

    def _tuple_shared_elem_types(
        left_node: uni.UniNode, right_node: uni.UniNode
    ) -> (list[TypeBase] | None);

    def _tuple_cmp_shape(ty: ir.Type) -> str;
    def _restore_erased_cmp_operands(
        left: ir.Value, right: ir.Value, ty: (TypeBase | None)
    ) -> tuple[ir.Value, ir.Value];

    def _emit_arch_eq(op: str, left: ir.Value, right: ir.Value) -> (ir.Value | None);
    def _eq_fn_new(cache_key: str, left_ty: ir.Type, right_ty: ir.Type) -> ir.Function;
    def _eq_fn_prologue(fn: ir.Function) -> tuple[ir.Block, ir.Block];
    def _emit_mixed_list_eq(
        left: ir.Value,
        right: ir.Value,
        left_ty: (TypeBase | None),
        right_ty: (TypeBase | None)
    ) -> (ir.Value | None);

    def _checked_list_elem(
        value: ir.Value, ty: (TypeBase | None)
    ) -> (TypeBase | None);

    def _is_number_slot(elem_type: ir.Type, elem_ty: (TypeBase | None)) -> bool;
    def _erased_elem_view(elem_ty: (TypeBase | None)) -> (ir.Type | None);
    def _emit_jacval_number_eq(
        boxed: ir.Value, number: ir.Value, unsigned: bool
    ) -> ir.Value;

    def _emit_exact_number_eq(
        left: ir.Value, right: ir.Value, left_unsigned: bool, right_unsigned: bool
    ) -> ir.Value;

    def _widen_list_int(value: ir.Value, unsigned: bool) -> ir.Value;
    def _emit_dict_eq(
        left: ir.Value, right: ir.Value, dict_key: str, val_ty: (TypeBase | None)
    ) -> (ir.Value | None);

    def _dict_eq_fn(dict_key: str, val_ty: (TypeBase | None)) -> (ir.Function | None);
    def _emit_view_eq(
        op: str,
        left: ir.Value,
        right: ir.Value,
        left_node: uni.UniNode,
        right_node: uni.UniNode
    ) -> (ir.Value | None);

    def _setlike_eq_fn(
        left_ty: ir.Type, right_ty: ir.Type, view_ty: TypeBase
    ) -> (ir.Function | None);

    def _view_item_pair(view_ty: TypeBase) -> (ir.LiteralStructType | None);
    def _setlike_elem_eq(
        x: ir.Value, y: ir.Value, view_ty: TypeBase
    ) -> (ir.Value | None);

    def _opt_membership_operand(
        left: ir.Value, slot_type: ir.Type
    ) -> tuple[ir.Value, ir.Value | None];

    def _codegen_int_floor_divmod(
        left: ir.Value, right: ir.Value
    ) -> tuple[(ir.Value, ir.Value)];

    def _codegen_float_floor_div(left: ir.Value, right: ir.Value) -> ir.Value;
    def _codegen_float_floor_mod(left: ir.Value, right: ir.Value) -> ir.Value;
    def _spec_name_match(tk: str, names: tuple[str, ...]) -> bool;
    def _opt_sole_member(t: any) -> (TypeBase | None);
    def _spec_union_agreement(t: any, names: tuple[str, ...]) -> (any | None);
    def _is_object_union_key(t: any, key_llvm: ir.Type) -> bool;
    def _elem_storage_llvm(t: any) -> (ir.Type | None);
    def _aos_elem_of(type_expr: uni.UniNode | None) -> (str | None);
    def _infer_type_name(val: ir.Value) -> (str | None);
    def _infer_list_elem_type(val: ir.Value) -> (str | None);
    def _infer_compr_elem_struct(compr: uni.InnerCompr) -> (str | None);
    def _resolve_clib_type(type_expr: (uni.UniNode | None)) -> ir.Type;
    def _build_vtable(arch_name: str) -> None;
    def _emit_vtable_global(arch_name: str) -> None;
    def _vtable_slot_type(
        arch_name: str, method_name: str
    ) -> (ir.FunctionType | None);

    def _slot_abi_matches(
        fn_type: ir.FunctionType, slot_type: ir.FunctionType
    ) -> bool;

    def _vtable_slot_entry(
        arch_name: str, method_name: str, func: ir.Function
    ) -> ir.Function;

    def _vtable_global_for(arch_name: str) -> (ir.GlobalVariable | None);
    def _vtable_candidates(names: list[str]) -> list[ir.GlobalVariable];
    def _isinstance_needs_class_name(names: list[str]) -> bool;
    def _isinstance_unprovable_class(
        names: list[str], operand_arch: (str | None)
    ) -> (str | None);

    def _isinstance_class_name_hit(
        obj_ptr: ir.Value, names: list[str]
    ) -> (ir.Value | None);

    def _emit_class_name_const(arch_name: str) -> ir.Constant;
    def _default_repr_fn(arch_name: str) -> (ir.Function | None);
    def _repr_active_fns -> tuple[ir.Function, ir.Function];
    def _default_repr_piece(
        value: ir.Value, arch_name: str, field_name: str, decl: uni.HasVar
    ) -> (ir.Value | None);

    def _emit_class_display_const(arch_name: str) -> ir.Constant;
    def _emit_class_display_fn -> ir.Function;
    def _emit_runtime_class_name_fn -> (ir.Function | None);
    def _codegen_runtime_class_name(obj_val: ir.Value) -> (ir.Value | None);
    def _codegen_class_name(nd: uni.AtomTrailer) -> (ir.Value | None);
    def _codegen_type_of(receiver: uni.UniNode) -> (ir.Value | None);
    def _module_class_name(expr: uni.UniNode) -> (str | None);
    def _codegen_class_id(receiver: uni.UniNode) -> (ir.Value | None);
    def _class_id_of_value(arch_name: str, obj_val: ir.Value) -> ir.Value;
    def _codegen_class_ref(nd: uni.Name | uni.AtomTrailer) -> (ir.Value | None);
    def _is_enum_arch(name: str) -> bool;
    def _emit_isa_fn -> ir.Function;
    def _emit_isa_seq_fn -> ir.Function;
    def _folded_ord(nd: uni.FuncCall) -> (ir.Constant | None);
    def _emit_isa_hashed_fn -> ir.Function;
    def _emit_vtable_ancestry(arch_name: str) -> ir.GlobalVariable;
    def _emit_isa_vtable_fn -> ir.Function;
    def _emit_isa_records_fn -> ir.Function;
    def _vtable_set -> ir.GlobalVariable;
    def _emit_isa_vtobj_fn -> ir.Function;
    def _emit_vtable_set_registrations -> None;
    def _isinstance_name_fallback(
        hit: ir.Value, obj_ptr: ir.Value, names: list[str], prefix: str
    ) -> ir.Value;

    def _isinstance_vtable_hit(vptr: ir.Value, names: list[str]) -> ir.Value;
    def _isinstance_vtable_walk(
        vptr: ir.Value, names: list[str], prefix: str
    ) -> ir.Value;

    def _vtable_slot_certain(ty: (TypeBase | None)) -> bool;
    def _isinstance_vtable_fallback(
        hit: (ir.Value | None), vptr: ir.Value, names: list[str], prefix: str
    ) -> ir.Value;

    def _emit_isa_name_match(
        b: ir.IRBuilder,
        gate: (ir.Value | None),
        name: ir.Value,
        other: ir.Value,
        strcmp: ir.Function,
        on_match: ir.Block,
        on_miss: ir.Block
    ) -> None;

    def _emit_cstr_hash_fn -> ir.Function;
    def _jacval_hash_fn -> ir.Function;
    def _is_runtime_class_tuple(t: any) -> bool;
    def _runtime_class_value(expr: (uni.UniNode | None)) -> (ir.Value | None);
    def _runtime_class_arms(
        expr: (uni.UniNode | None)
    ) -> tuple[list[ir.Value] | None, ir.Value | None];

    def _isinstance_operand_arch(nd: uni.FuncCall, operand: ir.Value) -> (str | None);
    def _emit_isinstance_runtime(
        nd: uni.FuncCall, operand: ir.Value, type_arg: uni.UniNode
    ) -> (ir.Value | None);

    def _codegen_virtual_call(
        obj_val: ir.Value,
        method_name: str,
        args: list[ir.Value],
        obj_type_name: str,
        release_args: bool = True
    ) -> (ir.Value | None);

    def _generate_inherited_method_wrappers -> None;
    def _emit_take(nd: uni.FuncCall) -> (ir.Value | None);
    def _emit_swap(nd: uni.FuncCall) -> (ir.Value | None);
    def _callee_ability_of(nd: uni.FuncCall) -> (uni.Ability | None);
    def _native_variant_decl(decl: uni.Ability) -> uni.Ability;
    def _transfer_own_args(
        nd: uni.FuncCall,
        func: (ir.Function | None),
        args: list[ir.Value],
        release_args: list[ir.Value],
        offset: int = 0
    ) -> list[ir.Value];

    def _emit_elem_slot_drop(
        b: ir.IRBuilder,
        fn: ir.Function,
        cont: ir.Value,
        layout: dict[str, any],
        data_index: int,
        val: ir.Value
    ) -> ir.IRBuilder;

    def _slot_lowering_active -> bool;
    def _nogc_err_slot -> tuple[ir.Value, ir.Value, ir.Value];
    def _nogc_err_drop_slot -> ir.Value;
    def _nogc_text_field(type_name: str, fname: str) -> str;
    def _nogc_own_text(
        expr: (uni.UniNode | None), val: ir.Value, kind: str
    ) -> ir.Value;

    def _nogc_free_text(b: ir.IRBuilder, val: ir.Value, kind: str) -> None;
    def _nogc_release_dict_key(key: ir.Value) -> None;
    def _emit_finalizers(loop_depth: int = 0) -> bool;
    def _emit_err_check(
        callee: (uni.Ability | None), site: (uni.UniNode | None) = None
    ) -> None;

    def _emit_pending_error_check -> None;
    def _emit_err_propagate(loc: str = "") -> None;
    def _codegen_raise_slot(
        payload: ir.Value, type_id: int, msg: ir.Value, drop: (ir.Value | None) = None
    ) -> None;

    def _codegen_try_slot(nd: uni.TryStmt) -> None;
    def _codegen_try_unwind(nd: uni.TryStmt, emit_finally: bool = True) -> None;
    def _codegen_finally_guard(nd: uni.TryStmt) -> None;
    def _mark_setjmp_function(func: ir.Function) -> None;
    def _exc_context_for(b: ir.IRBuilder) -> ir.Value;
    def _emit_exc_push(b: ir.IRBuilder, state: ir.Value) -> None;
    def _emit_exc_pop(b: ir.IRBuilder) -> None;
    def _volatilize_setjmp_locals -> None;
    def _setjmp_reachable_writes(func: ir.Function, setjmp_name: str) -> set[int];
    def _setjmp_volatile_allocas(
        func: ir.Function, setjmp_name: str
    ) -> (set[int] | None);

    def _setjmp_landing(block: ir.Block, index: int) -> (ir.Block | None);
    def _setjmp_value_allocas(
        value: ir.Value, memo: dict[int, list[ir.AllocaInstr]]
    ) -> list[ir.AllocaInstr];

    def _setjmp_operands(inst: ir.Instruction) -> list[ir.Value];
    def _setjmp_region_writes(
        block: ir.Block, index: int, memo: dict[int, list[ir.AllocaInstr]]
    ) -> (set[int] | None);

    def _setjmp_call_may_raise(inst: ir.CallInstr) -> bool;
    def _setjmp_live_in(
        func: ir.Function, candidates: set[int], memo: dict[int, list[ir.AllocaInstr]]
    ) -> dict[int, set[int]];

    def _apply_list_tbaa -> None;
    def _body_keeps_list_headers(body: list[uni.UniNode]) -> bool;
    def _anchor_plain(e: object) -> bool;
    def _anchor_immutable(e: object) -> bool;
    def _anchor_container(e: object) -> bool;
    def _anchor_builtin_call(nd: uni.FuncCall) -> bool;
    def _emit_list_anchors(body: list[uni.UniNode]) -> None;
    def _list_anchor_of(
        target_val: ir.Value, elem_type: ir.Type
    ) -> (tuple[ir.Value, ir.Value] | None);

    def _tbaa_tag(
        tbaa_root: ir.MDValue, cache: dict[str, ir.MDValue], name: str
    ) -> ir.MDValue;

    def _tbaa_list_field(gep: ir.GEPInstr, list_tys: set[int]) -> (int | None);
    def _setjmp_local_base(value: ir.Value) -> (ir.Value | None);
    def _block_successors(block: ir.Block) -> list[ir.Block];
    def _push_exception_handler(
        dispatch: ir.Block, body: ir.Block
    ) -> tuple[ir.Value, ir.Value];

    def _exception_values(state: ir.Value) -> tuple[ir.Value, ir.Value, ir.Value];
    def _nogc_owned_param(p: uni.ParamVar) -> bool;
    def _emit_rc_gc_env_off_fn -> ir.Function;
    def _aos_elem_struct(type_key: str) -> (ir.Type | None);
    def _container_is_view(nd: uni.UniNode) -> bool;
    def _codegen_method_call_inner(nd: uni.FuncCall) -> (ir.Value | None);
    def _refuse_unlowered_method_call(
        nd: uni.FuncCall,
        method_name: (str | None),
        receiver: (ir.Value | None),
        mark: int
    ) -> None;

    def _field_slot_ptr(
        obj_val: ir.Value, field_name: str, type_name: str
    ) -> ir.Value;

    def _codegen_place_ptr(
        expr: uni.Expr, allow_inline: bool = False
    ) -> (ir.Value | None);

    def _nogc_owned_world -> bool;
    def _nogc_opt_slots_owned -> bool;
    def _nogc_drop_op_active(op: str) -> bool;
    def _rc_unwrap_optional(val: ir.Value) -> ir.Value;
    def _is_move_site(expr: uni.UniNode | None) -> bool;
    def _nogc_consume_local(expr: uni.UniNode | None) -> bool;
    def _drop_hook_for(type_name: str) -> (ir.Function | None);
    def _drop_member_of(owner: str) -> (uni.Ability | None);
    def _nogc_drop_fn_for(
        ptr_ty: ir.PointerType, self_type: str = ""
    ) -> (ir.Function | None);

    def _nogc_borrow_local_assign(nd: object) -> bool;
    def _aos_elem_name(t: any) -> (str | None);
    def _decl_field_llvm_types(arch_name: str) -> (dict[str, ir.Type] | None);
    def _lower_view_container(t: any) -> (ir.Type | None);
    def _program_has_subclasses(arch_name: str) -> bool;
}
