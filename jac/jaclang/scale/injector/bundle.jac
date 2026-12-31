import io;
import os;
import hashlib;
import logging;
import shutil;
import subprocess;
import tarfile;
import tempfile;
import time;
import tomllib;
import from pathlib { Path }

glob logger = logging.getLogger(__name__);

glob APP_VOLUME_NAME: str = "jac-app",
     APP_MOUNT_PATH: str = "/app",
     JAC_HOME: str = "/app/.jachome",
     TOOLCHAIN_SUBDIR: str = ".jactoolchain",
     DEFAULT_SEAL_TIMEOUT_S: int = 1800,
     PLACEHOLDER_JAC_TOML: str = "[project]\nname = \"app\"\n",
     STAGE_PREFIX: str = "jac-app-precompile-",
     STAGE_REAP_AGE_S: int = 86400;

glob _stage_roots: list[str] = [],
     SEAL_CACHE_KEEP: int = 2,
     CLIENT_CACHE_KEEP: int = 2;

glob _reported_prunes: set[str] = set();

glob _EXCLUDE_DIRS: set[str] = {
         ".jac",
         "__pycache__",
         "node_modules",
         ".git",
         "dist",
         "build",
         ".venv",
         "venv",
         ".mypy_cache",
         ".pytest_cache"
     };

glob _EXCLUDE_ENV: set[str] = {"PYTHONPATH", "PYTHONHOME", "JAC_HANDOFF"};

glob _CLIENT_DIST: tuple[str, ...] = (".jac", "client", "dist");

glob BAKED_CLIENT_INDEX: str = ".jac/client/dist/index.html";

glob VENDORED_MANIFEST: str = "_vendor/VENDOR.json";

glob _BUNDLE_REQUIRED: tuple[tuple[str, ...], ...] = (
         _CLIENT_DIST,
         (".jac", "admin")
     );


def _is_bundle_required(rel: Path) -> bool;


def _may_hold_bundle_required(rel: Path) -> bool;


def _is_client_dist(rel: Path) -> bool;


obj BundleSourceFilter {
    has ignore_patterns: list[str];

    def parks(rel: Path) -> bool;
    def is_build_tree(rel: Path) -> bool;
    def excludes_tree(rel: Path) -> bool;
    def excludes(rel: Path) -> bool;
    def matching_ignore_pattern(rel: Path) -> str;
    def exclusion_reason(rel: Path) -> str;
}


def source_filter_for(base: Path) -> BundleSourceFilter;


def _project_config(project_dir: str) -> any;


def _entry_module_spec(project_dir: str) -> (tuple[Path, Path] | None);


def entry_module_rel(project_dir: str) -> (Path | None);


def assert_entry_module_ships(base: Path, excluded: BundleSourceFilter);


def _exclude_dir_root(rel: Path) -> (str | None);


def partition_bundle_sources(base: Path) -> tuple[list[Path], list[str]];


def bundle_source_files(base: Path) -> list[Path];


def client_build_sources(base: Path) -> list[Path];


def _with_client_dist(raw: bytes, base: Path) -> bytes;


def resolve_fleet_entries(project_dir: str, fleet: any) -> dict[str, str];


def _fleet_entry_rel(base: Path, app: str, file: str) -> str;


def check_fleet_entries(
    base: Path,
    members: list[str],
    excluded: BundleSourceFilter,
    fleet: (FleetSpec | None)
) -> dict[str, str];


def unresolved_toml_references(text: str, environ: dict[str, str]) -> list[str];


def _is_shell_script_ref(ref: any) -> bool;


def add_source_members(
    tar: tarfile.TarFile, base: Path, sources: (list[Path] | None) = None
);


def nested_sanitized_tomls(base: Path) -> dict[str, str];


def stage_roots_in_use -> list[str];


def _stage_root_prefix -> str;


def _stage_root_pid(name: str) -> int;


def _pid_alive(pid: int) -> bool;


def _stage_root_expired(stage_root: Path) -> bool;


def reap_stale_stage_roots -> int;


def remove_stage_root(stage_root: Path);


def _remove_stage_roots;


def seal_step_env -> dict[str, str];


def _stage_app(
    base: Path,
    sanitized_toml: (str | None),
    sources: (list[Path] | None) = None,
    tomls: (dict[str, str] | None) = None
) -> Path;


def release_binary_env -> dict[str, str];


def _child_tree_script(
    jac_path: Path,
    work_dir: Path,
    timeout_s: int,
    rel_candidates: tuple[str, ...],
    fallback: Path
) -> Path;


def sealed_app_name(project_dir: str, fleet: (FleetSpec | None)) -> str;


def sealed_entry_module(project_dir: str, fleet: (FleetSpec | None)) -> str;


def staged_jac_toml(sanitized: (str | None), entry_module: str) -> (str | None);


def shipped_jac_toml(project_dir: str, fleet: (FleetSpec | None)) -> (str | None);


def shipped_tomls(project_dir: str, fleet: (FleetSpec | None)) -> dict[str, str];


def require_serve_manifest(stage: Path, detail: str = "") -> Path;


def _precompile_app(
    base: Path,
    seal_binary: bytes,
    sanitized_toml: (str | None),
    timeout_s: int,
    app: str = "",
    sources: (list[Path] | None) = None,
    tomls: (dict[str, str] | None) = None,
    seed: (Path | None) = None,
    bake_client: bool = False
) -> Path;


def fat_bundle_setting(project_dir: str) -> tuple[bool, bool];


def fat_bundle_enabled(project_dir: str) -> bool;


def seal_timeout_setting(project_dir: str) -> int;


def seal_cache_setting(project_dir: str) -> (Path | None);


def _vendor_stage(stage: Path, seal_binary: bytes, pod_arch: str = "");


def _resolved_python_specs(stage: Path) -> list[str];


def _strip_external_record_lines(site: Path);


def staged_venv_files(stage: Path) -> list[Path];


def _prune_seed_pip(site: Path, specs: list[str]);


def _venv_stage(stage: Path, seal_binary: bytes, timeout_s: int);


def _input_digest(
    base: Path,
    sources: list[Path],
    binary: bytes,
    parts: list[str],
    tomls: dict[str, str]
) -> str;


def seal_input_digest(
    base: Path,
    sources: list[Path],
    seal_binary: bytes,
    pod_arch: str,
    app_name: str,
    sanitized: (str | None),
    fat: bool,
    tomls: dict[str, str],
    bake_client: bool = False
) -> str;


def client_input_digest(
    base: Path,
    sources: list[Path],
    jac_binary: bytes,
    entry_rel: str,
    sanitized: (str | None),
    tomls: dict[str, str]
) -> str;


def _client_cache_dir(base: Path) -> Path;


def cached_client_dist(base: Path, key: str) -> (Path | None);


def remember_client_dist(base: Path, key: str, dist: str);


def _seal_cache_dir(base: Path) -> Path;


def _mtime(path: Path) -> float;


def _latest_seal(base: Path) -> (Path | None);


def _seed_precompiled(stage: Path, seed: (Path | None)) -> int;


def _cached_seal(cache: Path, key: str) -> (bytes | None);


def _bundle_ships(raw: bytes, member: str) -> bool;


def sealed_tomls(raw: bytes) -> dict[str, str];


def _seal_reusable(raw: bytes, manifest: str, bake_client: bool, fat: bool) -> bool;


def _remember_seal(
    cache: Path, key: str, raw: bytes, keep: int = SEAL_CACHE_KEEP, mode: int = 0o600
);


def pack_jab(
    project_dir: str,
    seal_binary: bytes,
    pod_arch: str = "",
    fleet: any = None,
    client_ready: any = None,
    bake_client: bool = False
) -> bytes;


def content_address(raw: bytes) -> str;


def bundle_object_key(app_name: str, digest: str) -> str;


def _app_only_member(name: str) -> bool;


def gateway_input_digest(raw: bytes) -> str;


def gateway_object_key(app_name: str, digest: str) -> str;


def ensure_jac_toml_cmd -> str;
