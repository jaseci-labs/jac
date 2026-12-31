"""Test API fixture for restspec decorator tests."""

import from jaclang.runtime.builtin { restspec }
import from jaclang.server.exchange { current_request, respond }
import from jaclang.server.serving.datatypes {
    FileResponse,
    RedirectResponse,
    Response
}
import from http { HTTPMethod }
import base64;
import hashlib;
import hmac;

# ============================================================================
# RestSpec Decorator Tests
# ============================================================================
"""Walker with GET method via restspec decorator."""
@restspec(method=HTTPMethod.GET)
walker:pub GetWalker {
    can get_data with Root entry {
        report {"message": "GetWalker executed", "method": "GET"};
    }
}

"""Walker with custom path."""
@restspec(method=HTTPMethod.GET, path="/custom/walker")
walker:pub CustomPathWalker {
    can get_data with Root entry {
        report {"message": "CustomPathWalker executed", "path": "/custom/walker"};
    }
}

"""Function with GET method via restspec decorator."""
@restspec(method=HTTPMethod.GET)
def:protect get_func -> dict[str, any] {
    return {"message": "get_func executed", "method": "GET"};
}

"""Function with custom path."""
@restspec(method=HTTPMethod.GET, path="/custom/func")
def:protect custom_path_func -> dict[str, any] {
    return {"message": "custom_path_func executed", "path": "/custom/func"};
}

"""Function declaring its own default path."""
@restspec(path="/function/named_path_func")
def:pub named_path_func -> str {
    return "named_path_func";
}

"""Function declaring GET on the module path of `named_path_func`."""
@restspec(method=HTTPMethod.GET, path="/function/restspec_fixtures.named_path_func")
def:pub z_get_module_path_func -> str {
    return "z_get_module_path_func";
}

"""Function declaring the module path of `post_func`."""
@restspec(path="/function/restspec_fixtures.post_func")
def:pub z_module_path_func -> str {
    return "z_module_path_func";
}

"""Walker with POST method via restspec decorator."""
@restspec(method=HTTPMethod.POST)
walker:pub PostWalker {
    can post_data with Root entry {
        report {"message": "PostWalker executed", "method": "POST"};
    }
}

"""Walker with default method (POST)."""
walker:pub DefaultWalker {
    can post_data with Root entry {
        report {"message": "DefaultWalker executed", "method": "DEFAULT"};
    }
}

"""Function with POST method via restspec decorator."""
@restspec(method=HTTPMethod.POST)
def:protect post_func -> dict[str, any] {
    return {"message": "post_func executed", "method": "POST"};
}

"""Function with default method (POST)."""
def:protect default_func -> dict[str, any] {
    return {"message": "default_func executed", "method": "DEFAULT"};
}

"""Walker with GET method and parameters."""
@restspec(method=HTTPMethod.GET)
walker:pub GetWalkerWithParams {
    has name: str,
        age: int,
        tags: list[str] = [],
        labels: list[str] | None = None,
        flag: bool = True;

    can get_data with Root entry {
        report {
            "message": "GetWalkerWithParams executed",
            "name": self.name,
            "age": self.age,
            "tags": self.tags,
            "labels": self.labels,
            "flag": self.flag
        };
    }
}

"""Function with GET method and parameters."""
@restspec(method=HTTPMethod.GET)
def:protect get_func_with_params(name: str, age: int) -> dict[str, any] {
    return {"message": "get_func_with_params executed", "name": name, "age": age};
}

"""Walker whose request keys are not Jac names: a reserved word in the path and
the query, and a dotted query key."""
@restspec(
    method=HTTPMethod.GET,
    path="/reports/{from}",
    params={"from_date": "from", "class_name": "class", "hub_mode": "hub.mode"}
)
walker:pub ReportWalker {
    has from_date: str,
        class_name: str = "",
        hub_mode: str = "";

    can get_data with Root entry {
        report {
            "from_date": self.from_date,
            "class_name": self.class_name,
            "hub_mode": self.hub_mode
        };
    }
}

"""Function whose JSON body keys are Python reserved words."""
@restspec(method=HTTPMethod.POST, params={"kind": "class", "run_async": "async"})
def:pub reserved_keys_func(kind: str, run_async: bool = False) -> dict[str, any] {
    return {"kind": kind, "run_async": run_async};
}

# ============================================================================
# Path Parameter Tests (regression for @restspec path param bug)
# ============================================================================
"""Function with a single path parameter."""
@restspec(method=HTTPMethod.GET, path="/items/{item_id}")
def:protect get_item(item_id: str) -> dict[str, any] {
    return {"message": "get_item executed", "item_id": item_id};
}

"""Function with a path parameter plus additional query parameters."""
@restspec(method=HTTPMethod.GET, path="/users/{user_id}/orders")
def:protect get_user_orders(user_id: str, status: str = "all") -> dict[str, any] {
    return {
        "message": "get_user_orders executed",
        "user_id": user_id,
        "status": status
    };
}

"""Function with multiple path parameters."""
@restspec(method=HTTPMethod.GET, path="/orgs/{org_id}/repos/{repo_id}")
def:protect get_org_repo(org_id: str, repo_id: str) -> dict[str, any] {
    return {"message": "get_org_repo executed", "org_id": org_id, "repo_id": repo_id};
}

"""POST function with a path parameter and body parameters."""
@restspec(method=HTTPMethod.POST, path="/resources/{resource_id}/update")
def:protect update_resource(resource_id: str, name: str, value: int) -> dict[str, any] {
    return {
        "message": "update_resource executed",
        "resource_id": resource_id,
        "name": name,
        "value": value
    };
}

"""Walker with a path parameter in its restspec path."""
@restspec(method=HTTPMethod.GET, path="/nodes/{node_id}")
walker:pub GetNodeWalker {
    has node_id: str;

    can get_data with Root entry {
        report {"message": "GetNodeWalker executed", "node_id": self.node_id};
    }
}

"""Walker with multiple path parameters in its restspec path."""
@restspec(method=HTTPMethod.GET, path="/projects/{project_id}/tasks/{task_id}")
walker:pub GetProjectTaskWalker {
    has project_id: str,
        task_id: str;

    can get_data with Root entry {
        report {
            "message": "GetProjectTaskWalker executed",
            "project_id": self.project_id,
            "task_id": self.task_id
        };
    }
}

"""A list walker one segment shorter than its item route, both on PUT: the
list walker's implicit `/{nd}` route has the item route's shape."""
@restspec(method=HTTPMethod.PUT, path="/boards/{board_id}/cards")
walker:pub ReorderCards {
    has board_id: str = "";

    can reorder with Root entry {
        report {"message": "ReorderCards executed", "board_id": self.board_id};
    }
}

"""The item route the list walker's `/{nd}` route must not shadow. Its
parameter name sorts after `nd`, which is the case that lost the tie."""
@restspec(method=HTTPMethod.PUT, path="/boards/{board_id}/cards/{slot}")
walker:pub EditCard {
    has board_id: str = "",
        slot: str = "";

    can edit with Root entry {
        report {
            "message": "EditCard executed",
            "board_id": self.board_id,
            "slot": self.slot
        };
    }
}

"""A catch-all behind a path parameter, which the server's own `/{file_path:path}`
page fallback must not shadow on GET."""
@restspec(
    method=HTTPMethod.GET,
    path="/boards/{board_id}/files/{file_path:path}",
    produces="text/plain",
    envelope=False
)
def:pub board_file(board_id: str, file_path: str) -> str {
    return board_id + ":" + file_path;
}

"""A walker field named `request`, the name the server uses for its own
request object."""
@restspec(method=HTTPMethod.POST, path="/orders/save")
walker:pub SaveOrder {
    has request: dict[str, any] = {},
        status: str = "";

    can save with Root entry {
        report {"request": self.request, "status": self.status};
    }
}

"""A function parameter named `request`."""
@restspec(method=HTTPMethod.POST, path="/orders/echo")
def:pub echo_order(request: dict[str, any], status: str = "") -> dict[str, any] {
    return {"request": request, "status": status};
}

"""One field of each scalar type, plus an optional one and a list, to send
mismatched values to."""
@restspec(method=HTTPMethod.POST, path="/typed-fields")
walker:pub TypedFields {
    has title: str = "seed",
        note: str | None = "seed",
        count: int = -1,
        ratio: float = 0.5,
        flag: bool = True,
        tags: list[str] = [];

    can echo with Root entry {
        report {
            "title": self.title,
            "note": self.note,
            "count": self.count,
            "ratio": self.ratio,
            "flag": self.flag,
            "tags": self.tags
        };
    }
}

node UserProfile {
    has user_id: str = "",
        name: str = "";
}

"""Walker to create a UserProfile node for testing."""
walker:pub CreateUserProfile {
    has user_id: str,
        name: str;

    can create_node with Root entry {
        profile = UserProfile(user_id=self.user_id, name=self.name);
        here ++> profile;
        report {
            "message": "UserProfile created",
            "node_id": str(profile.__jac__.ensure_id()),
            "user_id": profile.user_id,
            "name": profile.name
        };
    }
}

walker:pub LoadUserProfile {
    can load_profile with UserProfile entry {
        report {
            "message": "LoadUserProfile executed on node",
            "node_id": str(here.__jac__.ensure_id()),
            "user_id": here.user_id,
            "name": here.name
        };
    }
}

# ============================================================================
# Custom Object Body Parameter Tests
# ============================================================================
obj Address {
    has street: str,
        city: str;
}

obj UserBody {
    has name: str,
        age: int;
}

obj UserWithAddress {
    has name: str,
        address: Address;
}

"""Walker with a custom obj as a body parameter."""
walker:pub CreateUser {
    has user: UserBody;

    can create with Root entry {
        report {
            "message": "CreateUser executed",
            "name": self.user.name,
            "age": self.user.age,
            "user_type": type(self.user).__name__
        };
    }
}

"""Walker with a nested custom obj body parameter."""
walker:pub CreateUserWithAddress {
    has user: UserWithAddress;

    can create with Root entry {
        report {
            "message": "CreateUserWithAddress executed",
            "name": self.user.name,
            "street": self.user.address.street,
            "city": self.user.address.city,
            "address_type": type(self.user.address).__name__
        };
    }
}

"""Walker with a list of custom objs."""
walker:pub CreateUsers {
    has users: list[UserBody];

    can create with Root entry {
        report {
            "message": "CreateUsers executed",
            "count": len(self.users),
            "names": [u.name for u in self.users],
            "first_type": type(self.users[0]).__name__ if self.users else None
        };
    }
}

# ============================================================================
# Custom Object Body Parameter Tests — Functions
# ============================================================================
"""Function with a custom obj body parameter."""
@restspec(method=HTTPMethod.POST, path="/func/create_user")
def:protect create_user_func(user: UserBody) -> dict[str, any] {
    return {
        "message": "create_user_func executed",
        "name": user.name,
        "age": user.age,
        "user_type": type(user).__name__
    };
}

"""Function with a nested custom obj body parameter."""
@restspec(method=HTTPMethod.POST, path="/func/create_user_with_address")
def:protect create_user_with_address_func(user: UserWithAddress) -> dict[str, any] {
    return {
        "message": "create_user_with_address_func executed",
        "name": user.name,
        "street": user.address.street,
        "city": user.address.city,
        "address_type": type(user.address).__name__
    };
}

"""Function with a list of custom objs."""
@restspec(method=HTTPMethod.POST, path="/func/create_users")
def:protect create_users_func(users: list[UserBody]) -> dict[str, any] {
    return {
        "message": "create_users_func executed",
        "count": len(users),
        "names": [u.name for u in users],
        "first_type": type(users[0]).__name__ if users else None
    };
}

# ============================================================================
# Recursive Type Tests — self-referential obj via list[Self]
# ============================================================================
obj TreeNode {
    has name: str,
        children: list[TreeNode] = [];
}

def:protect _tree_depth(n: TreeNode) -> int {
    return 1 + max([_tree_depth(c) for c in n.children], `default=0);
}

def:protect _tree_count(n: TreeNode) -> int {
    return 1 + sum([_tree_count(c) for c in n.children]);
}

"""Walker taking a recursive tree as a body parameter."""
walker:pub CreateTreeWalker {
    has `root: TreeNode;

    can create with Root entry {
        report {
            "message": "CreateTreeWalker executed",
            "root_name": self.root.name,
            "root_type": type(self.root).__name__,
            "child_type": type(self.root.children[0]).__name__
                if self.root.children
                else None,
            "depth": _tree_depth(self.root),
            "node_count": _tree_count(self.root)
        };
    }
}

"""Function taking a recursive tree as a body parameter."""
@restspec(method=HTTPMethod.POST, path="/func/create_tree")
def:protect create_tree_func(`root: TreeNode) -> dict[str, any] {
    return {
        "message": "create_tree_func executed",
        "root_name": `root.name,
        "root_type": type(`root).__name__,
        "child_type": type(`root.children[0]).__name__ if `root.children else None,
        "depth": _tree_depth(`root),
        "node_count": _tree_count(`root)
    };
}

# ============================================================================
# Raw response body: @restspec(envelope=False) + produces
# Public (`:pub`) so the raw-body path is exercised without an auth header --
# the motivating case is an unauthenticated `curl | bash` installer script.
# ============================================================================
"""Raw body with an explicit content type."""
@restspec(
    method=HTTPMethod.GET,
    path="/raw/script.sh",
    produces="text/x-shellscript",
    envelope=False
)
def:pub raw_script -> str {
    return "#!/usr/bin/env bash\necho jac\n";
}

"""Raw body with no `produces` falls back to text/plain."""
@restspec(method=HTTPMethod.GET, path="/raw/plain", envelope=False)
def:pub raw_plain -> str {
    return "plain body";
}

"""A non-str return under envelope=False is JSON-encoded into the body, but
without the transport envelope wrapping it."""
@restspec(
    method=HTTPMethod.GET, path="/raw/json", produces="application/json", envelope=False
)
def:pub raw_json -> dict[str, any] {
    return {"a": 1};
}

"""A bytes return reaches the wire as the bytes themselves, not as their repr.
The payload holds a NUL and a high byte so a str() round trip cannot survive
it."""
@restspec(
    method=HTTPMethod.GET,
    path="/raw/bytes",
    produces="application/octet-stream",
    envelope=False
)
def:pub raw_bytes -> bytes {
    return b"PK\x03\x04\x00\xffRAW";
}

"""A bytearray return is a body too."""
@restspec(
    method=HTTPMethod.GET,
    path="/raw/bytearray",
    produces="application/octet-stream",
    envelope=False
)
def:pub raw_bytearray -> bytearray {
    return bytearray(b"\x00\x01\x02");
}

"""A returned Response is sent as returned: status, headers and media type
are the function's, per request (#9291)."""
@restspec(
    method=HTTPMethod.GET, path="/raw/response", produces="text/plain", envelope=False
)
def:pub raw_response(kind: str = "csv", name: str = "report") -> Response {
    if kind == "missing" {
        return Response(
            content="<h1>no such report</h1>", status_code=404, media_type="text/html"
        );
    }
    if kind == "header" {
        return Response(content="x", headers={"X-Report-Name": name});
    }
    return Response(
        content="a,b\n1,2\n",
        media_type="text/csv",
        headers={"Content-Disposition": 'attachment; filename="' + name + '.csv"'}
    );
}

"""A returned RedirectResponse is a redirect."""
@restspec(method=HTTPMethod.GET, path="/raw/moved", envelope=False)
def:pub raw_moved -> RedirectResponse {
    return RedirectResponse(url="/raw/plain", status_code=302);
}

"""A (body, media_type) pair picks the representation per request; a plain
body still uses the registered `produces`."""
@restspec(
    method=HTTPMethod.GET, path="/raw/pair", produces="text/plain", envelope=False
)
def:pub raw_pair(fmt: str = "csv") -> tuple[str, str] | str {
    if fmt == "view" {
        return ("<h1>report</h1>", "text/html");
    }
    if fmt == "plain" {
        return "plain default";
    }
    return ("a,b\n1,2\n", "text/csv");
}

"""A returned FileResponse is served by the server's Range-aware file path."""
@restspec(method=HTTPMethod.GET, path="/raw/file", envelope=False)
def:pub raw_file(path: str) -> FileResponse {
    return FileResponse(path=path, media_type="video/mp4");
}

"""Envelope stays on by default -- regression guard for the opt-in."""
@restspec(method=HTTPMethod.GET, path="/raw/enveloped")
def:pub still_enveloped -> str {
    return "wrapped";
}


"""Function with a custom path and NO method= (#8000 f3): must default to
POST and register a live route instead of an unroutable "" method."""
@restspec(path="/custom/no-method-func")
def:protect no_method_func -> dict[str, any] {
    return {"message": "no_method_func executed"};
}


# ============================================================================
# Request and response channel: a served unit reads the request it is serving
# and chooses the status and headers of its own enveloped response.
# ============================================================================
node AuditMark {
    has label: str = "";
}

"""A refusal that keeps its write: the report stays the body, the status is 403."""
walker:pub RefuseAfterWrite {
    has label: str;

    can refuse with Root entry {
        here ++> AuditMark(label=self.label);
        respond(status=403);
        report {"error": "Forbidden", "label": self.label};
    }
}

"""A refusal that raises: the unit rolls back and the chosen status is kept."""
walker:pub RefuseAndRollBack {
    has label: str;

    can refuse with Root entry {
        here ++> AuditMark(label=self.label);
        respond(status=409);
        raise ValueError("Already exists");
    }
}

"""A crash after choosing a success status is still a server fault."""
walker:pub CrashAfterCreated {
    can crash with Root entry {
        respond(status=201);
        raise RuntimeError("boom");
    }
}

walker:pub CountAuditMarks {
    has label: str;

    can count with Root entry {
        marks = [
            m
            for m in [-->[?:AuditMark]]
            if m.label == self.label
        ];
        report {"count": len(marks)};
    }
}

"""A walker answering 201 with a header of its own on the envelope."""
walker:pub CreatedWithHeader {
    can create with Root entry {
        respond(status=201, headers={"X-Resource-Id": "r-7"});
        report {"id": "r-7"};
    }
}

def:pub find_thing(thing_id: str) -> dict[str, any] {
    if thing_id != "known" {
        respond(status=404);
        return {"error": "Not found", "thing_id": thing_id};
    }
    return {"thing_id": thing_id};
}

def _request_facts -> dict[str, any] {
    seen = current_request();
    if seen is None {
        return {"request": None};
    }
    return {
        "method": seen.method,
        "path": seen.path,
        "origin": seen.origin,
        "public_origin": seen.public_origin,
        "link": seen.link("/invite/abc"),
        "probe": seen.header("X-Probe"),
        "authorization": seen.header("Authorization"),
        "query": seen.query,
        "query_string": seen.query_string
    };
}

"""A sync walker runs on a worker thread; it must still see the request."""
@restspec(method=HTTPMethod.GET, path="/channel/walker-request")
walker:pub WalkerReadsRequest {
    can read with Root entry {
        report _request_facts();
    }
}

"""An async walker runs on the event loop task itself."""
async walker:pub AsyncWalkerReadsRequest {
    async can read with Root entry {
        respond(status=202);
        report _request_facts();
    }
}

@restspec(method=HTTPMethod.GET, path="/channel/func-request")
def:pub func_reads_request(tag: str = "") -> dict[str, any] {
    return _request_facts();
}

"""A raw-body function reads the request too; its body is still its return."""
@restspec(method=HTTPMethod.GET, path="/raw/origin", envelope=False)
def:pub raw_origin -> str {
    seen = current_request();
    if seen is None {
        return "none";
    }
    return seen.origin;
}

"""A webhook-style raw function verifies a provider's base64 HMAC over the exact
bytes it was sent, the way Shopify signs X-Shopify-Hmac-Sha256."""
@restspec(method=HTTPMethod.POST, path="/raw/signed", envelope=False)
def:pub raw_signed -> str {
    seen = current_request();
    if seen is None {
        return "none";
    }
    expected = base64.b64encode(
        hmac.new(b"shpss_test", seen.body, hashlib.sha256).digest()
    ).decode();
    provided = seen.header("X-Shopify-Hmac-Sha256") or "";
    return "verified"
        if hmac.compare_digest(provided.encode(), expected.encode())
        else "refused";
}

"""A raw-body function shapes its own status and headers with respond()."""
@restspec(method=HTTPMethod.GET, path="/raw/respond", envelope=False)
def:pub raw_respond -> str {
    respond(status=404, headers={"X-Probe": "1"});
    return "no such thing";
}

"""A raw-body function that returns a Response owns the whole wire response, so a
respond() choice beside it is a conflict, not a silent no-op."""
@restspec(method=HTTPMethod.GET, path="/raw/respond-conflict", envelope=False)
def:pub raw_respond_conflict -> Response {
    respond(status=404);
    return Response(content="owned", status_code=200, media_type="text/plain");
}
