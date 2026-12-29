"""Require the sized-read regressions to reject five independent changes."""

from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "scripts"))
from package_checks import change, private_tree

TREE = "src/storage/tree.odin"
MUTANTS = (
    (TREE, "sized_read_reports_short", "sized read returned the wrong ending",
     "if n == 0 do return nil, .Short, {}", "if n == 0 do break"),
    (TREE, "sized_read_detects_growth", "sized read returned the wrong ending",
     "dst := probe[:]", "if offset == size do break\n\t\tdst := probe[:]"),
    (TREE, "sized_read_wipes_after_error", "sized read freed unwiped source bytes",
     "if size > 0 do crypto.zero_explicit(raw_data(buffer), size)\n\t\t", ""),
    ("src/archive/backup.odin", "backup_rejects_replaced_sources", "backup accepted a changed source",
     "info.kind != .Regular || info.device != expected.device || info.inode != expected.inode",
     "info.kind != .Regular"),
    ("src/storage/sys_posix.odin", "open_regular_refuses_final_symlink", "open_regular followed a symlink",
     "case .Read_Regular: flags += {.NOFOLLOW, .NONBLOCK}",
     "case .Read_Regular: flags += {.NONBLOCK}"),
)


def main():
    for source, name, diagnostic, find, replace in MUTANTS:
        with private_tree(ROOT) as private:
            change(private, [private / source], {"find": find, "replace": replace})
            # Odin resolves relative imports from the test sources.
            parity = private / "tests/parity"
            parity.unlink()
            parity.mkdir()
            shutil.copytree(ROOT / "tests/parity/archive", parity / "archive")
            test = f"parity_archive.{name}"
            command = ["odin", "test", "tests/parity/archive", "-o:none", "-vet",
                       "-ignore-unknown-attributes", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                       f"-define:ODIN_TEST_NAMES={test}", f"-out:{private / 'mutant'}"]
            result = subprocess.run(command, cwd=private, capture_output=True, text=True, timeout=120)
            output = result.stdout + result.stderr
            failures = (line.strip().split(maxsplit=2) for line in output.splitlines())
            failed_named_test = any(fields[:2] == ["-", test] for fields in failures)
            if result.returncode != 1 or not failed_named_test or diagnostic not in output:
                raise AssertionError(f"{test}: mutant did not fail with {diagnostic!r}:\n{output}")
            print(f"[violation] {test} (exit {result.returncode}): {diagnostic}")
    print("Sized-read tests rejected all five mutants")


if __name__ == "__main__":
    main()
