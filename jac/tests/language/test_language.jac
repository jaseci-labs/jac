"""Language integration tests – migrated from tests/language/test_language.py.

These tests run Jac fixture programs and verify their stdout output matches
expected values. Each test mirrors a specific test function from the original
Python test suite.
"""

import io;
import sys;
import os;
import json;
import traceback;
import from pathlib { Path }
import from tests.support { JAC_ROOT }
import jaclang;
import from jaclang.runtime.runtime { JacRuntime }
import from jaclang.testing.test_runner { _fresh_jac_state }

glob FIXTURES = os.path.join(JAC_ROOT, "tests", "language", "fixtures"),
     EXAMPLES = os.path.join(JAC_ROOT, "examples"),
     COMPILER_FIXTURES = os.path.join(JAC_ROOT, "tests", "compiler", "fixtures");

"""Import a .jac file as __main__ and return its captured stdout."""
def run_jac(filepath: str) -> str {
    old_stdout = sys.stdout;
    buf = io.StringIO();
    sys.stdout = buf;
    try {
        base = str(Path(filepath).parent);
        name = Path(filepath).stem;
        JacRuntime.jac_import(target=name, base_path=base, override_name="__main__");
    } finally {
        sys.stdout = old_stdout;
    }
    return buf.getvalue();
}

"""Import a dotted module target and return captured stdout."""
def run_module(target: str, base_path: str, as_main: bool = False) -> str {
    old_stdout = sys.stdout;
    buf = io.StringIO();
    sys.stdout = buf;
    try {
        if as_main {
            JacRuntime.jac_import(
                target=target, base_path=base_path, override_name="__main__"
            );
        } else {
            JacRuntime.jac_import(target=target, base_path=base_path);
        }
    } finally {
        sys.stdout = old_stdout;
    }
    return buf.getvalue();
}

"""Check constructors for the stdout table: `in_line(n, s)` means s is in line
n, `line_is(n, s)` means line n is exactly s, `count_of(s, k)` means s appears k
times and `lacks(s)` means s appears nowhere. A plain string must appear
somewhere."""
def in_line(n: int, text: str) -> tuple[str, int, str] {
    return ("in_line", n, text);
}

def line_is(n: int, text: str) -> tuple[str, int, str] {
    return ("line_is", n, text);
}

def count_of(text: str, k: int) -> tuple[str, int, str] {
    return ("count_of", k, text);
}

def lacks(text: str) -> tuple[str, int, str] {
    return ("lacks", 0, text);
}

"""The checks in `want` that `output` fails. `want` is the exact stdout, or a
list of checks (see `in_line`)."""
def misses(output: str, want: str | list[any]) -> list[any] {
    if isinstance(want, str) {
        return [] if output == want else [output];
    }
    lines = output.split("\n");
    bad: list[any] = [];
    for check in want {
        (kind, n, text) = ("has", 0, check) if isinstance(check, str) else check;
        if kind == "has" {
            ok = text in output;
        } elif kind == "lacks" {
            ok = text not in output;
        } elif kind == "count_of" {
            ok = output.count(text) == n;
        } elif n >= len(lines) {
            ok = False;
        } elif kind == "in_line" {
            ok = text in lines[n];
        } else {
            ok = lines[n] == text;
        }
        if not ok {
            bad.append(check);
        }
    }
    return [output, *bad] if bad else [];
}

# ── Fixture-based tests (fixture_path -> FIXTURES) ──────────────────────────
test "each fixture prints what it should" {
    # fixture under tests/language/fixtures -> its exact stdout, or checks on it
    want = {
        "sub_abil_sep.jac": "Hello, world!\nI'm a ninja Myca!\n",
        "sub_abil_sep_multilev.jac": "Hello, world!\nI'm a ninja Myca!\n",
        "guess_game.jac": "Too high!\nToo low!\nToo high!\nCongratulations! You guessed correctly.\n",
        "builtin_printgraph_mermaid.jac": ["flowchart LR"],
        "root_builtin.jac": [line_is(0, "Root"), line_is(1, "2")],
        "chandra_bugs.jac": "<link href='{'new_val': 3, 'where': 'from_foo'}' rel='stylesheet'>\nTrue\n",
        "chandra_bugs2.jac": "{'apple': None, 'pineapple': None}\nThis is a long\n        line of code.\n{'a': 'apple', 'b': 'ball', 'c': 'cat', 'd': 'dog', 'e': 'elephant'}\n",
        "hashcheck_dup.jac": [count_of("check", 2)],
        "assign_compr_dup.jac": "[MyObj(apple=5, banana=7), MyObj(apple=5, banana=7)]\n",
        "raw_byte_string.jac": [
            count_of("\\\\\\\\", 2),
            count_of("<class 'bytes'>", 3)
        ],
        "deep_import.jac": [line_is(0, "one level deeperslHello World!")],
        "has_goodness.jac": [
            line_is(0, "mylist:  [1, 2, 3]"),
            line_is(1, "mydict:  {'a': 2, 'b': 4}")
        ],
        "edge_ops.jac": ["[(3, 5), (14, 1), (5, 1)]", "10\n", "12\n"],
        "disconn.jac": [
            in_line(0, "c(cc=0)"),
            in_line(0, "c(cc=1)"),
            in_line(0, "c(cc=2)"),
            in_line(2, "True"),
            in_line(3, "[]"),
            in_line(5, "['GenericEdge', 'GenericEdge', 'GenericEdge']")
        ],
        "disconn_typed.jac": [
            in_line(0, "edges: 2"),
            in_line(1, "after E disconnect: 0"),
            in_line(2, "F survives: 1"),
            in_line(3, "after F disconnect: 0")
        ],
        "disconn_undir.jac": [
            in_line(0, "before: 1 1"),
            in_line(1, "after: 0 0"),
            in_line(2, "re: 1"),
            in_line(3, "final: 0 0"),
            in_line(4, "redel: False")
        ],
        "simple_archs.jac": [line_is(0, "1 2 0"), line_is(1, "0")],
        "edges_walk.jac": [
            "creator()\n",
            "[node_a(val=12)]\n",
            "node_a(val=1)",
            "node_a(val=2)",
            "[node_a(val=42), node_a(val=42)]\n"
        ],
        "tuplytuples.jac": [
            "a apple b banana a apple b banana a apple b banana a apple b banana"
        ],
        "deferred_field.jac": ["5 15"],
        "builtin_printgraph.jac": [count_of("True", 17)],
        "with_context.jac": [
            "im in",
            "in the middle",
            "im out",
            "{'apple': [1, 2, 3], 'banana': [1, 2, 3], 'cherry': [1, 2, 3]}"
        ],
        "edge_node_walk.jac": [
            "creator()\n",
            "[node_a(val=12)]\n",
            "node_a(val=1)",
            "node_a(val=2)",
            "[node_b(val=42), node_b(val=42)]\n"
        ],
        "enum_inside_archtype.jac": ["2 Accessing privileged Data"],
        "enum_typed_base.jac": [
            "int_member: True True 0",
            "str_member: True True",
            "mixin_member: True",
            "plain_keeps_old: False False",
            "color_names: ['RED', 'GREEN', 'BLUE']",
            "tag_values: ['open', 'close']"
        ],
        "refs_target.jac": ["[c(val=0), c(val=1), c(val=2)]", "[c(val=0)]"],
        "inherit_check.jac": "I am in b\nI am in b\nwww is also in b\n",
        "tupleunpack.jac": [in_line(0, "1"), in_line(1, "[2, 3, 4]")],
        "trailing_comma.jac": ["Code compiled and ran successfully!"],
        "try_finally.jac": [
            in_line(0, "try block"),
            in_line(1, "finally block"),
            in_line(2, "try block"),
            in_line(3, "else block"),
            in_line(4, "finally block")
        ],
        "arithmetic_bug.jac": [
            line_is(0, "0.0625"),
            line_is(1, "1e-06"),
            line_is(2, "1000.000001"),
            line_is(3, "78"),
            line_is(4, "12")
        ],
        "lambda.jac": [
            line_is(0, "9"),
            line_is(1, "567"),
            line_is(2, "7"),
            line_is(3, "None")
        ],
        "implicit_return.jac": [
            line_is(0, "3"),
            line_is(1, "pos"),
            line_is(2, "non-pos"),
            line_is(3, "JAC!"),
            line_is(4, "hello mars"),
            line_is(5, "bye mars"),
            line_is(6, "{'color': 'red', 'size': 4}"),
            line_is(7, "(7, 8)"),
            line_is(8, "42"),
            line_is(9, "40")
        ],
        "lambda_decorator_arg.jac": [
            line_is(0, "22"),
            line_is(1, "29"),
            line_is(2, "110")
        ],
        "lambda_default_arg.jac": [
            line_is(0, "HI!"),
            line_is(1, "11"),
            line_is(2, "10")
        ],
        "lambda_has_default.jac": [line_is(0, "HI!"), line_is(1, "BYE!")],
        "lambda_enum_decorator.jac": [line_is(0, "200"), line_is(1, "500")],
        "lambda_compound_header.jac": [
            line_is(0, "positive"),
            line_is(1, "0"),
            line_is(2, "1"),
            line_is(3, "2")
        ],
        "lambda_decorator_has_combo.jac": [line_is(0, "11")],
        "lambda_per_instance_default.jac": [line_is(0, "False"), line_is(1, "False")],
        "lambda_method_body.jac": [line_is(0, "11")],
        "lambda_func_deco_body_combo.jac": [line_is(0, "6")],
        "walker_override.jac": "baz\nbar\n",
        "nosigself.jac": [count_of("5", 2)],
        "hash_init_check.jac": ["Test Passed"],
        "edgetypeissue.jac": ["x()", lacks("[x()]")],
        "blankwithentry.jac": ["i work"],
        "needs_import.jac": ["<module 'pyfunc' from"],
        "gendot_bubble_sort.jac": [
            "[label=\"inner_node(main=5, sub=2)\"fillcolor=\"#FFDEAD\"];"
        ],
        "dblhello.jac": [count_of("Hello World!", 1), "im still here"],
        "cls_method.jac": [
            line_is(0, "MyClass"),
            line_is(1, "Hello, World1! Hello, World2!"),
            line_is(2, "Hello, World! Hello, World22!")
        ],
        "match_multi_ex.jac": [line_is(0, "Ten"), line_is(1, "ten")],
        "match_class_pattern.jac": [line_is(0, "int"), line_is(1, "str")],
        "entry_exit.jac": [
            in_line(0, "Entering at the beginning of walker:  Root()"),
            in_line(12, "entry_count=1, exit_count=1"),
            in_line(11, "Exiting at the end of walker:  test_node(value=")
        ],
        "node_trigger.jac": ["starts 1 seen 3 ['Hall', 'Room', 'Room']"],
        "visit_order.jac": "[MyNode(Name='End'), MyNode(Name='Middle')]\n",
        "glob_multivar_statement.jac": [
            in_line(0, "Hello World !"),
            in_line(1, "Welcome to Jaseci!")
        ],
        "archetype_def_bug.jac": [in_line(0, "MyWalker"), in_line(1, "MyNode")],
        "visit_sequence.jac": "walker entry\nwalker enter to root\na-1\na-2\na-3\nb-1\nb-2\nb-3\nc-1\nc-2\nc-3\nc-4\nc-5\nc-6\nb-4\nb-5\nb-6\na-4\na-5\na-6\nwalker exit\n",
        "connect_traverse_syntax.jac": [
            in_line(0, "A(val=5), A(val=10)"),
            in_line(1, "[Root(), A(val=20)]"),
            in_line(2, "A(val=5), A(val=10)"),
            in_line(3, "[Root(), A(val=20)]")
        ],
        "node_del.jac": [
            in_line(0, "0 : [2, 3, 4, 5, 6, 7, 8, 9, 10]"),
            in_line(1, "7, 8 : [2, 3, 4, 5, 6, 7, 9]"),
            in_line(2, "before delete : Inner(c=[1, 2, 3], d=4)"),
            in_line(3, "after delete : Inner(c=[1, 3], d=4)")
        ],
        "async_walker.jac": [
            in_line(0, "Let's start the task"),
            in_line(1, "It is Coroutine task True"),
            in_line(6, "Coroutine task is completed")
        ],
        "async_function.jac": [
            in_line(0, "Hello"),
            in_line(1, "Hello"),
            in_line(2, "World!")
        ],
        "concurrency.jac": [
            "Started",
            "B(name='Hi')",
            "All are started",
            "All are done",
            "11",
            "13"
        ],
        "async_ability.jac": [
            in_line(0, "Let's start the task"),
            in_line(1, "It is Coroutine task True"),
            in_line(2, "I am here man MyNode(val=5)"),
            in_line(3, "Async function"),
            in_line(4, "foo3"),
            in_line(5, "foo1"),
            in_line(6, "foo2"),
            in_line(17, "Coroutine task is completed")
        ],
        "iter_for_continue.jac": [
            in_line(0, "0"),
            in_line(1, "1"),
            in_line(2, "2"),
            in_line(3, "Skipping 3"),
            in_line(4, "4")
        ],
        "unicode_strings.jac": [
            in_line(0, "1. ✓ 1st (due: True)"),
            in_line(2, "🌟 Star"),
            in_line(3, "Multi-line with ✓ unicode and ○ symbols"),
            in_line(4, "Raw string with ✓ and ○"),
            in_line(5, "Tab ✓"),
            in_line(6, "Newline ○")
        ],
        "spawn_loc_list.jac": [
            in_line(0, "I am here MyNode(val=5)"),
            in_line(2, "I am here MyNode(val=15)"),
            in_line(3, "I am here MyNode(val=30)"),
            in_line(4, "I am here MyEdge(val=100)"),
            in_line(6, "I am here MyNode(val=20)")
        ],
        "while_else.jac": [
            in_line(0, "Num:  4"),
            in_line(1, "Num:  3"),
            in_line(2, "Completed")
        ],
        "for_else.jac": [in_line(0, "Sum:  1006"), in_line(1, "Done")],
        "forever_loop.jac": [
            in_line(0, "Iter:  1"),
            in_line(1, "Iter:  2"),
            in_line(2, "Iter:  3"),
            in_line(3, "Done:  3"),
            in_line(4, "Sum:  30"),
            in_line(5, "Nested:  2 2")
        ],
        "funccall_genexpr.jac": [in_line(0, "Result: 30")],
        "attr_pattern_case.jac": [in_line(0, "Matched a.b.c Hello Jaseci!")],
        "switch_case.jac": [
            in_line(0, "Matched case for value: apple"),
            in_line(1, "Matched case for value: banana, orange"),
            in_line(2, "Matched case for value: grape"),
            in_line(3, "Matched case for value: kiwi"),
            in_line(4, "Matched case for value: Berry or Cherry"),
            in_line(5, "No match found for value: banana"),
            in_line(6, "No match found for value: mango")
        ],
        "safe_call_operator.jac": [
            in_line(0, "None"),
            in_line(1, "Alice"),
            in_line(2, "None"),
            in_line(3, "None"),
            in_line(4, "3"),
            in_line(5, "None"),
            in_line(6, "3"),
            in_line(7, "None"),
            in_line(8, "[2, 3]"),
            in_line(9, "[]"),
            in_line(10, "None"),
            in_line(11, "None")
        ],
        "anonymous_ability_test.jac": [
            "Walker root entry executed",
            "Walker root exit executed",
            "Node entry executed: TestNode",
            "Walker visiting node"
        ],
        "escaped_quote_strings.jac": [
            "He said \"Hello World\"",
            "It's a \"great\" day",
            "Line 1\nLine 2\tTabbed",
            "Path: C:\\Users\\Documents\\file.txt"
        ],
        "here_visitor_usage.jac": [
            in_line(0, "Here value is  10"),
            in_line(1, "Visitor name is  Walker 1")
        ],
        "params/test_kwonly_params.jac": [
            line_is(0, "KW_SIMPLE: 42"),
            line_is(1, "KW_DEF: 10-def 20-def"),
            line_is(2, "REG_KW: 10|test"),
            line_is(3, "MIXED_KW: 1-def-2.5-True 2-custom-3.5-False"),
            line_is(4, "ALL_KW: 100:test:1.0 200:hi:9.9")
        ],
        "params/test_complex_params.jac": [
            line_is(0, "ULTIMATE_MIN: 1|def|2.5|0|test|100|0"),
            line_is(1, "ULTIMATE_FULL: 1|custom|3.14|3|req|200|1"),
            line_is(2, "SEPARATORS: 42"),
            line_is(3, "EDGE_MIX: 1-test-2-True-1"),
            line_is(4, "RECURSIVE: 7 11"),
            line_is(5, "VALIDATION: x:1,y:2.5,z:10,args:1,w:True,kwargs:1")
        ],
        "edge_ability.jac": [
            in_line(0, "MyEdge from walker MyEdge(path=1)"),
            in_line(1, "MyWalker from edge MyWalker()"),
            in_line(3, "MyWalker from node MyWalker()"),
            in_line(4, "MyEdge from walker MyEdge(path=2)")
        ],
        "backward_edge_visit.jac": [
            in_line(0, "MyWalker() from node MyNode(val=0)"),
            in_line(1, "MyWalker() from edge MyEdge(path=0)"),
            in_line(6, "MyWalker() from edge MyEdge(path=3)"),
            in_line(9, "MyWalker() from node MyNode(val=40)")
        ],
        "visit_traversal.jac": [
            in_line(0, "MyWalker() from node MyNode(val=0)"),
            in_line(2, "MyWalker() from node MyNode(val=20)"),
            in_line(4, "MyWalker() from node MyNode(val=60)"),
            in_line(6, "MyWalker() from node MyNode(val=40)"),
            in_line(7, "MyWalker() from node MyNode(val=90)"),
            in_line(9, "MyWalker() from node MyNode(val=70)")
        ],
        "type_alias_generics.jac": "True\n42\nok\n",
        "operator_precedence.jac": ["PASS"],
        "escape_sequences.jac": [
            "hex_escape_len:5",
            "hex_escape_first_ord:27",
            "octal_escape_len:5",
            "octal_escape_first_ord:27",
            "fstring_hex_first_ord:27",
            "newline_ord:10",
            "tab_ord:9",
            "carriage_ord:13",
            "escaped_backslash_first_ord:92",
            "unicode_escape_first_ord:27"
        ],
        "bidirectional_edge_traversal.jac": [
            in_line(0, "From a:"),
            in_line(1, "Friend found: 2"),
            in_line(2, "From b:"),
            in_line(3, "Friend found: 1"),
            in_line(4, "Generic from c:"),
            in_line(5, "Neighbor found: 4"),
            in_line(6, "Generic from d:"),
            in_line(7, "Neighbor found: 3"),
            "Reverse from a:\nFriend found: 2",
            "Reverse from b:\nFriend found: 1",
            "Forward from e:\nFollower found: 6",
            "Forward from f:\nBackward from f:",
            "Backward from f:\nFollower found: 5",
            "Backward from e:\nDone."
        ],
        "prop_native.jac": "ok\n",
        "prop_multi.jac": "ok\n",
        "prop_class_setter.jac": "ok\n",
        "as_cast.jac": "42\n7\n6\n43\n",
        "as_cast_with_except.jac": "with-ternary-ok\nwith-paren-cast-ok\nboom\n",
        "as_cast_precedence.jac": "compare-ok\nunion-ok\nleft-binding-ok\nlogical-ok\n",
        "deep_walker_chain.jac": ["1500"],
        "inferred_async_walker.jac": ["async abilities completed"]
    };
    wrong: dict[str, any] = {};
    for (fixture, checks) in want.items() {
        # each row starts from the clean graph and runtime a `test` block gets
        _fresh_jac_state(clear_modules=False);
        try {
            bad = misses(run_jac(os.path.join(FIXTURES, fixture)), checks);
        } except Exception {
            bad = [traceback.format_exc()];
        }
        if bad {
            wrong[fixture] = bad;
        }
    }
    assert not wrong , wrong;
}

test "printgraph" {
    output = run_jac(os.path.join(FIXTURES, "builtin_printgraph_json.jac"));
    data = json.loads(output);
    nodes = data["nodes"];
    edges = data["edges"];
    assert len(nodes) == 5;
    assert len(edges) == 6;
    for nd in nodes {
        label = nd["label"];
        assert label in ["root", "N(val=0)", "N(val=1)"];
    }
    for edge in edges {
        label = edge["label"];
        assert label in ["E(val=1)", "E(val=0)"];
    }
}

test "ignore" {
    output = run_jac(os.path.join(FIXTURES, "ignore_dup.jac"));
    assert output.split("\n")[0].count("here") == 10;
    assert output.split("\n")[1].count("here") == 5;
}

test "deep imports mods" {
    targets = [
        "deep",
        "deep.deeper",
        "deep.mycode",
        "deep.deeper.snd_lev",
        "deep.one_lev"
    ];
    for i in targets {
        if i in sys.modules {
            del sys.modules[i];
        }
    }
    run_jac(os.path.join(FIXTURES, "deep_import_mods.jac"));
    # Check sys.modules directly — the before/after diff inside the
    # fixture is fragile because the compiler may pre-import modules
    # during compilation (for type resolution), adding them to
    # sys.modules before the fixture's snapshot is taken.
    for i in targets {
        assert i in sys.modules , f"Expected '{i}' in sys.modules after deep import";
    }
}

test "deep outer imports one" {
    output = run_module("deep.deeper.deep_outer_import", FIXTURES);
    assert "one level deeperslHello World!" in output;
    assert "module 'pyfunc' from " in output;
}

test "Self type - class def basics" {
    output = run_jac(os.path.join(FIXTURES, "self_type.jac"));
    lines = output.strip().split("\n");
    line = {
        l.split(": ", 1)[0].split(": ")[0]: l.split(": ", 1)[1]
        for l in lines
        if ": " in l
    };
    # Section 1: class def basics
    assert line["1.1"] == "0";
    assert line["1.2"] == "42";
    assert line["1.3"] == "3";
    # Section 2: Self refers to the class
    assert line["2.1"] == "Registry";
    assert line["2.2"] == "alpha";
    assert line["2.3"] == "default";
    assert line["2.4"] == "beta vip";
    # Section 3: fluent builder
    assert line["3.1"] == "SELECT * FROM users WHERE age > 18 AND active = 1 LIMIT 10";
    # Section 4: inheritance polymorphism
    assert line["4.1"] == "Rex says woof";
    assert line["4.2"] == "Whiskers says meow";
    assert line["4.3"] == "Dog";
    assert line["4.4"] == "Cat";
    assert line["4.5"] == "Derived 99 derived";
    # Section 5: multi-level inheritance
    assert line["5.1"] == "Shape (1.0, 2.0)";
    assert line["5.2"] == "Circle (3.0, 4.0)";
    assert line["5.3"] == "ColoredCircle (5.0, 6.0) red";
    # Section 6: Self as parameter type
    assert "4.0, 6.0" in line["6.1"];
    assert line["6.2"] == "True";
    assert line["6.3"] == "False";
    # Section 7: node/edge/walker
    assert line["7.1"] == "root@d0";
    assert line["7.2"] == "leaf@d2";
    assert line["7.3"] == "TreeNode";
    assert line["7.4"] == "5.0";
    assert line["7.5"] == "5 ['a', 'b']";
    # Section 8: generics
    assert line["8.1"] == "3";
    assert line["8.2"] == "3";
    assert line["8.3"] == "world";
    # Section 9: enum
    assert line["9.1"] == "3";
    assert line["9.2"] == "True";
    assert line["9.3"] == "False";
    assert line["9.4"] == "Color: green";
    # Section 10: abstract methods
    assert line["10.1"] == "3 4";
    assert line["10.2"] == "Point";
    assert line["10.3"] == "True";
    assert line["10.4"] == "1 2 3";
    assert line["10.5"] == "Point3D";
    # Section 11: impl blocks
    assert line["11.1"] == "debug=True verbose=True level=3";
    # Section 12: static fields / singleton
    assert line["12.1"] == "42";
    assert line["12.2"] == "42";
    assert line["12.3"] == "True";
    # Section 13: dunder methods
    assert line["13.1"] == "30.0 USD";
    assert line["13.2"] == "True";
    assert line["13.3"] == "False";
    # Section 14: Self vs self coexistence
    assert line["14.1"] == "hello";
    assert line["14.2"] == "hello";
    assert line["14.3"] == "HELLO";
    assert line["14.4"] == "True";
    # Section 15: multiple classmethods
    assert line["15.1"] == "short";
    assert line["15.2"] == "43";
    assert "b" * 50 in line["15.3"];
}

test "Self type - error and edge cases" {
    output = run_jac(os.path.join(FIXTURES, "self_type_errors.jac"));
    lines = output.strip().split("\n");
    line = {
        l.split(": ", 1)[0].split(": ")[0]: l.split(": ", 1)[1]
        for l in lines
        if ": " in l
    };
    # E3: class def without Self
    assert line["E3"] == "hello";
    # E4: classmethod called on instance
    assert line["E4.1"] == "99";
    assert line["E4.2"] == "Dispatchy";
    # E5: nested class
    assert line["E5.1"] == "10";
    assert line["E5.2"] == "20";
    assert line["E5.3"] == "Inner";
    assert line["E5.4"] == "Outer";
    # E6: Self in comprehension inside classmethod
    assert line["E6.1"] == "3";
    assert line["E6.2"] == "1 2 3";
    assert line["E6.3"] == "WithLambda";
    # E7: linked list with Self field type
    assert line["E7.1"] == "[1, 2, 3, 4, 5]";
    assert line["E7.2"] == "2";
    # E8: isinstance with Self
    assert line["E8.1"] == "True";
    assert line["E8.2"] == "False";
    assert line["E8.3"] == "True";
    assert line["E8.4"] == "False";
    # E9: static def and class def coexistence
    assert line["E9.1"] == "7";
    assert line["E9.2"] == "10";
    # E10: override classmethod
    assert line["E10.1"] == "base";
    assert line["E10.2"] == "custom_child";
    assert line["E10.3"] == "BaseFactory";
    assert line["E10.4"] == "ChildFactory";
}

test "break and continue in a loop else belong to the enclosing loop" {
    output = run_jac(os.path.join(FIXTURES, "loop_else_control.jac"));
    assert output.strip() == "112 [[2, 5]] 3";
}

# ── Param tests (fixture_path("./params")) ──────────────────────────────────
test "param failing" {
    params_path = os.path.join(FIXTURES, "params");
    combined = "";
    for i in ["test_failing_posonly", "test_failing_kwonly", "test_failing_varargs"] {
        combined += run_jac(os.path.join(params_path, i + ".jac"));
    }
    assert "FAILED" not in combined;
}

# ── Tests using execution.run() pattern ──────────────────────────────────────
test "dynamic spawn archetype" {
    output = run_jac(os.path.join(FIXTURES, "dynamic_archetype.jac")).strip();
    lines = output.split("\n");
    assert any("Spawned Node:" in line for line in lines);
    assert any("Spawned Walker:" in line for line in lines);
    assert any("Spawned External node:" in line for line in lines);
    for val in ["Value: 0", "Value: 1", "Value: 2", "Value: 3"] {
        occurrences = [
            line
            for line in lines
            if line.strip() == val
        ];
        assert len(occurrences) == 2;
    }
}

test "dynamic archetype creation" {
    output = run_jac(os.path.join(FIXTURES, "create_dynamic_archetype.jac")).strip();
    assert "Dynamic Node Value: 99" in output;
}

test "dynamic archetype creation rel import" {
    lines = run_jac(
        os.path.join(FIXTURES, "arch_rel_import_creation.jac")
    ).strip().splitlines();
    for val in ["DynamicWalker Started", "UtilityNode Data: 42"] {
        assert val in lines;
    }
}

test "object ref interface" {
    output = run_jac(os.path.join(FIXTURES, "objref.jac"));
    lines = output.split("\n");
    assert len(lines[0]) == 32;
    assert lines[1] == "MyNode(value=0)";
    assert lines[2] == "valid: True";
}

# ── Tests using micro fixtures ───────────────────────────────────────────────
test "simple jac red" {
    output = run_module("micro.simple_walk", COMPILER_FIXTURES, as_main=True);
    assert output
        == "Value: -1\nValue: 0\nValue: 1\nValue: 2\nValue: 3\nValue: 4\nValue: 5\nValue: 6\nValue: 7\nFinal Value: 8\nDone walking.\n";
}

test "simple walk by edge" {
    output = run_module("micro.simple_walk_by_edge", COMPILER_FIXTURES);
    assert output == "Visited 1\nVisited 2\n";
}

test "typed filter compr" {
    output = run_module("micro.typed_filter_compr", COMPILER_FIXTURES);
    assert "[MyObj(a=0), MyObj2(a=2), MyObj(a=1), MyObj2(a=3), MyObj(a=2), MyObj(a=3)]\n"
        in output;
    assert "[MyObj(a=0), MyObj(a=1), MyObj(a=2)]\n" in output;
}

# ── Tests using compiler fixture paths ───────────────────────────────────────
test "fstring multiple quotation" {
    output = run_module(
        "compiler/passes/fixtures/fstrings", os.path.join(JAC_ROOT, "tests")
    );
    lines = output.split("\n");
    assert lines[0] == "11 13 12 12 11 12 12";
    assert lines[1] == '12 12 """hello"""  18 18';
    assert lines[2] == "11 12 11 12 11 18 23";
    assert lines[3] == 'hello klkl"""';
}

test "fstring escape sequences" {
    output = run_module(
        "compiler/passes/fixtures/fstring_escape_sequences",
        os.path.join(JAC_ROOT, "tests")
    );
    lines = output.strip().split("\n");
    assert lines[0] == "'hello\\nworld'";
    assert lines[1] == "'tab\\there'";
    assert lines[2] == "'line1\\nline2\\nline3'";
    assert lines[3] == "'world\\tworld\\tworld'";
}

test "fstring literal segments keep quote characters" {
    output = run_jac(os.path.join(FIXTURES, "fstring_quote_segments.jac"));
    lines = output.strip().split("\n");
    expected = ["'AA' 'BB'", "-o 'AA' 'BB' end", "AAr'q'BB", '"AA" "BB"', "x 'AA' y"];
    assert lines[-5:] == expected , f"quote characters mangled in f-string segments: {lines}";
}

"""Test that escape sequences like \\x1b, \\033, \\n, \\t are properly handled."""
test "root keyword trigger is rejected at compile time" {
    # Checking is on the critical path of every compilation, so the bare
    # `root` (and node-instance) triggers that used to raise TypeError at
    # runtime are now refused before the module ever runs (E1116).
    err_text = "";
    try {
        run_jac(os.path.join(FIXTURES, "root_keyword_trigger_err.jac"));
        assert False , "bare `root` trigger must be rejected at compile time";
    } except AssertionError {
        raise;
    } except Exception as e {
        err_text = str(e);
    }
    assert "E1116" in err_text , "the rejection must be E1116";
    assert "root" in err_text , "the diagnostic must name the offending trigger";
}
