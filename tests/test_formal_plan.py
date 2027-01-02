"""Weakening raven.json in any declared respect must be reported."""
import copy
import json
from pathlib import Path
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import formal_plan as plan

CONFIG = json.loads((ROOT / "raven.json").read_text(encoding="utf-8"))
RUN = "specs/sync_run.qnt"


class FormalPlan(unittest.TestCase):
    def test_current_plan_is_complete(self):
        self.assertEqual(list(plan.problems(CONFIG)), [])

    def test_weaker_plans_are_reported(self):
        def edit(change):
            config = copy.deepcopy(CONFIG)
            change(config)
            return list(plan.problems(config))

        changes = {
            "invariant": lambda c: c["models"][RUN]["verify"].clear(),
            "witness": lambda c: c["models"][RUN]["refute"].pop(),
            "engine": lambda c: c["models"][RUN].update(engine={"name": "tlc", "reason": "x"}),
            "samples": lambda c: c["models"][RUN].update(samples=9999),
            "traces": lambda c: c["models"][RUN].update(traces=1),
            "steps": lambda c: c["models"][RUN].update(steps=1),
            "seed": lambda c: c["models"][RUN].pop("seed"),
            "runs": lambda c: c["models"]["specs/bws_call.qnt"].pop(),
            "step": lambda c: c["models"]["specs/session_admin.qnt"].pop(1),
            "replay": lambda c: c["replays"].pop("replay/sync_run"),
            "trace": lambda c: c["traces"].pop("tests/regression/iroh_send.itf.json"),
            "skipped proof": lambda c: c["skip"].update({"proofs/ShellKernelProofs.lean": "x"}),
            "direct proof not skipped": lambda c: c["skip"].pop("proofs/AdminKernelProofs.lean"),
            "skipped model": lambda c: c.update(skip={RUN: "x"}),
        }
        for name, change in changes.items():
            with self.subTest(name):
                self.assertTrue(edit(change))

    def test_control_text_must_occur_once(self):
        for count in (0, 2):
            with self.subTest(count), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                (root / "tests/checks").mkdir(parents=True)
                (root / "kernel").mkdir()
                (root / "kernel/a.odin").write_text("x < y\n" * count)
                for name in ("proof.lean", "extracted.lean"):
                    (root / name).touch()
                (root / "tests/checks/a.json").write_text(json.dumps({"lean": [{
                    "kernel": "kernel", "proof": "proof.lean", "extracted": "extracted.lean",
                    "mutants": [{"find": "x < y", "replace": "x <= y", "theorem": "t"}]}]}))
                self.assertEqual(len(list(plan.problems({}, root))), 1)


if __name__ == "__main__":
    unittest.main()
