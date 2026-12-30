"""Measure isolated kinko commands and in-process programs against Go."""

from argparse import ArgumentParser
from contextlib import ExitStack
from dataclasses import dataclass, field
import hashlib
import json
import math
import os
from pathlib import Path
import random
import re
import shutil
import statistics
import subprocess
import sys
import time
from typing import Iterator, NamedTuple

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tests"))
import differential as harness
import oracle


COMMON_FIELDS = harness.COMMON_FIELDS + " warmup runs timeout"
COMPARE_FIELDS = "name of minus to limit no_limit advisory allowance_ns allowance_reason bytes"
NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")
ERRORS = (OSError, ValueError, RuntimeError, OverflowError, re.error, subprocess.SubprocessError)
POLL = 0.0002


def name_field(value, label):
    harness.check_type(value, str, label)
    harness.require(NAME.fullmatch(value), f"invalid {label}")


def registered_name(value):
    name_field(value, "registered program")
    harness.require(value != "Go", "Go is reserved for the reference")


def name_list(values, label):
    harness.strings(values, label)
    for value in values:
        name_field(value, label)
    harness.require(len(set(values)) == len(values), f"duplicate {label}")


def integer(value, minimum, label):
    harness.check_type(value, int, label)
    harness.require(value >= minimum, f"{label} must be at least {minimum}")


def number(value, label, *, positive=True):
    harness.require(type(value) in (int, float), f"{label} must be a number")
    harness.require(math.isfinite(value) and (value > 0 if positive else value >= 0),
                    f"invalid {label}")


def reason(value, label):
    harness.check_type(value, str, label)
    harness.require(value.strip(), f"{label} must give a reason")


def validate_comparisons(comparisons, members, *, program=False):
    harness.check_type(comparisons, list, "compare")
    harness.require(comparisons, "compare must have at least one comparison")
    names = []
    for comparison in comparisons:
        harness.fields(comparison, COMPARE_FIELDS, "name of" + (" to" if program else ""))
        names.append(comparison["name"])
        references = ["of"]
        if "to" in comparison:
            harness.require(program, "to is only allowed for a program")
            references.append("to")
        if "minus" in comparison:
            references.append("minus")
        for field in references:
            name_field(comparison[field], field)
            harness.require(comparison[field] in members, f"unknown comparison member: {field}")
        if "minus" in comparison:
            harness.require(comparison["minus"] not in (comparison["of"], comparison.get("to")),
                            "minus must name a different member from of and to")
        harness.require(("limit" in comparison) != ("no_limit" in comparison),
                        "comparison requires exactly one of limit and no_limit")
        if "limit" in comparison:
            number(comparison["limit"], "limit")
        else:
            reason(comparison["no_limit"], "no_limit")
        if "advisory" in comparison:
            harness.require("limit" in comparison, "advisory requires limit")
            harness.check_type(comparison["advisory"], bool, "advisory")
        if "bytes" in comparison:
            integer(comparison["bytes"], 1, "bytes")
        if "allowance_ns" in comparison:
            harness.require("limit" in comparison and "allowance_reason" in comparison,
                            "allowance_ns requires limit and allowance_reason")
            integer(comparison["allowance_ns"], 0, "allowance_ns")
            reason(comparison["allowance_reason"], "allowance_reason")
        else:
            harness.require("allowance_reason" not in comparison, "allowance_reason requires allowance_ns")
    name_list(names, "comparison name")


def validate_setup(step):
    harness.check_type(step, dict, "setup step")
    if "move" in step:
        harness.fields(step, "move", "move")
        harness.string_map(step["move"], "move")
        harness.require(step["move"], "move needs at least one source and target")
        for source, target in step["move"].items():
            harness.relative(source, pattern=True)
            harness.relative(target)
    elif "program" in step:
        registered_name(step["program"])
        harness.validate_step({key: value for key, value in step.items() if key != "program"}, roles=False)
        harness.require("args" in step and "differs" not in step, "setup program needs a command without differs")
    else:
        harness.validate_step(step, roles=False)


def line_names(paths):
    names = [path.rsplit("/", 1)[-1] for path in paths]
    harness.require(all(names) and len(set(names)) == len(names) and not any("{" in name for name in names),
                    "lines must have distinct last elements without placeholders")
    return names


def case_kind(case):
    return next((kind for key, kind in (("members", "group"), ("program", "program"),
                                        ("startup", "startup")) if key in case), "run")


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
    harness.fields(case, COMMON_FIELDS +
                   " setup run reset lines program go_ns labels no_reference startup members compare limit peak_limit",
                   "name")
    harness.validate_common(case, generated=True)
    name_field(case["name"], "case name")
    for program in case.get("links", {}).values():
        registered_name(program)
    for data in case.get("files", {}).values():
        if not isinstance(data, str):
            parts_schema(data)
    for key, minimum in (("warmup", 0), ("runs", 1), ("timeout", 1)):
        if key in case:
            integer(case[key], minimum, key)
    for key in ("reset", "lines"):
        harness.strings(case.get(key, []), key)
    for path in case.get("lines", []):
        harness.relative(path)
    line_names(case.get("lines", []))
    for key in ("limit", "peak_limit"):
        if key in case:
            number(case[key], key)
    kind = case_kind(case)
    if kind == "startup":
        harness.fields(case, "name platforms startup warmup runs timeout", "name startup")
        harness.require(case["startup"] == "fake_bws", "unsupported startup benchmark program")
        return
    if kind == "program":
        harness.fields(case, COMMON_FIELDS + " program go_ns labels no_reference compare reset", "program")
        registered_name(case["program"])
        keys = case.keys() & {"go_ns", "labels", "no_reference"}
        harness.require(keys in ({"go_ns"}, {"labels", "no_reference"}),
                        "program requires go_ns or both labels and no_reference")
        if "go_ns" in case:
            times = harness.mapping(case["go_ns"], "go_ns")
            harness.require("compare" not in case, "historical values cannot be compared")
            for value in times.values():
                integer(value, 1, "Go timing")
            labels = list(times)
        else:
            labels = case["labels"]
            reason(case["no_reference"], "no_reference")
        name_list(labels, "benchmark label")
        harness.require(labels, "expected at least one benchmark label")
        if "compare" in case:
            validate_comparisons(case["compare"], labels, program=True)
        return
    setup = case.get("setup", [])
    harness.check_type(setup, list, "setup")
    for step in setup:
        validate_setup(step)
    if kind == "run":
        harness.fields(case, COMMON_FIELDS + " setup reset lines run limit peak_limit", "run")
        harness.validate_step(case["run"], roles=False)
        harness.require("args" in case["run"], "measured run must invoke a program")
        harness.validate_observers([*setup, case["run"]])
        return
    harness.fields(case, COMMON_FIELDS + " setup reset members compare peak_limit", "members compare")
    members = harness.mapping(case["members"], "members")
    harness.require(members, "group needs at least one member")
    for name, step in members.items():
        name_field(name, "member name")
        harness.fields(step, "args exit at stdin env stderr min_peak", "args exit")
        harness.validate_step({key: value for key, value in step.items() if key not in ("stderr", "min_peak")},
                              roles=False)
        if "stderr" in step:
            harness.check_type(step["stderr"], str, "stderr")
        if "min_peak" in step:
            integer(step["min_peak"], 1, "min_peak")
    validate_comparisons(case["compare"], members)
    harness.validate_observers([*setup, *members.values()])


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
    result = trial.command(step, program, timeout=timeout, poll=POLL)
    if check_status:
        check_exit(trial, step, result)
    if "stderr" in step:
        harness.require(result.stderr == harness.as_bytes(trial.expand(step["stderr"])),
                        "stderr differs from the expected text")
    if step.get("masks"):
        harness.mask_streams(result.stdout, result.stderr, step["masks"],
                             harness.Window(trial.started, result.ended))
    for name in step.get("archives", {}):
        name = trial.expand(name)
        trial.archive(harness.guarded(trial.path, name), trial.archives[name],
                      harness.Window(trial.started, result.ended))
    return result


def setup_move(trial, paths):
    for source, target in paths.items():
        source = harness.relative(trial.expand(source), pattern=True)
        target = harness.guarded(trial.path, trial.expand(target))
        matches = [path for path in harness.paths_in(trial.path)
                   if harness.matches(source, path.relative_to(trial.path).as_posix())
                   and not path.is_symlink() and path.is_file()]
        harness.require(len(matches) == 1, "move must match exactly one file")
        harness.require(not target.exists(), "move target already exists")
        harness.private_dirs(trial.path, target)
        matches[0].rename(target)


class Deviations:
    def __init__(self, steps, timeout):
        self.enabled = any(step.get("differs") for step in steps)
        self.active = {"Go": {}, "Odin": {}}
        self.reference = None
        self.timeout = timeout

    def step(self, label, trial, step, binary, programs):
        result = None
        if "move" in step:
            setup_move(trial, step["move"])
        elif not trial.setup(step):
            if "program" in step:
                binary = programs(step["program"])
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
    cpu_ns: list[int | None] = field(default_factory=list)
    peaks: list[int] = field(default_factory=list)

    def add(self, timings, result, names, deltas, *, in_process):
        self.cpu_ns.append(None if in_process else cpu_ns(result))
        self.peaks.append(result.peak_bytes)
        self.peak = max(self.peak, result.peak_bytes)
        for label, elapsed in timings.items():
            self.timing.setdefault(label, []).append(elapsed)
        for name, delta in zip(names, deltas):
            self.line_deltas.setdefault(name, []).append(delta)


class Sample(NamedTuple):
    ns: int
    cpu_ns: int | None
    peak: int | None


Block = dict[tuple[str, str], Sample]


def cpu_ns(result):
    return round(result.cpu_seconds * 1_000_000_000)


def wall_ns(result):
    return max(1, round(result.seconds * 1_000_000_000))


def samples_block(samples, index) -> Block:
    return {(name, label): Sample(values[index], measured.cpu_ns[index] if measured.cpu_ns else None,
                                 measured.peaks[index] if measured.peaks else None)
            for label, measured in samples.items() for name, values in measured.timing.items()}


def startup_samples(name, programs, warmup, count, timeout, on_block):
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
                timings.append(max(1, elapsed))
                if on_block is not None:
                    on_block({(name, "fake_bws"): Sample(timings[-1], None, None)}, {})
    return {"fake_bws": Samples(timing={name: timings})}, {}


def benchmark(case, programs, *, reference_only=False, quick=False, on_block=None):
    """Run a plain case, retaining the earlier Samples interface."""
    redact = harness.Redactor(case.get("secrets", []))
    in_process = "program" in case
    if in_process and reference_only:
        return {}, {}
    warmup = 0 if quick else case.get("warmup", 1)
    count = 1 if quick else case.get("runs", 20)
    timeout = case.get("timeout", oracle.DEFAULT_TIMEOUT)
    if "startup" in case:
        return startup_samples(case["name"], programs, warmup, count, timeout, on_block)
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
                    deviations.step(label, trial, setup, programs_to_run[label], programs)
            resets = {label: Reset(trial, case.get("reset", []), area / f"reset-{label}")
                      for label, trial in trials.items()}
            setup_deviations = {label: values.copy() for label, values in deviations.active.items()}
            for index in range(warmup + count):
                deviations.active = {label: values.copy() for label, values in setup_deviations.items()}
                for label, trial in trials.items():
                    resets[label].restore()
                    before = line_counts(trial, line_names)
                    result = deviations.step(label, trial, step, programs_to_run[label], programs)
                    after = line_counts(trial, line_names)
                    elapsed = (parse_timings(result.stdout, case.get("labels", case.get("go_ns"))) if in_process else
                               {case["name"]: wall_ns(result)})
                    if index >= warmup:
                        samples[label].add(elapsed, result, line_names,
                                           [end - start for start, end in zip(before, after)],
                                           in_process=in_process)
                if index >= warmup and on_block is not None:
                    on_block(samples_block(samples, index - warmup),
                             {label: {name: values[-1] for name, values in measured.line_deltas.items()}
                              for label, measured in samples.items()})
    except ERRORS as exc:
        raise harness.Invalid(redact(f"{label}: {exc}")) from exc
    return samples, sizes


def run_group(case, programs, *, warmup, count, reference_only=False) -> Iterator[Block]:
    redact = harness.Redactor(case.get("secrets", []))
    timeout = case.get("timeout", oracle.DEFAULT_TIMEOUT)
    binaries = {"Go": oracle.ORACLE_BIN}
    if not reference_only:
        binaries["Odin"] = programs("kinko")
    setup_steps = case.get("setup", [])
    deviations = Deviations(setup_steps, timeout)
    members = list(case["members"])
    label = ""
    try:
        with harness.result_area("kinko-harness-bench-") as area, ExitStack() as stack:
            trials = {}
            for label in binaries:
                root = stack.enter_context(oracle.Root(area / f"active-{label}"))
                trials[label] = harness.Trial(root, case, programs, redact, generate=generate,
                                               normalize_root=deviations.enabled)
            for setup in setup_steps:
                for label, trial in trials.items():
                    deviations.step(label, trial, setup, binaries[label], programs)
            resets = {label: Reset(trial, case.get("reset", []), area / f"reset-{label}")
                      for label, trial in trials.items()}
            for index in range(warmup + count):
                first = index % len(members)
                order = list(binaries) if index % 2 == 0 else list(reversed(binaries))
                block = {}
                for member in members[first:] + members[:first]:
                    step = case["members"][member]
                    for label in order:
                        resets[label].restore()
                        result = execute(trials[label], step, binaries[label], timeout=timeout)
                        harness.require(result.peak_bytes >= step.get("min_peak", 0),
                                        f"{member} peak is below min_peak")
                        block[member, label] = Sample(wall_ns(result), cpu_ns(result), result.peak_bytes)
                if index >= warmup:
                    yield block
    except ERRORS as exc:
        raise harness.Invalid(redact(f"{label}: {exc}")) from exc


def costs(blocks, program, of, minus=None) -> list[int]:
    try:
        return [block[of, program].ns - (block[minus, program].ns if minus is not None else 0)
                for block in blocks]
    except KeyError as exc:
        raise harness.Invalid(f"missing comparison sample: {exc.args[0]}") from exc


def resample(rng, base, odin):
    indices = rng.choices(range(len(base)), k=len(base))
    return [base[index] for index in indices], [odin[index] for index in indices]


@dataclass(frozen=True)
class Verdict:
    base_ns: float
    odin_ns: float
    nonpositive: tuple[int, int]
    unstable: float
    ratio: float | None
    ratio_low: float | None
    ratio_high: float | None
    excess_ns: float | None
    excess_low: float | None
    excess_high: float | None
    verdict: str


def interval(values):
    if not values:
        return None, None
    values.sort()
    return values[249], values[9749]


def judge(base, odin, limit: float | None, *, seed: str, allowance_ns=0, positive=False) -> Verdict:
    harness.require(len(base) == len(odin) and base, "comparison needs paired samples")
    base_ns, odin_ns = statistics.median(base), statistics.median(odin)
    nonpositive = sum(value <= 0 for value in base), sum(value <= 0 for value in odin)
    rng = random.Random(seed)
    unstable = 0
    ratios, excesses = [], []
    for _ in range(10_000):
        draw_base, draw_odin = resample(rng, base, odin)
        g, o = statistics.median(draw_base), statistics.median(draw_odin)
        unstable += g <= 0 or (positive and o <= 0)
        ratios.append(o / g if g > 0 else math.inf)
        if limit is not None:
            excesses.append(o - limit * g - allowance_ns)
    unstable /= 10_000
    ratio_low, ratio_high = interval(ratios)
    excess_low, excess_high = interval(excesses)
    verdict = "none"
    if limit is not None:
        if len(base) < 10 or unstable > 0.025:
            verdict = "inconclusive"
        elif excess_high <= 0:
            verdict = "within"
        elif excess_low > 0:
            verdict = "above"
        else:
            verdict = "inconclusive"
    return Verdict(base_ns, odin_ns, nonpositive, unstable,
                   odin_ns / base_ns if base_ns > 0 else None, ratio_low, ratio_high,
                   odin_ns - limit * base_ns - allowance_ns if limit is not None else None,
                   excess_low, excess_high, verdict)


def stats(values):
    ordered = sorted(values)
    return (statistics.median(ordered), ordered[math.ceil(0.05 * len(ordered)) - 1],
            ordered[math.ceil(0.95 * len(ordered)) - 1], ordered[0])


def report(case, samples, sizes, emit):
    """Print member measurements for both a live run and a saved sample file."""
    recorded = case.get("go_ns", {})
    for name, elapsed in sorted(recorded.items()):
        emit(f"  Go {name}: recorded {elapsed} ns, historical Go value, not measured in this run")
    for label, measured in samples.items():
        if label in sizes:
            emit(f"  {label} binary: {sizes[label]} bytes; peak memory: {measured.peak} bytes")
        for name, values in sorted(measured.timing.items()):
            median, p05, p95, minimum = stats(values)
            line = (f"  {label} {name}: median {median:.0f} ns, p05 {p05} ns, "
                    f"p95 {p95} ns, min {minimum} ns ({len(values)} samples)")
            if label == "Odin" and "no_reference" in case:
                line += f", {case['no_reference']}"
            elif label == "Odin" and ("Go" in samples or name in recorded):
                live = "Go" in samples
                baseline = statistics.median(samples["Go"].timing[name]) if live else recorded[name]
                line += f", {median / baseline:.3f}x Go"
                if live and median > baseline:
                    line += " (slower)"
            emit(line)
        for name, values in measured.line_deltas.items():
            median, _, _, minimum = stats(values)
            emit(f"  {label} {name.rsplit('/', 1)[-1]}: lines added per run median {median:g}, "
                 f"min {minimum}, max {max(values)}")


def ratio_text(value):
    if value is None:
        return "undefined"
    return "unbounded" if math.isinf(value) else f"{value:.3f}x"


def ratio_interval(verdict):
    return (f"{ratio_text(verdict.ratio)} "
            f"[{ratio_text(verdict.ratio_low)}, {ratio_text(verdict.ratio_high)}]")


def report_comparison(name, comparison, blocks, *, quick, program, emit):
    label = comparison["name"]
    of, minus = comparison["of"], comparison.get("minus")
    base_program, base_member, base_minus = (
        ("Odin", comparison["to"], None) if program else ("Go", of, minus)
    )
    limit = comparison.get("limit")
    seed = f"{name}/{label}/42"
    verdict = judge(costs(blocks, base_program, base_member, base_minus), costs(blocks, "Odin", of, minus),
                    limit, seed=seed, allowance_ns=comparison.get("allowance_ns", 0), positive=program)
    base_label = base_member if program else "Go"
    emit(f"  {name}/{label}: {base_label} {verdict.base_ns / 1e6:.3f} ms, "
         f"Odin {verdict.odin_ns / 1e6:.3f} ms, ratio {ratio_interval(verdict)}")
    cpu = [{key: Sample(value.cpu_ns, None, None) for key, value in block.items()} for block in blocks]
    has_cpu = all(value.ns is not None for block in cpu for value in block.values())
    if has_cpu:
        cpu_verdict = judge(costs(cpu, base_program, base_member, base_minus),
                            costs(cpu, "Odin", of, minus), None, seed=seed)
        emit(f"    CPU ratio {ratio_interval(cpu_verdict)}")
    if "bytes" in comparison:
        mib = comparison["bytes"] / (1024 * 1024)
        emit(f"    {base_label} {verdict.base_ns / (1e6 * mib):.3f} ms/MiB, "
             f"Odin {verdict.odin_ns / (1e6 * mib):.3f} ms/MiB")
        if has_cpu:
            emit(f"    CPU {base_label} {cpu_verdict.base_ns / (1e6 * mib):.3f} ms/MiB, "
                 f"Odin {cpu_verdict.odin_ns / (1e6 * mib):.3f} ms/MiB")
    status = "inconclusive" if quick and limit is not None else verdict.verdict
    emit(f"    nonpositive blocks {verdict.nonpositive[0]}/{verdict.nonpositive[1]} of {len(blocks)}, "
         f"{verdict.unstable:.2%} unstable resamples; verdict {status}")
    if limit is None:
        emit(f"    no limit: {comparison['no_limit']}")
    else:
        emit(f"    limit {limit:g}x{' (advisory)' if comparison.get('advisory') else ''}, "
             f"excess {verdict.excess_ns / 1e6:.3f} ms "
             f"[{verdict.excess_low / 1e6:.3f}, {verdict.excess_high / 1e6:.3f}]")
        if "allowance_ns" in comparison:
            emit(f"    allowance {comparison['allowance_ns']} ns: {comparison['allowance_reason']}")
    return status == "above" or (status == "inconclusive" and not comparison.get("advisory"))


def describe_program(path):
    with path.open("rb") as file:
        return {"sha256": hashlib.file_digest(file, "sha256").hexdigest(), "bytes": os.fstat(file.fileno()).st_size}


def comparisons_for(case):
    if "compare" in case:
        return case["compare"]
    if "limit" in case:
        return [{"name": case["name"], "of": case["name"], "limit": case["limit"]}]
    return []


def selected_cases(cases, selectors):
    if not selectors:
        return cases
    items = {case["name"]: case for case in cases}
    choices = {case["name"]: set() for case in cases}
    whole = set()
    for selector in selectors:
        name, slash, comparison = selector.partition("/")
        harness.require(name in items, f"unknown --only name: {selector}")
        if slash:
            harness.require(any(c["name"] == comparison for c in comparisons_for(items[name])),
                            f"unknown --only name: {selector}")
            choices[name].add(comparison)
        else:
            whole.add(name)
    selected = []
    for case in cases:
        name = case["name"]
        if name in whole:
            selected.append(case)
        elif choices[name]:
            chosen = [c for c in comparisons_for(case) if c["name"] in choices[name]]
            current = dict(case, compare=chosen) if "compare" in case else case
            if "members" in case:
                needed = {c[field] for c in chosen for field in ("of", "minus") if field in c}
                current["members"] = {name: member for name, member in case["members"].items() if name in needed}
            selected.append(current)
    return selected


def sample_case(case, runs, warmup, *, reference_only):
    kind = case_kind(case)
    entries = {"Go": "Go"}
    if not reference_only:
        entries["Odin"] = "kinko"
    if kind == "startup":
        entries = {"fake_bws": "fake_bws"}
    elif kind == "program":
        entries = {"Odin": case["program"]}
    helpers = set(case.get("links", {}).values())
    helpers.update(step["program"] for step in case.get("setup", []) if "program" in step)
    members = list(case.get("members", case.get("labels", case.get("go_ns", [case["name"]]))))
    data = dict(name=case["name"], kind=kind, complete=False, runs=runs, warmup=warmup, uses=entries,
                helpers=sorted(helpers), members=members, load=[], blocks=[])
    redact = harness.Redactor(case.get("secrets", []))
    for key in ("limit", "peak_limit", "go_ns"):
        if key in case:
            data[key] = case[key]
    if "no_reference" in case:
        data["no_reference"] = redact(case["no_reference"])
    if "compare" in case:
        data["compare"] = [{key: redact(value) if key in ("no_limit", "allowance_reason") else value
                            for key, value in comparison.items() if key in COMPARE_FIELDS.split()}
                           for comparison in case["compare"]]
    if kind == "group":
        data["min_peak"] = {member: step["min_peak"] for member, step in case["members"].items()
                            if "min_peak" in step}
    if kind == "run" and case.get("lines"):
        data["line_deltas"] = {name: {label: [] for label in entries} for name in line_names(case["lines"])}
    return data


def record_case(case, data, programs, *, reference_only):
    def keep(block, deltas=None):
        data["blocks"].append([[member, label, *sample] for (member, label), sample in block.items()])
        if "line_deltas" in data and deltas is not None:
            for label, lines in deltas.items():
                for path, delta in lines.items():
                    data["line_deltas"][path.rsplit("/", 1)[-1]][label].append(delta)
    data["load"].append(os.getloadavg())
    try:
        if data["kind"] == "group":
            for block in run_group(case, programs, warmup=data["warmup"], count=data["runs"],
                                   reference_only=reference_only):
                keep(block)
        else:
            settings = dict(case, warmup=data["warmup"], runs=data["runs"])
            benchmark(settings, programs, reference_only=reference_only, on_block=keep)
    finally:
        data["complete"] = len(data["blocks"]) == data["runs"]
        data["load"].append(os.getloadavg())


def report_record(data, programs, *, quick, reference_only, emit=print):
    name = data["name"]
    before, after = (" ".join(f"{value:.2f}" for value in load) for load in data["load"])
    emit(f"  {name} load average: before {before}, after {after}")
    if not data["complete"]:
        emit(f"INCOMPLETE {name}: {len(data['blocks'])} of {data['runs']} blocks, no verdict")
        return False
    emit(f"MEASURED {name}")
    blocks = [{(member, label): Sample(ns, cpu, peak) for member, label, ns, cpu, peak in block}
              for block in data["blocks"]]
    samples = {label: Samples() for label in data["uses"]}
    peaks = {}
    for label, measured in samples.items():
        for member in data["members"]:
            values = [block[member, label] for block in blocks]
            measured.timing[member] = [sample.ns for sample in values]
            if values[0].peak is not None:
                peaks[member, label] = max(sample.peak for sample in values)
        measured.peak = max((peaks[m, label] for m in data["members"] if (m, label) in peaks), default=0)
        measured.line_deltas = {name: values[label] for name, values in data.get("line_deltas", {}).items()}
    sizes = {label: programs[key]["bytes"] for label, key in data["uses"].items() if label != "fake_bws"}
    report(data, samples, sizes, emit)
    for (member, label), peak in peaks.items():
        emit(f"  {label} {member}: peak {peak} bytes")
    if reference_only:
        return False
    broken = False
    for comparison in comparisons_for(data):
        broken |= report_comparison(name, comparison, blocks, quick=quick, program=data["kind"] == "program",
                                    emit=emit)
    if "peak_limit" in data:
        limit = data["peak_limit"]
        for member in data["members"]:
            go, odin = peaks[member, "Go"], peaks[member, "Odin"]
            ratio = odin / go if go else (math.inf if odin else 1.0)
            above = odin > limit * go
            emit(f"  {name}/{member}: peak ratio {ratio_text(ratio)} (limit {limit:g}x): "
                 f"{'above' if above else 'within'}")
            broken |= above
    return broken


def validate_record(case, *, quick, reference_only):
    required = "name kind complete warmup runs uses helpers members load blocks"
    harness.check_type(case, dict, "sample case")
    kind = case.get("kind")
    harness.require(kind in ("group", "run", "program", "startup"), "invalid sample case kind")
    allowed = required
    if kind == "group":
        required += " min_peak compare"
        allowed = required + " peak_limit"
    elif kind == "run":
        allowed += " limit peak_limit line_deltas"
    elif kind == "program":
        allowed += " compare go_ns no_reference"
    harness.fields(case, allowed, required)
    name_field(case["name"], "case name")
    harness.check_type(case["complete"], bool, "complete")
    integer(case["runs"], 1, "runs")
    integer(case["warmup"], 0, "warmup")
    if quick:
        harness.require(case["runs"] == 1 and case["warmup"] == 0, "invalid quick sample counts")
    for key in ("peak_limit", "limit"):
        if key in case:
            number(case[key], key)
    members = case["members"]
    name_list(members, "member")
    harness.require(members, "samples need at least one member")
    if kind in ("run", "startup"):
        harness.require(members == [case["name"]], "sample member must be the case name")
    uses = harness.mapping(case["uses"], "uses")
    for instrument in uses.values():
        name_field(instrument, "program")
    if kind == "program":
        harness.require(not reference_only and set(uses) == {"Odin"} and uses["Odin"] != "Go",
                        "program samples must use one Odin program")
        harness.require(("go_ns" in case) != ("no_reference" in case), "expected go_ns or no_reference")
        if "go_ns" in case:
            recorded = harness.mapping(case["go_ns"], "go_ns")
            harness.require(recorded.keys() == set(members) and "compare" not in case,
                            "historical Go values must match labels and cannot be compared")
            for value in recorded.values():
                integer(value, 1, "Go timing")
        else:
            reason(case["no_reference"], "no_reference")
    elif kind == "startup":
        harness.require(uses == {"fake_bws": "fake_bws"}, "invalid startup program")
    else:
        expected = {"Go": "Go"} if reference_only else {"Go": "Go", "Odin": "kinko"}
        harness.require(uses == expected, "invalid programs for command samples")
    name_list(case["helpers"], "helper")
    harness.require(case["helpers"] == sorted(case["helpers"]), "helpers must be sorted")
    harness.require("Go" not in case["helpers"], "Go is reserved for the reference")
    if "compare" in case:
        validate_comparisons(case["compare"], members, program=kind == "program")
    minimum_peaks = harness.mapping(case.get("min_peak", {}), "min_peak")
    for member, minimum in minimum_peaks.items():
        harness.require(member in members, "min_peak must name a member")
        integer(minimum, 1, "min_peak")
    load = case["load"]
    harness.check_type(load, list, "load")
    harness.require(len(load) == 2, "load needs before and after values")
    for numbers in load:
        harness.check_type(numbers, list, "load average")
        harness.require(len(numbers) == 3, "load average needs three numbers")
        for value in numbers:
            number(value, "load average", positive=False)
    blocks = case["blocks"]
    harness.check_type(blocks, list, "blocks")
    harness.require(len(blocks) == case["runs"] if case["complete"] else len(blocks) < case["runs"],
                    "block count differs from runs and complete")
    expected = {(member, label) for member in members for label in uses}
    for block in blocks:
        harness.check_type(block, list, "block")
        seen = set()
        for sample in block:
            harness.check_type(sample, list, "sample")
            harness.require(len(sample) == 5, "sample needs five values")
            member, label, ns, cpu, peak = sample
            name_field(member, "sample member")
            name_field(label, "sample program")
            key = (member, label)
            harness.require(key in expected and key not in seen, "unknown or repeated sample in block")
            seen.add(key)
            integer(ns, 1, "wall time")
            if kind in ("program", "startup"):
                harness.require(cpu is None, "program and startup samples cannot have CPU time")
            else:
                integer(cpu, 0, "CPU time")
            if kind == "startup":
                harness.require(peak is None, "startup samples cannot have a memory peak")
            else:
                integer(peak, minimum_peaks.get(member, 0), "peak memory")
        harness.require(seen == expected, "missing sample in block")
    if "line_deltas" in case:
        lines = harness.mapping(case["line_deltas"], "line_deltas")
        harness.require(lines, "line_deltas needs at least one line file")
        for name, deltas in lines.items():
            harness.require("/" not in harness.relative(name) and "{" not in name,
                            "line file must be a last path element without placeholders")
            harness.require(harness.mapping(deltas, "line file").keys() == uses.keys(),
                            "line file must include all programs")
            for values in deltas.values():
                harness.check_type(values, list, "line counts")
                harness.require(len(values) == len(blocks), "line counts must match block count")
                for value in values:
                    harness.check_type(value, int, "line count")


def validate_samples(data):
    keys = "version quick reference_only programs cases"
    harness.fields(data, keys, keys)
    harness.require(type(data["version"]) is int and data["version"] == 1, "unsupported samples version")
    for key in ("quick", "reference_only"):
        harness.check_type(data[key], bool, key)
    programs = harness.mapping(data["programs"], "programs")
    for name, program in programs.items():
        name_field(name, "program")
        harness.fields(program, "sha256 bytes", "sha256 bytes")
        digest = program["sha256"]
        harness.check_type(digest, str, "sha256")
        harness.require(re.fullmatch(r"[0-9a-f]{64}", digest), "invalid sha256")
        integer(program["bytes"], 1, "binary size")
    harness.check_type(data["cases"], list, "cases")
    used = set()
    for case in data["cases"]:
        validate_record(case, quick=data["quick"], reference_only=data["reference_only"])
        used.update(case["uses"].values())
        used.update(case["helpers"])
    name_list([case["name"] for case in data["cases"]], "case name")
    harness.require(programs.keys() == used, "sample program map has missing or unused names")


def replay_samples(path, require_limits):
    data = harness.load_json(path)
    validate_samples(data)
    harness.require(not require_limits or not (data["quick"] or data["reference_only"]),
                    "--require-limits requires a full comparison")
    failed = False
    for case in data["cases"]:
        broken = report_record(case, data["programs"], quick=data["quick"], reference_only=data["reference_only"])
        failed |= not case["complete"] or (require_limits and broken)
    return int(failed)


def read_cases(paths):
    cases = []
    for path in harness.discover(paths or [oracle.ROOT / "tests/bench"], recursive=False):
        entries = harness.load_json(path)
        harness.check_type(entries, list, "benchmark file")
        harness.require(entries, "benchmark file has no cases")
        for case in entries:
            try:
                validate_case(case)
            except ERRORS as exc:
                redact = harness.Redactor(case.get("secrets", []) if isinstance(case, dict)
                                          and isinstance(case.get("secrets"), list)
                                          and all(isinstance(value, str) for value in case["secrets"]) else [])
                raise harness.Invalid(redact(f"{path.name}: {exc}")) from exc
        cases.extend(entries)
    name_list([case["name"] for case in cases], "case name")
    return cases


def measure(cases, options, data):
    programs = harness.Programs(release=True)
    measured = skipped = failed = 0
    with harness.isolated_bus():
        for case in cases:
            redact = harness.Redactor(case.get("secrets", []))
            runs = 1 if options.quick else options.runs or case.get("runs", 20)
            warmup = 0 if options.quick else case.get("warmup", 1)
            try:
                skip = harness.skip_reason(case)
                if skip:
                    print(redact(f"SKIP {case['name']}: {skip}"))
                    skipped += 1
                    continue
                kind = case_kind(case)
                if options.reference_only and kind == "program":
                    print(redact(f"SKIP {case['name']}: in-process case has no live Go reference"))
                    report(case, {}, {}, lambda line: print(redact(line)))
                    skipped += 1
                    continue
                if options.reference_only and oracle.vector_mode() and kind in ("group", "run"):
                    omitted = (runs + warmup) * len(case.get("members", [case["name"]]))
                    oracle.omitted_live(omitted, redact(f"benchmark iterations for {case['name']}"))
                    skipped += 1
                    continue
                record = sample_case(case, runs, warmup, reference_only=options.reference_only)
                names = list(dict.fromkeys([*record["uses"].values(), *record["helpers"]]))
                binaries = {name: describe_program(oracle.ORACLE_BIN if name == "Go" else programs(name))
                            for name in names if name not in data["programs"]}
                data["programs"].update(binaries)
                data["cases"].append(record)
                try:
                    record_case(case, record, programs, reference_only=options.reference_only)
                except ERRORS:
                    report_record(record, data["programs"], quick=options.quick,
                                  reference_only=options.reference_only)
                    raise
                broken = report_record(record, data["programs"], quick=options.quick,
                                       reference_only=options.reference_only)
                measured += 1
                failed += int(options.require_limits and broken)
            except ERRORS as exc:
                print(redact(f"FAIL {case['name']}: {exc}"), file=sys.stderr)
                failed += 1
    print(f"Benchmarks: {measured} measured, {skipped} skipped, {failed} failed.")
    return int(failed > 0)


def main(argv=None):
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("paths", nargs="*", type=Path, help="benchmark JSON files or directories")
    parser.add_argument("--cases", nargs="+", type=Path, help="benchmark JSON files or directories")
    parser.add_argument("--reference-only", action="store_true",
                        help="measure Go commands and standalone fixture startup")
    parser.add_argument("--quick", action="store_true", help="one measured iteration without warmup")
    parser.add_argument("--only", action="extend", nargs="+", help="select cases or CASE/COMPARISON")
    parser.add_argument("--runs", type=int, help="override the number of measured blocks")
    parser.add_argument("--samples", type=Path, help="write samples to a new private file")
    parser.add_argument("--from", dest="sample_source", type=Path, help="report from saved samples")
    parser.add_argument("--require-limits", action="store_true", help="fail if a required limit fails")
    options = parser.parse_args(argv)
    try:
        if options.sample_source is not None:
            harness.require(not (options.paths or options.cases or options.reference_only or options.quick
                                 or options.only or options.runs is not None or options.samples),
                            "--from can only be combined with --require-limits")
            return replay_samples(options.sample_source, options.require_limits)
        harness.require(not options.require_limits or not (options.quick or options.reference_only),
                        "--require-limits cannot be used with --quick or --reference-only")
        if options.runs is not None:
            integer(options.runs, 1, "runs")
        cases = selected_cases(read_cases(options.paths + (options.cases or [])), options.only)
        data = dict(version=1, quick=options.quick, reference_only=options.reference_only, programs={}, cases=[])
        if options.samples is None:
            return measure(cases, options, data)
        fd = os.open(options.samples, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as output:
            os.fchmod(output.fileno(), 0o600)
            try:
                return measure(cases, options, data)
            finally:
                json.dump(data, output, indent=2, allow_nan=False)
                output.write("\n")
    except ERRORS as exc:
        print(f"FAIL {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
