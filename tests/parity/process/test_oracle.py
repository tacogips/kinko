"""Compare subprocess behavior with the immutable Go oracle.

The Go doctor uses a password and a local fake BWS executable. Initialization
disables keychain preflight, and no command creates or loads a session.
Run from the checkout with python -B tests/parity/process/test_oracle.py.
"""

import json
import os
from pathlib import Path
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))

from oracle import ORACLE, Root, build, omitted_live, vector_mode


VECTORS = Path(__file__).resolve().parents[2] / "vectors/process/oracle.json"
PASSWORD = b"kinko-process-fixture-password\n"


def write_fake(path, contents, mode):
    path.write_bytes(contents)
    path.chmod(mode)


def main():
    if os.name != "posix":
        raise SystemExit("The Go comparison uses POSIX executable fixtures")
    probe = os.environ.get("KINKO_TEST_PROCESS_PROBE") or build("process_probe")
    vectors = vector_mode()
    cases = json.loads(VECTORS.read_text())["cases"]
    with Root() as root:
        args = ["--keychain-preflight=off"]
        if not vectors:
            init = root.run(ORACLE, [*args, "init"], stdin=PASSWORD * 2)
            assert init.code == 0, f"oracle initialization exited {init.code}: {init.stderr!r}"
        config = root.path / "bws-config"
        write_fake(config, b"", 0o600)
        target = root.path / "bws-fixture"
        base = {"PATH": "/usr/bin:/bin", "LC_ALL": "C"}
        oracle_env = {"KINKO_BWS_CONFIG_FILE": str(config), "KINKO_BWS_BIN": str(target)}
        doctor = [*args, "doctor", "--provider=bws", "--json"]
        for case in cases:
            label = case["name"]
            kind = case["kind"]
            env = oracle_env.copy()
            candidate = target
            if kind == "directory":
                candidate.mkdir()
            elif kind == "relative":
                candidate = root.path / "work" / target.name
                env["KINKO_BWS_BIN"] = candidate.name
                env["PATH"] = "/usr/bin:"
                write_fake(candidate, case["contents"].encode(), case["mode"])
            elif kind == "file":
                write_fake(candidate, case["contents"].encode(), case["mode"])
            go = None if vectors else root.run(ORACLE, doctor, stdin=PASSWORD, env=env)
            odin = subprocess.run([probe, "version", env["KINKO_BWS_BIN"]], capture_output=True,
                                  env=base | {"PATH": env.get("PATH", base["PATH"])},
                                  cwd=root.path / "work", timeout=10)
            diagnostic = case.get("diagnostic", "").encode()
            if diagnostic:
                if go is not None:
                    assert go.code == 16 and diagnostic in go.stderr, (label, go.code, go.stderr)
                assert odin.returncode != 0 and diagnostic in odin.stderr, (label, odin.returncode, odin.stderr)
            else:
                version = case["version"]
                if go is not None:
                    assert go.code == 0, (label, go.code, go.stderr)
                    reported = next(check["detail"] for check in json.loads(go.stdout)["checks"]
                                    if check["name"] == "binary-version")
                    assert reported == version
                assert odin.returncode == 0, (label, odin.returncode, odin.stderr)
                assert odin.stdout.strip() == f"bws {version}".encode()
            if candidate.is_dir():
                candidate.rmdir()
            elif candidate.exists():
                candidate.unlink()
            print(f"{'Vector' if vectors else 'Oracle'} matched {label}")
    if vectors:
        omitted_live(len(cases), "process diagnostic comparisons")


if __name__ == "__main__":
    main()
