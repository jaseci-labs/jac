---
name: jac-sv-endpoints
description: Expose functions and walkers as typed HTTP endpoints. Use for routes, response envelopes, uploads, and endpoint shape decisions.
---

A Jac server exposes two endpoint shapes. **Functions** (`def:pub` / `def:protect`) are the natural fit for full-stack RPC - the jac client calls them like local functions and the return type is the wire format. **Walkers** (`walker:pub`) are the docs' primary pattern for pure API services consumed over raw REST: `has` fields are the request body, `report` values are the response. Both live in `main.jac` or any plain `.jac` server module (server is the default placement). Streaming endpoints (`-> Generator`, SSE): `jac-sv-streaming`.

**Choose the shape by whether the endpoint walks: no `visit`, no walker.** A `walker:pub` whose only ability is one `can run with Root entry { ... report X; }` is a function in walker costume, and every caller pays the costume tax: `result.reports[0]` unwrapping instead of a typed return value, request params disguised as `has` fields, `report` bypassing return-type checking. Write it as a `def:pub` with a typed return instead - `root` binds identically (both shapes run in the caller's request context, so `root` / `root.shared` graph code moves over unchanged; verified against the serve runtime). Status probes, single-node CRUD, list queries, kick-off-a-job calls are all functions. Reserve `walker:pub` for endpoints that actually traverse: spawn, `visit` along edges, accumulate, report once.

Auth/visibility is per-declaration (canonical semantics in `jac-sv-auth`):

- **`def:pub` / `walker:pub`** - no auth required. Anonymous callers run on the shared guest graph (`root.shared`); a caller who *does* send a valid token runs on their own root.
- **`def:protect` / `walker:protect`** - JWT required; runs on the caller's own isolated root.
- **Plain `def` / `def:priv` (and plain `walker` / `walker:priv`)** - private: not an endpoint at all. Helpers stay helpers with no naming convention, and a plain walker is only ever spawned in-process. `jac fix access` rewrites code that relied on plain meaning authenticated.

## Function endpoints (RPC style)

Return types auto-serialize: node archetypes, primitives, `list[T]`, `dict`, `T | None`.

```jac
node Item {
    has title: str;
    has done: bool = False;
}

def:pub list_items() -> list[Item] {
    return [root -->][?:Item];
}

def:pub add_item(title: str) -> Item {
    return root ++> Item(title=title);
}

def:pub toggle_item(id: str) -> Item | None {
    for i in [root -->][?:Item] {
        if jid(i) == id {
            i.done = not i.done;
            return i;
        }
    }
    return None;
}
```

The find-by-`jid` loop (and why Python `id()` silently breaks) lives in `jac-sv-persistence` - same pattern for update/delete.

## Walker endpoints (REST style)

```jac
node Item {
    has title: str;
}

walker:pub add_task {
    has title: str;                       # request body field

    can create with Root entry {
        task = (root ++> Item(title=self.title)) as Item;   # ++> returns the connected node
        report {"id": jid(task), "title": task.title};   # response payload
    }
}
```

```bash
jac run --no-client api.jac         # API only, no frontend bundling (NOT --no_client)
curl -X POST http://localhost:8000/walker/add_task \
  -H "Content-Type: application/json" -d '{"title": "Write docs"}'
```

(The example is kept minimal to show the wire shape - by the shape rule above, an endpoint this simple belongs in a `def:pub`; a walker pays off once the body traverses.)

For typed report accumulation (`has reports: list[T] = [];`, exit-collector pattern), load `jac-walker-patterns` - it owns that pattern.

## REST surface

- `POST /walker/<name>` - spawn a walker; body maps onto `has` fields.
- `POST /function/<name>` - call a function; body maps onto parameters.
- `GET /docs` (Swagger), `/redoc`, `/openapi.json` - auto-generated; disable in prod with `[serve] docs_enabled = false`.
- `GET /graph` - live graph visualizer. `GET /healthz` (+ `/healthz/ready`, `/healthz/live`) - health probes.

Every response is wrapped in a standard envelope:

```json
{"ok": true, "type": "response",
 "data": {"result": <return value or executed walker>, "reports": [<report values>]},
 "error": null, "meta": {"extra": {"http_status": 200}}}
```

Errors flip `ok` to `false` and fill `error: {code, message}` (e.g. `UNAUTHORIZED` + `http_status: 401`). Returned archetypes carry `_jac_type` / `_jac_id` / `_jac_archetype` keys - wire bookkeeping that lets the jac client rehydrate real typed instances; raw REST consumers should read fields and ignore them. A walker in `result` carries its `has` fields only; the values it reported live in `data.reports` and are not repeated inside it.

## @restspec - custom methods and paths

Default is `POST` at the auto path. `restspec` and `APIProtocol` are ambient builtins; `HTTPMethod` needs an import:

```jac
import from http { HTTPMethod }

@restspec(method=HTTPMethod.GET, path="/users/{user_id}/orders")
walker:pub get_user_orders {
    has user_id: str;          # path parameter (matches {user_id})
    has status: str = "all";   # query parameter (GET)

    can fetch with Root entry { report {"user": self.user_id, "status": self.status}; }
}
```

Parameters are classified: **path** (name matches `{...}` in path) → **file** (`UploadFile` type) → **query** (GET) → **body** (other methods). `@restspec` works on `def :pub` functions too. `protocol=APIProtocol.WEBHOOK` / `WEBSOCKET` variants: see `jac-sv-deploy`.

A request key that can't be a Jac name (`from`, `class`, `async`, `hub.mode`) maps onto a renamed field with `params={"field_name": "request_key"}`: `@restspec(method=HTTPMethod.GET, params={"from_date": "from"})` binds `?from=...` to `has from_date`. OpenAPI and validation errors show `from`; a request sending `from_date` still binds.

## Choosing the status and reading the request

A walker or function can read the request it is serving and choose its HTTP status. Both come from one import:

```jac
import from http { HTTPMethod }
import from jaclang.server.exchange { current_request, respond }

@restspec(method=HTTPMethod.GET, path="/api/orders/{order_id}")
walker:protect get_order {
    has order_id: str;

    can fetch with Root entry {
        request = current_request();
        if request is None or request.header("x-workspace") != "main" {
            respond(status=403);
            report {"error": "Forbidden"};
        } else {
            report {"id": self.order_id, "path": request.path};
        }
    }
}
```

- `current_request()` returns a read-only view with `method`, `path`, `query`, `query_string`, `headers`, `header(name)`, `origin`, `link(path)` and `body`. It is `None` outside a request (a scheduled walker, `jac run`), so check it.
- `body` is the raw bytes the client sent, exactly as received, so a provider's signature can be checked over them (below). A `multipart/form-data` upload is not kept as bytes: its `body` is empty and its parts arrive as `UploadFile` parameters.
- `Authorization`, `Cookie` and `Proxy-Authorization` are not in the view; identity reaches the program through the framework, not through headers.
- `respond(status=..., headers=...)` records the answer's status (200 to 599) and extra headers; the report envelope stays the body and its `ok` follows the status. The server owns `Content-Type`, `Content-Length`, `Transfer-Encoding` and `Connection`. Outside a request it returns `False`.
- A refusal chosen with `respond` and then raised keeps that status, rolls the writes back and answers the exception's message; a crash after choosing a 2xx is still a 500.
- Any other exception answers 500 with a generic message (`Walker execution failed`, `Function execution failed`); its text and stack go to the server log only. A streaming call that raises after it has started still sends the exception's message in its final error frame.
- `respond` does not apply in webhook walkers or streaming responses yet.

Without `respond`, every finished walker answers 200, so a refusal reported as `{"error": ...}` reaches the client as a success.

A webhook from a provider that signs its own way (Shopify's base64 `X-Shopify-Hmac-Sha256`, a per-store secret) is verified in the endpoint over `body`:

```jac
import base64;
import hashlib;
import hmac;
import from http { HTTPMethod }
import from jaclang.server.exchange { current_request, respond }

glob SHOP_SECRETS: dict[str, str] = {};

@restspec(method=HTTPMethod.POST, path="/hooks/shopify/orders", envelope=False)
def:pub shopify_orders_hook -> str {
    request = current_request();
    if request is None {
        return "no request";
    }
    secret = SHOP_SECRETS.get(request.header("x-shopify-shop-domain") or "", "");
    expected = base64.b64encode(
        hmac.new(secret.encode(), request.body, hashlib.sha256).digest()
    ).decode();
    provided = request.header("x-shopify-hmac-sha256") or "";
    if not secret or not hmac.compare_digest(provided.encode(), expected.encode()) {
        respond(status=401);
        return "unverified";
    }
    return "ok";
}
```

## File uploads

```jac
import from jaclang.server.serving.datatypes { UploadFile }

glob storage: any = store();   # ambient builtin; local disk by default

walker:pub upload_doc {
    has file: UploadFile;      # classified as a multipart file param

    can save with Root entry {
        storage.upload(self.file.file, f"docs/{self.file.filename}");
        report {"ok": True};
    }
}
```

`UploadFile` buffers the whole body in memory; the server rejects request bodies over 100 MB (413). Keep uploads well under that, or stream large payloads through object storage directly.

S3 backends and `get_url` presigning: `jac-sv-deploy`.

## Pitfalls

- Mark an endpoint `async def:pub` when its body uses `await` (external API calls, LLM endpoints), so the result is awaited rather than handed back as an unresolved coroutine.
- Give every endpoint an explicit return type - **the return type IS the wire format**. Use typed objs/nodes for domain data (the client gets dot access: `items[0].title`); an ad-hoc `dict` is fine for a one-off payload (`{"liked": True, "likes": ...}`).
- **JSON-shaped `dict` returns: name the value type.** A bare `-> dict` is an error (E1036). Where a heterogeneous dict is genuinely the contract, write `-> dict[str, any]`; that draws W1037 (explicit any disables checking), which is the intended trade and is informational.
- **`_jac_id` is volatile** - the runtime assigns a fresh one to the walker instance and to every freshly-constructed report obj on every response (persistent node jids are stable). Strip it before hashing, caching, or diffing responses.
- Mixed visibility in one module is normal design: an anonymous `walker:pub` (public directory, trending) sits next to authenticated `walker:protect` walkers and private helpers.
- Walker spawns take **keyword** arguments mapped to `has` fields (`{"title": ...}` in the body); function calls take the declared parameters. Don't pass nodes by reference across the wire - pass `jid(node)` strings.
- **404/405 on an endpoint = it is not exposed.** Registration comes from the declaration: every `:pub` / `:protect` function or walker in a module the app compiles is served, whether or not the entry imports it by name. A 404 means the declaration is plain (private), or the module is owned by another app (bridge to it instead).
- `jac run` needs a `jac.toml` in the cwd (`Error: No jac.toml found`); boolean flags are hyphenated: `--no-client`, not `--no_client`.
- **Invalid anchors after a change:** check the reference, selected app/store, and schema migration state. Follow `jac-debugging` and `jac-sv-persistence`; do not infer that an anchor error requires deleting project data.

Deep dives bundled with the CLI: `jac guide reference/persistence` (full persistence + HTTP surface), `jac guide reference/diagnostics` (every E/W code).
