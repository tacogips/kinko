"""Verify that only observed sync replay mismatches exit 1."""

import json
import os
from pathlib import Path
import subprocess
import tempfile


TRACE = Path("tests/regression/sync_run/local-vault-before-finish.itf.json")


def expect(binary, trace, env, code, diagnostic):
    print(f"$ {binary} {trace}", flush=True)
    result = subprocess.run([binary, trace], env=env, text=True, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, timeout=60)
    print(result.stdout, end="", flush=True)
    print(f"exit {result.returncode}", flush=True)
    if result.returncode != code or diagnostic not in result.stdout:
        raise SystemExit(f"expected exit {code} with {diagnostic!r}")
    if code == 2 and "sync replay differs:" in result.stdout:
        raise SystemExit("infrastructure failure reported a sync mismatch")


def main():
    binary = Path(os.environ["KINKO_TEST_SYNC_RUN_REPLAY"])
    env = os.environ.copy()
    env.pop("KINKO_REPLAY_COVERAGE", None)
    doc = json.loads(TRACE.read_text(encoding="utf-8"))
    with tempfile.TemporaryDirectory(prefix="sync-run-replay-exits-", dir=".raven") as work:
        directory = Path(work).resolve()
        expect(binary, TRACE, env, 0, "Replayed 1 sync traces")
        blocked = directory / "not-a-directory"
        blocked.touch()
        expect(binary, TRACE, dict(env, TMPDIR=str(blocked), TMP=str(blocked), TEMP=str(blocked)),
               2, "could not create replay temporary directory")
        expect(binary, directory / "missing.itf.json", env, 2, "could not read trace")
        malformed = directory / "malformed.itf.json"
        malformed.write_text('{"states":', encoding="utf-8")
        expect(binary, malformed, env, 2, "could not parse trace")
        malformed.write_text('{"states": []}', encoding="utf-8")
        expect(binary, malformed, env, 2, "trace has no states")
        invalid_initial = {**doc["states"][0], "here": {"#map": []}}
        malformed.write_text(json.dumps({**doc, "states": [invalid_initial]}), encoding="utf-8")
        expect(binary, malformed, env, 2, "invalid trace state 0")
        invalid_step = {**doc["states"][-1], "last": {"op": "unknown"}}
        malformed.write_text(json.dumps({**doc, "states": [*doc["states"][:-1], invalid_step]}),
                             encoding="utf-8")
        expect(binary, malformed, env, 2, f"invalid trace state {len(doc['states']) - 1}")
        expect(binary, TRACE, dict(env, KINKO_REPLAY_COVERAGE="1"), 2,
               "sync replay coverage incomplete")
        doc["states"][-1]["copies"]["#map"][0][1]["#bigint"] = "2"
        mismatch = directory / "mismatch.itf.json"
        mismatch.write_text(json.dumps(doc), encoding="utf-8")
        expect(binary, mismatch, env, 1, "remote values/counts expected")


if __name__ == "__main__":
    main()
