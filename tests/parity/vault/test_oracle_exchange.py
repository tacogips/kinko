"""Exercise the vault API and the Go commands without a keychain session."""

import json
import os
from pathlib import Path
import socket
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from oracle import ORACLE, Root, build, omitted_live, vector_mode

PASSWORD = b"vault-parity-fixture\n"


def check(result, code, operation):
    assert result.code == code, f"{operation}: exit {result.code}, expected {code}"
    return result


def backup(root, at, name):
    target = root.path / name
    check(root.run(ORACLE, ["backup", "--current-stdin", str(target)], at=at,
                   stdin=PASSWORD), 0, "oracle backup")
    archives = list(target.glob("*.zip"))
    assert len(archives) == 1
    return archives[0]


def restore(root, archive, at, *, bootstrap=False):
    args = ["restore", "--current-stdin"]
    if bootstrap:
        args.append("--include-bootstrap")
    return check(root.run(ORACLE, [*args, str(archive)], at=at, stdin=PASSWORD),
                 0, "oracle restore")


def main():
    helper = Path(os.environ["KINKO_TEST_VAULT_PEER"]) if "KINKO_TEST_VAULT_PEER" in os.environ else build("vault_peer")
    with Root() as root:
        def odin(command, at=""):
            return check(root.run(helper, [command], at=at), 0, f"Odin {command}")

        odin("create")
        odin("legacy")
        vectors = vector_mode()
        if not vectors:
            preview = check(root.run(ORACLE, ["migration", "--json"]), 0, "oracle migration preview")
            assert json.loads(preview.stdout)["steps"][0]["pending"]
            check(root.run(ORACLE, ["migration", "--yes", "--json"], stdin=PASSWORD),
                  0, "oracle migration apply")
            odin("verify-migrated")
        odin("migrate-session")
        odin("verify" if vectors else "verify-migrated")

        path = root.path / "data" / "vault" / ".mutation.lock"
        # The runner process is live for the duration of both checks.
        path.write_text(json.dumps({"pid": os.getpid(), "hostname": socket.gethostname(),
                                   "created_at": "2026-01-01T00:00:00Z"}, indent=2) + "\n")
        try:
            odin("expect-lock")
        finally:
            path.unlink()
        check(root.run(helper, ["publish-lock-fixture"],
                       env={"KINKO_VAULT_TEST_PID": str(os.getpid())}), 0, "Odin lock fixture")
        try:
            if vectors:
                odin("expect-lock")
            else:
                check(root.run(ORACLE, ["backup", "--current-stdin", str(root.path / "busy")],
                               stdin=PASSWORD), 12, "oracle observes lock")
        finally:
            path.unlink()
        if vectors:
            omitted_live(2, "vault migration preview/apply comparisons")
            omitted_live(1, "vault active lock comparison")
            omitted_live(1, "vault wrong-password restore comparison")
            omitted_live(2, "vault archive interchange directions")
            return

        archive = backup(root, "", "odin-backup")
        rejected = []
        for password in (b"wrong-password\n", b"unrelated-password\n", b"does-not-match\n"):
            result = root.run(ORACLE, ["restore", "--current-stdin", str(archive)],
                              at="wrong-password", stdin=password)
            # Go can classify a rejected encrypted entry as a policy error.
            assert result.code in (10, 11), f"oracle accepted the wrong password or returned {result.code}"
            rejected.append(result.code)
            if result.code == 10:
                break
        assert 10 in rejected, "oracle did not report a credential rejection"
        restore(root, archive, "odin-restored", bootstrap=True)
        bootstrap = root.path / "at" / "odin-restored" / "bootstrap.toml"
        assert bootstrap.read_bytes() == (root.path / "bootstrap.toml").read_bytes()
        odin("verify-migrated", "odin-restored")

        check(root.run(ORACLE, ["--keychain-preflight", "off", "init"], at="go",
                       stdin=PASSWORD + PASSWORD), 0, "oracle initialization")
        go_archive = backup(root, "go", "go-backup")
        restore(root, go_archive, "go-restored")
        odin("empty", "go-restored")
        meta = root.path / "at" / "go-restored" / "data" / "vault" / "meta.v1.json"
        before = meta.read_bytes()
        odin("reencode", "go-restored")
        assert meta.read_bytes() == before, "Go metadata did not re-encode byte for byte"
        odin("populate", "go-restored")
        changed = backup(root, "go-restored", "odin-changed-go")
        restore(root, changed, "go-roundtrip")
        odin("verify", "go-roundtrip")
    print("Vaults exchanged with the Go oracle in both directions")


if __name__ == "__main__":
    main()
