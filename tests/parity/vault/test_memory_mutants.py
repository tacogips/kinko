"""Require the vault and session memory regressions to reject six independent changes."""

from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "scripts"))
sys.path.insert(0, str(ROOT / "tests"))
from oracle import output_root
from package_checks import change, private_tree

TREE = "src/storage/tree.odin"
VERIFY = "src/session/verify.odin"
MUTANTS = (
    ("vault", "src/vault/crypto.odin", "envelope_open_peak", "envelope open exceeded peak limit",
     "parse_json(&doc, transmute([]byte)blob, a, borrow = true)",
     "parse_json(&doc, transmute([]byte)blob, a)"),
    ("vault", TREE, "envelope_read_peak", "envelope read exceeded peak limit",
     "end: Read_End\n"
     "\t\tdata, end, err = file_read_sized(sys, &file, int(info.size), allocator)\n"
     "\t\tif err.kind == .None && end != .Exact do data, err = file_read(sys, &file, allocator)",
     "data, err = read_contents(sys, &file, allocator)"),
    ("vault", TREE, "envelope_read_changed_size", "changed-size envelope read did not rewind and retry",
     "if err.kind == .None && end != .Exact do data, err = file_read(sys, &file, allocator)",
     "if err.kind == .None && end != .Exact do data = nil"),
    ("vault", TREE, "envelope_read_failed_stat", "envelope read did not fall back after failed Stat",
     "fault.destroy(&stat_err)", "if stat_err.kind != .None do return nil, merge_close(sys, &file, stat_err, allocator)\n"
     "\tfault.destroy(&stat_err)"),
    ("session", VERIFY, "verify_password_owns_scratch",
     "password verification requested a large block from context.allocator",
     "dek, virtual.arena_allocator(&scratch))", "dek, context.allocator)"),
    ("session", VERIFY, "verify_password_scratch", "password scratch returned the wrong result",
     "\tcase .Out_Of_Memory: return .Unreadable, fault.out_of_memory()\n", ""),
)


def main():
    output = output_root()
    output.mkdir(parents=True, exist_ok=True)
    for package, source, name, diagnostic, find, replace in MUTANTS:
        with private_tree(ROOT) as private, tempfile.TemporaryDirectory(
            dir=output, prefix="vault-memory-mutant-"
        ) as binary_dir:
            change(private, [private / source], {"find": find, "replace": replace})
            # Odin resolves relative imports from the test sources.
            parity = private / "tests/parity"
            parity.unlink()
            parity.mkdir()
            shutil.copytree(ROOT / "tests/parity" / package, parity / package)
            test = f"parity_{package}.{name}"
            command = ["odin", "test", f"tests/parity/{package}", "-o:none", "-vet",
                       "-ignore-unknown-attributes", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                       f"-define:ODIN_TEST_NAMES={test}", f"-out:{Path(binary_dir) / 'mutant'}"]
            result = subprocess.run(command, cwd=private, capture_output=True, text=True, timeout=120)
            log = result.stdout + result.stderr
            failures = (line.strip().split(maxsplit=2) for line in log.splitlines())
            failed_named_test = any(fields[:2] == ["-", test] for fields in failures)
            if result.returncode != 1 or not failed_named_test or diagnostic not in log:
                raise AssertionError(f"{test}: mutant did not fail with {diagnostic!r}:\n{log}")
            print(f"[violation] {test} (exit {result.returncode}): {diagnostic}")
    print("Vault and session memory tests rejected all six mutants")


if __name__ == "__main__":
    main()
