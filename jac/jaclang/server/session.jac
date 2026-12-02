import logging;
import os;
import threading;
import from collections.abc { Generator }
import from uuid { UUID }

glob logger = logging.getLogger(__name__),
     PIN_ATTEMPTS = 20,
     FIRST_LOCK_WAIT = '250ms',
     SESSION_THREADS = 16,
     EDGE_PAGE = 1000,
     HOP_BATCH_LIMIT = 1000,
     SCRATCH_ENV = 'JAC_DB_SCRATCH',
     SCRATCH_OWNER_ENV = 'JAC_DB_SCRATCH_OWNER',
     RETENTION_ENV = 'JAC_DB_RETENTION_DAYS',
     RO_UNITS_ENV = 'JAC_DB_RO_UNITS',
     RO_WRITER_TTL_ENV = 'JAC_DB_RO_WRITER_TTL_S',
     _unit_writers: dict[str, float] = {},
     __all__ = [
         'Session',
         'promotions_for',
         'conninfo_from_url',
         'shared_pg_data_dir',
         'ProjectDatabase',
         'project_database',
         'project_db_name',
         'takeover_project',
         'mark_scratch_base',
         'scratch_requested',
         'scratch_lease',
         'scratch_owner_pid',
         'own_child_databases',
         'drop_owned_databases',
         'drop_scratch_database',
         'retention_days_for',
         'runtime_for_base',
         'ro_units_enabled',
         'unit_writes_recorded',
         'record_unit_writes',
         'transient_db_error',
         'conflict_policy',
         'SCRATCH_ENV',
         'SCRATCH_OWNER_ENV',
         'RETENTION_ENV',
         'RO_UNITS_ENV'
     ];


def ro_units_enabled -> bool;


def _writer_ttl -> float;


def unit_writes_recorded(key: str) -> bool;


def transient_db_error(e: Exception) -> bool;


def conflict_policy -> tuple[int, int];


def record_unit_writes(key: str);


obj ScratchLease {
    has database: str,
        reset: bool = False;
}


obj RuntimeLease {
    has runtime: PgRuntime,
        reset: bool = False;
}


obj ScratchState {
    has database: str,
        base_path: str,
        owner_pid: int = 0;
}


def promotions_for(base_path: (str | None)) -> dict[str, list[str]];
def shared_pg_data_dir -> str;
obj ProjectDatabase {
    has name: str,
        owner: str,
        in_project: bool = False;
}


def project_database(base_path: str, target_path: (str | None)) -> ProjectDatabase;
def project_db_name(base_path: str, target_path: (str | None)) -> str;
def conninfo_from_url(url: str) -> ConnInfo;
def takeover_project(base_path: str, target_path: (str | None) = None) -> int;
def mark_scratch_base(base_path: str) -> None;
def scratch_requested(base_path: (str | None)) -> bool;
def scratch_lease(base_path: str) -> ScratchLease;
def scratch_owner_pid -> int;
def own_child_databases -> None;
def drop_owned_databases(data_dir: str = '') -> int;
def drop_scratch_database -> None;
def retention_days_for(base_path: (str | None)) -> int;
def runtime_for_base(base_path: str, target_path: (str | None) = None) -> RuntimeLease;


obj RowState {
    has hash: int,
        version: int,
        arch_type: str = '';
}


obj TxnWrites {
    has upserted: list[UUID],
        removed: list[UUID],
        joined: bool = False;
}


obj UnflushedAnchor {
    has anchor: Anchor,
        stored: (dict[str, object] | None),
        hash: int,
        known: (RowState | None) = None,
        written: int = 0,
        baseline: (dict[str, tuple[int, object]] | None) = None;
}


obj RowLedger {
    has _committed: dict[UUID, RowState] postinit,
        _upserted: dict[UUID, RowState] postinit,
        _removed: set[UUID] postinit,
        _joined: bool postinit,
        rollbacks: int = 0;

    def postinit -> None;
    def current(id: UUID) -> (RowState | None);
    def write_version(id: UUID) -> int;
    def loaded(id: UUID, state: RowState) -> None;
    def upserted(id: UUID, state: RowState) -> None;
    def removed(id: UUID) -> None;
    def joined -> None;
    def forget(id: UUID) -> None;
    def in_flight -> bool;
    def promote -> None;
    def discard -> TxnWrites;
    def clear -> None;
    def _reset -> None;
}


obj Session(Memory) {
    has _store: (Store | None) = None,
        _data_location: (str | None) = None,
        _lease: (RuntimeLease | None) = None,
        _rows: RowLedger postinit,
        _lost: bool postinit,
        _fetch_count: int postinit,
        _active_units: int postinit,
        _flushing: (int | None) postinit,
        _read_scopes: int postinit,
        _ro_units: int postinit,
        _ro_retry_raised: str | None postinit,
        _unit_stack: list[tuple[(str | None), bool]] postinit,
        _rerun_threads: set[int] postinit,
        _snapshot_reads: set[UUID] postinit,
        _txn_gen: int postinit,
        _foreign_refs: set[UUID] postinit,
        _contended: set[UUID] postinit,
        _hop_writes: int postinit,
        _hop_cache:
            dict[
                any,
                tuple[tuple[int, int], dict[UUID, list[tuple[any, any]]]]
            ] postinit,
        _hop_siblings: dict[UUID, tuple[UUID, ...]] postinit,
        _hop_groups_token: (tuple[int, int] | None) postinit,
        _queued: list[UUID] postinit,
        _last_conflict: set[UUID] postinit,
        _txn_open: bool postinit,
        _scan_clean: bool postinit,
        _scan_sealed: bool postinit,
        _scan_safe: bool postinit;

    override def new_session(target_path: str) -> Session;
    override def preserve_unresolved_ref(id: UUID) -> bool;

    has store: (Store | None) {
        getter {
            if self._store is None and self.base_path {
                with self._lock {
                    if self._store is None {
                        self._boot_store();
                    }
                }
            }
            return self._store;
        }
        setter(value: (Store | None)) {
            self._store = value;
            self._data_location = None;
        }
    }

    def postinit -> None;
    def _runtime_lease -> RuntimeLease;
    def _boot_store -> None;
    def data_location -> (str | None);
    def __repr__ -> str;
    def get(id: UUID) -> (Anchor | None);
    def delete(id: UUID) -> None;
    def close -> None;
    override def park_idle -> None;
    override async def apark_idle -> None;
    def `has(id: UUID) -> bool;
    def get_roots -> Generator[Root, None, None];
    def commit(anchor: (Anchor | None) = None) -> None;
    def abort -> None;
    def batch_get(ids: list[UUID]) -> dict[UUID, Anchor];
    def quarantine_ref(referrer: (Anchor | None), stub: Anchor) -> None;
    def run_request(body: Callable) -> any;
    def reset_fetch_count -> None;
    def get_fetch_count -> int;
    def _hop_token -> (tuple[int, int] | None);
    def batching -> bool;
    def _drop_hop_state -> None;
    def note_siblings(ids: list[UUID]) -> None;
    def hop_siblings(origin: UUID) -> tuple[UUID, ...];
    def hop_cached(key: any, origin: UUID) -> (list[tuple[any, any]] | None);
    def hop_store(key: any, by_origin: dict[UUID, list[tuple[any, any]]]) -> None;
    def unit_enter(key: (str | None) = None) -> None;
    def unit_exit -> None;
    def unit_depth -> int;
    override def note_effect_failure(e: Exception) -> None;
    def read_scope_enter -> None;
    def read_scope_exit -> None;
    def flush(full: bool = False) -> None;
    def seal_scan -> None;
    def unseal_scan -> None;
    def _flush_locked(full: bool) -> None;
    def _unflushed(full: bool) -> list[UnflushedAnchor];
    def ensure_writable_txn -> None;
    def read_barrier -> None;
    def _begin_writable -> None;
    def wait_turn -> None;
    def _begin_txn(isolation: TxnIsolation) -> None;
    override async def acommit(anchor: (Anchor | None) = None) -> None;
    override async def aabort -> None;
    override async def aunit_exit -> None;
    override async def aclose -> None;
    def _leave_queue -> None;
    def _commit_txn -> None;
    def _rollback_txn -> None;
    def _lose_on_conflict(cause: (Exception | None)) -> None;
    def _reclaim_dead_txn -> None;
    def _ensure_txn -> None;
    def _txn_isolation -> TxnIsolation;
    def _register_ro_writers -> str;
    def _raise_ro_retry -> None;
    def take_ro_retry -> str | None;
    def _drop_snapshot_reads -> None;
    def _expired(anchor: Anchor) -> bool;
    def _materialize(row: AnchorRow) -> (Anchor | None);
    def _load_edges(nd: NodeAnchor) -> list[EdgeAnchor];
    def _serialize(
        anchor: Anchor,
        stored: (dict[str, object] | None) = None,
        known: (RowState | None) = None
    ) -> AnchorRow;

    def _forget_loaded -> None;
}
