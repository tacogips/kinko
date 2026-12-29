"""Verify that old and new commands preserve the encrypted peer state."""

import base64
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

TESTS = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(TESTS))

import oracle
from iroh_loopback import Command, ENV, check, require

PASSWORD = b"peer-state-fixture-password\n"
CHANGED = b"peer-state-changed-fixture-password\n"
PEER = "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a"
CONFIG_KEY = b"sync.iroh.v1="


def program(name):
    supplied = os.environ.get("KINKO_TEST_" + name.upper())
    if supplied:
        return Path(supplied).resolve(strict=True)
    script = oracle.ROOT / "scripts/package_checks.py"
    return Path(subprocess.check_output([sys.executable, "-B", script, "program", name],
                                        cwd=oracle.ROOT, text=True).strip())


def call(root, binary, *args, stdin=b"", env=None, code=0, text=b""):
    options = ENV | (env or {})
    if binary == oracle.ORACLE:
        result = root.run(binary, list(args), stdin=stdin, env=options)
    else:
        with Command(root, binary, list(args), stdin=stdin, env=options) as command:
            result = command.finish()
    require(PASSWORD.strip() not in result.stdout + result.stderr and
            CHANGED.strip() not in result.stdout + result.stderr, "a password appeared in output")
    return check(result, code, text)


def state(root, binary):
    result = call(root, binary, "config", "show")
    lines = [line.removeprefix(CONFIG_KEY) for line in result.stdout.splitlines()
             if line.startswith(CONFIG_KEY)]
    require(len(lines) == 1, "expected a single peer state value")
    sealed = json.loads(lines[0])
    require(isinstance(sealed, dict) and set(sealed) == {"nonce_b64", "ciphertext_b64", "aad_b64"},
            "peer state display did not contain only the sealed fields")
    require(base64.b64decode(sealed["aad_b64"], validate=True) == b"kinko.config_value.v1:sync.iroh.v1"
            and len(base64.b64decode(sealed["nonce_b64"], validate=True)) == 12
            and len(base64.b64decode(sealed["ciphertext_b64"], validate=True)) > 16,
            "peer state display did not contain the authenticated envelope")
    require(b"secret_key" not in result.stdout and b'"peers"' not in result.stdout,
            "config show exposed private peer state")
    return lines[0]


def identity(root, binary):
    result = call(root, binary, "peer", "id")
    require(re.fullmatch(rb"[a-f0-9]{64}\n", result.stdout), "invalid public peer id")
    return result.stdout


def preserved(root, odin, expected_state, expected_id):
    require(state(root, odin) == expected_state, "an operation replaced the sealed peer state")
    require(identity(root, odin) == expected_id, "an operation changed the peer identity")
    require(call(root, odin, "peer", "list").stdout == f"laptop {PEER}\n".encode(),
            "an operation changed the peer allow list")


def fake_bws(root, fake):
    path = root.path / "bin"
    path.mkdir()
    stub = path / "stub-remote"
    shutil.copy2(fake, stub)
    config = path / "config"
    config.write_text("[default]\nserver_base=https://example.invalid/\n")
    config.chmod(0o600)
    return path / "calls.log", {
        "KINKO_BWS_BIN": str(stub),
        "KINKO_BWS_CONFIG_FILE": str(config),
        "KINKO_BWS_ACCESS_TOKEN": "fixture-kinko-token",
        "KINKO_BWS_SERVER_URL": "https://example.invalid",
        "KINKO_BWS_PROJECT_ID": "fixture-project",
        "PARENT_ONLY_MARKER": "discard-me",
    }


def backup_restore(source, writer, reader, odin, expected_state, expected_id):
    backups = source.path / ("archives-odin" if writer == odin else "archives-go")
    backups.mkdir()
    call(source, writer, "backup", "--current-stdin", str(backups), stdin=CHANGED)
    archives = list(backups.glob("kinko-backup-*.zip"))
    require(len(archives) == 1, "expected one temporary backup")
    with oracle.Root() as target:
        call(target, reader, "restore", "--current-stdin", str(archives[0]), stdin=CHANGED)
        call(target, odin, "unlock", "--permanent", stdin=CHANGED)
        preserved(target, odin, expected_state, expected_id)


def main():
    vectors = oracle.vector_mode()
    if not vectors:
        try:
            with oracle.ORACLE.open("rb"):
                pass
        except OSError as problem:
            raise SystemExit(f"live Go oracle is unavailable: {problem.strerror}") from None
    odin = program("kinko")
    legacy = odin if vectors else oracle.ORACLE
    fake = program("fake_bws")

    with oracle.Root() as root:
        call(root, odin, "init", stdin=PASSWORD * 2)
        call(root, odin, "unlock", "--permanent", stdin=PASSWORD)
        call(root, odin, "config", "set", "sync.iroh.relay", "loopback")
        call(root, odin, "peer", "allow", "laptop", PEER)
        expected_id = identity(root, odin)
        expected_state = state(root, odin)
        require(state(root, legacy) == expected_state, "config show altered the sealed value")
        call(root, legacy, "config", "set", "peer-cli.fixture", "rewritten")
        preserved(root, odin, expected_state, expected_id)

        calls, env = fake_bws(root, fake)
        call(root, odin, "set", "--shared", stdin=b"PEER_CLI_FIXTURE=peer-state-fixture-value\n")
        with tempfile.TemporaryDirectory(prefix="peer-cli-provider-", dir=oracle.output_root()) as place:
            # Without the adjacent helper, a real iroh send fails at helper
            # lookup and must never execute the already configured fake BWS.
            alone = Path(shutil.copy2(odin, Path(place) / "kinko"))
            call(root, alone, "sync", "push", "--provider=iroh", "--to=laptop",
                 stdin=PASSWORD, env=env, code=16, text=b"The helper program kinko-iroh was not found.")
            require(not calls.exists(), "the one-shot provider started fake bws")
            # The same executable successfully uses BWS without any helper.
            call(root, alone, "sync", "push", "--provider=bws", "--dry-run",
                 stdin=PASSWORD, env=env, text=b"create")
            require(calls.is_file() and calls.stat().st_size > 0, "BWS did not use its fake executable")
        prior_calls = calls.stat().st_size
        vault = root.path / "data/vault"
        machine = json.loads((vault / "meta.v1.json").read_bytes())["machine_id"]
        record = {
            "id": "record-ALPHA", "organizationId": "", "projectId": "fixture-project",
            "key": f"{machine}_402883a7_ALPHA", "value": "peer-state-remote-fixture",
            "note": json.dumps({"kinko_sync_format": 1, "machine_id": machine,
                                "scope": "shared", "key": "ALPHA"}, separators=(",", ":")),
            "revisionDate": "revision-1",
        }
        (calls.parent / "remote.json").write_text(json.dumps([record]))
        config_before_sync = (vault / "config.v1.bin").read_bytes()
        call(root, legacy, "sync", "pull", "--provider=bws", "--select-key=ALPHA", stdin=PASSWORD, env=env)
        require(calls.stat().st_size > prior_calls, "the comparison did not reach fake bws")
        require((vault / "config.v1.bin").read_bytes() != config_before_sync,
                "legacy sync did not rewrite the encrypted config")
        preserved(root, odin, expected_state, expected_id)

        call(root, legacy, "password", "change", "--current-stdin", "--new-stdin",
             stdin=PASSWORD + CHANGED)
        call(root, odin, "unlock", "--permanent", stdin=CHANGED)
        preserved(root, odin, expected_state, expected_id)
        backup_restore(root, legacy, odin, odin, expected_state, expected_id)
        if not vectors:
            backup_restore(root, odin, legacy, odin, expected_state, expected_id)

    if vectors:
        oracle.omitted_live(1, "peer state display comparison")
        oracle.omitted_live(3, "peer state rewrites")
        oracle.omitted_live(2, "peer state archive interchange directions")
    print("Encrypted peer state and provider separation passed.")


if __name__ == "__main__":
    main()
