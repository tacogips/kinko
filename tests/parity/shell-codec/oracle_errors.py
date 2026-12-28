"""Verify scanner diagnostics against the isolated released Go CLI."""

import base64
from pathlib import Path
import sys

TESTS = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(TESTS))

from oracle import ORACLE, Root, omitted_live, vector_mode


def main() -> None:
    vectors = TESTS / "vectors" / "shell-codec" / "go_import.tsv"
    recorded = vector_mode()
    tested = set()
    with Root() as root:
        for row in vectors.read_text(encoding="ascii").splitlines():
            shell, allow, document, error, _, _ = row.split("\t")
            if error == "-":
                continue
            stderr = base64.b64decode(error)
            signature = shell, stderr.split(b"): ", 1)[1]
            if signature in tested:
                continue
            tested.add(signature)
            if recorded:
                continue
            result = root.run(
                ORACLE,
                ["--keychain-preflight=off", "import", shell, "--yes", f"--allow-shared={allow}"],
                stdin=b"" if document == "-" else base64.b64decode(document),
            )
            if (result.code, result.stdout, result.stderr) != (11, b"", stderr + b"\n"):
                raise SystemExit(f"Go CLI divergence for {shell} and reason {signature[1]!r}")
    if len(tested) < 15:
        raise SystemExit(f"Expected at least 15 Go diagnostics, compared {len(tested)}")
    if recorded:
        omitted_live(len(tested), "import diagnostic comparisons covered by the scanner vectors")
    else:
        print(f"Compared {len(tested)} distinct import diagnostics with Go")


if __name__ == "__main__":
    main()
