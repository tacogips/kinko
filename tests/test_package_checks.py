"""Contract tests for check files, scheduling, and failure detection."""

from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager, redirect_stdout
import io
import json
import os
from pathlib import Path
from queue import Queue
import signal
import subprocess
import sys
import tempfile
from threading import Barrier, Event
import time
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import package_checks as checks


class PrivateTree(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(dir=ROOT / ".raven", prefix="foundation-check-tests-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        (self.root / "tests/checks").mkdir(parents=True)
        for name in ("specs/model.qnt", "proofs/Test.lean", "proofs/Extracted.lean",
                     "replay/test/input.odin", "test.py", "src/kernel/main.odin", "o.json"):
            self.write(name, "x")

    def write(self, name, content):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
        return path


class CheckFiles(PrivateTree):
    def test_rejects_every_field_with_invalid_value(self):
        spec = {"spec": "specs/model.qnt", "invariant": "safe"}
        replay = dict(spec, adapter="replay/test", traces=2, steps=3)
        lean = {"kernel": "src/kernel", "extracted": "proofs/Extracted.lean", "proof": "proofs/Test.lean"}
        test = {"package": "src/kernel"}
        cases = [
            dict(id="wrong"), dict(unknown=[]), dict(check=[]), dict(check=["missing"]),
            dict(programs=[dict(test, name="bad-name")]), dict(programs=[dict(test, name="ok", typo=True)]),
            dict(uses=["bad-name"]), dict(tests=[dict(test, sanitize=["unknown"])]),
            dict(tests=[dict(test, threads=-1)]), dict(tests=[dict(test, sanitize=[], threads=1)]),
            dict(lean=[dict(lean, kernel="missing")]), dict(lean=[dict(lean, extracted="missing")]),
            dict(lean=[dict(lean, proof="missing")]), dict(lean=[dict(lean, mutants=[{"find":"x","replace":"x","theorem":"t"}])]),
            dict(quint=[dict(spec, spec="missing")]), dict(quint=[dict(spec, invariant="bad name")]),
            dict(quint=[dict(spec, main="bad name")]), dict(quint=[dict(spec, step="bad name")]),
            dict(quint=[dict(spec, tests=["bad name"])]), dict(quint=[dict(spec, witnesses=["bad name"])]),
            dict(quint=[dict(spec, extracted=[{"kernel":"src/kernel","file":"missing"}])]),
            dict(quint=[dict(spec, mutants=[{"main":"m","find":"x","replace":"y","breaks":"safe"}])]),
            dict(quint=[dict(spec, mutants=[{"find":"x","replace":"y","kernel":"src/kernel","breaks":"safe"}])]),
            dict(quint=[dict(spec, mutants=[{"main":"m","breaks":"bad name"}])]),
            dict(replay=[dict(replay, adapter="missing")]), dict(replay=[dict(replay, samples=-1)]),
            dict(replay=[dict(replay, steps="3")]), dict(replay=[dict(replay, traces=0)]),
            dict(replay=[dict(replay, coverage=True)]),
            dict(replay=[dict(replay, seed=True)]), dict(replay=[dict(replay, fixed=["missing"])]),
            dict(replay=[dict(replay, mutants=[{"file":"missing","find":"x","replace":"y"}])]),
            dict(scripts=[["python","missing.py"]]), dict(scripts=[[""]]), dict(scripts=["python"]),
        ]
        for change in cases:
            with self.subTest(change=change), self.assertRaises(checks.CheckError):
                checks.validate({"id":"job", **change}, Path("job.json"), self.root)

    def test_empty_or_duplicate_json_and_unknown_program(self):
        path = self.write("tests/checks/empty.json", "")
        with self.assertRaises(checks.CheckError):
            checks.load_check(path, self.root)
        path = self.write("tests/checks/duplicate.json", '{"id":"duplicate","id":"duplicate"}')
        with self.assertRaises(checks.CheckError):
            checks.load_check(path, self.root)
        sibling = self.write("tests/checks/sibling.json", "{")
        own = {"id": "job", "programs": [{"name":"probe","package":"src/kernel"}], "uses":["absent"]}
        wanted = self.write("tests/checks/job.json", json.dumps(own))
        notes = io.StringIO()
        index = checks.program_index([sibling, wanted], {"job": own}, notes=notes, root=self.root)
        self.assertIn("Skipping", notes.getvalue())
        self.assertIn("probe", index)
        self.write("impl-plans/active/odin-migration-packages.json", '{"packages":[{"id":"job","depends_on":[]}]}')
        with self.assertRaisesRegex(checks.CheckError, "unknown program"):
            checks.check_uses({"job": own}, index, self.root)

    def test_all_model_mutant_forms(self):
        entry = {
            "spec":"specs/model.qnt", "invariant":"safe", "main":"instance", "step":"move",
            "extracted":[{"kernel":"src/kernel","file":"specs/model.qnt"}],
            "tests":["regression"], "witnesses":["never"],
            "mutants":[{"find":"x","replace":"","breaks":"safe"},
                       {"kernel":"src/kernel","find":"x","replace":"y","breaks":"safe"},
                       {"main":"negative","breaks":"safe"}],
        }
        checks.validate({"id":"job", "quint":[entry]}, Path("job.json"), self.root)
        (self.root / ".raven").mkdir()
        (self.root / ".private-builds").mkdir()
        commands = []
        root = self.root

        def fake_run(argv, cwd, **kwargs):
            observed = (cwd / entry["spec"]).read_text()
            if cwd != root and "extract-quint" in argv:
                self.assertEqual((cwd / "src/kernel/main.odin").read_text(), "y")
            if kwargs.get("expect") == "violation":
                if argv[argv.index("--invariant") + 1] != "never" and cwd != root and observed == "":
                    self.assertEqual((cwd / "src/kernel/main.odin").read_text(), "x")
            commands.append((list(map(str, argv)), kwargs))

        with patch.object(checks, "run", side_effect=fake_run):
            checks.verify_model(entry, root)
        self.assertEqual(sum(options.get("expect") == "violation" for _, options in commands), 4)
        self.assertTrue(any("extract-quint" in args for args, _ in commands))
        self.assertTrue(any("--step" in args and "move" in args for args, _ in commands))
        self.assertEqual((root / "src/kernel/main.odin").read_text(), "x")
        self.assertEqual((root / entry["spec"]).read_text(), "x")

    def test_violation_requires_marker_and_failure(self):
        with redirect_stdout(io.StringIO()):
            for statement in ('raise SystemExit(1)', 'print("[violation]")',
                              'print("noise [violation]"); raise SystemExit(1)'):
                with self.subTest(statement=statement), self.assertRaises(checks.CheckError):
                    checks.run([sys.executable, "-c", statement], expect="violation")
            checks.run([sys.executable, "-c", 'print("[violation] failed"); raise SystemExit(1)'],
                       expect="violation")

    def test_replay_expectation_accepts_only_exit_one(self):
        with redirect_stdout(io.StringIO()):
            for status in (0, 2):
                with self.subTest(status=status), self.assertRaisesRegex(
                        checks.CheckError, f"expected replay, got exit {status}"):
                    checks.run([sys.executable, "-c", f"raise SystemExit({status})"], expect="replay")
            checks.run([sys.executable, "-c", 'print("replay mismatch: state"); raise SystemExit(1)'],
                       expect="replay")

    def test_unknown_expectation_fails_before_launch(self):
        with (patch.object(checks.subprocess, "run") as launch,
              self.assertRaisesRegex(checks.CheckError, "unknown.*expectation.*typo")):
            checks.run([sys.executable, "-c", "pass"], expect="typo")
        launch.assert_not_called()

    def test_model_port_retry_requires_a_verification_result(self):
        collision = SimpleNamespace(returncode=1, stdout=(
            b"Error while starting Apalache server: Failed to bind to address "
            b"0.0.0.0/0.0.0.0:12345: Address already in use\n"))
        unrelated = SimpleNamespace(returncode=1, stdout=b"failed to load model\n")
        violation = SimpleNamespace(returncode=1, stdout=b"[violation] found a counterexample\n")
        for outcomes, passed in (
            ([collision, violation], True),
            ([collision, unrelated], False),
            ([collision, collision, collision], False),
            ([unrelated], False),
        ):
            with (self.subTest(outcomes=outcomes), redirect_stdout(io.StringIO()) as log,
                  patch.object(checks.subprocess, "run", side_effect=outcomes) as launch):
                if passed:
                    checks.run(["quint"], expect="violation", retry_apalache_bind=True)
                else:
                    with self.assertRaises(checks.CheckError):
                        checks.run(["quint"], expect="violation", retry_apalache_bind=True)
                self.assertEqual(launch.call_count, len(outcomes))
                self.assertEqual(log.getvalue().count("Retrying Quint"), len(outcomes) - 1)

    def test_replay_trace_names_and_collision(self):
        trace = self.write("trace.json", '{"vars":["outer::inner::x"],"states":[{"#meta":{},"outer::inner::x":1}]}')
        checks.shorten_trace(trace)
        self.assertEqual(json.loads(trace.read_text()), {"vars":["x"],"states":[{"#meta":{},"x":1}]})
        trace.write_text('{"vars":["a::x","b::x"],"states":[]}')
        with self.assertRaisesRegex(checks.CheckError, "repeated"):
            checks.shorten_trace(trace)

    def test_replay_mutant_exit_status(self):
        (self.root / ".raven").mkdir()
        adapter = "replay/test"
        script = f"{adapter}/driver.py"
        original = self.write(script, """\
import json
import os
from pathlib import Path
import sys

status = 0
trace = Path(sys.argv[1])
assert json.loads(trace.read_text())["vars"] == ["x"]
assert ("KINKO_REPLAY_COVERAGE" in os.environ) == (not Path(".private-builds").exists())
if status:
    print("[violation] observed a different field")
raise SystemExit(status)
""")
        entry = {
            "spec": "specs/model.qnt", "adapter": adapter, "invariant": "safe",
            "traces": 1, "steps": 2,
        }
        run = checks.run

        def dispatch(argv, cwd, **kwargs):
            if argv[0] == "quint":
                trace = Path(str(argv[argv.index("--out-itf") + 1]).replace("{seq}", "0"))
                trace.write_text('{"vars":["model::x"],"states":[{"model::x":1}]}')
            else:
                return run([sys.executable, *argv], cwd=cwd, **kwargs)

        with (patch.object(checks, "run", side_effect=dispatch),
              patch.object(checks, "build_program", return_value=script),
              redirect_stdout(io.StringIO())):
            env = dict(checks.os.environ, KINKO_REPLAY_COVERAGE="1")
            entry["mutants"] = [{"file": script, "find": "status = 0", "replace": "status = 1"}]
            checks.verify_replay(entry, env, self.root, binary=script)
            for status in (0, 2, 3):
                with self.subTest(status=status), self.assertRaisesRegex(
                        checks.CheckError, f"expected replay divergence, got exit {status}"):
                    entry["mutants"][0]["replace"] = f"status = {status}"
                    checks.verify_replay(entry, env, self.root, binary=script)
        self.assertIn("status = 0", original.read_text())

    def test_replay_only_builds_each_adapter_once_and_keeps_explicit_helpers(self):
        adapter = {"name": "named", "package": "replay/named"}
        unnamed = {"adapter": "replay/unnamed"}
        benchmark = {"name": "benchmark", "package": "tests/bench"}
        helper = {"name": "helper", "package": "tests/helper"}
        checked = {
            "helpers": {"programs": [helper], "uses": ["benchmark"]},
            "one": {"programs": [adapter, benchmark], "uses": ["helper"],
                    "replay": [{"adapter": adapter["package"]}, unnamed]},
            "two": {"replay": [unnamed]},
        }
        programs = {program["name"]: (owner, program)
                    for owner, data in checked.items() for program in data.get("programs", [])}

        def build(entry, *args):
            return "/built/" + entry["package"]

        for kinds, expected in (
            (["replay"], [adapter, helper]),
            (["programs", "replay"], [adapter, helper, benchmark]),
        ):
            with (self.subTest(kinds=kinds), patch.object(checks, "build_program", side_effect=build) as built,
                  patch.object(checks, "verify_replay") as replay):
                self.assertEqual(checks.run_checks(checked, programs, kinds, False, jobs=1), 0)
            self.assertCountEqual([call.args[0]["package"] for call in built.call_args_list],
                                  [program["package"] for program in expected] + [unnamed["adapter"]])
            self.assertEqual([call.kwargs["binary"] for call in replay.call_args_list],
                             ["/built/replay/named", "/built/replay/unnamed", "/built/replay/unnamed"])
            self.assertEqual(replay.call_args_list[0].args[1]["KINKO_TEST_HELPER"], "/built/tests/helper")
            self.assertEqual(replay.call_args_list[0].args[1]["KINKO_TEST_NAMED"], "/built/replay/named")

    def test_replay_shards_fail_on_any_bad_trace_and_require_union_coverage(self):
        driver = self.write("driver", f"#!{sys.executable}\n" + """\
import json
import os
from pathlib import Path
import sys

paths = [Path(path) for path in sys.argv[1:]]
seen = set()
for path in paths:
    value = path.read_text()
    if value == "setup error":
        print("replay: divergence in", path)
        raise SystemExit(1)
    if value == "mismatch":
        print("[violation] mismatch in", path)
        raise SystemExit(1)
    seen.add(value)
print("shard:", ",".join(path.name for path in paths))
if os.environ.get("KINKO_REPLAY_COVERAGE") == "report":
    print("[replay coverage]", json.dumps({name: name in seen for name in ["a", "b"]}))
""")
        driver.chmod(0o700)
        traces = [self.write(f"{i}.itf.json", value) for i, value in enumerate("ababab")]

        def shards(coverage):
            checks.run_replay_shards("replay/folder_lifecycle", driver, traces, self.root,
                                     os.environ.copy(), self.root, 2, coverage=coverage)

        with redirect_stdout(io.StringIO()) as log:
            shards("report")
        self.assertLess(log.getvalue().index("shard: 0.itf.json,2.itf.json,4.itf.json"),
                        log.getvalue().index("shard: 1.itf.json,3.itf.json,5.itf.json"))
        with redirect_stdout(io.StringIO()):
            for trace in traces[1::2]:
                trace.write_text("a")
            with self.assertRaisesRegex(checks.CheckError, "missing replay coverage: b"):
                shards("report")
            traces[-1].write_text("mismatch")
            with self.assertRaisesRegex(checks.CheckError, "replay failed with exit 1"):
                shards("report")
            self.assertIsNone(shards(None))
            traces[0].write_text("setup error")
            with self.assertRaisesRegex(checks.CheckError, "expected replay divergence, got exit 1"):
                shards(None)

    def test_replay_coverage_reports_must_have_consistent_categories(self):
        report = '[replay coverage] {"seen": true}'
        for invalid in ("", report + "\n" + report, '[replay coverage] {"other": true}',
                        '[replay coverage] {"seen": 1}', '[replay coverage] {"seen": true, "seen": false}'):
            with self.subTest(invalid=invalid), self.assertRaises(checks.CheckError):
                checks.joined_replay_coverage([report, invalid])

    def test_parser_replay_rejects_unexpected_payloads_for_help_and_error(self):
        for outcome in ("help", "error"):
            diagnostic = (f"parser published a handler payload for {outcome}\n"
                          f"trace.itf.json step 1 operation get expected {outcome}\n")
            with (self.subTest(outcome=outcome), patch.object(checks, "run", return_value=(1, diagnostic)),
                  redirect_stdout(io.StringIO())):
                checks.run_replay_shards("replay/cli_dispatch", "parser", ["trace.itf.json"],
                                         self.root, {}, self.root, 1)

    def test_replay_mutant_stops_another_running_shard_after_divergence(self):
        driver = self.write("cancel", f"#!{sys.executable}\n" + """\
from pathlib import Path
import sys
import time

trace = Path(sys.argv[1])
ready = trace.with_name("ready")
if trace.name == "slow":
    ready.touch()
    time.sleep(5)
    raise SystemExit(2)
deadline = time.monotonic() + 4
while not ready.exists() and time.monotonic() < deadline:
    time.sleep(0.01)
assert ready.exists()
print("[violation] observed a different field")
raise SystemExit(1)
""")
        driver.chmod(0o700)
        traces = [self.write("slow", ""), self.write("mismatch", "")]
        session = checks.CheckRun(2)
        token = checks.ACTIVE_RUN.set(session)
        try:
            with redirect_stdout(io.StringIO()) as log:
                checks.run_replay_shards("replay/test", driver, traces, self.root,
                                         os.environ.copy(), self.root, 2)
            self.assertIn("exit -15", log.getvalue())
            self.assertIn("Shard stopped after another shard observed divergence", log.getvalue())
            self.assertLess(log.getvalue().index("exit -15"), log.getvalue().index("exit 1\n"))
            self.assertFalse(session.children)
        finally:
            checks.ACTIVE_RUN.reset(token)

    def test_sanitizer_variants(self):
        self.write("VERSION", "0.1.11\n")
        entry = {"package": "src/kernel", "sanitize": ["address", "thread"]}
        for release, expected in ((False, ["-sanitize:address", "-sanitize:thread"]), (True, [])):
            with self.subTest(release=release), patch.object(checks, "run") as run:
                checks.test_package(entry, release, {}, self.root)
            variants = [arg for call in run.call_args_list for arg in call.args[0]
                        if str(arg).startswith("-sanitize:")]
            self.assertEqual(variants, expected)
            self.assertEqual(run.call_count, len(expected) + 1)

    def test_lean_mutant_must_fail_in_the_named_theorem(self):
        (self.root / ".raven").mkdir()
        proof = "proofs/Test.lean"
        extracted = "proofs/Extracted.lean"
        self.write(proof, "theorem first : True := by\n  trivial\n"
                   "def between := 0\ntheorem second : True := by\n  trivial\n")
        entry = {"kernel": "src/kernel", "extracted": extracted, "proof": proof,
                 "mutants": [{"find": "x", "replace": "y", "theorem": "first"}]}
        run = checks.run
        for diagnostics, passes in (
            ((f"{proof}:2:3: error: proof failed",), True),
            ((f"{extracted}:2:3: error: invalid extraction",), False),
            ((f"{proof}:3:1: error: invalid definition",), False),
            ((f"{proof}:5:3: error: second theorem failed",), False),
            ((f"{proof}:2:3: error: proof failed", f"{extracted}:1:1: error: bad extraction"), False),
        ):
            with self.subTest(diagnostics=diagnostics), redirect_stdout(io.StringIO()) as output:
                def dispatch(argv, cwd, **kwargs):
                    if kwargs.get("expect") == "theorem":
                        # Lean can emit absolute or relative paths.
                        absolute = str(cwd / diagnostics[0])
                        statement = f"print({absolute!r}); print({chr(10).join(diagnostics[1:])!r}); exit(1)"
                        run([sys.executable, "-c", statement], cwd=cwd, **kwargs)

                with patch.object(checks, "run", side_effect=dispatch):
                    if passes:
                        checks.prove(entry, self.root)
                    else:
                        with self.assertRaisesRegex(checks.CheckError, "expected theorem"):
                            checks.prove(entry, self.root)
                self.assertEqual("[violation]" in output.getvalue(), passes)

    def test_release_flags(self):
        self.write("VERSION", "0.1.11\n")
        with patch.object(checks, "run") as run:
            checks.test_package({"package":"src/kernel","sanitize":["address","thread"],"threads":0},
                                True, {}, self.root)
        run.assert_called_once()
        argv = run.call_args.args[0]
        self.assertIn("-o:speed", argv)
        self.assertIn("-define:KINKO_VERSION=0.1.11", argv)
        self.assertIn("-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", argv)
        self.assertFalse(any("sanitize" in str(arg) for arg in argv))
        self.assertTrue(run.call_args.kwargs["env"]["ODIN_BUILD_ROOT"].endswith("/release"))
        path = self.write("tests/checks/job.json", '{"id":"job"}')
        with patch.object(checks, "check_files", return_value=[path]), patch.object(
                checks, "load_check", return_value={"id":"job"}), patch.object(
                sys, "argv", ["package_checks.py","run","--all","--release","--only","lean"]):
            self.assertEqual(checks.main(), 1)


class Scheduler(PrivateTree):
    @contextmanager
    def controlled_commands(self, session):
        """Hold each fake child until released and report its first admission decision."""
        children = {}
        admissions = Queue()
        wait_for = session.condition.wait_for

        def admit(predicate):
            admissions.put(predicate())
            return wait_for(predicate)

        def launch(argv, **_kwargs):
            return children[tuple(argv)]

        def execute(kind, argv, exclusive):
            token = checks.COMMAND_KIND.set(kind)
            lock = checks.EXCLUSIVE.set(exclusive)
            try:
                session.execute(argv, self.root, None, lambda _: None)
            finally:
                checks.EXCLUSIVE.reset(lock)
                checks.COMMAND_KIND.reset(token)

        with (ThreadPoolExecutor(max_workers=4) as pool,
              patch.object(session.condition, "wait_for", side_effect=admit),
              patch.object(checks.subprocess, "Popen", side_effect=launch)):
            def start(kind, argv, *, admitted, exclusive=False):
                started, release = Event(), Event()

                def communicate():
                    started.set()
                    self.assertTrue(release.wait(timeout=10), f"test did not release {argv}")
                    return b"", None

                child = Mock(started=started, release=release, communicate=communicate, returncode=0)
                children[tuple(argv)] = child
                future = pool.submit(execute, kind, argv, exclusive)
                self.assertEqual(admissions.get(timeout=5), admitted, argv)
                return child, future

            try:
                yield start
            finally:
                for child in children.values():
                    child.release.set()

    def test_script_checks_share_the_heavy_process_cap(self):
        for script in ("tests/parity/sync-run/check_witnesses.py", "tests/release_scripts.py"):
            session = checks.CheckRun(6)
            with self.subTest(script=script), self.controlled_commands(session) as start:
                first, first_done = start("lean", ["lean"], admitted=True)
                second, second_done = start("tests", ["odin", "test", "-sanitize:address"], admitted=True)
                self.assertTrue(first.started.wait(timeout=5))
                self.assertTrue(second.started.wait(timeout=5))
                script_child, script_done = start("scripts", ["python", "-B", script], admitted=False)
                first.release.set()
                first_done.result(timeout=5)
                self.assertTrue(script_child.started.wait(timeout=5))
                with session.condition:
                    self.assertEqual((session.heavy, session.slots), (2, 4))
                script_child.release.set()
                second.release.set()
                script_done.result(timeout=5)
                second_done.result(timeout=5)

    def test_exclusive_check_waits_for_others_and_blocks_new_commands(self):
        session = checks.CheckRun(6)
        benchmark = ["python", "-B", "scripts/bench.py"]
        with self.controlled_commands(session) as start:
            first, first_done = start("check", ["odin", "check", "first"], admitted=True)
            self.assertTrue(first.started.wait(timeout=5))
            alone, alone_done = start("scripts", benchmark, admitted=False,
                                      exclusive=checks.exclusive_check("scripts", benchmark))
            first.release.set()
            first_done.result(timeout=5)
            self.assertTrue(alone.started.wait(timeout=5))
            last, last_done = start("check", ["odin", "check", "last"], admitted=False)
            alone.release.set()
            alone_done.result(timeout=5)
            self.assertTrue(last.started.wait(timeout=5))
            last.release.set()
            last_done.result(timeout=5)

    def test_compile_failure_does_not_skip_other_targets(self):
        with patch.object(checks, "run", side_effect=[checks.CheckError("native failed"), None, None]) as run:
            with self.assertRaisesRegex(checks.CheckError, "native failed"):
                checks.check_odin("src/kernel", set())
        self.assertEqual(run.call_count, 3)
        self.assertIn("-target:linux_amd64", run.call_args_list[1].args[0])
        self.assertIn("-target:linux_arm64", run.call_args_list[2].args[0])

    def test_scripts_share_the_helper_root_but_build_privately(self):
        helper = {"name": "helper", "package": "tests/helper"}
        checked = {"probe": {"programs": [helper], "scripts": [["first"], ["second"]]}}

        def build(_entry, _root, _release, env):
            return Path(env["ODIN_BUILD_ROOT"]) / "helper"

        with (patch.object(checks, "build_program", side_effect=build),
              patch.object(checks, "run") as commands,
              redirect_stdout(io.StringIO())):
            self.assertEqual(checks.run_checks(checked, {"helper": ("probe", helper)},
                                               ["scripts"], False, jobs=2), 0)
        private = set()
        for command in commands.call_args_list:
            env = command.args[2]
            output = Path(env["ODIN_BUILD_ROOT"])
            nested = Path(env["KINKO_CHECK_PROGRAM_ROOT"])
            self.assertTrue(Path(env["KINKO_TEST_HELPER"]).is_relative_to(output))
            self.assertTrue(nested.is_relative_to(output))
            private.add(nested)
        self.assertEqual(len(private), 2)

    def test_jobs_setting(self):
        with patch.object(checks.os, "cpu_count", return_value=12):
            self.assertEqual(checks.worker_count(None), 6)
        self.assertEqual(checks.worker_count("1"), 1)
        for jobs in ("0", "-1", "many", ""):
            with self.subTest(jobs=jobs), self.assertRaisesRegex(checks.CheckError, "KINKO_CHECK_JOBS"):
                checks.worker_count(jobs)

    def test_deterministic_checks_are_reused_including_failures(self):
        for jobs in (1, 2):
            with self.subTest(jobs=jobs):
                self.check_reuse(jobs)

    def check_reuse(self, jobs):
        gate = Barrier(2) if jobs == 2 else None

        def check(path, _programs):
            if gate is not None:
                gate.wait(timeout=5)
            checks.run(["odin", "check", path])

        def execute(_session, argv, _cwd, _env, _log):
            return subprocess.CompletedProcess(argv, 4, b"mocked compile failure\n")

        checked = {"first": {"check": ["src/kernel"]}, "second": {"check": ["src/kernel"]}}
        with (patch.object(checks, "check_odin", side_effect=check),
              patch.object(checks.CheckRun, "execute", autospec=True, side_effect=execute) as launch,
              redirect_stdout(io.StringIO()) as output, patch.object(sys, "stderr", new_callable=io.StringIO) as errors):
            self.assertEqual(checks.run_checks(checked, {}, ["check"], False, jobs=jobs), 1)
        launch.assert_called_once()
        self.assertIn("Reused odin check src/kernel", output.getvalue())
        self.assertEqual(errors.getvalue().count("expected ok, got exit 4: odin check src/kernel"), 2)
        self.assertIn("Elapsed by package", output.getvalue())
        self.assertIn("Elapsed by kind", output.getvalue())

    @unittest.skipUnless(os.name == "posix", "requires POSIX process groups")
    def test_process_group_cleanup_continues_after_darwin_permission_error(self):
        killpg = os.killpg
        for action in ("stop replay", "stop replay with exit race", "interrupt"):
            with (self.subTest(action=action),
                  subprocess.Popen([sys.executable, "-c", "pass"], process_group=0) as exited,
                  subprocess.Popen(["sleep", "60"], process_group=0) as live):
                try:
                    # Observe the exit without reaping the group leader.
                    os.waitid(os.P_PID, exited.pid, os.WEXITED | os.WNOWAIT)
                    session = checks.CheckRun(2)
                    stop = Event()
                    session.children = {exited: stop, live: stop}
                    signum = signal.SIGINT if action == "interrupt" else signal.SIGTERM

                    def send(group, sig):
                        if group == exited.pid:
                            raise PermissionError("Darwin rejects signals to an exited group")
                        if sig != signal.SIGKILL:
                            killpg(group, sig)

                    def reaped(predicate, *, timeout):
                        self.assertEqual(live.wait(timeout=5), -signum)
                        session.children.clear()
                        return predicate()

                    with patch.object(checks.os, "killpg", side_effect=send) as signals:
                        if action == "interrupt":
                            with patch.object(session.condition, "wait_for", side_effect=reaped):
                                session.interrupt()
                        elif action == "stop replay with exit race":
                            with patch.object(exited, "poll", return_value=None):
                                session.stop_replay(stop)
                        else:
                            session.stop_replay(stop)
                    self.assertEqual(live.wait(timeout=5), -signum)
                    self.assertEqual(any(call.args[0] == exited.pid for call in signals.call_args_list),
                                     action != "stop replay")
                finally:
                    if live.poll() is None:
                        live.kill()

    @unittest.skipUnless(os.name == "posix", "requires POSIX process groups")
    def test_interrupt_reaps_commands_and_their_process_groups(self):
        child_pid = self.root / "grandchild"
        command = self.write("interrupt.py", """\
import os
from pathlib import Path
import subprocess
import sys
import time

with subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"],
                      process_group=0) as child:
    Path(sys.argv[1]).write_text(str(child.pid))
    try:
        child.wait()
    finally:
        if child.poll() is None:
            child.wait(timeout=4)
""")
        code = f"""\
import sys
sys.path.insert(0, {str(ROOT / 'scripts')!r})
import package_checks as checks
try:
    checks.run_checks({{'probe': {{'scripts': [{[sys.executable, str(command), str(child_pid)]!r}]}}}},
                      {{}}, ['scripts'], False, jobs=2)
except KeyboardInterrupt:
    sys.exit(130)
"""
        with subprocess.Popen([sys.executable, "-B", "-c", code], stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT) as suite:
            try:
                deadline = time.monotonic() + 10
                while not child_pid.is_file() and suite.poll() is None and time.monotonic() < deadline:
                    time.sleep(0.01)
                self.assertTrue(child_pid.is_file(), "child did not start")
                suite.send_signal(signal.SIGINT)
                output, _ = suite.communicate(timeout=15)
            finally:
                if suite.poll() is None:
                    suite.kill()
                    suite.wait()
                if child_pid.is_file():
                    child = int(child_pid.read_text())
                    try:
                        os.kill(child, 0)
                    except ProcessLookupError:
                        pass
                    else:
                        os.killpg(child, signal.SIGKILL)
                        self.fail(f"interrupted check left a live grandchild: {child}")
        self.assertEqual(suite.returncode, 130, output.decode(errors="replace"))


class ImportRules(PrivateTree):
    def setUp(self):
        super().setUp()
        (self.root / "src/kernel/main.odin").unlink()

    def test_single_package_ignores_half_written_sibling(self):
        self.write("tests/import_rules.json", json.dumps({
            "imports": {"src/app": ["src/fault"], "src/fault": [], "src/process/kernel": []},
            "names": {"src/process/kernel": "capture"},
        }))
        self.write("src/fault/error.odin", "package fault\n")
        # A selected leaf can have its importer in a different package.
        self.write("src/app/app.odin", 'package app\nimport "../fault"\n')
        self.write("src/process/kernel/capture.odin", "package capture\n")
        self.write("src/process/kernel/unfinished.odin", "package unfinished\n")
        check = {"foundation": {"check": ["src/fault"]}}
        verify = checks.verify_imports

        def scan(selected, **kwargs):
            verify(selected, self.root, compiler=False, **kwargs)

        with patch.object(checks, "verify_imports", side_effect=scan):
            self.assertEqual(checks.run_checks(check, {}, ["imports"], False), 0)
            with patch.object(sys, "stderr", new_callable=io.StringIO) as errors:
                self.assertEqual(checks.run_checks(check, {}, ["imports"], False, check_all=True), 1)
            self.assertIn("expected package capture", errors.getvalue())
            (self.root / "src/process/kernel/unfinished.odin").unlink()
            with patch.object(sys, "stderr", new_callable=io.StringIO) as errors:
                self.assertEqual(checks.run_checks(check, {}, ["imports"], False, check_all=True), 1)
            self.assertIn("src/process/kernel: unused leaf package", errors.getvalue())

    def test_import_rules_and_closure(self):
        rows = {
            "src": ["src/cli"], "src/cli": ["slap", "src/sync/model"],
            "src/cli/providers.odin":["src/bws"], "src/bws":["src/sync/model"],
            "src/sync/model":["src/kernel"], "src/kernel": [],
            "slap":["slap/kernel"], "slap/kernel": [], "src/future": [],
        }
        names = {"src":"main","src/kernel":"sample_kernel"}
        originals = {
            "src/main.odin": 'package main\nimport "cli"\n',
            "src/cli/main.odin": ('package cli\nimport "../../slap"\nimport "../sync/model"\n'
                                 + 'TEXT :: ' + chr(96) + '\nimport "forbidden"\n' + chr(96) + '\n'),
            "src/cli/providers.odin": 'package cli\nimport "../bws"\n',
            "src/bws/main.odin": 'package bws\nimport "../sync/model"\n',
            "src/sync/model/model.odin": 'package model\nimport "../../kernel"\n',
            "src/kernel/check.odin": "package sample_kernel\n",
            "slap/main.odin": 'package slap\nimport "kernel"\n',
            "slap/kernel/main.odin": "package kernel\n",
        }
        for path, source in originals.items():
            self.write(path, source)
        table = self.write("tests/import_rules.json", json.dumps({"imports":rows,"names":names}))

        def compiler_scan(argv, **_):
            self.assertIn("--forbid-tests-under", argv)
            self.assertNotIn("--forbid", argv)
            self.assertNotIn("--require", argv)
            package = argv[3]
            return "\n".join([package,"src/cli","slap","slap/kernel","src/bws","src/sync/model","src/kernel"])

        with patch.object(checks, "run", side_effect=compiler_scan):
            checks.verify_imports(["src","src/cli"], self.root)
        failures = [
            ("src/cli/main.odin", originals["src/cli/main.odin"] + 'import "../bws"\n', "forbidden import"),
            ("src/cli/windows_windows.odin", 'package cli\nimport '+chr(96)+'../kernel'+chr(96)+'\n', "forbidden import"),
            ("src/unknown/main.odin", "package unknown\n", "no package row"),
            ("src/cli/main_test.odin", "package cli\n", "test file"),
            ("src/cli/main.odin", "package renaming\n", "expected package"),
            ("src/sync/model/model.odin", "package model\n", "unused leaf"),
        ]
        for path, content, message in failures:
            with self.subTest(path=path), self.assertRaisesRegex(checks.CheckError, message):
                self.write(path, content)
                try:
                    checks.verify_imports([], self.root, compiler=False)
                finally:
                    if path in originals:
                        self.write(path, originals[path])
                    else:
                        (self.root / path).unlink()
        for changed, overrides, message in (
            (dict(rows, **{"src/kernel":["src"]}), names, "cycle"),
            (dict(rows, **{"src/kernel":["src/missing"]}), names, "no|without a row"),
            (rows, dict(names, **{"src/kernel":"kernel"}), "repeated package name"),
        ):
            with self.subTest(message=message), self.assertRaisesRegex(checks.CheckError, message):
                table.write_text(json.dumps({"imports":changed,"names":overrides}))
                checks.verify_imports([], self.root, compiler=False)


if __name__ == "__main__":
    unittest.main()
