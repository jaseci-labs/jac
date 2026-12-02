"""Test API fixture for jac-scale serve tests."""

# ============================================================================
# Test Functions
# ============================================================================
def:protect add_numbers(a: int, b: int) -> int {
    return a + b;
}

def:protect greet(name: str = "World") -> str {
    return "Hello, " + name + "!";
}

def:protect multiply(x: int, y: int) -> int {
    return x * y;
}

def:pub public_status -> dict[str, any] {
    return {"status": "ok", "public": True};
}

# ============================================================================
# Test Data Models
# ============================================================================
node Task {
    has title: str,
        priority: int = 1,
        completed: bool = False;
}

node TaskList {
    has name: str = "My Tasks";
}

# ============================================================================
# Test Walkers
# ============================================================================
walker:protect CreateTask {
    has title: str,
        priority: int = 1;

    can create with Root entry {
        new_task = here ++> Task(title=self.title, priority=self.priority);
        report new_task;
    }
}

walker:protect ListTasks {
    can list with Root entry {
        tasks = [-->];
        report tasks;
    }
}

walker:protect CompleteTask {
    has title: str;

    can complete with Root entry {
        for task in [-->] {
            if task.title == self.title {
                visit task;
            }
        }
    }

    can mark_done with Task entry {
        here.completed = True;
        report here;
    }
}

walker:protect GetTask {
    can get with Task entry {
        report here;
    }
}

walker:protect PrivateCreateTask {
    has title: str,
        priority: int = 1;

    can create with Root entry {
        new_task = here ++> Task(title=self.title, priority=self.priority);
        report {"message": "Private task created", "task": new_task};
    }
}

walker:pub PublicInfo {
    can get_info with Root entry {
        report {"message": "This is a public endpoint", "auth_required": False};
    }
}

# Walker with a defaulted-list `has` field. Compiles to a dataclass with
# field(default_factory=list); this exercises the introspector's handling of
# the dataclasses._HAS_DEFAULT_FACTORY sentinel during request-body schema
# generation.
walker:pub CollectWithDefault {
    has tags: list[str] = [],
        seen: dict[str, int] = {};

    can collect with Root entry {
        for tag in self.tags {
            self.seen[tag] = self.seen.get(tag, 0) + 1;
        }
        report {"tags": self.tags, "seen": self.seen};
    }
}

# Streaming Walker Test
walker:pub WalkerStream {
    has count: int = 3;

    can stream_reports with Root entry {
        def stream -> str {
            import time;
            for i in range(self.count) {
                time.sleep(0.5);
                yield f"Report {i}";
            }
        }
        report stream();
    }
}

import from typing { Generator }
import from jaclang.scale.runtime.context.auth_ctx { get_current_auth }
# Streaming function test
def:pub FunctionStream(count: int = 3) {
    import time;
    def stream -> Generator {
        for i in range(count) {
            time.sleep(0.5);
            yield f"Func {i}";
        }
    }
    report stream();
}

# Async Walker Test
import asyncio;

"""Async walker that creates a task with simulated async delay."""
async walker:protect AsyncCreateTask {
    has title: str,
        delay_ms: int = 100;

    async can create with Root entry {
        report {"status": "started", "title": self.title};
        # Simulate async operation (e.g., external API call, DB operation)
        delay_seconds = float(self.delay_ms) / 1000.0;
        await asyncio.sleep(delay_seconds);
        report {"status": "after_async_wait"};
        new_task = here ++> Task(title=self.title, priority=1);
        report {"status": "completed", "task": new_task};
    }
}

# ============================================================================
# File Upload Walkers
# ============================================================================
import from jaclang.server.serving.datatypes { UploadFile }

"""Walker that handles single file upload."""
walker:protect UploadSingleFile {
    has myfile: UploadFile,
        description: str = "";

    can process with Root entry {
        report {
            "filename": self.myfile.filename,
            "content_type": self.myfile.content_type,
            "size": self.myfile.size,
            "description": self.description
        };
    }
}

"""Walker with file upload that requires authentication (private by default)."""
walker:protect SecureFileUpload {
    has document: UploadFile,
        notes: str = "";

    can process with Root entry {
        report {
            "filename": self.document.filename,
            "content_type": self.document.content_type,
            "size": self.document.size,
            "notes": self.notes,
            "authenticated": True
        };
    }
}

"""Public walker with file upload (no auth required)."""
walker:pub PublicFileUpload {
    has attachment: UploadFile;

    can process with Root entry {
        report {
            "filename": self.attachment.filename,
            "content_type": self.attachment.content_type,
            "size": self.attachment.size,
            "public": True
        };
    }
}

"""Walker that takes several files under one field name."""
walker:protect UploadManyFiles {
    has files: list[UploadFile];

    can process with Root entry {
        report {"filenames": [f.filename for f in self.files]};
    }
}

"""Walker whose file list may be empty."""
walker:protect UploadManyFilesOptional {
    has files: list[UploadFile] = [];

    can process with Root entry {
        report {"count": len(self.files)};
    }
}

"""Walker whose single file may be absent."""
walker:protect UploadOptionalFile {
    has attachment: UploadFile | None = None;

    can process with Root entry {
        report {
            "filename": self.attachment.filename
                if self.attachment is not None
                else None
        };
    }
}

"""Walker whose field takes a file or a plain string."""
walker:protect UploadNoteOrText {
    has note: UploadFile | str;

    can process with Root entry {
        report {
            "kind": "file" if isinstance(self.note, UploadFile) else "text",
            "value": self.note.filename
                if isinstance(self.note, UploadFile)
                else self.note
        };
    }
}

"""Walker whose field takes several files or a plain string."""
walker:protect UploadDocsOrText {
    has docs: list[UploadFile] | str;

    can process with Root entry {
        report {
            "files": [f.filename for f in self.docs]
                if isinstance(self.docs, list)
                else None,
            "text": self.docs if isinstance(self.docs, str) else None
        };
    }
}

# ============================================================================
# Webhook Walkers
# ============================================================================
"""Test 1: Webhook walker with multiple fields using @restspec(protocol=APIProtocol.WEBHOOK).
This walker should be accessible ONLY via /webhook/PaymentReceived endpoint."""
@restspec(protocol=APIProtocol.WEBHOOK, params={"currency": "currency.code"})
walker:protect PaymentReceived {
    has payment_id: str,
        order_id: str,
        amount: float,
        currency: str = 'USD';

    can process with Root entry {
        response = {
            "status": "success",
            "message": f"Payment {self.payment_id} processed successfully.",
            "payment_id": self.payment_id,
            "order_id": self.order_id,
            "amount": self.amount,
            "currency": self.currency
        };
        report response;
    }
}

"""Test 2: Normal walker without @restspec(protocol=APIProtocol.WEBHOOK) (defaults to HTTP).
This walker should be accessible via /walker/NormalPayment endpoint, NOT /webhook/."""
walker:protect NormalPayment {
    has payment_id: str,
        order_id: str,
        amount: float,
        currency: str = 'USD';

    can process with Root entry {
        response = {
            "status": "success",
            "message": f"Normal payment {self.payment_id} processed.",
            "payment_id": self.payment_id,
            "order_id": self.order_id,
            "amount": self.amount,
            "currency": self.currency,
            "transport": "http"
        };
        report response;
    }
}

"""Test 3: Minimal webhook walker with ONLY @restspec(protocol=APIProtocol.WEBHOOK).
This walker should be accessible ONLY via /webhook/MinimalWebhook endpoint."""
@restspec(protocol=APIProtocol.WEBHOOK)
walker:protect MinimalWebhook {
    can process with Root entry {
        report {
            "status": "received",
            "message": "Minimal webhook executed successfully",
            "transport": "webhook"
        };
    }
}

# ============================================================================
# WebSocket Walkers
# ============================================================================
"""Test 1: Async WebSocket walker with fields using @restspec(protocol=APIProtocol.WEBSOCKET).
This walker should be accessible ONLY via ws://host/ws/EchoMessage endpoint."""
@restspec(protocol=APIProtocol.WEBSOCKET, params={"client_id": "client.id"})
async walker:pub EchoMessage {
    has message: str,
        client_id: str = "anonymous";

    async can echo with Root entry {
        report {
            "status": "success",
            "echo": self.message,
            "client_id": self.client_id,
            "protocol": "websocket"
        };
    }
}

"""Test 2: Minimal async WebSocket walker with ONLY @restspec(protocol=APIProtocol.WEBSOCKET).
This walker should be accessible ONLY via ws://host/ws/MinimalWebSocket endpoint."""
@restspec(protocol=APIProtocol.WEBSOCKET)
async walker:pub MinimalWebSocket {
    async can process with Root entry {
        report {
            "status": "connected",
            "message": "MinimalWebSocket executed successfully",
            "protocol": "websocket"
        };
    }
}

"""Test 3: Private WebSocket walker (requires JWT auth).
This walker requires token authentication - no `: pub` modifier."""
@restspec(protocol=APIProtocol.WEBSOCKET)
async walker:protect PrivateWebSocket {
    has message: str = "";

    async can process with Root entry {
        report {
            "status": "success",
            "message": self.message,
            "authenticated": True,
            "protocol": "websocket"
        };
    }
}

"""Test 4: Public WebSocket walker with broadcasting enabled.
All connected clients receive every message."""
@restspec(protocol=APIProtocol.WEBSOCKET, broadcast=True)
async walker:pub BroadcastChat {
    has message: str,
        sender: str = "anonymous";

    async can handle with Root entry {
        report {
            "type": "message",
            "sender": self.sender,
            "content": self.message,
            "broadcast": True
        };
    }
}

"""Test 5: Private WebSocket walker with broadcasting (auth + broadcast).
Authenticated chat room where all messages are broadcast to authenticated users."""
@restspec(protocol=APIProtocol.WEBSOCKET, broadcast=True)
async walker:protect PrivateBroadcastChat {
    has message: str,
        room: str = "general";

    async can handle with Root entry {
        report {
            "type": "chat",
            "room": self.room,
            "content": self.message,
            "authenticated": True,
            "broadcast": True
        };
    }
}

# ============================================================================
# WebSocket Functions
# ============================================================================
"""Public WebSocket function using @restspec(protocol=APIProtocol.WEBSOCKET).
Accessible ONLY via ws://host/ws/function/ws_echo."""
@restspec(protocol=APIProtocol.WEBSOCKET)
def:pub ws_echo(message: str, client_id: str = "anonymous") -> dict[str, any] {
    return {
        "status": "success",
        "echo": message,
        "client_id": client_id,
        "protocol": "websocket",
        "authorization": get_current_auth()
    };
}

"""Public streaming WebSocket function; yields chunk frames over the socket."""
@restspec(protocol=APIProtocol.WEBSOCKET)
def:pub ws_stream(count: int = 3) {
    def stream -> Generator {
        for i in range(count) {
            yield {"index": i, "label": f"chunk-{i}"};
        }
    }
    report stream();
}

"""Private WebSocket function (requires JWT auth); no `: pub` modifier."""
@restspec(protocol=APIProtocol.WEBSOCKET)
def:protect ws_private_echo(message: str = "") -> dict[str, any] {
    return {
        "status": "success",
        "message": message,
        "authenticated": True,
        "authorization": get_current_auth()
    };
}

"""Private streaming WebSocket function; each chunk is the caller's bearer."""
@restspec(protocol=APIProtocol.WEBSOCKET)
def:protect ws_private_stream(count: int = 2) {
    def stream -> Generator {
        for _ in range(count) {
            yield get_current_auth();
        }
    }
    report stream();
}

# ============================================================================
# Scheduling Walkers and Functions
# ============================================================================
import datetime;

glob execution_log: list[any] = [],
     # Scheduler default TZ is UTC — compute the static date trigger in UTC
     # so the same fixture value lands at the same moment on dev and CI.
     _future_date: str = (
         datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(seconds=5)
     ).strftime(
         "%Y-%m-%d %H:%M:%S"
     );

@schedule(trigger=ScheduleTrigger.STATIC, interval=0.3)
walker StaticIntervalWalker {
    can run with Root entry {
        execution_log.append("static-interval-walker");
    }
}

@schedule(trigger=ScheduleTrigger.STATIC, cron="* * * * *")
walker StaticCronWalker {
    can run with Root entry {
        execution_log.append("static-cron-walker");
    }
}

@schedule(trigger=ScheduleTrigger.STATIC, date=_future_date)
walker StaticDateWalker {
    can run with Root entry {
        execution_log.append("static-date-walker");
    }
}

@schedule(trigger=ScheduleTrigger.STATIC, interval=0.3)
def static_interval_func {
    execution_log.append("static-interval-func");
}

@schedule(trigger=ScheduleTrigger.STATIC, cron="* * * * *")
def static_cron_func {
    execution_log.append("static-cron-func");
}

@schedule(trigger=ScheduleTrigger.STATIC, date=_future_date)
def static_date_func {
    execution_log.append("static-date-func");
}

@schedule(trigger=ScheduleTrigger.DYNAMIC)
walker:protect DynamicScheduledWalker {
    can run with Root entry {
        execution_log.append("dynamic-walker");
    }
}

@schedule(trigger=ScheduleTrigger.DYNAMIC)
def:protect dynamic_scheduled_func {
    execution_log.append("dynamic-func");
}

walker:pub NormalWalker {
    can run with Root entry {
        report {"message": "normal walker endpoint"};
    }
}

def:protect normal_func -> dict[str, any] {
    return {"message": "normal function endpoint"};
}

# Exposes the in-memory execution_log so tests can verify scheduled tasks
# actually fired (not just that they were registered).
def:protect get_execution_log -> dict[str, any] {
    return {"log": list(execution_log)};
}

# ============================================================================
# Session assurance (second factor) - read by an app for the current caller
# ============================================================================
import from jaclang.server.identity.assurance {
    caller_assurance_level,
    caller_authentication_methods
}

def:protect session_assurance -> dict[str, any] {
    return {
        "level": caller_assurance_level(),
        "methods": caller_authentication_methods()
    };
}

walker:protect SessionAssurance {
    can run with Root entry {
        report {"level": caller_assurance_level()};
    }
}
