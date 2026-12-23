"""Portability check pass tests.

Each fixture is compiled once and its portability warnings (W6001-W6004)
are checked against the exact names it should flag, in source order.
"""

import os;
import from tests.support { JAC_ROOT }
import jaclang;
import from jaclang.compiler.driver.program { JacProgram }

glob FIXTURES = os.path.join(
         JAC_ROOT, "tests", "compiler", "passes", "fixtures", "portability"
     );

"""Compile a fixture and return its portability warnings."""
def portability_warnings(fixture: str) -> list[any] {
    prog = JacProgram();
    prog.compile(os.path.join(FIXTURES, fixture));
    return [
        w
        for w in prog.warnings_had
        if w.code is not None and w.code.code.startswith("W6")
    ];
}

"""The names a fixture's portability warnings flag, as {code: [name, ...]}.
The name is the quoted part of the message, e.g. 'console' or '.push()'."""
def flagged(fixture: str) -> dict[str, list[str]] {
    out: dict[str, list[str]] = {};
    for w in portability_warnings(fixture) {
        out.setdefault(w.code.code, []).append(w.msg.split("'")[1]);
    }
    return out;
}

test "each fixture flags exactly its JS idioms" {
    want = {
        # W6001: JS-specific globals (JSON.parse/stringify are also W6002 methods)
        "js_globals.jac": {
            "W6001": [
                "console",
                "console",
                "Math",
                "Math",
                "JSON",
                "JSON",
                "Array",
                "Object",
                "Map",
                "Set",
                "setTimeout",
                "setInterval"
            ],
            "W6002": [".parse()", ".stringify()"]
        },
        # W6002: JS-idiomatic methods; .find() with a function-ref and a lambda
        "js_methods.jac": {
            "W6002": [
                ".push()",
                ".forEach()",
                ".indexOf()",
                ".splice()",
                ".unshift()",
                ".shift()",
                ".includes()",
                ".charAt()",
                ".charCodeAt()",
                ".substring()",
                ".padStart()",
                ".trim()",
                ".every()",
                ".some()",
                ".find()",
                ".find()",
                ".findIndex()",
                ".hasOwnProperty()",
                ".assign()",
                ".freeze()",
                ".toFixed()",
                ".toPrecision()",
                ".toString()"
            ]
        },
        # str.find with string arguments is Python
        "py_str_find.jac": {},
        # declared methods/fields (Config.parse, .assign, .push, .length) do not
        # warn; only the bare list's .push() and .length do
        "user_defined_members.jac": {"W6002": [".push()"], "W6004": [".length"]},
        # W6003: JS-specific keywords
        "js_keywords.jac": {"W6003": ["undefined", "typeof", "void"]},
        # W6004: JS-specific properties
        "js_properties.jac": {"W6004": [".length", ".length", ".prototype"]},
        "clean_jac.jac": {},
        "mixed_usage.jac": {
            "W6001": ["console"],
            "W6002": [".push()", ".forEach()"],
            "W6004": [".length"]
        }
    };
    got = {fx: flagged(fx) for fx in want};
    assert got == want , {
        fx: (got[fx], want[fx])
        for fx in want
        if got[fx] != want[fx]
    };
}

test "a portability warning names the Jac alternative" {
    msgs = [str(w) for w in portability_warnings("mixed_usage.jac")];
    assert any("console" in m and "print()" in m for m in msgs) , msgs;
}
