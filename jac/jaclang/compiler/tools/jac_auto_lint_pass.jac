import keyword;
import os;

glob _HEADER_COL = 10000;

walker JacAutoLintPass(TreePass) {
    static has contract: PassContract = PassContract();
    has report_only: bool = False,
        main_module: (uni.Module | None) = None,
        _exclude_patterns: list[str] = [],
        _project_root: str = "",
        _did_convert_usestate: bool = False,
        _pending_setters: list[dict[str, str]] = [],
        _base_mod: (uni.Module | None) = None,
        _base_mod_loaded: bool = False,
        _floated_ids: set[int] = set();

    def postinit -> None;
    def _is_file_excluded(file_path: str) -> bool;
    can enter_module with uni.Module entry;
    def can_convert_to_glob(assignment: uni.Assignment) -> bool;
    def names_unsafe_to_globalize(module: uni.Module) -> set[str];
    def entry_written_names(module: uni.Module) -> set[str];
    def is_module_level_construct(stmt: uni.UniNode) -> bool;
    def create_glob_from_assignment(assignment: uni.Assignment) -> uni.GlobalVars;
    def create_entry_block(stmts: list[uni.CodeBlockStmt]) -> uni.ModuleCode;
    def can_combine_has(has1: uni.ArchHas, has2: uni.ArchHas) -> bool;
    def can_combine_glob(glob1: uni.GlobalVars, glob2: uni.GlobalVars) -> bool;
    def combine_consecutive_has(body: list[uni.UniNode]) -> list[uni.UniNode];
    def combine_consecutive_glob(
        body: list[uni.ElementStmt | uni.String | uni.EmptyToken]
    ) -> list[uni.ElementStmt | uni.String | uni.EmptyToken];

    def _combine_has_in_node(nd: uni.Archetype | uni.Enum | uni.Ability) -> None;
    can enter_archetype with uni.Archetype entry;
    can enter_enum with uni.Enum entry;
    can enter_impl_def with uni.ImplDef entry;
    can exit_impl_def with uni.ImplDef exit;
    can enter_ability with uni.Ability entry;
    def _remove_staticmethod_from_kids(ability_node: uni.Ability) -> None;
    can exit_ability with uni.Ability exit;
    can enter_special_var_ref with uni.SpecialVarRef entry;
    can exit_func_call with uni.FuncCall exit;
    def _convert_hasattr_to_null_ok(nd: uni.FuncCall) -> (uni.AtomTrailer | None);
    def _convert_getattr_to_null_ok(nd: uni.FuncCall) -> (uni.AtomTrailer | None);
    def _funccall_to_null_safe(
        fc: uni.FuncCall, require_valid_identifier: bool
    ) -> (uni.AtomTrailer | None);

    def _replace_child_in_parent(
        parent: uni.UniNode, old: uni.UniNode, new: uni.Expr
    ) -> None;

    def _is_matching_attr_access(
        trailer: uni.AtomTrailer, obj_expr: uni.Expr, attr_name: str
    ) -> bool;

    def _make_null_ok(trailer: uni.AtomTrailer) -> None;
    def _bool_expr_has_matching_access(
        parent: uni.BoolExpr,
        hasattr_node: uni.FuncCall,
        obj_expr: uni.Expr,
        attr_name: str
    ) -> bool;

    def _collect_atom_trailers(
        uni_node: uni.UniNode, results: list[uni.AtomTrailer]
    ) -> None;

    def _expr_to_key(expr: uni.Expr) -> (str | None);
    def _exprs_are_identical(expr1: uni.Expr, expr2: uni.Expr) -> bool;
    def _convert_ternary_to_or(if_else_node: uni.IfElseExpr) -> bool;
    can exit_if_else_expr with uni.IfElseExpr exit;
    can exit_bool_expr with uni.BoolExpr exit;
    def _is_future_annotations_import(stmt: uni.UniNode) -> bool;
    def _fix_impl_signature_mismatch(impl_node: uni.ImplDef) -> None;
    def _reparse_signature(sig: uni.FuncSignature) -> (uni.FuncSignature | None);
    def _impl_owner_archetype(impl_node: uni.ImplDef) -> (uni.Archetype | None);
    def _base_module(annex_path: str) -> (uni.Module | None);
    def _base_decl_archetypes(annex_path: str) -> list[uni.Archetype];
    def _signatures_match(
        decl_sig: uni.FuncSignature, impl_sig: uni.FuncSignature
    ) -> bool;

    def _stmt_body_list(nd: uni.UniNode) -> (Sequence[uni.UniNode] | None);
    def _strip_redundant_semis(nd: uni.Module) -> None;
    def _remove_empty_parens_from_sig(
        target_node: uni.UniNode,
        sig: uni.FuncSignature,
        sig_attr: str,
        quiet: bool = False
    ) -> None;

    def _sink_impls(
        module: uni.Module, body: list[(uni.ElementStmt | uni.String | uni.EmptyToken)]
    ) -> list[(uni.ElementStmt | uni.String | uni.EmptyToken)];

    def _check_annex_placement(module: uni.Module) -> None;
    def _is_sibling_annex(annex: str) -> bool;
    def _in_floated_spec(nd: uni.UniNode) -> bool;
    def _extract_string_literal_value(expr: uni.Expr) -> (str | None);
    def _check_no_print(nd: uni.FuncCall) -> None;
    def _check_unnecessary_pass(body: list[uni.UniNode]) -> None;
    def _check_unnecessary_else_after_return(nd: uni.IfStmt) -> None;
    def _check_nested_if_to_elif(nd: uni.ElseStmt) -> None;
    def _check_return_bool_simplification(nd: uni.IfStmt) -> None;
    def _check_repeated_condition(nd: uni.IfStmt) -> None;
    def _check_identical_branches(nd: uni.IfStmt) -> None;
    def _check_too_many_params(nd: uni.FuncSignature) -> None;
    def _check_is_with_literal(nd: uni.CompareExpr) -> None;
    def _check_filter_compare_tautology(nd: uni.CompareExpr) -> None;
    def _check_mutable_default(nd: uni.ParamVar) -> None;
    def _check_unnecessary_none_return(
        nd: (uni.Ability | uni.LambdaExpr),
        body: (uni.UniNode | Sequence[uni.UniNode] | None),
        sig: (uni.FuncSignature | uni.EventSignature | None),
        name: str
    ) -> None;

    def _body_has_return_stmt(body: list[uni.UniNode]) -> bool;
    can exit_if_stmt with uni.IfStmt exit;
    can enter_else_stmt with uni.ElseStmt entry;
    can exit_compare_expr with uni.CompareExpr exit;
    can exit_func_signature with uni.FuncSignature exit;
    can enter_param_var with uni.ParamVar entry;
    can exit_archetype with uni.Archetype exit;
    can exit_lambda_expr with uni.LambdaExpr exit;
    def _is_usestate_assignment(
        stmt: uni.UniNode
    ) -> (tuple[str, str, uni.Expr | None] | None);

    def _infer_type_from_usestate_value(value: (uni.Expr | None)) -> str;
    def _create_has_from_usestate(
        ref_node: uni.UniNode,
        var_name: str,
        type_str: str,
        init_value: (uni.Expr | None)
    ) -> uni.ArchHas;

    def _convert_usestate_vars(ability_node: uni.Ability) -> None;
    def _strip_usestate_imports(nd: uni.Module) -> None;
    def _strip_wired_imports(nd: uni.Module) -> None;
    def _strip_redundant_imports(nd: uni.Module) -> None;
    def _drop_import_items(nd: uni.Module, doomed: set[int]) -> None;
    def _wired_items(
        stmt: uni.Import,
        spec: WiringSpec,
        provided: dict[tuple[str, str, str, str], WireRec],
        reads: Callable[[], list[ScopeReads]],
        scope: str
    ) -> set[int];

    can exit_expr_stmt with uni.ExprStmt exit;
    can exit_module with uni.Module exit;
    def _strip_noise(nd: uni.Module) -> None;
    def _separate_impls(
        module: uni.Module, body: Sequence[uni.UniNode]
    ) -> list[uni.ImplDef];

    def _collect_inline_abilities(
        body: Sequence[uni.UniNode],
        path: list[uni.Name],
        found: list[tuple[uni.Ability, list[uni.Name]]]
    ) -> None;

    def _can_separate(ab: uni.Ability) -> bool;
    def _impl_target_text(ab: uni.Ability, path: list[uni.Name]) -> (str | None);
    def _impl_header(
        ab: uni.Ability, path: list[uni.Name], line: int
    ) -> (uni.ImplDef | None);

    def _move_body_to_impl(ab: uni.Ability, impl_node: uni.ImplDef) -> None;
    def _drop_impl_return(impl_node: uni.ImplDef) -> None;
    def _strip_docstrings(start: uni.UniNode) -> None;
    def _collect_doc_nodes(start: uni.UniNode) -> list[tuple[uni.UniNode, uni.String]];
    def _strip_string_stmts(start: uni.UniNode) -> None;
    def _is_string_stmt(stmt: uni.UniNode) -> bool;
    def _check_stale_has_read(ability_node: uni.Ability) -> None;
    def _collect_reactive_has_names(ability_node: uni.Ability) -> set[str];
    def _make_name_node(ref_node: uni.UniNode, value: str) -> uni.Name;
    def _detect_map_lambda_jsx(
        nd: uni.FuncCall
    ) -> (tuple[str, uni.JsxElement, uni.Expr] | None);

    def _extract_filter_cond(
        collection: uni.Expr
    ) -> (tuple[uni.Expr, uni.Expr] | None);

    def _convert_map_to_comprehension(nd: uni.FuncCall) -> bool;
    def _convert_properties(container: uni.Archetype) -> None;
    def _property_role_of_ability(ab: uni.Ability) -> str;
    def _make_accessor_from_ability(src: uni.Ability, kind: str) -> uni.Ability;
    def _build_property_has(
        ref_node: uni.UniNode,
        prop_name: str,
        type_expr: uni.Expr,
        accessors: list[uni.Ability]
    ) -> uni.ArchHas;

    def _property_impl_roles(
        arch: uni.Archetype, prop_name: str
    ) -> dict[str, list[uni.Ability]];

    def _impl_property_kind(nd: uni.ImplDef) -> str;
    def _convert_property_impl(nd: uni.ImplDef) -> None;
}

walker JacLintCheckPass(JacAutoLintPass) {
    static has contract: PassContract = PassContract();
    has report_only: bool = True;
}
