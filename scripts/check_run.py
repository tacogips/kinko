"""Phase admission, child ownership, and evidence for package checks."""

from collections import Counter, defaultdict
from concurrent.futures import FIRST_COMPLETED, Future, ThreadPoolExecutor, wait
from contextlib import contextmanager
from contextvars import ContextVar, copy_context
from dataclasses import dataclass, field
from hashlib import sha256
import json
import math
import os
from pathlib import Path
import re
import shlex
import signal
import stat
import subprocess
import tempfile
from threading import Condition, Timer, current_thread, main_thread
from time import monotonic, sleep
from types import GeneratorType
from typing import NamedTuple


class CheckError(Exception):
    pass


class ReplayStopped(Exception):
    pass


def require(condition, message):
    if not condition:
        raise CheckError(message)


def child_process_groups(parent):
    try:
        result = subprocess.run(["pgrep", "-P", str(parent), "."],
                                capture_output=True, text=True, check=False)
    except OSError:
        return
    if result.returncode != 0:
        return
    for line in result.stdout.splitlines():
        pid = int(line)
        try:
            group = os.getpgid(pid)
        except ProcessLookupError:
            continue
        yield pid, group


def interrupt_groups(leaders):
    # Seatbelt denies launching macOS's privileged ps. The unprivileged pgrep
    # can still find child processes, including those in their own groups.
    try:
        listing = subprocess.run(["ps", "-axo", "pid=,ppid=,pgid="],
                                 capture_output=True, text=True, check=False)
    except OSError:
        listing = None
    children = None
    if listing is not None and listing.returncode == 0:
        children = defaultdict(list)
        for line in listing.stdout.splitlines():
            pid, parent, group = map(int, line.split())
            children[parent].append((pid, group))

    groups = set(leaders)
    pending = list(leaders)
    while pending:
        parent = pending.pop()
        descendants = child_process_groups(parent) if children is None else children[parent]
        for pid, group in descendants:
            groups.add(group)
            pending.append(pid)
    groups.discard(os.getpgrp())
    return groups


class Needs(NamedTuple):
    slots: int = 1
    heavy: bool = False
    resources: frozenset[str] = frozenset()


ACTIVE_RUN = ContextVar("active_run", default=None)
CURRENT = ContextVar("check_job", default=None)
COMMAND_KIND = ContextVar("command_kind", default="")
DECLARED_NEEDS = ContextVar("declared_needs", default=Needs())
REPLAY_STOP = ContextVar("replay_stop", default=None)
GROUP_FINISH = ContextVar("group_finish", default=False)


def command_needs(kind, argv):
    tool = Path(argv[0]).name
    base = DECLARED_NEEDS.get() if kind in ("scripts", "programs") else Needs()
    build = argv[1:2] == ["build"] and tool == "odin" or any(
        Path(arg).name == "odin-build.py" and argv[index + 1:index + 2] == ["build"]
        for index, arg in enumerate(argv))
    sanitizer_run = not build and any(arg.startswith("-sanitize:") for arg in argv)
    heavy = base.heavy or "-o:speed" in argv or sanitizer_run
    if tool == "quint" and kind not in ("scripts", "programs"):
        if argv[1:2] == ["verify"]:
            return Needs(heavy=True, resources=frozenset({"veil"}) if "veil" in argv else frozenset())
        return Needs()
    return base._replace(heavy=heavy or (kind == "lean" and tool != "raven-ir"))


def validate_needs(needs):
    require(isinstance(needs, Needs) and type(needs.slots) is int and needs.slots > 0
            and isinstance(needs.resources, frozenset) and type(needs.heavy) is bool,
            f"invalid phase reservation {needs!r}")
    return needs


@dataclass(eq=False)
class Job:
    order: tuple
    label: str | tuple[str, ...]
    work: object
    needs: Needs
    after: tuple
    group: object
    stop: object
    context: object
    submitted: float = field(default_factory=monotonic)
    iterator: object = None
    state: str = "waiting"
    error: Exception | None = None
    value: object = None
    started: float = 0
    ended: float = 0
    dependency: float = 0
    admission: Counter = field(default_factory=Counter)
    blocker: str | None = None
    blocked_since: float = 0
    phase_started: float = 0
    phase_wait: Counter = field(default_factory=Counter)
    phases: list = field(default_factory=list)
    commands: list = field(default_factory=list)
    effective: list = field(default_factory=list)
    lock: float = 0

    def result(self):
        if self.error is not None:
            raise self.error
        require(self.state == "passed", f"{self.label}: result is unavailable")
        return self.value

    def __str__(self):
        return " ".join(self.label) if isinstance(self.label, tuple) else str(self.label)


@dataclass(eq=False)
class Group:
    label: object
    finish: object
    parent: object
    order: tuple
    members: list = field(default_factory=list)
    state: str = "waiting"
    error: Exception | None = None
    value: object = None

    def __str__(self):
        return " ".join(self.label) if isinstance(self.label, tuple) else str(self.label)


class CheckRun:
    def __init__(self, jobs, *, heavy_limit=2):
        self.jobs = jobs
        self.heavy_limit = heavy_limit
        self.condition = Condition()
        self.children = {}
        self.replay_terminated = {}
        self.cancelled_output = ContextVar("cancelled_output", default=False)
        self.stopped = False
        self.slots = 0
        self.heavy = 0
        self.resources = set()
        self.held = Counter()
        self.slot_seconds = 0.0
        self.compiles = {}
        self.reused = 0
        self.nested = 0
        self.items = []
        self.groups = []
        self.started = monotonic()

    def group(self, label, finish, parent=None):
        group = Group(label, finish, parent, (len(self.items),))
        with self.condition:
            self.groups.append(group)
            if parent is not None:
                parent.members.append(group)
        return group

    def submit(self, order, label, work, *, needs=Needs(), after=(), group=None, stop=None):
        job = Job(order, label, work, validate_needs(needs), tuple(after), group, stop, copy_context())
        with self.condition:
            self.items.append(job)
            if group is not None:
                group.members.append(job)
        return job

    def priority(self, job):
        return (self.jobs > 1 and not (job.needs.heavy or job.needs.resources), job.order)

    def blocked(self, job):
        needs = job.needs
        if self.slots + min(needs.slots, self.jobs) > self.jobs:
            return "slots"
        if needs.heavy and self.heavy >= self.heavy_limit:
            return "heavy"
        return next(iter(sorted(needs.resources & self.resources)), None)

    def update_wait(self, job, reason, now):
        if job.blocker is not None:
            elapsed = now - job.blocked_since
            job.admission[job.blocker] += elapsed
            job.phase_wait[job.blocker] += elapsed
        job.blocked_since = now
        job.blocker = reason

    def reserve(self, job):
        now = monotonic()
        job.started = job.started or now
        job.phase_started = now
        self.update_wait(job, None, now)
        job.state = "running"
        needs = job.needs
        self.slots += min(needs.slots, self.jobs)
        self.heavy += needs.heavy
        self.resources.update(needs.resources)

    def release(self, job, needs, ended):
        duration = ended - job.phase_started
        slots = min(needs.slots, self.jobs)
        self.slots -= slots
        self.heavy -= needs.heavy
        self.resources.difference_update(needs.resources)
        job.phases.append(dict(slots=slots, heavy=needs.heavy, resources=sorted(needs.resources), held=duration))
        job.phase_wait.clear()
        self.slot_seconds += duration * slots
        if needs.heavy:
            self.held["heavy"] += duration
        for name in needs.resources:
            self.held[name] += duration

    def conclude(self, item, state, error=None):
        with self.condition:
            item.state = state
            item.error = error
            if isinstance(item, Job):
                item.ended = monotonic()
            group = item.group if isinstance(item, Job) else item.parent
            if group is None or group.state != "waiting" or any(
                member.state in ("waiting", "ready", "running", "finishing") for member in group.members
            ):
                return
            group.state = "finishing"
        token = GROUP_FINISH.set(True)
        error = None
        try:
            group.value = group.finish(group.members)
        except Exception as exc:
            error = exc
        finally:
            GROUP_FINISH.reset(token)
        self.conclude(group, "passed" if error is None else "failed", error)

    def advance(self, job):
        ACTIVE_RUN.set(self)
        CURRENT.set(job)
        COMMAND_KIND.set(job.label[1] if isinstance(job.label, tuple) else "")
        REPLAY_STOP.set(job.stop)
        try:
            if job.iterator is None:
                value = job.work()
                if not isinstance(value, GeneratorType):
                    job.value = value
                    self.conclude(job, "passed")
                    return None
                job.iterator = value
            needs = next(job.iterator)
            return validate_needs(needs)
        except StopIteration as end:
            job.value = end.value
            job.iterator = None
            self.conclude(job, "passed")
        except ReplayStopped:
            self.conclude(job, "cancelled")
        except Exception as error:
            if job.iterator is not None:
                job.iterator.close()
                job.iterator = None
            self.conclude(job, "failed", error)
        return None

    def dispatch(self, pool, active):
        if any(future.done() for future in active):
            return
        with self.condition:
            ordinary = any(job.state in ("waiting", "ready", "running") and
                           "machine" not in job.needs.resources for job in self.items)
            candidates = sorted(self.items, key=self.priority)
        for job in candidates:
            with self.condition:
                if job.state not in ("waiting", "ready"):
                    continue
                stopped = self.stopped
                cancelled = job.stop is not None and job.stop.is_set()
                quiet = "machine" in job.needs.resources
                failed = None
                if not stopped and not cancelled:
                    if any(dep.state in ("waiting", "ready", "running", "finishing") for dep in job.after):
                        continue
                    failed = next((dep for dep in job.after if dep.state != "passed"), None)
                    if failed is None:
                        if quiet and (ordinary or active):
                            continue
                        now = monotonic()
                        if job.state == "waiting":
                            ready_at = (now if quiet else max(
                                (getattr(dep, "ended", now) for dep in job.after), default=job.submitted))
                            ready_at = max(ready_at, job.submitted)
                            job.dependency = ready_at - job.submitted
                            job.blocked_since = ready_at
                            job.state = "ready"
                        blocker = self.blocked(job)
                        self.update_wait(job, blocker, now)
                        if blocker is not None:
                            continue
                        self.reserve(job)
            if stopped or cancelled:
                if job.iterator is not None:
                    job.context.run(job.iterator.close)
                if stopped:
                    self.conclude(job, "skipped", CheckError("check run interrupted"))
                else:
                    self.conclude(job, "cancelled before start" if not job.started else "cancelled")
            elif failed is not None:
                self.conclude(job, "skipped", CheckError(f"not run: {failed}"))
            else:
                active[pool.submit(job.context.run, self.advance, job)] = (job, job.needs)
                if quiet:
                    break

    def wait(self):
        active = {}
        interrupt_requested = False

        def request_interrupt(_signum, _frame):
            nonlocal interrupt_requested
            interrupt_requested = True

        # A signal may arrive between admitting a phase and saving its future.
        # Record it here and let the dispatcher clean up at a stable boundary.
        handlers = {}
        if current_thread() is main_thread():
            for signum in (signal.SIGINT, signal.SIGTERM):
                handlers[signum] = signal.signal(signum, request_interrupt)
        try:
            with ThreadPoolExecutor(max_workers=self.jobs) as pool:
                while True:
                    if interrupt_requested and not self.stopped:
                        self.interrupt()
                    self.finish_replay_stops()
                    self.dispatch(pool, active)
                    if not active:
                        remaining = [job for job in self.items if job.state in ("waiting", "ready")]
                        if not remaining:
                            break
                        require(any(all(dep.state not in ("waiting", "ready", "running", "finishing")
                                        for dep in job.after) for job in remaining),
                                "check dependency cycle")
                        continue
                    done, _ = wait(active, timeout=0.1, return_when=FIRST_COMPLETED)
                    for future in done:
                        job, previous = active.pop(future)
                        needs = future.result()
                        ended = monotonic()
                        with self.condition:
                            self.release(job, previous, ended)
                            if needs is not None:
                                job.needs = needs
                                job.state = "ready"
                                job.blocked_since = ended
        finally:
            for signum, handler in handlers.items():
                signal.signal(signum, handler)
        if interrupt_requested and not self.stopped:
            self.interrupt()
        return sorted([*self.items, *self.groups], key=lambda item: item.order)

    @contextmanager
    def lock_time(self):
        job = CURRENT.get()
        start = monotonic()
        try:
            yield
        finally:
            if job is not None:
                job.lock += monotonic() - start

    def compile(self, argv, cwd, env, build, log):
        key = (tuple(argv), cwd.resolve(), tuple(sorted((os.environ if env is None else env).items())))
        with self.condition:
            pending = self.compiles.get(key)
            if pending is None:
                pending = self.compiles[key] = Future()
                first = True
            else:
                self.reused += 1
                first = False
        if first:
            try:
                pending.set_result(build())
            except BaseException as error:
                pending.set_exception(error)
        else:
            log(f"Reused {shlex.join(argv)}\n")
        with self.lock_time():
            return pending.result()

    def execute(self, argv, cwd, env, log, timeout=None):
        require(not GROUP_FINISH.get(), "a group completion cannot start a command")
        job = CURRENT.get()
        if job is not None:
            need = command_needs(COMMAND_KIND.get(), argv)
            have = job.needs
            require(need.slots <= have.slots
                    and (not need.heavy or have.heavy) and need.resources <= have.resources,
                    f"command needs {need}, phase holds {have}: {shlex.join(argv)}")
        self.cancelled_output.set(False)
        stop = REPLAY_STOP.get()
        with self.condition:
            require(not self.stopped, "check run interrupted")
            if stop is not None and stop.is_set():
                raise ReplayStopped()
        env = dict(os.environ if env is None else env)
        env.pop("KINKO_CHECK_REPORT", None)
        started = monotonic()
        child = subprocess.Popen(argv, cwd=cwd, env=env, stdout=subprocess.PIPE,
                                 stderr=subprocess.STDOUT, process_group=0)
        expired = False
        timer = None

        def expire():
            nonlocal expired
            with self.condition:
                if child in self.children:
                    expired = True
                    self.send(child.pid, signal.SIGKILL)

        with self.condition:
            self.children[child] = stop
        try:
            with self.condition:
                cancelled = self.stopped or (stop is not None and stop.is_set())
                if cancelled:
                    self.send(child.pid, signal.SIGKILL)
            if timeout is not None:
                timer = Timer(timeout, expire)
                timer.start()
            output = child.stdout.read()
            usage, stopped = self.collect(child)
        except BaseException:
            with self.condition:
                pending = child in self.children
                if pending:
                    self.send(child.pid, signal.SIGKILL)
            if pending:
                self.collect(child)
            raise
        finally:
            if timer is not None:
                timer.cancel()
            child.stdout.close()

        code = child.returncode
        if expired:
            code = 124
            output += f"\ncheck timed out after {timeout} seconds\n".encode()
        elif cancelled and not self.stopped:
            raise ReplayStopped()
        self.cancelled_output.set(not expired and stopped is not None
                                  and code in (-signal.SIGTERM, -signal.SIGKILL))
        ended = monotonic()
        if job is not None:
            job.commands.append(dict(argv=argv, cwd=str(cwd), exit=code, run=ended - started,
                                     start=started, end=ended, lock=job.lock,
                                     cpu=usage.ru_utime + usage.ru_stime,
                                     admission=dict(job.phase_wait)))
            job.phase_wait.clear()
            job.lock = 0
        with self.condition:
            self.nested += sum(line.startswith(b"[nested build] ") for line in output.splitlines())
        return subprocess.CompletedProcess(argv, code, output)

    def collect(self, child):
        delay = 0.0005
        while True:
            with self.condition:
                pid, status, usage = os.wait4(child.pid, os.WNOHANG)
                if pid:
                    child.returncode = os.waitstatus_to_exitcode(status)
                    stopped = self.replay_terminated.pop(child, None)
                    del self.children[child]
                    self.condition.notify_all()
                    return usage, stopped
            sleep(delay)
            delay = min(delay * 2, 0.05)

    @staticmethod
    def send(group, signum):
        try:
            os.killpg(group, signum)
            return True
        except (ProcessLookupError, PermissionError):
            return False

    def stop_replay(self, stop):
        with self.condition:
            stop.set()
            children = [child for child, token in self.children.items() if token is stop]
            for child in children:
                if child not in self.replay_terminated and self.send(child.pid, signal.SIGTERM):
                    self.replay_terminated[child] = (monotonic() + 10, signal.SIGTERM)

    def finish_replay_stops(self):
        with self.condition:
            now = monotonic()
            for child, (deadline, signum) in self.replay_terminated.items():
                if signum == signal.SIGTERM and now >= deadline and self.send(child.pid, signal.SIGKILL):
                    self.replay_terminated[child] = (deadline, signal.SIGKILL)

    def interrupt(self):
        with self.condition:
            self.stopped = True
            leaders = {child.pid for child in self.children}
            self.condition.notify_all()
        if not leaders:
            return
        groups = {group for group in interrupt_groups(leaders) if self.send(group, signal.SIGINT)}
        with self.condition:
            self.condition.wait_for(lambda: not self.children, timeout=10)
        for group in groups:
            self.send(group, signal.SIGKILL)


def stable_json(value):
    return json.dumps(value, sort_keys=True, ensure_ascii=True, allow_nan=False, separators=(",", ":"))


def digest(value):
    return sha256(stable_json(value).encode()).hexdigest()


def tree_digest(root):
    def git(*args):
        return subprocess.check_output(["git", *args], cwd=root)

    result = sha256()
    for name in sorted(filter(None, git("ls-files", "-z", "--deduplicate", "--cached",
                                       "--others", "--exclude-standard").split(b"\0"))):
        path = root / os.fsdecode(name)
        if path.is_symlink():
            parts = (b"link", os.fsencode(os.readlink(path)))
        elif path.is_dir():
            if (path / ".git").exists():
                rev = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=path).strip()
                parts = (b"repo", rev, bytes.fromhex(tree_digest(path)))
            else:
                parts = (b"absent",)
        elif path.is_file():
            with path.open("rb") as source:
                content = sha256()
                for block in iter(lambda: source.read(1024 * 1024), b""):
                    content.update(block)
            parts = (b"exec" if path.stat().st_mode & (stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
                     else b"file", content.digest())
        else:
            parts = (b"missing",)
        for part in (name, *parts):
            result.update(len(part).to_bytes(8, "big"))
            result.update(part)
    return result.hexdigest()


def report_path(value, root):
    if value is None:
        return None
    require(value, "KINKO_CHECK_REPORT is empty")
    path = Path(value).resolve()
    require(not path.is_relative_to(root.resolve()), "KINKO_CHECK_REPORT must be outside the repository")
    return path


def append_report(path, report):
    data = json.loads(path.read_text()) if path.exists() else []
    require(type(data) is list, "check report must hold a JSON array")
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as output:
        temporary = Path(output.name)
        try:
            json.dump([*data, report], output, indent=2)
            output.write("\n")
            output.close()
            temporary.replace(path)
        finally:
            temporary.unlink(missing_ok=True)


def compare_reports(left, right):
    reports = [json.loads(Path(path).read_text()) for path in (left, right)]
    require(all(isinstance(r, list) and r for r in reports), "expected nonempty report arrays")
    failures = []
    if len(reports[0]) != len(reports[1]):
        failures.append("different numbers of runs")
    for i, (one, six) in enumerate(zip(*reports), 1):
        for report in (one, six):
            print(f"Run {i}: {report['elapsed']:.2f}s, workers {report['jobs']}, load {report['load']}")
            if type(report.get("schema")) is not int or report["schema"] != 1 or report.get("tree_changed") or report.get("exit") != 0:
                failures.append(f"run {i}: unsupported schema, changed tree or failed check")
        for key in ("platform", "tree", "effective"):
            if one[key] != six[key]:
                failures.append(f"run {i}: {key} differs")
                if key == "effective":
                    l, r = (Counter(map(stable_json, report[key])) for report in (one, six))
                    for side, records in ((left, l - r), (right, r - l)):
                        for record, count in sorted(records.items()):
                            failures.append(f"  {side}: {count} × {record}")
    for failure in failures:
        print(failure)
    return int(bool(failures))


def work_totals(path):
    reports = json.loads(Path(path).read_text())
    if isinstance(reports, dict):
        reports = [reports]
    require(isinstance(reports, list) and reports, "expected a report or nonempty report array")
    commands = [command for report in reports for command in report["commands"]]
    bases = sorted({command["job"].removesuffix(" list") for command in commands
                    if command["argv"][-1:] == ["--list-shards"] and command["job"].endswith(" list")},
                   key=lambda base: (-len(base), base))

    def name(label):
        for base in bases:
            if label == base or label.startswith(base + " "):
                return base
        if label.split(" ", 2)[1:2] == ["replay"]:
            return re.sub(r" shard [0-9]+$", "", label)
        return label

    work = defaultdict(Counter)
    for report in reports:
        for outcome in report["outcomes"]:
            for phase in outcome.get("phases", []):
                totals = work[name(outcome["label"])]
                held = phase["held"]
                totals["slots"] += phase["slots"] * held
                totals["heavy"] += phase["heavy"] * held
                for resource in phase["resources"]:
                    totals[resource] += held
    for command in commands:
        if "cpu" in command:
            work[name(command["job"])]["cpu"] += command["cpu"]
    return reports, work


def work_reports(left, right):
    def totals(work, names):
        result = Counter()
        for name in sorted(names):
            result.update(work[name])
        return result

    def show(side, sums):
        cpu = f"{sums['cpu']:.2f}s" if has_cpu[side] else "not recorded"
        fields = [f"slot seconds {sums['slots']:.2f}s", f"heavy {sums['heavy']:.2f}s",
                  *(f"{key} {sums[key]:.2f}s" for key in resources), f"CPU {cpu}"]
        print(f"  {side}: " + ", ".join(fields))

    old_reports, old = work_totals(left)
    new_reports, new = work_totals(right)
    old_names, new_names = old.keys(), new.keys()
    old_total, new_total = totals(old, old_names), totals(new, new_names)
    has_cpu = {"OLD": "cpu" in old_total, "NEW": "cpu" in new_total}
    resources = sorted((old_total.keys() | new_total.keys()) - {"slots", "heavy", "cpu"})
    for side, reports, total in (("OLD", old_reports, old_total), ("NEW", new_reports, new_total)):
        elapsed = math.fsum(report["elapsed"] for report in reports)
        print(f"{side}: elapsed {elapsed:.2f}s, exits {[r['exit'] for r in reports]}, "
              f"load {[r['load'] for r in reports]}")
        show(side, total)
    for label, names, sides in (("in both", old_names & new_names, (("OLD", old), ("NEW", new))),
                                ("only in OLD", old_names - new_names, (("OLD", old),)),
                                ("only in NEW", new_names - old_names, (("NEW", new),))):
        print(f"{label}: {len(names)} names")
        for side, work in sides:
            show(side, totals(work, names))
    return 0
