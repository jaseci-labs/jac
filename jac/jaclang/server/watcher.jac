import threading;
import time;
import from pathlib { Path }

enum ChangeType { CREATED, MODIFIED, DELETED }

def annex_folders_of(module_path: str) -> list[str];
def watch_roots(base: str, app_root: str, sources: list[str]) -> list[str];
def application_watch_roots(base: str, application: any, program: any) -> list[str];

obj FileChangeEvent {
    has path: str,
        change_type: ChangeType,
        timestamp: float,
        is_directory: bool = False;
}

obj JacFileWatcher {
    has watch_paths: list[str],
        compiler_source_roots: list[str] = [],
        pattern: str = "*.jac",
        additional_patterns: list[str] = [
            "*.tsx",
            "*.js",
            "*.css",
            "*.scss",
            "*.png",
            "*.jpg",
            "*.jpeg",
            "jac.toml"
        ],
        _observer: any = None,
        _callbacks: list[Callable[[FileChangeEvent], None]] = [],
        _debounce_ms: int = 100,
        _running: bool = False,
        _pending_events: dict[str, FileChangeEvent] = {},
        _last_flush: float = 0.0;

    static has _events_lock: threading.Lock = threading.Lock();

    def start -> None;
    def stop -> None;
    def add_callback(callback: Callable[[FileChangeEvent], None]) -> None;
    def remove_callback(callback: Callable[[FileChangeEvent], None]) -> None;
    def _on_change(
        path: str, change_type: ChangeType, is_directory: bool = False
    ) -> None;

    def _debounce_flush -> None;
    def _beside_watched_file(path: str) -> bool;
    def _foreign_shared_annex(path: str) -> bool;
    def _inside_ignored_directory(path: str, is_directory: bool = False) -> bool;
    def _matches_pattern(path: str) -> bool;
    def _notify_callbacks(event: FileChangeEvent) -> None;
}
