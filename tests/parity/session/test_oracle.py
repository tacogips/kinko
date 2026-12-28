"""Compare token diagnostics with kinko-go without running a real keychain command."""

import json
from pathlib import Path
import os
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from oracle import ROOT, ORACLE, REAL_HOME, build, omitted_live, vector_mode

VECTORS = ROOT / "tests/vectors/session"


def run():
    vectors = vector_mode()
    if not vectors and not ORACLE.exists():
        raise SystemExit("session oracle is unavailable")
    peer = Path(os.environ["KINKO_TEST_SESSION_PEER"]) if "KINKO_TEST_SESSION_PEER" in os.environ else build("session_peer")
    with tempfile.TemporaryDirectory(prefix="kinko-session-oracle-") as work:
        root = Path(work)
        data = root / "data"
        config = root / "bootstrap.toml"
        meta = data / "vault/meta.v1.json"
        token = data / "lock/session.token"
        meta.parent.mkdir(parents=True)
        token.parent.mkdir()
        meta_bytes = (VECTORS / "go_meta.json").read_bytes()
        meta.write_bytes(meta_bytes)
        env = {
            "HOME": str(REAL_HOME), "TMPDIR": work,
            "PATH": os.defpath, "LC_ALL": "C", "TZ": "UTC",
            "KINKO_DATA_DIR": str(data), "KINKO_CONFIG": str(config),
        }
        args = ["--kinko-dir", str(data), "--config", str(config), "--keychain-preflight=off", "doctor"]
        cases = [
            ("missing", None),
            ("unreadable", "directory"),
            ("json", b"{"),
            ("payload-base64", b'{"payload_b64":"?"}'),
            ("signature-base64", b'{"sig_b64":"?"}'),
            ("signature", b"{}"),
            ("signed-expired", (VECTORS / "bounded.token.json").read_bytes()),
        ]
        expected = json.loads((VECTORS / "go-doctor.json").read_bytes()) if vectors else None
        if vectors:
            assert list(expected) == [label for label, _ in cases]
        for label, contents in cases:
            if contents == "directory":
                token.mkdir()
            elif contents is not None:
                token.write_bytes(contents)
            go = None if vectors else subprocess.run([ORACLE, *args], cwd=root, env=env,
                                                       capture_output=True, timeout=15)
            odin = subprocess.run([peer, *args], cwd=root, env=env, capture_output=True, timeout=15)
            assert odin.returncode == 0, label
            if go is not None:
                assert go.returncode == 0, label
                stdout, stderr = go.stdout, go.stderr
            else:
                stdout, stderr = (expected[label][key].encode().replace(b"{root}", os.fsencode(root))
                                  for key in ("stdout", "stderr"))
            assert odin.stdout == stdout and odin.stderr == stderr, label
            assert meta.read_bytes() == meta_bytes, label
            if contents == "directory":
                assert token.is_dir(), label
                token.rmdir()
            elif contents is not None:
                assert token.read_bytes() == contents, label
                token.unlink()
            else:
                assert not token.exists(), label
    if vectors:
        omitted_live(len(cases), "session doctor diagnostic comparisons")
    print(f"{len(cases)} token diagnosis cases matched {'the checked-in Go vectors' if vectors else 'the Go oracle'}")


if __name__ == "__main__":
    run()
