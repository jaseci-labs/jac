"""Tests for MTIR (Meaning Typed IR) integration with byLLM.

These tests verify byLLM-specific MTIR functionality:
1. Schema generation data structures work correctly
2. Tool schema generation with MTIR info
3. MTIR caching works correctly
4. Python library fallback mode works when MTIR is unavailable
5. Compiled MTIR reaches a by-llm call site with its lists intact

Note: MTIR extraction from compiled code is tested in:
  jac/tests/compiler/passes/test_mtir_gen_pass.py
"""

import json;
import sys;
import tempfile;
import from jaclang.runtime.object_interop { fields }
import from pathlib { Path }

import from jaclang { JacRuntime }
import from jaclang.runtime.semantic {
    ClassInfo,
    EnumInfo,
    FieldInfo,
    FunctionInfo,
    MethodInfo,
    ParamInfo,
    TypeForm,
    mk_dict,
    mk_form,
    mk_list,
    type_to_str,
}
import from jaclang.compiler.driver.program { JacProgram }
import from jaclang.byllm.lib { MockLLM }
import from support {
    call,
    finish,
    fixture_path,
    load_fixture,
    need_outside_jaclang,
    sent_messages
}

# =============================================================================
# Schema Generation Data Structure Tests
# =============================================================================
test "field semstrings in schema" {
    field_info = FieldInfo(
        name="username", semstr="Unique username for login.", type_info="str",
    );
    class_info = ClassInfo(
        name="User",
        semstr="A registered user in the system.",
        fields=[field_info],
        base_classes=[],
        methods=[],
    );

    assert class_info.name == "User";
    assert class_info.semstr == "A registered user in the system.";
    assert len(class_info.fields) == 1;
    assert class_info.fields[0].name == "username";
    assert class_info.fields[0].semstr == "Unique username for login.";
}

test "param info structure" {
    param_info = ParamInfo(
        name="criteria",
        semstr="Description of the type of person to generate.",
        type_info="str",
    );

    assert param_info.name == "criteria";
    assert param_info.semstr == "Description of the type of person to generate.";
    assert param_info.type_info == "str";
}

test "function info for tool schema" {
    params = [
        ParamInfo(name="birth_year", semstr="Year of birth.", type_info="int"),
        ParamInfo(
            name="current_year",
            semstr="Current year for calculation.",
            type_info="int",
        ),

    ];
    func_info = FunctionInfo(
        name="calculate_age",
        semstr="Calculate age from birth year.",
        params=params,
        return_type="int",
    );

    assert func_info.name == "calculate_age";
    assert func_info.semstr == "Calculate age from birth year.";
    assert func_info.params is not None;
    assert len(func_info.params) == 2;
    assert func_info.params[0].name == "birth_year";
    assert func_info.params[0].semstr == "Year of birth.";
}

test "nested class info" {
    person_class = ClassInfo(
        name="Person",
        semstr="A person entity.",
        fields=[
            FieldInfo(name="name", semstr="Full name.", type_info="str"),
            FieldInfo(name="age", semstr="Age in years.", type_info="int"),

        ],
        base_classes=[],
        methods=[],
    );

    user_class = ClassInfo(
        name="User",
        semstr="A user with address.",
        fields=[
            FieldInfo(name="username", semstr="Login name.", type_info="str"),
            FieldInfo(name="friend", semstr="A friend.", type_info=person_class),

        ],
        base_classes=[],
        methods=[],
    );

    assert user_class.fields[1].type_info == person_class;
    assert isinstance(user_class.fields[1].type_info, ClassInfo);
    assert user_class.fields[1].type_info.name == "Person";
}

test "generic type encoding" {
    list_type = mk_list("Person");
    assert isinstance(list_type, TypeForm);
    assert (list_type.head, list_type.args) == ("list", ["Person"]);

    dict_type = mk_dict("str", "int");
    assert (dict_type.head, dict_type.args) == ("dict", ["str", "int"]);

    person_info = ClassInfo(
        name="Person", semstr="A person.", fields=[], base_classes=[], methods=[]
    );
    nested_list = mk_list(person_info);
    assert nested_list.head == "list";
    assert nested_list.args[0] is person_info;

    pair = mk_form("tuple", ["int", mk_dict("str", person_info)]);
    assert type_to_str(pair) == "tuple[int,dict[str,Person]]";
    assert type_to_str(mk_form("union", ["int", None])) == "int|None";
}

# =============================================================================
# Tool Schema Tests
# =============================================================================
test "tool extraction from compiled code" {
    prog = JacProgram();
    prog.compile(fixture_path("tool_function.jac"));
    assert not prog.errors_had;

    mtir_map = prog.mtir_map;

    func_with_tools: FunctionInfo | None = None;
    for (scope, info) in mtir_map.items() {
        if (
            isinstance(info, FunctionInfo)
            and info.tools
            and "tool_function" in scope
            and info.name == "get_person_details"
        ) {
            func_with_tools = info;
            break;
        }
    }

    assert func_with_tools is not None , "Should find get_person_details with tools";
    assert func_with_tools.tools is not None;
    assert len(func_with_tools.tools) == 2;

    tool_names = [t.name for t in func_with_tools.tools];
    assert "calculate_age" in tool_names;
    assert "format_name" in tool_names;

    for tool in func_with_tools.tools {
        assert isinstance(tool, FunctionInfo);
        assert tool.semstr is not None;
    }
}

test "method tool in class" {
    prog = JacProgram();
    prog.compile(fixture_path("tool_method.jac"));
    assert not prog.errors_had;

    mtir_map = prog.mtir_map;

    method_scope: str | None = None;
    for scope in mtir_map {
        if "eval_expression" in scope and "tool_method" in scope {
            method_scope = scope;
            break;
        }
    }

    assert method_scope is not None , "Should find eval_expression method";
    method_info = mtir_map[method_scope];
    assert isinstance(method_info, MethodInfo);

    assert method_info.tools is not None;
    tool_names = [t.name for t in method_info.tools];
    assert "add" in tool_names , f"Expected 'add' in tools, got: {tool_names}";
    assert "multiply" in tool_names , f"Expected 'multiply' in tools, got: {tool_names}";
}

# =============================================================================
# Python Library Fallback Tests
# =============================================================================
test "mtruntime without mtir info" {
    import from jaclang.byllm.mtir { MTIR }

    def sample_func(x: int, y: str) -> str {
        return f"{y}: {x}";
    }

    mtir = MTIR(
        caller=sample_func, args={0: 42, 1: "test"}, call_params={}, ir_info=None,
    );

    runtime = mtir.runtime;
    assert runtime is not None;
    assert runtime.mtir is mtir;
    assert mtir.caller == sample_func;
}

test "python lib mode fixture" {
    import from fixtures { python_lib_mode }
    assert hasattr(python_lib_mode, "Person");
    assert hasattr(python_lib_mode, "get_person_info");
    assert hasattr(python_lib_mode, "llm");

    person_fields = {f.name for f in fields(python_lib_mode.Person)};
    assert "name" in person_fields;
    assert "birth_year" in person_fields;
    assert "description" in person_fields;
}

# =============================================================================
# MTIR Caching Tests
# =============================================================================
test "jir cache path for source" {
    import from jaclang.compiler.driver.jir { get_module_cache_path }

    cache_path = get_module_cache_path("/path/to/test.jac");
    assert cache_path is not None;
    assert str(cache_path).endswith(".jir");
}

test "jir cache has sec mtir constant" {
    import from jaclang.compiler.driver.jir { SEC_MTIR, SEC_BYTECODE, SECTIONS_MAGIC }

    assert SEC_MTIR == 0x03;
    assert SEC_BYTECODE == 0x02;
    assert len(SECTIONS_MAGIC) == 4;
}

test "mtir roundtrip via jir cache" {
    import pickle;
    import shutil;
    import from jaclang.compiler.driver.jir {
        get_module_cache_path,
        write_sections,
        read_sections,
        SECTIONS_MAGIC,
        HEADER_SIZE,
        SEC_MTIR
    }

    tmp_path = Path(tempfile.mkdtemp());
    test_file = tmp_path / "test.jac";
    test_file.write_text("glob x = 1;\n");

    test_mtir_map: dict[str, any] = {
        "test.func1": FunctionInfo(
            name="func1",
            semstr="Test function one.",
            params=[ParamInfo(name="x", semstr="Input x.", type_info="int")],
            return_type="str",
        ),

    };

    # Write a minimal JIR with SEC_MTIR section
    mtir_bytes = pickle.dumps(test_mtir_map);
    secs: dict[int, bytes] = {SEC_MTIR: mtir_bytes};
    section_blob = write_sections(secs);

    # Read back the sections from the blob (skip the SECTIONS_MAGIC header)
    magic: any = SECTIONS_MAGIC;
    start = len(magic);
    recovered = read_sections(section_blob, start);

    assert SEC_MTIR in recovered , "SEC_MTIR should be present";
    retrieved = pickle.loads(recovered[SEC_MTIR]);
    assert "test.func1" in retrieved;
    assert retrieved["test.func1"].name == "func1";
    assert retrieved["test.func1"].semstr == "Test function one.";

    shutil.rmtree(str(tmp_path), ignore_errors=True);
}

# =============================================================================
# Fixture Compilation Test
# =============================================================================
test "basic fixture compiles" {
    prog = JacProgram();
    prog.compile(fixture_path("basic_compile.jac"));
    assert not prog.errors_had , f"Compilation errors: {prog.errors_had}";

    mtir_map = prog.mtir_map;
    assert len(mtir_map) > 0 , "MTIR map should have entries";

    found_generate_person = False;
    for scope in mtir_map {
        if "basic_compile" in scope and "generate_person" in scope {
            found_generate_person = True;
            break;
        }
    }

    assert found_generate_person , "Should have generate_person function in MTIR";
}

# =============================================================================
# Scope Name Consistency Tests
# =============================================================================
test "scope name with trailing a" {
    prog = JacProgram();
    fixture = fixture_path("test_schema.jac");
    prog.compile(fixture);
    assert not prog.errors_had , f"Compilation errors: {prog.errors_had}";

    mtir_map = prog.mtir_map;

    scopes_with_generate_data = [
        scope
        for scope in mtir_map
        if "generate_data" in scope
    ];

    assert len(scopes_with_generate_data) > 0 , f"Should find generate_data in MTIR map. Available scopes: {list(
        mtir_map.keys()
    )}";

    matching_scope: str | None = None;
    for scope in scopes_with_generate_data {
        if "test_schema.generate_data" in scope {
            matching_scope = scope;
            break;
        }
    }

    assert matching_scope is not None , f"Expected scope containing 'test_schema.generate_data', but found: {scopes_with_generate_data}. This indicates the module name may have been truncated.";

    assert isinstance(mtir_map[matching_scope], FunctionInfo);
}

test "scope name with trailing c" {
    prog = JacProgram();
    fixture = fixture_path("basic.jac");
    prog.compile(fixture);
    assert not prog.errors_had , f"Compilation errors: {prog.errors_had}";

    mtir_map = prog.mtir_map;

    scopes_with_get_basic = [
        scope
        for scope in mtir_map
        if "get_basic" in scope
    ];

    assert len(scopes_with_get_basic) > 0 , f"Should find get_basic in MTIR map. Available scopes: {list(
        mtir_map.keys()
    )}";

    matching_scope: str | None = None;
    for scope in scopes_with_get_basic {
        if "basic.get_basic" in scope {
            matching_scope = scope;
            break;
        }
    }

    assert matching_scope is not None , f"Expected scope containing 'basic.get_basic', but found: {scopes_with_get_basic}. Module name ending in 'c' may have been truncated.";
}

test "scope name with trailing j" {
    prog = JacProgram();
    fixture = fixture_path("proj.jac");
    prog.compile(fixture);
    assert not prog.errors_had , f"Compilation errors: {prog.errors_had}";

    mtir_map = prog.mtir_map;

    scopes_with_create_proj = [
        scope
        for scope in mtir_map
        if "create_proj" in scope
    ];

    assert len(scopes_with_create_proj) > 0 , f"Should find create_proj in MTIR map. Available scopes: {list(
        mtir_map.keys()
    )}";

    matching_scope: str | None = None;
    for scope in scopes_with_create_proj {
        if "proj.create_proj" in scope {
            matching_scope = scope;
            break;
        }
    }

    assert matching_scope is not None , f"Expected scope containing 'proj.create_proj', but found: {scopes_with_create_proj}. Module name ending in 'j' may have been truncated.";
}

test "all stored scopes are retrievable" {
    fixtures = ["test_schema.jac", "basic.jac", "proj.jac"];
    expected_functions = ["generate_data", "get_basic", "create_proj"];
    expected_modules = ["test_schema", "basic", "proj"];

    for (fixture_name, func_name, module_name) in zip(
        fixtures, expected_functions, expected_modules, strict=True
    ) {
        prog = JacProgram();
        prog.compile(fixture_path(fixture_name));
        assert not prog.errors_had , f"Compilation errors for {fixture_name}: {prog.errors_had}";

        mtir_map = prog.mtir_map;

        expected_scope_pattern = f"{module_name}.{func_name}";

        matching_scopes = [
            scope
            for scope in mtir_map
            if expected_scope_pattern in scope
        ];

        assert len(matching_scopes) > 0 , f"Failed to find scope matching '{expected_scope_pattern}' in MTIR map for {fixture_name}. Available scopes: {list(
            mtir_map.keys()
        )}. This indicates module name '{module_name}' was not correctly preserved.";

        scope = matching_scopes[0];
        mtir_info = mtir_map[scope];
        assert mtir_info is not None;
        assert isinstance(mtir_info, FunctionInfo);
        assert mtir_info.name == func_name;
    }
}

test "scope name generation algorithm" {
    test_cases = [
        ("test_schema.jac", "generate_data", "test_schema.generate_data"),
        ("basic.jac", "get_basic", "basic.get_basic"),
        ("proj.jac", "create_proj", "proj.create_proj"),
        ("data.jac", "process_data", "data.process_data"),
        ("calc.jac", "calculate", "calc.calculate"),
        ("subj.jac", "analyze", "subj.analyze"),

    ];

    for (module_file, func_name, expected_scope) in test_cases {
        module_name = module_file.removesuffix(".jac");

        scope = f"{module_name}.{func_name}";

        assert scope == expected_scope , f"Scope name mismatch for {module_file}:{func_name}. Expected: {expected_scope}, Got: {scope}";

        assert not module_name.endswith(".") , f"Module name '{module_name}' appears to be corrupted (ends with period)";

        if module_file.endswith("a.jac") {
            assert module_name.endswith("a") , f"Module name '{module_name}' lost trailing 'a'";
        } elif module_file.endswith("c.jac") {
            assert module_name.endswith("c") , f"Module name '{module_name}' lost trailing 'c'";
        } elif module_file.endswith("j.jac") {
            assert module_name.endswith("j") , f"Module name '{module_name}' lost trailing 'j'";
        }
    }
}

test "imported function scope resolution" {
    need_outside_jaclang(fixture_path("importer_main.jac"));
    importer = load_fixture("importer_main");

    assert JacRuntime.program is not None;
    mtir_map = JacRuntime.program.mtir_map;
    scopes = [
        scope
        for scope in mtir_map
        if "get_imported_data" in scope
    ];
    assert scopes , (
        f"get_imported_data has no MTIR entry. Scopes: {list(mtir_map.keys())}"
    );
    assert any("importable_schema" in scope for scope in scopes) , (
        f"the scope must keep the whole module name 'importable_schema' (ending in 'a'), "
        f"not a truncated one; got {scopes}"
    );
    # The call site finds the entry the compiler registered, through the importer.
    found = JacRuntime.fetch_mtir(importer.get_imported_data);
    assert found is not None and any(found is mtir_map[s] for s in scopes) , (
        f"fetch_mtir missed the registered entry; scopes: {scopes}"
    );
}

# =============================================================================
# Enum Extraction Tests
# =============================================================================
test "enum info structure" {
    members = [
        FieldInfo(name="RED", semstr="Red color.", type_info="int"),
        FieldInfo(name="GREEN", semstr="Green color.", type_info="int"),
        FieldInfo(name="BLUE", semstr="Blue color.", type_info="int"),

    ];
    enum_info = EnumInfo(
        name="Color", semstr="RGB color enumeration.", members=members,
    );

    assert enum_info.name == "Color";
    assert enum_info.semstr == "RGB color enumeration.";
    assert len(enum_info.members) == 3;
    assert enum_info.members[0].name == "RED";
    assert enum_info.members[0].type_info == "int";
    assert enum_info.members[0].semstr == "Red color.";
}

test "enum with int values extraction" {
    prog = JacProgram();
    prog.compile(fixture_path("enum_with_semstr.jac"));
    assert not prog.errors_had , f"Compilation errors: {prog.errors_had}";

    mtir_map = prog.mtir_map;

    func_scope: str | None = None;
    for scope in mtir_map {
        if "get_person_info" in scope and "enum_with_semstr" in scope {
            func_scope = scope;
            break;
        }
    }

    assert func_scope is not None , "Should find get_person_info function";
    func_info = mtir_map[func_scope];
    assert isinstance(func_info, FunctionInfo);

    assert isinstance(func_info.return_type, ClassInfo);
    person_class = func_info.return_type;

    personality_field: FieldInfo | None = None;
    for field in person_class.fields {
        if field.name == "personality" {
            personality_field = field;
            break;
        }
    }

    assert personality_field is not None , "Person should have personality field";

    assert isinstance(personality_field.type_info, EnumInfo) , f"Expected EnumInfo, got {type(
        personality_field.type_info
    )}";

    personality_enum = personality_field.type_info;
    assert personality_enum.name == "Personality";
    assert len(personality_enum.members) == 3;

    member_names = [m.name for m in personality_enum.members];
    assert "INTROVERT" in member_names;
    assert "EXTROVERT" in member_names;
    assert "AMBIVERT" in member_names;

    for member in personality_enum.members {
        assert member.type_info == "int" , f"Member {member.name} should have int type, got {member.type_info}";
    }
}

test "enum with string values extraction" {
    prog = JacProgram();
    prog.compile(fixture_path("enum_with_semstr.jac"));
    assert not prog.errors_had , f"Compilation errors: {prog.errors_had}";

    mtir_map = prog.mtir_map;

    func_scope: str | None = None;
    for scope in mtir_map {
        if "get_person_info" in scope and "enum_with_semstr" in scope {
            func_scope = scope;
            break;
        }
    }

    assert func_scope is not None;
    func_info = mtir_map[func_scope];
    assert isinstance(func_info, FunctionInfo);
    assert isinstance(func_info.return_type, ClassInfo);

    person_class = func_info.return_type;

    status_field: FieldInfo | None = None;
    for field in person_class.fields {
        if field.name == "status" {
            status_field = field;
            break;
        }
    }

    assert status_field is not None , "Person should have status field";
    assert isinstance(status_field.type_info, EnumInfo);

    status_enum = status_field.type_info;
    assert status_enum.name == "Status";
    assert len(status_enum.members) == 3;

    member_names = [m.name for m in status_enum.members];
    assert "PENDING" in member_names;
    assert "ACTIVE" in member_names;
    assert "COMPLETED" in member_names;

    for member in status_enum.members {
        assert member.type_info == "str" , f"Member {member.name} should have str type, got {member.type_info}";
    }
}

test "enum without values extraction" {
    prog = JacProgram();
    prog.compile(fixture_path("enum_no_value.jac"));
    assert not prog.errors_had , f"Compilation errors: {prog.errors_had}";

    mtir_map = prog.mtir_map;

    func_scope: str | None = None;
    for scope in mtir_map {
        if "yes_or_no" in scope and "enum_no_value" in scope {
            func_scope = scope;
            break;
        }
    }

    assert func_scope is not None , "Should find yes_or_no function";
    func_info = mtir_map[func_scope];
    assert isinstance(func_info, FunctionInfo);

    assert isinstance(func_info.return_type, EnumInfo) , f"Expected EnumInfo, got {type(
        func_info.return_type
    )}";

    tell_enum = func_info.return_type;
    assert tell_enum.name == "Tell";
    assert len(tell_enum.members) == 2;

    member_names = [m.name for m in tell_enum.members];
    assert "YES" in member_names;
    assert "NO" in member_names;

    for member in tell_enum.members {
        assert member.type_info is None , f"Member {member.name} without value should have None type, got {member.type_info}";
    }
}

test "enum semstrings are extracted" {
    prog = JacProgram();
    prog.compile(fixture_path("enum_with_semstr.jac"));
    assert not prog.errors_had , f"Compilation errors: {prog.errors_had}";

    mtir_map = prog.mtir_map;

    func_scope = None;
    for scope in mtir_map {
        if "get_person_info" in scope and "enum_with_semstr" in scope {
            func_scope = scope;
            break;
        }
    }

    assert func_scope is not None;
    func_info = mtir_map[func_scope];
    assert isinstance(func_info, FunctionInfo);
    assert isinstance(func_info.return_type, ClassInfo);

    person_class = func_info.return_type;

    personality_field = next(
        (
            f
            for f in person_class.fields
            if f.name == "personality"
        ),
        None
    );
    assert personality_field is not None;
    _pf: FieldInfo = personality_field;
    assert isinstance(_pf.type_info, EnumInfo);

    personality_enum: EnumInfo = _pf.type_info;

    introvert: FieldInfo | None = next(
        (
            m
            for m in personality_enum.members
            if m.name == "INTROVERT"
        ),
        None
    );
    assert introvert is not None;
    assert introvert.semstr is not None;
    assert (
        "reserved" in introvert.semstr.lower()
        or "reflective" in introvert.semstr.lower()
    );

    extrovert: FieldInfo | None = next(
        (
            m
            for m in personality_enum.members
            if m.name == "EXTROVERT"
        ),
        None
    );
    assert extrovert is not None;
    assert extrovert.semstr is not None;
    assert (
        "outgoing" in extrovert.semstr.lower()
        or "interaction" in extrovert.semstr.lower()
    );
}

test "enum in schema generation" {
    import jaclang.byllm.schema as schema;

    person_schema = schema.type_to_schema(
        load_fixture("enum_with_semstr").Person, info=None
    );

    assert "json_schema" in person_schema;
    assert "schema" in person_schema["json_schema"];
    inner_schema = person_schema["json_schema"]["schema"];

    assert "properties" in inner_schema;
    assert "personality" in inner_schema["properties"];

    personality_schema = inner_schema["properties"]["personality"];

    assert "type" in personality_schema;
    assert personality_schema["type"] == "integer";

    assert "description" in personality_schema;
    desc = personality_schema["description"];
    assert "INTROVERT" in desc or "EXTROVERT" in desc or "AMBIVERT" in desc;
    assert "[1, 2, 3]" in desc or "1" in desc;

    assert "status" in inner_schema["properties"];
    status_schema = inner_schema["properties"]["status"];
    assert status_schema["type"] == "string";
    assert "PENDING" in status_schema["description"];
}

# =============================================================================
# Scope Resolution Consistency Tests (Runtime vs Compile-time)
# =============================================================================
test "same function name different files resolve distinctly" {
    need_outside_jaclang(fixture_path("scope_main.jac"));
    load_fixture("scope_main");

    assert JacRuntime.program is not None;
    mtir_map = JacRuntime.program.mtir_map;

    process_data_scopes = [
        scope
        for scope in mtir_map
        if "process_data" in scope
    ];

    assert len(process_data_scopes) >= 2 , f"Expected at least 2 process_data scopes (one per module), found: {process_data_scopes}";

    alpha_scope = [
        s
        for s in process_data_scopes
        if "module_alpha" in s
    ];
    beta_scope = [
        s
        for s in process_data_scopes
        if "module_beta" in s
    ];

    assert len(alpha_scope) == 1 , f"Expected exactly one module_alpha.process_data scope, found: {alpha_scope}";
    assert len(beta_scope) == 1 , f"Expected exactly one module_beta.process_data scope, found: {beta_scope}";

    assert alpha_scope[0] != beta_scope[0] , "Alpha and beta scopes should be different";

    alpha_info = mtir_map[alpha_scope[0]];
    beta_info = mtir_map[beta_scope[0]];

    assert isinstance(alpha_info, FunctionInfo);
    assert isinstance(beta_info, FunctionInfo);
    assert isinstance(alpha_info.return_type, ClassInfo);
    assert isinstance(beta_info.return_type, ClassInfo);
    _alpha_rt: ClassInfo = alpha_info.return_type;
    _beta_rt: ClassInfo = beta_info.return_type;
    assert _alpha_rt.name == "AlphaResult";
    assert _beta_rt.name == "BetaResult";
}

test "submodule MTIR keyed by import fullname" {
    need_outside_jaclang(fixture_path("scope_main.jac"));
    # Force re-execution so our exec_module rename fires against the fresh program.
    for name in [
        "scope_main",
        "scope_dir.module_alpha",
        "scope_dir.module_beta",
        "scope_dir"
    ] {
        sys.modules.pop(name, None);
    }

    main = load_fixture("scope_main");

    assert JacRuntime.program is not None;
    mtir_map = JacRuntime.program.mtir_map;

    assert "scope_dir.module_alpha.process_data" in mtir_map , f"Expected fullname-keyed MTIR entry for module_alpha. Keys: {list(
        mtir_map.keys()
    )}";
    assert "scope_dir.module_beta.process_data" in mtir_map , f"Expected fullname-keyed MTIR entry for module_beta. Keys: {list(
        mtir_map.keys()
    )}";
    # The call sites look up the same keys at runtime, through the aliases.
    for (alias, key) in [
        ("alpha_process", "scope_dir.module_alpha.process_data"),
        ("beta_process", "scope_dir.module_beta.process_data")
    ] {
        assert JacRuntime.fetch_mtir(getattr(main, alias)) is mtir_map[key] , (
            f"JacRuntime.fetch_mtir({alias}) did not return the entry at {key}"
        );
    }
    # `jac test` resets runtime state before each test case but keeps loaded
    # modules; their by-llm calls must still find the same semantics.
    import from jaclang.testing.test_runner { _fresh_jac_state }
    _fresh_jac_state(clear_modules=False);
    for (alias, key) in [
        ("alpha_process", "scope_dir.module_alpha.process_data"),
        ("beta_process", "scope_dir.module_beta.process_data")
    ] {
        assert JacRuntime.fetch_mtir(getattr(main, alias)) is mtir_map[key] , (
            f"MTIR for {alias} was lost across the per-test reset"
        );
    }
}

test "compiled MTIR keeps the params, tools and fields a call site needs" {
    need_outside_jaclang(fixture_path("call_site_lists.jac"));
    mod = load_fixture("call_site_lists");
    describe = JacRuntime.fetch_mtir(mod.describe);
    assert isinstance(describe, FunctionInfo);
    assert [p.name for p in describe.params] == ["text", "limit"];
    assert describe.params[0].semstr == "Text to describe.";
    assert [t.name for t in describe.tools] == ["lookup"];
    make_person = JacRuntime.fetch_mtir(mod.make_person);
    assert isinstance(make_person, FunctionInfo);
    person = make_person.return_type;
    assert isinstance(person, ClassInfo);
    assert [f.name for f in person.fields] == ["name", "age"];
    assert mod.describe("an engineer", 3) == "Ada";
}

"""The schema a request described a call's answer with: finish_tool's final_output
when the call has tools, the unwrapped typed-output schema when it has none."""
def _answer_schema(params: dict[str, any]) -> dict[str, any] {
    if params.get("tools") {
        finish_tools = [
            t["function"]
            for t in params["tools"]
            if t["function"]["name"] == "finish_tool"
        ];
        assert len(finish_tools) == 1 , f"expected one finish_tool, got {finish_tools}";
        return dict(finish_tools[0]["parameters"]["properties"]["final_output"]);
    }
    schema = params["response_format"]["json_schema"]["schema"];
    return dict(schema["properties"].get("schema_object_wrapper", schema));
}

test "a tool-using call answers through a finish_tool that carries the type's sems" {
    need_outside_jaclang(fixture_path("finish_tool_sems.jac"));
    mod = load_fixture("finish_tool_sems");
    slug = {"text": "a-b", "tags": ["x"], "channel": {"name": "c"}};
    rows = [
        (
            "obj",
            mod.make_slug,
            mod.make_slug_direct,
            slug,
            mod.Slug(text="a-b", tags=["x"], channel=mod.Channel(name="c")),
            [
                "A URL slug for one video, never a placeholder.",
                "Lowercase words joined by hyphens.",
                "Topic tags taken from the title.",
                "The channel's display name."
            ]
        ),
        (
            "list",
            mod.make_slugs,
            mod.make_slugs_direct,
            [slug],
            [mod.Slug(text="a-b", tags=["x"], channel=mod.Channel(name="c"))],
            ["Lowercase words joined by hyphens.", "The channel's display name."]
        ),
        (
            "enum",
            mod.read_mood,
            mod.read_mood_direct,
            "happy",
            mod.Mood.HAPPY,
            [
                "How the speaker feels.",
                "HAPPY: Upbeat, laughing or celebrating.",
                "SAD: Grieving, lonely or let down."
            ]
        )
    ];
    for (label, with_tools, without_tools, answer, expected, sems) in rows {
        llm = MockLLM(
            model_name="mockllm",
            outputs=[call("lookup", {"query": "q"}), finish(answer), answer]
        );
        mod.finish_llm = llm;
        got = with_tools("x");
        assert repr(got) == repr(expected) , f"{label}: answer through finish_tool: {got!r}";
        direct = without_tools("x");
        assert repr(direct) == repr(expected) , f"{label}: typed answer: {direct!r}";
        assert llm.exhausted() , f"{label}: unused replies";
        last = sent_messages(llm, 1)[-1];
        assert last["role"] == "tool" and last["content"] == "found q" , (
            f"{label}: lookup did not run before the answer, got {last}"
        );

        offered = _answer_schema(llm.seen[0]);
        answered = _answer_schema(llm.seen[1]);
        typed = _answer_schema(llm.seen[2]);
        assert offered == answered , f"{label}: finish_tool changed between turns";
        text = json.dumps(answered);
        for want in sems {
            assert want in text , f"{label}: {want!r} never reached the model: {text}";
        }
        assert answered.get("description")
            == (typed.get("description") or "The final output of the tool calls.") , f"{label}: final_output description {answered.get(
            'description'
        )!r}";
        for schema in (answered, typed) {
            schema.pop("title", None);
            schema.pop("description", None);
        }
        assert answered == typed , (
            f"{label}: final_output differs from the typed-output schema\n"
            f"{answered}\n{typed}"
        );
    }
}

test "runtime scope resolution matches compile time" {
    prog = JacProgram();
    fixture = fixture_path("basic_compile.jac");
    prog.compile(fixture);
    assert not prog.errors_had , f"Compilation errors: {prog.errors_had}";

    mtir_map = prog.mtir_map;

    expected_stem = Path(fixture).stem;

    matching_scopes = [
        scope
        for scope in mtir_map
        if scope.startswith(f"{expected_stem}.")
    ];

    assert len(matching_scopes) > 0 , f"Should find scopes starting with '{expected_stem}.'. Available scopes: {list(
        mtir_map.keys()
    )}";

    runtime_stem = expected_stem;

    for scope in matching_scopes {
        module_part = scope.split(".")[0];
        assert module_part == runtime_stem , f"Scope '{scope}' module part '{module_part}' doesn't match expected runtime stem '{runtime_stem}'";
    }
}

test "scope portable across paths" {
    prog = JacProgram();
    fixture = fixture_path("basic_compile.jac");
    prog.compile(fixture);
    assert not prog.errors_had;

    mtir_map = prog.mtir_map;

    for scope in mtir_map {
        assert not scope.startswith("/") , f"Scope '{scope}' should not start with absolute path";
        assert ":\\" not in scope and ":/" not in scope , f"Scope '{scope}' should not contain Windows drive letters";
        module_part = scope.split(".")[0];
        assert "/" not in module_part and "\\" not in module_part , f"Module part '{module_part}' should not contain path separators";
    }
}


# =============================================================================
# Use-site scoped `sem`
# =============================================================================
# The runner gives every test a fresh program but keeps imported modules, so a
# fixture's MTIR is only visible to the test that first imports it: these checks
# share one test.
test "use-site sems reach the model" {
    import asyncio;
    need_outside_jaclang(fixture_path("sem_scope_calls.jac"));
    fx = load_fixture("sem_scope_calls");
    p = fx.Patient(name="Ada", age=36);
    child = fx.Patient(name="Bo", age=7);
    fx.mock.outputs = [
        "er",
        "desk",
        "kw",
        "async-er",
        p,
        child,
        "fine",
        "filed",
        "flagged",
        "hi"
    ];

    # Each call site sends the sems lexically in scope where it calls.
    assert fx.triage_at_er(p) == "er";
    assert fx.triage_at_desk(p) == "desk";
    (er_prompt, desk_prompt) = (fx.mock.seen_prompts[0], fx.mock.seen_prompts[1]);
    assert "Triage an emergency arrival" in er_prompt , er_prompt;
    assert "Paramedic handover note" in er_prompt , er_prompt;
    assert "Free-form intake note" not in er_prompt , er_prompt;
    assert "Triage the visitor" in desk_prompt , desk_prompt;
    assert "Free-form intake note" in desk_prompt , desk_prompt;
    assert "Paramedic" not in desk_prompt , desk_prompt;
    # An object input carries its class and field sems.
    assert "Someone visiting the clinic" in desk_prompt , desk_prompt;
    assert "age: Age in whole years" in desk_prompt , desk_prompt;

    # Keyword arguments carry their own parameter's sem, whatever their order.
    assert fx.triage(note="walk-in", who=p) == "kw";
    kw_prompt = fx.mock.seen_prompts[2];
    assert "('walk-in', 'Free-form intake note')" in kw_prompt , kw_prompt;

    # An async call keeps its call-site sems across the await.
    assert asyncio.run(fx.atriage_at_er(p)) == "async-er";
    assert "Async paramedic note" in fx.mock.seen_prompts[3] , fx.mock.seen_prompts[3];

    # An object schema describes the class and its fields with MTIR sems.
    fx.admit("Ada");
    fx.admit_child("Bo");
    formats = fx.mock.sent("response_format");
    (adult_fmt, child_fmt) = (str(formats[4]), str(formats[5]));
    assert "Someone visiting the clinic" in adult_fmt , adult_fmt;
    assert "Age in whole years" in adult_fmt , adult_fmt;
    assert "A child visiting the paediatric ward" in child_fmt , child_fmt;

    # A tool schema takes its descriptions from MTIR, use-site sems included.
    fx.review(p);
    fx.review_at_records(p);
    (desk_tools, records_tools) = (
        str(fx.mock.sent("tools")[6]),
        str(fx.mock.sent("tools")[7])
    );
    assert "Fetch a patient's chart" in desk_tools , desk_tools;
    assert "Hospital chart number" in desk_tools , desk_tools;
    assert "Records-office filing code" in records_tools , records_tools;
    assert "Hospital chart number" not in records_tools , records_tools;

    # A use-site field sem reaches the prompt; a sem in a sibling block does not apply.
    assert fx.triage_flagged(p, True) == "flagged";
    flagged_prompt = fx.mock.seen_prompts[8];
    assert "name: Legal full name, as on the chart" in flagged_prompt , flagged_prompt;
    assert "Triage a flagged arrival" not in flagged_prompt , flagged_prompt;

    # A method call through a typed receiver gets its call-site sems.
    assert fx.greet_at_er(fx.Desk(), p) == "hi";
    assert "Arrival brought in by ambulance" in fx.mock.seen_prompts[9];
}
