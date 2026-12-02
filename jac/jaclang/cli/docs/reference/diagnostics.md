# Errors and Warnings

The Jac compiler uses a structured diagnostic code system. Every error, warning, and note has a unique code that identifies the issue and can be used for inline suppression.

## Code Format

Diagnostic codes follow the pattern `{severity}{category}{sequence}`:

- **Severity**: `E` (error) or `W` (warning)
- **Category digit**: `0` = syntax, `1` = type, `2` = semantic, `3` = lint, `4` = import, `5` = codegen, `7` = dev loop / client runtime, `9` = internal
- **Sequence**: Three-digit number within the category

For example, `E1030` is a **type error** about attribute access, and `W3005` is a **lint warning** about empty parentheses.

## Guide Pointers

When a diagnostic maps to a topic covered by the bundled reference guides, `jac check` prints a one-line pointer beneath it:

```text
error[E1001]: Cannot assign Literal["hello"] to int
  --> example.jac:2:5
  → run 'jac guide jac-types' for guidance
```

Run the suggested command for the relevant reference material. See [`jac guide`](cli/index.md#jac-guide).

## Suppressing Diagnostics

### Inline Suppression

Add a `# jac:ignore[CODE]` comment on the same line as the diagnostic to suppress it:

<!-- jac-skip -->
```jac
x = some_func();  # jac:ignore[E1030]
```

Multiple codes can be suppressed on the same line:

<!-- jac-skip -->
```jac
x = some_func();  # jac:ignore[E1030,W2001]
```

### Project-Level Suppression

Use `jac.toml` to suppress diagnostics project-wide. See the [Configuration](config/index.md#checklint) reference for lint rule configuration.

### CLI Flags

- `--nowarn` on `jac check` suppresses all warnings (errors are still shown)
- `-e` / `--diagnostics` on `jac run` controls diagnostic verbosity: `error` (default -- report error-level diagnostics with full detail), `all` (errors + warnings), or `none` (silent). This flag governs *what is printed*, not whether the program runs. `jac run` still executes -- and exits `0` -- when the type checker finds errors: for example, `x: int = "no";` reports `E1001` under `jac check` but runs anyway under `jac run`. Only errors that stop the compiler from producing runnable code (parse/lex and codegen errors, such as a missing `;`) abort a run. To gate on type errors, use `jac check`, which exits non-zero

---

## Syntax Errors (E0xxx)

Emitted by the parser and lexer during source code parsing.

### Token Expectation

| Code | Message |
|------|---------|
| `E0001` | Expected '{expected}', got '{got}' |
| `E0002` | Missing '{token}' |
| `E0003` | Expected identifier, got '{got}' |
| `E0004` | Unexpected token in expression: '{got}' |
| `E0005` | Unexpected token '{token}' |
| `E0006` | Unexpected token |

### Keyword Restrictions

| Code | Message |
|------|---------|
| `E0010` | '{keyword}' is not supported in Jac |
| `E0012` | Use the `new(target, ...args)` ambient builtin to create new instances |
| `E0013` | '{keyword}' is a keyword and cannot be used as a {context} name |
| `E0014` | '{name}' is not a keyword -- remove the backtick |

### Operator / Expression Errors

| Code | Message |
|------|---------|
| `E0020` | Walrus operator ':=' requires a simple name on the left side |
| `E0021` | Expected `:<+` or `:+>` to close connect operator |
| `E0022` | Expected ':' or '{' after lambda parameters |
| `E0023` | Expected augmented assignment in for-loop step (for init while cond with step) |

### Statement-Level Errors

| Code | Message |
|------|---------|
| `E0030` | Unexpected semicolon at module level |
| `E0031` | Module-level 'with' blocks only support 'entry', not 'exit' |
| `E0032` | Unexpected '{token}' -- must follow its parent statement (if/try/match/switch) |
| `E0034` | Expected 'with' after 'can' ability name (use 'def' for function-style declarations) |

### Compile-Time Evaluation

Emitted at `comptime` sites; see [Compile-Time Evaluation](language/comptime.md) and `jac guide jac-comptime`.

| Code | Message |
|------|---------|
| `E0033` | {what} is not known at compile time{reason} |
| `E0108` | Compile-time evaluation failed: {reason} |
| `E0109` | Compile-time assertion failed{message} |

All three block code generation for the module that reports them.

### Block / Body Requirements

| Code | Message |
|------|---------|
| `E0040` | try statement requires at least one except or finally block |
| `E0041` | match statement requires at least one case |
| `E0042` | switch statement requires at least one case |
| `E0043` | enum body must contain at least one member |
| `E0044` | import statement must specify at least one item |
| `E0045` | Expected literal (INT, FLOAT, or STRING) as mapping pattern key |
| `E0046` | Unexpected token in archetype body |
| `E0047` | Expected '{' or 'by' for impl body |

### Removed Syntax

| Code | Message |
|------|---------|
| `E0048` | Parenthesized filter syntax `(?:...)` was removed. Use bracket syntax `[?:...]` instead. |
| `E0049` | `'root()'` was removed. Use bare `'root'` instead. |

### Parameter List Errors

| Code | Message |
|------|---------|
| `E0050` | Duplicate '{param}' in parameter list |
| `E0051` | '{first}' must appear before '{second}' in parameter list |
| `E0052` | Parameter '{name}' is missing a type annotation |

### Statement Context Errors

| Code | Message |
|------|---------|
| `E0055` | 'yield' is only valid inside a function body |
| `E0057` | 'return' is only valid inside a function body |
| `E0058` | '{keyword}' is only valid inside a loop |

A `with entry` block runs as module code, not as a function, so `return` and `yield` there have nothing to leave (`E0055`, `E0057`). For `return`, a `def`, method, `impl` body, ability, block lambda or `test` body is a function body. `yield` is stricter: it needs an enclosing `def`, method, `impl` body or ability, so a `yield` in a `test` body, or in a block lambda outside any of those, is still `E0055`. A `with entry` block inside an archetype is not a function body for either. To stop an entry block early, move its code into a `def` and call that, or invert the condition.

### Property Declaration Errors

| Code | Message |
|------|---------|
| `E0080` | Property declarations cannot have an initializer (declare backing storage as a separate `has` field) |
| `E0081` | Property declaration must contain at least one of `getter`, `setter`, `deleter` |

### Client Component Errors

| Code | Message |
|------|---------|
| `E0082` | Cannot assign to state field '{name}' during render (component body statements run on every render and state writes are immediately visible; move the assignment into a `can` ability, an event handler, or a method) |

### Wiring (archwire.jac)

| Code | Message |
|------|---------|
| `E0086` | A wire is directed: write 'provider --> consumer' |
| `E0087` | A wire names one provider; patterns belong to an edge rule |
| `E0088` | A wire's consumer is a project module named in full |
| `E0089` | 'as' applies to the module form of a wire |
| `E0090` | Duplicate '{name}' in a wire payload |
| `E0091` | 'include' takes no payload |
| `E0092` | An edge rule is named: 'edge Name: source --> target' |
| `E0093` | A 'graph import' scope is a dotted package name |
| `E0094` | Expected a wire ('provider --> consumer') or an edge rule here |
| `E0095` | '*' must be the only item in a payload |
| `E0096` | A rule payload lists names without aliases |
| `E0097` | `return tail` needs a function call |
| `E0098` | An edge rule's patterns name modules under this archwire.jac; 'any' is not a pattern |
| `E0099` | Wiring blocks are written 'graph import'; 'impl import' was removed |

### Parser Warnings

| Code | Message |
|------|---------|
| `W0060` | A string on its own does nothing. Docstrings go before the declaration, not inside the body |
| `W0063` | JSX spread `{...expr}` is JS-idiomatic. Prefer `{**expr}` in Jac. |

### Lexer Errors

| Code | Message |
|------|---------|
| `E0100` | Unterminated string literal |
| `E0101` | Unterminated block comment |
| `E0102` | Unterminated f-string |
| `E0104` | Unexpected end of JSX content |
| `E0105` | Unexpected character: '{ch}' |
| `E0106` | Unexpected character in JSX tag: '{ch}' |
| `E0107` | Lexer stuck at EOF in mode {mode} |
| `E0110` | Unsupported escape sequence '\N{...}' |

---

## Type Errors (E1xxx)

Emitted by the type checker and type evaluator.

### Assignment / Return Mismatches

| Code | Message |
|------|---------|
| `E1001` | Cannot assign {actual} to {expected} |
| `E1002` | Cannot return {actual}, expected {expected} |
| `E1003` | Return type annotation required when function returns a value |
| `E1004` | Function '{name}' declared return type {ret_type} but may implicitly return None |

!!! tip "`E1001`/`E1002` with `any` on the right-hand side"
    A common trigger for `E1001` and `E1002` is Jac's strict gradual-typing rule: in `.jac` source, an `any` value cannot silently flow into a declared non-`any`, non-`object` destination. Ways to clear it -- type the source (e.g. `has reports: list[T]` on a walker, `.pyi` stub on a Python utility), drop the annotation (`x = src()` makes `x` inferred-`any`), annotate `any` explicitly (`x: any = src()`) and narrow before downstream use, or re-type at the use site with the [`as` cast](language/operators.md#10-the-as-cast-operator) (`src() as list[T]`) when you know more than the checker. See [The `any` Type and Gradual Typing](language/types-and-values.md#the-any-type-and-gradual-typing).

### Operator Errors

| Code | Message |
|------|---------|
| `E1010` | Operator "{op}" not supported for type "{type}" |
| `E1011` | Unsupported operand types for {op}: {left} and {right} |
| `E1110` | Operator "{op}" not supported between types "{left}" and "{right}" (comparison operators) |
| `E1124` | Membership test "{op}" over an operand with no static type ("{type}"); native code cannot answer it |
| `E1126` | Integer literal {value} does not fit in {type} (range {min}..{max}) |
| `E1127` | Cannot implicitly convert {src} to {dest}; the conversion is not value-preserving |
| `E1128` | Operands of '{op}' have no common fixed-width type ({left} and {right}) |
| `E1129` | Unary minus on unsigned type {type} |
| `E1130` | Float literal {value} overflows {type} (largest finite magnitude {max}) |
| `E1160` | Operator "{op}" has a possibly-None operand of type "{type}" |

!!! tip "Fixing `E1126`-`E1130` (fixed-width numerics)"
    The ten sized types (`i8`..`u64`, `f32`, `f64`) convert implicitly only along the value-preserving lattice (widening, unsigned into a strictly wider signed type, exactly-representable ints into `f32`, any int-kind into `f64`, `f32 -> f64`). `int` and `float` are in that lattice rather than beside it: `int` is the signed 64-bit machine integer and behaves as `i64`, `float` is binary64 and behaves as `f64`, so `u64 -> int` needs the same cast `u64 -> i64` does. `E1126`: the literal is out of range -- use a wider type or spell the modular result with `T.wrap(x)`. `E1127`: cast at the boundary with the checked `T(x)` (raises `OverflowError` out of range) or widen the destination; extern `i32`/`u64` parameters need the cast from a plain `int`. `E1128`: neither operand widens into the other -- cast one side so the operation's width and sign are explicit. `E1129`: negate in a signed type (`-i64(x)`) or use `wrapping_neg(x)`. `E1130`: the literal is past what the target float can represent and would arrive as `inf` -- widen the type or write a value it can hold; precision loss inside the range is accepted. See `jac guide jac-types` and [Fixed-width semantics](language/types-and-values.md#fixed-width-semantics).

!!! tip "Fixing `E1124` (membership over an untyped operand)"
    `E1124` fires on natively lowered code when the container operand of an `in` / `not in` comparison has no static type at all -- typed `any`, or left unannotated and never inferred. Every container answers `in` from its own layout, and native code has no dynamic-dispatch tier to fall back on, so the operand must carry a static type by the time the comparison is reached. Annotate the operand with the container it actually holds (`list[Tag]`, `dict[str, int]`, `set[str]`), or bind it to a directly-typed local first, so its layout reaches the comparison. The error blocks codegen.

!!! tip "Fixing `E1160` (a possibly-None operand)"
    `E1160` fires when an operand of an arithmetic, bitwise, or shift operator (`+`, `-`, `*`, `/`, `//`, `%`, `**`, `&`, `^`, `<<`, `>>`, `@`), in plain or augmented form, has type `T | None` and no guard has narrowed the `None` away. The None case has no such behavior and would raise `TypeError` at runtime, so the checker rejects it the same way it rejects attribute access on an un-narrowed optional (`E1099`). Guard the value first: `if x is not None { ... }`, an early `return` / `raise` on the None case, or a `x if x is not None else default` fallback. Equality (`==`, `!=`) and `is` / `is None` checks operate on the optional directly and are never flagged.

### Iterability / Callable

| Code | Message |
|------|---------|
| `E1020` | Cannot unpack non-iterable {type} |
| `E1021` | Type "{type}" is not iterable |
| `E1022` | Type {type} is not iterable (no \_\_iter\_\_ method) |
| `E1023` | Type "{type}" is not callable |

### Attribute Access

| Code | Message |
|------|---------|
| `E1030` | Type "{base_type}" has no attribute "{attr}" |
| `E1031` | Cannot access attribute "{attr}" for type "{type}" |
| `E1032` | Type is Unknown, cannot access attribute "{attr}" |
| `E1033` | Member "{member}" not found on type "{type}" |
| `E1034` | Cannot perform assignment comprehension on type "{type}" |
| `E1035` | Type "{src}" is not assignable to type "{dest}" |
| `E1036` | Generic type "{type}" requires explicit type arguments |

### Subscript / Await

| Code | Message |
|------|---------|
| `E1040` | Type "{type}" is not subscriptable |
| `E1041` | Type "{type}" is not awaitable |
| `E1044` | Cast target is not a type: "{type}" |

### Function Call Errors

| Code | Message |
|------|---------|
| `E1050` | Not all required parameters were provided in the function call: {params} |
| `E1051` | Too many positional arguments |
| `E1052` | Named argument '{name}' does not match any parameter |
| `E1053` | Cannot assign {actual} to parameter '{name}' of type {expected} |
| `E1054` | No matching overload found for the function call with the given arguments |
| `E1055` | No matching overload found for method "{method}" with the given arguments |
| `E1056` | Positional only parameter '{name}' cannot be matched with a named argument |
| `E1057` | Parameter '{name}' already matched |

### TypeVar Errors

| Code | Message |
|------|---------|
| `E1060` | TypeVar "{name}" must be assigned to a simple variable |
| `E1061` | TypeVar name "{name}" must match the assigned variable name "{var}" |
| `E1062` | TypeVar "{name}" is already in use by an outer scope |
| `E1063` | TypeVar() requires a string literal as the first argument |
| `E1064` | TypeVar requires at least two constrained types |
| `E1065` | Type variable "{name}" has no meaning in this context |

### Callable Type Errors

| Code | Message |
|------|---------|
| `E1070` | Callable requires at least one type argument for return type |
| `E1071` | First argument to Callable must be a list of types or ellipsis |
| `E1072` | Callable requires a return type as second argument |
| `E1073` | Callable accepts only two type arguments: parameter types and return type |

### Variance Errors

| Code | Message |
|------|---------|
| `E1080` | Contravariant type variable cannot be used in return type |
| `E1081` | Covariant type variable cannot be used in parameter type |

### C Interop Errors

Emitted by the type checker for [C library](language/native-pathway.md#c-library-interop) declarations and their uses. They block native codegen.

| Code | Message |
|------|---------|
| `E1150` | Field '{field}' of foreign struct '{name}' {reason} |
| `E1151` | Opaque C type '{name}' has no known size, so it cannot be {use} |
| `E1152` | {what} needs C plain data, not {type} |
| `E1153` | C data symbol '{name}' {reason} |
| `E1154` | addressof() takes a C data symbol, not {what} |
| `E1155` | C data definition '{name}' {reason} |
| `E1156` | A C string pointer is made from a string literal of bytes, not {what} |
| `E1157` | C variadic {what} |
| `E1158` | C function definition '{name}' {reason} |
| `E1159` | '{name}' is a borrowed scalar parameter; {what} |

A foreign struct field must be C plain data: a sized scalar, `int`, `float`, `bool`, another foreign struct (nested by value, never containing itself), `ptr[T]` / `ptr`, or a named-function callback (`E1150`). A bodiless `obj Name;` declares an opaque C type, usable only as `ptr[Name]` (`E1151`). `pin(value)`, `p.view(n)` and `&T` / `&mut T` clib parameters lay their payload out in C memory, so `T` needs a known size (`E1152`). `glob name: T;` in a C library import declares a C variable and `glob name: T = value;` defines one; a C object (foreign struct, opaque type or `list[T]` array) is used only by address (`E1153`), `addressof()` takes only such a symbol (`E1154`), a definition's initializer is a C constant, where `ptr(function)` is a named function's address for a `ptr` field such as a `PyMethodDef` entry and a sized integer array also takes a bytes literal, read as its little-endian elements (`E1155`), and `ptr[u8]("text")` takes a string literal (`E1156`). A C variadic function takes C scalars, pointers, `str` or `bytes` as extra arguments and no keyword parameters (`E1157`), and a `def` with a body in a C library import defines a C function whose parameters and result are C data, under a C symbol no other linked module declares with a different signature (`E1158`). Escaping a `PtrView` of C memory is `E1315`, and passing anything but a `Pinned[T]` to a `&mut Pinned[T]` parameter is an ordinary argument mismatch (`E1053`), as is `&mut x` for a `ptr[T]` parameter unless the callee is a C function and `x` is exactly `T` (then it lends x's address for the call). A Jac function's `&mut` parameter holding a scalar (a number, a bool or a pointer) is a value: assigning it, lending it on as `&mut p`, or passing it to a parameter the callee declares `&mut` would write only the function's copy, so each is `E1159`; return the new value or take a `ptr[T]` to storage the caller owns.

### Final Bindings

| Code | Message |
|------|---------|
| `E1135` | Cannot assign to '{name}': it is declared {kind} |
| `E1162` | 'Final' without a type needs a value to take its type from |

A `Final` field with no value is set exactly once, by the first write in its object's `init` or `postinit`; a second write, a write that a loop repeats, or a `postinit` write to a field the constructor already set is `E1135`. A bare `Final` takes its type from its value, so writing it with neither a type nor a value is `E1162`.

### Exception / Context Manager / Yield

| Code | Message |
|------|---------|
| `E1090` | Cannot raise {type} (not an exception type) |
| `E1161` | Cannot use {type} as an exception cause (not an exception type or None) |
| `E1164` | Cannot catch {type} (not an exception class) |
| `E1091` | Type {type} cannot be used in 'with' statement (no \_\_enter\_\_ method) |
| `E1092` | Type {type} cannot be used in 'with' statement (no \_\_exit\_\_ method) |
| `E1093` | Cannot yield {actual}, expected {expected} |
| `E1094` | Visit target must be a node type, got {type} |
| `E1095` | Field '{field}' declared 'postinit' is never assigned in {arch}.postinit |

### Connection Type Errors

| Code | Message |
|------|---------|
| `E1096` | Connection left operand must be a node instance |
| `E1097` | Connection right operand must be a node instance |
| `E1098` | Connection type must be an edge instance |
| `E1099` | Cannot access attribute "{attr}" for type "{type}"; attribute is missing from {missing} |
| `E1136` | Connection {side} operand is "{actual}", but edge "{edge_name}" declares its {side} endpoint as "{declared}" |
| `E1137` | Traversal origin is "{actual}", but edge "{edge_name}" declares its {side} endpoint as "{declared}", so this traversal can never match |
| `W2081` | Connection {side} operand is "{actual}", which cannot be checked against the {side} endpoint "{declared}" declared by edge "{edge_name}" |
| `W2082` | Traversal origin is "{actual}", which cannot be checked against the {side} endpoint "{declared}" declared by edge "{edge_name}" |

### mobUI-Project JSX Host Tags

Emitted by `JsxIntrinsicGuardPass` when a module of a `mobile` app (see [Mobile](plugins/jac-client.md#mobile)) uses a raw HTML host tag in JSX. The guard resolves every tag name in the enclosing scope; only **unresolved lowercase names** are treated as HTML host elements and rejected. Uppercase components and lowercase components that resolve to an in-scope symbol are allowed. `.jac` web-boundary files (but not `.native.jac` files, which target React Native) and modules outside the project root are exempt; the app's UI is an app fact stamped from the `[apps.<name>]` table that claims each module, never the process cwd.

| Code | Message |
|------|---------|
| `E1105` | JSX tag '<{tag}>' is not in scope in a mobUI project; use {suggestion} instead |

!!! tip "Fixing `E1105`"
    `E1105` fires only in the modules of a `mobile` app (`kind = "mobile"` on its `[apps.<name>]` table in `jac.toml`, or `[project] kind` in a single-app project). Replace the HTML tag with the suggested `@jac/mobui` primitive: `div`/`section`/`main` -> `View`, `span`/`p`/`h1`-`h6` -> `Text`, `button` -> `Pressable`, `input`/`textarea` -> `TextInput`, `img` -> `Image`, `ul`/`ol` -> `ScrollView`. If the lowercase name is meant to be a component, import it so it resolves in scope. Apps of every other kind are unaffected -- HTML tags remain valid there.

### JSX Children

Both apply to every **component** -- any ability whose return annotation names `JsxElement`, `JsxPage` or `JsxLayout`, including a union with one of them (`JsxPage` and `JsxLayout` are what a `pages/` route or layout module returns). That is the same predicate the client codegen uses to pick a component's call ABI, so a declaration these reject is exactly a declaration it would mis-lower. The runtime's own `__jac`-prefixed helpers are called directly rather than through the props protocol, and are not components.

A component receives JSX children only if it declares a parameter literally named `children`. The codegen destructures a component's declared parameter names out of `props` with no rest element, so children handed to a component that never declares them are discarded with no runtime signal -- the failure mode is a blank render with a clean `jac check`. A component whose single parameter is named `props` receives the object whole, so children arrive as `props.children` and are never dropped.

| Code | Message |
|------|---------|
| `W1053` | Component '{component}' declares no 'children' parameter, so the children passed here are discarded |
| `E1109` | Component '{name}' declares a 'props' bundle alongside other parameters; the bundle must be the only parameter |

!!! tip "Fixing `W1053`"
    Declare `children: any = None` on the component and render it (`<>{children}</>`, or nest it inside a wrapper element). If a component is not meant to take children, remove them from the call site instead. The one call site the checker cannot see is the generated `pages/` entry, which renders `app` with the route tree as its children (`createElement(app, null, <routes/>)`); the client build refuses an `app` that has no `children` parameter (a lone `props` also receives them) with the same explanation.

!!! tip "Fixing `E1109`"
    A parameter named `props` means the component is handed the whole call-site object, so it cannot coexist with another parameter. Written positionally the codegen emits `const {props, tone} = props`, which is not valid JavaScript and fails the bundle; written keyword-only it emits a positional signature the renderer never calls that way, so every other parameter silently keeps its default. Pick one convention: name the props you take (`def Card(title: str, tone: str)`), or take the bundle alone (`def Card(props: CardProps)`) and read the rest off it. Because `props` is now exclusive, a component that declares it always receives children as `props.children`, which is why `W1053` never fires on one.

### Ownership / Borrow Errors

Emitted by `OwnershipCheckPass` for `own`/`lin`/`imm`/`&`/`&mut` bindings and derived views and `in <handle> { }` region opens. See [Ownership & Borrowing](language/ownership-borrowing.md). On the native pathway the checker is one of the required analyses: it always runs there, and error-severity findings block native codegen -- a clean check is what makes the annotations trustworthy facts for lowering (see the [Ownership Fact Schema](../internals/ownership-checker-spec.md)). Whether diagnostics are *displayed* never changes generated code; builds with and without display are bit-identical.

| Code | Message |
|------|---------|
| `E1301` | Use of '{name}' after it was moved |
| `E1302` | Conflicting mutable borrow of '{name}' while another borrow is live |
| `E1303` | Cannot mutate '{name}' while a shared borrow of it is live |
| `E1304` | '{name}' is destroyed while still borrowed |
| `E1305` | Linear binding '{name}' is never consumed |
| `E1306` | Borrow of '{name}' escapes its scope |
| `E1307` | Reference to '{name}' escapes its region |
| `E1308` | '{name}' is not sendable across a concurrency boundary |
| `E1309` | Cannot mutate '{name}' through a deep-immutable `imm` binding |
| `E1311` | Cannot freeze '{name}': the value may be aliased |
| `E1313` | `flow for` does not allow {name} |
| `E1314` | `partition(n)` does not allow {name} |
| `E1315` | A view does not allow {name} |
| `E1316` | Cannot move '{name}' out of '{place}' without take() |
| `E1317` | Cannot move '{name}' out of the element '{place}' |
| `E1318` | Cannot call mutating method '{method}' through a shared borrow of '{name}' |
| `E1319` | Invalid {operation} place: {reason} |
| `E1320` | Cannot assign '{field}' through a shared borrow of '{name}' |
| `E1321` | Cannot write '{field}' while the borrow '{name}' reads through it |
| `E1322` | Call to '{callee}' may write '{field}' while the borrow '{name}' reads through it |
| `E1323` | Borrow '{name}' must start at a parameter, `self`, an `own` value or another borrow |

### Zero-RC Enforcement Errors

Emitted by `OwnershipCheckPass` only in **nogc-enforced** native modules (`jac build --native --memory nogc`, or a module matching a `jac.toml [memory]` pattern -- see [Zero-RC ownership compilation](language/native-pathway.md#zero-rc-ownership-compilation)). They make zero-RC ownership coverage a compile-time contract: every heap-typed contract position must be in the owned world, and each violation is a hard error that blocks native codegen. The `{provenance}` in every message states why the module is enforced (the CLI flag or the matching config pattern).

| Code | Message |
|------|---------|
| `E1401` | Heap-typed {position} '{name}' has no ownership state in a nogc-enforced module ({provenance}) |
| `E1402` | Owned value '{name}' is sealed into managed storage inside a nogc-enforced module ({provenance}) |
| `E1403` | Heap value '{name}' crosses implicitly out of a nogc-enforced module ({provenance}) |
| `E1404` | '{name}' is `any`-typed and could be heap-allocated in a nogc-enforced module ({provenance}) |
| `E1405` | Closure capture of '{name}' escapes its scope in a nogc-enforced module ({provenance}) |
| `E1406` | {name} ({provenance}) -- the message names the value, why it cannot enter the owned world (a borrow of `x`, an `imm` value, a place read, a retaining builtin) and the destination; the help names the idiom that fits (`own p` copy, `take(place)`, iterate by value, or a fresh value) |
| `E1407` | '{name}' raises {exc}, and the entry block does not handle it |
| `E1407` | '{name}' raises {exc}, and the entry block does not handle it |

### Type-Only Import Bindings

| Code | Message |
|------|---------|
| `E1131` | '{name}' is a type-only export of '{module}'{scope} and must be imported with `import type` |
| `E1132` | '{name}' was imported with `import type` and cannot be used as a value |

!!! tip "Fixing `E1131` (a type-only export reached by a plain import)"
    `E1131` asks whether the backend lowering *this* module leaves a runtime binding for the imported name. Two cases reach it. A TypeScript `interface` or `type` alias in a `.d.ts` (npm package or sibling declaration file) declares no runtime export in any codespace, so a plain import of one is always refused. A jac `type` alias is refused **only in client code**: the Python backend lowers an alias to a real runtime binding (a `TypeAliasType`, or a plain `UserId = int` for a distinct alias `type UserId := int`, which is what makes `UserId(raw)` a brand constructor), and only the client backend erases it -- so a plain import of an alias from a server module is correct and must stay that way. Where the error does fire, move the name to its own `import type from <module> { Name }` statement and leave the value imports from that module where they are. `declare class`, `declare enum`, and every jac archetype (`obj`, `class`, `node`, `edge`, `walker`, `enum`) have a runtime binding on both backends, so a plain import of one stays correct; a package with no declarations at all is a value import as before (`W1102` / `E1120`). The error blocks codegen. See [Type-Only Imports](language/types-and-values.md#type-only-imports-import-type).

!!! tip "Fixing `E1132` (a type-only binding used as a value)"
    An `import type` binding is registered with the checker and nothing else -- neither backend emits a runtime import for it -- so calling it, reading an attribute off it, passing it to `isinstance`/`issubclass`, decorating with it, inheriting from it, or assigning it reaches a name nothing binds. This holds on the server too: the `typing.TYPE_CHECKING` guard means a guarded `UserId(raw)` would be a `NameError`, not a brand. Annotations, `has` field types, return types, generic arguments, `as` casts, and `type` alias right-hand sides are type position and stay legal. If the name really is needed at runtime, import it with a plain `import from` instead, which requires that it actually has a runtime binding in the importing module's codespace. The error blocks codegen.

### Type Parameters

| Code | Message |
|------|---------|
| `E1163` | '{name}' is a type parameter and cannot be used as a value |

!!! tip "Fixing `E1163` (a type parameter used as a value)"
    A type parameter such as `T` in `def f[T: Exception](e: T)` names a type for the checker only; no backend binds it at runtime to the class it stands for. The Python backend drops a function's type parameters, so `return T`, `x = T`, `raise T`, `isinstance(e, T)` or `cast(T, v)` is a `NameError` when it runs, and inside a class `T` is a bare `TypeVar`, not the class. Annotations, `has` field types, return types, generic arguments, `as` casts and `type` alias right-hand sides are type position and stay legal, and so is a `comptime` parameter, which is a value. To use the class at runtime, pass it in: `def f[T: Exception](cls: type[T])`, then `raise cls()` or `isinstance(e, cls)`. Write `v as T` instead of `cast(T, v)`.

### Type Warnings

| Code | Message |
|------|---------|
| `W1036` | Generic type "{type}" used without type arguments, defaulting to "{type}[any]"; consider adding explicit type arguments |
| `W1037` | Explicit 'any' type annotation disables type checking here; consider a more specific type |
| `W1050` | Unknown intrinsic JSX element '<{tag}>' |
| `W1051` | Expression type could not be resolved (Unknown) |
| `W1052` | JSX component '{component}' uses an untyped props bag (`props: any`); its JSX props cannot be type-checked |
| `W1053` | Component '{component}' declares no 'children' parameter, so the children passed here are discarded |
| `W1310` | Region open on '{name}' has an empty body |
| `W1312` | Owned value '{name}' silently seals into managed storage |

---

## Import Warnings (W1xxx)

| Code | Message |
|------|---------|
| `W1100` | Module not found |
| `W1101` | Cannot import name '{name}' from module '{module}' |
| `W1102` | Imported name '{name}' from foreign-source module '{module}' typed as Any |
| `E1120` | Import of '{name}' from untyped external module '{module}' (no type declarations found) |
| `W1103` | '{name}' is ambient and does not need to be imported from '{module}' |
| `W1105` | Local module '{name}' shadows the npm package of the same name |

---

## Import Errors (E11xx)

Emitted by `StaticAnalysisPass` for refused `import from` items. All three block codegen. Only the from-import item form is refused: the module form (`import typing;` then `typing.Any`) stays legal.

| Code | Message |
|------|---------|
| `E1122` | 'Any' cannot be imported from 'typing' -- use jac's builtin `any` |
| `E1123` | '{name}' cannot be imported from 'typing' -- use the builtin `{remedy}` |
| `E1125` | '{name}' is ambient and cannot be imported from '{module}' |

!!! tip "Fixing `E1122` (importing `Any` from typing)"
    Jac has its own `any` and will not carry an aliased twin: the two spell the same type, so a second name for it is redundant. Drop `Any` from the import list (remove the import when it was the only name) and write the lowercase keyword instead -- `x: any`, `dict[str, any]`. If you need the runtime `typing.Any` object itself (reflection over annotations, not an annotation), reach it in module form: `import typing;` then `typing.Any`.

!!! tip "Fixing `E1123` (deprecated typing aliases)"
    Fires for the six deprecated typing aliases of builtins: `Dict` -> `dict`, `FrozenSet` -> `frozenset`, `List` -> `list`, `Set` -> `set`, `Tuple` -> `tuple`, `Type` -> `type`. The alias and the builtin spell the same type, and jac subscripts the builtin directly, so the alias buys nothing and costs an import. The `as`-renamed form (`List as L`) is refused too. Drop the name from the import list and write the builtin instead -- `list[int]`, not `List[int]`.

!!! tip "Fixing `E1125` (importing an ambient name)"
    Jac provides a curated set of typing constructs in every module's scope, so importing one is a second spelling of the same binding -- and when the source is `typing`, the import alone keeps the module off the native pathway. The ambient set (defined in `compiler/types/typing_ambient.pyi`) is: `Annotated`, `AsyncIterable`, `AsyncIterator`, `Awaitable`, `Callable`, `ClassVar`, `Coroutine`, `Generic`, `Iterable`, `Iterator`, `Literal`, `Mapping`, `MutableMapping`, `MutableSequence`, `Protocol`, `Sequence`, `TypeVar`. Each name is refused both from `typing` and from its real home module (`collections.abc` for the collection ABCs). Drop the name from the import list and keep writing it as before -- generated code re-imports ambient names automatically, so runtime annotation introspection still works. Binding a different local name on purpose stays legal: the `as`-alias form (`Callable as Cb`) is exempt. In the compiler's own bootstrap-compiled modules and the ambient-provider modules the finding downgrades to the advisory `W1103`.

---

### Project Wiring (archwire.jac)

See [Project Wiring](wiring.md).

| Code | Message |
|------|---------|
| `E1141` | '{module}' is not a project module, so it cannot be a wire's provider |
| `E1142` | '{module}' cannot be a wire's consumer: {detail} |
| `E1143` | A wire cannot connect '{module}' to itself |
| `E1144` | Import of '{module}' is written in '{consumer}'; under archwire.jac it is a wire |
| `E1146` | '{name}' is wired into '{consumer}', which never uses it |
| `E1147` | '{name}' is declared into '{consumer}' by a '-->' wire, but '{consumer}' does not write that import where it runs |
| `E1148` | '{module}' is a variant of '{base}', so it cannot be a wire's provider |

### Unresolved Names

| Code | Message |
|------|---------|
| `E1145` | Cannot import name '{name}' from Jac module '{module}': it defines no such name |

`E1145` is reported when a module imports a name that the Jac module it binds to does not define. The checker reports it when the source is a parsed `.jac` module whose names are closed: it defines no module-level `__getattr__`, has no `include` or `*` import that could supply more names, calls no `globals()`, `vars()` or `exec()` that could add one at load, has no platform variant (`name.linux.jac`), and is not part of the Jac toolchain, which Python's import system may resolve differently. The import must also have to bind, so it is not `import type`, comptime, or inside a `try` whose handler catches more than `ModuleNotFoundError`. Loading such a module raises `ImportError` at run time, and native lowering, which reads the same symbol table, has nothing to bind the name to (every use of it used to lower to a null value, so a glob initializer received NULL and the binary crashed at load). When the checker cannot rule the name out, it reports the `W1101` warning instead: a Python source can create names at run time, an open namespace can answer any name, and native lowering supplies the `os`, `random` and `struct` functions it intercepts.

## Semantic Errors (E2xxx / W2xxx)

Emitted by static analysis and declaration-implementation matching passes.

### Static Analysis

| Code | Message |
|------|---------|
| `E2001` | Name '{name}' in an except clause is not defined |
| `W2001` | Name '{name}' may be undefined |
| `W2002` | Unreachable code detected |
| `W2003` | '{name}' is defined but never used |

### Semantic Errors

| Code | Message |
|------|---------|
| `E2004` | Non default attribute '{name}' follows default attribute |
| `E2005` | Missing "postinit" method required by uninitialized attribute(s) |
| `W2006` | '@classmethod' decorator is not recommended in '{kind}' definitions |
| `W2007` | '@staticmethod' is not supported in '{kind}' definitions |
| `E2008` | Invalid target for context update: {target} |
| `W2029` | '@{decorator}' is not recommended in '{kind}' definitions -- use native property syntax |

`W2029` covers the Python property decorators -- `@property`, and the same-object
`@x.getter` / `@x.setter` / `@x.deleter` -- in favour of [native property
syntax](language/functions-objects.md#5-properties-and-encapsulation):

```jac
obj Account {
    has _balance: float = 0.0,
        balance: float {
            getter -> float { return self._balance; }
            setter(value: float) { self._balance = value; }
        }
}
```

`jac check --lint --fix` rewrites the decorator form automatically
([`property-to-native`](#lint-rules-w3xxx-e3xxx)). As with `W2006`/`W2007`, a
Python-compat `class` is exempt. A cross-object `@Base.x.setter` extends a parent's
property and has no direct native form, so it is not reported.

### App entry boundaries

`AccessCheckPass` checks imports across declared app entries. As with `E2038`/`W2038`, `[check] enforce_access` selects errors or warnings.

| Code | Message |
|------|---------|
| `E2039` / `W2039` | A consumer accesses a private declaration through another app's entry |

An app's walkers and `def:pub` functions form its public boundary. Other declarations reached through that entry are private. Ordinary helper imports inherit the selected app's context; they do not belong to a global shared layer or acquire ownership from their directory. See [Workspaces & Apps](apps.md).

### Declaration-Implementation Matching

| Code | Message |
|------|---------|
| `E2009` | Implementation could not be matched to a declaration |
| `W2010` | Abstract ability {name} should not have a definition |
| `E2011` | Parameter count mismatch for ability {name} |
| `E2012` | From the declaration of {name} |
| `E2013` | Parameter name mismatch: declaration has {decl_name} but implementation has {impl_name} |
| `E2030` | Type parameter mismatch: declaration has [{decl_params}] but implementation has [{impl_params}] |
| `E2087` | '{name}' is declared but never implemented |

### Project Wiring (archwire.jac)

| Code | Message |
|------|---------|
| `E2088` | 'graph import' is only valid in a file named archwire.jac |
| `E2089` | archwire.jac declares wiring only; this {kind} does not belong here |
| `E2090` | '{provider} --> {consumer}' is not permitted by any edge rule |
| `E2091` | '{name}' is not admitted across '{provider} --> {consumer}' by {rules} |
| `E2092` | Edge rule '{name}' is declared more than once |
| `E2093` | archwire.jac has syntax errors, so the wiring for '{consumer}' may be incomplete |
| `E2094` | Import of '{module}' inside '{scope}' is written in '{consumer}'; under archwire.jac it is a scoped wire |
| `E2095` | Import '{module}' names a module of this package by a bare path; import it as '{qualified}' |
| `E2096` | '{module}' is not exported by the package '{package}' |
| `E2097` | '{name}' is not a module under this archwire.jac, so {what} names nothing |
| `E2098` | Edge rule '{name}': {what} matches no module |
| `E2099` | '{provider} --> {consumer}' crosses from top-level package '{source}' into '{target}', and no rule admits it; add `{rule}` |
| `E2100` | Edge rule '{name}': the bare '*' {side} states no architecture |

### JSX Slot Body Rules

Emitted by `ViewLowerPass` when a `{...}` JSX slot's statement-template body violates the body-shape rules. See the [components tutorial](../tutorials/fullstack/components.md#jsx-slots-control-flow-as-children) for the underlying model.

| Code | Message |
|------|---------|
| `E2019` | A JSX slot renders template content and cannot 'return' a value. Use 'skip;' for slot early-exit, or move the value-producing expression outside the JSX slot. |
| `E2020` | Bare 'return;' is not allowed inside a JSX slot -- it reads like it exits the enclosing function, but a slot body is an inlined IIFE. Use 'skip;' for slot early-exit. |
| `E2021` | '{kw}' is not allowed inside a '{loop}' loop in a JSX slot. Use 'continue' to skip an iteration, or 'skip;' to exit the whole slot. |
| `E2022` | 'finally' is not allowed on a 'try' that has an 'awaiting' clause. The dispatched-but-not-joined window and finalization semantics are ambiguous together; move cleanup into an explicit mount/unmount hook or drop one of the clauses. |
| `E2023` | Redundant '{...}' slot wrapping inside a JSX slot body -- slot bodies are already in slot mode. Drop the outer braces: write '`<kw>` ... { ... }' directly instead of '{`<kw>` ... { ... }}'. |
| `E2024` | 'has' is not allowed inside a JSX slot body. A slot body is a statement template that re-runs on every render; declaring reactive state there would compile to a conditional 'useState' and violate React's rules of hooks. Declare 'has'-fields at the component scope (the enclosing 'def -> JsxElement' body). |
| `E2025` | A 'has'-field of type 'Ref[...]' must be constructed with an initializer: write '= Ref()' for a DOM ref, or '= Ref(initial)' for a value ref. It lowers to React's 'useRef', so a bare declaration has no ref object to hold -- '.current' would never be defined. This mirrors how every other 'has'-field carries a value. |
| `E2027` | Endpoint clause ': Src --> Tgt' is only valid on an 'edge' archetype, not on {arch_type} '{name}' |
| `E2086` | Edge '{name}' declares no endpoints, so every traversal through it widens to 'any' |
| `E2084` | An expression without a trailing ';' is only treated as an implicit return when it is the final statement of a function, ability, or lambda body. |
| `W2019` | 'while' loop in a JSX slot renders JSX without a 'key' attribute -- add 'key=' so siblings keep their identity across re-renders. |
| `W2020` | 'awaiting' is not yet implemented on the '{target}' target -- the 'awaiting' clause body will be ignored at runtime. Only the 'cl' (react/preact) target currently lowers 'awaiting' to a Suspense fallback. |
| `W2021` | 'for' loop in a JSX slot renders JSX without a 'key' attribute -- annotate one child element with 'key=' so iteration siblings keep their identity across re-renders. |

---

## Lint Rules (W3xxx, E3xxx)

Emitted by `jac check --lint`. Rules can be configured in [`jac.toml`](config/index.md#checklint). The kebab-case name in brackets is used for `jac.toml` configuration.

| Code | Rule Name | Message | Group |
|------|-----------|---------|-------|
| `W3001` | `staticmethod-to-static` | @staticmethod should use 'static' keyword | default |
| `W3002` | `combine-has` | Consecutive 'has' declarations can be combined | default |
| `W3003` | `combine-glob` | Consecutive 'glob' declarations can be combined | default |
| `W3004` | `init-to-can` | '{name}' should use Jac keyword | default |
| `W3005` | `remove-empty-parens` | Empty parentheses can be removed | default |
| `W3007` | `hasattr-to-null-ok` | hasattr() should use null-safe access | default |
| `W3008` | `simplify-ternary` | Ternary can be simplified | default |
| `W3009` | `remove-future-annotations` | 'from \_\_future\_\_ import annotations' is unnecessary | default |
| `W3010` | `fix-impl-signature` | Implementation signature does not match declaration | default |
| `E3012` | `no-print` | Calling print() is disallowed by rule | all |
| `W3013` | `remove-redundant-semi` | Unnecessary semicolon | default |
| `W3020` | `unnecessary-pass` | Unnecessary 'pass' in non-empty body | default |
| `W3021` | `unnecessary-else-after-return` | Unnecessary 'else' after 'return' | default |
| `W3022` | `nested-if-to-elif` | Nested 'if' in 'else' can be 'elif' | default |
| `W3023` | `simplify-return-bool` | `if cond return True else return False` can be simplified to `return cond` | default |
| `W3024` | `repeated-condition` | Repeated condition in if/elif chain | default |
| `W3025` | `identical-branches` | Identical if/else branches -- the else is redundant | default |
| `W3030` | `too-many-params` | Function has {count} parameters (threshold is {threshold}) | default |
| `W3035` | `is-with-literal` | Use '==' instead of 'is' when comparing to a literal | default |
| `W3036` | `mutable-default` | Mutable default argument '{type}' -- use None and assign inside the function | default |
| `W3037` | `unnecessary-none-return` | Unnecessary '-> None' return type annotation on '{name}'; functions without a return statement implicitly return None | default |
| `W3038` | `usestate-to-has` | useState hook for '{name}' can be replaced with `has {name}: {type} = {init}` | default |
| `W3039` | `getattr-to-null-ok` | getattr(obj, 'attr', None) should use null-safe access | default |
| `W3040` | `filter-compare-tautology` | Filter comparison '{name} == {name}' is always true | default |
| `W3041` | `stale-has-read` | Reactive `has` field '{name}' is read after being assigned in the same `can with entry` block | default |
| `W3042` | `map-lambda-to-comprehension` | `.map(lambda x -> any { return <jsx>; })` can be replaced with comprehension syntax | default |
| `W3050` | `strip-comments` | Comment can be removed | all |
| `W3051` | `strip-docstrings` | Docstring can be removed | all |
| `W3053` | `remove-wired-import` | Import of '{name}' from '{module}' is already provided by archwire.jac (fix only: `jac check` reports it as `E1144`) | default |
| `W3054` | `remove-dead-import` | Import of '{name}' from '{module}' is neither wired nor read | default |
| `W3055` | `separate-impls` | Body of '{name}' belongs in a separate impl | all |
| `W3056` | `impls-in-annex` | impl '{name}' belongs in an annex inside an impl folder (or: Annex '{file}' belongs inside an impl folder) | all |

> **all group**: `strip-comments`, `strip-docstrings`, `separate-impls` and `impls-in-annex` are on under `select = ["all"]` and off under `["default"]`. The first two delete comments and docstrings (`strip-docstrings` also deletes a string written as a statement inside a body); `separate-impls` moves bodies into `impl` blocks, and `impls-in-annex` moves those blocks into an annex inside an impl folder. Each can be named explicitly or listed in `ignore`; see the [config reference](config/index.md#checklint).

---

## Codegen Errors (E5xxx / W5xxx)

Emitted during code generation, formatting, and native compilation.

### JCIR Generation

Emitted while lowering the unitree into the compact codegen IR container (`JcirGenPass`) that the Python-bytecode backend compiles.

| Code | Message |
|------|---------|
| `E5001` | String literal imports are only supported in client-placed imports |
| `E5002` | {import_type} imports are only supported in client-placed imports |
| `E5003` | Archetype has no body. Perhaps an impl must be imported. |
| `E5004` | Abstract ability {name} should not have a body |
| `E5005` | Ability has no body. Perhaps an impl must be imported. |
| `E5006` | Invalid pipe target |
| `E5007` | Binary operator {op} not supported in bootstrap Jac |
| `E5008` | Invalid attribute access |
| `E5010` | Spawn expressions must include a walker constructor on one side |
| `E5011` | Expected expression in spawn argument |
| `E5012` | Expected main module to be a Module node |
| `W5013` | Both sides of spawn look like walker instantiations; defaulting to right-hand |
| `W5014` | Walker spawn has more positional arguments than fields |

### Native Compilation

| Code | Message |
|------|---------|
| `E5020` | Native compilation failed: {error} |
| `W5021` | C library not found: {path} |
| `W5022` | Failed to load C library '{path}': {error} |
| `E5026` | Symbol collision during native link: '{symbol}' is defined in both '{existing_module}' and '{new_module}' |

### Layout Pass

| Code | Message |
|------|---------|
| `E5030` | Cannot compute C3 MRO for {name}: inconsistent hierarchy |
| `W5031` | obj '{arch}' field '{field}' has no type annotation |
| `W5032` | obj '{arch}' field '{field}' has type '{type}' which is not layout-compatible |

### Bytecode Generation

| Code | Message |
|------|---------|
| `E5040` | Unable to find AST for module {path} |
| `E5041` | Length mismatch in import names |
| `E5042` | Length mismatch in async for body |

### Formatter / Comment Injection

| Code | Message |
|------|---------|
| `W5050` | Comment could not be placed precisely; emitting near end of formatted output |
| `E5051` | Formatter displaced {count} comment(s) to end of file -- refusing to save |

### Native IR Generation

| Code | Message |
|------|---------|
| `E5114` | `return tail` cannot be a guaranteed tail call: {reason} |

### Client Code Generation

| Code | Message |
|------|---------|
| `E5080` | Argument '{name}' for server function '{func}' is given both positionally and by keyword |
| `E5081` | Unknown client framework '{framework}' |
| `E5082` | Client code imports '{name}' from '{module}', but '{name}' has no client-side presence |
| `E5084` | Client code uses '{name}' from bare import '{module}', which resolves to no client-reachable module |
| `E5086` | Client code emits '{name}', which has no binding in the client bundle |
| `E5087` | App kind '{kind}' has no server, but '{name}' needs one ({reason}) |
| `E5101` | Client codegen emitted '{name}', which the module never binds |

`E5082` fires when a plain client import references a server symbol that does not bridge: exposed endpoints (`def:pub` / `def:protect`, `walker:pub` / `walker:protect`) bridge automatically over RPC, while plain and `:priv` declarations are private. Mark the symbol `:protect` (authenticated) or `:pub` (anonymous), pin it (or its module) `"client"` via `[placement.pins]`, or move it into client code.

`E5084` is the bare-import sibling. A bare name resolves across the module universe in a fixed order -- a local Jac module first, then a name declared in jac.toml `[dependencies.npm]` or owned by the active framework (`react`, `react-dom`, ...), then a Python module the importing file can import, and only then whatever is merely installed under `.jac/client/node_modules` -- so `import from react { useRef }` works unquoted, while a transitive npm package that shares a name with a Python module (`dotenv`, `argparse`) never captures that import. When the name resolves to none of the client-reachable worlds, placement pins the import server-side, the bundle never binds the symbol, and the page would fail at runtime with a ReferenceError -- so client use fails the build instead. Install or declare the package in `[dependencies.npm]` (or quote the module to pin the npm form), or keep the use server-side behind a `def:pub` endpoint. Annotation-only uses do not fire it, since ES output erases type annotations; imports whose uses are all server-side prune silently as before.

`E5086` covers the same failure for a *module's own* declarations rather than its imports. The bundle carries what is placed in the client codespace, plus `def:pub` endpoints, which are bound to a generated client-side forwarder that calls them over RPC. Anything else named by client code -- a function pinned `"server"` via `[placement.pins]`, a glob kept server-side -- would emit as a bare identifier that resolves to nothing. That is a guaranteed `ReferenceError` at module load, so it fails the build at the seam that produces the artifact. Give the element client presence (drop the pin, or make it `def:pub`), or keep the use out of client code.

`E5101` is the backstop under all of the above, and it checks the finished artifact rather than the reasoning that produced it. After the client module is emitted, every identifier it references is matched against the module's own declarations, its imports, its parameters, and the ambient surface a browser provides (the same `js_globals` / `dom_types` stubs `jac check` resolves client-tier names against). What is left over is then narrowed to names the compiler itself resolved in Jac: a name with a symbol, emitted with nothing to bind it, is a `ReferenceError` on first use with `jac check` green and the build exiting 0. Give the name client presence (declare it, import it, or make it a `def:pub` endpoint so it bridges); reach a host global the compiler does not know about through `globalThis` so the intent is explicit; and if neither applies, a lowering dropped a binding it owed, which is a compiler bug worth reporting with the source line. Declarations count wherever they appear in the module rather than per scope, so the check never fires on a name that is bound somewhere. A name that resolves to nothing in Jac either is still presumed to be an undeclared ambient global and is not reported here -- requiring those to be declared is tracked separately.

`E5087` fires when an app whose kind has no server contains code that needs one: root access, an FFI extern, or a Python import whose bindings are used at value level. A `js-package` ships as an npm tarball with nothing serving `/function/<name>`, so server placement there could only fail at runtime inside a `fetch` that has no route to reach. Annotation-only and `import type` uses stay silent, on the same criterion `E5084` uses. Drop the server dependency, or give the app a `kind` that has a server.

### Workspace Boundaries

Emitted by the driver and the boundary passes from the app facts of a workspace (see [Workspaces & Apps](apps.md)). All but `E5105` block codegen.

| Code | Message |
|------|---------|
| `E5104` | App dependency cycle: {cycle} |
| `E5105` | Variant '{variant}' disagrees with '{base}' on '{name}': {detail} |
| `E5106` | App '{consumer}' bridges to '{name}', which is private to app '{provider}' |
| `E5108` | App '{consumer}' imports '{name}', a {kind} owned by app '{provider}'; nodes and edges never cross an app boundary |

`E5104`: apps bridge to their providers over the wire and providers boot first, so the app graph has to be a DAG. It is reported on the import that closes the cycle. Break it by moving the code both apps need into a shared module, or by folding one of the apps into the other.

`E5105`: a `.native.jac` variant stands in for its sibling module on a mobile app's native platforms (android / ios), so the two have to expose the same public surface -- the same names, the same kinds of declaration, the same parameters and annotations, the same `has` fields. Bring the variant's declaration in line with the base module, or remove it from both. Reported on the variant, once per disagreement.

`E5106`: an app's bridge surface is its exposed declarations (`:pub` or `:protect` functions and walkers); plain and `:priv` declarations are private to the app's own server. Mark the element `:protect` or `:pub` in the provider app, or move it into shared code if both apps need it in-process.

`E5108`: a node or edge lives in the graph of the app that owns it, so another app cannot construct or hold one. Spawn one of the provider's walkers and work with what it reports, or move the type into shared code as an obj. An `obj` or `enum` imported across the boundary mirrors locally as a boundary type instead.

A bridged call is a coroutine in every context -- server-to-app as much as client-to-server -- so a missing `await` at a cross-app seam is the ordinary `E1042`.

---

## Client Codespace Warnings (W6xxx)

### Cross-Codespace Portability

Emitted by `CapabilityCheckPass` when code uses JS-specific surface instead of Jac's common primitives, which work across all codespaces (Python, JS, native).

| Code | Message |
|------|---------|
| `W6001` | Use of JS-specific global '{name}' -- use '{alternative}' for cross-codespace portability |
| `W6002` | Use of JS-idiomatic method '.{method}()' -- use '{alternative}' for cross-codespace portability |
| `W6003` | Use of JS-specific keyword '{name}' -- use '{alternative}' for cross-codespace portability |
| `W6004` | Use of JS-specific property '.{prop}' -- use '{alternative}' for cross-codespace portability |

### RPC Boundary

| Code | Message |
|------|---------|
| `W6005` | Client call to server endpoint '{func}' passes function-typed parameter '{param}' -- functions cannot cross the RPC boundary |

A `def:pub` function in a server-placed module is an HTTP endpoint whose arguments serialize over the wire, so a function-typed argument cannot cross it. Shared client-side logic should drop `:pub` so it is placed in the browser with its callers.

### Placement Boundary

| Code | Message |
|------|---------|
| `W6006` | Mutable glob '{name}' is emitted into both the server and the client -- each side gets an independent copy (state fork) |
| `W6007` | Client code uses server-placed function '{name}' as a value -- function values cannot cross the placement boundary |
| `W6009` | Client binding for server endpoint '{name}' is async: it hands back a Promise where the server function hands back '{ret}' |

`W6006`: dual emission duplicates *state*, not just code -- server writes and client writes land in different copies of the glob. Home the glob with its writers by pinning it (or its module) in `jac.toml` -- `[placement.pins] "mod.the_glob" = "server"` (or `"client"`) -- or bridge reads through a `def:pub` accessor.

`W6007`: the value-flow generalization of `W6005`. A function reference that flows into client-side data (stored in a container, returned, or passed along as an argument) needs client presence. A `def:pub` endpoint gets that presence automatically, through a generated client-side forwarder, so this fires only where no forwarder is possible -- a function with no endpoint access, or one pinned server. Drop the pin, or restructure so the client stores data instead of the function. The build-time form of the same fact is `E5086`. See [Placement](placement.md) for the full model.

`W6009`: the forwarder that gives a `def:pub` endpoint its client-side presence calls the endpoint over HTTP, so it is necessarily `async` and its result is a `Promise<T>` where the server function's is `T`. That is transparent where the result is awaited or ignored (a command handler, an event listener) and wrong where a plain value is required (a sort comparator, a reducer). Await the call, or drop `:pub` so the function is placed client-side and stays synchronous.

---

## Dev Loop and Client Runtime Errors (E7xxx)

Emitted at run time, not by `jac check`. The dev loop (`jac run --dev`) and the
`/cl/__error__` endpoint classify every failure the browser, the Vite dev server
or the client build reports, resolve it back to a Jac location through the
client source maps, and render it in the shape above. The 7-series is grouped by
*channel* rather than by compiler phase, so `E7005` carries the `codegen`
category while the rest carry `runtime`.

| Code | Message |
|------|---------|
| `E7001` | The module '{module}' has no export named '{name}' |
| `E7002` | Failed to resolve import '{name}' from '{importer}' |
| `E7003` | Uncaught {kind} in client code: {message} |
| `E7004` | Vite dev-server error: {message} |
| `E7005` | Client build failed: {message} |
| `E7006` | Client error could not be traced to Jac source: {message} |

`E7001` is the link error the browser raises when a module loads and the name a
value import asked for is not among its runtime exports. The usual cause is a
type-only export -- a TypeScript interface or type alias that lives in the
package's `.d.ts` and is erased before the module runs. Import it with
`import type`, or check the package's exports for the name's real spelling. The
location is the `.jac` import item itself, found through the compiled module's
column map.

`E7002` is a resolve failure the dev server raises before the browser ever runs
the module. The primary location is the importing `.jac` line; when the missing
name is a bare npm package, the diagnostic also carries a related location on
the `jac.toml` `[dependencies.npm]` table -- the package's own line when it is
declared, the table header when it is not, and the file itself when the table is
absent. `W1106` is the build-time sibling for the same fact and owns the
undeclared-package wording, which `E7002` reuses verbatim rather than
duplicating.

`E7003` is any error the browser threw with a stack. The topmost frame that maps
into a `.jac` file is the reported location; the raw JavaScript stack is kept on
the diagnostic so frames outside your sources are not lost.

`E7005` covers the client build failures that reach the dev loop as a bare
exception. Whenever the compiler emitted diagnostics of its own, those are
reported instead, with their real codes and locations.

`E7006` is the honest answer when nothing on disk claims the location the
browser reported -- a browser extension, a dependency with no source map, or an
artifact from a build that has since been replaced. The `file` field still names
the best-known Jac owner and the diagnostic carries an explicit
`unmapped_reason`; it is never silently empty.

---

## Internal Compiler Errors (E9xxx)

These indicate bugs in the compiler itself. If you encounter one, please [file an issue](https://github.com/jaseci-labs/jaseci/issues).

| Code | Message |
|------|---------|
| `E9001` | ICE: Pass {pass_name} -- {details} |
