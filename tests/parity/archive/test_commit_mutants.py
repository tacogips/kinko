"""Require the real-file sweep to reject marker-order and directory-sync regressions."""
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "scripts"))
from package_checks import change, private_tree

MARKER = (
    '\tmarker_outcome, marker_err := storage.commit_file(sys, staged[marker], final[marker], a)\n'
    '\treplaced[marker] = marker_outcome != .Not_Replaced\n'
    '\tif marker_err.kind != .None do return wrap_path(a, marker_err, fault.EXIT_IO, "commit restore file ", files[marker])\n'
)
DATA = "\tdata_outcomes: [marker]storage.Replace_Outcome"
MUTANTS = (
    ("a visible marker requires every restored file", (
        {"find": MARKER, "replace": ""},
        {"find": DATA, "replace": MARKER + DATA},
    ), "src/archive/restore.odin"),
    ("rollback must remove the marker first", ({
        "find": "for i := len(final^) - 1; i >= 0; i -= 1 {",
        "replace": "for i := 0; i < len(final^); i += 1 {",
    },), "src/archive/restore.odin"),
    ("the data files must be synced before the marker is renamed", ({
        "find": "phase = .Open_Dir, outcome = .Replaced_Unsynced",
        "replace": "phase = .Done, outcome = .Replaced_Unsynced",
    },), "src/storage/replace.odin"),
    ("a failure before the marker must stop the commit", ({
        "find": "if op.err.kind != .None do return op.err\n\tfor &outcome",
        "replace": "fault.destroy(&op.err)\n\tfor &outcome",
    },), "src/storage/replace.odin"),
)


def main():
    for diagnostic, edits, source in MUTANTS:
        with private_tree(ROOT) as private:
            for edit in edits:
                change(private, [private / source], edit)
            # Odin resolves imports relative to the source path. Copy this
            # test package into the mutant checkout instead of using its link.
            case = private / "tests/parity"
            case.unlink()
            case.mkdir()
            shutil.copytree(ROOT / "tests/parity/archive", case / "archive")
            binary = private / "mutant"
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
    print("Restore fault sweep rejected all commit mutants")


if __name__ == "__main__":
    main()
