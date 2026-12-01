"""A rolled-back transaction must leave nothing behind in the session (#9879).

`Session` used to advance its record of what the database holds (the hash and
version of every flushed row, and the set of rows the transaction changed) the
moment a flush sent the rows, not when the transaction committed, and no
rollback path took any of it back. The session then believed in writes that
Postgres had discarded:

  1. A serialization failure at COMMIT was retried inside `commit`, but the
     retry sent each row at the version the rolled-back upsert had produced,
     so it could only ever fail with a `WriteConflict` on a row nobody else
     had touched.
  2. `abort()` kept every edge whose rolled-back props it had flushed, so a
     re-run of the request read the edge's uncommitted state back out of the
     session and wrote on top of a version that never existed.
  3. The changed-row set survived `abort()`, and the next conflict recovery
     read "changed and no longer in memory" as "deleted", deleting a row that
     was merely evicted.

Every conflict here is deterministic: either a real second connection commits
first, or COMMIT is made to fail the way Postgres fails a serializable
transaction (the transaction is rolled back and the client gets SQLSTATE
40001). Nothing depends on timing.
"""

import asyncio;
import os;
import threading;
import from pathlib { Path }
import from tempfile { TemporaryDirectory }
import from uuid { UUID }
import from jaclang.data.pgwire { PgWireError }
import from jaclang.data.type_identity { storage_type }
import from jaclang.runtime.archetype { NodeAnchor }
import from jaclang.runtime.context { ExecutionContext }
import from jaclang.runtime.exceptions { WriteConflict }
import from jaclang.runtime.runtime { JacRuntime }
import from jaclang.server.request_scope { RequestScope }
import from jaclang.server.session { RO_UNITS_ENV, Session }

glob FIXTURES = str(Path(__file__).parent / "fixtures");

node RTally {
    has n: int = 0;
}

node RTallyKind(RTally) {}

node RBag {
    has items: list[int] = [];
}

obj RLabel {
    has name: str = "";
}

node RBin {
    has items: list[int] = [],
        tags: dict[str, int] = {},
        nest: dict[str, list[int]] = {},
        flex: list[any] = [],
        label: (RLabel | None) = None;
}

enum RShelf { FULL = [1] }

glob PEEK_TARGETS: list[any] = [];

node RPeeker {
    has n: int = 0;
    has peek: int {
        getter {
            for bag in PEEK_TARGETS {
                bag.items.append(99);
            }
            return len(PEEK_TARGETS);
        }
    }
}

obj RPeekLabel {
    has name: str = "";
    has peek: int {
        getter {
            for bag in PEEK_TARGETS {
                bag.items.append(99);
            }
            return 0;
        }
    }
}

node RPeekHolder {
    has items: list[int] = [],
        label: (RPeekLabel | None) = None;
}

node RShelved {
    has shelf: RShelf = RShelf.FULL;
}

node RVary {
    has v: (str | list[int]) = "x";
}

edge RLink: any --> any {
    has w: int = 0;
}


def _as_any(v: any) -> any {
    return v;
}


def _ctx(td: str) -> ExecutionContext {
    return ExecutionContext(
        base_path_dir=td, full_target_path=str(Path(td) / "rb_app.jac")
    );
}


def _sess(ctx: ExecutionContext) -> Session {
    mem = ctx.mem;
    assert isinstance(mem, Session);
    return mem;
}


"""A persistent node that hangs off nothing, so a test can delete it alone."""
def _loose(ctx: ExecutionContext, n: int) -> NodeAnchor {
    anchor: NodeAnchor = _as_any(RTally(n=n)).__jac__;
    anchor.persistent = True;
    ctx.mem.put(anchor);
    return anchor;
}


"""One archetype field as the database holds it, read on a connection of its
own so it sees committed state only. None when the row does not exist."""
def _stored(ctx: ExecutionContext, id: UUID, field: str) -> (str | None) {
    probe = _as_any(ctx.mem.store).new_session();
    try {
        got = probe.rows(
            "SELECT props->'archetype'->>CAST(:f AS text) FROM anchors"
            " WHERE id = CAST(:i AS uuid)",
            {"f": field, "i": str(id)}
        );
    } finally {
        probe.close();
    }
    return str(got[0][0]) if got else None;
}


"""The version the database holds for a row, read on a connection of its own."""
def _version(ctx: ExecutionContext, id: UUID) -> int {
    probe = _as_any(ctx.mem.store).new_session();
    try {
        got = probe.rows(
            "SELECT version FROM anchors WHERE id = CAST(:i AS uuid)", {"i": str(id)}
        );
    } finally {
        probe.close();
    }
    return int(got[0][0]) if got else -1;
}


"""How many sessions hold a node's turn queue (the advisory lock writers that
lost a conflict on it wait on), read on a connection of its own."""
def _queue_holders(ctx: ExecutionContext, id: UUID) -> int {
    probe = _as_any(ctx.mem.store).new_session();
    try {
        got = probe.rows(
            "SELECT count(*) FROM pg_locks WHERE locktype = 'advisory' AND granted"
            " AND database = (SELECT oid FROM pg_database"
            " WHERE datname = current_database())"
            " AND ((CAST(classid AS bigint) << 32) | CAST(objid AS bigint))"
            " = hashtextextended(CAST(:i AS text), 0)",
            {"i": str(id)}
        );
    } finally {
        probe.close();
    }
    return int(got[0][0]);
}


"""Make the next `times` COMMITs of this session's open transaction fail the
way Postgres fails a serializable transaction at commit: the transaction is
rolled back and the client is told SQLSTATE 40001. Returns the countdown."""
def _fail_commits(sess: Session, times: int = 1) -> list[int] {
    store = _as_any(sess.store);
    real_commit = store.commit;
    left = [times];
    def failing_commit {
        if left[0] > 0 and store.in_txn() {
            left[0] -= 1;
            store.rollback();
            raise PgWireError(
                {
                    "C": "40001",
                    "M": "could not serialize access due to read/write"
                    " dependencies among transactions"
                }
            );
        }
        real_commit();
    }
    store.commit = failing_commit;
    return left;
}


test "consequence 1: after a real serialization failure neither write lands until the re-run" {
    with TemporaryDirectory() as td {
        old = JacRuntime.exec_ctx;
        seed = _ctx(td);
        JacRuntime.exec_ctx = seed;
        xid: UUID;
        yid: UUID;
        try {
            # Root resolution stores the super-root the first time it runs;
            # store it here so the two sessions below read it instead of both
            # trying to create it.
            _ = seed.user_root;
            xid = _loose(seed, 1).ensure_id();
            yid = _loose(seed, 2).ensure_id();
            seed.mem.commit();
        } finally {
            JacRuntime.exec_ctx = old;
            seed.close();
        }
        ctx = _ctx(td);
        JacRuntime.exec_ctx = ctx;
        try {
            # This session reads both rows, writes x, and flushes it.
            x = ctx.mem.get(xid);
            y = ctx.mem.get(yid);
            assert x is not None and y is not None;
            _as_any(x).archetype.n = 10;
            ctx.mem.mark_dirty(x);
            ctx.mem.flush();

            # A second session commits a change to y.
            rival = _ctx(td);
            JacRuntime.exec_ctx = rival;
            try {
                theirs = rival.mem.get(yid);
                assert theirs is not None;
                _as_any(theirs).archetype.n = 99;
                rival.mem.mark_dirty(theirs);
                rival.mem.commit();
            } finally {
                rival.close();
            }

            # Writing y now fails serialization in Postgres. The transaction
            # that read x and y is gone, so neither write may land without a
            # re-run that reads them again.
            JacRuntime.exec_ctx = ctx;
            _as_any(y).archetype.n = 20;
            ctx.mem.mark_dirty(y);
            raised = False;
            try {
                ctx.mem.commit();
            } except WriteConflict {
                raised = True;
            }
            assert raised , "a write over the rival's commit must conflict";
            assert _stored(ctx, xid, "n") == "1" , (
                "x was written from a read the failed transaction made; it landed "
                "without the re-run"
            );
            assert _stored(ctx, yid, "n") == "99";

            # The re-run reads both again and commits on top of the rival.
            ctx.mem.abort();
            x2 = ctx.mem.get(xid);
            y2 = ctx.mem.get(yid);
            assert x2 is not None and y2 is not None;
            assert _as_any(y2).archetype.n == 99;
            _as_any(x2).archetype.n = 10;
            ctx.mem.mark_dirty(x2);
            _as_any(y2).archetype.n = 20;
            ctx.mem.mark_dirty(y2);
            ctx.mem.commit();
            assert _stored(ctx, xid, "n") == "10";
            assert _stored(ctx, yid, "n") == "20";
        } finally {
            JacRuntime.exec_ctx = old;
            ctx.close();
        }
    }
}


test "consequence 1: a serialization failure at COMMIT is a conflict for the caller to re-run, never a replay" {
    with TemporaryDirectory() as td {
        old = JacRuntime.exec_ctx;
        ctx = _ctx(td);
        JacRuntime.exec_ctx = ctx;
        try {
            t = RTally(n=1);
            root ++> t;
            ctx.mem.commit();
            tid: UUID = _as_any(t).__jac__.id;

            t.n = 2;
            ctx.mem.mark_dirty(_as_any(t).__jac__);
            left = _fail_commits(_sess(ctx));
            raised = False;
            try {
                ctx.mem.commit();
            } except WriteConflict {
                raised = True;
            }
            assert left[0] == 0 , "the injected COMMIT failure never fired";
            assert raised , (
                "the failure must reach the caller as a conflict the request loop "
                "re-runs from fresh reads"
            );
            assert not _as_any(ctx.mem.store).in_txn() , (
                "a commit that gave up must not leave its transaction open"
            );
            assert _stored(ctx, tid, "n") == "1" , (
                "the write set was sent again in a new transaction after the "
                "failed COMMIT, although it was computed from reads that "
                "transaction lost"
            );

            # The unit is lost until it is aborted: whoever swallowed that
            # conflict (the walk's own end-of-walk commit does) must not be
            # able to commit it on a second try.
            again = False;
            try {
                ctx.mem.commit();
            } except WriteConflict {
                again = True;
            }
            assert again , "a lost unit committed on the next call";
            assert _stored(ctx, tid, "n") == "1";

            # The re-run: abort, do the work again, commit.
            ctx.mem.abort();
            rerun = ctx.mem.get(tid);
            assert rerun is not None;
            _as_any(rerun).archetype.n = 2;
            ctx.mem.mark_dirty(rerun);
            ctx.mem.commit();
            assert _stored(ctx, tid, "n") == "2" , "the re-run did not commit";
        } finally {
            JacRuntime.exec_ctx = old;
            ctx.close();
        }
    }
}


test "consequence 2: an aborted edge write does not survive in the session" {
    with TemporaryDirectory() as td {
        old = JacRuntime.exec_ctx;
        seed = _ctx(td);
        JacRuntime.exec_ctx = seed;
        eid: UUID;
        try {
            t = RTally(n=1);
            root +>:RLink(w=1):+> t;
            seed.mem.commit();
            eid = _as_any(t).__jac__.edges[0].id;
        } finally {
            JacRuntime.exec_ctx = old;
            seed.close();
        }
        ctx = _ctx(td);
        JacRuntime.exec_ctx = ctx;
        try {
            link = ctx.mem.get(eid);
            assert link is not None;
            _as_any(link).archetype.w = 5;
            ctx.mem.mark_dirty(link);
            ctx.mem.flush();
            ctx.mem.abort();

            again = ctx.mem.get(eid);
            assert again is not None;
            assert _as_any(again).archetype.w == 1 , (
                "abort rolled the edge's write back, so the session must read the "
                f"edge from the database again; it kept w={_as_any(again).archetype.w}"
            );

            _as_any(again).archetype.w = 5;
            ctx.mem.mark_dirty(again);
            ctx.mem.commit();
            assert _stored(ctx, eid, "w") == "5" , (
                "the re-run writes the same value the aborted attempt flushed; it "
                "must reach the database, at the version the database holds"
            );
        } finally {
            JacRuntime.exec_ctx = old;
            ctx.close();
        }
    }
}


test "consequence 3: a conflict after an abort does not delete rows the aborted attempt touched" {
    with TemporaryDirectory() as td {
        old = JacRuntime.exec_ctx;
        seed = _ctx(td);
        JacRuntime.exec_ctx = seed;
        tid: UUID;
        uid: UUID;
        try {
            tid = _loose(seed, 1).ensure_id();
            uid = _loose(seed, 7).ensure_id();
            seed.mem.commit();
        } finally {
            JacRuntime.exec_ctx = old;
            seed.close();
        }
        ctx = _ctx(td);
        JacRuntime.exec_ctx = ctx;
        try {
            # Attempt one writes the tally and is aborted.
            first = ctx.mem.get(tid);
            assert first is not None;
            _as_any(first).archetype.n = 2;
            ctx.mem.mark_dirty(first);
            ctx.mem.flush();
            ctx.mem.abort();

            # Attempt two never loads it, and its COMMIT hits a conflict; the
            # attempt after that commits.
            assert ctx.mem.get(uid) is not None;
            left = _fail_commits(_sess(ctx));
            try {
                ctx.mem.commit();
            } except WriteConflict {
                ctx.mem.abort();
            }
            assert left[0] == 0 , "the injected COMMIT failure never fired";
            assert ctx.mem.get(uid) is not None;
            ctx.mem.commit();

            assert _stored(ctx, tid, "n") == "1" , (
                "a row the aborted attempt changed is not in memory because abort "
                "evicted it, not because anyone deleted it; the database holds "
                f"n={_stored(ctx, tid, 'n')}"
            );
        } finally {
            JacRuntime.exec_ctx = old;
            ctx.close();
        }
    }
}


"""A swallowed failed statement ends the transaction under the session. The
flushed write is sent again, unless the statement failed on a serialization
conflict: then what the transaction read is gone too, and the unit is lost,
whether or not it had flushed anything yet."""
test "a transaction Postgres rolled back on a failed statement does not lose its flushed writes" {
    serialization_failure = (
        "DO $$ BEGIN RAISE EXCEPTION 'could not serialize access' "
        "USING ERRCODE = '40001'; END $$"
    );
    for (probe, conflict, flushed) in [
        ("SELECT 1 / 0", False, True),
        (serialization_failure, True, True),
        (serialization_failure, True, False)
    ] {
        with TemporaryDirectory() as td {
            old = JacRuntime.exec_ctx;
            ctx = _ctx(td);
            JacRuntime.exec_ctx = ctx;
            try {
                t = RTally(n=1);
                root ++> t;
                ctx.mem.commit();
                tid: UUID = _as_any(t).__jac__.id;

                if flushed {
                    t.n = 2;
                    ctx.mem.mark_dirty(_as_any(t).__jac__);
                    ctx.mem.flush();
                } else {
                    _sess(ctx).read_barrier();
                }
                failed = False;
                try {
                    _as_any(ctx.mem.store).rows(probe, {});
                } except PgWireError {
                    failed = True;
                }
                if not flushed {
                    t.n = 2;
                    ctx.mem.mark_dirty(_as_any(t).__jac__);
                }
                assert failed , f"the probe statement must fail: {probe}";
                assert not _as_any(ctx.mem.store).in_txn() , (
                    "a failed statement ends the transaction it ran in"
                );

                raised = False;
                try {
                    ctx.mem.commit();
                } except WriteConflict {
                    raised = True;
                }
                assert raised == conflict , (
                    f"after {probe} (flushed={flushed}) the commit raised={raised}, "
                    f"expected {conflict}"
                );
                assert _stored(ctx, tid, "n") == ("1" if conflict else "2") , (
                    f"after {probe} the database holds n={_stored(ctx, tid, 'n')}: "
                    "a write is sent again only when its transaction died for a "
                    "reason that leaves its reads valid"
                );
            } finally {
                JacRuntime.exec_ctx = old;
                ctx.close();
            }
        }
    }
}


test "a transaction another writer joined is re-run, never replayed without that writer" {
    with TemporaryDirectory() as td {
        old = JacRuntime.exec_ctx;
        ctx = _ctx(td);
        JacRuntime.exec_ctx = ctx;
        try {
            sess = _sess(ctx);
            fresh = _loose(ctx, 1);
            # What the outbox does to enqueue an effect atomically with the
            # request: take the session's store, join its transaction, and
            # write a row of its own.
            store = _as_any(sess.store);
            sess.ensure_writable_txn();
            store.kv_put("rb_joined", "enqueued");
            left = _fail_commits(sess);
            raised = False;
            try {
                ctx.mem.commit();
            } except WriteConflict {
                raised = True;
            }
            assert left[0] == 0 , "the injected COMMIT failure never fired";
            assert raised , (
                "the rolled-back transaction carried a write the session does not "
                "own and cannot send again; committing only the session's half "
                "would drop it, so the unit has to be re-run"
            );
            assert _stored(ctx, fresh.ensure_id(), "n") is None , (
                "the session's half was committed without the joined write"
            );
            assert store.kv_get("rb_joined") is None , (
                "the joined write was rolled back with the transaction"
            );

            # A caller that swallows the conflict and commits again (the
            # walk's own end-of-walk commit does) must not get the half either.
            again = False;
            try {
                ctx.mem.commit();
            } except WriteConflict {
                again = True;
            }
            assert again , "a lost unit committed on the next call";
            assert _stored(ctx, fresh.ensure_id(), "n") is None;

            # The re-run: abort, do both writes again, commit.
            ctx.mem.abort();
            redo = _loose(ctx, 1);
            sess.ensure_writable_txn();
            store.kv_put("rb_joined", "enqueued");
            ctx.mem.commit();
            assert _stored(ctx, redo.ensure_id(), "n") == "1";
            assert store.kv_get("rb_joined") == "enqueued";
        } finally {
            JacRuntime.exec_ctx = old;
            ctx.close();
        }
    }
}


test "a unit that cannot be replayed ends at its exit, and the session is usable again" {
    with TemporaryDirectory() as td {
        old = JacRuntime.exec_ctx;
        ctx = _ctx(td);
        JacRuntime.exec_ctx = ctx;
        try {
            sess = _sess(ctx);
            store = _as_any(sess.store);
            sess.unit_enter();
            lost = _loose(ctx, 1);
            sess.ensure_writable_txn();
            store.kv_put("rb_unit", "enqueued");
            _fail_commits(sess);
            # The end-of-walk commit swallows whatever its commit raises.
            try {
                ctx.mem.commit();
            } except WriteConflict {}
            raised = False;
            try {
                sess.unit_exit();
            } except WriteConflict {
                raised = True;
            }
            assert raised , (
                "the unit's owner must hear that the unit was lost, even though "
                "the commit that lost it had its exception swallowed"
            );
            assert sess.unit_depth() == 0;

            # The unit is over and took its work with it; the next one commits.
            kept = _loose(ctx, 2);
            ctx.mem.commit();
            assert _stored(ctx, kept.ensure_id(), "n") == "2";
            assert _stored(ctx, lost.ensure_id(), "n") is None , (
                "half of the lost unit was committed by the unit after it"
            );
            assert store.kv_get("rb_unit") is None;
        } finally {
            JacRuntime.exec_ctx = old;
            ctx.close();
        }
    }
}


test "a rolled-back first write of a type registers the type again" {
    with TemporaryDirectory() as td {
        old = JacRuntime.exec_ctx;
        ctx = _ctx(td);
        JacRuntime.exec_ctx = ctx;
        try {
            store = _as_any(ctx.mem.store);
            first: NodeAnchor = _as_any(RTallyKind(n=1)).__jac__;
            first.persistent = True;
            ctx.mem.put(first);
            ctx.mem.flush();
            ctx.mem.abort();

            again: NodeAnchor = _as_any(RTallyKind(n=1)).__jac__;
            again.persistent = True;
            ctx.mem.put(again);
            ctx.mem.commit();

            probe = store.new_session();
            try {
                kinds = probe.subtype_names(storage_type(RTally));
            } finally {
                probe.close();
            }
            assert storage_type(RTallyKind) in kinds , (
                "the type's ancestry rows were rolled back with the aborted "
                "attempt, so the committed write has to register them again; "
                f"subtypes of RTally are {kinds}"
            );
        } finally {
            JacRuntime.exec_ctx = old;
            ctx.close();
        }
    }
}


test "a commit does not write back anchors it only loaded" {
    with TemporaryDirectory() as td {
        old = JacRuntime.exec_ctx;
        seed = _ctx(td);
        JacRuntime.exec_ctx = seed;
        ids: list[UUID] = [];
        before: list[int] = [];
        try {
            t = RTally(n=1);
            root +>:RLink(w=1):+> t;
            seed.mem.commit();
            tanch = _as_any(t).__jac__;
            ids = [_as_any(root).__jac__.id, tanch.id, tanch.edges[0].id];
            before = [_version(seed, id) for id in ids];
        } finally {
            JacRuntime.exec_ctx = old;
            seed.close();
        }
        ctx = _ctx(td);
        JacRuntime.exec_ctx = ctx;
        try {
            # A root with an edge, a node with an edge, and the edge itself:
            # walk them so every edge list is loaded, then commit.
            assert len([root-->]) == 1;
            assert len(ctx.mem.batch_get(ids)) == len(ids);
            ctx.mem.commit();
            after = [_version(ctx, id) for id in ids];
            assert after == before , (
                "the hash taken when an anchor is loaded is the one a commit "
                "compares against; a mismatch writes every loaded anchor back. "
                f"Versions went {before} -> {after}"
            );
        } finally {
            JacRuntime.exec_ctx = old;
            ctx.close();
        }
    }
}


test "a loaded anchor is hashed once (#9410)" {
    with TemporaryDirectory() as td {
        old = JacRuntime.exec_ctx;
        seed = _ctx(td);
        JacRuntime.exec_ctx = seed;
        ids: list[UUID] = [];
        try {
            ids = [_loose(seed, n).ensure_id() for n in range(4)];
            seed.mem.commit();
        } finally {
            JacRuntime.exec_ctx = old;
            seed.close();
        }
        ctx = _ctx(td);
        JacRuntime.exec_ctx = ctx;
        dumps_calls: list[int] = [];
        import json;
        real_dumps = json.dumps;
        def counting_dumps(*args: any, **kwargs: any) -> str {
            if kwargs.get("sort_keys") {
                dumps_calls.append(1);
            }
            return real_dumps(*args, **kwargs);
        }
        try {
            # Root resolution loads and may persist roots of its own; take it
            # before the counted load.
            _ = ctx.user_root;
            ctx.mem.commit();
            json.dumps = counting_dumps;
            try {
                loaded = ctx.mem.batch_get(ids);
            } finally {
                json.dumps = real_dumps;
            }
            assert len(loaded) == len(ids);
            assert len(dumps_calls) <= len(ids) , (
                f"loading {len(ids)} anchors hashed {len(dumps_calls)} times; each "
                "anchor's stored form is hashed at most once, when it is deserialized"
            );
            # The load-time hash is the one the next commit compares against:
            # an unchanged anchor must not be written back.
            ctx.mem.commit();
            for id in ids {
                assert _version(ctx, id) == 0 , (
                    "a loaded, unchanged anchor was rewritten by the next commit: "
                    "its load-time hash does not match its flush-time hash"
                );
            }
        } finally {
            JacRuntime.exec_ctx = old;
            ctx.close();
        }
    }
}


test "loading anchors hashes none of them, even those whose fields can change in place" {
    with TemporaryDirectory() as td {
        old = JacRuntime.exec_ctx;
        seed = _ctx(td);
        JacRuntime.exec_ctx = seed;
        ids: list[UUID] = [];
        bag_id = UUID(int=0);
        try {
            ids = [_loose(seed, n).ensure_id() for n in range(4)];
            bag: NodeAnchor = _as_any(RBag(items=[1])).__jac__;
            bag.persistent = True;
            seed.mem.put(bag);
            bag_id = bag.ensure_id();
            seed.mem.commit();
        } finally {
            JacRuntime.exec_ctx = old;
            seed.close();
        }
        ctx = _ctx(td);
        JacRuntime.exec_ctx = ctx;
        dumps_calls: list[int] = [];
        import json;
        real_dumps = json.dumps;
        def counting_dumps(*args: any, **kwargs: any) -> str {
            if kwargs.get("sort_keys") {
                dumps_calls.append(1);
            }
            return real_dumps(*args, **kwargs);
        }
        try {
            _ = ctx.user_root;
            ctx.mem.commit();
            json.dumps = counting_dumps;
            try {
                loaded = ctx.mem.batch_get(ids + [bag_id]);
            } finally {
                json.dumps = real_dumps;
            }
            assert len(loaded) == len(ids) + 1;
            assert dumps_calls == [] , (
                f"loading five anchors hashed {len(dumps_calls)} stored forms; the "
                "one holding a list keeps a field baseline instead of a hash"
            );
            assert all(loaded[i].hash != 0 for i in ids + [bag_id]) , (
                "a loaded anchor must not look newly created to access checks"
            );
            _as_any(loaded[bag_id].archetype).items.append(2);
            _as_any(loaded[ids[0]].archetype).n = 7;
            ctx.mem.commit();
            assert _stored(ctx, bag_id, "items") == "[1, 2]";
            assert _stored(ctx, ids[0], "n") == "7";
        } finally {
            JacRuntime.exec_ctx = old;
            ctx.close();
        }
    }
}


test "frozen_value accepts exactly the immutable value kinds" {
    import from decimal { Decimal }
    import from datetime { date, datetime, time, timedelta }
    import from jaclang.data.serializer { frozen_value }
    import from jaclang.data.store { TxnIsolation }
    frozen = [
        None,
        True,
        0,
        1.5,
        complex(0, 2),
        "s",
        bytes([98]),
        Decimal("1.0"),
        UUID(int=1),
        date(2026, 1, 1),
        datetime(2026, 1, 1),
        time(1),
        timedelta(1),
        TxnIsolation.SERIALIZABLE,
        (1, "a", (None, 2)),
        frozenset({1, 2})
    ];
    thawed = [[1], {"a": 1}, {1}, object(), (1, [2]), bytearray(3)];
    for v in frozen {
        assert frozen_value(v) , f"{v!r} should count as immutable";
    }
    for v in thawed {
        assert not frozen_value(v) , f"{v!r} can change in place";
    }
}


test "a commit hashes no loaded anchor, and still finds every in-place change" {
    with TemporaryDirectory() as td {
        old = JacRuntime.exec_ctx;
        seed = _ctx(td);
        JacRuntime.exec_ctx = seed;
        ids: list[UUID] = [];
        bag_id = UUID(int=0);
        shelf_id = UUID(int=0);
        bin_id = UUID(int=0);
        try {
            ids = [_loose(seed, n).ensure_id() for n in range(4)];
            shelved: NodeAnchor = _as_any(RShelved()).__jac__;
            shelved.persistent = True;
            seed.mem.put(shelved);
            shelf_id = shelved.ensure_id();
            bag: NodeAnchor = _as_any(RBag(items=[1])).__jac__;
            bag.persistent = True;
            seed.mem.put(bag);
            bag_id = bag.ensure_id();
            filled: NodeAnchor = _as_any(
                RBin(
                    items=[1, 2, 3],
                    tags={"a": 1},
                    nest={"a": [1]},
                    flex=[1],
                    label=RLabel(name="a")
                )
            ).__jac__;
            setattr(
                filled.archetype,
                "__jac_attic__",
                {"legacy": {"value": 1, "reason": "dropped"}}
            );
            filled.persistent = True;
            seed.mem.put(filled);
            bin_id = filled.ensure_id();
            seed.mem.commit();
        } finally {
            JacRuntime.exec_ctx = old;
            seed.close();
        }
        ctx = _ctx(td);
        JacRuntime.exec_ctx = ctx;
        dumps_calls: list[int] = [];
        import json;
        real_dumps = json.dumps;
        def counting_dumps(*args: any, **kwargs: any) -> str {
            if kwargs.get("sort_keys") {
                dumps_calls.append(1);
            }
            return real_dumps(*args, **kwargs);
        }
        try {
            _ = ctx.user_root;
            ctx.mem.commit();
            loaded: dict[UUID, any] = {};
            json.dumps = counting_dumps;
            try {
                loaded = ctx.mem.batch_get(ids + [bag_id, bin_id]);
                for _ in range(3) {
                    ctx.mem.commit();
                }
            } finally {
                json.dumps = real_dumps;
            }
            assert len(loaded) == len(ids) + 2;
            assert dumps_calls == [] , (
                f"loading and three commits hashed {len(dumps_calls)} stored forms; "
                "nothing changed, so each field only needs comparing to its baseline"
            );
            _as_any(loaded[bag_id].archetype).items.append(2);
            ctx.mem.commit();
            assert _stored(ctx, bag_id, "items") == "[1, 2]" , (
                "an in-place append to a list field must still be found and written"
            );
            _as_any(loaded[ids[0]].archetype).n = 41;
            ctx.mem.commit();
            assert _stored(ctx, ids[0], "n") == "41" , (
                "a field write on an anchor with only scalar fields must still land"
            );
            delattr(_as_any(loaded[ids[0]].archetype), "n");
            ctx.mem.commit();
            assert _stored(ctx, ids[0], "n") == "0" , (
                "deleting a field exposes its default; the anchor must be written"
            );
            shelf = ctx.mem.batch_get([shelf_id])[shelf_id];
            _as_any(shelf.archetype).shelf.value.append(2);
            ctx.mem.commit();
            assert _stored(ctx, shelf_id, "shelf") == "[1, 2]" , (
                "an enum whose value is a list can change in place; it must be scanned"
            );
            held = _as_any(loaded[bin_id].archetype);
            changes: list[tuple[str, any, str, str]] = [
                (
                    "a list item set",
                    lambda { held.items[0] = 5; },
                    "items",
                    "[5, 2, 3]"
                ),
                (
                    "a slice assignment",
                    lambda { held.items[1:] = [7]; },
                    "items",
                    "[5, 7]"
                ),
                (
                    "an in-place sort",
                    lambda { held.items.sort(reverse=True); },
                    "items",
                    "[7, 5]"
                ),
                (
                    "a dict item set",
                    lambda { held.tags["b"] = 2; },
                    "tags",
                    '{"a": 1, "b": 2}'
                ),
                ("a dict pop", lambda { held.tags.pop("a"); }, "tags", '{"b": 2}'),
                (
                    "a list inside a dict",
                    lambda { held.nest["a"].append(2); },
                    "nest",
                    '{"a": [1, 2]}'
                ),
                (
                    "an int turned bool",
                    lambda { held.flex[0] = True; },
                    "flex",
                    "[true]"
                ),
                ("a bool turned int", lambda { held.flex[0] = 1; }, "flex", "[1]"),
                (
                    "an int turned float",
                    lambda { held.flex[0] = 1.0; },
                    "flex",
                    "[1.0]"
                ),
                (
                    "a preserved field in the attic",
                    lambda { held.__jac_attic__["legacy"]["value"] = 2; },
                    "__jac_attic__",
                    '"value": 2'
                ),
                ("an object's field", lambda { held.label.name = "b"; }, "label", '"b"')
            ];
            import from jaclang.data.serializer { Serializer }
            label_forms: list[str] = [];
            real_attrs = Serializer._serialize_attrs;
            def counting_attrs(*args: any, **kwargs: any) -> any {
                if isinstance(args[0], RLabel) {
                    label_forms.append(args[0].name);
                }
                return real_attrs(*args, **kwargs);
            }
            for (label, change, field, expected) in changes {
                change();
                label_forms.clear();
                Serializer._serialize_attrs = counting_attrs;
                try {
                    ctx.mem.commit();
                } finally {
                    Serializer._serialize_attrs = real_attrs;
                }
                stored = _stored(ctx, bin_id, field) or "";
                assert expected in stored , f"{label} was not written: {field} is {stored}";
            }
            assert label_forms == ["b", "b"] , (
                f"the changed object was serialized {len(
                    label_forms
                )} times; once finds "
                "the change, once makes the row, and the row is the new baseline"
            );
        } finally {
            JacRuntime.exec_ctx = old;
            ctx.close();
        }
    }
}


test "a loaded anchor's frozen verdict ends at its next field write" {
    with TemporaryDirectory() as td {
        old = JacRuntime.exec_ctx;
        seed = _ctx(td);
        JacRuntime.exec_ctx = seed;
        ids: list[UUID] = [];
        try {
            for _ in range(2) {
                vary: NodeAnchor = _as_any(RVary()).__jac__;
                vary.persistent = True;
                seed.mem.put(vary);
                ids.append(vary.ensure_id());
            }
            seed.mem.commit();
        } finally {
            JacRuntime.exec_ctx = old;
            seed.close();
        }
        ctx = _ctx(td);
        JacRuntime.exec_ctx = ctx;
        try {
            _ = ctx.user_root;
            ctx.mem.commit();
            loaded = ctx.mem.batch_get(ids);
            assert len(loaded) == 2 , loaded;
            ctx.mem.commit();
            tracked = _as_any(loaded[ids[0]].archetype);
            tracked.v = [1];
            ctx.mem.commit();
            tracked.v.append(2);
            ctx.mem.commit();
            assert _stored(ctx, ids[0], "v") == "[1, 2]" , (
                "a field that now holds a list must be scanned for in-place changes"
            );
            untracked = loaded[ids[1]];
            untracked.persistent = False;
            _as_any(untracked.archetype).v = [3];
            untracked.persistent = True;
            ctx.mem.commit();
            assert _stored(ctx, ids[1], "v") == "[3]" , (
                "a write made while the anchor was not persistent must still be found"
            );
        } finally {
            JacRuntime.exec_ctx = old;
            ctx.close();
        }
    }
}


test "commits after a sealed scan skip in-place scans until user code runs again" {
    with TemporaryDirectory() as td {
        old = JacRuntime.exec_ctx;
        seed = _ctx(td);
        JacRuntime.exec_ctx = seed;
        bag_id = UUID(int=0);
        scalar_id = UUID(int=0);
        try {
            scalar_id = _loose(seed, 1).ensure_id();
            bag: NodeAnchor = _as_any(RBag(items=[1])).__jac__;
            bag.persistent = True;
            seed.mem.put(bag);
            bag_id = bag.ensure_id();
            seed.mem.commit();
        } finally {
            JacRuntime.exec_ctx = old;
            seed.close();
        }
        ctx = _ctx(td);
        JacRuntime.exec_ctx = ctx;
        dumps_calls: list[int] = [];
        import json;
        real_dumps = json.dumps;
        def counting_dumps(*args: any, **kwargs: any) -> str {
            if kwargs.get("sort_keys") {
                dumps_calls.append(1);
            }
            return real_dumps(*args, **kwargs);
        }
        try {
            _ = ctx.user_root;
            loaded = ctx.mem.batch_get([bag_id, scalar_id]);
            bag_arch = _as_any(loaded[bag_id].archetype);
            ctx.mem.commit();
            ctx.mem.seal_scan();
            json.dumps = counting_dumps;
            try {
                ctx.mem.commit();
                ctx.mem.commit();
            } finally {
                json.dumps = real_dumps;
            }
            assert dumps_calls == [] , (
                f"two commits after a sealed scan hashed {len(dumps_calls)} stored "
                "forms; no user code ran, so nothing can have changed in place"
            );
            _as_any(loaded[scalar_id].archetype).n = 9;
            ctx.mem.commit();
            assert _stored(ctx, scalar_id, "n") == "9" , (
                "a field write after a sealed scan must still land"
            );
            ctx.mem.seal_scan();
            ctx.mem.unit_enter();
            bag_arch.items.append(2);
            ctx.mem.unit_exit();
            ctx.mem.commit();
            assert _stored(ctx, bag_id, "items") == "[1, 2]" , (
                "entering a unit runs user code; its in-place change must be scanned"
            );
            ctx.mem.seal_scan();
            def append_three {
                bag_arch.items.append(3);
            }
            ctx.on_commit(append_three);
            ctx.run_pending_effects();
            ctx.mem.seal_scan();
            ctx.mem.commit();
            assert _stored(ctx, bag_id, "items") == "[1, 2, 3]" , (
                "a pending effect runs user code; a seal after it must not skip the scan"
            );
            ctx.mem.seal_scan();
            def append_four {
                bag_arch.items.append(4);
            }
            ctx.mem.on_commit(append_four);
            ctx.mem.commit();
            ctx.mem.seal_scan();
            ctx.mem.commit();
            assert _stored(ctx, bag_id, "items") == "[1, 2, 3, 4]" , (
                "an on_commit callback runs user code; the next commit must scan"
            );
            def commit_then_append {
                ctx.mem.commit();
                bag_arch.items.append(5);
            }
            ctx.mem.on_commit(commit_then_append);
            ctx.mem.commit();
            ctx.mem.seal_scan();
            ctx.mem.commit();
            assert _stored(ctx, bag_id, "items") == "[1, 2, 3, 4, 5]" , (
                "a callback that commits and then appends must not leave a clean scan"
            );
        } finally {
            JacRuntime.exec_ctx = old;
            ctx.close();
        }
    }
}


test "a write the session was not told about survives a retried flush, and one made during the upsert reaches the next commit" {
    with TemporaryDirectory() as td {
        old = JacRuntime.exec_ctx;
        seed = _ctx(td);
        JacRuntime.exec_ctx = seed;
        id = UUID(int=0);
        bag_id = UUID(int=0);
        try {
            id = _loose(seed, 7).ensure_id();
            bag: NodeAnchor = _as_any(RBag(items=[1])).__jac__;
            bag.persistent = True;
            seed.mem.put(bag);
            bag_id = bag.ensure_id();
            seed.mem.commit();
        } finally {
            JacRuntime.exec_ctx = old;
            seed.close();
        }
        ctx = _ctx(td);
        JacRuntime.exec_ctx = ctx;
        other = _sess(ctx).new_session(str(Path(td) / "rb_app.jac"));
        try {
            loaded = other.get(id);
            assert loaded is not None;
            _as_any(loaded.archetype).n = 70;
            assert id not in other._dirty , (
                "the write must reach this session only through the anchor's own mark"
            );
            store: any = other.store;
            real_upsert = store.upsert;
            left = [1];
            def failing_upsert(rows: any) {
                if left[0] > 0 {
                    left[0] -= 1;
                    raise PgWireError(
                        {
                            "C": "57014",
                            "M": "canceling statement due to statement timeout"
                        }
                    );
                }
                real_upsert(rows);
            }
            store.upsert = failing_upsert;
            try {
                other.commit();
            } except PgWireError {}
            assert left == [0] , "the first upsert was never attempted";
            other.commit();
            assert _stored(ctx, id, "n") == "70" , (
                "a field write whose first upsert failed was dropped by the retry"
            );
        } finally {
            other.close();
            JacRuntime.exec_ctx = old;
            ctx.close();
        }
        during = _ctx(td);
        JacRuntime.exec_ctx = during;
        try {
            _ = during.user_root;
            bag_arch = _as_any(during.mem.batch_get([bag_id])[bag_id].archetype);
            bag_arch.items.append(2);
            store: any = during.mem.store;
            real_upsert = store.upsert;
            def racing_upsert(rows: any) {
                bag_arch.items.append(3);
                real_upsert(rows);
            }
            store.upsert = racing_upsert;
            try {
                during.mem.commit();
            } finally {
                store.upsert = real_upsert;
            }
            assert _stored(during, bag_id, "items") == "[1, 2]" , (
                "the row holds what was serialized; the append during the upsert came later"
            );
            during.mem.commit();
            assert _stored(during, bag_id, "items") == "[1, 2, 3]" , (
                "an append made while the row was being written must reach the next "
                "commit; a baseline taken from the live fields after the upsert hides it"
            );
        } finally {
            JacRuntime.exec_ctx = old;
            during.close();
        }
    }
}


test "run_request re-runs a unit that ended in a conflict, and runs only the committed attempt's on_commit callbacks" {
    for commits_inside in [False, True] {
        with TemporaryDirectory() as td {
            old = JacRuntime.exec_ctx;
            ctx = _ctx(td);
            JacRuntime.exec_ctx = ctx;
            fired: list[str] = [];
            try {
                sess = _sess(ctx);
                assert sess.store is not None;
                ctx.on_commit(lambda { fired.append("before the unit"); });
                calls: list[int] = [];
                def body -> str {
                    calls.append(1);
                    attempt = len(calls);
                    if commits_inside {
                        JacRuntime.commit();
                    }
                    ctx.on_commit(lambda { fired.append(f"attempt {attempt}"); });
                    if attempt == 1 {
                        raise WriteConflict(anchor_id=UUID(int=0));
                    }
                    return "done";
                }
                assert sess.run_request(body) == "done" , (
                    "a conflict is what run_request exists to re-run"
                );
                assert len(calls) == 2;
            } finally {
                JacRuntime.exec_ctx = old;
                ctx.close();
            }
            assert fired == ["before the unit", "attempt 2"] , (
                "the attempt that lost its conflict was rolled back, so its callback "
                f"must not run (commit inside the unit: {commits_inside}): {fired}"
            );
        }
    }
}


test "run_request joins a unit or a run_request around it on its thread, so a conflict re-runs the outer one with its writes" {
    with TemporaryDirectory() as td {
        old = JacRuntime.exec_ctx;
        ctx = _ctx(td);
        JacRuntime.exec_ctx = ctx;
        try {
            sess = _sess(ctx);
            assert sess.store is not None;
            sess.unit_enter();
            outer = _loose(ctx, 5).ensure_id();
            calls: list[int] = [];
            def body {
                calls.append(1);
                raise WriteConflict(anchor_id=UUID(int=0));
            }
            surfaced = False;
            try {
                sess.run_request(body);
            } except WriteConflict {
                surfaced = True;
            }
            assert surfaced and len(calls) == 1 , (
                "inside a unit the enclosing loop owns the re-run; run_request ran "
                f"the body {len(calls)} times"
            );
            sess.commit();
            sess.unit_exit();
            assert _stored(ctx, outer, "n") == "5" , (
                "the nested conflict rolled back the enclosing unit's own write"
            );

            outers: list[UUID] = [];
            inners: list[int] = [];
            def inner_body {
                inners.append(1);
                if len(inners) == 1 {
                    raise WriteConflict(anchor_id=UUID(int=0));
                }
            }
            def outer_body {
                outers.append(_loose(ctx, 7).ensure_id());
                sess.run_request(inner_body);
            }
            sess.run_request(outer_body);
            assert (len(outers), len(inners)) == (2, 2) , (
                "an inner conflict re-runs the outer run_request from the top; outer "
                f"ran {len(outers)} times, inner {len(inners)}"
            );
            assert _stored(ctx, outers[-1], "n") == "7" , (
                "the inner run_request's conflict dropped the outer one's write"
            );

            committed: list[str | None] = [];
            def other_body -> UUID {
                return _loose(ctx, 9).ensure_id();
            }
            def other_thread {
                id = sess.run_request(other_body);
                committed.append(_stored(ctx, id, "n"));
            }
            def waits_for_other {
                worker = threading.Thread(target=other_thread);
                worker.start();
                worker.join();
            }
            assert _stored(ctx, sess.run_request(other_body), "n") == "9" , (
                "a run_request after an earlier one ended is a unit of its own again"
            );
            sess.run_request(waits_for_other);
            assert committed == ["9"] , (
                "a run_request on another thread is a unit of its own and commits "
                f"before it returns: {committed}"
            );
        } finally {
            JacRuntime.exec_ctx = old;
            ctx.close();
        }
    }
}

test "run_request waits its turn on the node it lost unless it runs on an event loop, and leaves no transaction or turn behind when it stops" {
    import from jaclang.project.config { JacConfig, get_explicit_config, set_config }
    prior = get_explicit_config();
    set_config(JacConfig.from_toml_str("[serve]\nconflict_max_attempts = 2\n"));
    try {
        for (mode, turns, stops_with) in [
            ("off any event loop", [0, 1], WriteConflict),
            ("on an event loop", [0, 0], WriteConflict),
            ("taking the turn fails", [0], RuntimeError)
        ] {
            with TemporaryDirectory() as td {
                old = JacRuntime.exec_ctx;
                seed = _ctx(td);
                JacRuntime.exec_ctx = seed;
                xid: UUID;
                try {
                    _ = seed.user_root;
                    xid = _loose(seed, 1).ensure_id();
                    seed.mem.commit();
                } finally {
                    JacRuntime.exec_ctx = old;
                    seed.close();
                }
                ctx = _ctx(td);
                JacRuntime.exec_ctx = ctx;
                try {
                    store = _as_any(_sess(ctx).store);
                    if mode == "taking the turn fails" {
                        def broken_lock(ids: list[UUID]) {
                            raise RuntimeError(
                                "connection reset while pinning the turn"
                            );
                        }
                        store.lock_rows = broken_lock;
                    }
                    held: list[int] = [];
                    def body {
                        held.append(_queue_holders(ctx, xid));
                        mine = ctx.mem.get(xid);
                        assert mine is not None;
                        _as_any(mine).archetype.n += 1;
                        ctx.mem.mark_dirty(mine);
                        if len(held) > 1 {
                            raise WriteConflict(anchor_id=xid);
                        }
                        rival = _ctx(td);
                        JacRuntime.exec_ctx = rival;
                        try {
                            theirs = rival.mem.get(xid);
                            assert theirs is not None;
                            _as_any(theirs).archetype.n = 99;
                            rival.mem.mark_dirty(theirs);
                            rival.mem.commit();
                        } finally {
                            rival.close();
                            JacRuntime.exec_ctx = ctx;
                        }
                    }
                    async def from_loop {
                        _sess(ctx).run_request(body);
                    }
                    stopped: any = None;
                    try {
                        if mode == "on an event loop" {
                            asyncio.run(from_loop());
                        } else {
                            _sess(ctx).run_request(body);
                        }
                    } except Exception as e {
                        stopped = e;
                    }
                    assert isinstance(stopped, stops_with) , f"{mode}: stopped with {stopped!r}";
                    assert held == turns , (
                        f"{mode}: holders of the node's turn queue per attempt were "
                        f"{held}, expected {turns}. Off a loop the attempt after a lost "
                        "conflict waits its turn the way a request does; on a loop it "
                        "must not block the loop waiting for one"
                    );
                    assert not store.in_txn() , f"{mode}: a transaction is left open";
                    assert _queue_holders(ctx, xid) == 0 , (
                        f"{mode}: a unit that stopped still holds the node's turn queue"
                    );
                    assert _stored(ctx, xid, "n") == "99";
                } finally {
                    JacRuntime.exec_ctx = old;
                    ctx.close();
                }
            }
        }
    } finally {
        set_config(prior);
    }
}


"""The vote fixture behind the server's own execution manager, so a walker
runs through the real conflict loop. Returns the manager, the fixture's
walkers by name, and the fixture module (for its switches and run counter)."""
def _vote_app(td: str) -> tuple[any, dict[str, any], any] {
    import sys;
    import from jaclang.compiler.driver.application { prepare_application }
    import from jaclang.server.server {
        ExecutionManager,
        ModuleIntrospector,
        UserManager
    }
    jac_file = str((Path(FIXTURES) / "occ_vote.jac").resolve());
    introspector = ModuleIntrospector(
        module_name="occ_vote", base_path=str(Path(jac_file).parent)
    );
    prepare_application(jac_file, JacRuntime.get_program(), str(Path(jac_file).parent));
    introspector.load();
    walkers = introspector.get_walkers();
    user_mgr = UserManager(base_path=td);
    exec_mgr = ExecutionManager(base_path=td, user_manager=user_mgr);
    user_mgr.create_internal_user("voter", "pw");
    mod = sys.modules[walkers["Vote"].__module__];
    mod.runs.clear();
    mod.rival_commits.clear();
    mod.commit_faults.clear();
    mod.failed_commits.clear();
    mod.lock_exhaustions.clear();
    mod.exhausted_queries.clear();
    return (exec_mgr, walkers, mod);
}


"""Run one walker the way a transport does: inside a request scope of its
own, on the database the process context uses."""
def _spawn(
    exec_mgr: any, walker_cls: any, args: (dict[str, any] | None) = None
) -> dict[str, any] {
    ambient = JacRuntime.get_context();
    async def scoped -> any {
        with RequestScope.open(ambient.base_path_dir, ambient.full_target_path) {
            return await exec_mgr.spawn_walker(walker_cls, args or {}, "voter");
        }
    }
    return _as_any(asyncio.run(scoped()));
}


"""Read tiers re-run a writing unit once on their own; these tests count
conflict re-runs, so the unit starts out at SERIALIZABLE."""
def _without_read_tier -> (str | None) {
    prior = os.environ.get(RO_UNITS_ENV);
    os.environ[RO_UNITS_ENV] = "0";
    return prior;
}


def _restore_read_tier(prior: (str | None)) {
    if prior is None {
        os.environ.pop(RO_UNITS_ENV, None);
    } else {
        os.environ[RO_UNITS_ENV] = prior;
    }
}


test "request loop: a conflict re-run starts from the database, not from the rolled-back attempt" {
    prior = _without_read_tier();
    try {
        with TemporaryDirectory() as td {
            (exec_mgr, walkers, mod) = _vote_app(td);
            seeded = _spawn(exec_mgr, walkers["Seed"]);
            assert "error" not in seeded , f"seeding failed: {seeded}";
            mod.rival_commits.append(1);
            voted = _spawn(exec_mgr, walkers["Vote"]);
            assert mod.rival_commits == [] , "the rival writer never ran";
            assert "error" not in voted , (
                "one concurrent writer moved the poll once; the re-run reads the "
                f"new state and must commit, but the request ended with {voted}"
            );
            assert len(mod.runs) == 2 , (
                f"one conflict costs one re-run; the walker ran {len(mod.runs)} times"
            );
            tally = _spawn(exec_mgr, walkers["Tally"]);
            assert tally.get("reports") == [{"cast": True, "total": 101}] , (
                "the re-run must cast the ballot the aborted attempt only flushed, on "
                f"top of the rival write: {tally}"
            );
        }
    } finally {
        _restore_read_tier(prior);
    }
}


test "a scan that ran getters, on a node or on an object it holds, is never sealed" {
    with TemporaryDirectory() as td {
        old = JacRuntime.exec_ctx;
        seed = _ctx(td);
        JacRuntime.exec_ctx = seed;
        bag_id = UUID(int=0);
        peek_id = UUID(int=0);
        holder_id = UUID(int=0);
        try {
            holder: NodeAnchor = _as_any(RPeekHolder(items=[1])).__jac__;
            holder.persistent = True;
            seed.mem.put(holder);
            holder_id = holder.ensure_id();
            bag: NodeAnchor = _as_any(RBag(items=[1])).__jac__;
            bag.persistent = True;
            seed.mem.put(bag);
            bag_id = bag.ensure_id();
            peeker: NodeAnchor = _as_any(RPeeker()).__jac__;
            peeker.persistent = True;
            seed.mem.put(peeker);
            peek_id = peeker.ensure_id();
            seed.mem.commit();
        } finally {
            JacRuntime.exec_ctx = old;
            seed.close();
        }
        ctx = _ctx(td);
        JacRuntime.exec_ctx = ctx;
        try {
            _ = ctx.user_root;
            loaded = ctx.mem.batch_get([bag_id, peek_id]);
            PEEK_TARGETS.append(_as_any(loaded[bag_id].archetype));
            ctx.mem.commit();
            ctx.mem.seal_scan();
            ctx.mem.commit();
            stored = _stored(ctx, bag_id, "items") or "";
            assert "99" in stored , (
                "a getter read during the scan appended to a loaded list; a seal "
                f"must not skip the scan that saves it, but the row holds {stored}"
            );
        } finally {
            PEEK_TARGETS.clear();
            JacRuntime.exec_ctx = old;
            ctx.close();
        }
        later = _ctx(td);
        JacRuntime.exec_ctx = later;
        try {
            _ = later.user_root;
            bags = later.mem.batch_get([bag_id]);
            bag_arch = _as_any(bags[bag_id].archetype);
            later.mem.commit();
            later.mem.seal_scan();
            peekers = later.mem.batch_get([peek_id]);
            PEEK_TARGETS.append(bag_arch);
            _as_any(peekers[peek_id].archetype).n = 1;
            later.mem.commit();
            in_memory = bag_arch.items.count(99);
            later.mem.commit();
            stored = _stored(later, bag_id, "items") or "";
            assert stored.count("99") >= in_memory , (
                "a sealed commit that fell back to a full scan for a getter node "
                f"must clear the seal: {in_memory} appends were in memory, the row holds {stored}"
            );
        } finally {
            PEEK_TARGETS.clear();
            JacRuntime.exec_ctx = old;
            later.close();
        }
        final = _ctx(td);
        JacRuntime.exec_ctx = final;
        try {
            _ = final.user_root;
            bag_arch = _as_any(final.mem.batch_get([bag_id])[bag_id].archetype);
            peek_arch = _as_any(final.mem.batch_get([peek_id])[peek_id].archetype);
            bag_arch.items.append(5);
            peek_arch.n = 2;
            PEEK_TARGETS.append(bag_arch);
            final.mem.commit();
            PEEK_TARGETS.clear();
            final.mem.commit();
            in_memory = bag_arch.items.count(99);
            stored = _stored(final, bag_id, "items") or "";
            assert in_memory > 0 and stored.count("99") == in_memory , (
                "a getter appended to a list already captured for writing; once the "
                f"getters stop, the append must still be saved: {in_memory} in memory, "
                f"the row holds {stored}"
            );
        } finally {
            PEEK_TARGETS.clear();
            JacRuntime.exec_ctx = old;
            final.close();
        }
        nested = _ctx(td);
        JacRuntime.exec_ctx = nested;
        try {
            _ = nested.user_root;
            holder_arch = _as_any(
                nested.mem.batch_get([holder_id])[holder_id].archetype
            );
            holder_arch.label = RPeekLabel(name="a");
            nested.mem.commit();
            PEEK_TARGETS.append(holder_arch);
            nested.mem.commit();
            nested.mem.seal_scan();
            nested.mem.commit();
            PEEK_TARGETS.clear();
            nested.mem.commit();
            in_memory = holder_arch.items.count(99);
            stored = _stored(nested, holder_id, "items") or "";
            assert in_memory > 0 and stored.count("99") == in_memory , (
                "a getter on an object the node holds appended to the node's own "
                "list after the scan compared it; the scan must save it and stay "
                f"unsealed: {in_memory} in memory, the row holds {stored}"
            );
        } finally {
            PEEK_TARGETS.clear();
            JacRuntime.exec_ctx = old;
            nested.close();
        }
    }
}


class TrackedList(list) {}

class TrackedDict(dict) {}

test "only plain response data seals the scan" {
    import from jaclang.server.server { _plain_value }
    assert _plain_value({"a": [1, (2.5, "x")], "b": None, "c": True}) , (
        "nested primitives, lists, tuples and dicts are plain"
    );
    assert not _plain_value([TrackedList([1])]) , (
        "a list subclass can run its own __iter__; it must not count as plain"
    );
    assert not _plain_value(TrackedDict(a=1)) , "a dict subclass is not plain";
    assert not _plain_value({(1, 2): 3}) , "a dict keyed by a tuple is not plain";
    assert not _plain_value([RBag()]) , "an archetype is not plain";
}


test "request loop: the response shows what on_commit callbacks changed" {
    with TemporaryDirectory() as td {
        (exec_mgr, walkers, _) = _vote_app(td);
        delivered = _spawn(exec_mgr, walkers["Deliver"]);
        assert delivered.get("reports") == [{"sent": True}] , (
            "the callback runs at the response commit, before the response is "
            f"serialized, so the client must see its change: {delivered}"
        );
    }
}


test "request loop: a COMMIT conflict re-runs the walker, which counts the vote once" {
    prior = _without_read_tier();
    try {
        with TemporaryDirectory() as td {
            (exec_mgr, walkers, mod) = _vote_app(td);
            seeded = _spawn(exec_mgr, walkers["Seed"]);
            assert "error" not in seeded , f"seeding failed: {seeded}";
            mod.commit_faults.append(1);
            voted = _spawn(exec_mgr, walkers["Vote"]);
            assert mod.commit_faults == [] , "the COMMIT failure was never armed";
            assert "error" not in voted , f"the vote failed: {voted}";
            assert len(mod.runs) == 2 , (
                "the failed COMMIT lost the reads the vote was computed from, so "
                f"the walker must run again; it ran {len(mod.runs)} times"
            );
            tally = _spawn(exec_mgr, walkers["Tally"]);
            assert tally.get("reports") == [{"cast": True, "total": 1}] , f"{tally}";
        }
    } finally {
        _restore_read_tier(prior);
    }
}


test "request loop: a read that runs out of predicate locks is retried, not a 500" {
    prior = _without_read_tier();
    try {
        with TemporaryDirectory() as td {
            (exec_mgr, walkers, mod) = _vote_app(td);
            seeded = _spawn(exec_mgr, walkers["Seed"]);
            assert "error" not in seeded , f"seeding failed: {seeded}";
            mod.lock_exhaustions.append(1);
            read = _spawn(exec_mgr, walkers["ReadPoll"]);
            assert mod.lock_exhaustions == [] , "the exhaustion was never armed";
            assert len(mod.exhausted_queries) == 1 , (
                "the read never reached the database, so nothing was exhausted"
            );
            assert "error" not in read , (
                f"an exhausted predicate-lock table failed the request: {read}"
            );
            assert read.get("reports") == [0] , f"{read}";
        }
    } finally {
        _restore_read_tier(prior);
    }
}


test "request loop: a COMMIT that never succeeds is re-run up to conflict_max_attempts, then 409" {
    import from jaclang.server.session { conflict_policy }
    prior = _without_read_tier();
    try {
        with TemporaryDirectory() as td {
            (exec_mgr, walkers, mod) = _vote_app(td);
            seeded = _spawn(exec_mgr, walkers["Seed"]);
            assert "error" not in seeded , f"seeding failed: {seeded}";
            (attempts, _backoff) = conflict_policy();
            mod.commit_faults.extend([1] * attempts);
            voted = _spawn(exec_mgr, walkers["Vote"]);
            assert voted.get("error_code") == "write_conflict" , f"{voted}";
            assert voted.get("http_status") == 409 , f"{voted}";
            assert len(mod.runs) == attempts , (
                f"the request loop owns the re-runs: {attempts} attempts allowed, "
                f"the walker ran {len(mod.runs)} times"
            );
            assert len(mod.failed_commits) == attempts , (
                "each attempt hands its failed COMMIT to the request loop without "
                f"sending it again; {len(mod.failed_commits)} COMMITs failed in "
                f"{attempts} attempts"
            );
            tally = _spawn(exec_mgr, walkers["Tally"]);
            assert tally.get("reports") == [{"cast": False, "total": 0}] , (
                f"a request answered 409 must leave nothing behind: {tally}"
            );
        }
    } finally {
        _restore_read_tier(prior);
    }
}


test "request loop: a plain answer leaves the scan sealed for the session's close" {
    with TemporaryDirectory() as td {
        (exec_mgr, walkers, _) = _vote_app(td);
        assert "error" not in _spawn(exec_mgr, walkers["Seed"]);
        ambient = JacRuntime.get_context();
        async def sealed -> bool {
            with RequestScope.open(ambient.base_path_dir, ambient.full_target_path) {
                await exec_mgr.spawn_walker(walkers["ReadPoll"], {}, "voter");
                return _sess(JacRuntime.get_context())._scan_sealed;
            }
        }
        assert asyncio.run(sealed()) , "the close would scan everything again";
    }
}


"""Run one walker the way code outside a request does: in a request scope of
its own (a thread starts with none), through `run_request` on that scope's
session. Answers like a transport: the walker's reports, or the error."""
def _unit(walker_cls: any, args: dict[str, any]) -> dict[str, any] {
    ambient = JacRuntime.get_context();
    with RequestScope.open(ambient.base_path_dir, ambient.full_target_path) as ctx {
        def body -> any {
            instance = walker_cls(**args);
            JacRuntime.`spawn(instance, ctx.get_root());
            return instance;
        }
        try {
            walked = ctx.mem.run_request(body);
        } except Exception as e {
            return {"error": f"{type(e).__name__}: {e}"};
        }
        return {"reports": list(walked.reports)};
    }
}


"""Run `n` copies of the fixture walker `name` at once after spawning `seed`
(when given): as requests, each in a request scope of its own, or with
`background`, each on a thread of its own through `run_request`. Returns their
responses and how far the number `read` reports moved across the burst."""
def _burst(
    name: str,
    args: dict[str, any],
    read: str,
    n: int,
    seed: str = "",
    background: bool = False
) -> tuple[list[any], int] {
    with TemporaryDirectory() as td {
        (exec_mgr, walkers, mod) = _vote_app(td);
        def call(which: str, given: dict[str, any]) -> any {
            if background {
                return _unit(walkers[which], given);
            }
            return _spawn(exec_mgr, walkers[which], given);
        }
        if seed {
            seeded = call(seed, {});
            assert "error" not in seeded , f"seeding failed: {seeded}";
        }
        start = call(read, {})["reports"][0];
        results: list[any] = [];
        if background {
            import from concurrent.futures { ThreadPoolExecutor }
            with ThreadPoolExecutor(max_workers=n) as pool {
                running = [pool.submit(call, name, args) for _ in range(n)];
                results = [job.result() for job in running];
            }
        } else {
            ambient = JacRuntime.get_context();
            async def one -> any {
                with RequestScope.open(
                    ambient.base_path_dir, ambient.full_target_path
                ) {
                    return await exec_mgr.spawn_walker(walkers[name], args, "voter");
                }
            }
            async def burst -> any {
                return await asyncio.gather(*[one() for _ in range(n)]);
            }
            results = list(_as_any(asyncio.run(burst())));
        }
        final = call(read, {})["reports"][0];
        return (results, final - start);
    }
}


test "ten concurrent writers to one node all land, as requests or through run_request" {
    for (writer, read, busy, background) in [
        ("Bump", "ReadCounter", False, False),
        ("Bump", "ReadCounter", True, False),
        ("Mark", "ReadMarks", False, False),
        ("Bump", "ReadCounter", False, True),
        ("Mark", "ReadMarks", False, True)
    ] {
        (results, landed) = _burst(
            writer,
            {"hold": 0.05, "busy": busy},
            read,
            10,
            seed="SeedCounter",
            background=background
        );
        how = "run_request on threads" if background else "requests";
        refused = [
            r
            for r in results
            if "error" in r
        ];
        assert not refused , (
            f"{len(refused)} of 10 writers to one counter were refused "
            f"({writer}, busy={busy}, {how}): losers raced again instead of "
            f"waiting their turn. First: {refused[0]}"
        );
        assert landed == 10 , (
            f"10 accepted writes moved the counter by {landed} "
            f"({writer}, busy={busy}, {how})"
        );
    }
}


test "request loop: concurrent find-or-create on one root creates the node once" {
    (results, created) = _burst("Enroll", {"hold": 0.05}, "CountProfiles", 3);
    refused = [
        r
        for r in results
        if "error" in r
    ];
    assert not refused , f"{len(refused)} of 3 callers were refused: {refused[0]}";
    assert created == 1 , (
        f"3 callers that found no profile created {created}: a caller whose "
        "COMMIT lost a serialization conflict must re-run and find the winner's "
        "profile, not send its own write again"
    );
}
