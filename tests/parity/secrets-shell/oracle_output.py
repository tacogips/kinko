"""Check the Go reference streams without logging fixture values."""
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
import differential as harness
import oracle


def approved_stdout(args):
    return (args[0] == "export"
            or args[:2] in (["direnv", "export"], ["hook", "enter"])
            or (args[0] == "get" and "--reveal" in args))


def verify_streams(case, args, code, stdout, stderr):
    password, *values = (harness.as_bytes(value) for value in case["secrets"])
    for secret in (password, *values):
        harness.require(secret not in stderr, f"{case['name']}: fixture value in stderr")
        if secret == password or not approved_stdout(args) or code != 0:
            harness.require(secret not in stdout, f"{case['name']}: fixture value in stdout")


def verify(case, reference, vectors):
    seen = set()
    for step, snapshot in zip(case["steps"], reference, strict=True):
        args = step.get("args")
        if args is None:
            continue
        verify_streams(case, args, snapshot.exit, snapshot.stdout, snapshot.stderr)
        for i, vector in enumerate(vectors):
            if args == vector["args"]:
                for stream in ("stdout", "stderr"):
                    harness.require(getattr(snapshot, stream) == harness.as_bytes(vector[stream]),
                                    f"{case['name']}: reference {stream} mismatch for vector {i + 1}")
                seen.add(i)
    harness.require(len(seen) == len(vectors), f"{case['name']}: unmatched command vector")
    return len(seen)


def main():
    cases = ROOT / "tests/scenarios/secrets-shell"
    vectors = harness.load_json(ROOT / "tests/vectors/secrets-shell/oracle.json")["commands"]
    programs = harness.Programs()
    audited = commands = matched = 0
    with harness.isolated_bus():
        for path in sorted(cases.glob("*.json")):
            case = harness.load_json(path)
            harness.validate_scenario(case)
            reason = harness.skip_reason(case)
            if reason:
                print(f"SKIP {case['name']}: {reason}")
                continue
            selected = vectors.get(case["name"], [])
            command_count = sum("args" in step for step in case["steps"])
            if oracle.vector_mode():
                for vector in selected:
                    steps = [step for step in case["steps"] if step.get("args") == vector["args"]]
                    harness.require(bool(steps), f"{case['name']}: unmatched command vector")
                    for step in steps:
                        verify_streams(case, vector["args"], step["exit"],
                                       harness.as_bytes(vector["stdout"]), harness.as_bytes(vector["stderr"]))
                matched += len(selected)
                oracle.omitted_live(command_count, f"command output audits for {case['name']}")
            else:
                reference, _ = harness.run_scenario(case, programs, reference_only=True)
                matched += verify(case, reference, selected)
            commands += command_count
            audited += 1
    if oracle.vector_mode():
        print(f"Checked the disclosure rules for {matched} recorded Go output vectors.")
    else:
        print(f"Audited stdout and stderr for {commands} commands across {audited} scenarios. Matched {matched} Go output vectors.")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, harness.Invalid) as exc:
        print(exc, file=sys.stderr)
        sys.exit(1)
