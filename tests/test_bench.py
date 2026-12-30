"""Exercise the benchmark driver with paired samples and private child processes."""

from contextlib import redirect_stderr, redirect_stdout
from copy import deepcopy
from io import StringIO
import json
import os
from pathlib import Path
import stat
import sys
import unittest
from unittest.mock import patch

import differential as harness
import oracle

sys.path.insert(0, str(oracle.ROOT / "scripts"))
import bench


class StatisticsTests(unittest.TestCase):
    def test_costs_pair_each_control_with_its_workload(self):
        blocks = [{("work", "Go"): bench.Sample(150 + d, None, None),
                   ("control", "Go"): bench.Sample(100 + d, None, None)}
                  for d in (4, 50, 12, 91)]
        self.assertEqual(bench.costs(blocks, "Go", "work", "control"), [50] * 4)
        # This mutation takes the next block's control.
        controls = [block["control", "Go"] for block in blocks]
        for block, control in zip(blocks, controls[1:] + controls[:1]):
            block["control", "Go"] = control
        self.assertNotEqual(bench.costs(blocks, "Go", "work", "control"), [50] * 4)
        for block, control in zip(blocks, controls):
            block["control", "Go"] = control
        left, right = blocks[:2]
        left["control", "Go"], right["control", "Go"] = right["control", "Go"], left["control", "Go"]
        self.assertEqual(bench.costs(blocks, "Go", "work", "control"), [4, 96, 50, 50])
        del blocks[0]["control", "Go"]
        with self.assertRaisesRegex(harness.Invalid, "missing comparison sample"):
            bench.costs(blocks, "Go", "work", "control")

    def test_judge_draws_one_set_of_blocks(self):
        disturbance = [5 * (7 * i % 20) for i in range(20)]
        go = [100 + d for d in disturbance]
        odin = [115 + d for d in disturbance]
        seed = "fixture/paired/42"
        paired = bench.judge(go, odin, 1.2, seed=seed)
        self.assertEqual(paired.verdict, "within")
        self.assertAlmostEqual(paired.excess_low, -18.5)
        self.assertAlmostEqual(paired.excess_high, -10.5)
        self.assertEqual(bench.judge(go, odin, 1.2, seed=seed), paired)

        def separate(rng, base, candidate):
            return rng.choices(base, k=len(base)), rng.choices(candidate, k=len(candidate))

        with patch.object(bench, "resample", separate):
            unpaired = bench.judge(go, odin, 1.2, seed=seed)
        self.assertEqual(unpaired.verdict, "inconclusive")
        self.assertLess(unpaired.excess_low, 0)
        self.assertGreater(unpaired.excess_high, 0)

    def test_judge_excess_and_positive_costs(self):
        base = [100] * 20
        for value, verdict in ((80, "within"), (150, "above"), (200, "above")):
            with self.subTest(value=value):
                self.assertEqual(bench.judge(base, [value] * 20, 1.2, seed="speed").verdict, verdict)
        self.assertEqual(bench.judge(base[:9], [50] * 9, 1.2, seed="short").verdict, "inconclusive")
        uncertain = bench.judge(base, [117, 123] * 10, 1.2, seed="boundary")
        self.assertEqual(uncertain.verdict, "inconclusive")
        self.assertEqual(uncertain.ratio, 1.2)
        self.assertLessEqual(uncertain.excess_low, 0)
        self.assertGreater(uncertain.excess_high, 0)
        self.assertEqual(bench.judge(base, [-3] * 20, 1.2, seed="control", positive=True).verdict,
                         "inconclusive")
        result = bench.judge(base, [150] * 20, None, seed="no-limit")
        self.assertEqual((result.ratio, result.verdict), (1.5, "none"))
        self.assertIsNone(result.excess_ns)
        self.assertIsNone(result.excess_low)
        self.assertIsNone(result.excess_high)

    def test_nonpositive_base_is_never_a_pass(self):
        for base, ratio in (([-1, 1] * 10, None), ([-1] * 9 + [1] * 11, -2.0)):
            with self.subTest(base=base):
                verdict = bench.judge(base, [-2] * 20, 1.2, seed="unstable")
                self.assertEqual(verdict.verdict, "inconclusive")
                self.assertGreater(verdict.unstable, 0.025)
                self.assertEqual(verdict.ratio, ratio)
                self.assertIn("unbounded", bench.ratio_interval(verdict))
                if ratio is None:
                    self.assertIn("undefined", bench.ratio_interval(verdict))

    def test_peak_compares_maximums(self):
        group = {"name": "peak", "members": {"work": {"args": [], "exit": 0}}, "peak_limit": 1.0}
        record = bench.sample_case(group, 10, 0, reference_only=False)
        record.update(complete=True, load=[[0, 0, 0], [0, 0, 0]],
                      blocks=[[["work", "Go", 100, 100, 10], ["work", "Odin", 100, 100, odin]]
                              for odin in [10] * 9 + [11]])
        lines = []
        binaries = {name: {"bytes": 1} for name in ("Go", "kinko")}
        self.assertTrue(bench.report_record(record, binaries, quick=False, reference_only=False, emit=lines.append))
        self.assertIn("peak ratio 1.100x (limit 1x): above", "\n".join(lines))


CHILD = '''
import os
from pathlib import Path
import sys

assert sys.argv[1:5:2] == ["--kinko-dir", "--config"]
assert os.environ["KINKO_DATA_DIR"] == sys.argv[2]
assert os.environ["KINKO_CONFIG"] == sys.argv[4]
args = sys.argv[5:]
if not args:
    if "historical" in Path(sys.argv[0]).name:
        print("historic\\t15")
    else:
        print("whole\\t250000000\\nbase\\t50000000\\ncontrol\\t200000000")
elif args[0] == "setup":
    assert "helper" in Path(sys.argv[0]).name
    Path("made-archive.zip").write_text("scripted archive")
elif args[0] in ("control", "work", "other"):
    assert Path("state-file").read_text() == "initial"
    assert Path("moved-archive.zip").read_text() == "scripted archive"
    Path("state-file").write_text("changed")
    if args[0] == "control":
        sys.stderr.write("control error\\n")
        sys.exit(10)
elif args[0] == "plain":
    with Path("line-file").open("a") as out:
        out.write("one line\\n")
else:
    sys.exit(88)
'''
STARTUP = '''
import os
import sys
assert sys.argv[1:] == ["--version"]
assert os.environ["BWS_ACCESS_TOKEN"] == "fixture-kinko-token"
print("bws 2.0.0", end="")
'''


def fixture_group():
    return {
        "name": "group", "warmup": 1, "runs": 3,
        "files": {"work/state-file": "initial", "work/do-not-store-file-path": "do-not-store-file-content"},
        "env": {"BENCH_TEST": "do-not-store-environment"},
        "secrets": ["do-not-store-secret"],
        "setup": [
            {"program": "fixture_helper", "args": ["setup", "do-not-store-setup-argument"], "exit": 0},
            {"move": {"work/made-*.zip": "work/moved-archive.zip"}},
        ],
        "reset": ["work/state-file"],
        "members": {
            "control": {"args": ["control"], "exit": 10, "stderr": "control error\n", "min_peak": 1000},
            "work": {"args": ["work", "do-not-store-member-argument"], "exit": 0},
            "other": {"args": ["other"], "exit": 0},
        },
        "compare": [
            {"name": "adjusted", "of": "work", "minus": "control", "limit": 1.2, "bytes": 1048576},
            {"name": "raw", "of": "other", "no_limit": "no target for do-not-store-secret"},
        ],
        "peak_limit": 1.0,
    }


def fixture_program():
    return {
        "name": "labelled", "program": "labelled_program", "warmup": 0, "runs": 10,
        "labels": ["whole", "base", "control"], "no_reference": "one binary",
        "compare": [
            {"name": "adjusted", "of": "whole", "to": "base", "minus": "control",
             "limit": 0.5, "advisory": True, "allowance_ns": 25_000_000,
             "allowance_reason": "fixed publication cost"},
            {"name": "oversized-control", "of": "base", "to": "whole", "minus": "control",
             "limit": 1.2, "advisory": True},
            {"name": "informational", "of": "whole", "to": "base", "no_limit": "historical comparison only"},
        ],
    }


class DriverTests(unittest.TestCase):
    def setUp(self):
        self.area = self.enterContext(harness.result_area("kinko-bench-test-"))
        self.programs = {}
        for name in ("go", "kinko", "fixture_helper", "labelled_program", "historical_program", "fake_bws"):
            binary = self.area / name
            binary.write_text(f"#!{sys.executable}\n" + (STARTUP if name == "fake_bws" else CHILD))
            binary.chmod(0o700)
            self.programs[name] = binary
        self.enterContext(patch.object(oracle, "ORACLE_BIN", self.programs["go"]))
        self.enterContext(patch.object(oracle, "_program", side_effect=lambda binary: binary))
        self.enterContext(patch.object(harness, "Programs", return_value=self.program))
        self.trace = []
        self.fault = lambda args, result: result
        original = oracle.Root.run

        def observe(root, program, args, **kwargs):
            self.assertEqual(kwargs["poll"], 0.0002)
            self.trace.append((root.path, program.name, args[0] if args else ""))
            result = original(root, program, args, **kwargs)
            seconds = 0.02 if args and args[0] == "control" else 0.10
            return self.fault(args, result._replace(seconds=seconds, cpu_seconds=seconds / 2, peak_bytes=1000))

        self.enterContext(patch.object(oracle.Root, "run", observe))

    def program(self, name):
        if name not in self.programs:
            raise harness.Invalid(f"unknown registered program: {name}")
        return self.programs[name]

    def main(self, *args, cases=None, vectors=False):
        if cases is not None:
            path = self.area / "cases.json"
            path.write_text(json.dumps(cases))
            args = ("--cases", str(path), *args)
        out, err = StringIO(), StringIO()
        with patch.dict(os.environ), redirect_stdout(out), redirect_stderr(err):
            os.environ.pop("KINKO_CI_ORACLE_MODE", None)
            if vectors:
                os.environ["KINKO_CI_ORACLE_MODE"] = "vectors"
            code = bench.main(list(args))
        return code, out.getvalue(), err.getvalue()

    def test_block_order_reset_and_short_poll(self):
        case = fixture_group()
        blocks = list(bench.run_group(case, self.program, warmup=1, count=3))
        members = list(case["members"])
        expected = []
        for i in range(4):
            order = members[i % 3:] + members[:i % 3]
            programs = ["go", "kinko"] if i % 2 == 0 else ["kinko", "go"]
            expected.extend((p, member) for member in order for p in programs)
        self.assertEqual([(p, member) for _, p, member in self.trace[:2]], [("fixture_helper", "setup")] * 2)
        self.assertEqual([(p, member) for _, p, member in self.trace[2:]], expected)
        self.assertEqual(len({root for root, _, _ in self.trace}), 2)
        keys = [(member, "Go" if p == "go" else "Odin") for p, member in expected[6:]]
        self.assertEqual([key for block in blocks for key in block], keys)
        self.assertEqual(bench.costs(blocks, "Go", "work", "control"), [80_000_000] * 3)
        self.assertEqual(blocks[0]["control", "Odin"], bench.Sample(20_000_000, 10_000_000, 1000))

    def test_only_keeps_control_and_reference_only_has_no_verdict(self):
        samples = self.area / "selected.json"
        code, out, err = self.main("--only", "group/adjusted", "--runs", "2", "--samples", str(samples),
                                   cases=[fixture_group()])
        self.assertEqual((code, err), (0, ""))
        case = json.loads(samples.read_text())["cases"][0]
        self.assertEqual(case["members"], ["control", "work"])
        self.assertEqual(case["runs"], 2)
        self.assertEqual([sample[:2] for sample in case["blocks"][0]],
                         [["work", "Odin"], ["work", "Go"], ["control", "Odin"], ["control", "Go"]])
        self.assertIn("verdict inconclusive", out)
        self.assertNotIn("other", out)
        self.assertIn("ms/MiB", out)
        self.assertIn("CPU ratio", out)
        self.assertNotEqual(self.main("--only", "group/no-such-comparison", cases=[fixture_group()])[0], 0)
        self.assertNotEqual(self.main("--only", "no-such-case", cases=[fixture_group()])[0], 0)
        code, out, err = self.main("--reference-only", "--quick", cases=[fixture_group()])
        self.assertEqual((code, err), (0, ""))
        self.assertNotIn("verdict", out)
        self.assertNotIn("Odin", out)
        self.assertIn("Go work: median", out)
        code, out, err = self.main("--reference-only", cases=[fixture_group()], vectors=True)
        self.assertEqual((code, err), (0, ""))
        self.assertIn("omitted 12 live Go benchmark iterations", out)

    def test_control_is_checked_for_exit_stderr_and_peak(self):
        for change, diagnostic in (({"code": 0}, "expected exit 10"),
                                   ({"stderr": b"wrong"}, "stderr differs"),
                                   ({"peak_bytes": 999}, "peak is below min_peak")):
            with self.subTest(change=change):
                self.fault = lambda args, result: result._replace(**change) if args == ["control"] else result
                code, out, err = self.main("--quick", cases=[fixture_group()])
                self.assertEqual(code, 1)
                self.assertIn(diagnostic, err)
                self.assertIn("no verdict", out)
                self.assertNotIn("verdict within", out)

    def test_move_and_setup_program_failures(self):
        for steps, message in (
            ([{"move": {"work/no-such.zip": "work/target.zip"}}], "match exactly one"),
            ([{"write": {"work/a.zip": "", "work/b.zip": ""}},
              {"move": {"work/*.zip": "work/target.zip"}}], "match exactly one"),
            ([{"write": {"work/a.zip": "", "work/target.zip": ""}},
              {"move": {"work/a.zip": "work/target.zip"}}], "target already exists"),
            ([{"program": "unregistered", "args": ["setup"], "exit": 0}], "unknown registered program"),
        ):
            case = dict(fixture_group(), setup=steps)
            with self.subTest(steps=steps):
                code, _, err = self.main("--quick", cases=[case])
                self.assertEqual(code, 1)
                self.assertIn(message, err)

    def test_comparison_program_allowance_advisory_and_plain_limits(self):
        program = fixture_program()
        sample = self.area / "labels.json"
        code, out, err = self.main("--require-limits", "--samples", str(sample), cases=[program])
        self.assertEqual((code, err), (0, ""))
        self.assertIn("base 50.000 ms, Odin 50.000 ms, ratio 1.000x", out)
        self.assertIn("verdict within", out)
        self.assertIn("allowance 25000000 ns", out)
        self.assertIn("verdict inconclusive", out)
        self.assertIn("verdict none", out)
        self.assertEqual(out.count("excess "), 2)
        self.assertNotIn("CPU ratio", out)
        self.assertTrue(all(value[3] is None for block in json.loads(sample.read_text())["cases"][0]["blocks"]
                            for value in block))
        program["compare"][1]["advisory"] = False
        self.assertEqual(self.main("--require-limits", cases=[program])[0], 1)
        del program["compare"][0]["allowance_ns"], program["compare"][0]["allowance_reason"]
        code, out, _ = self.main("--require-limits", "--only", "labelled/adjusted", cases=[program])
        self.assertEqual(code, 1)
        self.assertIn("verdict above", out)
        plain = {"name": "plain", "runs": 10, "warmup": 0, "run": {"args": ["plain"], "exit": 0},
                 "limit": 1.2, "peak_limit": 1.0}
        self.assertEqual(self.main("--require-limits", cases=[plain])[0], 0)
        self.assertEqual(self.main("--require-limits", "--runs", "9", cases=[plain])[0], 1)
        self.assertEqual(self.main("--runs", "9", cases=[plain])[0], 0)
        self.assertEqual(self.main("--quick", "--require-limits", cases=[plain])[0], 1)
        self.assertEqual(self.main("--reference-only", "--require-limits", cases=[plain])[0], 1)
        self.assertEqual(self.main("--runs", "0", cases=[plain])[0], 1)
        self.assertEqual(self.main("--require-limits", cases=[dict(plain, peak_limit=0.9)])[0], 1)
        self.assertEqual(self.main(cases=[dict(plain, peak_limit=0.9)])[0], 0)

    def test_sample_keys_privacy_replay_and_strict_validation(self):
        sample = self.area / "samples.json"
        group = fixture_group()
        run = {"name": "plain", "lines": ["work/line-file"], "runs": 2, "warmup": 0,
               "run": {"args": ["plain"], "exit": 0, "stdin": "do-not-store-stdin"}}
        historical = {"name": "history", "program": "historical_program", "go_ns": {"historic": 10}}
        startup = {"name": "startup", "startup": "fake_bws"}
        cases = [group, run, historical, fixture_program(), startup]
        code, live, err = self.main("--samples", str(sample), "--runs", "2", cases=cases)
        self.assertEqual((code, err), (0, ""))
        self.assertEqual(stat.S_IMODE(sample.stat().st_mode), 0o600)
        raw = sample.read_text()
        self.assertNotIn("do-not-store", raw)
        self.assertNotIn(str(self.area), raw)
        self.assertNotIn("work/line-file", raw)
        self.assertIn("lines added per run", live)
        data = json.loads(raw)
        self.assertEqual(set(data), {"version", "programs", "cases", "quick", "reference_only"})
        self.assertEqual(set(data["programs"]),
                         {"Go", "kinko", "fixture_helper", "historical_program", "labelled_program", "fake_bws"})
        self.assertTrue(all(set(program) == {"sha256", "bytes"} for program in data["programs"].values()))
        common = {"name", "kind", "complete", "warmup", "runs", "uses", "helpers", "members", "load", "blocks"}
        extras = [{"compare", "peak_limit", "min_peak"}, {"line_deltas"}, {"go_ns"},
                  {"no_reference", "compare"}, set()]
        for case, fields in zip(data["cases"], extras):
            self.assertEqual(set(case), common | fields)
        self.assertEqual(data["cases"][1]["line_deltas"], {"line-file": {"Go": [1, 1], "Odin": [1, 1]}})
        self.assertEqual(set(data["cases"][0]["compare"][0]), {"name", "of", "minus", "limit", "bytes"})
        self.assertEqual(set(data["cases"][3]["compare"][0]),
                         {"name", "of", "to", "minus", "limit", "advisory", "allowance_ns", "allowance_reason"})
        self.assertEqual(data["cases"][4]["uses"], {"fake_bws": "fake_bws"})
        self.assertTrue(all(block[0][3:] == [None, None] for block in data["cases"][4]["blocks"]))
        self.assertEqual(data["cases"][0]["helpers"], ["fixture_helper"])

        self.trace.clear()
        with patch.object(harness, "Programs", side_effect=AssertionError("replay must not build")):
            code, replay, err = self.main("--from", str(sample))
        self.assertEqual((code, replay, err), (0, live.rsplit("Benchmarks:", 1)[0], ""))
        self.assertFalse(self.trace)
        self.assertIn("recorded 10 ns, historical Go value, not measured in this run", live)
        self.assertIn("1.500x Go", live)
        line = next(line for line in live.splitlines() if "1.500x Go" in line)
        self.assertNotIn("(slower)", line)
        self.assertNotIn("verdict", live.split("MEASURED history")[1].split("MEASURED labelled")[0])
        self.assertEqual(self.main("--samples", str(sample), cases=cases)[0], 1)
        self.assertEqual(sample.read_text(), raw)
        self.assertEqual(self.main("--from", str(sample), "--quick")[0], 1)
        self.assertEqual(self.main("--from", str(sample), "--require-limits")[0], 1)

        bad_file = self.area / "invalid-samples.json"
        for path, key, value, delete in [
            ((), "unexpected", 1, False), ((), "version", True, False), ((), "programs", None, True),
            (("programs", "Go"), "path", "/private", False), (("programs", "Go"), "sha256", None, True),
            (("programs", "Go"), "bytes", True, False), (("programs",), "Go", None, True),
            (("programs",), "unused", data["programs"]["Go"], False),
            (("cases", 0), "secrets", ["private"], False), (("cases", 0), "load", None, True),
            (("cases", 0), "complete", 1, False),
            (("cases", 0, "uses"), "Odin", "unknown", False),
            (("cases", 0, "compare", 0), "unknown", "", False), (("cases", 0, "compare", 0), "of", None, True),
            (("cases", 0, "blocks", 0), 0, None, True),
            (("cases", 0, "blocks", 0), 0, data["cases"][0]["blocks"][0][1], False),
            (("cases", 0, "blocks", 0, 0), 2, True, False),
            (("cases", 0, "blocks", 0, 0), 3, None, False),
            (("cases", 1, "line_deltas", "line-file"), "Odin", [], False),
        ]:
            with self.subTest(path=path, key=key, value=value):
                corrupt = deepcopy(data)
                node = corrupt
                for component in path:
                    node = node[component]
                if delete:
                    del node[key]
                else:
                    node[key] = value
                bad_file.write_text(json.dumps(corrupt))
                self.assertEqual(self.main("--from", str(bad_file))[0], 1)

    def test_failed_third_block_retains_only_two_complete_blocks(self):
        case = dict(fixture_group(), warmup=0)
        sample = self.area / "partial.json"
        seen = 0

        def fail_third(args, result):
            nonlocal seen
            if args == ["other"]:
                seen += 1
                if seen == 6:
                    return result._replace(code=9, stderr=b"do-not-store-error")
            return result

        self.fault = fail_third
        code, out, err = self.main("--samples", str(sample), cases=[case])
        self.assertEqual(code, 1)
        self.assertIn("expected exit 0, got 9", err)
        self.assertIn("INCOMPLETE group: 2 of 3 blocks, no verdict", out)
        raw = sample.read_text()
        self.assertNotIn("do-not-store-error", raw)
        data = json.loads(raw)
        self.assertFalse(data["cases"][0]["complete"])
        self.assertEqual(len(data["cases"][0]["blocks"]), 2)
        code, out, err = self.main("--from", str(sample))
        self.assertEqual((code, err), (1, ""))
        self.assertIn("INCOMPLETE group: 2 of 3 blocks, no verdict", out)


class FormatTests(unittest.TestCase):
    def test_validation_of_new_case_fields(self):
        bad = [
            ((), "name", "bad/path"), ((), "members", []), ((), "members", {}), ((), "compare", []),
            ((), "compare", {}), ((), "limit", 1), ((), "peak_limit", True), ((), "peak_limit", -1),
            ((), "peak_limit", float("inf")), ((), "run", {"args": [], "exit": 0}),
            (("members",), "../unsafe", {"args": [], "exit": 0}),
            (("members", "control"), "stderr", []), (("members", "control"), "min_peak", True),
            (("members", "control"), "min_peak", 0), (("members", "control"), "differs", []),
            (("members", "control"), "program", "other"), (("members", "control"), "save", {}),
            (("members", "control"), "masks", []), (("members", "control"), "archives", {}),
            (("compare", 0), "name", "invalid/name"), (("compare", 1), "name", "adjusted"),
            (("compare", 0), "of", "missing"), (("compare", 0), "minus", "missing"),
            (("compare", 0), "minus", "work"), (("compare", 0), "to", "other"),
            (("compare", 0), "no_limit", "both given"), (("compare", 1), "no_limit", "  "),
            (("compare", 1), "no_limit", 123), (("compare", 0), "limit", 0),
            (("compare", 0), "limit", "1.2"), (("compare", 0), "limit", True),
            (("compare", 0), "advisory", "yes"), (("compare", 1), "advisory", True),
            (("compare", 0), "bytes", False), (("compare", 0), "bytes", 0),
            (("compare", 0), "allowance_ns", 1), (("compare", 0), "allowance_reason", "missing allowance"),
            (("setup", 0), "program", False), (("setup", 0), "program", "../helper"),
            (("setup", 1), "move", {}), (("setup", 1), "move", []),
            (("setup", 1), "move", {"../source": "target"}),
            (("setup", 1), "move", {"source": "/target"}), (("setup", 1), "exit", 0),
        ]
        for path, key, value in bad:
            with self.subTest(path=path, key=key, value=value), self.assertRaises(harness.Invalid):
                case = fixture_group()
                node = case
                for component in path:
                    node = node[component]
                node[key] = value
                bench.validate_case(case)

        for key, value in (("to", "missing"), ("to", "control"), ("to", 1),
                           ("allowance_ns", -1), ("allowance_ns", True), ("allowance_reason", "")):
            with self.subTest(key=key, value=value), self.assertRaises(harness.Invalid):
                case = fixture_program()
                case["compare"][0][key] = value
                bench.validate_case(case)
        for key in ("of", "to", "limit"):
            with self.subTest(missing=key), self.assertRaises(harness.Invalid):
                case = fixture_program()
                del case["compare"][0][key]
                bench.validate_case(case)
        historical = {"name": "history", "program": "historical_program", "go_ns": {"historic": 10}}
        for fields in ({"peak_limit": 1}, {"compare": fixture_program()["compare"]}, {"limit": 1}):
            with self.subTest(fields=fields), self.assertRaises(harness.Invalid):
                bench.validate_case(historical | fields)
        with self.assertRaisesRegex(harness.Invalid, "unknown fields: lines"):
            bench.validate_case(fixture_program() | {"lines": ["bin/calls"]})
        for lines in (["bin/calls", "other/calls"], ["bin/{file}"]):
            with self.subTest(lines=lines), self.assertRaises(harness.Invalid):
                bench.validate_case({"name": "run", "lines": lines, "run": {"args": [], "exit": 0}})
        case = fixture_program()
        case["compare"][2].update(allowance_ns=1, allowance_reason="optional")
        with self.assertRaises(harness.Invalid):
            bench.validate_case(case)


if __name__ == "__main__":
    unittest.main()
