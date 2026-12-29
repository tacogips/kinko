"""Exchange archives with Go and compare malformed archive diagnostics."""
import base64
import hashlib
import json
import os
from pathlib import Path
import random
import shutil
import struct
import subprocess
import sys
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from oracle import ORACLE, Root, build, omitted_live, vector_mode

PASSWORD = b"archive-fixture-pw"
PASSWORD_LINE = PASSWORD + b"\n"
VAULT_FILES = (".kinko-vault-marker", "config.v1.bin", "meta.v1.json", "vault.v1.bin")
NO_KEYCHAIN = {"KINKO_KEYCHAIN_PREFLIGHT": "off"}
VECTORS = Path(__file__).resolve().parents[2] / "vectors/archive"


def checked(result, expected=0):
    assert result.code == expected, (result.code, expected, result.stderr)
    return result


def backup(root, program, folder):
    output = root.path / folder
    result = checked(root.run(program, ["backup", "--current-stdin", str(output)],
                              stdin=PASSWORD_LINE, env=NO_KEYCHAIN))
    archives = list(output.glob("kinko-backup-*.zip"))
    assert len(archives) == 1 and os.fsencode(archives[0].name) in result.stdout
    assert not result.stderr, result.stderr
    return archives[0]


def archive_entries(path):
    with zipfile.ZipFile(path) as opened:
        result = []
        for info in opened.infolist():
            value = opened.read(info, pwd=PASSWORD)
            if info.filename == "kinko-backup/manifest.json":
                # The creation timestamp is the only nondeterministic JSON field.
                lines = value.splitlines(keepends=True)
                assert lines[2].startswith(b'  "created_at_utc": "')
                lines[2] = b'  "created_at_utc": "<time>",\n'
                value = b"".join(lines)
            header = (info.filename, info.flag_bits, info.compress_type, info.create_version,
                      info.extract_version, info.internal_attr, info.external_attr,
                      info.file_size, info.compress_size)
            assert info.flag_bits == 1 and info.compress_type == zipfile.ZIP_STORED
            assert info.compress_size == info.file_size + 12
            result.append((header, value))
    return result


def exchange(root, odin):
    checked(root.run(ORACLE, ["init"], stdin=PASSWORD_LINE * 2, env=NO_KEYCHAIN))
    go_zip = backup(root, ORACLE, "go")
    odin_zip = backup(root, odin, "odin")
    assert archive_entries(go_zip) == archive_entries(odin_zip)
    if unzip := shutil.which("unzip"):
        subprocess.run([unzip, "-tq", "-P", PASSWORD.decode(), str(odin_zip)], check=True)
    for reader, path, target in ((odin, go_zip, "go-to-odin"), (ORACLE, odin_zip, "odin-to-go")):
        checked(root.run(reader, ["restore", "--current-stdin", "--include-bootstrap", str(path)],
                         at=target, stdin=PASSWORD_LINE, env=NO_KEYCHAIN))
        original = root.path / "data" / "vault"
        copy = root.path / "at" / target
        for name in VAULT_FILES:
            assert (original / name).read_bytes() == (copy / "data" / "vault" / name).read_bytes()
        assert (copy / "bootstrap.toml").read_bytes() == (root.path / "bootstrap.toml").read_bytes()
        assert not (copy / "data" / "lock" / "session.token").exists()
    print("Odin and Go exchanged locked-vault backups in both directions")


def mutations(base):
    for length in range(len(base)):
        yield base[:length]
    for offset in range(len(base)):
        for mask in (1, 8, 128, 255):
            modified = bytearray(base)
            modified[offset] ^= mask
            yield bytes(modified)
    rng = random.Random(7)
    for _ in range(1024):
        modified = bytearray(base)
        for _ in range(rng.randrange(2, 8)):
            modified[rng.randrange(len(base))] ^= rng.randrange(1, 256)
        yield bytes(modified)


def frames(raw):
    cursor = 0
    while cursor != len(raw):
        code, size = struct.unpack_from("<II", raw, cursor)
        cursor += 8
        assert cursor + size <= len(raw), "truncated result"
        yield code, raw[cursor:cursor + size]
        cursor += size


def live_outcomes(root, sample, distinct):
    args = ["restore", "--current-stdin", str(sample)]
    expected = []
    for data in distinct:
        sample.write_bytes(data)
        result = root.run(ORACLE, args, env=NO_KEYCHAIN, stdin=PASSWORD_LINE, timeout=10)
        assert result.code in (10, 11) and not result.stdout, (result.code, result.stderr)
        expected.append((result.code, result.stderr.removesuffix(b"\n")))
    assert not (root.path / "data" / "vault" / ".kinko-vault-marker").exists()
    return expected


def outcome_digest(results):
    digest = hashlib.sha256()
    for code, diagnostic in results:
        digest.update(struct.pack("<II", code, len(diagnostic)))
        digest.update(diagnostic)
    return digest.hexdigest()


def compare_corpus(root, odin):
    sample = root.path / "sample.zip"
    vectors = vector_mode()
    if vectors:
        vector = json.loads((VECTORS / "go-corpus.json").read_bytes())
        base = base64.b64decode(vector["base"], validate=True)
    else:
        checked(root.run(odin, ["make-corpus-base", str(sample)], env=NO_KEYCHAIN))
        base = sample.read_bytes()
    distinct = list(dict.fromkeys(mutations(base)))
    expected = None if vectors else live_outcomes(root, sample, distinct)
    # Repeat the complete corpus in a fixed shuffled order to cover parser
    # instance lifetimes. Each distinct input is evaluated once by the oracle.
    order = list(range(len(distinct)))
    rng = random.Random(7)
    rng.shuffle(order)
    order = (order * (60000 // len(order) + 1))[:60000]
    corpus = root.path / "corpus"
    with corpus.open("wb") as output:
        for i in order:
            output.write(struct.pack("<I", len(distinct[i])))
            output.write(distinct[i])
    result = checked(root.run(odin, ["check-corpus", str(corpus)], env=NO_KEYCHAIN, timeout=90))
    outcomes = {}
    for i, actual in zip(order, frames(result.stdout), strict=True):
        if expected is not None:
            assert actual == expected[i], (i, actual, expected[i])
        else:
            assert actual == outcomes.setdefault(i, actual), (i, "inconsistent read")
    if vectors:
        assert len(outcomes) == vector["distinct"]
        assert outcome_digest(outcomes[i] for i in range(len(distinct))) == vector["sha256"]
        omitted_live(len(distinct), "malformed archive comparisons")
    print("[effective]", json.dumps(dict(reads=len(order), distinct=len(distinct))))
    print(f"Matched {len(order)} reads against {len(distinct)} distinct Go oracle outcomes"
          + (" in the checked-in vector" if vectors else ""))


def exchange_with_vector(root, odin):
    go_zip = root.path / "go-fixture.zip"
    go_zip.write_bytes(base64.b64decode((VECTORS / "go-backup.b64").read_bytes().strip(), validate=True))
    checked(root.run(odin, ["restore", "--current-stdin", "--include-bootstrap", str(go_zip)],
                     stdin=PASSWORD_LINE, env=NO_KEYCHAIN))
    assert not (root.path / "data" / "lock" / "session.token").exists()
    odin_zip = backup(root, odin, "rebuilt")
    assert archive_entries(go_zip) == archive_entries(odin_zip)
    if unzip := shutil.which("unzip"):
        subprocess.run([unzip, "-tq", "-P", PASSWORD.decode(), str(odin_zip)], check=True)
    omitted_live(2, "locked-vault archive interchange directions")


def main():
    configured = os.environ.get("KINKO_TEST_ARCHIVE_PEER")
    odin = Path(configured) if configured else build("archive_peer")
    with Root() as root:
        if vector_mode():
            exchange_with_vector(root, odin)
        else:
            exchange(root, odin)
    with Root() as root:
        compare_corpus(root, odin)


if __name__ == "__main__":
    main()
