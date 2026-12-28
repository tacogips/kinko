"""Python port of tests/stage2_itf.sh: ITF decoder unit tests, real Quint traces, fail-closed fixtures."""

from __future__ import annotations

from pathlib import Path

from _port_base_common import Harness, TestFailure, eprint, main, read_text, sed_first

REJECTS = [
    ("tests/itf/bad_dup_key.json", "Duplicate_Key"),
    ("tests/itf/bad_bigint_leading_zero.json", "Bad_Big_Int"),
    ("tests/itf/bad_dup_set.json", "Duplicate_Element"),
    ("tests/itf/bad_dup_map_key.json", "Duplicate_Key"),
    ("tests/itf/bad_sentinel_sibling.json", "Bad_Sentinel"),
    ("tests/itf/bad_float.json", "Bad_Number"),
    ("tests/itf/bad_trailing.json", "Trailing_Data"),
]


def run() -> None:
    with Harness("stage2") as h:
        h.run([
            "odin", "test", "quint-odin", "-vet", "-o:none",
            "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{h.path('itf_test')}",
        ])

        check = h.path("itf_check")
        h.run(["odin", "build", "tests/itf", "-o:none", f"-out:{check}"])
        h.run(
            [
                "quint", "run", "specs/itf_showcase.qnt", "--backend", "rust",
                "--init", "init", "--step", "step_", "--invariant", "bounded",
                "--max-samples", "8", "--n-traces", "8", "--max-steps", "5", "--seed", "11",
                "--out-itf", f"{h.dir}/{{seq}}.itf.json", "--verbosity", "1",
            ]
        )  # fmt: skip
        files = h.traces("*.itf.json", 8)
        h.run([check, *files])

        # Every malformed fixture must be rejected with the specific error kind.
        for fixture, pattern in REJECTS:
            if h.run_to_log([check, fixture]) == 0:
                eprint(f"Unexpected success: {fixture}")
                raise TestFailure("malformed fixture accepted")
            h.require_log(pattern)

        # A real trace with one value corrupted must fail the value checks.
        original = read_text(files[0])
        tampered = sed_first(original, '"step":{"#bigint":"1"}', '"step":{"#bigint":"9"}')
        if tampered == original:
            tampered = sed_first(original, '"step":{"#bigint":"0"}', '"step":{"#bigint":"9"}')
        tampered_path = h.path("tampered.itf.json")
        Path(tampered_path).write_text(tampered, encoding="utf-8")
        if h.run_to_log([check, tampered_path]) == 0:
            raise TestFailure("Tampered trace was accepted")
        if not h.log_matches("FAIL"):
            raise TestFailure("tampered trace failed without a FAIL diagnostic")


if __name__ == "__main__":
    main(run, "stage2_itf")
