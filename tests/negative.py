"""replay, shrink, Lean and Quint negative gates."""

from __future__ import annotations

import shutil
from pathlib import Path

from _port_base_common import Harness, TestFailure, eprint, load_states, main, raven, sed_first

TRACE = (
    '{"states":[{"op":"init","value":0,"amount":0},{"op":"add","amount":{"#bigint":"5"},"value":5},'
    '{"op":"add","amount":4,"value":9},{"op":"add","amount":3,"value":10},'
    '{"op":"reset","amount":0,"value":0}]}\n'
)


def run() -> None:
    with Harness("test") as h:
        # The original relies on a Stage 1 .raven/replay; build an isolated copy instead.
        replay = h.path("replay")
        h.run(["odin", "build", "replay", "-o:none", f"-out:{replay}"])
        runner_env = {"RAVEN_RUNNER_BIN": replay}

        trace = h.path("fixture.itf.json")
        bad = h.path("bad.json")
        Path(trace).write_text(TRACE, encoding="utf-8")
        h.run([replay, trace])

        Path(bad).write_text(sed_first(TRACE, '"value":10', '"value":12'), encoding="utf-8")
        h.expect_failure("step 3 action add", [replay, bad])

        short = h.path("short.json")
        h.run(["python", "quint-odin/shrink.py", bad, short], env=runner_env)
        if len(load_states(short)) != 4:
            raise TestFailure("shrunk trace does not have exactly 4 states")
        h.expect_failure("step 3 action add", [replay, short])

        Path(bad).write_text(sed_first(TRACE, '"add"', '"unknown"'), encoding="utf-8")
        h.expect_failure("step 1 action unknown", [replay, bad])

        Path(bad).write_text(sed_first(TRACE, '"5"', '"18446744073709551621"'), encoding="utf-8")
        h.expect_failure("step 1 action add", [replay, bad])

        Path(bad).write_text('{"states":[]}\n', encoding="utf-8")
        h.expect_failure("missing states", [replay, bad])

        Path(bad).write_text('{}\n', encoding="utf-8")
        h.expect_failure("missing states", [replay, bad])

        Path(bad).write_text('{"states":[{"op":"init","value":0,"amount":0},42]}\n', encoding="utf-8")
        h.expect_failure("invalid trace", [replay, bad])

        bad_lean = h.path("Bad.lean")
        Path(bad_lean).write_text("theorem unfinished : False := by sorry\n", encoding="utf-8")
        h.expect_failure("sorry", [raven("raven-lean"), "prove", bad_lean])

        counter = h.path("counter.qnt")
        Path(counter).write_text(
            sed_first(Path("specs/counter.qnt").read_text(encoding="utf-8"), "value <= 10", "value < 0"),
            encoding="utf-8",
        )
        h.expect_failure(
            "violation|invariant",
            [raven("raven-quint"), "simulate", counter, "safe", "1", "2", "42"],
        )


if __name__ == "__main__":
    main(run, "negative")
