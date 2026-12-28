"""Launch parity commands in a private tree and track their temporary credentials."""

from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import threading
import time
from typing import NamedTuple

ROOT = Path(__file__).resolve().parents[1]
if os.name == "posix":
    import pwd

    REAL_HOME = Path(pwd.getpwuid(os.getuid()).pw_dir)
else:
    REAL_HOME = Path.home()

ORACLE = REAL_HOME / ".builds/kinko-oracle/kinko-go"
ORACLE_BIN = ORACLE.with_name("kinko-go.bin")
DEFAULT_TIMEOUT = 60
SERVICE = "kinko-session-wrap"
ACCOUNT = re.compile(r"kinko-session-wrap:[0-9a-f]{64}\Z")
RESERVED = {"HOME", "USERPROFILE", "KINKO_DATA_DIR", "KINKO_CONFIG", "KINKO_ORACLE_NO_KEYCHAIN"}


class Result(NamedTuple):
    code: int
    stdout: bytes
    stderr: bytes
    started: datetime
    ended: datetime
    seconds: float
    peak_bytes: int


def vector_mode() -> bool:
    return os.environ.get("KINKO_CI_ORACLE_MODE") == "vectors"


def omitted_live(count: int, comparison: str) -> None:
    print(f"CI vector mode omitted {count} live Go {comparison}")


def output_root() -> Path:
    return Path(os.environ.get("ODIN_BUILD_ROOT") or REAL_HOME / ".builds/odin").expanduser().resolve()


def build(name: str, release: bool = False) -> Path:
    command = [sys.executable, "-B", str(ROOT / "scripts/package_checks.py"), "program", name]
    if release:
        command.append("--release")
    completed = subprocess.run(command, cwd=ROOT, stdout=subprocess.PIPE, check=True)
    return _program(Path(os.fsdecode(completed.stdout).rstrip("\r\n")))


def _program(program: Path) -> Path:
    resolved = program.resolve(strict=True)
    if not resolved.is_file():
        raise ValueError("expected a binary")
    if (resolved in (ORACLE.resolve(), ORACLE_BIN.resolve())
            or resolved.is_relative_to(output_root())):
        return resolved
    raise ValueError("program must be the oracle or a binary below the Odin build output")


def _child_env(tmp: Path, data: Path, config: Path, extra: dict[str, str]) -> dict[str, str]:
    if os.name == "nt":
        system = os.environ.get("SYSTEMROOT", r"C:\Windows")
        fixed = {"SYSTEMROOT": system, "PATH": str(Path(system) / "System32")}
    else:
        fixed = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin"}
        if sys.platform.startswith("linux") and "DBUS_SESSION_BUS_ADDRESS" in os.environ:
            fixed["DBUS_SESSION_BUS_ADDRESS"] = os.environ["DBUS_SESSION_BUS_ADDRESS"]
    result = dict(fixed, HOME=str(REAL_HOME), TMPDIR=str(tmp), TZ="UTC", LC_ALL="C",
                  KINKO_DATA_DIR=str(data), KINKO_CONFIG=str(config))
    for name, value in extra.items():
        upper = name.upper()
        if upper in RESERVED or upper.startswith(("DYLD_", "LD_")):
            raise ValueError(f"reserved environment variable: {name}")
        if not name or "=" in name or "\0" in name or "\0" in value:
            raise ValueError("invalid child environment")
        result[name] = value
    return result


def _isolated(path: Path) -> Path:
    resolved = path.resolve()
    for location in (".local/kinko", ".local/kinko-backups", ".config/kinko"):
        relative = Path(location)
        forbidden = (REAL_HOME / relative.parent).resolve() / relative.name
        if resolved.is_relative_to(forbidden) or forbidden.is_relative_to(resolved):
            raise ValueError("oracle root overlaps a live vault location")
    return resolved


def _safe_path(root: Path, path: Path) -> Path:
    if not path.resolve().is_relative_to(root) or path.is_symlink():
        raise ValueError(f"path escapes the isolated root: {path.relative_to(root)}")
    return path


def _safe_args(args: list[str]) -> None:
    # Completion treats every following word as input to the completion parser.
    if args and args[0] in ("__complete", "__completeNoDesc"):
        return
    # The prepended options and environment must agree until the option terminator.
    for value in args:
        if value == "--":
            break
        if value.split("=", 1)[0] in ("--kinko-dir", "--config"):
            raise ValueError("data and config paths are managed by the oracle root")


def _reap(process: subprocess.Popen, deadline: float) -> int:
    if hasattr(os, "wait4"):
        try:
            while True:
                pid, status, usage = os.wait4(process.pid, os.WNOHANG)
                if pid:
                    process.returncode = os.waitstatus_to_exitcode(status)
                    return usage.ru_maxrss * (1 if sys.platform == "darwin" else 1024)
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise subprocess.TimeoutExpired(process.args[0], 0)
                time.sleep(min(remaining, 0.002))
        finally:
            if process.returncode is None:
                # Avoid Popen.poll here, which would reap the child before wait4.
                try:
                    os.kill(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                _, status, _ = os.wait4(process.pid, 0)
                process.returncode = os.waitstatus_to_exitcode(status)
    try:
        process.wait(timeout=max(0, deadline - time.monotonic()))
        return _windows_peak(process)
    finally:
        if process.returncode is None:
            process.kill()
            process.wait()


def _windows_peak(process: subprocess.Popen) -> int:
    import ctypes
    from ctypes import wintypes

    class Counters(ctypes.Structure):
        _fields_ = [("cb", wintypes.DWORD), ("faults", wintypes.DWORD),
                    ("peak", ctypes.c_size_t), ("working", ctypes.c_size_t),
                    ("peak_paged", ctypes.c_size_t), ("paged", ctypes.c_size_t),
                    ("peak_nonpaged", ctypes.c_size_t), ("nonpaged", ctypes.c_size_t),
                    ("pagefile", ctypes.c_size_t), ("peak_pagefile", ctypes.c_size_t)]

    counters = Counters()
    counters.cb = ctypes.sizeof(counters)
    query = ctypes.WinDLL("psapi", use_last_error=True).GetProcessMemoryInfo
    query.argtypes = (wintypes.HANDLE, ctypes.POINTER(Counters), wintypes.DWORD)
    query.restype = wintypes.BOOL
    if not query(int(process._handle), ctypes.byref(counters), counters.cb):
        raise ctypes.WinError(ctypes.get_last_error())
    return counters.peak


def _accounts(path: Path) -> set[str]:
    ledger = _safe_path(path, path / "accounts.txt")
    if not ledger.exists():
        return set()
    accounts = set(ledger.read_text(encoding="ascii").splitlines())
    if any(not ACCOUNT.fullmatch(value) for value in accounts):
        raise ValueError("invalid keychain account ledger")
    return accounts


def _record_accounts(path: Path) -> None:
    previous = _accounts(path)
    parents = [path]
    alternate = _safe_path(path, path / "at")
    try:
        parents.extend(candidate for candidate in alternate.iterdir()
                       if not candidate.is_symlink() and not candidate.is_junction() and candidate.is_dir())
    except OSError:
        pass
    current = set()
    for parent in parents:
        data = parent / "data"
        metadata = data / "vault/meta.v1.json"
        # A scenario may deliberately use a symlink to exercise rejection.
        try:
            if any(p.is_symlink() or p.is_junction() for p in (data, data / "vault", metadata)):
                continue
            if not metadata.is_file():
                continue
            record = json.loads(metadata.read_bytes())
            key = record.get("session_pub_key_b64") if isinstance(record, dict) else None
            if not isinstance(key, str) or not key:
                continue
            cleaned = os.path.normpath(data)
            material = f"kinko.session.wrap.account.v1:{cleaned}:{key}".encode("utf-8")
        except (OSError, UnicodeError, ValueError):
            continue
        account = SERVICE + ":" + hashlib.sha256(material).hexdigest()
        current.add(account)
    if current - previous:
        ledger = path / "accounts.txt"
        with ledger.open("a", encoding="ascii") as file:
            for account in sorted(current - previous):
                file.write(account + "\n")
            file.flush()
            os.fsync(file.fileno())


def _delete_account(account: str) -> None:
    if sys.platform == "darwin":
        env = {"HOME": str(REAL_HOME), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"}
        result = subprocess.run(
            ["/usr/bin/security", "delete-generic-password", "-s", SERVICE, "-a", account],
            env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=30,
        )
        if result.returncode and b"could not be found" not in result.stderr:
            raise RuntimeError(f"could not delete temporary keychain account {account}")
    elif sys.platform.startswith("linux"):
        # The harness supplies a private Secret Service. Avoid falling back to the login bus.
        bus = os.environ.get("DBUS_SESSION_BUS_ADDRESS")
        if not bus:
            return
        tool = shutil.which("secret-tool", path="/usr/bin:/bin")
        if not tool:
            raise RuntimeError("secret-tool is required for private Secret Service cleanup")
        result = subprocess.run([tool, "clear", "service", SERVICE, "username", account],
                                env={"HOME": str(REAL_HOME), "DBUS_SESSION_BUS_ADDRESS": bus,
                                     "PATH": "/usr/bin:/bin", "LC_ALL": "C"},
                                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE, timeout=30)
        if result.returncode not in (0, 1) or result.stderr:
            raise RuntimeError(f"could not delete temporary Secret Service account {account}")
    elif os.name == "nt":
        import ctypes
        from ctypes import wintypes

        delete = ctypes.WinDLL("Advapi32", use_last_error=True).CredDeleteW
        delete.argtypes = (wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD)
        delete.restype = wintypes.BOOL
        if not delete(f"{SERVICE}:{account}", 1, 0) and ctypes.get_last_error() != 1168:
            raise ctypes.WinError(ctypes.get_last_error())


def recover(path: Path) -> None:
    path = _isolated(Path(path))
    if not path.is_dir() or not _safe_path(path, path / "accounts.txt").is_file():
        raise ValueError("expected an oracle root with its keychain account ledger")
    for account in sorted(_accounts(path)):
        _delete_account(account)


def _remove_tree(path: Path) -> None:
    try:
        shutil.rmtree(path)
        return
    except PermissionError:
        # Scenarios can leave inaccessible directories or Windows read-only files.
        pass

    def restore_access(directory: Path) -> None:
        directory.chmod(stat.S_IRWXU)
        for child in directory.iterdir():
            if child.is_symlink() or child.is_junction():
                continue
            info = child.lstat()
            if stat.S_ISDIR(info.st_mode):
                restore_access(child)
            elif os.name == "nt" and stat.S_ISREG(info.st_mode) and info.st_nlink == 1:
                child.chmod(info.st_mode | stat.S_IWRITE)

    restore_access(path)
    shutil.rmtree(path)


def _terminated(signum, _frame):
    raise SystemExit(128 + signum)


class Root:
    path: Path

    def __init__(self, path: Path | None = None):
        if path is None:
            self.path = Path(tempfile.mkdtemp(prefix="kinko-oracle-")).resolve()
        else:
            requested = Path(path)
            if requested.exists() or requested.is_symlink():
                raise FileExistsError(requested)
            isolated = _isolated(requested)
            isolated.mkdir(mode=0o700)
            self.path = isolated
        self._closed = False
        self._signal = None
        try:
            (self.path / "accounts.txt").touch(mode=0o600, exist_ok=False)
            for name in ("work", "tmp"):
                (self.path / name).mkdir(mode=0o700)
        except BaseException:
            shutil.rmtree(self.path)
            raise

    def __enter__(self):
        if threading.current_thread() is threading.main_thread():
            self._signal = signal.signal(signal.SIGTERM, _terminated)
        return self

    def __exit__(self, *_):
        try:
            self.close()
        finally:
            if self._signal is not None:
                signal.signal(signal.SIGTERM, self._signal)
                self._signal = None

    def run(self, program: Path, args: list[str], *, at: str = "", stdin: bytes = b"",
            env: dict[str, str] | None = None, timeout: float = DEFAULT_TIMEOUT) -> Result:
        if self._closed:
            raise ValueError("oracle root is closed")
        binary = _program(program)
        _safe_args(args)
        parent = self.path
        if at:
            if at in (".", "..") or any(char in at for char in ("/", "\\", "\0")):
                raise ValueError("invalid alternate data directory name")
            if os.name == "nt":
                import ntpath

                if ntpath.isreserved(at) or Path(at).drive:
                    raise ValueError("invalid Windows data directory name")
            alternate = _safe_path(self.path, self.path / "at")
            alternate.mkdir(mode=0o700, exist_ok=True)
            parent = _safe_path(self.path, alternate / at)
            parent.mkdir(mode=0o700, exist_ok=True)
        data = _safe_path(self.path, parent / "data")
        config = _safe_path(self.path, parent / "bootstrap.toml")
        tmp = _safe_path(self.path, self.path / "tmp")
        work = _safe_path(self.path, self.path / "work")
        child_env = _child_env(tmp, data, config, env or {})
        command = [str(binary), "--kinko-dir", str(data), "--config", str(config), *args]
        with (tempfile.TemporaryFile(dir=tmp) as supplied,
              tempfile.TemporaryFile(dir=tmp) as stdout,
              tempfile.TemporaryFile(dir=tmp) as stderr):
            supplied.write(stdin)
            supplied.seek(0)
            started = datetime.now(timezone.utc)
            initial = time.monotonic()
            try:
                with subprocess.Popen(command, cwd=work, env=child_env, stdout=stdout, stderr=stderr,
                                      stdin=supplied if stdin else subprocess.DEVNULL) as child:
                    try:
                        peak = _reap(child, initial + timeout)
                    except subprocess.TimeoutExpired as exc:
                        raise subprocess.TimeoutExpired(str(binary), timeout) from exc
                    ended = datetime.now(timezone.utc)
                    seconds = time.monotonic() - initial
            finally:
                _record_accounts(self.path)
            stdout.seek(0)
            stderr.seek(0)
            return Result(child.returncode, stdout.read(), stderr.read(), started, ended, seconds, peak)

    def close(self, keep: Path | None = None) -> None:
        if self._closed:
            return
        try:
            _record_accounts(self.path)
        finally:
            recover(self.path)
        if keep is None:
            _remove_tree(self.path)
        else:
            if Path(keep).exists() or Path(keep).is_symlink():
                raise FileExistsError(keep)
            self.path.rename(keep)
        self._closed = True
