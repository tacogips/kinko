"""Python port of tests/stage3_quint_connect.sh: codegen, typed drivers, mutants, shrinking."""

from __future__ import annotations

import os
import shutil
import stat
import sys
from pathlib import Path

from _port_base_common import (
    SKIP_MODEL_CHECK,
    Harness,
    TestFailure,
    eprint,
    load_states,
    main,
    raven,
    read_text,
)

ADAPTER = "examples/kv_lease/kv_lease_adapter.gen.odin"
QUINT = raven("raven-quint")


def run() -> None:
    with Harness("stage3") as h:
        d = h.dir
        backup: list[str] = []  # non-empty while the adapter is tampered

        def restore() -> None:
            if backup:
                shutil.copyfile(backup[0], ADAPTER)

        h.on_exit(restore)

        print("== unit tests ==", flush=True)
        h.run([
            "odin", "test", "quint-odin", "-vet", "-o:none",
            "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{h.path('itf_test')}",
        ])

        print("== codegen: fresh output matches checked-in files ==", flush=True)
        h.run([QUINT, "check-codegen", "examples/counter_declarative/raven.model.json", "examples/kv_lease/raven.model.json"])

        print("== codegen: edited generated file is rejected ==", flush=True)
        bak = h.path("adapter.bak")
        shutil.copyfile(ADAPTER, bak)
        backup.append(bak)
        with open(ADAPTER, "a", encoding="utf-8") as fh:
            fh.write("// tampered\n")
        h.expect_failure("stale or edited", [QUINT, "check-codegen", "examples/kv_lease/raven.model.json"])
        shutil.copyfile(bak, ADAPTER)
        backup.clear()
        h.run([QUINT, "check-codegen", "examples/kv_lease/raven.model.json"])

        print("== codegen: unsupported schemas fail closed ==", flush=True)
        cases = [
            ("keyword.json", '{"spec":"tests/codegen_negative/keyword_field.qnt","package":"main","prefix":"kw","action":{"vars":["op"]}}', "Odin keyword"),
            ("plain.json", '{"spec":"tests/codegen_negative/plain_action.qnt","package":"main","prefix":"pa","action":{"var":"op"}}', "named sum type"),
            ("missing.json", '{"spec":"tests/codegen_negative/plain_action.qnt","package":"main","prefix":"pa","action":{"vars":["nope"]}}', "not declared"),
        ]  # fmt: skip
        for name, manifest, pattern in cases:
            Path(h.path(name)).write_text(manifest + "\n", encoding="utf-8")
            h.expect_failure(pattern, [QUINT, "codegen", h.path(name)])
        if Path(h.path("kw_types.gen.odin")).exists() or Path(h.path("pa_types.gen.odin")).exists():
            raise TestFailure("failed codegen left generated files behind")

        print("== model checking (TLC) ==", flush=True)
        if SKIP_MODEL_CHECK:
            print("SKIPPED (RAVEN_PY_SKIP_MODEL_CHECK=1)", flush=True)
        else:
            h.run([QUINT, "verify", "specs/counter.qnt", "--backend", "tlc", "--invariant", "safe"])
            h.run([QUINT, "verify", "specs/kv_lease.qnt", "--backend", "tlc", "--invariant", "safe"])

        print("== build runners ==", flush=True)
        counter = h.path("counter_declarative")
        kv = h.path("kv_lease")
        counter_mutant = h.path("counter_mutant")
        kv_mutant = h.path("kv_lease_mutant")
        h.run(["odin", "build", "examples/counter_declarative", "-o:none", f"-out:{counter}"])
        h.run(["odin", "build", "examples/kv_lease", "-o:none", f"-out:{kv}"])
        h.run(["odin", "build", "examples/counter_declarative", "-o:none", f"-out:{counter_mutant}", "-define:RAVEN_COUNTER_CAP=11"])
        h.run(["odin", "build", "examples/kv_lease", "-o:none", f"-out:{kv_mutant}", "-define:RAVEN_KV_KEEP_EXPIRED=true"])

        print("== real Quint traces replay on the clean implementations ==", flush=True)
        h.run(
            [
                "quint", "run", "specs/counter.qnt", "--backend", "rust", "--invariant", "safe",
                "--max-samples", "30", "--n-traces", "30", "--max-steps", "20", "--seed", "7",
                "--out-itf", f"{d}/counter_{{seq}}.itf.json", "--verbosity", "1",
            ]
        )  # fmt: skip
        h.run(
            [
                "quint", "run", "specs/kv_lease.qnt", "--backend", "rust", "--invariant", "safe",
                "--max-samples", "60", "--n-traces", "60", "--max-steps", "14", "--seed", "7",
                "--out-itf", f"{d}/kv_{{seq}}.itf.json", "--verbosity", "1",
            ]
        )  # fmt: skip
        counter_traces = sorted(str(p) for p in Path(d).glob("counter_*.itf.json"))
        kv_traces = sorted(str(p) for p in Path(d).glob("kv_*.itf.json"))
        if not (len(counter_traces) == 30 and len(kv_traces) == 60):
            raise TestFailure("Incomplete trace sets")
        h.run([counter, *counter_traces])
        h.run([kv, *kv_traces])

        def mutant(name: str, clean: str, bad: str, pattern: str, regression: str, traces: list[str]) -> None:
            print(f"== mutant: {name} ==", flush=True)
            failing = h.first_failing(bad, traces)
            if failing is None:
                raise TestFailure(f"{name}: no trace killed the mutant")
            h.expect_failure(pattern, [bad, failing])
            print(h.log_text(), end="", flush=True)
            short = h.path(f"{name}.short.json")
            h.run(["python", "quint-odin/shrink.py", failing, short, "--runner", bad])
            # shrunk trace: fails identically on the mutant, passes on the clean build
            h.expect_failure(pattern, [bad, short])
            h.run([clean, short])
            # the checked-in minimal regression trace keeps failing / passing
            h.expect_failure(pattern, [bad, regression])
            h.run([clean, regression])
            orig = len(load_states(failing))
            shrunk = len(load_states(short))
            print(f"{name}: shrunk {orig} -> {shrunk} states", flush=True)
            if not shrunk <= orig:
                raise TestFailure(f"{name}: shrinking grew the trace")

        mutant("counter_cap", counter, counter_mutant, "kind STATE_MISMATCH",
               "tests/regression/counter_cap_mutant.itf.json", counter_traces)  # fmt: skip
        h.require_log("field value: expected 10 actual 11")
        mutant("kv_keep_expired", kv, kv_mutant, "kind STATE_MISMATCH",
               "tests/regression/kv_keep_expired_mutant.itf.json", kv_traces)  # fmt: skip
        h.require_log("field (store|active): expected")

        print("== driver failure kinds on tampered kv_lease traces ==", flush=True)
        base = kv_traces[0]
        # pick a trace that contains a Tick for the reject mode
        tick_trace = next((t for t in kv_traces if '"tag":"Tick"' in read_text(t)), None)
        if tick_trace is None:
            raise TestFailure("no kv_lease trace contains a Tick")
        h.run(["python", "tests/tamper_kv.py", tick_trace, h.path("reject.json"), "reject"])
        h.expect_failure("kind ACTION_REJECTED", [kv, h.path("reject.json")])
        h.run(["python", "tests/tamper_kv.py", base, h.path("decode.json"), "decode"])
        h.expect_failure("kind DECODE", [kv, h.path("decode.json")])
        h.run(["python", "tests/tamper_kv.py", base, h.path("state.json"), "state"])
        h.expect_failure("field clock: expected 5 actual", [kv, h.path("state.json")])
        Path(h.path("empty.json")).write_text('{"states":[]}\n', encoding="utf-8")
        h.expect_failure("missing states", [kv, h.path("empty.json")])
        Path(h.path("dup.json")).write_text('{"states":[{"a":1,"a":2}]}\n', encoding="utf-8")
        h.expect_failure("kind PARSE", [kv, h.path("dup.json")])

        print("== shrink fails closed on a passing trace and on a bad runner ==", flush=True)
        h.expect_failure(
            "Trace passes replay",
            ["python", "quint-odin/shrink.py", base, h.path("never.json"), "--runner", kv],
        )
        crash = Path(h.path("crash.py"))
        crash.write_text(f"#!{sys.executable}\nraise SystemExit(7)\n", encoding="utf-8")
        crash.chmod(crash.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
        h.expect_failure(
            "crashed or failed without a step diagnostic",
            ["python", "quint-odin/shrink.py", base, h.path("never2.json"), "--runner", str(crash)],
        )


if __name__ == "__main__":
    main(run, "stage3_quint_connect")
