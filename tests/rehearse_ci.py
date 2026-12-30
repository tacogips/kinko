"""Rehearse hosted vector-mode CI with the live Go oracle denied."""

from argparse import ArgumentParser
import ast
from contextlib import redirect_stderr, redirect_stdout
import io
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
from time import monotonic
from typing import NamedTuple
import unittest
from unittest.mock import patch

import differential
import oracle


ROOT = Path(__file__).resolve().parents[1]
INVENTORY = ROOT / "tests/vectors/ci-omissions.json"
MODE = "KINKO_CI_ORACLE_MODE"
REPORT = "KINKO_CHECK_REPORT"
PRINTED = re.compile(r"CI vector mode omitted (\d+) live Go (\S.*?)\s*$")
SKIPPED = re.compile(r"""skipped (['"])CI vector mode omits (\d+) live Go (\S.*)\1\s*$""")
OMISSION = "CI vector mode omit"
TEST_OUTCOME = re.compile(r"^(test_\w+) \([^\n]+\) \.\.\. (.+)$", re.M)
TEST_FAILURE = re.compile(r"^(ERROR|FAIL): (test_\w+) \([^\n]+\)\n", re.M)
DENIED = re.compile(r"^PermissionError: \[Errno 1\] Operation not permitted: (.+)$", re.M)
ORACLE_CASES = {
    "test_reference_version": "version check",
    "test_completion_can_receive_a_config_flag_as_a_word": "completion check",
}


class Commands(NamedTuple):
    sandbox: tuple = ("/usr/bin/sandbox-exec",)
    control: tuple = (sys.executable, "-B", "tests/test_oracle.py")
    suite: tuple = ("mise", "run", "-j", "1", "test")
    package: tuple = (sys.executable, "-B", "scripts/package_checks.py", "run")
    oracle: Path = oracle.ORACLE.parent


def require(condition, message):
    if not condition:
        raise ValueError(message)


def inventory(lines):
    found = {}
    for number, line in enumerate(lines, 1):
        printed = PRINTED.search(line)
        skipped = SKIPPED.search(line)
        if printed:
            count, label = printed.groups()
        elif skipped:
            _, count, label = skipped.groups()
        elif OMISSION in line:
            raise ValueError(f"malformed omission at line {number}")
        else:
            continue
        count = int(count)
        if label in found and found[label] != count:
            raise ValueError(f"conflicting counts for {label}: {found[label]} and {count}")
        found[label] = count
    return found


def compare_inventory(found, expected, *, partial=False):
    problems = [f"unknown {label}: {found[label]}" for label in sorted(found.keys() - expected.keys())]
    problems.extend(
        f"changed {label}: {found[label]} (expected {expected[label]})"
        for label in sorted(found.keys() & expected.keys()) if found[label] != expected[label]
    )
    if not partial:
        problems.extend(f"missing {label}: {expected[label]}" for label in sorted(expected.keys() - found.keys()))
    require(not problems, "\n".join(problems))


def expected_inventory():
    text = INVENTORY.read_text(encoding="utf-8")

    def entries(pairs):
        values = dict(pairs)
        require(len(values) == len(pairs), "duplicate labels in omission inventory")
        return values

    expected = json.loads(text, object_pairs_hook=entries)
    require(type(expected) is dict and bool(expected), "expected a nonempty omission inventory object")
    require(all(label.strip() == label and label and type(count) is int and count >= 0
                for label, count in expected.items()), "invalid omission inventory row")
    return expected


def logged(out, name, argv, env):
    path = out / f"{name}.log"
    start = monotonic()
    with path.open("x", encoding="utf-8") as log:
        log.write(f"$ {shlex.join(map(str, argv))}\nload before: {os.getloadavg()}\n")
        log.flush()
        try:
            code = subprocess.run(argv, cwd=ROOT, env=env, stdin=subprocess.DEVNULL,
                                  stdout=log, stderr=subprocess.STDOUT, check=False).returncode
        except OSError as error:
            log.write(f"\nCould not start command: {error}\nload after: {os.getloadavg()}\n")
            print(f"{name}: command did not start, {path.name}")
            raise
        log.write(f"\nexit: {code}\nelapsed seconds: {monotonic() - start:.3f}\n"
                  f"load after: {os.getloadavg()}\n")
    print(f"{name}: exit {code}, {path.name}", flush=True)
    return code, path


def check_control(path, code, mode, denied_paths=()):
    output = path.read_text(encoding="utf-8", errors="replace")
    results = TEST_OUTCOME.findall(output)
    names = {name for name, _ in results}
    require(len(results) == len(names) and ORACLE_CASES.keys() <= names,
            f"{mode} control did not report all oracle tests")
    require(re.search(rf"^Ran {len(results)} tests? in ", output, re.M),
            f"{mode} control has an incomplete unittest summary")

    if mode == "denied":
        failures = list(TEST_FAILURE.finditer(output))
        require(code == 1 and re.search(r"^FAILED \(errors=2\)$", output, re.M)
                and len(failures) == len(ORACLE_CASES)
                and {match[2] for match in failures} == ORACLE_CASES.keys()
                and all(match[1] == "ERROR" for match in failures),
                "default mode must fail with exactly the two denied oracle errors")
        for index, match in enumerate(failures):
            end = failures[index + 1].start() if index + 1 < len(failures) else len(output)
            paths = DENIED.findall(output[match.end():end])
            require(len(paths) == 1, f"{match[2]} did not report one denied path")
            denied = ast.literal_eval(paths[0])
            require(isinstance(denied, str)
                    and any(Path(os.path.normpath(denied)).is_relative_to(base) for base in denied_paths),
                    f"{match[2]} was denied outside the oracle directory")
    else:
        summary = "OK (skipped=2)" if mode == "vectors" else "OK"
        require(code == 0 and summary in output.splitlines() and not TEST_FAILURE.search(output),
                f"{mode} control did not report {summary}")

    for name, result in results:
        expected = "ok"
        if name in ORACLE_CASES:
            if mode == "denied":
                expected = "ERROR"
            elif mode == "vectors":
                expected = f"skipped 'CI vector mode omits 1 live Go {ORACLE_CASES[name]}'"
        require(result == expected, f"{mode} control reported an unexpected outcome for {name}")


def check_report(path):
    reports = json.loads(path.read_text(encoding="utf-8"))
    require(type(reports) is list and bool(reports), "suite report must be a nonempty list")
    for index, report in enumerate(reports, 1):
        require(isinstance(report, dict) and type(report.get("exit")) is int
                and report["exit"] == 0 and report.get("tree_changed") is False,
                f"suite report {index} has a failed check or changed tree")


def check_rehearsal_inventory(out, logs, expected, *, partial):
    path = out / "inventory.log"
    start = monotonic()
    with path.open("x", encoding="utf-8") as log:
        log.write(f"Compare omission labels in {', '.join(item.name for item in logs)}\n"
                  f"load before: {os.getloadavg()}\n")
        code = 1
        try:
            found = {}
            for item in logs:
                try:
                    with item.open(encoding="utf-8", errors="replace") as stream:
                        for label, count in inventory(stream).items():
                            require(label not in found or found[label] == count,
                                    f"conflicting counts for {label}: {found.get(label)} and {count}")
                            found[label] = count
                except ValueError as error:
                    raise ValueError(f"{item.name}: {error}") from error
            for label, count in sorted(found.items()):
                log.write(f"{label}: {count}\n")
            compare_inventory(found, expected, partial=partial)
            code = 0
        except (OSError, ValueError) as error:
            log.write(f"{error}\n")
            raise
        finally:
            log.write(f"\nexit: {code}\nelapsed seconds: {monotonic() - start:.3f}\n"
                      f"load after: {os.getloadavg()}\n")
            print(f"inventory: exit {code}, {path.name}", flush=True)
    return found


def rehearse(out, expected, commands=Commands(), environ=None, packages=()) -> int:
    try:
        out.mkdir(mode=0o700)
        temporary = out / "tmp"
        temporary.mkdir(mode=0o700)
        env = dict(os.environ if environ is None else environ)
        for key in (MODE, REPORT, "ODIN_CHECK_RELEASE"):
            env.pop(key, None)
        env.update(dict.fromkeys(("TMPDIR", "TMP", "TEMP"), str(temporary.resolve())))

        denied_paths = tuple(sorted({commands.oracle, commands.oracle.resolve(strict=True)}))
        profile = out / "deny-oracle.sb"
        subpaths = "".join(f" (subpath {json.dumps(str(path), ensure_ascii=False)})"
                           for path in denied_paths)
        profile.write_text(f"(version 1)\n(allow default)\n(deny file*{subpaths})\n", encoding="utf-8")
        sandbox = (*commands.sandbox, "-f", str(profile))

        code, _ = logged(out, "isolation-version", (*sandbox, "/bin/cat", str(ROOT / "VERSION")), env)
        require(code == 0, "sandbox could not read VERSION")
        for name in ("kinko-go", "kinko-go.bin"):
            program = commands.oracle / name
            code, path = logged(out, f"isolation-{name}", (*sandbox, "/bin/cat", str(program)), env)
            denied = f"cat: {program}: Operation not permitted"
            require(code != 0 and denied in path.read_text(encoding="utf-8", errors="replace").splitlines(),
                    f"sandbox did not deny reading {name}")

        code, path = logged(out, "live-control", commands.control, env)
        check_control(path, code, "live")
        code, path = logged(out, "default-denied", (*sandbox, *commands.control), env)
        check_control(path, code, "denied", denied_paths)
        vector_env = {**env, MODE: "vectors"}
        code, path = logged(out, "vectors-denied", (*sandbox, *commands.control), vector_env)
        check_control(path, code, "vectors")

        logs = []
        if packages:
            print("partial rehearsal", flush=True)
            for package in packages:
                argv = (*sandbox, *commands.package, package, "--only", "scripts")
                code, path = logged(out, f"package-{package}", argv, vector_env)
                require(code == 0, f"package {package} failed")
                logs.append(path)
        else:
            report = out / "report.json"
            code, path = logged(out, "suite", (*sandbox, *commands.suite),
                                {**vector_env, REPORT: str(report.resolve())})
            require(code == 0, "suite failed")
            check_report(report)
            logs.append(path)

        found = check_rehearsal_inventory(out, logs, expected, partial=bool(packages))
        shutil.rmtree(temporary)
        print(f"Verified {len(found)} omission labels.")
        return 0
    except (OSError, ValueError, SyntaxError) as error:
        print(f"Rehearsal failed: {error}", file=sys.stderr)
        return 1


def out_path(path):
    base = (ROOT / ".raven/tmp").resolve(strict=True)
    require(not path.exists() and not path.is_symlink(), "output directory already exists")
    resolved = path.resolve()
    require(resolved != base and resolved.is_relative_to(base),
            "output directory must lie below .raven/tmp")
    return resolved


def main(argv=None):
    parser = ArgumentParser(description=__doc__)
    call = parser.add_mutually_exclusive_group(required=True)
    call.add_argument("--out", type=Path, metavar="DIR")
    call.add_argument("--log", type=Path, metavar="FILE")
    call.add_argument("--self-test", action="store_true")
    parser.add_argument("--package", nargs="+", default=[], metavar="ID")
    options = parser.parse_args(argv)
    if options.package and options.out is None:
        parser.error("--package requires --out")
    if any(not re.fullmatch(r"[a-z0-9][a-z0-9-]*", package) for package in options.package):
        parser.error("invalid package ID")
    if len(set(options.package)) != len(options.package):
        parser.error("duplicate package ID")
    if options.self_test:
        return self_test()
    try:
        expected = expected_inventory()
        if options.log is not None:
            with options.log.open(encoding="utf-8", errors="replace") as log:
                found = inventory(log)
            compare_inventory(found, expected)
            print(f"Verified {len(found)} omission labels.")
            return 0
        return rehearse(out_path(options.out), expected, packages=options.package)
    except (OSError, ValueError) as error:
        print(f"Rehearsal failed: {error}", file=sys.stderr)
        return 1


FAKE_COMMAND = r"""
import json
import os
from pathlib import Path
import re
import subprocess
import sys

mode, *args = sys.argv[1:]
variant = os.environ["FAKE_VARIANT"]
configured = Path(os.environ["FAKE_ORACLE"])
physical = configured.resolve()
targets = {str(configured), str(physical)}

if mode == "sandbox":
    flag, profile, *child = args
    subpaths = set(map(json.loads, re.findall(r'\(subpath ("(?:[^"\\]|\\.)*")\)', Path(profile).read_text())))
    if flag != "-f" or targets != subpaths or variant == "no sandbox":
        sys.exit(71)
    if child[0] == "/bin/cat":
        path = Path(child[1])
        if str(path.parent) in targets and not (variant == "readable" and path.suffix == ".bin"):
            print(f"cat: {path}: Operation not permitted")
            sys.exit(1)
        sys.stdout.buffer.write(path.read_bytes())
        sys.exit(0)
    sys.exit(subprocess.run(child, env={**os.environ, "FAKE_DENIED": "yes"}).returncode)

assert "ODIN_CHECK_RELEASE" not in os.environ
mode_env = os.environ.get("KINKO_CI_ORACLE_MODE")
report = os.environ.get("KINKO_CHECK_REPORT")
denied = os.environ.get("FAKE_DENIED") == "yes"

if mode == "control":
    assert report is None
    assert mode_env is None or (denied and mode_env == "vectors")
    names = {
        "test_reference_version": "version check",
        "test_completion_can_receive_a_config_flag_as_a_word": "completion check",
    }
    failures = denied and mode_env is None and variant != "default passes"
    for name, label in names.items():
        result = (f"skipped 'CI vector mode omits 1 live Go {label}'" if mode_env
                  else "ERROR" if failures else "ok")
        print(f"{name} (__main__.Isolation.{name}) ... {result}")
    if failures:
        path = {
            "physical": physical,
            "program": configured / "kinko-go",
            "wrong path": configured.with_name(configured.name + "-unrelated"),
        }.get(variant, configured)
        for name in names:
            print(f"ERROR: {name} (__main__.Isolation.{name})")
            print(f"PermissionError: [Errno 1] Operation not permitted: {str(path)!r}")
    print("Ran 2 tests in 0s")
    print("FAILED (errors=2)" if failures else "OK (skipped=2)" if mode_env else "OK")
    sys.exit(int(failures))

assert mode_env == "vectors" and denied
temporary = os.environ["TMPDIR"]
assert os.environ["TMP"] == os.environ["TEMP"] == temporary
assert Path(temporary).name == "tmp" and Path(temporary).is_dir()
print(f"temporary: {temporary}")
if mode == "suite":
    Path(report).write_text(json.dumps([{"exit": 0, "tree_changed": variant == "changed tree"}]))
    if variant == "suite fails":
        sys.exit(1)
else:
    assert mode == "package" and report is None and args == ["delivery", "--only", "scripts"]
print(f"CI vector mode omitted {3 if variant == 'bad count' else 2} live Go synthetic comparison")
"""


class RehearsalTests(unittest.TestCase):
    def test_inventory_forms(self):
        expected = {"example": 2, "double quote": 1, "single quote": 1}
        good = [
            "CI vector mode omitted 2 live Go example",
            "2026-12-30 00:00:01 CI vector mode omitted 2 live Go example  ",
            'example ... skipped "CI vector mode omits 1 live Go double quote" ',
            "example ... skipped 'CI vector mode omits 1 live Go single quote'",
        ]
        self.assertEqual(inventory(good), expected)
        compare_inventory(inventory(good), expected)
        compare_inventory(inventory(good[:1]), expected, partial=True)
        for lines, message in (
            (good[:-1], "missing single quote"),
            ([*good, "CI vector mode omitted 1 live Go unknown"], "unknown unknown"),
            ([good[0].replace("2 live", "3 live"), *good[2:]], "changed example"),
            ([*good, good[0].replace("2 live", "3 live")], "conflicting counts"),
            (["CI vector mode omitted all four-role comparisons for 1 scenario definitions."], "line 1"),
            (["CI vector mode omitted live Go example"], "line 1"),
            ([], "missing example"),
        ):
            with self.subTest(lines=lines), self.assertRaisesRegex(ValueError, message):
                compare_inventory(inventory(lines), expected)

    def test_source_counts(self):
        # The inventory records the hosted Darwin run even when --self-test is
        # invoked on a different platform.
        expected = expected_inventory()
        derived = {}
        names = set()
        scenarios = ROOT / "tests/scenarios"
        with patch.object(differential, "platform", return_value="darwin"):
            for path in differential.discover([scenarios], recursive=True):
                case = differential.load_json(path)
                differential.validate_scenario(case)
                name = case["name"]
                self.assertNotIn(name, names)
                names.add(name)
                if differential.skip_reason(case):
                    continue
                redact = differential.Redactor(case.get("secrets", []))
                count = sum("args" in step for step in case["steps"])
                derived[redact(f"commands for scenario {name}")] = count
                derived[redact(f"role combinations for scenario {name}")] = len(differential.ROLE_PAIRS)
                if path.parent == scenarios / "secrets-shell":
                    derived[f"command output audits for {name}"] = count
        for directory in ("cli-parser", "cli"):
            data = differential.load_json(ROOT / f"tests/vectors/{directory}/darwin-oracle.json")
            derived[f"CLI parser launches for seed {data['seed']}"] = data["compared"] + 1
        corpus = differential.load_json(ROOT / "tests/vectors/archive/go-corpus.json")
        derived["malformed archive comparisons"] = corpus["distinct"]
        recalculated = ("commands for scenario ", "role combinations for scenario ",
                        "command output audits for ", "CLI parser launches for seed ",
                        "malformed archive comparisons")
        self.assertEqual(derived, {key: value for key, value in expected.items() if key.startswith(recalculated)})

    def test_scenario_labels(self):
        sys.path.insert(0, str(ROOT / "tests/parity/cli"))
        try:
            import differential_gate
        finally:
            sys.path.pop(0)
        with tempfile.TemporaryDirectory(prefix="rehearse-scenario-") as tmp:
            path = Path(tmp) / "different-file-name.json"
            case = {"name": "scenario name", "steps": [{"by": "a", "args": ["version"], "exit": 0}]}
            for data, code, labels in (
                (case, 0, {"commands for scenario scenario name": 1,
                           "role combinations for scenario scenario name": 4}),
                ({**case, "platforms": ["linux"]}, 0, {}),
                ({"name": case["name"]}, 1, {}),
            ):
                path.write_text(json.dumps(data), encoding="utf-8")
                captured = io.StringIO()
                with (patch.dict(os.environ, {MODE: "vectors"}),
                      patch.object(differential, "platform", return_value="darwin"),
                      redirect_stdout(captured)):
                    self.assertEqual(differential_gate.scenarios(path), code)
                text = captured.getvalue()
                self.assertEqual(inventory(text.splitlines()), labels)
                if labels:
                    self.assertIn(OMISSION, text)
                    self.assertNotIn(path.stem, text)

    def test_controls_and_suite(self):
        cases = (
            ("configured", 0), ("physical", 0), ("program", 0), ("readable", 1),
            ("no sandbox", 1), ("default passes", 1), ("wrong path", 1), ("suite fails", 1),
            ("changed tree", 1), ("bad count", 1), ("partial", 0),
        )
        failures = {
            "readable": "sandbox did not deny reading kinko-go.bin",
            "no sandbox": "sandbox could not read VERSION",
            "default passes": "default mode must fail",
            "wrong path": "denied outside the oracle directory",
            "suite fails": "suite failed",
            "changed tree": "failed check or changed tree",
            "bad count": "changed synthetic comparison: 3 (expected 2)",
        }
        with tempfile.TemporaryDirectory(prefix="rehearse-") as tmp:
            root = Path(tmp)
            physical = root / "oracle physical"
            physical.mkdir()
            configured = root / "oracle configured"
            configured.symlink_to(physical)
            for name in ("kinko-go", "kinko-go.bin"):
                (physical / name).write_text("synthetic\n", encoding="utf-8")
            fake = root / "fake.py"
            fake.write_text(FAKE_COMMAND, encoding="utf-8")
            python = (sys.executable, "-B", str(fake))
            commands = Commands((*python, "sandbox"), (*python, "control"), (*python, "suite"),
                                (*python, "package"), configured)
            for vectors in (False, True):
                for variant, exit_code in cases:
                    with self.subTest(vectors=vectors, variant=variant):
                        out = root / f"{variant}-{vectors}"
                        env = os.environ.copy()
                        for key in (MODE, "TMPDIR", "TMP", "TEMP"):
                            env.pop(key, None)
                        if vectors:
                            env.update({MODE: "vectors", "TMPDIR": str(root / "caller")})
                        env.update({REPORT: "unused", "ODIN_CHECK_RELEASE": "1",
                                    "FAKE_VARIANT": variant, "FAKE_ORACLE": str(configured)})
                        packages = ("delivery",) if variant == "partial" else ()
                        expected = {"synthetic comparison": 2}
                        if packages:
                            expected["from another package"] = 1
                        output = io.StringIO()
                        with redirect_stdout(output), redirect_stderr(output):
                            actual = rehearse(out, expected, commands=commands, environ=env, packages=packages)
                        self.assertEqual(actual, exit_code, output.getvalue())
                        if exit_code:
                            self.assertIn(failures[variant], output.getvalue())
                        else:
                            log = out / ("package-delivery.log" if packages else "suite.log")
                            self.assertIn(f"temporary: {(out / 'tmp').resolve()}\n", log.read_text())
                            self.assertFalse((out / "tmp").exists())
                            self.assertIn("exit: 0", (out / "inventory.log").read_text())
                        self.assertNotIn(OMISSION, output.getvalue())


def self_test():
    output = io.StringIO()
    with redirect_stdout(output), redirect_stderr(output):
        tests = unittest.defaultTestLoader.loadTestsFromTestCase(RehearsalTests)
        result = unittest.TextTestRunner(stream=output).run(tests)
    if result.wasSuccessful():
        message = f"Rehearsal self-test passed ({result.testsRun} tests)."
    else:
        message = (output.getvalue().replace(OMISSION, "CI vector mode (omit)")
                   .replace("[effective]", "[captured effective record]"))
    if OMISSION in message or "[effective]" in message:
        print("Rehearsal self-test failed: captured output escaped.", file=sys.stderr)
        return 1
    print(message, file=sys.stdout if result.wasSuccessful() else sys.stderr)
    return int(not result.wasSuccessful())


if __name__ == "__main__":
    sys.exit(main())
