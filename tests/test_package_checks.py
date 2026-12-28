"""Contract tests for check files, scheduling, and failure detection."""

from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager, redirect_stdout
import io
import json
import os
from pathlib import Path
from queue import Queue
import shutil
import signal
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
                    self.assertEqual(shutil.which(launcher.name, path=ready_env["PATH"]), str(launcher))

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
        workspace = Barrier(2)

        @contextmanager
        def open_workspace(*args, **kwargs):
            workspace.wait(timeout=5)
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
            toolchain.assert_called_once_with(self.root)
            toolchain.reset_mock()
            with self.assertRaises(checks.CheckError):
                checks.exhaustive_model(dict(entry, backend="tlc"), "safe", "model", self.root, self.root)
            toolchain.assert_not_called()
            checks.exhaustive_model(dict(entry, backend="tlc", reason="Test the explicit engine"),
                                    "safe", "model", self.root, self.root)
            toolchain.assert_called_once_with(self.root, need_veil=False)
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
        self.assertTrue(checks.exclusive_check("scripts", ["bash", "scripts/dev-e2e.sh"]))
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
