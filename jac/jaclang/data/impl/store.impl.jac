glob OUTBOX_SCHEMA_SQL: list[str] = [
         """
    CREATE TABLE IF NOT EXISTS jac_outbox (
        id              TEXT PRIMARY KEY,
        app             TEXT NOT NULL,
        walker          TEXT NOT NULL,
        kwargs          TEXT NOT NULL,
        idempotency_key TEXT NOT NULL UNIQUE,
        attempts        INTEGER NOT NULL DEFAULT 0,
        created_at      DOUBLE PRECISION NOT NULL,
        status          TEXT NOT NULL,
        last_error      TEXT NOT NULL DEFAULT '',
        next_attempt_at DOUBLE PRECISION NOT NULL DEFAULT 0
    )
    """,
         """
    CREATE INDEX IF NOT EXISTS idx_jac_outbox_due
        ON jac_outbox (status, next_attempt_at)
    """,
         """
    CREATE TABLE IF NOT EXISTS jac_outbox_seen (
        idempotency_key TEXT PRIMARY KEY,
        result          TEXT NOT NULL DEFAULT '',
        expires_at      DOUBLE PRECISION NOT NULL
    )
    """
     ],
     _SCHEMA_SQL: list[str] = [
         """
    CREATE TABLE IF NOT EXISTS anchors (
        id             uuid PRIMARY KEY,
        kind           text NOT NULL,
        arch_type      text NOT NULL DEFAULT '',
        arch_module    text NOT NULL DEFAULT '',
        fingerprint    text NOT NULL DEFAULT '',
        root_id        uuid,
        src            uuid,
        dst            uuid,
        undirected     boolean NOT NULL DEFAULT false,
        src_type       text NOT NULL DEFAULT '',
        dst_type       text NOT NULL DEFAULT '',
        props          jsonb NOT NULL DEFAULT '{}'::jsonb,
        format_version integer NOT NULL DEFAULT 1,
        version        bigint NOT NULL DEFAULT 0,
        updated_at     timestamptz NOT NULL DEFAULT now(),
        seq            bigserial
    )
    """,
         """
    CREATE INDEX IF NOT EXISTS idx_anchors_kind_type
        ON anchors (kind, arch_type)
    """,
         """
    CREATE INDEX IF NOT EXISTS idx_anchors_root
        ON anchors (root_id) WHERE root_id IS NOT NULL
    """,
         """
    CREATE TABLE IF NOT EXISTS graph_types (
        type_name text NOT NULL,
        ancestor  text NOT NULL,
        PRIMARY KEY (type_name, ancestor)
    )
    """,
         """
    CREATE TABLE IF NOT EXISTS kv_state (
        key        text PRIMARY KEY,
        value      text NOT NULL,
        expires_at timestamptz,
        updated_at timestamptz NOT NULL DEFAULT now()
    )
    """,
         """
    CREATE TABLE IF NOT EXISTS quarantine (
        missing_id  uuid NOT NULL,
        referrer_id uuid,
        kind        text NOT NULL,
        created_at  timestamptz NOT NULL DEFAULT now(),
        PRIMARY KEY (missing_id, kind)
    )
    """,
         """
    CREATE TABLE IF NOT EXISTS jac_docs (
        collection text NOT NULL,
        id         text NOT NULL,
        doc        jsonb NOT NULL,
        PRIMARY KEY (collection, id)
    )
    """,
         """
    CREATE INDEX IF NOT EXISTS jac_docs_user_id_idx
        ON jac_docs (collection, (doc->>'user_id'))
    """
     ]
         + OUTBOX_SCHEMA_SQL,
     _TYPED_EDGE_SQL: list[str] = [
         """
    CREATE INDEX IF NOT EXISTS idx_anchors_src_typed
        ON anchors (src, dst_type, arch_type) WHERE src IS NOT NULL
    """,
         """
    CREATE INDEX IF NOT EXISTS idx_anchors_dst_typed
        ON anchors (dst, src_type, arch_type) WHERE dst IS NOT NULL
    """,
         'DROP INDEX IF EXISTS idx_anchors_src',
         'DROP INDEX IF EXISTS idx_anchors_dst'
     ];


impl ConnInfo.dsn -> str {
    if self.unix_socket_dir {
        return (
            f"host={self.unix_socket_dir} user={self.user} " f"dbname={self.database}"
        );
    }
    return (
        f"host={self.host} port={self.port} user={self.user} " f"dbname={self.database}"
    );
}


def _jsonable(o: object) -> str;


def _sanitize_ident(name: str) -> str;


def _store_ns(info: ConnInfo) -> str;


impl forget_schema(info: ConnInfo) -> None {
    _schema_forgets[_store_ns(info)] = next(_forget_seq);
}


glob _PG_CHANNEL_LIMIT = 63,
     _CHANNEL_DIGEST_LEN = 16,
     _CHANNEL_ENVELOPE_KEY = '__jac_channel',
     _CHANNEL_ENVELOPE_VERSION = 1,
     _LISTEN_POLL_SECONDS = 1.0,
     _LISTEN_JOIN_SECONDS = 5.0;


def _channel_travels_verbatim(channel: str) -> bool;


def _channel_ident(channel: str) -> str;


def _quote_channel(ident: str) -> str;


def _channel_wire_payload(channel: str, ident: str, payload: str) -> str;


def _channel_envelope(payload: str) -> (ChannelMessage | None);


impl PgStore.postinit -> None {
    self._conn = None;
    self._side_conn = None;
    self._lock = threading.RLock();
    self._server_version = None;
    self._in_txn = False;
    self._isolation = None;
    self._known_types = set();
    self._txn_types = set();
    self._txn_serial = 0;
    self._txn_subtypes = {};
    self._listeners = [];
    self._listen_thread = None;
    self._listen_stop = None;
    self._side_listened = False;
    self._booted = False;
    self._ready = False;
    self._readying = None;
}


impl PgStore._ensure_ready -> None {
    if self._ready {
        return;
    }
    with self._lock {
        if self._ready or self._readying == threading.get_ident() {
            return;
        }
        self._readying = threading.get_ident();
        try {
            if self.ensure_cb is not None and not self._booted {
                self.conninfo = self.ensure_cb();
                self._booted = True;
            }
            if self.auto_schema {
                self.ensure_schema_once(self.promotions);
            }
            self._ready = True;
            if self.pending_reset {
                self.pending_reset = False;
                self.reset_data();
            }
        } finally {
            self._readying = None;
        }
    }
}


impl SessionConflictError.init(
    self: SessionConflictError,
    database: str = '',
    blockers: (list[dict[str, any]] | None) = None
) -> None {
    self.database = database;
    self.blockers = list(blockers or []);
    parts: list[str] = [];
    for b in self.blockers {
        owner = b.get('owner_pid');
        who = (
            f"pid {owner}"
                if owner is not None
                else f"backend {b.get('backend_pid', '?')}"
        );
        cmd = str(b.get('cmd') or '');
        if cmd {
            who = f"{who} (jac {cmd})";
        }
        started = str(b.get('started') or '');
        if started {
            who = f"{who} since {started}";
        }
        parts.append(who);
    }
    detail = '; '.join(parts) if parts else 'an unidentified session';
    super.__init__(
        f"project database '{database}' is held by another live jac"
        f" process: {detail}"
    );
}


def _app_identity -> str;


glob _SCHEMA_LOCK_TAG = 'jac:ensure_schema',
     _BACKFILL_CHUNK = 5000,
     _BACKFILL_YIELD_STATES = ('55P03', '40P01'),
     _SCHEMA_LOCK_WAIT_SECONDS = 30.0,
     _SCHEMA_LOCK_POLL_SECONDS = 0.05,
     _SCHEMA_LOCK_POLL_MAX_SECONDS = 0.5,
     _CONCURRENT_CREATE_STATES = ('23505', '42P07', '42710'),
     _QUEUE_WAIT_SECONDS = 30;


def _schema_lock_key -> int;


def _sqlstate(e: Exception) -> str;


def _parse_pid(raw: str) -> (int | None);


def _owner_alive(pid: (int | None)) -> bool;


impl PgStore._connect -> any {
    info = self.conninfo;
    pooled = checkout(info);
    if pooled is not None {
        return pooled;
    }
    return pg_connect(
        info.user,
        host=(info.host or None),
        port=info.port,
        unix_socket_dir=info.unix_socket_dir,
        database=info.database,
        password=(info.password or None),
        startup_params={'application_name': _app_identity()},
        sslmode=(info.sslmode or None),
        sslrootcert=(info.sslrootcert or None)
    );
}


def _park_conn(info: any, conn: any, in_txn: bool, listened: bool) -> None;


impl PgStore._main -> any {
    if self._conn is None {
        self._conn = self._connect();
    }
    return self._conn;
}


impl PgStore._side -> any {
    self._ensure_ready();
    cached: any = self._side_conn;
    if cached is not None and not getattr(cached, '_closed', False) {
        return cached;
    }
    fresh: any = self._connect();
    self._side_conn = fresh;
    if self._side_listened {
        for lst in list(self._listeners) {
            fresh.run(f"LISTEN {_quote_channel(lst.ident)}");
        }
    }
    return fresh;
}


impl PgStore._side_run(sql: str, params: dict[str, any]) -> list[any] {
    with self._lock {
        conn: any = self._side();
        try {
            return conn.run(sql, **params) or [];
        } except Exception as e {
            if not _conn_dead(e) {
                raise;
            }
            try {
                conn.close();
            } except Exception {}
            self._side_conn = None;
            return self._side().run(sql, **params) or [];
        }
    }
}


def _conn_dead(e: Exception) -> bool;


impl PgStore._run(sql: str, params: dict[str, any]) -> list[any] {
    self._ensure_ready();
    with self._lock {
        conn: any = None;
        try {
            conn = self._main();
        } except Exception as e {
            if not (_conn_dead(e) and self.ensure_cb is not None) {
                raise;
            }
            self._conn = None;
            try {
                self.conninfo = self.ensure_cb();
            } except Exception {}
            conn = self._main();
        }
        try {
            return conn.run(sql, **params) or [];
        } except Exception as e {
            if _conn_dead(e) {
                try {
                    conn.close();
                } except Exception {}
                self._conn = None;
                was_txn = self._in_txn;
                self._in_txn = False;
                if self.ensure_cb is not None {
                    try {
                        self.conninfo = self.ensure_cb();
                    } except Exception {}
                }
                if was_txn {
                    import from jaclang.data.pgwire { PgWireError }
                    lost = PgWireError(
                        {'C': '08006', 'M': 'connection lost mid-transaction; retry'}
                    );
                    self.last_error = lost;
                    raise lost from e;
                }
                conn2: any = self._main();
                return conn2.run(sql, **params) or [];
            }
            if self._in_txn {
                try {
                    conn.run('ROLLBACK');
                } except Exception {}
                self._in_txn = False;
            }
            self.last_error = e;
            raise;
        }
    }
}


impl PgStore.is_available -> bool {
    try {
        self._run('SELECT 1', {});
        return True;
    } except Exception {
        return False;
    }
}


impl PgStore.server_version -> int {
    if self._server_version is None {
        raw = str(self._run('SHOW server_version_num', {})[0][0]);
        self._server_version = int(raw) // 10000;
    }
    return self._server_version;
}


impl PgStore.ensure_schema(promotions: dict[str, list[str]]) -> None {
    with self._lock {
        self.promotions = dict(promotions);
        fp = self._schema_fingerprint();
        if self._schema_stamp() == fp {
            self._load_known_types();
            return;
        }
        held = self._acquire_schema_lock(fp);
        try {
            if self._schema_stamp() == fp {
                self._load_known_types();
                return;
            }
            try {
                self._apply_schema_ddl_resilient();
            } except PgWireError as e {
                if _sqlstate(e) != '55P03' {
                    raise;
                }
                if self._reap_dead_sessions() == 0 {
                    raise SessionConflictError(
                        database=self.conninfo.database, blockers=self._live_blockers()
                    ) from e;
                }
                try {
                    self._apply_schema_ddl_resilient();
                } except PgWireError as e2 {
                    if _sqlstate(e2) != '55P03' {
                        raise;
                    }
                    raise SessionConflictError(
                        database=self.conninfo.database, blockers=self._live_blockers()
                    ) from e2;
                }
            }
            self.kv_put(SCHEMA_STAMP_KEY, fp);
            self._load_known_types();
        } finally {
            if held {
                self._release_schema_lock();
            }
        }
    }
}


impl PgStore.ensure_schema_once(promotions: dict[str, list[str]]) -> None {
    self._ensure_ready();
    ns = _store_ns(self.conninfo);
    if _schema_ready.get(ns) == _schema_forgets.get(ns, 0) {
        return;
    }
    with _schema_gate {
        forgets = _schema_forgets.get(ns, 0);
        if _schema_ready.get(ns) == forgets {
            return;
        }
        self.ensure_schema(promotions);
        _schema_ready[ns] = forgets;
        if self.ensure_cb is None {
            self._warn_lock_headroom();
        }
    }
}


impl PgStore._warn_lock_headroom -> None {
    try {
        found = self._run(
            "SELECT name, setting FROM pg_settings WHERE name IN "
            "('max_pred_locks_per_transaction', 'max_connections', "
            "'max_prepared_transactions')",
            {}
        );
        problem = predicate_lock_shortfall({str(row[0]): int(row[1]) for row in found});
    } except Exception as e {
        logger.debug(f"predicate-lock headroom check skipped: {e}");
        return;
    }
    if problem {
        where = self.conninfo.unix_socket_dir
            or f"{self.conninfo.host}:{self.conninfo.port}/{self.conninfo.database}";
        logger.warning(f"Postgres at {where}: {problem}");
    }
}


impl PgStore.reset_data -> None {
    with self._lock {
        if self._in_txn {
            self.rollback();
        }
        listed = self._run(
            'SELECT tablename FROM pg_tables WHERE schemaname = current_schema()', {}
        );
        tables = [str(row[0]) for row in listed];
        if not tables {
            return;
        }
        stamp = self._schema_stamp();
        targets = ', '.join(f'"{name}"' for name in sorted(tables));
        self._run(f"TRUNCATE {targets} RESTART IDENTITY CASCADE", {});
        if stamp {
            self.kv_put(SCHEMA_STAMP_KEY, stamp);
        }
        self._known_types = set();
    }
}


impl PgStore._acquire_schema_lock(fingerprint: str) -> bool {
    import time;
    deadline = time.monotonic() + _SCHEMA_LOCK_WAIT_SECONDS;
    delay = _SCHEMA_LOCK_POLL_SECONDS;
    while True {
        try {
            got = self._run(
                'SELECT pg_try_advisory_lock(:k)', {'k': _schema_lock_key()}
            );
            if got and bool(got[0][0]) {
                return True;
            }
        } except PgWireError as e {
            logger.debug(f"schema election unavailable ({_sqlstate(e)}): {e}");
            return False;
        }
        if self._schema_stamp() == fingerprint {
            return False;
        }
        if time.monotonic() >= deadline {
            logger.warning(
                f"waited {_SCHEMA_LOCK_WAIT_SECONDS:.0f}s for the schema"
                f" election on '{self.conninfo.database}'; applying schema"
                ' DDL without it'
            );
            return False;
        }
        time.sleep(delay);
        delay = min(delay * 2, _SCHEMA_LOCK_POLL_MAX_SECONDS);
    }
}


impl PgStore._release_schema_lock -> None {
    try {
        self._run('SELECT pg_advisory_unlock(:k)', {'k': _schema_lock_key()});
    } except Exception as e {
        logger.debug(f"schema election release failed: {e}");
    }
}


impl PgStore._apply_schema_ddl_resilient -> None {
    try {
        self._apply_schema_ddl();
    } except PgWireError as e {
        state = _sqlstate(e);
        if state not in _CONCURRENT_CREATE_STATES {
            raise;
        }
        logger.info(
            f"schema DDL lost a catalog race ({state}); a concurrent creator"
            ' won, re-checking'
        );
        if self._schema_stamp() == self._schema_fingerprint() {
            return;
        }

        self._apply_schema_ddl();
    }
}


impl PgStore.apply_ddl(statements: list[str]) -> None {
    for stmt in statements {
        try {
            self._run(stmt, {});
        } except PgWireError as e {
            state = _sqlstate(e);
            if state not in _CONCURRENT_CREATE_STATES {
                raise;
            }
            logger.info(
                f"DDL lost a catalog race ({state}); a concurrent creator won,"
                ' re-running the statement'
            );
            self._run(stmt, {});
        }
    }
}


impl PgStore._apply_schema_ddl -> None {
    self._run("SET lock_timeout = '5s'", {});
    try {
        for stmt in _SCHEMA_SQL {
            self._run(stmt, {});
        }
        has_seq = bool(
            self._run(
                """
                SELECT 1 FROM information_schema.columns
                WHERE table_name = 'anchors' AND column_name = 'seq'
                """,
                {}
            )
        );
        if not has_seq {
            self._run('ALTER TABLE anchors ADD COLUMN IF NOT EXISTS seq bigserial', {});
        }
        if self._promoted_column_type('version') is None {
            self._run(
                'ALTER TABLE anchors ADD COLUMN IF NOT EXISTS version bigint '
                'NOT NULL DEFAULT 0',
                {}
            );
        }
        if self._promoted_column_type('dst_type') is None {
            self._run(
                "ALTER TABLE anchors "
                "ADD COLUMN IF NOT EXISTS src_type text NOT NULL DEFAULT '', "
                "ADD COLUMN IF NOT EXISTS dst_type text NOT NULL DEFAULT ''",
                {}
            );
        }
        for stmt in _TYPED_EDGE_SQL {
            self._run(stmt, {});
        }
        self._apply_promotions();
        self._property_graph_ddl();
        self._backfill_endpoint_types();
    } finally {
        self._run('SET lock_timeout = DEFAULT', {});
    }
}


impl PgStore._backfill_endpoint_types -> None {
    after = str(UUID(int=0));
    while True {
        try {
            got = self._run(
                """
                WITH b AS (
                    SELECT id FROM anchors WHERE id > CAST(:a AS uuid)
                    ORDER BY id LIMIT CAST(:n AS bigint)
                ), typed AS (
                    UPDATE anchors e SET
                        src_type = COALESCE(
                            (SELECT s.arch_type FROM anchors s WHERE s.id = e.src), ''),
                        dst_type = COALESCE(
                            (SELECT d.arch_type FROM anchors d WHERE d.id = e.dst), '')
                    FROM b
                    WHERE e.id = b.id AND e.kind = 'EdgeAnchor'
                      AND (e.src_type = '' OR e.dst_type = '')
                )
                SELECT id FROM b ORDER BY id DESC LIMIT 1
                """,
                {'a': after, 'n': _BACKFILL_CHUNK}
            );
        } except PgWireError as e {
            if _sqlstate(e) not in _BACKFILL_YIELD_STATES {
                raise;
            }
            logger.info(f"endpoint-type backfill skipped a locked chunk after {after}");
            got = self._run(
                'SELECT id FROM anchors WHERE id > CAST(:a AS uuid) '
                'ORDER BY id OFFSET CAST(:n AS bigint) - 1 LIMIT 1',
                {'a': after, 'n': _BACKFILL_CHUNK}
            );
        }
        if not got {
            return;
        }
        after = str(got[0][0]);
    }
}


impl PgStore._load_known_types -> None {
    for (tname, ) in self._run('SELECT DISTINCT type_name FROM graph_types', {}) {
        self._known_types.add(str(tname));
    }
}


impl PgStore._schema_fingerprint -> str {
    import hashlib;
    h = hashlib.sha256();
    h.update(str(SCHEMA_VERSION).encode());
    h.update(str(self.server_version()).encode());
    for stmt in _SCHEMA_SQL {
        h.update(stmt.encode());
    }
    for col in sorted(self._promotion_columns()) {
        h.update(str(col).encode());
    }
    return f"{SCHEMA_VERSION}:{h.hexdigest()[:24]}";
}


impl PgStore._schema_stamp -> (str | None) {
    try {
        return self.kv_get(SCHEMA_STAMP_KEY);
    } except PgWireError as e {
        if _sqlstate(e) == '42P01' {
            return None;
        }
        raise;
    }
}


impl PgStore._peer_sessions -> list[dict[str, any]] {
    rows = self._run(
        """
        SELECT pid, application_name, state, backend_start::text
        FROM pg_stat_activity
        WHERE datname = current_database() AND pid <> pg_backend_pid()
        """,
        {}
    );
    out: list[dict[str, any]] = [];
    for (pid, app, state, started) in rows {
        app_s = str(app or '');
        owner: (int | None) = None;
        cmd = '';
        parts = app_s.split(':', 2);
        if len(parts) == 3 and parts[0] == 'jac' {
            owner = _parse_pid(parts[1]);
            cmd = parts[2];
        }
        out.append(
            {
                'backend_pid': int(pid),
                'app': app_s,
                'state': str(state or ''),
                'started': str(started or ''),
                'owner_pid': owner,
                'cmd': cmd,
                'owner_alive': _owner_alive(owner)
            }
        );
    }
    return out;
}


impl PgStore._reap_dead_sessions -> int {
    if not self.conninfo.unix_socket_dir {
        return 0;
    }
    n = 0;
    for p in self._peer_sessions() {
        if p['owner_pid'] is not None and not p['owner_alive'] {
            try {
                self._run('SELECT pg_terminate_backend(:p)', {'p': p['backend_pid']});
                n += 1;
            } except Exception as e {
                logger.warning(f"failed to reap backend {p['backend_pid']}: {e}");
            }
        }
    }
    if n {
        logger.info(f"reaped {n} database session(s) left by dead process(es)");
    }
    return n;
}


impl PgStore._live_blockers -> list[dict[str, any]] {
    peers = [
        p
        for p in self._peer_sessions()
        if p['owner_alive']
    ];
    held = [
        p
        for p in peers
        if 'idle in transaction' in str(p['state'])
    ];
    return held or peers;
}


impl PgStore.takeover -> int {
    n = 0;
    for p in self._peer_sessions() {
        try {
            self._run('SELECT pg_terminate_backend(:p)', {'p': p['backend_pid']});
            n += 1;
        } except Exception as e {
            logger.warning(f"takeover failed for backend {p['backend_pid']}: {e}");
        }
    }
    return n;
}


impl PgStore.begin(isolation: TxnIsolation = TxnIsolation.SERIALIZABLE) -> None {
    with self._lock {
        if self._in_txn {
            return;
        }
        self._run(f"BEGIN {isolation.value}", {});
        self._in_txn = True;
        self._isolation = isolation;
        self._txn_types = set();
        self._txn_serial += 1;
        self._txn_subtypes = {};
        try {
            self._run("SET LOCAL lock_timeout = '10s'", {});
        } except Exception {}
    }
}


impl PgStore.commit -> None {
    with self._lock {
        if not self._in_txn {
            return;
        }
        try {
            self._run('COMMIT', {});
            self._known_types |= self._txn_types;
        } finally {
            self._in_txn = False;
            self._isolation = None;
        }
    }
}


impl PgStore.rollback -> None {
    with self._lock {
        if not self._in_txn {
            return;
        }
        try {
            self._run('ROLLBACK', {});
        } finally {
            self._in_txn = False;
            self._isolation = None;
        }
    }
}


impl PgStore.in_txn -> bool {
    return self._in_txn;
}


impl Store.txn_serial -> int {
    return -1;
}


impl Store.park_idle -> None {}


impl PgStore.park_idle -> None {
    idle: any = None;
    with self._lock {
        if self._in_txn or self._conn is None {
            return;
        }
        idle = self._conn;
        self._conn = None;
    }
    _park_conn(self.conninfo, idle, False, False);
}


impl PgStore.txn_serial -> int {
    return self._txn_serial;
}


impl PgStore.txn_isolation -> (TxnIsolation | None) {
    return self._isolation if self._in_txn else None;
}


impl PgStore.load_full(ids: list[UUID]) -> dict[UUID, AnchorRow] {
    if not ids {
        return {};
    }
    out: dict[UUID, AnchorRow] = {};
    rows = self._run(
        """
        SELECT a.id, a.kind, a.arch_type, a.arch_module, a.fingerprint,
               a.root_id, a.src, a.dst, a.undirected, a.props, a.version
        FROM anchors a WHERE a.id = ANY(CAST(:ids AS uuid[]))
        """,
        {'ids': [str(i) for i in ids]}
    );
    for r in rows {
        raw_props = r[9];
        props: dict[str, any] = (
            raw_props if isinstance(raw_props, dict) else json.loads(str(raw_props))
        );
        row = AnchorRow(
            id=UUID(str(r[0])),
            kind=str(r[1]),
            arch_type=str(r[2]),
            arch_module=str(r[3]),
            fingerprint=str(r[4]),
            root_id=UUID(str(r[5])) if r[5] else None,
            props=props,
            src=UUID(str(r[6])) if r[6] else None,
            dst=UUID(str(r[7])) if r[7] else None,
            undirected=bool(r[8]),
            version=int(str(r[10]))
        );
        out[row.id] = row;
    }
    return out;
}


impl PgStore.adjacency(
    node_id: UUID, after: (tuple[int, UUID] | None), limit: int
) -> list[tuple[int, UUID]] {
    rows = self._run(
        """
        SELECT u.seq, u.id FROM (
            SELECT e.seq, e.id FROM anchors e
             WHERE e.kind = 'EdgeAnchor' AND e.src = CAST(:i AS uuid)
            UNION ALL
            SELECT e.seq, e.id FROM anchors e
             WHERE e.kind = 'EdgeAnchor' AND e.dst = CAST(:i AS uuid)
               AND e.src <> CAST(:i AS uuid)
        ) u
        WHERE (u.seq, u.id) > (CAST(:s AS bigint), CAST(:a AS uuid))
        ORDER BY u.seq, u.id LIMIT CAST(:n AS bigint)
        """,
        {
            'i': str(node_id),
            's': int(after[0]) if after is not None else -1,
            'a': str(after[1]) if after is not None else str(UUID(int=0)),
            'n': int(limit)
        }
    );
    return [(int(str(r[0])), UUID(str(r[1]))) for r in rows];
}


impl PgStore._anchor_values(batch: list[AnchorRow]) -> tuple[str, dict[str, any]] {
    values: list[str] = [];
    params: dict[str, any] = {};
    for (i, row) in enumerate(batch) {
        values.append(
            f"(CAST(:id{i} AS uuid), CAST(:kind{i} AS text), "
            f"CAST(:arch_type{i} AS text), CAST(:arch_module{i} AS text), "
            f"CAST(:fp{i} AS text), CAST(:root_id{i} AS uuid), "
            f"CAST(:src{i} AS uuid), CAST(:dst{i} AS uuid), "
            f"CAST(:undirected{i} AS boolean), "
            f"COALESCE((SELECT n.arch_type FROM anchors n "
            f"WHERE n.id = CAST(:src{i} AS uuid)), CAST(:src_type{i} AS text)), "
            f"COALESCE((SELECT n.arch_type FROM anchors n "
            f"WHERE n.id = CAST(:dst{i} AS uuid)), CAST(:dst_type{i} AS text)), "
            f"CAST(:props{i} AS jsonb), CAST(:fv{i} AS integer), "
            f"CAST(:ver{i} AS bigint))"
        );
        params[f"id{i}"] = str(row.id);
        params[f"kind{i}"] = row.kind;
        params[f"arch_type{i}"] = row.arch_type;
        params[f"arch_module{i}"] = row.arch_module;
        params[f"fp{i}"] = row.fingerprint;
        params[f"root_id{i}"] = str(row.root_id) if row.root_id else None;
        params[f"src{i}"] = str(row.src) if row.src else None;
        params[f"dst{i}"] = str(row.dst) if row.dst else None;
        params[f"undirected{i}"] = row.undirected;
        params[f"src_type{i}"] = row.src_type;
        params[f"dst_type{i}"] = row.dst_type;
        params[f"props{i}"] = json.dumps(row.props, `default=_jsonable);
        params[f"fv{i}"] = SCHEMA_VERSION;
        params[f"ver{i}"] = int(row.version);
    }
    return (',\n'.join(values), params);
}


impl PgStore._insert_anchors(batch: list[AnchorRow]) -> list[any] {
    (values, params) = self._anchor_values(batch);
    return self._run(
        """
        INSERT INTO anchors
            (id, kind, arch_type, arch_module, fingerprint, root_id,
             src, dst, undirected, src_type, dst_type, props, format_version,
             version)
        VALUES
        """
            + values
            + """
        ON CONFLICT (id) DO UPDATE SET
            kind = EXCLUDED.kind,
            arch_type = EXCLUDED.arch_type,
            arch_module = EXCLUDED.arch_module,
            fingerprint = EXCLUDED.fingerprint,
            root_id = EXCLUDED.root_id,
            src = EXCLUDED.src,
            dst = EXCLUDED.dst,
            undirected = EXCLUDED.undirected,
            src_type = EXCLUDED.src_type,
            dst_type = EXCLUDED.dst_type,
            props = EXCLUDED.props,
            format_version = EXCLUDED.format_version,
            version = EXCLUDED.version + 1,
            updated_at = now()
        WHERE anchors.version = EXCLUDED.version
        RETURNING id, version
        """,
        params
    );
}


impl PgStore._update_anchors(batch: list[AnchorRow]) -> list[any] {
    (values, params) = self._anchor_values(batch);
    return self._run(
        """
        UPDATE anchors AS a SET
            kind = v.kind,
            arch_type = v.arch_type,
            arch_module = v.arch_module,
            fingerprint = v.fingerprint,
            root_id = v.root_id,
            src = v.src,
            dst = v.dst,
            undirected = v.undirected,
            src_type = v.src_type,
            dst_type = v.dst_type,
            props = v.props,
            format_version = v.format_version,
            version = v.version + 1,
            updated_at = now()
        FROM (VALUES
        """
            + values
            + """
        ) AS v(id, kind, arch_type, arch_module, fingerprint, root_id, src, dst,
               undirected, src_type, dst_type, props, format_version, version)
        WHERE a.id = v.id AND a.version = v.version
        RETURNING a.id, a.version
        """,
        params
    );
}


impl PgStore.upsert(rows_in: list[AnchorRow]) -> None {
    if not rows_in {
        return;
    }
    by_id: dict[UUID, AnchorRow] = {row.id: row for row in rows_in};
    rows = list(by_id.values());
    stale: list[AnchorRow] = [];
    chunk = 200;
    for known in (True, False) {
        subset = [
            row
            for row in rows
            if row.expect_existing == known
        ];
        for start in range(0, len(subset), chunk) {
            batch = subset[start:start + chunk];
            written = self._update_anchors(batch)
                if known
                else self._insert_anchors(batch);
            landed: dict[str, int] = {str(r[0]): int(r[1]) for r in written};
            for row in batch {
                got = landed.get(str(row.id));
                if got is None {
                    stale.append(row);
                } else {
                    row.version = got;
                }
            }
        }
    }
    if stale {
        first = stale[0];
        found = self._run(
            'SELECT version FROM anchors WHERE id = CAST(:i AS uuid)',
            {'i': str(first.id)}
        );
        raise WriteConflict(
            anchor_id=first.id,
            expected_version=int(first.version),
            actual_version=int(found[0][0]) if found else -1
        );
    }
    registered = self._txn_types if self._in_txn else self._known_types;
    pairs: list[tuple[str, str]] = [];
    seen_pairs: set[tuple[str, str]] = set();
    for row in rows {
        if row.arch_type
            and row.arch_type not in self._known_types
            and row.arch_type not in registered {
            for anc in (row.ancestry or [row.arch_type]) {
                if (row.arch_type, anc) not in seen_pairs {
                    seen_pairs.add((row.arch_type, anc));
                    pairs.append((row.arch_type, anc));
                }
            }
        }
    }
    if pairs {
        tvals: list[str] = [];
        tparams: dict[str, any] = {};
        for (i, pair) in enumerate(pairs) {
            tvals.append(f"(:t{i}, :a{i})");
            tparams[f"t{i}"] = pair[0];
            tparams[f"a{i}"] = pair[1];
        }
        self._run(
            'INSERT INTO graph_types (type_name, ancestor) VALUES '
                + ', '.join(tvals)
                + ' ON CONFLICT DO NOTHING',
            tparams
        );
        for pair in pairs {
            registered.add(pair[0]);
        }
        self._txn_subtypes = {};
    }
}


impl PgStore.retype_edges(ids: list[UUID]) -> None {
    if not ids {
        return;
    }
    params = {'ids': [str(i) for i in ids]};
    self._run(
        """
        UPDATE anchors e SET dst_type = n.arch_type FROM anchors n
        WHERE n.id = ANY(CAST(:ids AS uuid[])) AND e.dst = n.id
          AND e.kind = 'EdgeAnchor' AND e.dst_type <> n.arch_type
        """,
        params
    );
    self._run(
        """
        UPDATE anchors e SET src_type = n.arch_type FROM anchors n
        WHERE n.id = ANY(CAST(:ids AS uuid[])) AND e.src = n.id
          AND e.kind = 'EdgeAnchor' AND e.src_type <> n.arch_type
        """,
        params
    );
}


impl PgStore.delete(ids: list[UUID]) -> None {
    if not ids {
        return;
    }
    self._run(
        'DELETE FROM anchors WHERE id = ANY(CAST(:ids AS uuid[]))',
        {'ids': [str(i) for i in ids]}
    );
}


impl PgStore.existing(ids: list[UUID]) -> set[UUID] {
    if not ids {
        return set();
    }
    rows = self._run(
        'SELECT id FROM anchors WHERE id = ANY(CAST(:ids AS uuid[]))',
        {'ids': [str(i) for i in ids]}
    );
    return {UUID(str(r[0])) for r in rows};
}


impl PgStore.root_ids -> list[UUID] {
    rows = self._run(
        """
        SELECT id FROM anchors
        WHERE kind = 'NodeAnchor' AND arch_type = 'Root' ORDER BY id
        """,
        {}
    );
    return [UUID(str(r[0])) for r in rows];
}


impl PgStore.subtype_names(type_name: str) -> list[str] {
    with self._lock {
        snapshot = self._in_txn and self._isolation != TxnIsolation.READ_COMMITTED;
        if snapshot and type_name in self._txn_subtypes {
            return list(self._txn_subtypes[type_name]);
        }
        rows = self._run(
            'SELECT type_name FROM graph_types WHERE ancestor = :t', {'t': type_name}
        );
        names = [str(r[0]) for r in rows];
        if type_name not in names {
            names.append(type_name);
        }
        if snapshot {
            self._txn_subtypes[type_name] = names;
        }
        return list(names);
    }
}


impl PgStore.rows(sql: str, params: dict[str, any]) -> list[tuple[any, ...]] {
    return [tuple(r) for r in self._run(sql, params)];
}


impl PgStore.queue_enter(ids: list[UUID]) -> bool {
    with self._lock {
        self._run('BEGIN', {});
        try {
            self._run(f"SET LOCAL lock_timeout = '{_QUEUE_WAIT_SECONDS}s'", {});
            self._run(
                """
                SELECT pg_advisory_lock(k) FROM (
                    SELECT hashtextextended(x, 0) AS k
                    FROM unnest(CAST(:ids AS text[])) AS x
                    ORDER BY 1
                ) AS keys
                """,
                {'ids': sorted(str(i) for i in ids)}
            );
            self._run('COMMIT', {});
            return True;
        } except Exception as e {
            try {
                self._run('ROLLBACK', {});
            } except Exception {}
            try {
                self.queue_exit(ids);
            } except Exception {}
            if _sqlstate(e) in ('55P03', '40P01') {
                return False;
            }
            raise;
        }
    }
}


impl PgStore.queue_exit(ids: list[UUID]) -> None {
    self._run(
        """
        SELECT pg_advisory_unlock(hashtextextended(x, 0))
        FROM unnest(CAST(:ids AS text[])) AS x
        """,
        {'ids': [str(i) for i in ids]}
    );
}


impl PgStore.lock_rows(ids: list[UUID]) -> None {
    self._run(
        """
        SELECT id FROM anchors WHERE id = ANY(CAST(:ids AS uuid[]))
        ORDER BY id FOR UPDATE
        """,
        {'ids': [str(i) for i in ids]}
    );
}


impl PgStore.kv_get(key: str) -> (str | None) {
    rows = self._run(
        """
        SELECT value FROM kv_state
        WHERE key = :k AND (expires_at IS NULL OR expires_at > now())
        """,
        {'k': key}
    );
    return str(rows[0][0]) if rows else None;
}


impl PgStore.kv_put(key: str, value: str) -> None {
    self._run(
        """
        INSERT INTO kv_state (key, value, updated_at) VALUES (:k, :v, now())
        ON CONFLICT (key) DO UPDATE SET value = :v, updated_at = now()
        """,
        {'k': key, 'v': value}
    );
}


impl PgStore.kv_put_ttl(key: str, value: str, ttl_seconds: int) -> None {
    self._side_run(
        """
        INSERT INTO kv_state (key, value, expires_at, updated_at)
        VALUES (:k, :v, now() + make_interval(secs => CAST(:ttl AS int)), now())
        ON CONFLICT (key) DO UPDATE SET
            value = EXCLUDED.value,
            expires_at = EXCLUDED.expires_at,
            updated_at = now()
        """,
        {'k': key, 'v': value, 'ttl': ttl_seconds}
    );
}


impl PgStore.kv_delete(key: str) -> None {
    self._run('DELETE FROM kv_state WHERE key = :k', {'k': key});
}


impl PgStore.kv_acquire_lease(key: str, ttl_seconds: int, owner: str) -> bool {
    rows = self._side_run(
        """
        INSERT INTO kv_state (key, value, expires_at, updated_at)
        VALUES (:k, :o, now() + make_interval(secs => CAST(:ttl AS int)), now())
        ON CONFLICT (key) DO UPDATE SET
            value = EXCLUDED.value,
            expires_at = EXCLUDED.expires_at,
            updated_at = now()
        WHERE kv_state.value = :o
              OR kv_state.expires_at IS NULL
              OR kv_state.expires_at <= now()
        RETURNING key
        """,
        {'k': f"lease:{key}", 'o': owner, 'ttl': ttl_seconds}
    );
    return bool(rows);
}


impl PgStore.kv_release_lease(key: str, owner: str) -> bool {
    rows = self._side_run(
        'DELETE FROM kv_state WHERE key = :k AND value = :o RETURNING key',
        {'k': f"lease:{key}", 'o': owner}
    );
    return bool(rows);
}


impl PgStore.kv_claim_tick(key: str, tick: int) -> bool {
    rows = self._side_run(
        """
        INSERT INTO kv_state (key, value, expires_at, updated_at)
        VALUES (:k, CAST(:t AS bigint)::text, NULL, now())
        ON CONFLICT (key) DO UPDATE SET
            value = EXCLUDED.value,
            updated_at = now()
        WHERE CASE
            WHEN kv_state.value ~ '^[0-9]+$'
            THEN kv_state.value::bigint < CAST(:t AS bigint)
            ELSE true
        END
        RETURNING key
        """,
        {'k': f"tick:{key}", 't': int(tick)}
    );
    return bool(rows);
}


impl PgStore.kv_put_record(key: str, value: str) -> None {
    self._side_run(
        """
        INSERT INTO kv_state (key, value, expires_at, updated_at)
        VALUES (:k, :v, NULL, now())
        ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = now()
        WHERE (
            (kv_state.value::jsonb ->> 'tick')::timestamptz
            > (EXCLUDED.value::jsonb ->> 'tick')::timestamptz
        ) IS NOT TRUE
        """,
        {'k': f"record:{key}", 'v': value}
    );
}


impl PgStore.kv_get_record(key: str) -> (str | None) {
    rows = self._side_run(
        "SELECT value FROM kv_state WHERE key = :k", {'k': f"record:{key}"}
    );
    return str(rows[0][0]) if rows else None;
}


impl PgStore.quarantine(
    missing_id: UUID, referrer_id: (UUID | None), kind: str
) -> None {
    if self._isolation is TxnIsolation.SNAPSHOT_READ_ONLY {
        return;
    }
    self._run(
        """
        INSERT INTO quarantine (missing_id, referrer_id, kind)
        VALUES (CAST(:m AS uuid), CAST(:r AS uuid), :k)
        ON CONFLICT DO NOTHING
        """,
        {
            'm': str(missing_id),
            'r': str(referrer_id) if referrer_id else None,
            'k': kind
        }
    );
}


impl PgStore.notify(channel: str, payload: str) -> None {
    ident = _channel_ident(channel);
    self._side_run(
        'SELECT pg_notify(:c, :p)',
        {'c': ident, 'p': _channel_wire_payload(channel, ident, payload)}
    );
}


impl PgStore.listen(channel: str, callback: any) -> None {
    with self._lock {
        ident = _channel_ident(channel);
        self._listeners.append(
            ChannelListener(channel=channel, ident=ident, callback=callback)
        );
        conn: any = self._side();
        conn.run(f"LISTEN {_quote_channel(ident)}");
        self._side_listened = True;
        if self._listen_thread is None {
            self._listen_stop = threading.Event();
            t: any = threading.Thread(
                target=self._listen_loop, daemon=True, name='jac-pg-listen'
            );
            self._listen_thread = t;
            t.start();
        }
    }
}


impl PgStore.unlisten(channel: str) -> None {
    parked: any = None;
    with self._lock {
        ident = _channel_ident(channel);
        kept = [
            lst
            for lst in self._listeners
            if lst.channel != channel
        ];
        if len(kept) == len(self._listeners) {
            return;
        }
        self._listeners = kept;
        shared = any((lst.ident == ident) for lst in kept);
        conn: any = self._side_conn;
        if conn is not None and not shared {
            try {
                conn.run(f"UNLISTEN {_quote_channel(ident)}");
            } except Exception as e {
                logger.debug(f"unlisten {channel} failed: {e}");
            }
        }
        if not self._listeners {
            parked = self._stop_listen_thread();
        }
    }
    self._join_listen_thread(parked);
}


impl PgStore._stop_listen_thread -> any {
    if self._listen_stop is not None {
        self._listen_stop.set();
    }
    parked = self._listen_thread;
    self._listen_thread = None;
    return parked;
}


impl PgStore._join_listen_thread(parked: any) -> None {
    if parked is None or parked is threading.current_thread() {
        return;
    }
    parked.join(timeout=_LISTEN_JOIN_SECONDS);
    if parked.is_alive() {
        logger.warning('pg listen thread did not stop within its join window');
    }
}


impl PgStore._listen_loop -> None {
    import select;
    stop: any = self._listen_stop;
    if stop is None {
        return;
    }
    while not stop.is_set() {
        pending: list[tuple[int, str, str]] = [];
        sock: any = None;
        try {
            with self._lock {
                conn: any = self._side_conn;
                if conn is None {
                    break;
                }
                if conn.notifications {
                    pending = list(conn.notifications);
                    conn.notifications.clear();
                } else {
                    sock = conn._sock;
                }
            }
            if not pending {
                if sock is None {
                    stop.`wait(_LISTEN_POLL_SECONDS);
                    continue;
                }
                readable = select.select([sock], [], [], _LISTEN_POLL_SECONDS)[0];
                if stop.is_set() {
                    break;
                }
                if not readable {
                    continue;
                }
                with self._lock {
                    conn2: any = self._side_conn;
                    if conn2 is None {
                        break;
                    }
                    conn2.run('SELECT 1');
                    pending = list(conn2.notifications);
                    conn2.notifications.clear();
                }
            }
            for (pid, channel, payload) in pending {
                self._dispatch_notification(channel, payload);
            }
        } except Exception as e {
            logger.debug(f"listen loop hiccup: {e}");
            stop.`wait(_LISTEN_POLL_SECONDS);
        }
    }
}


impl PgStore._dispatch_notification(channel: str, payload: str) -> None {
    envelope: (ChannelMessage | None) = None;
    decoded = False;
    for lst in list(self._listeners) {
        if lst.ident != channel {
            continue;
        }
        body = payload;
        if lst.channel != channel {
            if not decoded {
                envelope = _channel_envelope(payload);
                decoded = True;
                if envelope is None {
                    logger.warning(
                        f"notification on {channel} carries no channel envelope;"
                        ' dropping it rather than guessing a subscriber'
                    );
                }
            }
            if envelope is None or envelope.channel != lst.channel {
                continue;
            }
            body = envelope.payload;
        }
        try {
            lst.callback(body);
        } except Exception as e {
            logger.warning(f"listener callback failed: {e}");
        }
    }
}


impl PgStore._promotion_columns -> list[tuple[str, str, str]] {
    out: list[tuple[str, str, str]] = [];
    for (arch, fields_l) in sorted(self.promotions.items()) {
        for fld in fields_l {
            col = f"g_{_sanitize_ident(arch)}_{_sanitize_ident(fld)}";
            out.append((arch, fld, col));
        }
    }
    return out;
}


impl PgStore._promoted_column_type(col: str) -> (str | None) {
    rows = self._run(
        'SELECT data_type FROM information_schema.columns '
        'WHERE table_name = :t AND column_name = :c',
        {'t': 'anchors', 'c': col.lower()}
    );
    return str(rows[0][0]) if rows else None;
}


impl PgStore._apply_promotions -> None {
    for (arch, fld, col) in self._promotion_columns() {
        try {
            have = self._promoted_column_type(col);
            if have is not None and have != 'jsonb' {
                logger.info(
                    f"promotion {arch}.{fld}: rebuilding {col} from {have} to jsonb"
                );
                self._run(f'DROP INDEX IF EXISTS idx_{col}', {});
                self._run(f'ALTER TABLE anchors DROP COLUMN IF EXISTS {col}', {});
            }
            self._run(
                f"""
                ALTER TABLE anchors ADD COLUMN IF NOT EXISTS {col} jsonb
                GENERATED ALWAYS AS (props->'archetype'->'{fld}') STORED
                """,
                {}
            );
            self._run(f'CREATE INDEX IF NOT EXISTS idx_{col} ON anchors ({col})', {});
        } except Exception as e {
            logger.warning(f"promotion {arch}.{fld} failed: {e}");
        }
    }
}


impl PgStore._property_graph_ddl -> None {
    if self.server_version() < 19 {
        return;
    }
    stmts = [
        """
        CREATE OR REPLACE VIEW graph_nodes AS
            SELECT id, arch_type, root_id, props FROM anchors
            WHERE kind = 'NodeAnchor'
        """,
        """
        CREATE OR REPLACE VIEW graph_edges AS
            SELECT id, arch_type, src, dst, undirected, props FROM anchors
            WHERE kind = 'EdgeAnchor' AND src IS NOT NULL AND dst IS NOT NULL
        """,
        """
        CREATE PROPERTY GRAPH IF NOT EXISTS jac_graph
            VERTEX TABLES (
                graph_nodes KEY (id) LABEL node PROPERTIES (arch_type)
            )
            EDGE TABLES (
                graph_edges KEY (id)
                    SOURCE KEY (src) REFERENCES graph_nodes (id)
                    DESTINATION KEY (dst) REFERENCES graph_nodes (id)
                    LABEL edge PROPERTIES (arch_type)
            )
        """
    ];
    for stmt in stmts {
        try {
            self._run(stmt, {});
        } except Exception as e {
            logger.debug(f"property graph ddl skipped: {e}");
            return;
        }
    }
}


impl PgStore.close -> None {
    parked: any = None;
    main_conn: any = None;
    side_conn: any = None;
    was_txn = False;
    listened = False;
    with self._lock {
        parked = self._stop_listen_thread();
        self._listeners = [];
        main_conn = self._conn;
        side_conn = self._side_conn;
        was_txn = self._in_txn;
        listened = self._side_listened;
        self._conn = None;
        self._side_conn = None;
        self._in_txn = False;
        self._side_listened = False;
    }
    self._join_listen_thread(parked);
    _park_conn(self.conninfo, main_conn, was_txn, False);
    _park_conn(self.conninfo, side_conn, False, listened);
}


impl PgStore.lock_wait(timeout: str) -> None {
    with self._lock {
        if self._in_txn {
            self._run(f"SET LOCAL lock_timeout = '{timeout}'", {});
        }
    }
}

impl _jsonable(o: object) -> str {
    return str(o);
}


impl _sanitize_ident(name: str) -> str {
    out = '';
    for ch in name.lower() {
        out += ch if (ch.isalnum() or ch == '_') else '_';
    }
    return out;
}


impl _store_ns(info: ConnInfo) -> str {
    return f"{info.unix_socket_dir or info.host}:{info.port}/{info.database}";
}


impl _channel_travels_verbatim(channel: str) -> bool {
    return (
        bool(channel)
        and '\x00' not in channel
        and len(channel.encode('utf-8')) <= _PG_CHANNEL_LIMIT
    );
}


impl _channel_ident(channel: str) -> str {
    if _channel_travels_verbatim(channel) {
        return channel;
    }
    import hashlib;
    digest = hashlib.sha256(channel.encode('utf-8')).hexdigest()[:_CHANNEL_DIGEST_LEN];
    stem = _sanitize_ident(channel)[:_PG_CHANNEL_LIMIT - _CHANNEL_DIGEST_LEN - 1];
    return f"{stem}_{digest}";
}


impl _quote_channel(ident: str) -> str {
    escaped = ident.replace('"', '""');
    return f'"{escaped}"';
}


impl _channel_wire_payload(channel: str, ident: str, payload: str) -> str {
    if ident == channel {
        return payload;
    }
    return json.dumps(
        {
            _CHANNEL_ENVELOPE_KEY: _CHANNEL_ENVELOPE_VERSION,
            'channel': channel,
            'payload': payload
        }
    );
}


impl _channel_envelope(payload: str) -> (ChannelMessage | None) {
    try {
        data = json.loads(payload);
    } except Exception {
        return None;
    }
    if not isinstance(data, dict)
        or data.get(_CHANNEL_ENVELOPE_KEY) != _CHANNEL_ENVELOPE_VERSION {
        return None;
    }
    return ChannelMessage(
        channel=str(data.get('channel', '')), payload=str(data.get('payload', ''))
    );
}


impl _app_identity -> str {
    import sys;
    cmd = 'embedded';
    try {
        argv = list(sys?.argv or []);
        if argv {
            cmd = os.path.basename(str(argv[0]) or '') or 'embedded';
            if cmd.startswith('jac') and len(argv) > 1 {
                sub = str(argv[1]);
                if sub and not sub.startswith('-') {
                    cmd = sub;
                }
            }
        }
    } except Exception {
        cmd = 'unknown';
    }
    return f"jac:{os.getpid()}:{cmd}"[:63];
}


impl _schema_lock_key -> int {
    import hashlib;
    digest = hashlib.sha256(_SCHEMA_LOCK_TAG.encode('utf-8')).digest()[:8];
    return int.from_bytes(digest, 'big', signed=True);
}


impl _sqlstate(e: Exception) -> str {
    for arg in getattr(e, 'args', ()) {
        if isinstance(arg, dict) and 'C' in arg {
            return str(arg.get('C') or '');
        }
    }
    return '';
}


impl _parse_pid(raw: str) -> (int | None) {
    try {
        return int(raw);
    } except ValueError {
        return None;
    }
}


impl _owner_alive(pid: (int | None)) -> bool {
    if pid is None or pid <= 0 {
        return True;
    }
    try {
        os.kill(pid, 0);
        return True;
    } except ProcessLookupError {
        return False;
    } except Exception {
        return True;
    }
}


impl _park_conn(info: any, conn: any, in_txn: bool, listened: bool) -> None {
    if conn is None {
        return;
    }
    if not pool_enabled() or getattr(conn, '_closed', False) {
        try {
            conn.close();
        } except Exception {}
        return;
    }
    try {
        if in_txn {
            conn.run('ROLLBACK');
        }
        conn.run(
            "DO $$ BEGIN PERFORM pg_advisory_unlock_all(); EXECUTE 'RESET ALL'; "
                + "EXECUTE 'UNLISTEN *'; EXECUTE 'DISCARD TEMP'; EXECUTE 'DISCARD SEQUENCES'; END $$"
        );
        if listened {
            conn.notifications.clear();
        }
    } except Exception {
        try {
            conn.close();
        } except Exception {}
        return;
    }
    release(info, conn);
}


impl _conn_dead(e: Exception) -> bool {
    if isinstance(e, (ConnectionError, BrokenPipeError, EOFError, OSError)) {
        return True;
    }
    for arg in getattr(e, 'args', ()) {
        if isinstance(arg, dict)
            and arg.get('C') in ('08006', '08003', '57P01', '57P03', '25P03') {
            return True;
        }
    }
    return False;
}

impl PgStore.new_session -> PgStore {
    return PgStore(
        conninfo=self.conninfo,
        ensure_cb=self.ensure_cb,
        promotions=dict(self.promotions),
        auto_schema=self.auto_schema
    );
}
