"""Use-site scoped `sem` and the semstrings MTIR used to drop.

A `sem` at module level or in an archetype body describes the declaration for every
use. A `sem` inside a function body applies only to the `by llm` calls it lexically
encloses (innermost wins) and never changes the declaration. What the model then
receives is pinned in jaclang/byllm/tests/test_mtir_integration.jac.
"""

import os;
import from pathlib { Path }
import from tests.support { JAC_ROOT }
import jaclang;
import from jaclang.compiler.driver.program { JacProgram }
import from jaclang.runtime.semantic { ClassInfo, EnumInfo, FunctionInfo }

glob FIXTURES = os.path.join(JAC_ROOT, "tests", "compiler", "passes", "fixtures");

def compile_fixture -> dict[str, any] {
    prog = JacProgram();
    prog.compile(os.path.join(FIXTURES, "sem_scope.jac"));
    assert not prog.errors_had , f"Compilation errors: {prog.errors_had}";
    return prog.mtir_map;
}

def describe_entries(mtir_map: dict[str, any]) -> dict[str, FunctionInfo] {
    return {
        k: v
        for (k, v) in mtir_map.items()
        if k.split("@")[0].endswith(".describe")
    };
}

def param(info: FunctionInfo, name: str) -> any {
    for p in info.params {
        if p.name == name {
            return p;
        }
    }
    return None;
}

def field(cls: ClassInfo, name: str) -> any {
    for f in cls.fields {
        if f.name == name {
            return f;
        }
    }
    return None;
}

test "declaration sems survive into MTIR" {
    entries = describe_entries(compile_fixture());
    base = [
        v
        for (k, v) in entries.items()
        if "@" not in k
    ][0];
    assert base.semstr == "Describe someone";
    who = param(base, "who");
    # A parameter keeps its own sem instead of taking its type's.
    assert who.semstr == "The person being described";
    # A class or enum sem is kept when the declaration has no docstring.
    assert isinstance(who.type_info, ClassInfo);
    assert who.type_info.semstr == "A human being";
    mood = param(base, "mood");
    assert isinstance(mood.type_info, EnumInfo);
    assert mood.type_info.semstr == "Emotional state";
    # A `sem` written in an archetype body binds to that archetype's member.
    pet = param(base, "pet");
    assert field(pet.type_info, "nick").semstr == "Nickname the owner uses";
    # Use-site sems never leak into the declaration.
    assert field(who.type_info, "name").semstr is None;
    assert field(who.type_info, "age").semstr == "Age in whole years";
}

test "each call site gets the sems in its lexical scope" {
    entries = describe_entries(compile_fixture());
    sites = {
        k: v
        for (k, v) in entries.items()
        if "@" in k
    };
    # clinic's call, nested's two calls and the lambda's; plain's call has nothing in scope.
    assert len(sites) == 4 , list(sites.keys());
    by_line = {int(k.rsplit(":", 2)[1]): v for (k, v) in sites.items()};
    lines = sorted(by_line.keys());

    clinic = by_line[lines[0]];
    assert param(clinic, "who").semstr == "The patient being examined";
    who_cls = param(clinic, "who").type_info;
    assert field(who_cls, "name").semstr == "Legal full name";
    assert field(who_cls, "age").semstr == "Age in whole years";
    assert clinic.semstr == "Describe someone";

    inner = by_line[lines[1]];
    outer = by_line[lines[2]];
    assert field(param(inner, "who").type_info, "age").semstr == "Inner age";
    assert field(param(outer, "who").type_info, "age").semstr == "Outer age";
    # A sem in a lambda body is scoped to the lambda's calls.
    assert by_line[lines[3]].semstr == "Describe someone, from a lambda";
}

test "method calls get the sems in their lexical scope" {
    mtir_map = compile_fixture();
    notes = {
        k: v
        for (k, v) in mtir_map.items()
        if k.split("@")[0].endswith(".note")
    };
    base = [
        v
        for (k, v) in notes.items()
        if "@" not in k
    ];
    sites = [
        v
        for (k, v) in notes.items()
        if "@" in k
    ];
    assert len(base) == 1 and len(sites) == 1 , list(notes.keys());
    assert param(base[0], "who").semstr == "The visitor at the counter";
    assert param(sites[0], "who").semstr == "The visitor being registered";
    # Resolving a call through a narrowed union keeps the narrowing.
    reads = [
        v
        for (k, v) in mtir_map.items()
        if "@" in k and k.split("@")[0].endswith(".Reader.run")
    ];
    assert len(reads) == 1 , list(mtir_map.keys());
    assert param(reads[0], "text").semstr == "Text to read aloud";
}

test "annex sems: declarative at top level and in archetype impls, scoped in ability impls" {
    prog = JacProgram();
    prog.compile(os.path.join(FIXTURES, "sem_scope_annex.jac"));
    assert not prog.errors_had , f"Compilation errors: {prog.errors_had}";
    entries: dict[str, any] = {
        k: v
        for (k, v) in prog.mtir_map.items()
        if k.split("@")[0].endswith(".pack")
    };
    base = [
        v
        for (k, v) in entries.items()
        if "@" not in k
    ][0];
    box = param(base, "b").type_info;
    assert param(base, "b").semstr == "The box to pack";
    assert box.semstr == "A shipping box";
    assert field(box, "label").semstr == "Printed address label";
    assert field(box, "weight").semstr == "Weight in kilograms";
    sites = [
        v
        for (k, v) in entries.items()
        if "@" in k
    ];
    assert len(sites) == 1 , list(entries.keys());
    site_box = param(sites[0], "b").type_info;
    assert field(site_box, "label").semstr == "Customs declaration label";
    assert field(site_box, "weight").semstr == "Weight in kilograms";
}

glob WARM_SRC: str = """obj Probe {
    has seen: list[list[str]] = [],
        call_params: dict[str, any] = {};

    def __call__(**params: any) -> Probe {
        return self;
    }

    def invoke(mt_run: any) -> str {
        self.seen.append([p.semstr for p in mt_run.mtir.ir_info.params]);
        return "ok";
    }
}

glob probe = Probe();

obj Patient {
    has name: str;
}

obj Desk {
    def greet(who: Patient) -> str by probe();
}

def admit(who: Patient) -> str by probe();

def at_er(d: Desk, p: Patient) -> str {
    sem Desk.greet.who = "Arrival brought in by ambulance";
    sem admit.who = "Patient on a stretcher";
    return d.greet(p) + admit(p);
}

with entry {
    at_er(Desk(), Patient(name="Ada"));
    print(probe.seen);
}
""";

def _warm_artifact(cache_dir: Path, since: float) -> (Path | None) {
    import from jaclang.compiler.driver.jir { SEC_MTIR, read_section_bytes }
    for f in cache_dir.rglob("*") {
        if f.is_file() and f.stat().st_mtime >= since {
            mtir = read_section_bytes(f.read_bytes(), SEC_MTIR);
            if mtir is not None and b"warm_sites.Desk.greet@" in mtir {
                return f;
            }
        }
    }
    return None;
}

def _jac_run(src: str) -> str {
    import subprocess;
    import from tests.support { jac_command }
    done = subprocess.run(
        jac_command("run", src), capture_output=True, text=True, timeout=600
    );
    assert done.returncode == 0 , done.stderr[-2000:];
    return done.stdout;
}

test "call-site sems survive a warm cache" {
    # A second process loads the module from the disk cache, so the call-site
    # entries, including those SemSitePass adds after type checking, must be
    # in the cached MTIR section and must still be found at call time.
    import tempfile;
    import time;
    tmp = tempfile.mkdtemp();
    src = os.path.join(tmp, "warm_sites.jac");
    with open(src, "w") as fh {
        fh.write(WARM_SRC);
    }
    started = time.time() - 1;
    cold = _jac_run(src);
    artifact = _warm_artifact(Path(tmp) / ".jac", started);
    assert artifact is not None , "no cached artifact carries the site entries";
    written = artifact.stat().st_mtime_ns;
    warm = _jac_run(src);
    assert artifact.stat().st_mtime_ns == written , "the second run recompiled";
    for out in [cold, warm] {
        assert "Arrival brought in by ambulance" in out , out;
        assert "Patient on a stretcher" in out , out;
    }
}
