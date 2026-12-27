"""Shared helpers for the Python ports of negative.sh and stage2..stage5.

Python 3.13 stdlib only. Every command is a subprocess argv list; nothing here
uses a shell. Run from the repository root:

    mise exec -- python tests/<name>.py
"""

from __future__ import annotations

import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
os.chdir(ROOT)

# Skips the exhaustive model checkers (TLC, Apalache) so the rest of a stage can run
# in environments where they are unavailable. Unset (the default) runs everything.
SKIP_MODEL_CHECK = os.environ.get("RAVEN_PY_SKIP_MODEL_CHECK") == "1"


CMD_TIMEOUT = int(os.environ.get("RAVEN_PY_CMD_TIMEOUT", "900"))


class TestFailure(Exception):
    def __init__(self, message: str, code: int = 1) -> None:
        super().__init__(message)
        self.code = code


def eprint(*args: object) -> None:
    print(*args, file=sys.stderr, flush=True)


def base_env(extra: dict[str, str] | None = None) -> dict[str, str]:
    env = dict(os.environ)
    env["PATH"] = str(ROOT / "bin") + os.pathsep + env.get("PATH", "")
    if extra:
        env.update(extra)
    return env


def raven(name: str) -> str:
    """Absolute path of a native CLI (bin/raven-lean, bin/raven-quint, bin/raven-ir)."""
    return str(ROOT / "bin" / name)


def read_text(path: str | Path) -> str:
    return Path(path).read_text(encoding="utf-8", errors="replace")


def sed_first(text: str, old: str, new: str) -> str:
    """sed 's/old/new/' semantics: first literal occurrence on each line."""
    return "".join(line.replace(old, new, 1) for line in text.splitlines(keepends=True))


def sed_first_re(text: str, pattern: str, new: str) -> str:
    rx = re.compile(pattern)
    return "".join(rx.sub(new, line, count=1) for line in text.splitlines(keepends=True))


def load_states(path: str | Path) -> list:
    return json.loads(Path(path).read_text(encoding="utf-8"))["states"]


class Harness:
    """Per-run scratch directory under .raven plus the expect_failure family."""

    def __init__(self, prefix: str, dotless: bool = False) -> None:
        Path(".raven").mkdir(exist_ok=True)
        name = prefix + ("_" if dotless else ".")
        made = tempfile.mkdtemp(prefix=name, dir=".raven")
        # relative, like `mktemp -d .raven/stageN.XXXXXX` (the CLI rejects absolute module paths)
        self.dir = os.path.relpath(made, ROOT)
        self.log = f"{self.dir}/log"
        self._cleanups: list = []

    # -- lifecycle ---------------------------------------------------------
    def on_exit(self, fn) -> None:
        self._cleanups.append(fn)

    def close(self) -> None:
        for fn in reversed(self._cleanups):
            try:
                fn()
            except OSError as exc:  # restoring must never mask the real failure
                eprint(f"cleanup failed: {exc}")
        shutil.rmtree(self.dir, ignore_errors=True)

    def __enter__(self) -> "Harness":
        return self

    def __exit__(self, *exc: object) -> None:
        self.close()

    def path(self, name: str) -> str:
        return f"{self.dir}/{name}"

    # -- running commands --------------------------------------------------
    def _execute(self, argv: list[str], env, stdout, stderr=None) -> int:
        # Quint launches a JVM. Kill the whole private group before reaping its
        # leader so a timeout cannot leave Apalache running or its port bound.
        grouped = os.name == "posix"
        with subprocess.Popen(
            argv, env=base_env(env), stdout=stdout, stderr=stderr, start_new_session=grouped
        ) as proc:
            try:
                return proc.wait(timeout=CMD_TIMEOUT)
            except (subprocess.TimeoutExpired, KeyboardInterrupt) as exc:
                if grouped:
                    try:
                        os.killpg(proc.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                else:
                    proc.kill()
                if isinstance(exc, KeyboardInterrupt):
                    raise
                raise TestFailure(f"command timed out after {CMD_TIMEOUT}s: {' '.join(argv)}") from None

    def run(self, argv: list[str], env: dict[str, str] | None = None, stdout=None) -> None:
        """Run, inheriting output; a non-zero exit fails the test (set -e)."""
        code = self._execute(argv, env, stdout)
        if code:
            raise TestFailure(f"command failed ({code}): {' '.join(argv)}", code)

    def run_to_log(self, argv: list[str], env: dict[str, str] | None = None, log: str | None = None) -> int:
        with open(log or self.log, "wb") as fh:
            return self._execute(argv, env, fh, subprocess.STDOUT)

    def succeeds_quietly(self, argv: list[str]) -> bool:
        return (
            subprocess.run(argv, env=base_env(), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0
        )

    def log_text(self) -> str:
        return read_text(self.log)

    def expect_failure(self, pattern: str, argv: list[str], env: dict[str, str] | None = None) -> None:
        code = self.run_to_log(argv, env)
        if code == 0:
            eprint(f"Unexpected success: {' '.join(argv)}")
            eprint(self.log_text())
            raise TestFailure("unexpected success")
        if not re.search(pattern, self.log_text(), re.MULTILINE):
            eprint(f"pattern '{pattern}' not found for: {' '.join(argv)}")
            eprint(self.log_text())
            raise TestFailure("pattern not found")

    def log_matches(self, pattern: str) -> bool:
        return re.search(pattern, self.log_text(), re.MULTILINE) is not None

    def require_log(self, pattern: str) -> None:
        if not self.log_matches(pattern):
            eprint(self.log_text())
            raise TestFailure(f"pattern '{pattern}' not found in log")

    def log_lacks(self, pattern: str) -> None:
        if self.log_matches(pattern):
            eprint(f"unexpected '{pattern}' in:")
            eprint(self.log_text())
            raise TestFailure("unexpected pattern in log")

    def first_failing(self, runner: str, traces: list[str]) -> str | None:
        for trace in traces:
            if not self.succeeds_quietly([runner, trace]):
                return trace
        return None

    def traces(self, glob: str, expected: int, what: str = "Incomplete trace set") -> list[str]:
        files = sorted(str(p) for p in Path(self.dir).glob(glob))
        if len(files) != expected:
            raise TestFailure(what)
        return files


def main(fn, name: str) -> None:
    try:
        fn()
    except TestFailure as exc:
        eprint(f"{name}: FAILED: {exc}")
        sys.exit(exc.code)
    print(f"{name}: ok", flush=True)
