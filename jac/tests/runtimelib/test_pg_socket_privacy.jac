"""The embedded Postgres socket is private to the account that runs jac.

The cluster is initialised with `trust` auth, so anyone who can reach its Unix
socket connects as the superuser with no password. The socket directory lives
in the shared temp dir under a name derived from the data directory, so it
must be created 0700 and must not be adopted when another account, or a
symlink, already holds that name. Postgres must also create the socket itself
0700 rather than its default 0777.

Every test boots (or refuses to boot) an isolated cluster under a temp dir,
with the temp dir that holds the socket directory pointed at a private folder,
so nothing here touches the developer's shared cluster.
"""

import os;
import shutil;
import stat;
import tempfile;
import jaclang.data.pgembed as pgembed;
import signal;
import subprocess;
import from jaclang.data.pgembed { PgRuntime, PgPrivPlan, PgPrivMode, PgRunAs }


obj Sandbox {
    has base: str,
        tmp: str,
        data_dir: str,
        old_tempdir: (str | None),
        old_umask: int;
}


"""A private temp dir for the socket directory, a data dir beside it, and the
group-writable umask (0002) many desktop distributions ship."""
def _sandbox -> Sandbox {
    base = tempfile.mkdtemp(prefix="jac-pgsock-");
    tmp = os.path.join(base, "tmp");
    os.mkdir(tmp);
    os.chmod(tmp, 0o1777);
    old_tempdir = tempfile.tempdir;
    tempfile.tempdir = tmp;
    old_umask = os.umask(0o002);
    return Sandbox(
        base=base,
        tmp=tmp,
        data_dir=os.path.join(base, "pg", "main"),
        old_tempdir=old_tempdir,
        old_umask=old_umask
    );
}


def _teardown(box: Sandbox, rt: PgRuntime) {
    try {
        rt.stop();
    } except Exception {}
    os.umask(box.old_umask);
    tempfile.tempdir = box.old_tempdir;
    shutil.rmtree(box.base, ignore_errors=True);
}


def _mode(path: str) -> int {
    return stat.S_IMODE(os.lstat(path).st_mode);
}


test "a fresh cluster's socket directory and socket are 0700" {
    box = _sandbox();
    rt = PgRuntime(data_dir=box.data_dir, database="postgres");
    try {
        info = rt.ensure();
        sock_dir = str(info.unix_socket_dir);
        assert os.path.dirname(sock_dir) == box.tmp , sock_dir;
        assert _mode(sock_dir) == 0o700 , (
            f"socket directory is {oct(_mode(sock_dir))}, want 0o700: other "
            'accounts can reach a trust-auth cluster'
        );
        sock = os.path.join(sock_dir, f".s.PGSQL.{info.port}");
        assert stat.S_ISSOCK(os.lstat(sock).st_mode) , sock;
        assert _mode(sock) == 0o700 , f"socket is {oct(_mode(sock))}, want 0o700";
    } finally {
        _teardown(box, rt);
    }
}


test "a socket directory left open by an older jac is tightened to 0700" {
    box = _sandbox();
    rt = PgRuntime(data_dir=box.data_dir, database="postgres");
    try {
        sock_dir = rt._sock_dir();
        os.mkdir(sock_dir);
        os.chmod(sock_dir, 0o777);
        rt.ensure();
        assert _mode(sock_dir) == 0o700 , (
            f"socket directory stayed {oct(_mode(sock_dir))}, want 0o700"
        );
    } finally {
        _teardown(box, rt);
    }
}


test "a symlink in place of the socket directory is refused" {
    box = _sandbox();
    rt = PgRuntime(data_dir=box.data_dir, database="postgres");
    try {
        elsewhere = os.path.join(box.base, "elsewhere");
        os.mkdir(elsewhere);
        os.chmod(elsewhere, 0o777);
        os.symlink(elsewhere, rt._sock_dir());
        refused = "";
        try {
            rt.ensure();
        } except RuntimeError as e {
            refused = str(e);
        }
        assert "refusing to use the postgres socket directory" in refused , (
            f"a symlinked socket directory was used: {refused!r}"
        );
        assert not rt.is_running() , 'postgres started behind a symlink';
        assert os.listdir(elsewhere) == [] , os.listdir(elsewhere);
        assert _mode(elsewhere) == 0o777 , 'the symlink target was changed';
    } finally {
        _teardown(box, rt);
    }
}


"""A non-root test can't create a directory owned by another account, so the
runtime is told it runs as a different uid: the directory then belongs to
"someone else" exactly as one pre-created by another account would."""
test "a socket directory owned by another account is refused" {
    box = _sandbox();
    rt = PgRuntime(data_dir=box.data_dir, database="postgres");
    real_uid = pgembed._effective_uid;
    try {
        rt._priv = PgPrivPlan(mode=PgPrivMode.AS_IS);
        rt._resolve_binaries();
        rt._initdb_if_needed(str(rt._bin_dir));
        os.mkdir(rt._sock_dir());
        os.chmod(rt._sock_dir(), 0o777);
        mine = os.lstat(rt._sock_dir()).st_uid;

        def _someone_else -> int {
            return mine + 1;
        }
        pgembed._effective_uid = _someone_else;
        refused = "";
        try {
            rt.ensure();
        } except RuntimeError as e {
            refused = str(e);
        }
        pgembed._effective_uid = real_uid;
        assert "refusing to use the postgres socket directory" in refused , (
            f"a socket directory owned by another account was used: {refused!r}"
        );
        assert f"uid {mine}" in refused , refused;
        assert not rt.is_running() , 'postgres started in a foreign directory';
    } finally {
        pgembed._effective_uid = real_uid;
        _teardown(box, rt);
    }
}


test "the server options make postgres create its socket 0700" {
    rt = PgRuntime(data_dir="/nonexistent/pg/main", database="postgres");
    assert "-c unix_socket_permissions=0700" in rt._server_opts() , (rt._server_opts());
}


"""A cluster an older jac started keeps running after an upgrade. The next
`ensure()` reuses it, and must close the socket directory without a restart:
a 0700 directory makes the 0777 socket inside it unreachable."""
test "a cluster an older jac left running is closed by the next ensure" {
    box = _sandbox();
    rt = PgRuntime(data_dir=box.data_dir, database="postgres");
    try {
        info = rt.ensure();
        sock_dir = str(info.unix_socket_dir);
        sock = os.path.join(sock_dir, f".s.PGSQL.{info.port}");
        os.chmod(sock_dir, 0o755);
        os.chmod(sock, 0o777);
        again = PgRuntime(data_dir=box.data_dir, database="postgres");
        again.ensure();
        assert rt.is_running() , 'the running cluster should be reused';
        assert _mode(sock_dir) == 0o700 , (
            f"a running cluster's socket directory stayed {oct(_mode(sock_dir))}"
        );
    } finally {
        _teardown(box, rt);
    }
}


obj _FakeServer {
    has argv: list[str] = [];

    def send_signal(signum: int) -> None {}
    def `wait -> int {
        return 0;
    }
}


"""`jac db serve` starts postgres itself rather than through `pg_ctl`, so its
argv must carry the socket permission and its directory must be prepared."""
test "jac db serve prepares the socket directory and asks for a 0700 socket" {
    box = _sandbox();
    rt = PgRuntime(data_dir=box.data_dir, database="postgres", tcp=True);
    real_popen = subprocess.Popen;
    old_term = signal.getsignal(signal.SIGTERM);
    old_int = signal.getsignal(signal.SIGINT);
    seen = _FakeServer();
    try {
        rt._initdb_if_needed(rt._resolve_binaries());
        sock_dir = rt._sock_dir();
        os.mkdir(sock_dir);
        os.chmod(sock_dir, 0o777);

        def _fake_popen(argv: list[str], **kwargs: object) -> _FakeServer {
            seen.argv = list(argv);
            return seen;
        }
        setattr(subprocess, "Popen", _fake_popen);
        rt.serve();
        setattr(subprocess, "Popen", real_popen);
        assert "unix_socket_permissions=0700" in seen.argv , seen.argv;
        assert f"unix_socket_directories={sock_dir}" in seen.argv , seen.argv;
        assert _mode(sock_dir) == 0o700 , (
            f"serve left the socket directory {oct(_mode(sock_dir))}"
        );
    } finally {
        setattr(subprocess, "Popen", real_popen);
        signal.signal(signal.SIGTERM, old_term);
        signal.signal(signal.SIGINT, old_int);
        _teardown(box, rt);
    }
}


"""Run as root, jac drops postgres to an unprivileged account and hands it the
socket directory, so a directory that account owns is accepted. The test can't
run as root, so the runtime is told it is someone else and drops to this uid."""
test "under a privilege drop the drop account's directory is accepted and closed" {
    box = _sandbox();
    rt = PgRuntime(data_dir=box.data_dir, database="postgres");
    real_uid = pgembed._effective_uid;
    try {
        mine = os.getuid();
        rt._priv = PgPrivPlan(
            mode=PgPrivMode.DROP,
            run_as=PgRunAs(name="pgdrop", uid=mine, gid=os.getgid())
        );
        sock_dir = rt._sock_dir();
        os.mkdir(sock_dir);
        os.chmod(sock_dir, 0o775);

        def _root_like -> int {
            return mine + 1;
        }
        pgembed._effective_uid = _root_like;
        info = rt.ensure();
        pgembed._effective_uid = real_uid;
        assert str(info.unix_socket_dir) == sock_dir , info.unix_socket_dir;
        assert rt.is_running() , 'postgres did not start as the drop account';
        assert _mode(sock_dir) == 0o700 , oct(_mode(sock_dir));
    } finally {
        pgembed._effective_uid = real_uid;
        _teardown(box, rt);
    }
}
