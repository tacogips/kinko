"""Measure isolated kinko commands and in-process programs against Go."""

from argparse import ArgumentParser
from contextlib import ExitStack
from dataclasses import dataclass, field
import math
import os
from pathlib import Path
import re
import shutil
import statistics
import subprocess
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tests"))
import differential as harness
import oracle


CASE_FIELDS = harness.COMMON_FIELDS + " setup run reset lines warmup runs program go_ns labels no_reference timeout startup"


def parts_schema(value):
    harness.check_type(value, list, "file parts")
    for part in value:
        if isinstance(part, str):
            continue
        harness.fields(part, "count as parts", "count as parts")
        harness.check_type(part["count"], int, "count")
        harness.require(part["count"] >= 0, "count must be nonnegative")
        harness.check_type(part["as"], str, "as")
        harness.require(harness.IDENTIFIER.fullmatch(part["as"]) and part["as"] not in ("root", "hostname"),
                        "invalid or reserved generated name")
        parts_schema(part["parts"])


def validate_case(case):
    harness.fields(case, CASE_FIELDS, "name")
    harness.validate_common(case, generated=True)
    for data in case.get("files", {}).values():
        if not isinstance(data, str):
            parts_schema(data)
    for key, minimum in (("warmup", 0), ("runs", 1), ("timeout", 1)):
        if key in case:
            harness.check_type(case[key], int, key)
            harness.require(case[key] >= minimum, f"{key} must be at least {minimum}")
    for key in ("reset", "lines"):
        harness.strings(case.get(key, []), key)
    if "startup" in case:
        harness.fields(case, "name platforms startup warmup runs timeout", "name startup")
        harness.require(case["startup"] == "fake_bws", "unsupported startup benchmark program")
    elif "program" in case:
        harness.check_type(case["program"], str, "program")
        harness.require(case["program"], "empty program name")
        harness.require(not case.keys() & {"setup", "run"}, "program replaces setup and run")
        keys = case.keys() & {"go_ns", "labels", "no_reference"}
        harness.require(keys in ({"go_ns"}, {"labels", "no_reference"}),
                        "program requires go_ns or both labels and no_reference")
        if "go_ns" in case:
            times = harness.mapping(case["go_ns"], "go_ns")
            for value in times.values():
                harness.check_type(value, int, "Go timing")
                harness.require(value > 0, "Go timing must be positive")
            labels = list(times)
        else:
            labels = case["labels"]
            harness.strings(labels, "labels")
            harness.check_type(case["no_reference"], str, "no_reference")
            harness.require(case["no_reference"].strip(), "no_reference must give a reason")
        harness.require(labels and len(set(labels)) == len(labels), "expected distinct benchmark labels")
        for name in labels:
            harness.require(bool(name.strip()) and not any(ch in name for ch in "\t\r\n"),
                            "invalid benchmark label")
    else:
        harness.require("run" in case and not case.keys() & {"go_ns", "labels", "no_reference"},
                        "expected a command run or program")
        harness.check_type(case.get("setup", []), list, "setup")
        for step in case.get("setup", []):
            harness.validate_step(step, roles=False)
        harness.validate_step(case["run"], roles=False)
        harness.require("args" in case["run"], "measured run must invoke a program")
        harness.validate_observers([*case.get("setup", []), case["run"]])


def generate(spec, expand):
    def pieces(parts, counters):
        for part in parts:
            if isinstance(part, str):
                text = harness.PLACEHOLDER.sub(lambda match: str(counters[match[1]])
                                               if match[1] in counters else match[0], part)
                yield expand(text)
            else:
                for index in range(part["count"]):
                    yield from pieces(part["parts"], counters | {part["as"]: index})

    return expand(spec) if isinstance(spec, str) else "".join(pieces(spec, {}))


def copy_path(source, target):
    if harness.is_link(source):
        target.symlink_to(os.readlink(source), target_is_directory=source.is_dir())
    elif source.is_dir():
        shutil.copytree(source, target, symlinks=True)
    else:
        harness.require(source.is_file(), "benchmark reset only copies regular files, directories and links")
        shutil.copy2(source, target, follow_symlinks=False)


class Reset:
    def __init__(self, trial, names, storage):
        self.trial = trial
        self.backups = {}
        paths = sorted(harness.relative(trial.expand(name)) for name in names)
        for index, name in enumerate(paths):
            harness.require(not any(name == other or name.startswith(other + "/") for other in self.backups),
                            "benchmark reset paths overlap")
            path = harness.guarded(trial.path, name, leaf_link=True)
            if path.exists() or harness.is_link(path):
                storage.mkdir(mode=0o700, exist_ok=True)
                target = storage / str(index)
                copy_path(path, target)
                self.backups[name] = target
            else:
                self.backups[name] = None
        self.saved = trial.saved.copy()
        self.archives = trial.archives.copy()
        self.fixed_ids = trial.fixed_ids.copy()
        self.variable_config = trial.variable_config

    def restore(self):
        trial = self.trial
        trial.saved = self.saved.copy()
        trial.archives = self.archives.copy()
        trial.fixed_ids = self.fixed_ids.copy()
        trial.variable_config = self.variable_config
        for name, saved in self.backups.items():
            path = harness.guarded(trial.path, name, leaf_link=True)
            harness.remove_path(path, missing_ok=True)
            if saved is not None:
                harness.private_dirs(trial.path, path)
                copy_path(saved, path)


def line_counts(trial, names):
    counts = []
    for name in names:
        path = harness.guarded(trial.path, trial.expand(name))
        try:
            with path.open("rb") as file:
                counts.append(sum(1 for _ in file))
        except FileNotFoundError:
            counts.append(0)
    return counts


def check_exit(trial, step, result):
    if result.code != step["exit"]:
        stderr = trial.redact(harness.as_text(result.stderr))
        stdout = trial.redact(harness.as_text(result.stdout))
        raise harness.Invalid(f"expected exit {step['exit']}, got {result.code}; "
                              f"stderr={stderr!r}; stdout={stdout!r}")


def execute(trial, step, program, *, timeout, check_status=True):
    result = trial.command(step, program, timeout=timeout)
    if check_status:
        check_exit(trial, step, result)
    if step.get("masks"):
        harness.mask_streams(result.stdout, result.stderr, step["masks"],
                             harness.Window(trial.started, result.ended))
    for name in step.get("archives", {}):
        name = trial.expand(name)
        trial.archive(harness.guarded(trial.path, name), trial.archives[name],
                      harness.Window(trial.started, result.ended))
    return result


class Deviations:
    def __init__(self, steps, timeout):
        self.enabled = any(step.get("differs") for step in steps)
        self.active = {"Go": {}, "Odin": {}}
        self.reference = None
        self.timeout = timeout

    def step(self, label, trial, step, binary):
        result = None
        if not trial.setup(step):
            result = execute(trial, step, binary, timeout=self.timeout,
                             check_status=label == "Go" or not self.enabled)
        if self.enabled:
            snapshot = trial.snapshot(step, result, require_archives=False)
            if label == "Go":
                self.reference = snapshot
            harness.compare(step, 2, trial, self.reference, snapshot, self.active[label],
                            reference_only=label == "Go", strict=False)
        return result


def parse_timings(data, expected):
    timings = {}
    for line in data.splitlines():
        name, tab, ns = line.partition(b"\t")
        harness.require(name and tab and re.fullmatch(rb"[1-9][0-9]*", ns),
                        "in-process output must contain CASE<TAB>NANOSECONDS lines")
        label = name.decode("utf-8")
        harness.require(label not in timings, "duplicate in-process timing")
        timings[label] = int(ns)
    harness.require(timings.keys() == set(expected), "in-process labels differ from the registration")
    return timings


@dataclass
class Samples:
    timing: dict[str, list[int]] = field(default_factory=dict)
    peak: int = 0
    line_deltas: dict[str, list[int]] = field(default_factory=dict)

    def add(self, timings, result, names, deltas):
        self.peak = max(self.peak, result.peak_bytes)
        for label, elapsed in timings.items():
            self.timing.setdefault(label, []).append(elapsed)
        for name, delta in zip(names, deltas):
            self.line_deltas.setdefault(name, []).append(delta)


def startup_samples(name, programs, warmup, count, timeout):
    binary = programs("fake_bws")
    timings = []
    with harness.result_area("kinko-bench-fake-startup-") as area:
        # The fake derives its log directory from argv[0].
        executable = area / binary.name
        env = {"BWS_ACCESS_TOKEN": "fixture-kinko-token"}
        executable.symlink_to(binary)
        for index in range(warmup + count):
            started = time.perf_counter_ns()
            result = subprocess.run([executable, "--version"], cwd=area, env=env, capture_output=True,
                                    stdin=subprocess.DEVNULL, timeout=timeout)
            elapsed = time.perf_counter_ns() - started
            harness.require(result.returncode == 0 and result.stdout == b"bws 2.0.0" and not result.stderr,
                            "fake_bws startup returned an unexpected result")
            if index >= warmup:
                timings.append(elapsed)
    return {"fake_bws": Samples(timing={name: timings})}, {}


def benchmark(case, programs, *, reference_only=False, quick=False):
    redact = harness.Redactor(case.get("secrets", []))
    in_process = "program" in case
    if in_process and reference_only:
        return {}, {}
    warmup = 0 if quick else case.get("warmup", 1)
    count = 1 if quick else case.get("runs", 20)
    timeout = case.get("timeout", oracle.DEFAULT_TIMEOUT)
    if "startup" in case:
        return startup_samples(case["name"], programs, warmup, count, timeout)
    programs_to_run = {} if in_process else {"Go": oracle.ORACLE_BIN}
    if not reference_only:
        programs_to_run["Odin"] = programs(case["program"] if in_process else "kinko")
    step = {"args": [], "exit": 0} if in_process else case["run"]
    setup_steps = case.get("setup", [])
    deviations = Deviations([*setup_steps, step], timeout)
    line_names = case.get("lines", [])
    sizes = {}
    samples = {}
    label = ""
    try:
        with harness.result_area("kinko-harness-bench-") as area, ExitStack() as stack:
            trials = {}
            for label, binary in programs_to_run.items():
                root = stack.enter_context(oracle.Root(area / f"active-{label}"))
                trials[label] = harness.Trial(root, case, programs, redact, generate=generate,
                                               normalize_root=deviations.enabled)
                sizes[label] = binary.stat().st_size
                samples[label] = Samples()
            for setup in setup_steps:
                for label, trial in trials.items():
                    deviations.step(label, trial, setup, programs_to_run[label])
            resets = {label: Reset(trial, case.get("reset", []), area / f"reset-{label}")
                      for label, trial in trials.items()}
            setup_deviations = {label: values.copy() for label, values in deviations.active.items()}
            for index in range(warmup + count):
                deviations.active = {label: values.copy() for label, values in setup_deviations.items()}
                for label, trial in trials.items():
                    resets[label].restore()
                    before = line_counts(trial, line_names)
                    result = deviations.step(label, trial, step, programs_to_run[label])
                    after = line_counts(trial, line_names)
                    elapsed = (parse_timings(result.stdout, case.get("labels", case.get("go_ns"))) if in_process else
                               {case["name"]: max(1, round(result.seconds * 1_000_000_000))})
                    if index >= warmup:
                        samples[label].add(elapsed, result, line_names,
                                           [end - start for start, end in zip(before, after)])
    except (OSError, ValueError, RuntimeError, re.error, subprocess.SubprocessError) as exc:
        raise harness.Invalid(redact(f"{label}: {exc}")) from exc
    return samples, sizes


def stats(values):
    ordered = sorted(values)
    return statistics.median(ordered), ordered[math.ceil(0.95 * len(ordered)) - 1], ordered[0]


def report(case, samples, sizes, emit):
    for label, size in sizes.items():
        emit(f"  {label} binary: {size} bytes; peak memory: {samples[label].peak} bytes")
    recorded = case.get("go_ns", {})
    if recorded:
        emit("  Go baseline uses recorded timings.")
    for name, elapsed in sorted(recorded.items()):
        emit(f"  Go {name}: recorded {elapsed} ns")
    for label, measured in samples.items():
        for name, values in sorted(measured.timing.items()):
            median, p95, minimum = stats(values)
            line = (f"  {label} {name}: median {median:.0f} ns, p95 {p95} ns, min {minimum} ns "
                    f"({len(values)} samples)")
            if label == "Odin" and "no_reference" in case:
                line += f", {case['no_reference']}"
            elif label == "Odin":
                baseline = (statistics.median(samples["Go"].timing[name]) if "Go" in samples else recorded[name])
                line += f", {median / baseline:.3f}x Go"
                if median > baseline:
                    line += " (slower)"
            emit(line)
        for name, values in measured.line_deltas.items():
            median, _, minimum = stats(values)
            emit(f"  {label} {name}: lines added per run median {median:g}, min {minimum}, max {max(values)}")


def main(argv=None):
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("paths", nargs="*", type=Path, help="benchmark JSON files or directories")
    parser.add_argument("--cases", nargs="+", type=Path, help="benchmark JSON files or directories")
    parser.add_argument("--reference-only", action="store_true",
                        help="measure Go commands and standalone fixture startup")
    parser.add_argument("--quick", action="store_true", help="one measured iteration without warmup")
    options = parser.parse_args(argv)
    programs = harness.Programs(release=True)
    measured = skipped = failed = 0
    try:
        paths = harness.discover(options.paths + (options.cases or []) or
                                 [oracle.ROOT / "tests/bench"], recursive=False)
        with harness.isolated_bus():
            for path in paths:
                cases = harness.load_json(path)
                harness.check_type(cases, list, "benchmark file")
                harness.require(cases, "benchmark file has no cases")
                for case in cases:
                    redact = harness.Redactor([])
                    try:
                        validate_case(case)
                        redact = harness.Redactor(case.get("secrets", []))
                        reason = harness.skip_reason(case)
                        if reason:
                            print(redact(f"SKIP {case['name']}: {reason}"))
                            skipped += 1
                            continue
                        if options.reference_only and oracle.vector_mode() and case.keys().isdisjoint(("program", "startup")):
                            omitted = 1 if options.quick else case.get("warmup", 1) + case.get("runs", 20)
                            oracle.omitted_live(omitted,
                                                redact(f"benchmark iterations for {case['name']}"))
                            skipped += 1
                            continue
                        samples, sizes = benchmark(case, programs, quick=options.quick,
                                                   reference_only=options.reference_only)
                        if samples:
                            print(redact(f"MEASURED {case['name']}"))
                            measured += 1
                        else:
                            print(redact(f"SKIP {case['name']}: in-process case has only recorded Go timings"))
                            skipped += 1
                        report(case, samples, sizes, lambda line: print(redact(line)))
                    except (OSError, ValueError, RuntimeError, re.error, subprocess.SubprocessError) as exc:
                        print(redact(f"FAIL {path.name}: {exc}"), file=sys.stderr)
                        failed += 1
    except (OSError, ValueError, RuntimeError, re.error, subprocess.SubprocessError) as exc:
        print(f"FAIL {exc}", file=sys.stderr)
        failed += 1
    print(f"Benchmarks: {measured} measured, {skipped} skipped, {failed} failed.")
    return int(failed > 0)


if __name__ == "__main__":
    sys.exit(main())
