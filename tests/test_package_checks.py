"""Contract tests for check files, scheduling, and failure detection."""

from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager, redirect_stderr, redirect_stdout
import argparse
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
from threading import Barrier, Event
import time
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import package_checks as checks
from check_run import REPLAY_STOP, interrupt_groups, work_reports, work_totals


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
            dict(quint=[dict(spec, backend="apalache")]), dict(quint=[dict(spec, backend="tlc")]),
            dict(quint=[dict(spec, backend="tlc", reason=" ")]), dict(quint=[dict(spec, reason="bad")]),
            dict(quint=[dict(spec, definedness={})]),
            dict(quint=[dict(spec, definedness={"bad": {"operators": ["get"], "argument": "audit"}})]),
            dict(quint=[dict(spec, definedness={"a" * 64: {"operators": ["typo"], "argument": "audit"}})]),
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

        def fake_run(argv, cwd, env=None, **kwargs):
            if cwd != root and "extract-quint" in argv:
                self.assertEqual((cwd / "src/kernel/main.odin").read_text(), "y")
            commands.append((list(map(str, argv)), kwargs))

        properties = []

        def property_check(model, module, invariant, cwd, actual_root, *, witness=False):
            self.assertEqual((model["step"], actual_root), ("move", root))
            properties.append((module, invariant, witness, (cwd / entry["spec"]).read_text(),
                               (cwd / "src/kernel/main.odin").read_text()))

        @contextmanager
        def workspace(*args, **kwargs):
            yield "quint", root, {}, root

        with (patch.object(checks, "run", side_effect=fake_run),
              patch.object(checks, "quint_workspace", side_effect=workspace),
              patch.object(checks, "check_model_property", side_effect=property_check)):
            checks.verify_model(entry, root)
        self.assertEqual(properties, [
            ("instance", "safe", False, "x", "x"),
            ("instance", "never", True, "x", "x"),
            ("instance", "safe", True, "", "x"),
            ("instance", "safe", True, "x", "y"),
            ("negative", "safe", True, "x", "x"),
        ])
        self.assertTrue(any("extract-quint" in args for args, _ in commands))
        self.assertTrue(any(args[:2] == ["quint", "test"] for args, _ in commands))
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

    def test_command_timeout_cannot_be_a_model_verdict(self):
        with redirect_stdout(io.StringIO()):
            status, output = checks.run([sys.executable, "-c", "import time; time.sleep(60)"],
                                        expect="result", timeout=0.05)
        self.assertEqual(status, 124)
        self.assertIn("timed out", output)

    def test_model_verdict_requires_the_named_counterexample(self):
        passing = dict(stage="verifying", status="violation", errors=[], trace=[{"n": 1}],
                       violated=["safe"])
        for code, verdict in ((1, passing), (1, dict(passing, violated=["other"])),
                              (1, dict(passing, errors=["runtime error"])),
                              (1, dict(passing, status="failure")), (1, dict(passing, trace=[])),
                              (1, None), (1, "{"), (124, passing), (0, passing)):
            with self.subTest(code=code, verdict=verdict), redirect_stdout(io.StringIO()) as log:
                def result(command, *args, **kwargs):
                    if verdict is not None:
                        command[-1].write_text(verdict if isinstance(verdict, str) else json.dumps(verdict))
                    return code, "[violation] untrusted console output"

                with patch.object(checks, "run", side_effect=result):
                    args = ("quint", ["verify"], "veil", "safe", self.root, {}, self.root)
                    if code == 1 and verdict is passing:
                        self.assertEqual(checks.model_verdict(*args), "violation")
                        self.assertIn("[violation] veil: safe", log.getvalue())
                    else:
                        with self.assertRaises((checks.CheckError, ValueError)):
                            checks.model_verdict(*args)
                        self.assertNotIn("[violation] veil: safe", log.getvalue())

    def test_veil_ok_requires_a_positive_explored_state_count(self):
        for counts, accepted in (({}, False), ({"exploredStates": 0}, False),
                                 ({"exploredStates": -1}, False), ({"exploredStates": True}, False),
                                 ({"exploredStates": "1"}, False), ({"exploredStates": 1.0}, False),
                                 ({"exploredStates": 1}, True)):
            def result(command, *args, **kwargs):
                command[-1].write_text(json.dumps(dict(stage="verifying", status="ok", errors=[], **counts)))
                return 0, ""

            with (self.subTest(counts=counts), patch.object(checks, "run", side_effect=result),
                  redirect_stdout(io.StringIO()) as log):
                args = ("quint", ["verify"], "veil", "safe", self.root, {}, self.root)
                if accepted:
                    self.assertEqual(checks.model_verdict(*args), "ok")
                    self.assertIn("[ok] veil: safe", log.getvalue())
                else:
                    with self.assertRaisesRegex(checks.CheckError, "at least one explored state"):
                        checks.model_verdict(*args)
                    self.assertNotIn("[ok] veil: safe", log.getvalue())

    def test_live_veil_rejects_an_init_with_no_states(self):
        spec = "specs/model.qnt"
        model = """module model {
  var n: int
  action init = INIT
  action step = n' = n
  val safe = n == 0
}
"""
        self.write(spec, model.replace("INIT", "n' = 0"))
        entry = {"spec": spec, "invariant": "safe"}
        checks.check_model_property(entry, "model", "safe", self.root, ROOT)
        self.write(spec, model.replace("INIT", "all { false, n' = 1 }"))
        with self.assertRaisesRegex(checks.CheckError, r"exploredStates=0"):
            checks.check_model_property(entry, "model", "safe", self.root, ROOT)

    def test_tlc_violation_verdict_can_omit_the_trace(self):
        report = dict(stage="verifying", status="violation", errors=[])
        cases = [("tlc", 1, report, True), ("tlc", 0, report, False),
                 ("tlc", 1, dict(report, trace=[]), False),
                 ("tlc", 1, dict(report, violated=["other"]), False),
                 ("tlc", 1, dict(report, errors=["runtime error"]), False),
                 ("rust", 1, dict(report, stage="running"), False),
                 ("veil", 1, dict(report, violated=["safe"]), False)]
        for engine, code, verdict, accepted in cases:
            def result(command, *args, **kwargs):
                command[-1].write_text(json.dumps(verdict))
                return code, ""

            with (self.subTest(engine=engine, code=code, verdict=verdict),
                  patch.object(checks, "run", side_effect=result), redirect_stdout(io.StringIO()) as log):
                args = ("quint", ["verify"], engine, "safe", self.root, {}, self.root)
                if accepted:
                    self.assertEqual(checks.model_verdict(*args), "violation")
                    self.assertIn("[violation] tlc: safe", log.getvalue())
                    self.assertNotIn("states", log.getvalue())
                else:
                    with self.assertRaises(checks.CheckError):
                        checks.model_verdict(*args)
                    self.assertNotIn("[violation]", log.getvalue())

    def test_simulation_fallback_and_exhaustive_holding_check(self):
        entry = {"spec": "specs/model.qnt", "invariant": "safe"}

        @contextmanager
        def workspace(*args, **kwargs):
            yield "quint", self.root, {}, self.root

        with (patch.object(checks, "quint_workspace", side_effect=workspace),
              patch.object(checks, "model_verdict", return_value="ok") as simulate,
              patch.object(checks, "exhaustive_model", return_value="violation") as exhaust,
              redirect_stdout(io.StringIO()) as log):
            checks.check_model_property(entry, "model", "never", self.root, self.root, witness=True)
            exhaust.assert_called_once_with(entry, "never", "model", self.root, self.root)
            self.assertIn("Running the declared exhaustive backend", log.getvalue())
            self.assertTrue(all(option in simulate.call_args.args[1] for option in checks.SIMULATION))
            exhaust.reset_mock()
            simulate.reset_mock()
            simulate.side_effect = checks.CheckError("runtime error")
            with self.assertRaisesRegex(checks.CheckError, "runtime error"):
                checks.check_model_property(entry, "model", "never", self.root, self.root, witness=True)
            exhaust.assert_not_called()
            simulate.reset_mock()
            exhaust.return_value = "ok"
            checks.check_model_property(entry, "model", "safe", self.root, self.root)
            simulate.assert_not_called()
            exhaust.assert_called_once_with(entry, "safe", "model", self.root, self.root)

    def test_definedness_rejects_compiled_partial_mutants(self):
        spec = "specs/model.qnt"
        args = [spec, "--main", "model", "--step", "step", "--invariant", "safe"]
        quint = checks.tool_path("quint")
        source = """
module model {
  var n: int
  action init = n' = 0
  action step = n' = n
  val safe = EXPR == 0
}
"""
        self.write("tests/vectors/foundation/quint-definedness.json", "{}")
        cases = [("n", None), ("Map(0 -> n).get(1)", "get"), ("n", "init get"),
                 ("List(n)[1]", "nth"), ("n / 0", "idiv"),
                 ("Map(0 -> n).set(1, 0).keys().size()", "set"),
                 ("Map(0 -> n).setBy(1, v => v).keys().size()", "setBy"),
                 ("List(n).replaceAt(1, n).length()", "replaceAt"),
                 ("List(n).slice(1, 0).length()", "slice"), ("n", "assert")]
        for expression, operator in cases:
            with self.subTest(expression=expression, operator=operator), redirect_stdout(io.StringIO()):
                model = source.replace("EXPR", expression)
                if operator == "assert":
                    model = model.replace("step = n' = n", "step = all { assert(false), n' = n }")
                if operator == "init get":
                    model = model.replace("init = n' = 0", "init = all { Map(0 -> 1).get(1) == 0, n' = 0 }")
                self.write(spec, model)
                command = (quint, self.root, self.root, checks.quint_environment(self.root, self.root),
                           self.root, args)
                if operator:
                    expected = operator.removeprefix("init ")
                    with self.assertRaisesRegex(checks.CheckError, f"unreviewed partial Quint operators {expected}"):
                        checks.check_model_definedness(*command)
                else:
                    checks.check_model_definedness(*command)

    def test_veil_environment_ignores_foreign_toolchain_and_missing_readiness_fails(self):
        cache = self.root / "cache"
        cache.mkdir()
        alias = checks.quint_home(cache)
        if alias.is_symlink():
            self.addCleanup(alias.unlink)
        system = self.root / "system"
        for name in ("elan", "lake", "lean", "java", "git"):
            self.write(f"system/{name}", "#!/bin/sh\nexit 0\n").chmod(0o700)
        with patch.dict(os.environ, {"PATH": "/foreign", "LAKE": "/foreign/lake", "LEAN_PATH": "/foreign",
                                     "ELAN_HOME": "/foreign", "QUINT_HOME": "/foreign",
                                     "JAVA_HOME": "/foreign", "QUINT_VEIL": "/foreign"}):
            env = checks.quint_environment(cache, self.root, system_dirs=(system,))
        self.assertNotIn("/foreign", json.dumps(env))
        self.assertEqual(env["QUINT_HOME"], str(cache))
        self.assertEqual(Path(env["PATH"].split(os.pathsep, 1)[0]), cache / "veil/elan/bin")
        self.assertNotIn(str(system), env["PATH"].split(os.pathsep))
        for name in ("elan", "lake", "lean", "java"):
            self.assertIsNone(shutil.which(name, path=env["PATH"]))
        self.assertEqual(Path(shutil.which("git", path=env["PATH"])).resolve(), (system / "git").resolve())
        with (patch.object(checks, "quint_cache", return_value=cache),
              patch.object(checks, "tool_path", return_value=Path("quint")),
              patch.object(checks, "run", return_value=checks.QUINT_VERSION) as run):
            with self.assertRaisesRegex(checks.CheckError, "missing or incomplete"):
                with checks.quint_workspace(self.root):
                    self.fail("missing readiness admitted a verification")
            self.assertEqual(run.call_count, 1)
            (cache / ".kinko-ready").write_text(f"{checks.QUINT_VERSION}\n{checks.VEIL_LEAN}\n")
            with self.assertRaisesRegex(checks.CheckError, "pinned Quint Rust evaluator is missing"):
                with checks.quint_workspace(self.root):
                    self.fail("broken installation admitted a verification")
            self.write(f"cache/{checks.RUST_EVALUATOR}", "").chmod(0o700)
            self.write("cache/veil/workspace-test/.lake/build/lib/lean/Quint.olean", "")
            for name in ("lake", "lean"):
                self.write(f"cache/veil/elan/toolchains/leanprover--lean4---v4.35.0/bin/{name}", "").chmod(0o700)
            launchers = [self.write(f"cache/veil/elan/bin/{name}", "") for name in ("elan", "lake", "lean")]
            for launcher in launchers:
                launcher.chmod(0o700)
            for launcher in launchers:
                launcher.chmod(0o600)
                with self.subTest(launcher=launcher.name), self.assertRaisesRegex(checks.CheckError, "launchers are missing"):
                    with checks.quint_workspace(self.root):
                        self.fail("broken launchers admitted a verification")
                launcher.chmod(0o700)
            with checks.quint_workspace(self.root) as (_, _, ready_env, _):
                for launcher in launchers:
                    found = shutil.which(launcher.name, path=ready_env["PATH"])
                    self.assertIsNotNone(found)
                    self.assertEqual(Path(found).resolve(), launcher.resolve())

    def test_quint_home_aliases_shell_and_path_metacharacters(self):
        safe = Path("/quint/cache+@,-")
        self.assertEqual(checks.quint_home(safe), safe)
        for name in ("has space", "has:colon", "has;semicolon", "a$(b)", "a'quote"):
            with self.subTest(name=name):
                self.assertIsNone(checks.QUINT_SHELL_PATH.fullmatch(f"/quint/{name}"))
                cache = self.root.resolve() / name
                cache.mkdir()
                home = checks.quint_home(cache)
                if home.is_symlink():
                    self.addCleanup(home.unlink)
                self.assertNotEqual(home, cache)
                self.assertEqual(home.resolve(), cache)
                self.assertIsNotNone(checks.QUINT_SHELL_PATH.fullmatch(str(home)))

    def test_parallel_veil_runs_protect_active_and_cached_checkers(self):
        home = self.root / "quint"
        checkers = home / "veil/workspace-test/.lake/quint_checkers"
        checkers.mkdir(parents=True)
        now = 1_800_000_000
        cached = {checkers / f"cached-{index}" for index in range(6)}
        for checker in cached:
            checker.mkdir()
            os.utime(checker, (now - 120, now - 120))
        active = checkers / "slow"
        started, waiting = Event(), Event()

        @contextmanager
        def open_workspace(*args, **kwargs):
            yield "fake-quint", home, {}, self.root

        def definedness(_quint, _root, _cwd, _env, _temporary, arguments, _reviews):
            if "next" in arguments:
                self.assertTrue(started.wait(5))

        lock_quint = checks.lock_quint

        def observe_lock(lock, mode):
            if started.is_set():
                with self.assertRaises(BlockingIOError):
                    checks.fcntl.flock(lock, mode | checks.fcntl.LOCK_NB)
                waiting.set()
            lock_quint(lock, mode)

        def fake_quint(argv, *args, **kwargs):
            self.assertEqual(argv[:2], ["fake-quint", "verify"])
            with (home / ".checkers.lock").open("a") as lock:
                with self.assertRaises(BlockingIOError):
                    checks.fcntl.flock(lock, checks.fcntl.LOCK_EX | checks.fcntl.LOCK_NB)
            if "slow" in argv:
                eviction_time = now
            else:
                # Quint checks age before evicting directories outside the four
                # newest. Advance its clock past a minute without a real delay.
                eviction_time = now + 61
            by_age = sorted(checkers.iterdir(), key=lambda path: path.stat().st_mtime, reverse=True)
            for checker in by_age[4:]:
                if eviction_time - checker.stat().st_mtime > 60:
                    checker.rmdir()
            if "slow" in argv:
                active.mkdir()
                os.utime(active, (now, now))
                started.set()
                self.assertTrue(waiting.wait(5))
            else:
                self.assertTrue(active.is_dir())
                os.utime(active, (eviction_time, eviction_time))
            argv[-1].write_text(json.dumps(dict(stage="verifying", status="ok", errors=[], exploredStates=2)))
            return 0, ""

        entry = {"spec": "specs/model.qnt"}
        with (patch.object(checks, "quint_workspace", side_effect=open_workspace),
              patch.object(checks, "check_model_definedness", side_effect=definedness),
              patch.object(checks, "lock_quint", side_effect=observe_lock),
              patch.object(checks, "run", side_effect=fake_quint),
              patch.object(checks, "time", return_value=now), redirect_stdout(io.StringIO()),
              ThreadPoolExecutor(max_workers=2) as pool):
            results = [pool.submit(checks.exhaustive_model, entry, "safe", module, self.root, self.root)
                       for module in ("slow", "next")]
            self.assertEqual([result.result(timeout=10) for result in results], ["ok", "ok"])
        self.assertEqual(set(checkers.iterdir()), cached | {active})
        for checker in checkers.iterdir():
            self.assertGreater(checker.stat().st_mtime, now + 61)

    def test_exhaustive_engine_uses_tlc_only_if_explicit(self):
        @contextmanager
        def workspace(*args, **kwargs):
            yield "quint", self.root, {}, self.root

        entry = {"spec": "specs/model.qnt", "invariant": "safe"}
        with (patch.object(checks, "quint_workspace", side_effect=workspace) as toolchain,
              patch.object(checks, "check_model_definedness") as definedness,
              patch.object(checks, "model_verdict", return_value="ok") as verdict,
              redirect_stdout(io.StringIO())):
            checks.exhaustive_model(entry, "safe", "model", self.root, self.root)
            self.assertIn("veil", verdict.call_args.args[1])
            self.assertEqual([call.kwargs for call in toolchain.call_args_list],
                             [{"need_veil": False}, {"need_veil": True}])
            toolchain.reset_mock()
            with self.assertRaises(checks.CheckError):
                checks.exhaustive_model(dict(entry, backend="tlc"), "safe", "model", self.root, self.root)
            toolchain.assert_not_called()
            checks.exhaustive_model(dict(entry, backend="tlc", reason="Test the explicit engine"),
                                    "safe", "model", self.root, self.root)
            self.assertEqual([call.kwargs for call in toolchain.call_args_list], [{"need_veil": False}] * 2)
            self.assertIn("tlc", verdict.call_args.args[1])
            self.assertIn("--server-endpoint", verdict.call_args.args[1])
            self.assertEqual(definedness.call_count, 2)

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
assert os.environ["KINKO_REPLAY_COVERAGE"] == ("0" if Path(".private-builds").exists() else "1")
if status:
    print("[violation] observed a different field")
raise SystemExit(status)
""")
        entry = {
            "spec": "specs/model.qnt", "adapter": adapter, "invariant": "safe",
            "traces": 1, "steps": 2,
        }
        run = checks.run
        quint = self.root / "pinned-quint"
        quint_home = self.root / "cache"

        @contextmanager
        def workspace(root, *, need_veil):
            self.assertEqual(root, self.root)
            self.assertFalse(need_veil)
            yield quint, quint_home, {"QUINT_HOME": str(quint_home)}, self.root

        def dispatch(argv, cwd, **kwargs):
            if argv[0] == quint:
                self.assertEqual(kwargs["env"], {"QUINT_HOME": str(quint_home)})
                self.assertIn("rust", argv)
                trace = Path(str(argv[argv.index("--out-itf") + 1]).replace("{seq}", "0"))
                trace.write_text('{"vars":["model::x"],"states":[{"model::x":1}]}')
            else:
                return run([sys.executable, *argv], cwd=cwd, **kwargs)

        with (patch.object(checks, "run", side_effect=dispatch),
              patch.object(checks, "quint_workspace", side_effect=workspace) as open_workspace,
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
            self.assertEqual(open_workspace.call_count, 4)
        self.assertIn("status = 0", original.read_text())

    def test_replay_only_builds_each_adapter_once_and_keeps_explicit_helpers(self):
        adapter = {"name": "named", "package": "replay/named"}
        benchmark = {"name": "extra", "build": ["echo", "unused"]}
        helper = {"name": "helper", "package": "tests/child_helper"}
        unnamed = {"adapter": "replay/unnamed", "traces": 1, "steps": 1}
        checked = {
            "helpers": {"programs": [helper], "uses": ["extra"]},
            "one": {"check": ["src"], "programs": [adapter, benchmark], "uses": ["helper"],
                    "replay": [dict(unnamed, adapter=adapter["package"]), unnamed]},
            "two": {"replay": [unnamed]},
        }
        programs = {program["name"]: (owner, program)
                    for owner, data in checked.items() for program in data.get("programs", [])}

        def build(entry, *args):
            return "/built/" + entry.get("package", entry.get("name", ""))

        def prepare(entry, root, directory):
            yield checks.Needs()
            return [directory / "trace"], None, "test-digest"

        def shard(adapter, binary, traces, cwd, env, directory, **kwargs):
            return checks.ReplayShard([binary], 0, "", "", False, False)

        for kinds, expected in (
            (["check", "replay"], [adapter, helper]),
            (["programs", "replay"], [adapter, helper, benchmark]),
        ):
            with (self.subTest(kinds=kinds), patch.object(checks, "build_program", side_effect=build) as built,
                  patch.object(checks, "validate_program"), patch.object(checks, "check_odin") as vet,
                  patch.object(checks, "prepare_replay", side_effect=prepare),
                  patch.object(checks, "replay_shard", side_effect=shard) as replay):
                self.assertEqual(checks.run_checks(checked, programs, kinds, False, jobs=1), 0)
            self.assertCountEqual([call.args[0] for call in built.call_args_list],
                                  [*expected, {"package": unnamed["adapter"]}])
            self.assertEqual([call.args[1] for call in replay.call_args_list],
                             ["/built/replay/named", "/built/replay/unnamed", "/built/replay/unnamed"])
            self.assertEqual(replay.call_args_list[0].args[4]["KINKO_TEST_HELPER"], "/built/tests/child_helper")
            self.assertEqual(replay.call_args_list[0].args[4]["KINKO_TEST_NAMED"], "/built/replay/named")
            if "check" in kinds:
                vet.assert_called_once_with("src", {"replay/named", "tests/child_helper"})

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
                                     os.environ.copy(), self.root, 2, count=6, coverage=coverage)

        with redirect_stdout(io.StringIO()) as log:
            shards("report")
        self.assertLess(log.getvalue().index("shard: 0.itf.json"),
                        log.getvalue().index("shard: 1.itf.json"))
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
                                         self.root, {}, self.root, 1, count=1)

    def test_replay_mutant_stops_another_running_shard_after_divergence(self):
        driver = self.write("cancel", f"#!{sys.executable}\n" + """\
from pathlib import Path
import sys
import time

trace = Path(sys.argv[1])
ready = trace.with_name("ready")
if trace.name == "fixed":
    raise SystemExit(0)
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
        traces = [self.write(name, "") for name in ("fixed", "slow", "mismatch")]
        session = checks.CheckRun(2)
        token = checks.ACTIVE_RUN.set(session)
        try:
            with redirect_stdout(io.StringIO()) as log:
                checks.run_replay_shards("replay/test", driver, traces, self.root,
                                         os.environ.copy(), self.root, 2, count=6)
            self.assertIn("exit -15", log.getvalue())
            self.assertIn("Shard stopped after another shard observed divergence", log.getvalue())
            self.assertFalse(session.children)
        finally:
            checks.ACTIVE_RUN.reset(token)

    def test_sanitizer_variants(self):
        self.write("VERSION", "0.1.11\n")
        entry = {"package": "src/kernel", "sanitize": ["address", "thread"]}
        for release, expected in ((False, ["-sanitize:address", "-sanitize:thread"]), (True, [])):
            with self.subTest(release=release), patch.object(checks, "run") as run:
                binary = self.write("build/kernel", "")
                run.side_effect = lambda argv, **kwargs: (
                    f"Odin output directory: {binary.parent}\n" if len(argv) > 1 else "Finished 1 test in 0s")
                checks.test_package(entry, release, {}, self.root)
            variants = [arg for call in run.call_args_list for arg in call.args[0]
                        if str(arg).startswith("-sanitize:")]
            self.assertEqual(variants, expected)
            self.assertEqual(run.call_count, 2 * (len(expected) + 1))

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
        binary = self.write("build/kernel", "")
        with patch.object(checks, "run", side_effect=[
                f"Odin output directory: {binary.parent}\n", "Finished 1 test in 0s"]) as run:
            checks.test_package({"package":"src/kernel","sanitize":["address","thread"],"threads":0},
                                True, {}, self.root)
        self.assertEqual(run.call_count, 2)
        build, execute = run.call_args_list
        argv = build.args[0]
        self.assertEqual(execute.args[0], [binary])
        self.assertIn("-o:speed", argv)
        self.assertIn("-define:KINKO_VERSION=0.1.11", argv)
        self.assertIn("-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", argv)
        self.assertFalse(any("sanitize" in str(arg) for arg in argv))
        self.assertTrue(build.kwargs["env"]["ODIN_BUILD_ROOT"].endswith("/release"))
        path = self.write("tests/checks/job.json", '{"id":"job"}')
        with patch.object(checks, "check_files", return_value=[path]), patch.object(
                checks, "load_check", return_value={"id":"job"}), patch.object(
                sys, "argv", ["package_checks.py","run","--all","--release","--only","lean"]):
            self.assertEqual(checks.main(), 1)


class Scheduler(PrivateTree):
    def test_compile_failure_does_not_skip_other_targets(self):
        with patch.object(checks, "run", side_effect=[checks.CheckError("native failed"), None, None]) as run:
            with self.assertRaisesRegex(checks.CheckError, "native failed"):
                checks.check_odin("src/kernel", set())
        self.assertEqual([call.args[0][-1] for call in run.call_args_list],
                         ["-target:darwin_arm64", "-target:linux_amd64", "-target:linux_arm64"])

    def test_compiler_targets_are_independent_of_host(self):
        expected = ["-target:darwin_arm64", "-target:linux_amd64", "-target:linux_arm64"]
        for name, machine in (("Darwin", "arm64"), ("Darwin", "x86_64"), ("Linux", "x86_64"), ("Linux", "aarch64")):
            with (self.subTest(name=name, machine=machine),
                  patch.object(checks.platform, "system", return_value=name),
                  patch.object(checks.platform, "machine", return_value=machine), patch.object(checks, "run") as run):
                checks.vet_odin("src", {"src"})
                self.assertEqual([call.args[0][-1] for call in run.call_args_list], expected)

    def test_scripts_share_the_helper_root_but_build_privately(self):
        helper = {"name": "helper", "package": "tests/child_helper"}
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

        def execute(_session, argv, _cwd, _env, _log, timeout=None):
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
                    if action == "stop replay":
                        session.collect(exited)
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
                        else:
                            session.stop_replay(stop)
                    self.assertEqual(live.wait(timeout=5), -signum)
                    self.assertEqual(any(call.args[0] == exited.pid for call in signals.call_args_list),
                                     action != "stop replay")
                finally:
                    if live.poll() is None:
                        live.kill()

    def test_interrupt_finds_descendant_groups_when_ps_is_denied(self):
        def list_processes(argv, **_):
            if argv[0] == "ps":
                raise PermissionError("sandbox denies ps")
            parent = int(argv[2])
            children = {10: "11\n12\n", 11: "13\n"}.get(parent, "")
            return subprocess.CompletedProcess(argv, 0 if children else 1, stdout=children)

        def group_of(pid):
            if pid == 12:
                raise ProcessLookupError("child exited")
            return {11: 20, 13: 30}[pid]

        with (patch("check_run.subprocess.run", side_effect=list_processes),
              patch("check_run.os.getpgid", side_effect=group_of),
              patch("check_run.os.getpgrp", return_value=99)):
            self.assertEqual(interrupt_groups({10}), {10, 20, 30})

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
    sys.exit(checks.run_checks({{'probe': {{'scripts': [{[sys.executable, str(command), str(child_pid)]!r}]}}}},
                               {{}}, ['scripts'], False, jobs=2))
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


class PhaseAdmission(PrivateTree):
    def test_resource_exclusion_and_light_work_passes_heavy_and_keychain_queue(self):
        session = checks.CheckRun(6)
        ready = [Event() for _ in range(4)]
        release = Event()
        keychain = checks.Needs(resources=frozenset({"keychain"}))
        disk = checks.Needs(resources=frozenset({"disk-image"}))

        def blocked(event=None):
            if event is not None:
                event.set()
            self.assertTrue(release.wait(5))

        def light():
            try:
                self.assertTrue(all(event.wait(2) for event in ready))
                with session.condition:
                    self.assertEqual((session.heavy, session.slots), (2, 5))
                    self.assertEqual(session.resources, {"keychain", "disk-image"})
            finally:
                release.set()

        for index in range(6):
            event = ready[index] if index < 2 else None
            session.submit((index,), f"heavy {index}", lambda event=event: blocked(event),
                           needs=checks.Needs(heavy=True))
            session.submit((6 + index,), f"keychain {index}",
                           lambda event=ready[2] if index == 0 else None: blocked(event), needs=keychain)
        session.submit((12,), "image", lambda: blocked(ready[3]), needs=disk)
        session.submit((13,), "light", light)
        self.assertTrue(all(item.state == "passed" for item in session.wait()))

    def test_veil_lock_order(self):
        session = checks.CheckRun(6)
        resource = checks.Needs(heavy=True, resources=frozenset({"veil"}))
        calls = []
        lock_file = self.root / ".checkers.lock"

        def script(name):
            with lock_file.open("a") as lock:
                checks.fcntl.flock(lock, checks.fcntl.LOCK_EX | checks.fcntl.LOCK_NB)
                calls.append(name)
                session.execute([sys.executable, "-c", "pass"], self.root, {}, print, timeout=2)

        started = time.monotonic()
        for index, name in enumerate(("Veil", "script 1", "script 2")):
            session.submit((index,), name, lambda name=name: script(name), needs=resource)
        outcome = session.wait()
        self.assertLess(time.monotonic() - started, 5)
        self.assertEqual(calls, ["Veil", "script 1", "script 2"])
        self.assertTrue(all(item.state == "passed" for item in outcome))

    def test_replay_group_completion_runs_once_and_leaves_threads_for_resources(self):
        session = checks.CheckRun(6)
        admitted = [Event(), Event()]
        finishes = []
        groups = []

        def shard():
            self.assertTrue(all(event.wait(2) for event in admitted))

        def finish(index, jobs):
            self.assertEqual(len(jobs), 6)
            self.assertTrue(all(job.state == "passed" for job in jobs))
            with self.assertRaisesRegex(checks.CheckError, "completion cannot"):
                session.execute([sys.executable, "-c", "pass"], self.root, {}, print)
            finishes.append(index)

        for index in range(6):
            group = session.group(f"group {index}", lambda jobs, index=index: finish(index, jobs))
            groups.append(group)
            for part in range(6):
                session.submit((index, part), f"shard {index}/{part}", shard, group=group)
        session.submit((6,), "lean", admitted[0].set, needs=checks.Needs(heavy=True))
        session.submit((7,), "keychain", admitted[1].set,
                       needs=checks.Needs(resources=frozenset({"keychain"})))
        self.assertTrue(all(item.state == "passed" for item in session.wait()))
        self.assertCountEqual(finishes, range(6))

    def test_phase_preserves_context_and_releases_resources_and_worker(self):
        variable = checks.ContextVar("test_context")
        session = checks.CheckRun(2)
        ready = Event()
        paths = []
        resource = checks.Needs(heavy=True, resources=frozenset({"veil"}))

        def holder():
            self.assertTrue(ready.wait(2))

        def work():
            with tempfile.TemporaryDirectory(dir=self.root) as path:
                paths.append(Path(path))
                variable.set("saved")
                ready.set()
                yield resource
                self.assertEqual(variable.get(), "saved")
                self.assertTrue(paths[0].is_dir())
                yield checks.Needs()
                self.assertEqual(variable.get(), "saved")
                self.assertTrue(paths[0].is_dir())

        session.submit((0,), "holder", holder, needs=resource)
        phased = session.submit((1,), "phased", work)
        self.assertTrue(all(item.state == "passed" for item in session.wait()))
        self.assertFalse(paths[0].exists())
        self.assertIn("veil", session.held)
        self.assertEqual(len(phased.commands), 0)

    def test_fallback_does_not_hold_simulator_slots_while_veil_waits(self):
        session = checks.CheckRun(3)
        compiled, light = Event(), Event()
        entry = {"spec": "model.qnt"}

        @contextmanager
        def workspace(*args, **kwargs):
            yield "quint", self.root, {}, self.root

        def inspect(*args, **kwargs):
            compiled.set()

        def holder():
            self.assertTrue(light.wait(3))

        session.submit((0,), "holds Veil", holder,
                       needs=checks.Needs(heavy=True, resources=frozenset({"veil"})))
        session.submit((1,), "falls back", lambda: checks.property_phases(
            entry, "model", "safe", self.root, self.root, witness=True, scheduled=True),
            needs=checks.Needs())
        session.submit((2,), "two-slot light", lambda: (self.assertTrue(compiled.wait(2)), light.set()),
                       needs=checks.Needs(2))
        with (patch.object(checks, "quint_workspace", side_effect=workspace),
              patch.object(checks, "model_verdict", return_value="ok"),
              patch.object(checks, "check_model_definedness", side_effect=inspect),
              patch.object(checks, "veil_verdict", return_value="violation")):
            self.assertTrue(all(item.state == "passed" for item in session.wait()))

    def test_under_reserved_command_fails_before_start(self):
        for workers in (1, 6):
            with self.subTest(workers=workers):
                session = checks.CheckRun(workers)
                job = session.submit((0,), ("job", "quint", "verify"), lambda: session.execute(
                    ["quint", "verify", "--backend", "veil"], self.root, {}, print))
                with patch.object(checks.subprocess, "Popen") as launch:
                    session.wait()
                launch.assert_not_called()
                self.assertIn("phase holds", str(job.error))

    def test_machine_runs_after_failure_and_slow_work(self):
        session = checks.CheckRun(6)
        failed, slow = Event(), Event()

        def fails():
            failed.set()
            raise checks.CheckError("expected failure")

        def benchmark():
            self.assertTrue(failed.is_set())
            self.assertTrue(slow.is_set())
            self.assertEqual(session.slots, 1)

        session.submit((0,), "fails", fails)
        machine = session.submit((1,), "quiet", benchmark,
                                 needs=checks.Needs(resources=frozenset({"machine"})))
        session.submit((2,), "slow", lambda: (self.assertTrue(failed.wait(2)), slow.set()))
        session.wait()
        self.assertEqual(machine.state, "passed")

    def test_program_dependencies_wait_without_threads_and_failure_skips_all(self):
        session = checks.CheckRun(3)
        released = Event()

        def build():
            self.assertTrue(released.wait(2))
            raise checks.CheckError("program failed")

        program = session.submit((0,), "program", build)
        tests = [session.submit((1, index), f"test {index}", lambda: self.fail("ran a dependent"),
                                after=(program,)) for index in range(10)]
        session.submit((2,), "light", released.set)
        session.wait()
        self.assertEqual(program.state, "failed")
        self.assertTrue(all(job.state == "skipped" and "not run: program" in str(job.error) for job in tests))

    def test_interrupt_during_child_start_and_quiet_phase(self):
        launch = subprocess.Popen
        for interrupt_at in ("start", "quiet"):
            with self.subTest(interrupt_at=interrupt_at):
                session = checks.CheckRun(2)
                started = Event()

                def start(argv, **kwargs):
                    child = launch(argv, **kwargs)
                    started.set()
                    os.kill(os.getpid(), signal.SIGINT)
                    return child

                def run():
                    session.execute([sys.executable, "-c", "import time; time.sleep(60)"],
                                    self.root, {}, print)

                if interrupt_at == "quiet":
                    session.submit((0,), "ordinary", lambda: None)
                    needs = checks.Needs(resources=frozenset({"machine"}))
                else:
                    needs = checks.Needs()
                session.submit((1,), interrupt_at, run, needs=needs)
                with patch.object(checks.subprocess, "Popen", side_effect=lambda argv, **kwargs:
                                  start(argv, **kwargs) if argv[0] == sys.executable else launch(argv, **kwargs)):
                    session.wait()
                self.assertTrue(started.is_set())
                self.assertTrue(session.stopped)
                self.assertFalse(session.children)

    def test_stopped_replay_cancels_waiting_shards_and_cleanup_runs(self):
        session = checks.CheckRun(1)
        stop = Event()
        private = self.root / "mutant"
        private.mkdir()
        group = session.group("replay", lambda _: private.rmdir())

        def first():
            session.stop_replay(stop)

        session.submit((0,), "reject", first, group=group, stop=stop)
        next_shard = session.submit((1,), "queued", lambda: self.fail("cancelled shard started"),
                                    group=group, stop=stop)
        session.wait()
        self.assertEqual((next_shard.state, next_shard.started), ("cancelled before start", 0))
        self.assertEqual(group.state, "passed")
        self.assertFalse(private.exists())
        self.assertFalse(session.children)

    def test_failed_preparation_and_mutant_build_skip_and_cleanup(self):
        for failed in ("trace preparation", "mutant build", "replay shard"):
            with self.subTest(failed=failed):
                session = checks.CheckRun(2)
                trace = self.write(failed + "/trace", "")
                private = self.write(failed + "/mutant", "")

                def finish(_members):
                    trace.unlink()
                    private.unlink()

                group = session.group("clean replay", finish)

                def work(label):
                    if label == failed:
                        raise checks.CheckError(failed)

                prep = session.submit((0,), "trace preparation", lambda: work("trace preparation"), group=group)
                build = session.submit((1,), "mutant build", lambda: work("mutant build"), after=(prep,), group=group)
                shard = session.submit((2,), "replay shard", lambda: work("replay shard"), after=(build,), group=group)
                session.wait()
                self.assertIn(shard.state, ("failed", "skipped"))
                self.assertIsNone(group.value)
                self.assertFalse(trace.exists())
                self.assertFalse(private.exists())

    def test_lock_wait_and_admission_are_separate(self):
        session = checks.CheckRun(3, heavy_limit=1)
        file = self.root / "file.lock"
        owner = file.open("a")
        self.addCleanup(owner.close)
        checks.fcntl.flock(owner, checks.fcntl.LOCK_EX)
        requesting, ready = Event(), Event()

        def locked():
            with file.open("a") as lock:
                requesting.set()
                checks.lock_quint(lock, checks.fcntl.LOCK_EX)
            session.execute([sys.executable, "-c", "pass"], self.root, {}, print)

        def holding():
            self.assertTrue(ready.wait(2))

        def free_first():
            ready.set()
            self.assertTrue(requesting.wait(2))
            checks.fcntl.flock(owner, checks.fcntl.LOCK_UN)

        heavy = checks.Needs(heavy=True)
        dependency = session.submit((0,), "dependency", lambda: None)
        session.submit((1,), "holds heavy", holding, needs=heavy)
        waiter = session.submit((2,), "waiter", locked, needs=heavy, after=(dependency,))
        session.submit((3,), "light", free_first)
        session.wait()
        self.assertEqual(waiter.state, "passed")
        self.assertGreater(waiter.dependency, 0)
        self.assertGreater(waiter.admission["heavy"], 0)
        self.assertGreater(waiter.commands[0]["lock"], 0)
        self.assertGreater(waiter.commands[0]["run"], 0)

    def test_interrupt_closes_suspended_phases_and_skips_waiters_and_machine(self):
        session = checks.CheckRun(1)
        private = self.root / "tree"

        def phase():
            private.mkdir()
            try:
                session.interrupt()
                yield checks.Needs()
                self.fail("resumed after interrupt")
            finally:
                private.rmdir()

        first = session.submit((0,), "phase", phase)
        dependent = session.submit((1,), "waiter", lambda: self.fail("waiter ran"), after=(first,))
        machine = session.submit((2,), "machine", lambda: self.fail("machine ran"),
                                 needs=checks.Needs(resources=frozenset({"machine"})))
        session.wait()
        self.assertTrue(session.stopped)
        self.assertFalse(private.exists())
        self.assertEqual([job.state for job in (first, dependent, machine)], ["skipped"] * 3)


class Inventory(PrivateTree):
    def test_registrations(self):
        for values in (dict(argv=[]), dict(argv=["x"], needs=[]), dict(argv=["x"], needs=["bad"]),
                       dict(argv=["x"], needs=["veil", "veil"]), dict(argv=["x"], slots=7),
                       dict(argv=["x"], slots=True), dict(argv=["x"], heavy=False),
                       dict(argv=["x"], shards=1), dict(argv=["x"], needs=["machine", "veil"]),
                       dict(argv=["x"], shards=True, needs=["veil"]), dict(argv=["x"], typo=True)):
            with self.subTest(values=values), self.assertRaises(checks.CheckError):
                checks.validate_script(values, self.root)
        for values, message in (
            (dict(argv=["python", "scripts/bench.py"]), "scripts/bench.py requires machine"),
            (dict(argv=["python", "tests/hdiutil/check.py"]), "tests/hdiutil requires disk-image"),
            (dict(argv=["python", "tests/differential.py", "--scenarios",
                        "tests/scenarios/archive/round-trip.json"]), "round-trip.json also requires keychain"),
            (dict(argv=["python", "tests/differential.py", "--scenarios=tests/scenarios/folder/archive-record.json"],
                  needs=["keychain"]), "archive-record.json also requires disk-image"),
        ):
            with self.subTest(values=values), self.assertRaisesRegex(checks.CheckError, message):
                checks.validate_script(values, ROOT)
        for values in (dict(), dict(package="src/kernel", build=["x"]),
                       dict(package="src/kernel", heavy=True), dict(build=["x", "--release"]),
                       dict(build=["x"], needs=["machine"])):
            with self.subTest(values=values), self.assertRaises(checks.CheckError):
                checks.validate_program(dict(name="test", **values), self.root)
        with self.assertRaises(checks.CheckError):
            checks.validate({"id": "job", "tests": [{"package": "src/kernel", "needs": ["machine"]}]},
                            Path("job.json"), self.root)

    def test_acceptance_does_not_cross_check_darwin_amd64(self):
        acceptance = checks.load_check(ROOT / "tests/checks/acceptance.json")
        for entry in acceptance["scripts"]:
            argv = checks.script_object(entry)["argv"]
            with self.subTest(argv=argv):
                self.assertNotIn("-target:darwin_amd64", argv)

    def test_actual_registered_resources_and_gate_shards(self):
        wanted = {
            "scripts/dev-e2e.sh": checks.Needs(resources=frozenset({"keychain"})),
            "tests/parity/secrets-shell/oracle_output.py": checks.Needs(resources=frozenset({"keychain"})),
            "tests/hdiutil/check.py": checks.Needs(resources=frozenset({"keychain", "disk-image"})),
            "tests/cli_differential.py": checks.Needs(2),
            "tests/test_package_checks.py": checks.Needs(),
            "tests/parity/archive/test_exchange.py": checks.Needs(),
            "tests/release_scripts.py": checks.Needs(heavy=True),
            "scripts/bench.py": checks.Needs(resources=frozenset({"machine"})),
            "tests/scenarios/admin": checks.Needs(resources=frozenset({"keychain"})),
            "tests/scenarios/archive": checks.Needs(resources=frozenset({"keychain"})),
            "scripts/build-helper.py": checks.Needs(heavy=True),
        }
        folder_reference = "tests/scenarios/folder/reference_check.py"
        wanted_folder = {
            ("tests/scenarios/folder/archive-record.json", "tests/scenarios/folder/records.json"):
                checks.Needs(resources=frozenset({"keychain", "disk-image"})),
            ("tests/scenarios/folder/malformed-records.json",):
                checks.Needs(resources=frozenset({"keychain"})),
        }
        gate = "tests/parity/cli/differential_gate.py"
        seen = {}
        seen_folder = {}
        covered = []
        for path in checks.check_files():
            for entry in checks.load_check(path).get("scripts", []):
                script = checks.script_object(entry)
                argv = script["argv"]
                if script.get("covered_by"):
                    self.assertEqual(script["covered_by"], "cli")
                    covered.append((path.stem, checks.covered_scenarios(argv, ROOT)))
                for index, argument in enumerate(argv):
                    if argument in wanted:
                        if argument in ("tests/test_package_checks.py", "tests/parity/archive/test_exchange.py"):
                            self.assertTrue(script["shards"])
                        self.assertNotIn(argument, seen)
                        seen[argument] = checks.registration_needs(script)
                    elif argument == folder_reference:
                        scenarios = tuple(argv[index + 1:])
                        self.assertNotIn(scenarios, seen_folder)
                        seen_folder[scenarios] = checks.registration_needs(script)
                    elif argument == gate:
                        self.assertTrue(script["shards"])
        self.assertEqual(seen, wanted)
        self.assertEqual(seen_folder, wanted_folder)
        result = subprocess.check_output([sys.executable, "-B", gate, "--list-shards"], cwd=ROOT, text=True)
        source = ROOT / "tests/scenarios"
        paths = checks.scenario_module().discover([source], recursive=True)
        expected = {path.relative_to(source).with_suffix("").as_posix() for path in paths}
        shards = {shard["id"]: shard for shard in checks.validate_shards(result)}
        self.assertEqual(set(shards), expected | {"parser-seed-11"})
        self.assertCountEqual([owner for owner, _ in covered],
                              ["admin", "archive", "bws", "folder", "folder", "harness", "sync-run"])
        for _, scenarios in covered:
            self.assertTrue(all(shards[name]["args"] == args for name, args in scenarios.items()))
        self.assertEqual(checks.registration_needs(shards["folder/malformed-records"]),
                         checks.Needs(resources=frozenset({"keychain"})))

    def test_scenario_needs_with_global_flags_and_preflight_precedence(self):
        need = checks.scenario_module().scenario_needs
        for args, case, step, keychain, expected in (
            (["init"], {}, {}, False, {"keychain"}),
            (["init"], {"KINKO_KEYCHAIN_PREFLIGHT": "off"}, {}, False, set()),
            (["init"], {"KINKO_KEYCHAIN_PREFLIGHT": "best-effort"}, {}, False, {"keychain"}),
            (["init"], {"KINKO_KEYCHAIN_PREFLIGHT": "off"}, {"KINKO_KEYCHAIN_PREFLIGHT": ""}, False, {"keychain"}),
            (["init"], {}, {"KINKO_KEYCHAIN_PREFLIGHT": "off"}, False, set()),
            (["init", "--keychain-preflight=off", "--keychain-preflight", "best-effort"], {}, {}, False, {"keychain"}),
            (["init", "--keychain-preflight", "off", "--", "--keychain-preflight=required"], {}, {}, False, set()),
            (["--path", "X", "folder", "unlock", "p"], {}, {}, False, {"disk-image"}),
            (["folder", "lock"], {}, {}, False, {"disk-image"}),
            (["--path", "unlock", "status"], {}, {}, False, set()),
            ([], {}, {}, True, {"keychain"}),
        ):
            with self.subTest(args=args, case=case, step=step):
                self.assertEqual(need(dict(steps=[dict(args=args, env=step)], env=case, keychain=keychain)),
                                 expected)

    def test_classification(self):
        for kind, argv, want in (
            ("lean", ["raven-lean", "prove"], checks.Needs(heavy=True)),
            ("lean", ["raven-ir", "check-lean"], checks.Needs()),
            ("quint", ["quint", "--version"], checks.Needs()),
            ("quint", ["quint", "veil", "status"], checks.Needs()),
            ("quint", ["quint", "run"], checks.Needs()),
            ("quint", ["quint", "test"], checks.Needs()),
            ("quint", ["quint", "compile"], checks.Needs()),
            ("quint", ["quint", "verify", "--backend", "veil"],
             checks.Needs(heavy=True, resources=frozenset({"veil"}))),
            ("quint", ["quint", "verify", "--backend", "tlc"], checks.Needs(heavy=True)),
            ("tests", ["python", "scripts/odin-build.py", "test", "-sanitize:thread"], checks.Needs(heavy=True)),
            ("tests", ["python", "scripts/odin-build.py", "build", "-sanitize:address"], checks.Needs()),
            ("programs", ["odin", "build", "-o:speed"], checks.Needs(heavy=True)),
        ):
            with self.subTest(argv=argv):
                self.assertEqual(checks.command_needs(kind, argv), want)

    def test_bad_shard_lists_and_command_failure(self):
        for value in ([], [{"id": "a", "args": []}] * 2, [{"id": "a", "args": [], "other": 1}],
                      [{"id": "a", "args": "x"}], [{"id": "a", "args": [], "heavy": 1}]):
            with self.subTest(value=value), self.assertRaises(checks.CheckError):
                checks.validate_shards(json.dumps(value))
        with self.assertRaises(ValueError):
            checks.validate_shards("bad JSON")
        entry = dict(argv=[sys.executable, "-c", "print('[]'); raise SystemExit(3)"], shards=True)
        with redirect_stdout(io.StringIO()), patch.object(sys, "stderr", new_callable=io.StringIO):
            self.assertEqual(checks.run_checks({"job": {"scripts": [entry]}}, {}, ["scripts"], False, jobs=2), 1)

    def test_shard_logs_and_effective_records_are_published(self):
        driver = self.write("sharded.py", """
import json
import sys
if sys.argv[1:] == ["--list-shards"]:
    print(json.dumps([dict(id="a", args=["a"]), dict(id="b", args=["b"])]))
else:
    print("output for " + sys.argv[1])
    print("[effective]", json.dumps(dict(shard=sys.argv[1])))
""")
        report = self.root / "shard-report.json"
        checks_data = {"job": {"scripts": [dict(argv=[sys.executable, str(driver.resolve())], shards=True)]}}
        with (patch.dict(os.environ, {"KINKO_CHECK_REPORT": str(report)}),
              redirect_stdout(io.StringIO()) as log):
            self.assertEqual(checks.run_checks(checks_data, {}, ["scripts"], False, jobs=6), 0)
        self.assertIn("output for a", log.getvalue())
        self.assertIn("output for b", log.getvalue())
        result, = json.loads(report.read_text())
        self.assertEqual({record["shard"] for record in result["effective"]}, {"a", "b"})
        for labels in ([label for _, label in result["longest"]], result["critical_path"][1]):
            self.assertTrue(labels)
            for label in labels:
                self.assertIn("{tmp}/", label)
                self.assertNotIn(str(driver.resolve()), label)

    def test_build_command_output_and_release_paths(self):
        root = self.root / "output"
        root.mkdir()
        exe = self.write("output/exe", "test")
        exe.chmod(0o700)
        plain = self.write("output/plain", "test")
        outside = self.write("outside", "test")
        outside.chmod(0o700)
        link = root / "link"
        link.symlink_to(outside)
        entry = dict(name="helper", build=[sys.executable, "-c", "pass"], heavy=True)
        env = dict(ODIN_BUILD_ROOT=str(root))
        for output in ("", f"Program: {exe}\nProgram: {exe}\n", "Program: relative\n",
                       f"Program: {root / 'missing'}\n", f"Program: {root}\n",
                       f"Program: {plain}\n", f"Program: {link}\n"):
            with self.subTest(output=output), patch.object(checks, "run", return_value=output):
                with self.assertRaises((checks.CheckError, OSError)):
                    checks.build_program(entry, self.root, env=env)
        with patch.object(checks, "run", side_effect=checks.CheckError("got exit 1")):
            with self.assertRaisesRegex(checks.CheckError, "exit 1"):
                checks.build_program(entry, self.root, env=env)

        def build(argv, *, cwd, env, **_kwargs):
            self.assertEqual(argv[-1], "--release")
            self.assertEqual(Path(env["ODIN_BUILD_ROOT"]).name, "release")
            path = Path(env["ODIN_BUILD_ROOT"]) / "helper"
            path.parent.mkdir(parents=True, exist_ok=True)
            path.touch(mode=0o700)
            return f"progress\nProgram: {path}\n"

        with (patch.object(checks, "run", side_effect=build),
              patch.object(checks, "validate_program"),
              patch.object(checks, "program_index", return_value={"helper": ("job", entry)}),
              patch.dict(os.environ, env),
              patch.object(sys, "argv", ["package_checks.py", "program", "helper", "--release"]),
              redirect_stdout(io.StringIO()) as output):
            os.environ.pop("KINKO_CHECK_PROGRAM_ROOT", None)
            self.assertEqual(checks.main(), 0)
            self.assertEqual(output.getvalue().splitlines(), [str((root / "release/helper").resolve())])
            self.assertEqual(checks.run_checks({"job": {"programs": [entry]}},
                                               {"helper": ("job", entry)}, ["programs"], True, jobs=2), 0)
        self.assertNotEqual(checks.build_identity(entry, self.root, True, env),
                            checks.build_identity(entry, self.root, False, env))

    def test_build_identity_uses_flags_and_output_roots(self):
        self.write("VERSION", "0.1.11\n")
        source = {"package": "src/kernel"}
        env = dict(ODIN_BUILD_ROOT=str(self.root / "output"))
        normal = checks.build_identity(source, self.root, False, env)
        equivalent = checks.build_identity({"package": "src/../src/kernel"}, self.root, False, env)
        self.assertEqual(normal, equivalent)
        with patch.object(checks, "build_flags", return_value=["-o:none", "-sanitize:thread"]):
            self.assertNotEqual(normal, checks.build_identity(source, self.root, False, env))
        self.assertNotEqual(normal, checks.build_identity(source, self.root, True, env))
        self.assertNotEqual(normal, checks.build_identity(source, self.root, False,
                                                          dict(ODIN_BUILD_ROOT=str(self.root / "private"))))

    def test_trace_partition_and_digest_detect_regression_trace_changes(self):
        traces = [self.write(f"trace-{i}", json.dumps({"states": [{"n": i}]})) for i in range(13)]
        parts = checks.replay_partitions(traces, 6)
        self.assertEqual(parts, [traces[i::6] for i in range(6)])
        for jobs in (1, 2, 6):
            session = checks.CheckRun(jobs)
            jobs_done = [session.submit((i,), str(i), lambda part=part: part) for i, part in enumerate(parts)]
            session.wait()
            self.assertEqual([job.result() for job in jobs_done], parts)
        with self.assertRaises(checks.CheckError):
            checks.replay_partitions([*traces, traces[-1]], 6)
        self.assertNotEqual(checks.trace_digest(traces), checks.trace_digest(traces[:-1]))
        with patch.object(checks, "run", side_effect=checks.CheckError("timeout")):
            with self.assertRaises(checks.CheckError):
                checks.replay_shard("replay/test", "test", traces, self.root, {}, self.root)
        for status in (2, -signal.SIGSEGV, 124, 1):
            with patch.object(checks, "run", return_value=(status, "failed to decode")):
                result = checks.replay_shard("replay/test", "test", traces, self.root, {}, self.root)
                with self.assertRaises(checks.CheckError):
                    checks.replay_results([result], None, "test")

    def test_test_counts_and_reports(self):
        self.assertEqual(checks.test_count("Finished 1 test in 0 seconds"), 1)
        self.assertEqual(checks.test_count("Finished 2 tests in 0 seconds"), 2)
        for output in ("", "Finished 0 tests in 0 seconds",
                       "Finished 1 test in 0 seconds\nFinished 2 tests in 0 seconds"):
            with self.assertRaises(checks.CheckError):
                checks.test_count(output)
        with self.assertRaises(checks.CheckError):
            checks.model_test_names(dict(stage="testing", passed=[]))
        self.assertEqual(checks.model_test_names(dict(stage="testing", errors=[], failed=[], ignored=[], passed=["b", "a"])), ["a", "b"])

    def test_failed_program_is_reported_and_dependent_never_runs(self):
        report = self.root / "failed-program.json"
        entry = dict(name="helper", build=[sys.executable, "-c", "raise SystemExit(8)"])
        dependent = dict(argv=[sys.executable, "-c", "raise AssertionError('dependent ran')"])
        checked = {"job": {"programs": [entry], "scripts": [dependent]}}
        with (patch.dict(os.environ, {"KINKO_CHECK_REPORT": str(report)}),
              redirect_stdout(io.StringIO()), patch.object(sys, "stderr", new_callable=io.StringIO)):
            self.assertEqual(checks.run_checks(checked, {"helper": ("job", entry)}, ["scripts"], False, jobs=6), 1)
        result, = json.loads(report.read_text())
        self.assertEqual(result["exit"], 1)
        self.assertEqual([command["exit"] for command in result["commands"]], [8])
        self.assertEqual([job["state"] for job in result["outcomes"]], ["failed", "skipped"])
        self.assertIn("not run: job programs helper", result["failures"][1])

    def test_effective_lines_must_be_json_objects(self):
        for bad in ("bad", "[]", '{"count": NaN}'):
            script = [sys.executable, "-c", f"print({('[effective] ' + bad)!r})"]
            with (self.subTest(bad=bad), redirect_stdout(io.StringIO()),
                  patch.object(sys, "stderr", new_callable=io.StringIO)):
                self.assertEqual(checks.run_checks({"job": {"scripts": [script]}}, {},
                                                   ["scripts"], False, jobs=1), 1)

    def test_reports_compare_exact_inventory_and_tree(self):
        baseline = dict(schema=1, platform="test", tree="same", effective=[dict(kind="check")],
                        elapsed=1, jobs=1, load={},
            exit=0, tree_changed=False)
        left = self.write("left.json", json.dumps([baseline]))
        for changed in (
            dict(tree="other"), dict(exit=1), dict(tree_changed=True), dict(schema=2),
            dict(effective=[*baseline["effective"], baseline["effective"][0]]),
            dict(effective=[]),
        ):
            right = self.write("right.json", json.dumps([dict(baseline, **changed)]))
            with self.subTest(changed=changed), redirect_stdout(io.StringIO()):
                self.assertEqual(checks.compare_reports(left, right), 1)
        right = self.write("right.json", json.dumps([dict(baseline, elapsed=2, jobs=6)]))
        with redirect_stdout(io.StringIO()):
            self.assertEqual(checks.compare_reports(left, right), 0)

    def test_reports_compare_runner_model_and_replay_records(self):
        sync_plan = checks.load_check(ROOT / "tests/checks/sync-plan.json")
        vault = checks.load_check(ROOT / "tests/checks/vault.json")
        sync_model = next(entry for entry in sync_plan["quint"] if entry["spec"] == "specs/sync_plan.qnt")
        vault_replay = next(entry for entry in vault["replay"] if entry["adapter"] == "replay/vault_lock")
        model = {key: value for key, value in sync_model.items()
                 if key not in ("witnesses", "mutants")}
        fixed = vault_replay["fixed"][0]
        replay = dict(vault_replay, traces=1, fixed=[fixed], mutants=[])
        codegen = f"{replay['adapter']}/raven.model.json"
        repo = self.root / "inventory"
        (repo / ".raven").mkdir(parents=True)
        subprocess.run(["git", "init", "-q", repo], check=True, capture_output=True)
        self.write("inventory/VERSION", (ROOT / "VERSION").read_text())
        # Vary codegen availability while keeping the tree digest identical.
        self.write("inventory/.gitignore", codegen + "\n")
        manifest = self.write(f"inventory/{codegen}", (ROOT / codegen).read_text())
        self.write(f"inventory/{fixed}", (ROOT / fixed).read_text())
        generated = {"vars": ["x"], "states": [{"x": 123}]}

        @contextmanager
        def workspace(root, *, need_veil):
            self.assertEqual(root, repo)
            self.assertFalse(need_veil)
            with tempfile.TemporaryDirectory(dir=self.root) as temporary:
                yield "quint", self.root, {}, Path(temporary)

        def fake_run(argv, cwd, env=None, **kwargs):
            self.assertEqual(cwd, repo)
            if argv[1] == "test":
                argv[argv.index("--out") + 1].write_text(json.dumps(
                    dict(stage="testing", passed=["regression"], errors=[], ignored=[], failed=[])))
            elif argv[1] == "run":
                template = argv[argv.index("--out-itf") + 1]
                template.with_name(template.name.replace("{seq}", "0")).write_text(json.dumps(generated))
            elif argv[0] == "adapter":
                return 0, '[replay coverage] {"example": true}'
            else:
                self.assertIn(argv[1], ("check-quint", "check-codegen"))

        def report(name, quint, replay_entry, jobs):
            path = self.root / f"{name}.json"
            registered = {"sync-plan": {"quint": [quint]}, "vault": {"replay": [replay_entry]}}
            with (patch.dict(os.environ, {"KINKO_CHECK_REPORT": str(path),
                                          "ODIN_BUILD_ROOT": str(self.root / "build")}),
                  redirect_stdout(io.StringIO())):
                self.assertEqual(checks.run_checks(registered, {}, ["quint", "replay"], False, jobs=jobs), 0)
            return path

        with (patch.object(checks, "ROOT", repo), patch.object(checks, "run", side_effect=fake_run),
              patch.object(checks, "quint_workspace", side_effect=workspace),
              patch.object(checks, "build_program", return_value="adapter"),
              patch.object(checks, "model_property_work", return_value=None)):
            full = report("full", model, replay, jobs=1)
            same = report("same", model, replay, jobs=6)
            without = {
                "freshness": report("freshness", dict(model, extracted=[]), replay, jobs=6),
                "model tests": report("model-tests", dict(model, tests=[]), replay, jobs=6),
                "fixed trace": report("fixed-trace", model, dict(replay, fixed=[]), jobs=6),
            }
            manifest.unlink()
            without["codegen"] = report("codegen", model, replay, jobs=6)

        with redirect_stdout(io.StringIO()):
            self.assertEqual(checks.compare_reports(full, same), 0)
        for name, path in without.items():
            with self.subTest(omitted=name), redirect_stdout(io.StringIO()) as output:
                self.assertEqual(checks.compare_reports(full, path), 1)
                self.assertIn("effective differs", output.getvalue())
                self.assertNotIn("tree differs", output.getvalue())

        full_data, = json.loads(full.read_text())
        no_fixed_data, = json.loads(without["fixed trace"].read_text())
        original, = (record for record in full_data["effective"] if record["kind"] == "replay")
        no_fixed, = (record for record in no_fixed_data["effective"] if record["kind"] == "replay")
        self.assertEqual(original["fixed"], 1)
        self.assertEqual(no_fixed["fixed"], 0)
        self.assertNotEqual(original["trace_digest"], no_fixed["trace_digest"])

    def test_longest_jobs_and_dependency_chain_use_time_held(self):
        session = checks.CheckRun(2)
        phased = session.submit((0,), ("job", "scripts", "phased"), lambda: None)
        dependent = session.submit((1,), ("job", "scripts", "dependent"), lambda: None, after=(phased,))
        for job, start, end, held in ((phased, 1, 100, (2, 3)), (dependent, 110, 117, (7,))):
            job.state = "passed"
            job.started = session.started + start
            job.ended = session.started + end
            job.phases = [dict(held=duration) for duration in held]
        with redirect_stdout(io.StringIO()):
            result = checks.describe_run(session, [phased, dependent], 117, self.root)
        self.assertEqual(result["longest"], [(7, str(dependent)), (5, str(phased))])
        self.assertEqual(result["critical_path"], (12, [str(phased), str(dependent)]))

    def test_tree_digest_tracks_links_submodules_index_and_exec_bit(self):
        root = self.root / "git"
        root.mkdir()

        def git(path, *args):
            subprocess.run(["git", "-c", "user.email=checks@example.invalid", "-c", "user.name=Test",
                            "-c", "commit.gpgSign=false", "-C", path, *args],
                           check=True, capture_output=True)

        git(root, "init")
        sub = root / "sub"
        sub.mkdir()
        git(sub, "init")
        source = sub / "tracked"
        source.write_text("1")
        git(sub, "add", "tracked")
        git(sub, "commit", "-m", "submodule fixture")
        file = root / "file"
        file.touch()
        (root / "link").symlink_to(sub, target_is_directory=True)
        (root / "dangling").symlink_to("missing")
        git(root, "add", "file", "link", "dangling", "sub")
        signatures = [checks.tree_digest(root)]
        for text in ("2", "3"):
            source.write_text(text)
            signatures.append(checks.tree_digest(root))
        shutil.rmtree(sub / ".git")
        signatures.append(checks.tree_digest(root))
        file.chmod(0o700)
        signatures.append(checks.tree_digest(root))
        file.unlink()
        signatures.append(checks.tree_digest(root))
        self.assertEqual(len(set(signatures)), len(signatures))

    def test_report_path_accepts_raven_and_refuses_checkout(self):
        with self.assertRaises(checks.CheckError):
            checks.report_path(str(ROOT / "report.json"), ROOT)
        report = checks.report_path(str(ROOT / ".raven/report.json"), ROOT)
        self.assertFalse(report.is_relative_to(ROOT))
        self.assertEqual(report.name, "report.json")

    def test_same_effective_records_and_failure_order_for_all_worker_counts(self):
        scripts = [[sys.executable, "-c", f"import time; time.sleep({(3-i)/300}); "
                    f"print('[effective] {{\"i\": {i}}}'); raise SystemExit({1 if i % 2 else 0})"]
                   for i in range(4)]
        reports = []
        for jobs in (1, 2, 6):
            path = self.root / f"reports-{jobs}.json"
            with (patch.dict(os.environ, {"KINKO_CHECK_REPORT": str(path)}),
                  redirect_stdout(io.StringIO()), patch.object(sys, "stderr", new_callable=io.StringIO)):
                self.assertEqual(checks.run_checks({"job": {"scripts": scripts}}, {}, ["scripts"],
                                                  False, jobs=jobs), 1)
            reports.append(json.loads(path.read_text())[0])
        for report in reports[1:]:
            self.assertEqual(report["effective"], reports[0]["effective"])
            self.assertEqual(report["failures"], reports[0]["failures"])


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
            ("src/cli/other_linux.odin", 'package cli\nimport '+chr(96)+'../kernel'+chr(96)+'\n', "forbidden import"),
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


class IterationThreeCoverage(PrivateTree):
    def exchange(self):
        checks.scenario_module()  # Adds tests/ for the exchange module's oracle import.
        spec = importlib.util.spec_from_file_location(
            "archive_exchange", ROOT / "tests/parity/archive/test_exchange.py")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        return module

    def test_archive_parts_are_complete(self):
        exchange = self.exchange()
        _, distinct, order = exchange.corpus_inputs()
        parts = exchange.parts(6)
        self.assertEqual([len(part) for part in parts], [527, 527, 527, 526, 526, 526])
        masks = list(map(set, parts))
        self.assertEqual([sum(i in mask for i in order) for mask in masks],
                         [10011, 10010, 10009, 9989, 9991, 9990])
        for broken in (parts[:-1], [*parts[:-1], parts[0]], [parts[0][:-1], *parts[1:]]):
            with self.assertRaises(AssertionError):
                exchange.validate_parts(broken, 6, len(distinct), order)

    def test_archive_listing_in_both_modes(self):
        exchange = self.exchange()
        for mode, corpus in (("", [f"corpus-{index}" for index in range(1, 7)]), ("vectors", ["corpus"])):
            with (patch.dict(os.environ, {"KINKO_CI_ORACLE_MODE": mode}),
                  redirect_stdout(io.StringIO()) as out):
                exchange.main(["--list-shards"])
            self.assertEqual([shard["id"] for shard in checks.validate_shards(out.getvalue())],
                             ["interchange", *corpus])

    def test_archive_vector_shards_without_oracle(self):
        exchange = self.exchange()
        oracle = exchange.oracle
        peer = self.write("archive-peer", "")
        diagnostic = b"unexpected archive entry name: kinko-backup/example"
        frame = struct.pack("<II", 11, len(diagnostic)) + diagnostic
        vector, distinct, order = exchange.corpus_inputs()
        vector["sha256"] = exchange.hashlib.sha256(frame * len(distinct)).hexdigest()

        def run_peer(root, program, args, **kwargs):
            self.assertEqual(program, peer)
            match args[0]:
                case "restore":
                    self.assertTrue(Path(args[-1]).is_file())
                    return Mock(code=0)
                case "backup":
                    folder = Path(args[-1])
                    folder.mkdir()
                    backup = folder / "kinko-backup-fixture.zip"
                    shutil.copyfile(root.path / "go-fixture.zip", backup)
                    return Mock(code=0, stdout=os.fsencode(backup.name), stderr=b"")
                case "make-corpus-base":
                    Path(args[-1]).write_bytes(b"fresh")
                    return Mock(code=0)
                case "check-corpus":
                    data = Path(args[-1]).read_bytes()
                    if data == struct.pack("<I", 5) + b"fresh":
                        return Mock(code=0, stdout=frame)
                    expected = b"".join(struct.pack("<I", len(distinct[i])) + distinct[i] for i in order)
                    self.assertEqual(data, expected)
                    return Mock(code=0, stdout=frame * len(order))
                case _:
                    self.fail(f"unexpected peer command: {args[0]}")

        with (patch.dict(os.environ, {"KINKO_CI_ORACLE_MODE": "vectors",
                                      "KINKO_TEST_ARCHIVE_PEER": str(peer)}),
              patch.multiple(oracle, ORACLE=self.root / "no-guard", ORACLE_BIN=self.root / "no-binary"),
              patch.object(oracle, "unguarded_oracle", side_effect=AssertionError("started an oracle")),
              patch.object(oracle.Root, "run", autospec=True, side_effect=run_peer) as run,
              patch.object(exchange, "corpus_inputs", return_value=(vector, distinct, order))):
            for argv, omissions, commands in (
                (["--interchange"], ["2 live Go locked-vault archive interchange directions",
                                     "1 live Go fresh archive base comparisons"],
                 ["restore", "backup", "make-corpus-base", "check-corpus"]),
                (["--corpus", "all"], ["3159 live Go malformed archive comparisons"], ["check-corpus"]),
            ):
                run.reset_mock()
                with self.subTest(argv=argv), redirect_stdout(io.StringIO()) as out:
                    exchange.main(argv)
                self.assertEqual([line for line in out.getvalue().splitlines() if "omitted" in line],
                                 [f"CI vector mode omitted {label}" for label in omissions])
                self.assertEqual([call.args[2][0] for call in run.call_args_list], commands)
            run.reset_mock()
            with redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as stopped:
                exchange.main(["--corpus", "3"])
            self.assertEqual(stopped.exception.code, 2)
            run.assert_not_called()

    def test_replay_shard_counts_and_single_hit(self):
        traces = list(range(67))
        for count in (1, 6, 13, 64):
            parts = checks.replay_partitions(traces, count)
            self.assertEqual(parts, [traces[i::count] for i in range(count)])
        admin = checks.load_check(ROOT / "tests/checks/admin.json")["replay"][0]
        self.assertEqual(checks.shard_count(admin), 13)
        parts = checks.replay_partitions(traces[:13], admin["shards"])
        self.assertEqual(parts, [[i] for i in range(13)])
        self.assertEqual(checks.replay_partitions(traces[:2], 64), [[0], [1]])
        outputs = ['[replay coverage] {"hit": false}'] * 12 + ['[replay coverage] {"hit": true}']
        self.assertEqual(checks.joined_replay_coverage(outputs), ["hit"])
        with self.assertRaises(checks.CheckError):
            checks.joined_replay_coverage(outputs[:-1])

        entry = dict(spec="specs/model.qnt", adapter="replay/test", invariant="safe", traces=13, steps=1)
        for bad in (dict(coverage="sharded", shards=0), dict(coverage="sharded", shards=65),
                    dict(coverage="sharded", shards=True), dict(shards=6)):
            with self.subTest(bad=bad), self.assertRaises(checks.CheckError):
                checks.validate_model("replay", dict(entry, **bad), self.root)

    def test_mutant_shards_start_with_fixed_and_keep_all_offered_traces(self):
        traces = [self.write(name, json.dumps({"states": [{"name": name}]}))
                  for name in ("fixed", "generated-1", "generated-2")]
        mutant = {"file": "replay/test/input.odin", "find": "x", "replace": "y"}
        checked = {"model": {"replay": [dict(adapter="replay/test", traces=2, steps=1,
                                            fixed=["fixed"], mutants=[mutant])]}}
        for statuses in ((1, 0, 0), (0, 0, 1), (0, 0, 0), (2, 0, 1), (-signal.SIGSEGV, 0, 1), (124, 0, 1)):
            with self.subTest(statuses=statuses):
                session = checks.CheckRun(3)
                started = []
                directory = self.root / "private"
                directory.mkdir()

                @contextmanager
                def private(_):
                    try:
                        yield directory
                    finally:
                        directory.rmdir()

                def prepare(*args):
                    yield checks.Needs()
                    return traces, None, checks.trace_digest(traces)

                def adapter(argv, **kwargs):
                    if argv[0] == "original":
                        return 0, ""
                    index = traces.index(argv[1])
                    started.append(index)
                    return statuses[index], "[violation] divergence" if statuses[index] == 1 else ""

                with (patch.object(checks, "private_tree", side_effect=private),
                      patch.object(checks, "change"), patch.object(checks, "prepare_replay", side_effect=prepare),
                      patch.object(checks, "build_program", side_effect=["original", "mutant"]),
                      patch.object(checks, "run", side_effect=adapter), redirect_stdout(io.StringIO())):
                    checks.schedule_checks(session, checked, {}, ["replay"], False, False, {}, self.root)
                    outcomes = session.wait()

                self.assertFalse(directory.exists())
                self.assertEqual(started[0], 0)
                result, = [item for item in outcomes if str(item).endswith("mutant 2 result")]
                if statuses in ((1, 0, 0), (0, 0, 1)):
                    self.assertEqual(result.state, "passed")
                    self.assertEqual(result.value["trace_digest"], checks.trace_digest(traces))
                else:
                    self.assertEqual(result.state, "failed")
                if statuses[0] == 1:
                    self.assertEqual(started, [0])
                    waiting = [item for item in outcomes if str(item).endswith(("mutant 2 shard 2", "mutant 2 shard 3"))]
                    self.assertEqual(len(waiting), 2)
                    for item in waiting:
                        self.assertEqual(item.state, "cancelled before start")
                        self.assertEqual(item.phases, [])
                elif statuses[-1] == 0:
                    self.assertCountEqual(started, [0, 1, 2])
                else:
                    self.assertIn(2, started)

    def test_holds_after_exact_replacement_and_definedness(self):
        (self.root / ".raven").mkdir()
        entry = dict(spec="specs/model.qnt", invariant="safe")
        hold = dict(find="x", replace="changed", property="depends")
        for bad in ([], [dict(hold, extra=True)]):
            with self.assertRaises(checks.CheckError):
                checks.validate_model("quint", dict(entry, holds=bad), self.root)
        checks.validate_model("quint", dict(entry, holds=[hold]), self.root)

        @contextmanager
        def workspace(*args, **kwargs):
            yield "quint", self.root, {}, self.root

        def definedness(quint, root, cwd, *args):
            self.assertEqual((cwd / entry["spec"]).read_text(), "changed")
            checks.DEFINEDNESS.set("review")

        for original, verdict, passed in (("x", "ok", True), ("x", "violation", False), ("xx", "ok", False)):
            self.write(entry["spec"], original)
            run = checks.CheckRun(1)
            job = run.submit((0,), ("model", "quint", "holds"), lambda: checks.model_property_work(
                entry, self.root, hold["property"], mutant=hold))
            with (patch.object(checks, "quint_workspace", side_effect=workspace),
                  patch.object(checks, "check_model_definedness", side_effect=definedness) as review,
                  patch.object(checks, "veil_verdict", return_value=verdict) as verify,
                  redirect_stdout(io.StringIO())):
                run.wait()
            self.assertEqual(job.state, "passed" if passed else "failed")
            self.assertEqual(review.call_count, int(original == "x"))
            self.assertEqual(verify.call_count, int(original == "x"))
            if passed:
                record, = job.effective
                self.assertEqual(record["mutant"], checks.digest(hold))
                self.assertEqual(record["definedness"], "review")
                self.assertEqual(record["verdict"], "ok")

    def test_covered_scripts_require_successful_complete_listing(self):
        scenario = "tests/scenarios/admin"
        argv = ["python", "-B", "tests/differential.py", "--scenarios", scenario, "--reference-only"]
        script = dict(argv=argv, needs=["keychain"], covered_by="cli")
        gate = dict(argv=["python", "-B", checks.DIFFERENTIAL_GATE], shards=True)
        expected = checks.covered_scenarios(argv, ROOT)
        complete = [dict(id=name, args=args) for name, args in expected.items()]
        for listing, include_gate, state in ((complete, True, "passed"), (complete[1:], True, "failed"),
                                              (None, True, "skipped"), (None, False, "passed")):
            with self.subTest(state=state, include_gate=include_gate):
                checked = {"admin": {"scripts": [script]}}
                if include_gate:
                    checked["cli"] = {"scripts": [gate]}
                started = []

                def run(args, *unused, **kwargs):
                    if args[-1] == "--list-shards":
                        if listing is None:
                            raise checks.CheckError("listing failed")
                        return json.dumps(listing or [{"id": "unrelated", "args": []}])
                    started.append(args)
                    return ""

                session = checks.CheckRun(2)
                with patch.object(checks, "run", side_effect=run), redirect_stdout(io.StringIO()):
                    checks.schedule_checks(session, checked, {}, ["scripts"], False, False, {}, self.root)
                    session.wait()
                job, = [job for job in session.items if job.label[0] == "admin"]
                self.assertEqual(job.state, state)
                self.assertEqual(argv in started, not include_gate)
                if state == "passed" and include_gate:
                    self.assertEqual(job.effective, [dict(kind="scripts", argv=argv, covered_by="cli")])
        with self.assertRaises(checks.CheckError):
            checks.validate_script(dict(argv=["python", "test.py"], covered_by="cli"), self.root)

    def test_parts_cover_the_suite_once(self):
        suite = unittest.defaultTestLoader.loadTestsFromModule(sys.modules[__name__])
        parts = test_parts(suite)
        all_tests = [test.id().split(".", 1)[1] for test in flatten(suite)]
        self.assertCountEqual([test for part in parts.values() for test in part], all_tests)
        self.assertEqual(checks.validate_shards(json.dumps(parts_listing())), parts_listing())
        with patch(f"{__name__}.VEIL_TESTS", LEAN_TESTS), self.assertRaises(checks.CheckError):
            test_parts(suite)
        with patch(f"{__name__}.VEIL_TESTS", {"missing"}), self.assertRaises(checks.CheckError):
            test_parts(suite)

    def test_sharded_registration_rejects_overlapping_labels(self):
        sharded = dict(argv=["python", "test.py"], shards=True)
        file = self.root / "tests/checks/a.json"
        for scripts in ([sharded, ["python", "test.py", "--other"]], [sharded, dict(sharded)],
                        [dict(sharded, heavy=True)], [dict(sharded, slots=1)]):
            with self.subTest(scripts=scripts), self.assertRaises(checks.CheckError):
                checks.validate(dict(id="a", scripts=scripts), file, self.root)


class RunnerProofs(PrivateTree):
    def test_theorem_end_removes_only_following_declaration_prefixes(self):
        body = "theorem first : True := by\n  trivial"
        for tail in ("", "\nend", "\n/-- doc -/\ntheorem next : True := by trivial",
                     "\n/-- doc\n   text -/\ntheorem next : True := by trivial",
                     "\n/- outer /- nested -/ more\n-/\ntheorem next : True := by trivial",
                     "\n@[simp]\ntheorem next : True := by trivial",
                     "\nset_option linter.unusedSimpArgs false in\ntheorem next : True := by trivial",
                     "\n-- extra\n\n/- outer /- nested -/ -/\nset_option linter.unusedSimpArgs false in"
                     "\n/-- desc -/\n@[simp]\ntheorem next : True := by trivial",
                     "\nopen Nat in\nomit x in\ninclude y in\nattribute simp foo in"
                     "\ntheorem next : True := by trivial"):
            with self.subTest(tail=tail):
                path = self.write("proofs/Test.lean", body + tail)
                self.assertEqual(checks.cut_proof(path, "first"), (1, 3))
                self.assertEqual(path.read_text(), body + "\n")
        path = self.write("proofs/Test.lean", body + " /- inline -/\ntheorem next : True := by trivial")
        self.assertEqual(checks.cut_proof(path, "first"), (1, 3))
        self.assertEqual(path.read_text(), body + " /- inline -/\n")

    def test_every_registered_mutant_cuts_to_a_proof_line(self):
        proof = self.root / "proofs/Test.lean"
        mutants = 0
        for path in checks.check_files():
            for entry in checks.load_check(path).get("lean", []):
                source = (ROOT / entry["proof"]).read_bytes()
                for mutant in entry.get("mutants", []):
                    mutants += 1
                    proof.write_bytes(source)
                    checks.cut_proof(proof, mutant["theorem"])
                    data = proof.read_text()
                    last = data.splitlines()[-1].strip()
                    self.assertTrue(last and data.endswith("\n"), mutant)
                    self.assertFalse(last.startswith(("@[", "/-")) or last.endswith(("-/", " in")), mutant)
        self.assertGreaterEqual(mutants, 63)

    def test_fake_lean_mutant_rejects_only_failure_within_cut(self):
        proof = "proofs/Test.lean"
        body = "theorem earlier : True := by trivial\ntheorem named : True := by\n  trivial\n"
        self.write(proof, body + "/-- doc -/\ntheorem later : True := by trivial\n")
        (self.root / ".raven").mkdir()
        entry = dict(kernel="src/kernel", extracted="proofs/Extracted.lean", proof=proof)
        mutant = dict(find="x", replace="y", theorem="named")
        real_run = checks.run

        for status, line, rejected in ((1, 3, True), (0, None, False), (1, 1, False), (1, 4, False)):
            def fake(argv, cwd, **kwargs):
                if argv[1] == "prove":
                    self.assertEqual((cwd / proof).read_text(), body)
                    output = f"{proof}:{line}:1: error: Lean diagnostic" if line else ""
                    real_run([sys.executable, "-c", f"print({output!r}); exit({status})"], cwd, **kwargs)

            with patch.object(checks, "run", side_effect=fake), redirect_stdout(io.StringIO()):
                if rejected:
                    checks.complete_phases(checks.lean_work(entry, self.root, mutant))
                else:
                    with self.assertRaises(checks.CheckError):
                        checks.complete_phases(checks.lean_work(entry, self.root, mutant))

    def test_live_lean_cut_proof(self):
        proof = "proofs/RunnerCut.lean"
        trailing = ("-- Next theorem\nset_option linter.unusedSimpArgs false in\n"
                    "/-- A suffix\n    doc comment. -/\n@[simp]\n"
                    "theorem later : 2 + 2 = 4 := by decide\n")
        with checks.private_tree(ROOT) as cwd, redirect_stdout(io.StringIO()):
            path = cwd / proof
            argv = [ROOT / "bin/raven-lean", "prove", proof]
            for value, mode, wanted in ((2, "cut", 0), (3, "cut", 1), (2, "prefix", 1)):
                with self.subTest(value=value, mode=mode):
                    source = f"theorem named : 1 + 1 = {value} := by decide\n" + trailing
                    path.write_text(source)
                    if mode == "cut":
                        first, last = checks.cut_proof(path, "named")
                    else:
                        first, last = checks.theorem_span(path, "named")
                        path.write_text("\n".join(source.splitlines()[:last - 1]) + "\n")
                    exit_code, _ = checks.run(argv, cwd, expect="result")
                    self.assertEqual(exit_code, wanted)
                    bounds = (proof, first, last)
                    if value == 3:
                        checks.run(argv, cwd, expect="theorem", theorem_location=bounds)
                    else:
                        with self.assertRaises(checks.CheckError):
                            checks.run(argv, cwd, expect="theorem", theorem_location=bounds)


class IterationThreeIsolation(PrivateTree):
    def test_variant_build_and_execution_have_private_paths_and_needs(self):
        variants = [{"package": "src/kernel", "sanitize": ["address"]}]
        entry = {"name": "normal", "package": "src/kernel"}
        alias = dict(entry, name="alias")
        checked = {"a": {"programs": [entry, alias], "tests": variants}}
        programs = {item["name"]: ("a", item) for item in (entry, alias)}
        session = checks.CheckRun(3)
        build_started, build_may_finish = Event(), Event()
        both_tests = Barrier(2)
        programs_built = []
        tests = {}

        def build(item, *args):
            programs_built.append(item["name"])
            return self.write("program/kernel", "")

        def run(argv, cwd, env, **kwargs):
            job = checks.CURRENT.get()
            if "-build-mode:test" in argv:
                self.assertFalse(job.needs.heavy)
                if "-sanitize:address" in argv:
                    build_started.set()
                    self.assertTrue(build_may_finish.wait(5))
                directory = Path(env["ODIN_BUILD_ROOT"])
                (directory / "output").mkdir(parents=True)
                (directory / "output/kernel").touch()
                return f"Odin output directory: {directory / 'output'}\n"
            sanitizer = job.label[-1] == "address"
            self.assertEqual(job.needs.heavy, sanitizer)
            self.assertTrue(Path(env["TMPDIR"]).is_dir())
            self.assertEqual(env["TMP"], env["TEMP"])
            self.assertEqual(env.get("ASAN_OPTIONS"), "detect_stack_use_after_return=1" if sanitizer else None)
            tests[job.label[-1]] = (argv[0], Path(env["TMPDIR"]))
            both_tests.wait(timeout=5)
            return "Finished 1 test in 0s"

        def observe():
            self.assertTrue(build_started.wait(5))
            self.assertEqual(session.heavy, 0)
            build_may_finish.set()

        with (patch.object(checks, "ROOT", self.root), patch.object(checks, "run", side_effect=run),
              patch.object(checks, "build_program", side_effect=build), redirect_stdout(io.StringIO())):
            self.write("VERSION", "0.1.11\n")
            checks.schedule_checks(session, checked, programs, ["tests"], False, False, {}, self.root)
            session.submit((2,), ("b", "tests", "observe"), observe)
            outcomes = session.wait()
        self.assertTrue(all(item.state == "passed" for item in outcomes), [item.error for item in outcomes])
        self.assertEqual(programs_built, ["normal"])
        self.assertEqual(session.reused, 1)
        for normal, sanitized in zip(tests["normal"], tests["address"], strict=True):
            self.assertNotEqual(normal, sanitized)
        for binary, tmp in tests.values():
            self.assertNotEqual(binary, self.root / "program/kernel")
            self.assertFalse(tmp.exists())

    def test_failed_variant_build_has_no_execution_or_record(self):
        self.write("VERSION", "0.1.11\n")
        entry = {"package": "src/kernel", "sanitize": ["address"]}
        session = checks.CheckRun(1)
        with (patch.object(checks, "ROOT", self.root), redirect_stdout(io.StringIO()),
              patch.object(checks, "run", side_effect=checks.CheckError("failed build")) as run):
            checks.schedule_checks(session, {"a": {"tests": [entry]}}, {}, ["tests"], False, False, {}, self.root)
            outcomes = session.wait()
        self.assertEqual(run.call_count, 2)
        self.assertTrue(all(item.state == "failed" and not item.effective and len(item.phases) == 1
                            for item in outcomes))

    def test_second_phase_needs_for_every_registered_variant(self):
        for file in checks.check_files():
            for entry in checks.load_check(file).get("tests", []):
                for release in (False, True):
                    for sanitizer in checks.test_variants(entry, release):
                        with self.subTest(package=entry["package"], release=release, sanitizer=sanitizer):
                            flags = checks.test_flags(entry, release, sanitizer, ROOT)
                            compiler = ["python", "-B", "scripts/odin-build.py", "build", entry["package"],
                                        "-build-mode:test", *flags]
                            self.assertEqual(checks.command_needs("tests", compiler),
                                             checks.Needs(heavy=release))
                            with patch.object(checks, "build_odin", return_value=self.root / "program"):
                                variant = checks.test_variant(entry, release, {}, sanitizer)
                                names = frozenset(entry.get("needs", []))
                                self.assertEqual(next(variant), checks.Needs(1, bool(sanitizer), names))
                                variant.close()

    def test_interrupt_after_variant_build_and_with_replay_waiting(self):
        self.write("VERSION", "0.1.11\n")
        (self.root / ".raven").mkdir()
        for variant in (True, False):
            with self.subTest(variant=variant):
                jobs = []
                shared = self.root / "temporary"
                shared.mkdir()

                def first():
                    try:
                        os.kill(os.getpid(), signal.SIGINT)
                        return shared / "program"
                    finally:
                        shared.rmdir()

                def schedule(session, *_args):
                    if variant:
                        job = session.submit((0,), ("job", "tests", "variant"), lambda: checks.test_variant(
                            {"package": "src/kernel"}, False, {}, None, self.root))
                    else:
                        token = Event()
                        first_shard = session.submit((0,), ("job", "replay", "shard 1"), first, stop=token)
                        job = session.submit((1,), ("job", "replay", "shard 2"), run,
                                             after=(first_shard,), stop=token)
                    jobs.append(job)

                with (patch.object(checks, "ROOT", self.root), patch.object(checks, "_root", return_value=self.root),
                      patch.object(checks, "schedule_checks", side_effect=schedule), redirect_stdout(io.StringIO()),
                      redirect_stderr(io.StringIO()), patch.object(checks, "build_odin", side_effect=lambda *_: first()),
                      patch.object(checks, "run") as run):
                    self.assertEqual(checks.run_checks({}, {}, [], False, jobs=1), 130)
                run.assert_not_called()
                job, = jobs
                self.assertEqual(job.state, "skipped")
                self.assertIn("interrupted", str(job.error))
                self.assertFalse(shared.exists())

    def test_gate_and_exchange_shards_use_registered_program_without_rebuild(self):
        shared = self.write("shared/program", "")
        checked = {
            "cli": {"scripts": [dict(argv=["python", checks.DIFFERENTIAL_GATE], shards=True)],
                    "uses": ["peer"]},
            "archive": {"scripts": [dict(argv=["python", "tests/parity/archive/test_exchange.py"], shards=True)],
                        "uses": ["peer"]},
        }

        def run(argv, cwd, env, **kwargs):
            self.assertEqual(env["KINKO_TEST_PEER"], str(shared))
            self.assertEqual(Path(env["ODIN_BUILD_ROOT"]), self.root)
            self.assertTrue(env["KINKO_CHECK_PROGRAM_ROOT"])
            if argv[-1] == "--list-shards":
                return json.dumps([dict(id="one", args=["--one"]), dict(id="two", args=["--two"])])
            return '[effective] {"input": 1}'

        session = checks.CheckRun(6)
        with (patch.object(checks, "build_program", return_value=shared) as build,
              patch.object(checks, "run", side_effect=run), redirect_stdout(io.StringIO())):
            checks.schedule_checks(session, checked, {"peer": ("helper", {"name": "peer", "package": "src"})},
                                   ["scripts"], False, False, {}, self.root)
            outcomes = session.wait()
            report = checks.describe_run(session, outcomes, 1, self.root)
        self.assertTrue(all(item.state == "passed" for item in outcomes))
        build.assert_called_once()
        self.assertEqual(report["nested_builds"], 0)
        self.assertEqual(sum(record["kind"] == "scripts" for record in report["effective"]), 4)


class RunnerCollection(PrivateTree):
    def test_execute_reports_exit_grandchild_cpu_timeout_and_closed_stdout(self):
        session = checks.CheckRun(1)
        busy = "import time\nt = time.process_time() + 0.12\nwhile time.process_time() < t: pass"
        grandchild = ("import subprocess, sys; "
                      f"subprocess.run([sys.executable, '-c', {busy!r}], check=True)")
        scripts = (
            ("exit", "raise SystemExit(3)", None),
            ("cpu", grandchild, None),
            ("timeout", "import time; time.sleep(60)", 0.03),
            ("closed stdout", "import os, sys; from pathlib import Path; os.close(1); os.close(2); "
             "Path(sys.argv[1]).touch(); raise SystemExit(3)", None),
        )
        marker = self.root / "after-close"
        jobs = {}
        for index, (name, source, timeout) in enumerate(scripts):
            jobs[name] = session.submit((index,), ("probe", "scripts", name),
                                       lambda source=source, timeout=timeout: session.execute(
                                           [sys.executable, "-c", source, str(marker)], self.root, {}, None, timeout))
        session.wait()
        self.assertEqual(jobs["exit"].result().returncode, 3)
        self.assertGreaterEqual(jobs["cpu"].commands[0]["cpu"], 0.11)
        self.assertEqual(jobs["timeout"].result().returncode, 124)
        self.assertIn(b"check timed out", jobs["timeout"].result().stdout)
        self.assertEqual(jobs["closed stdout"].result().returncode, 3)
        self.assertTrue(marker.exists())
        self.assertFalse(session.children)

    def test_execute_cleans_up_when_stdout_read_raises(self):
        for failure in (KeyboardInterrupt, RuntimeError):
            with self.subTest(failure=failure):
                session = checks.CheckRun(1)
                stop = Event()
                launch = subprocess.Popen
                children = []

                def child(*args, **kwargs):
                    proc = launch(*args, **kwargs)
                    children.append(proc)
                    original = proc.stdout
                    proc.stdout = Mock(wraps=original)

                    def raise_after_stop():
                        session.stop_replay(stop)
                        raise failure()

                    proc.stdout.read.side_effect = raise_after_stop
                    return proc

                token = REPLAY_STOP.set(stop)
                try:
                    with patch.object(subprocess, "Popen", side_effect=child), self.assertRaises(failure):
                        session.execute([sys.executable, "-c", "import time; time.sleep(60)"], self.root, {}, None)
                finally:
                    REPLAY_STOP.reset(token)
                proc, = children
                self.assertLess(proc.returncode, 0)
                proc.stdout.close.assert_called_once()
                self.assertFalse(session.children)
                self.assertFalse(session.replay_terminated)

    def test_stop_escalation_and_timeout_share_child_ownership(self):
        session = checks.CheckRun(1)
        stop = Event()
        child = Mock(pid=198, returncode=None)
        child.stdout.read.return_value = b""
        usage = Mock(ru_utime=0.2, ru_stime=0.1)

        def send(pid, signum):
            self.assertTrue(session.condition._is_owned())
            self.assertIn(child, session.children)
            self.assertEqual(pid, child.pid)
            return True

        def end_during_escalation():
            session.stop_replay(stop)
            with session.condition:
                session.replay_terminated[child] = (0, signal.SIGTERM)
            session.stop_replay(stop)
            self.assertEqual(session.replay_terminated[child], (0, signal.SIGTERM))
            session.finish_replay_stops()
            escalation = session.replay_terminated[child]
            session.stop_replay(stop)
            self.assertEqual(session.replay_terminated[child], escalation)
            return b""

        timer = Mock()
        token = REPLAY_STOP.set(stop)
        try:
            with (patch.object(subprocess, "Popen", return_value=child),
                  patch.object(session, "send", side_effect=send) as sent,
                  patch("check_run.Timer", return_value=timer) as make_timer,
                  patch("check_run.os.wait4", return_value=(198, signal.SIGTERM, usage))):
                child.stdout.read.side_effect = end_during_escalation
                result = session.execute(["fake"], self.root, {}, None, timeout=1)
                self.assertEqual(result.returncode, -signal.SIGTERM)
                self.assertTrue(session.cancelled_output.get())
                make_timer.call_args.args[1]()  # A late timeout sees a completed collection.
                session.stop_replay(stop)
                session.finish_replay_stops()
                self.assertEqual([call.args[1] for call in sent.call_args_list],
                                 [signal.SIGTERM, signal.SIGKILL])
        finally:
            REPLAY_STOP.reset(token)
        self.assertFalse(session.children)
        self.assertFalse(session.replay_terminated)


class WorkReport(PrivateTree):
    def test_work_compares_shards_failures_and_old_reports(self):
        exchange = "archive scripts python exchange.py"
        repeated = "foundation scripts python self_test.py"
        seed = "cli scripts python parser.py --seed 7 --cases 1800"
        safety = "foundation scripts python check.py ."
        failed = "delivery scripts python failed.py"
        replay = "admin replay replay/session_admin normal"
        removed = "old tests removed"
        added = "new tests added"

        def outcome(label, held=2, slots=1, heavy=False, resources=()):
            return dict(label=label, phases=[dict(held=held, slots=slots, heavy=heavy, resources=resources)])

        def listing(label, **kwargs):
            return dict(job=label + " list", argv=["python", "--list-shards"], **kwargs)

        def report(outcomes, commands, exit_code=0):
            return dict(outcomes=outcomes, commands=commands, elapsed=8, exit=exit_code,
                        load={"start": [1, 2, 3], "end": [4, 5, 6]})

        old = report([outcome(exchange, heavy=True), outcome(repeated + " list"),
                      outcome(repeated + " runner", slots=2), outcome(seed), outcome(safety),
                      outcome(f"{replay} shard 1"), outcome(f"{replay} shard 6"), outcome(removed)],
                     [listing(repeated)])
        new = report([outcome(exchange + " list", held=1), outcome(exchange + " corpus-1", held=3),
                      outcome(repeated + " list"), outcome(repeated + " runner"),
                      outcome(failed + " list"), outcome(seed), outcome(safety), outcome(f"{replay} shard 1"),
                      outcome(added, resources=["keychain"]), dict(label=replay + " result"),
                      dict(label=replay + " shard 6", state="cancelled before start")],
                     [listing(exchange, cpu=1), listing(repeated, cpu=0), listing(failed, cpu=1),
                      dict(job=replay + " shard 1", argv=["driver"], cpu=2)], 1)
        old_path = self.write("old.json", json.dumps(old))
        new_path = self.write("new.json", json.dumps([new, report([outcome(exchange + " corpus-2")], [])]))
        _, before = work_totals(old_path)
        _, after = work_totals(new_path)
        self.assertEqual(before[exchange], {"slots": 2, "heavy": 2})
        self.assertEqual(after[exchange], {"slots": 6, "heavy": 0, "cpu": 1})
        self.assertEqual(before[repeated]["slots"], 6)
        self.assertEqual(before[replay]["slots"], 4)
        self.assertEqual(after[replay]["slots"], 2)
        self.assertEqual(after[replay]["cpu"], 2)
        self.assertEqual(before.keys() & after.keys(), {exchange, repeated, seed, safety, replay})
        self.assertEqual(before.keys() - after.keys(), {removed})
        self.assertEqual(after.keys() - before.keys(), {added, failed})
        with redirect_stdout(io.StringIO()) as out:
            self.assertEqual(work_reports(old_path, new_path), 0)
        self.assertIn("not recorded", out.getvalue())
        self.assertIn("exits [1, 0]", out.getvalue())
        self.assertIn("in both: 5 names", out.getvalue())
        self.assertIn("keychain 2.00s", out.getvalue())
        with redirect_stdout(io.StringIO()) as out:
            self.assertEqual(work_reports(new_path, new_path), 0)
        self.assertNotIn("not recorded", out.getvalue())
        self.assertEqual(out.getvalue().count("CPU 0.00s"), 2)


VEIL_TESTS = {"CheckFiles.test_live_veil_rejects_an_init_with_no_states"}
LEAN_TESTS = {"RunnerProofs.test_live_lean_cut_proof"}


def flatten(suite):
    for item in suite:
        if isinstance(item, unittest.TestSuite):
            yield from flatten(item)
        else:
            yield item


def test_parts(suite):
    names = {test.id().split(".", 1)[1] for test in flatten(suite)}
    checks.require(VEIL_TESTS.isdisjoint(LEAN_TESTS) and VEIL_TESTS | LEAN_TESTS <= names,
                   "invalid self-test parts")
    return {"runner": names - VEIL_TESTS - LEAN_TESTS, "veil": VEIL_TESTS, "lean": LEAN_TESTS}


def parts_listing():
    return [
        dict(id="runner", args=["--part", "runner"]),
        # mise run test:controls runs the part that needs the runner's own Veil.
        dict(id="lean", args=["--part", "lean"], heavy=True),
    ]


def main():
    parser = argparse.ArgumentParser(description=__doc__, add_help=False)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--list-shards", action="store_true")
    mode.add_argument("--part", choices=("runner", "veil", "lean"))
    args, remainder = parser.parse_known_args()
    suite = unittest.defaultTestLoader.loadTestsFromModule(sys.modules[__name__])
    parts = test_parts(suite)
    if args.list_shards:
        print(json.dumps(parts_listing()))
        return 0
    if args.part:
        selected = unittest.TestSuite(test for test in flatten(suite)
                                      if test.id().split(".", 1)[1] in parts[args.part])
        return int(not unittest.TextTestRunner(verbosity=2).run(selected).wasSuccessful())
    unittest.main(argv=[sys.argv[0], *remainder])
    return 0


if __name__ == "__main__":
    sys.exit(main())
