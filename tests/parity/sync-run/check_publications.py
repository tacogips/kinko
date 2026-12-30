"""Count successful config publications in the store benchmark fixtures."""

from argparse import ArgumentParser
import os
from pathlib import Path
import re
import signal
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "scripts"), str(ROOT / "tests")]
import bench
import differential as harness
import oracle
from package_checks import CheckError, build_program, change, private_tree


UNCHANGED = ("push-unchanged", "pull-unchanged", "status-online")
SHARED = tuple(tuple(f"sync-{kind}-{size}" for kind in UNCHANGED)
               for size in (10, 1000, 10000))
# Go source-derived counts: executeSyncPlanV2 saves before the first
# remote mutation, after each mutation and at completion.
# persistFullSyncState then saves once more for push and pull.
COUNTS = {
    **{f"sync-{kind}-{size}": (count, count)
       for size in (10, 1000, 10000) for kind, count in zip(UNCHANGED, (1, 1, 0))},
    "sync-pull-new-10": (1, 1),
    "sync-pull-new-1000": (1, 1),
    "sync-push-new-10": (12, 13),
    "sync-push-new-100": (102, 103),
}
LARGE = SHARED[-1]
REFUSED = "sync-push-unchanged-10"
PACKAGE = "tests/fixture/counted_kinko"
MUTANTS = (
    {
        "file": "src/sync/run/executor.odin",
        "find": "err := write_run_state(w, x.changes[:x.at], .Complete, x.confirmed[:x.at])",
        "replace": "err := write_run_state(w, x.changes[:x.at], .Complete, x.confirmed[:x.at])\n"
                   "\t\t\tif err.kind == .None do err = write_run_state(w, x.changes[:x.at], .Complete, x.confirmed[:x.at])",
    },
    {
        "file": "src/sync/run/handlers.odin",
        "find": "if status_err.kind != .None do return status_err",
        "replace": "if status_err.kind != .None do return status_err\n"
                   "\tif err = save_entry(h, &s, s.state_key, s.stored.text, a); err.kind != .None do return err",
    },
)


def terminated(signum, _frame):
    raise SystemExit(128 + signum)


def fixture_groups(cases, group):
    harness.require(cases.keys() == COUNTS.keys(), "store benchmark and publication rows differ")
    shared_names = {name for names in SHARED for name in names}
    groups = [*SHARED, *((name,) for name in cases if name not in shared_names)]
    for names in groups:
        if (names == LARGE) != (group == "large"):
            continue
        rows = [cases[name] for name in names]
        for field in ("env", "files", "links", "secrets", "setup", "reset"):
            harness.require(all(row.get(field) == rows[0].get(field) for row in rows),
                            f"{', '.join(names)}: fixture {field} differs")
        yield rows


def publications(result, label):
    lines = result.stderr.splitlines()
    match = re.fullmatch(rb"config publications ([0-9]+)", lines[-1]) if lines else None
    harness.require(match is not None, f"{label}: missing publication count")
    return int(match[1])


def check_case(trial, reset, case, normal, mutant):
    name = case["name"]
    step = case["run"]
    timeout = case.get("timeout", oracle.DEFAULT_TIMEOUT)
    expected, source_derived = COUNTS[name]

    reset.restore()
    result = bench.execute(trial, step, normal, timeout=timeout)
    actual = publications(result, name)
    harness.require(actual == expected and actual <= source_derived,
                    f"{name}: expected {expected} publications, got {actual} (Go source-derived {source_derived})")

    reset.restore()
    result = bench.execute(trial, step, mutant, timeout=timeout)
    duplicate = publications(result, name)
    harness.require(duplicate == expected + 1,
                    f"{name}: duplicate save should fail the {expected} count with {expected + 1}, got {duplicate}")
    print(f"{name}: Odin {actual}, Go source-derived {source_derived}, duplicate save rejected ({duplicate})",
          flush=True)

    if name == REFUSED:
        reset.restore()
        refused = {**step, "env": {**step.get("env", {}), "KINKO_TEST_FAIL_RENAME": "1"}}
        result = bench.execute(trial, refused, normal, timeout=timeout, check_status=False)
        count = publications(result, name)
        harness.require(result.code > 0 and count == 0,
                        f"{name}: refused rename expected an error and 0 publications, got exit {result.code}, count {count}")
        print(f"{name}: refused rename exit {result.code}, Odin {count}", flush=True)


def run(group):
    cases = {row["name"]: row for row in bench.read_cases([ROOT / "tests/bench/sync-run.json"]) if "run" in row}
    groups = list(fixture_groups(cases, group))
    programs = {name: oracle.build(name) for name in ("counted_kinko", "fake_bws")}
    normal = programs["counted_kinko"]
    signal.signal(signal.SIGTERM, terminated)
    top = oracle.output_root()
    top.mkdir(parents=True, exist_ok=True)
    with (private_tree(ROOT) as private,
          tempfile.TemporaryDirectory(dir=top, prefix="counted-kinko-mutant-") as out):
        for mutant in MUTANTS:
            change(private, [private / mutant["file"]], mutant)
        mutant = build_program({"package": PACKAGE}, private, env=dict(os.environ, ODIN_BUILD_ROOT=out))
        for rows in groups:
            case = rows[0]
            redact = harness.Redactor(case.get("secrets", []))
            with harness.result_area("kinko-publications-") as area, oracle.Root(area / "active") as root:
                trial = harness.Trial(root, case, programs.__getitem__, redact, generate=bench.generate)
                for step in case["setup"]:
                    if not trial.setup(step):
                        bench.execute(trial, step, normal, timeout=case.get("timeout", oracle.DEFAULT_TIMEOUT))
                reset = bench.Reset(trial, case["reset"], area / "reset")
                for row in rows:
                    check_case(trial, reset, row, normal, mutant)


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("--group", choices=("small", "large"), required=True)
    options = parser.parse_args()
    try:
        run(options.group)
    except (*bench.ERRORS, CheckError) as exc:
        print(f"publication check: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
