"""Require each state-memory regression to detect its assigned source change."""

from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "scripts"))
from package_checks import change, private_tree

FORMAT = "src/bws/format/"
PARSER = "src/gostd/json_parse.odin"

MUTANTS = (
    ("sync-plan", "state_memory_lifetime", "state strings did not survive scratch release",
     ((FORMAT + "scratch.odin",
       "\tstart := uintptr(raw_data(source))",
       "\tif a.procedure != nil do return {}\n\tstart := uintptr(raw_data(source))"),)),
    ("sync-plan", "state_memory_size", "retained state exceeded the arena limit",
     ((FORMAT + "state_v2.odin", "parse_json(text, Work{a, a}, levels = 2)",
       "parse_json(text, Work{a, a})"),)),
    ("sync-plan", "state_memory_size", "retained state exceeded the arena limit",
     ((FORMAT + "state_v2.odin", "open_node(&doc, fields[key], scratch, levels = 1)",
       "open_node(&doc, fields[key], a, levels = 1)"),)),
    ("sync-plan", "state_memory_errors", "state error text or order changed",
     ((FORMAT + "checkpoint.odin",
       "\tfor node in actions.items {\n"
       "\t\tdoc: gostd.Json_Document\n"
       "\t\tif err := open_node(&doc, node, scratch, levels = 2); err.kind != .None do return {}, err\n"
       "\t\tdefer gostd.json_destroy(&doc)\n"
       "\t\tif _, err := decode_action(doc.root, a); err.kind != .None do return {}, err\n"
       "\t}\n",
       ""),)),
    ("sync-plan", "state_memory_checkpoint_order", "state error text or order changed",
     ((FORMAT + "checkpoint.odin",
       "\tfor node in confirmed.items {\n"
       "\t\tdoc: gostd.Json_Document\n"
       "\t\tif err := open_node(&doc, node, scratch, levels = 1); err.kind != .None do return {}, err\n"
       "\t\tdefer gostd.json_destroy(&doc)\n"
       "\t\tif _, err := decode_confirmed(doc.root, a); err.kind != .None do return {}, err\n"
       "\t}\n",
       ""),)),
    ("sync-plan", "state_memory_two_updates", "second update lost unknown entry members",
     ((FORMAT + "state_v2.odin", "gostd.Json_Value{kind = kind, raw = value}",
       "gostd.Json_Value{kind = .Null, raw = value}"),)),
    ("sync-plan", "state_memory_conversion_uses_scratch", "legacy conversion did not reuse the caller's scratch allocator",
     ((FORMAT + "state_v2.odin", "read_state_with_scope_hash(s, e.ctx, a, scope_hash, scratch)",
       "read_state(s, e.ctx, a)"),)),
    ("sync-plan", "state_memory_no_temporary_results", "observe freed a temporary allocation in the result allocator",
     ((FORMAT + "format.odin", "make(map[model.Digest]string, len(records), scratch)",
       "make(map[model.Digest]string, len(records), a)"),)),
    ("foundation", "json_outline_skips_child_allocations", "outline allocated skipped children",
     ((PARSER, "\t\tif ready {\n\t\t\tif p.depth <= p.levels {",
       "\t\tif ready {\n\t\t\tif p.depth <= max(int) {"),
      (PARSER, "\t}\n\tp.i += 1\n\tvalue^ = {kind = kind",
       "\t} else if kind == .Array {\n"
       "\t\t_ = resize(&p.items, frame.first)\n"
       "\t} else {\n"
       "\t\t_ = resize(&p.members, frame.first)\n"
       "\t}\n\tp.i += 1\n\tvalue^ = {kind = kind"))),
    ("sync-plan", "state_memory_boundary_sharing", "different organizations shared boundary attributes",
     ((FORMAT + "format.odin", "endpoint(b^) == url && organization(b^) == org {",
       "endpoint(b^) == url {"),)),
    ("sync-plan", "state_memory_allocation_failures", "state allocation failure was not reported",
     ((FORMAT + "scratch.odin", "if err.kind == .Out_Of_Memory do return fault.out_of_memory()",
       "if err.kind == .Out_Of_Memory do return {}"),)),
)


def main():
    for index, (suite, name, diagnostic, changes) in enumerate(MUTANTS, 1):
        with private_tree(ROOT) as private:
            for source, find, replace in changes:
                change(private, [private / source], {"find": find, "replace": replace})
            parity = private / "tests/parity"
            parity.unlink()
            parity.mkdir()
            shutil.copytree(ROOT / "tests/parity" / suite, parity / suite)
            package = f"parity_{suite.replace('-', '_')}"
            test = f"{package}.{name}"
            command = ["odin", "test", f"tests/parity/{suite}", "-o:none", "-vet",
                       "-ignore-unknown-attributes", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                       f"-define:ODIN_TEST_NAMES={test}", f"-out:{private / 'mutant'}"]
            result = subprocess.run(command, cwd=private, capture_output=True, text=True, timeout=120)
            output = result.stdout + result.stderr
            failures = (line.strip().split(maxsplit=2) for line in output.splitlines())
            failed_named_test = any(fields[:2] == ["-", test] for fields in failures)
            if result.returncode != 1 or not failed_named_test or diagnostic not in output:
                raise AssertionError(f"mutant {index} {test} (exit {result.returncode}): "
                                     f"expected {diagnostic!r}:\n{output}")
            print(f"[violation] mutant {index} {test} (exit {result.returncode}): {diagnostic}", flush=True)
    print(f"State-memory tests rejected all {len(MUTANTS)} mutants")


if __name__ == "__main__":
    main()

