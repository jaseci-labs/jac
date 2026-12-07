walker SemDefMatchPass(CompilerPass) {
    static has contract: PassContract = PassContract();

    def _run_impl(ir_in: Module) -> Module;
    can run_walk with Module entry;
}

def resolve_sem_target(semdef: SemDef) -> (Symbol | None);

def impl_target_scope(impl_def: ImplDef) -> (UniScopeNode | None);

def is_use_site_sem(semdef: SemDef) -> bool;

def lexical_sem_defs(nd: UniNode) -> list[SemDef];

def genai_callee(call: FuncCall) -> (Ability | None);

def sem_site_key(call: FuncCall) -> str;

def sem_site_for_call(call: FuncCall) -> (str | None);
