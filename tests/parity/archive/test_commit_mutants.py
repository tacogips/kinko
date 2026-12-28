"""Require the real-file sweep to reject both marker-order regressions."""
import os
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "scripts"))
from package_checks import change, private_tree

MUTANTS = (
    ("a visible marker requires every restored file", {
        "find": "for name, i in VAULT_FILES {\n\t\toutcome, err := storage.commit_file",
        "replace": ("for i in ([4]int{3, 0, 1, 2}) {\n\t\tfiles := VAULT_FILES\n"
                    "\t\tname := files[i]\n\t\toutcome, err := storage.commit_file"),
    }),
    ("rollback must remove the marker first", {
        "find": "for i := len(final^) - 1; i >= 0; i -= 1 {",
        "replace": "for i := 0; i < len(final^); i += 1 {",
    }),
)


def main():
    source = Path("src/archive/restore.odin")
    for diagnostic, mutant in MUTANTS:
        with private_tree(ROOT) as private:
            change(private, [private / source], mutant)
            # Odin resolves imports relative to the source path. Copy this
            # test package into the mutant checkout instead of using its link.
            case = private / "tests/parity"
            case.unlink()
            case.mkdir()
            shutil.copytree(ROOT / "tests/parity/archive", case / "archive")
            binary = private / ("mutant.exe" if os.name == "nt" else "mutant")
            command = ["odin", "test", "tests/parity/archive", "-o:none", "-vet",
                       "-ignore-unknown-attributes", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                       "-define:ODIN_TEST_NAMES=parity_archive.restore_commit_fault_sweep",
                       f"-out:{binary}"]
            result = subprocess.run(command, cwd=private, capture_output=True, text=True, timeout=120)
            output = result.stdout + result.stderr
            failures = (line.strip().split(maxsplit=2) for line in output.splitlines())
            failed_sweep = any(fields[:2] == ["-", "parity_archive.restore_commit_fault_sweep"]
                               for fields in failures)
            if result.returncode != 1 or not failed_sweep or diagnostic not in output:
                raise AssertionError(f"commit mutant did not fail in the sweep:\n{output}")
            print(f"[violation] {diagnostic}")
    print("Restore fault sweep rejected both marker-order mutants")


if __name__ == "__main__":
    main()
