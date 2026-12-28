"""Run the migration's package checks and build shared test programs."""

import argparse
import ast
from concurrent.futures import Future, ThreadPoolExecutor
from contextlib import contextmanager, redirect_stdout
from contextvars import ContextVar, copy_context
import fcntl
from hashlib import sha256
import json
import os
from pathlib import Path
import platform
import re
import shlex
import shutil
import signal
import socket
import stat
import subprocess
import sys
import tempfile
from threading import Condition, Event, Lock
from time import monotonic, time
from typing import NamedTuple

from odin_paths import _root

ROOT = Path(__file__).resolve().parents[1]
KINDS = ("check", "imports", "programs", "tests", "lean", "quint", "replay", "scripts")
VET = ["-vet", "-vet-nil-deref", "-vet-uninitialized", "-vet-atomic-access",
       "-vet-style", "-vet-semicolon", "-vet-tabs", "-ignore-unknown-attributes"]
TEST_FLAGS = ["-vet", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-ignore-unknown-attributes"]
# These scripts launch exhaustive verification or optimized builds without exposing their flags here.
HEAVY_SCRIPTS = {"tests/parity/sync-run/check_witnesses.py", "tests/release_scripts.py",
                 "tests/test_package_checks.py"}
SPACE_INDENTED_REPLAYS = {"replay/vault_lock", "replay/vault_replace"}
NAME = re.compile(r"[a-z][a-z0-9_-]*\Z")
SYMBOL = re.compile(r"[A-Za-z_][A-Za-z_0-9]*\Z")
ACTIVE_RUN = ContextVar("active_run", default=None)
COMMAND_KIND = ContextVar("command_kind", default="")
EXCLUSIVE = ContextVar("exclusive", default=False)
REPLAY_STOP = ContextVar("replay_stop", default=None)
OUTPUT_LOCK = Lock()
QUINT_VERSION = "0.35.0"
QUINT_SHELL_PATH = re.compile(r"[A-Za-z0-9/._+@,-]+")
VEIL_LEAN = "leanprover/lean4:v4.35.0"
RUST_EVALUATOR = "rust-evaluator-v0.8.0/quint_evaluator"
MODEL_TIMEOUT = 900
SIMULATION = ["--max-samples", "200000", "--max-steps", "60", "--seed", "42", "--n-threads", "2"]
CHECKER_HOLD = 10 * 365 * 24 * 60 * 60
PARTIAL_OPERATORS = frozenset({
    "get", "set", "setBy", "nth", "head", "tail", "slice", "replaceAt",
    "idiv", "imod", "ipow", "getOnlyElement", "chooseSome", "unwrap", "assert",
})


class CheckError(Exception):
    pass


class ReplayStopped(Exception):
    pass


def require(condition, message):
    if not condition:
        raise CheckError(message)


def read_json(path):
    def unique(pairs):
        value = {}
        for key, item in pairs:
            require(key not in value, f"{path}: repeated field {key}")
            value[key] = item
        return value

    return json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=unique)


def fields(value, required, optional=""):
    require(type(value) is dict, f"expected an object, got {value!r}")
    missing = set(required.split()) - value.keys()
    unknown = value.keys() - set(f"{required} {optional}".split())
    require(not missing, f"missing fields: {', '.join(sorted(missing))}")
    require(not unknown, f"unknown fields: {', '.join(sorted(unknown))}")


def nonempty(value):
    require(type(value) is str and bool(value) and "\0" not in value,
            f"expected a nonempty string, got {value!r}")
    return value


def array(value):
    require(type(value) is list and value, f"expected a nonempty array, got {value!r}")
    return value


def symbol(value):
    require(SYMBOL.fullmatch(nonempty(value)), f"invalid identifier {value!r}")


def program_name(value):
    require(NAME.fullmatch(nonempty(value)) and "-" not in value,
            f"invalid program name {value!r}")


def number(value, minimum):
    require(type(value) is int and value >= minimum, f"expected integer >= {minimum}, got {value!r}")


def pathname(value, root=ROOT, directory=False):
    path = Path(nonempty(value))
    require(not path.is_absolute() and ".." not in path.parts, f"invalid path {value!r}")
    exists = (root / path).is_dir() if directory else (root / path).is_file()
    require(exists, f"missing {'directory' if directory else 'file'} {value}")
    return value


def package_path(value, root):
    if (root / nonempty(value)).is_file():
        require(value.endswith(".odin"), f"expected Odin package: {value}")
        return pathname(value, root)
    return pathname(value, root, directory=True)


def replacement(value):
    nonempty(value["find"])
    require(type(value["replace"]) is str and value["replace"] != value["find"],
            "replace must be a different string")


def validate(data, path, root=ROOT):
    fields(data, "id", "check programs uses tests lean quint replay scripts")
    require(NAME.fullmatch(nonempty(data["id"])) and path.stem == data["id"],
            f"id must match {path.name}")
    for key, entries in data.items():
        if key == "id":
            continue
        for item in array(entries):
            if key == "check":
                package_path(item, root)
            elif key == "programs":
                validate_program(item, root)
            elif key == "uses":
                program_name(item)
            elif key == "tests":
                fields(item, "package", "sanitize threads")
                package_path(item["package"], root)
                if "threads" in item:
                    number(item["threads"], 0)
                if "sanitize" in item:
                    sanitizers = array(item["sanitize"])
                    require(all(s in ("address", "thread") for s in sanitizers),
                            f"unknown sanitizer in {sanitizers}")
            elif key == "lean":
                fields(item, "kernel extracted proof", "mutants")
                pathname(item["kernel"], root, directory=True)
                pathname(item["extracted"], root)
                pathname(item["proof"], root)
                for m in array(item["mutants"]) if "mutants" in item else []:
                    fields(m, "find replace theorem")
                    replacement(m)
                    symbol(m["theorem"])
            elif key in ("quint", "replay"):
                validate_model(key, item, root)
            elif key == "scripts":
                for arg in array(item):
                    require(type(arg) is str and "\0" not in arg, f"invalid command argument {arg!r}")
                nonempty(item[0])
                for arg in item:
                    if arg.endswith((".py", ".sh")) and not arg.startswith("-"):
                        pathname(arg, root)
    return data


def validate_program(item, root):
    fields(item, "package name")
    program_name(item["name"])
    package_path(item["package"], root)


def validate_model(key, item, root):
    if key == "quint":
        fields(item, "spec invariant", "main step extracted tests witnesses mutants backend reason definedness")
        backend = item.get("backend", "veil")
        require(backend in ("veil", "tlc"), f"unknown exhaustive backend {backend!r}")
        if backend == "tlc":
            require("reason" in item and nonempty(item["reason"]).strip(),
                    "TLC requires a model-specific reason")
        else:
            require("reason" not in item, "reason is only used with an explicit TLC backend")
        if "definedness" in item:
            validate_definedness(item["definedness"])
    else:
        fields(item, "spec invariant adapter traces steps", "main step samples seed fixed mutants coverage")
    pathname(item["spec"], root)
    for name in ("main", "step", "invariant"):
        if name in item:
            symbol(item[name])
    if key == "quint":
        kernels = set()
        for ext in array(item["extracted"]) if "extracted" in item else []:
            fields(ext, "kernel file")
            pathname(ext["kernel"], root, directory=True)
            pathname(ext["file"], root)
            require(ext["kernel"] not in kernels, f"repeated kernel {ext['kernel']}")
            kernels.add(ext["kernel"])
        for name in ("tests", "witnesses"):
            for entry in array(item[name]) if name in item else []:
                symbol(entry)
        for mutant in array(item["mutants"]) if "mutants" in item else []:
            if "main" in mutant:
                fields(mutant, "main breaks")
                symbol(mutant["main"])
            else:
                fields(mutant, "find replace breaks", "kernel")
                replacement(mutant)
                if "kernel" in mutant:
                    require(mutant["kernel"] in kernels, f"mutant kernel is not extracted: {mutant['kernel']}")
            symbol(mutant["breaks"])
    else:
        pathname(item["adapter"], root, directory=True)
        if "coverage" in item:
            require(item["coverage"] == "sharded", "replay coverage must be 'sharded'")
        for name in ("traces", "steps", "samples", "seed"):
            if name in item:
                number(item[name], 0 if name == "seed" else 1)
        for trace in array(item["fixed"]) if "fixed" in item else []:
            pathname(trace, root)
        for mutant in array(item["mutants"]) if "mutants" in item else []:
            fields(mutant, "file find replace")
            pathname(mutant["file"], root)
            replacement(mutant)


def check_files(root=ROOT):
    return sorted((root / "tests/checks").glob("*.json"))


def load_check(path, root=ROOT):
    try:
        return validate(read_json(path), path, root)
    except (ValueError, CheckError, TypeError, KeyError) as exc:
        raise CheckError(f"{path}: {exc}") from exc


def program_index(paths, checked, notes=sys.stderr, root=ROOT):
    programs = {}
    for path in paths:
        if path.stem in checked:
            entries = checked[path.stem].get("programs", [])
        else:
            try:
                data = read_json(path)
                entries = data.get("programs", [])
                require(type(entries) is list, "programs must be an array")
            except (ValueError, CheckError, TypeError, AttributeError, OSError) as exc:
                print(f"Skipping program declarations from {path}: {exc}", file=notes)
                continue
        for entry in entries:
            name = entry.get("name") if isinstance(entry, dict) else None
            if not isinstance(name, str) or not NAME.fullmatch(name) or "-" in name:
                print(f"Skipping unnamed or invalid program declaration from {path}", file=notes)
                continue
            require(name not in programs, f"program {name} is declared more than once")
            programs[name] = (path.stem, entry)
    return programs


def check_uses(checked, programs, root=ROOT):
    if not any(data.get("uses") for data in checked.values()):
        return
    manifest_path = root / "impl-plans/active/odin-migration-packages.json"
    if not manifest_path.is_file():
        manifest_path = root / "impl-plans/completed/odin-migration-packages.json"
    manifest = read_json(manifest_path)
    if type(manifest) is dict:
        manifest = manifest["packages"]
    dependencies = {entry["id"]: entry["depends_on"] for entry in manifest}
    for identifier, data in checked.items():
        reachable = set()
        todo = list(dependencies.get(identifier, []))
        while todo:
            dependency = todo.pop()
            if dependency not in reachable:
                reachable.add(dependency)
                todo.extend(dependencies[dependency])
        for name in data.get("uses", []):
            require(name in programs, f"unknown program {name}")
            require(programs[name][0] in reachable, f"{identifier}: no dependency on owner of {name}")


def write_block(block):
    with OUTPUT_LOCK:
        print(block, end="", flush=True)


def worker_count(value):
    if value is None:
        return max(1, (os.cpu_count() or 1) // 2)
    require(re.fullmatch(r"[1-9][0-9]*", value), "KINKO_CHECK_JOBS must be a positive integer")
    return int(value)


def heavy_check(kind, argv):
    return (kind in ("lean", "quint") or "-o:speed" in argv
            or any(arg.startswith("-sanitize:") for arg in argv)
            or (kind == "scripts" and not HEAVY_SCRIPTS.isdisjoint(argv)))


class CheckRun:
    """Own the process slots, child groups and compile results for one invocation."""

    def __init__(self, jobs):
        self.jobs = jobs
        self.condition = Condition()
        self.children = {}
        self.slots = 0
        self.heavy = 0
        self.exclusive_waiters = 0
        self.stopped = False
        self.compiles = {}
        self.timings = {}

    def execute(self, argv, cwd, env, log, timeout=None):
        kind = COMMAND_KIND.get()
        exclusive = EXCLUSIVE.get()
        replay_stop = REPLAY_STOP.get()
        heavy = heavy_check(kind, argv)
        weight = self.jobs if exclusive else min(self.jobs, 2 if heavy else 1)
        with self.condition:
            self.exclusive_waiters += int(exclusive)
            try:
                self.condition.wait_for(lambda: self.stopped or (replay_stop is not None and replay_stop.is_set()) or (
                    self.slots + weight <= self.jobs
                    and (not heavy or self.heavy < 2)
                    and (exclusive or not self.exclusive_waiters)
                ))
                require(not self.stopped, "check run interrupted")
                if replay_stop is not None and replay_stop.is_set():
                    raise ReplayStopped()
                started = monotonic()
                child = subprocess.Popen(argv, cwd=cwd, env=env, stdout=subprocess.PIPE,
                                         stderr=subprocess.STDOUT, process_group=0)
                self.children[child] = replay_stop
                self.slots += weight
                self.heavy += int(heavy)
            finally:
                self.exclusive_waiters -= int(exclusive)
                self.condition.notify_all()
        try:
            if self.jobs == 1:
                log(f"$ {shlex.join(argv)}\n")
            try:
                output, _ = child.communicate(timeout=timeout) if timeout else child.communicate()
            except subprocess.TimeoutExpired:
                try:
                    os.killpg(child.pid, signal.SIGKILL)
                except (ProcessLookupError, PermissionError):
                    child.kill()
                output, _ = child.communicate()
                suffix = f"\ncheck timed out after {timeout} seconds\n".encode()
                return subprocess.CompletedProcess(argv, 124, output + suffix)
            except KeyboardInterrupt:
                try:
                    os.killpg(child.pid, signal.SIGKILL)
                except (ProcessLookupError, PermissionError):
                    child.kill()
                child.communicate()
                raise
            return subprocess.CompletedProcess(argv, child.returncode, output)
        finally:
            with self.condition:
                elapsed = monotonic() - started
                count, total = self.timings.get(kind, (0, 0.0))
                self.timings[kind] = (count + 1, total + elapsed)
                del self.children[child]
                self.slots -= weight
                self.heavy -= int(heavy)
                self.condition.notify_all()

    def compile(self, argv, cwd, env, build, log):
        key = (tuple(argv), cwd.resolve(), tuple(sorted((os.environ if env is None else env).items())))
        with self.condition:
            pending = self.compiles.get(key)
            if pending is None:
                pending = self.compiles[key] = Future()
                first = True
            else:
                first = False
        if first:
            try:
                pending.set_result(build())
            except BaseException as error:
                pending.set_exception(error)
        else:
            log(f"Reused {shlex.join(argv)}\n")
        return pending.result()

    def stop_replay(self, stop):
        with self.condition:
            if stop.is_set():
                return
            stop.set()
            try:
                for child, active in self.children.items():
                    if active is stop and child.poll() is None:
                        try:
                            os.killpg(child.pid, signal.SIGTERM)
                        except (ProcessLookupError, PermissionError):
                            # Darwin may report EPERM if the leader exits after poll().
                            pass
            finally:
                self.condition.notify_all()

    def interrupt(self):
        with self.condition:
            self.stopped = True
            leaders = {child.pid for child in self.children}
            self.condition.notify_all()
        if not leaders:
            return

        # Some test helpers create a process group for a PTY or image fixture.
        # Capture their groups before interrupting the parents, which can reap them.
        groups = set(leaders)
        listing = subprocess.run(["ps", "-axo", "pid=,ppid=,pgid="],
                                 capture_output=True, text=True, check=False)
        children = {}
        for line in listing.stdout.splitlines():
            pid, parent, group = map(int, line.split())
            children.setdefault(parent, []).append((pid, group))
        pending = list(leaders)
        while pending:
            for pid, group in children.get(pending.pop(), []):
                groups.add(group)
                pending.append(pid)
        groups.discard(os.getpgrp())

        def send(group, signum):
            try:
                os.killpg(group, signum)
                return True
            except (ProcessLookupError, PermissionError):
                return False

        groups = {group for group in groups if send(group, signal.SIGINT)}
        with self.condition:
            self.condition.wait_for(lambda: not self.children, timeout=10)
        for group in groups:
            send(group, signal.SIGKILL)


@contextmanager
def check_workers(session):
    pool = ThreadPoolExecutor(max_workers=session.jobs)
    try:
        yield pool
    except BaseException:
        session.interrupt()
        raise
    finally:
        pool.shutdown(cancel_futures=session.stopped)


def run(argv, cwd=ROOT, env=None, *, expect="ok", capture=False, theorem_location=None,
        timeout=None, log=write_block):
    session = ACTIVE_RUN.get()
    argv = [os.fspath(arg) for arg in argv]
    if session is not None and argv[:2] == ["odin", "check"] and expect == "ok" and not capture and timeout is None:
        return session.compile(argv, cwd, env, lambda: run_command(
            argv, cwd, env, expect, capture, theorem_location, timeout, log), log)
    return run_command(argv, cwd, env, expect, capture, theorem_location, timeout, log)


def run_command(argv, cwd, env, expect, capture, theorem_location, timeout, log):
    require(expect in ("ok", "replay", "result", "violation", "theorem"),
            f"unknown command expectation: {expect!r}")
    session = ACTIVE_RUN.get()

    private_builds = cwd / ".private-builds"
    if private_builds.is_dir():
        env = dict(os.environ if env is None else env, RAVEN_BUILD_ROOT=str(private_builds))
    command = f"$ {shlex.join(argv)}\n"
    try:
        if session is None and timeout is None:
            result = subprocess.run(argv, cwd=cwd, env=env, stdout=subprocess.PIPE,
                                    stderr=subprocess.STDOUT)
        else:
            if session is None:
                session = CheckRun(1)
            try:
                result = (session.execute(argv, cwd, env, log, timeout) if timeout
                          else session.execute(argv, cwd, env, log))
            except KeyboardInterrupt:
                session.interrupt()
                raise
            if session.jobs == 1:
                command = ""
    except OSError as exc:
        log(f"{command}{exc}\n")
        raise CheckError(f"could not run {shlex.join(argv)}: {exc}") from exc
    output = result.stdout.decode("utf-8", "replace")
    body = output + ("\n" if output and not output.endswith("\n") else "")
    log(f"{command}{body}exit {result.returncode}\n")

    if expect == "result":
        return result.returncode, output
    if expect == "violation":
        passed = result.returncode == 1 and re.search(r"(?m)^\[violation\]", output)
    elif expect == "replay":
        # Legacy callers use exit 1 for a mismatch and exit 2 for infrastructure failure.
        passed = result.returncode == 1
    elif expect == "theorem":
        proof, first, last = theorem_location
        proof_path = (cwd / proof).resolve()
        errors = re.findall(r"(?m)^(.+?):(\d+):\d+: error:", output)
        passed = (result.returncode == 1
                  and all((cwd / path).resolve() == proof_path for path, _ in errors)
                  and any(first <= int(line) < last for _, line in errors))
    else:
        passed = result.returncode == 0
    require(passed, f"expected {expect}, got exit {result.returncode}: {shlex.join(argv)}")
    if expect == "theorem":
        log("[violation] Lean rejected the named theorem\n")
    return output if capture else None


def build_flags(root, release):
    version = (root / "VERSION").read_text(encoding="utf-8").strip()
    require(re.fullmatch(r"\d+\.\d+\.\d+", version), "invalid VERSION")
    return ["-o:speed" if release else "-o:none", f"-define:KINKO_VERSION={version}",
            "-ignore-unknown-attributes"]


def version_env(root, release, env):
    if not release:
        return env
    build_root = Path(env["ODIN_BUILD_ROOT"]) if env.get("ODIN_BUILD_ROOT") else _root()
    return dict(env, ODIN_BUILD_ROOT=os.fspath(build_root / "release"))


def build_program(entry, root=ROOT, release=False, env=None):
    env = version_env(root, release, dict(os.environ if env is None else env))
    package = root / package_path(entry["package"], root)
    flags = build_flags(root, release)
    if release and entry["package"] == "src" and platform.system() == "Darwin":
        flags.extend(("-minimum-os-version:13.0", "-extra-linker-flags:-Wl,-dead_strip_dylibs"))
    output = run([sys.executable, "-B", ROOT / "scripts/odin-build.py", "build", package,
                  *flags], cwd=root, env=env, capture=True)
    prefix = "Odin output directory: "
    locations = [line.removeprefix(prefix) for line in output.splitlines() if line.startswith(prefix)]
    require(len(locations) == 1, f"missing Odin output directory for {package}")
    name = package.stem if package.is_file() else package.name
    binary = Path(locations[0]) / (name + (".exe" if os.name == "nt" else ""))
    require(binary.is_absolute() and binary.is_file(), f"built program is missing: {binary}")
    return binary


def test_package(entry, release, env, root=ROOT):
    variants = [None] if release else [None, *entry.get("sanitize", [])]
    for sanitizer in variants:
        flags = list(dict.fromkeys([*build_flags(root, release), *TEST_FLAGS]))
        if "threads" in entry:
            flags.append(f"-define:ODIN_TEST_THREADS={entry['threads']}")
        test_env = version_env(root, release, env)
        if sanitizer:
            flags.extend(["-debug", f"-sanitize:{sanitizer}"])
            if sanitizer == "address":
                test_env = dict(test_env, ASAN_OPTIONS="detect_stack_use_after_return=1")
        run([sys.executable, "-B", ROOT / "scripts/odin-build.py", "test", entry["package"], *flags],
            cwd=root, env=test_env)


ODIN_PATH = r'"(?:\\.|[^"\\])*"|\x60[^\x60]*\x60'
ODIN_IMPORT = re.compile(
    rf"(?P<literal>{ODIN_PATH}|\x27(?:\\.|[^\x27\\])*\x27)"
    rf"|(?P<foreign>\bforeign\s+)?\bimport\s+(?:(?P<alias>[A-Za-z_]\w*)\s+)?"
    rf"(?P<paths>{ODIN_PATH}|\{{\s*(?:(?:{ODIN_PATH})\s*,?\s*)+\}})",
)
PACKAGE = re.compile(r"^\s*package\s+([A-Za-z_]\w*)", re.MULTILINE)


def import_rules(root):
    table = read_json(root / "tests/import_rules.json")
    fields(table, "imports names")
    rows = table["imports"]
    names = table["names"]
    require(type(rows) is dict and type(names) is dict, "invalid import rule table")
    packages = {path for path in rows if not path.endswith(".odin")}
    require(names.keys() <= packages, "name override without a package row")
    seen = {}
    grants = {}
    for path in sorted(packages):
        name = names.get(path, Path(path).name)
        symbol(name)
        require(name not in seen, f"repeated package name {name}: {seen.get(name)} and {path}")
        seen[name] = path
    for path, allowed in rows.items():
        require(type(allowed) is list and all(t in packages for t in allowed),
                f"{path}: import rule names a directory without a row")
        if path not in packages:
            parent = str(Path(path).parent)
            require(parent in packages, f"{path}: file grant has no package row")
            grants.setdefault(parent, set()).update(allowed)
    closures = {}

    def visit(path, stack):
        require(path not in stack, f"import cycle: {' -> '.join((*stack, path))}")
        if path not in closures:
            closure = {path}
            for target in sorted(set(rows[path]) | grants.get(path, set())):
                closure.update(visit(target, (*stack, path)))
            closures[path] = closure
        return closures[path]

    for path in sorted(packages):
        visit(path, ())
    return rows, names, closures


def strip_comments(source):
    tokens = re.compile(r'//[^\n]*|/\*|"(?:\\.|[^"\\])*"|\x60[^\x60]*\x60|\x27(?:\\.|[^\x27\\])*\x27')
    block = re.compile(r'/\*|\*/')
    chunks = []
    end = 0
    while match := tokens.search(source, end):
        chunks.append(source[end:match.start()])
        end = match.end()
        if match[0].startswith("//"):
            continue
        if match[0] == "/*":
            depth = 1
            while depth and (closing := block.search(source, end)):
                depth += 1 if closing[0] == "/*" else -1
                end = closing.end()
            chunks.append(" ")
            continue
        chunks.append(match[0])
    return "".join(chunks) + source[end:]


def odin_imports(source):
    """Yield the alias, path and foreign marker for each Odin import."""
    code = strip_comments(source)
    for match in ODIN_IMPORT.finditer(code):
        if match["paths"] is None:
            continue
        for path in re.findall(ODIN_PATH, match["paths"]):
            value = ast.literal_eval(path) if path.startswith('"') else path[1:-1]
            yield match["alias"], value, match["foreign"] is not None


def verify_imports(selected, root=ROOT, compiler=True, *, check_all=False):
    rows, names, closures = import_rules(root)
    resolved_root = root.resolve()
    files = sorted((root / "src").rglob("*.odin")) + sorted((root / "slap").rglob("*.odin"))
    selected = {Path(path).parent.as_posix() if path.endswith(".odin") else path for path in selected}
    check_all = check_all or not selected
    direct = set()
    existing = set()
    for file in files:
        name = file.relative_to(root).as_posix()
        package = file.parent.relative_to(root).as_posix()
        existing.add(package)
        in_src = package == "src" or package.startswith("src/")
        enforce = check_all or package in selected
        if enforce:
            require(package in closures, f"{name}: no package row")
            require(not in_src or not name.endswith("_test.odin"), f"{name}: test file below src")
        elif not in_src:
            continue
        try:
            source = file.read_text(encoding="utf-8")
            if enforce:
                match = PACKAGE.search(strip_comments(source))
                expected = names.get(package, file.parent.name)
                require(match is not None and match[1] == expected, f"{name}: expected package {expected}")
            allowed = set(rows.get(package, [])) | set(rows.get(name, []))
            for _, target, foreign in odin_imports(source):
                if foreign:
                    continue
                if ":" in target:
                    require(not enforce or package != "src/gostd" or target != "core:os",
                            f"{name}: imports core:os")
                    continue
                try:
                    resolved = (file.parent / target).resolve().relative_to(resolved_root).as_posix()
                except ValueError as exc:
                    if enforce:
                        raise CheckError(f"{name}: import escapes repository: {target}") from exc
                    continue
                require(not enforce or resolved in allowed, f"{name}: forbidden import {resolved}")
                if in_src:
                    direct.add(resolved)
        except (OSError, ValueError, SyntaxError):
            if enforce:
                raise
    scope = existing if check_all else selected & existing
    for package in sorted(scope):
        if (package == "src" or package.startswith("src/")) and not rows[package]:
            require(package in direct, f"{package}: unused leaf package")
    if compiler:
        deps = root / ".agents/skills/odin-package-design/scripts/deps.py"
        for package in sorted(selected & existing):
            output = run([sys.executable, "-B", deps, package, "--forbid-tests-under", "src",
                          "--attribute", "raven_checked", "--attribute", "raven_wrap"],
                         cwd=root, capture=True)
            for line in output.splitlines():
                imported = Path(line.strip())
                if imported.is_absolute():
                    imported = imported.relative_to(root)
                if line.strip():
                    require(imported.as_posix() in closures[package],
                            f"{package}: compiler reached forbidden package {imported}")


@contextmanager
def private_tree(root=ROOT, *, writable=True):
    # A normal model also needs stable inputs between the definedness scan
    # and the checker invocation.
    mutable = ("src", "replay", "specs", "proofs") if writable else ("specs",)
    with tempfile.TemporaryDirectory(dir=root / ".raven", prefix="check-mutant-") as temporary:
        new = Path(temporary).resolve()
        (new / ".private-builds").mkdir()
        for source in sorted(root.iterdir()):
            if source.name in (".raven", "_apalache-out", ".private-builds"):
                continue
            if source.name in mutable:
                shutil.copytree(source, new / source.name, symlinks=True)
            elif source.name == "tests" and writable:
                (new / "tests").mkdir()
                for child in sorted(source.iterdir()):
                    target = new / "tests" / child.name
                    if child.name == "fixture":
                        shutil.copytree(child, target, symlinks=True)
                    else:
                        target.symlink_to(child, target_is_directory=child.is_dir())
            else:
                (new / source.name).symlink_to(source, target_is_directory=source.is_dir())
        yield new


def change(root, candidates, mutant):
    occurrences = []
    for file in candidates:
        require(file.resolve().is_relative_to(root.resolve()), f"mutant target is not private: {file}")
        source = file.read_text(encoding="utf-8")
        occurrences.extend((file, source) for _ in range(source.count(mutant["find"])))
    require(len(occurrences) == 1, f"mutant text must occur exactly once: {mutant['find']!r}")
    file, source = occurrences[0]
    file.write_text(source.replace(mutant["find"], mutant["replace"], 1), encoding="utf-8")


LEAN_DECLARATION = re.compile(
    r"^(?P<indent>[ \t]*)(?:@\[[^\n]*?\][ \t]*)?"
    r"(?:(?:private|protected|public|noncomputable|unsafe|partial|local|scoped)[ \t]+)*"
    r"(?P<kind>theorem|lemma|def|inductive|structure|abbrev|opaque|axiom|instance|class|"
    r"example|mutual|namespace|section|end)\b(?:[ \t]+(?P<name>[\w'.]+))?"
)


def theorem_span(file, name):
    lines = file.read_text(encoding="utf-8").splitlines()
    declarations = [(index, match) for index, line in enumerate(lines, 1)
                    if (match := LEAN_DECLARATION.match(line))]
    for position, (first, match) in enumerate(declarations):
        if match["kind"] in ("theorem", "lemma") and match["name"] == name:
            indent = len(match["indent"])
            last = next((index for index, later in declarations[position + 1:]
                         if len(later["indent"]) <= indent), len(lines) + 1)
            return first, last
    raise CheckError(f"unknown theorem {name} in {file}")


def prove(entry, root=ROOT):
    kernel, extracted, proof = (entry[k] for k in ("kernel", "extracted", "proof"))
    run([root / "bin/raven-ir", "check-lean", kernel, extracted], cwd=root)
    run([root / "bin/raven-lean", "prove", proof], cwd=root)
    for mutant in entry.get("mutants", []):
        with private_tree(root) as private:
            change(private, sorted((private / kernel).glob("*.odin")), mutant)
            run([root / "bin/raven-ir", "extract-lean", kernel, "-o", extracted], cwd=private)
            first, last = theorem_span(private / proof, mutant["theorem"])
            run([root / "bin/raven-lean", "prove", proof], cwd=private,
                expect="theorem", theorem_location=(proof, first, last))


def quint_cache(root=ROOT):
    # Use the physical Raven output for persistence. Only Quint needs an alias.
    return (root / ".raven").resolve(strict=True) / "quint" / (
        f"{QUINT_VERSION}-{platform.system().lower()}-{platform.machine()}")


def quint_home(cache):
    # Quint passes paths to the shell, and its tool paths also appear in PATH.
    if QUINT_SHELL_PATH.fullmatch(str(cache)):
        return cache
    aliases = Path("/tmp") / f"kinko-quint-{os.getuid()}"
    aliases.mkdir(mode=0o700, exist_ok=True)
    info = aliases.lstat()
    require(stat.S_ISDIR(info.st_mode) and info.st_uid == os.getuid() and info.st_mode & 0o077 == 0,
            f"Quint alias directory must be private: {aliases}")
    alias = aliases / sha256(os.fsencode(cache)).hexdigest()
    try:
        alias.symlink_to(cache, target_is_directory=True)
    except FileExistsError:
        pass
    require(alias.is_symlink() and alias.resolve() == cache, f"invalid Quint cache alias: {alias}")
    return alias


def tool_path(name):
    for directory in os.get_exec_path():
        path = shutil.which(name, path=directory)
        if path is None:
            continue
        candidate = Path(path).absolute()
        # A mise shim can't activate a tool from Veil's clean environment.
        if candidate.parent.name == "shims":
            result = subprocess.run(["mise", "which", name], capture_output=True, text=True)
            if result.returncode == 0 and Path(result.stdout.strip()).is_file():
                return Path(result.stdout.strip())
        else:
            return candidate
    raise CheckError(f"required executable {name} is missing")


def quint_system_path(home, system_dirs):
    excluded = {"elan", "lake", "lean", "java"}
    for directory in map(Path, system_dirs):
        if not any(os.access(directory / name, os.X_OK) for name in excluded):
            yield directory
            continue
        # Keep PATH order and share the filtered directory across invocations.
        # Publish via rename so concurrent readers never see a partial directory.
        names = sorted(path.name for path in directory.iterdir() if path.name not in excluded)
        digest = sha256(os.fsencode(directory) + b"\0" + b"\0".join(map(os.fsencode, names))).hexdigest()
        filtered = home / f"system-tools-{digest}"
        if not filtered.is_dir():
            with tempfile.TemporaryDirectory(dir=home, prefix="system-tools-") as staging:
                tools = Path(staging) / "bin"
                tools.mkdir()
                for name in names:
                    (tools / name).symlink_to(directory / name)
                try:
                    tools.rename(filtered)
                except OSError:
                    if not filtered.is_dir():
                        raise
        yield filtered


def quint_environment(home, temporary, system_dirs=("/usr/bin", "/bin", "/usr/sbin", "/sbin")):
    keep = ("HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "TERM", "NO_COLOR", "FORCE_COLOR",
            "SSL_CERT_FILE", "SSL_CERT_DIR", "http_proxy", "https_proxy", "no_proxy",
            "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY")
    env = {name: os.environ[name] for name in keep if name in os.environ}
    elan = home / "veil/elan"
    env.update(QUINT_HOME=str(home), ELAN_HOME=str(elan), TMPDIR=str(temporary),
               PATH=os.pathsep.join(map(str, (elan / "bin", home / "tools",
                                            *quint_system_path(home, system_dirs)))))
    return env


@contextmanager
def quint_workspace(root, *, prepare=False, need_veil=True):
    cache = quint_cache(root)
    if prepare:
        cache.mkdir(mode=0o700, parents=True, exist_ok=True)
    require(cache.is_dir(), "Quint toolchain is missing. Run mise run veil:prepare.")
    home = quint_home(cache)
    quint = tool_path("quint")
    with (cache.with_name(cache.name + ".lock").open("a") as lock,
          tempfile.TemporaryDirectory(prefix="quint-", dir=home) as temporary):
        lock_quint(lock, fcntl.LOCK_EX if prepare else fcntl.LOCK_SH)
        env = quint_environment(home, temporary)
        ready = home / ".kinko-ready"
        pinned = f"{QUINT_VERSION}\n{VEIL_LEAN}\n"
        version = run([quint, "--version"], root, env, capture=True, timeout=30)
        require(version.strip() == QUINT_VERSION, f"expected Quint {QUINT_VERSION}, got {version.strip()}")
        if prepare and not ready.exists():
            prepare_quint_installation(quint, home, env, root)
            marker = Path(temporary) / "ready"
            marker.write_text(pinned, encoding="utf-8")
            marker.replace(ready)
        require(ready.is_file() and ready.read_text(encoding="utf-8") == pinned,
                "Quint toolchain is missing or incomplete. Run mise run veil:prepare.")
        require(os.access(home / RUST_EVALUATOR, os.X_OK), "the pinned Quint Rust evaluator is missing")
        if need_veil:
            elan_bin = home / "veil/elan/bin"
            require(all((elan_bin / tool).is_file() and os.access(elan_bin / tool, os.X_OK)
                        for tool in ("elan", "lake", "lean")),
                    "Veil's pinned elan, Lake and Lean launchers are missing")
            require(any(workspace.is_file()
                        for workspace in home.glob("veil/workspace-*/.lake/build/lib/lean/Quint.olean")),
                    "the compiled Quint library for Veil is missing")
            lean = home / "veil/elan/toolchains/leanprover--lean4---v4.35.0/bin"
            require(all(os.access(lean / tool, os.X_OK) for tool in ("lean", "lake")),
                    f"Veil's pinned Lean and Lake are missing ({VEIL_LEAN})")
            run([quint, "veil", "status"], root, env, timeout=30)
        yield quint, home, env, Path(temporary)


def lock_quint(lock, mode):
    # CheckRun can interrupt a worker waiting for a separate runner to finish.
    session = ACTIVE_RUN.get()
    if session is None:
        fcntl.flock(lock, mode)
        return
    while True:
        try:
            fcntl.flock(lock, mode | fcntl.LOCK_NB)
            return
        except BlockingIOError:
            with session.condition:
                interrupted = session.condition.wait_for(lambda: session.stopped, timeout=0.2)
                require(not interrupted, "check run interrupted while waiting for the Quint cache")


def keep_veil_checkers(home):
    # Quint 0.35.0 has no capacity setting. It keeps four directories, and
    # skips eviction of any others touched in the last minute. The external
    # lock covers both the timestamp adjustment and Quint's entire invocation.
    now = time()
    for path in home.glob("veil/workspace-*/.lake/quint_checkers/*"):
        if path.is_dir() and not path.is_symlink() and path.stat().st_mtime < now + CHECKER_HOLD / 2:
            os.utime(path, (now + CHECKER_HOLD, now + CHECKER_HOLD))


def veil_verdict(quint, arguments, invariant, cwd, home, env, temporary):
    with (home / ".checkers.lock").open("a") as lock:
        lock_quint(lock, fcntl.LOCK_EX)
        keep_veil_checkers(home)
        try:
            return model_verdict(quint, ["verify", *arguments, "--backend", "veil"],
                                 "veil", invariant, cwd, env, temporary)
        finally:
            keep_veil_checkers(home)


def prepare_quint_installation(quint, home, env, root):
    write_block(f"Preparing Quint {QUINT_VERSION} in {home}\n"
                f"Downloads elan 4.2.4, {VEIL_LEAN}, Veil 2.0 and its Lean packages, "
                "and the Quint Rust simulator. Allow about 5 GB on the build volume.\n")
    tools = home / "tools"
    tools.mkdir(exist_ok=True)
    for name in ("git", "curl", "npm", "npx", "node", "unzip"):
        target = tools / name
        executable = tool_path(name)
        if not target.is_symlink():
            target.symlink_to(executable)
        require(target.resolve() == executable.resolve(), f"stale Veil installation tool: {target}")
    pending = home / "veil/.setup.lock"
    if pending.is_file():
        pid = pending.read_text(encoding="utf-8").strip()
        require(re.fullmatch(r"[1-9][0-9]*", pid), f"unreadable Quint installation lock: {pending}")
        try:
            os.kill(int(pid), 0)
        except ProcessLookupError:
            pending.unlink()
    run([quint, "veil", "install"], root, env, timeout=3600)
    run([quint, "veil", "status"], root, env, timeout=30)
    # Download the evaluator here, before readers share the installation.
    temporary = Path(env["TMPDIR"])
    probe = temporary / "veil_probe.qnt"
    probe.write_text("""module veil_probe {
  var n: int
  action init = n' = 0
  action step = n' = 1 - n
  val safe = n == 0 or n == 1
}
""", encoding="utf-8")
    args = [probe, "--main", "veil_probe", "--step", "step", "--invariant", "safe"]
    rust = ["run", *args, "--backend", "rust", "--max-samples", "1", "--seed", "42", "--n-threads", "1"]
    require(model_verdict(quint, rust, "rust", "safe", root, env, temporary) == "ok",
            "Quint's rust failed its installation check")
    require(veil_verdict(quint, args, "safe", root, home, env, temporary) == "ok",
            "Quint's veil failed its installation check")


def model_verdict(quint, arguments, engine, invariant, cwd, env, temporary):
    with tempfile.TemporaryDirectory(dir=temporary, prefix="verdict-") as output:
        report = Path(output) / "result.json"
        command = [quint, *arguments, "--out", report]
        started = monotonic()
        code, diagnostics = run(command, cwd, env, expect="result", timeout=MODEL_TIMEOUT)
        elapsed = monotonic() - started
        require(code in (0, 1) and report.is_file(),
                f"{engine} gave no verdict for {invariant} (exit {code}): {shlex.join(map(os.fspath, command))}")
        try:
            result = read_json(report)
        except (ValueError, OSError) as exc:
            raise CheckError(f"unreadable {engine} report for {invariant}: {exc}") from exc
        require(type(result) is dict, f"invalid {engine} report for {invariant}")
        require(result.get("errors") == []
                and result.get("stage") == ("running" if engine == "rust" else "verifying"),
                f"{engine} gave an error for {invariant}: {result.get('errors') or result.get('message')}")
        status = result.get("status")
        if code == 0 and status == "ok":
            require(not result.get("violated"), f"{engine} reported conflicting verdicts for {invariant}")
            if engine == "veil":
                explored = result.get("exploredStates")
                require(type(explored) is int and explored >= 1,
                        f"veil must report at least one explored state for {invariant} (exploredStates={explored!r})")
            write_block(f"[ok] {engine}: {invariant} ({elapsed:.2f}s)\n")
            return status
        # Only one invariant is selected. Rust and TLC 0.35 omit its name
        # from their structured counterexamples, whereas Veil identifies it.
        violated = result.get("violated", [invariant] if engine in ("rust", "tlc") else None)
        trace = result.get("trace")
        has_trace = isinstance(trace, list) and bool(trace)
        # TLC can report a violation without emitting a trace in Quint 0.35.
        require(code == 1 and status == "violation" and violated == [invariant]
                and (has_trace or (engine == "tlc" and "trace" not in result)),
                f"{engine} gave no counterexample for {invariant} (exit {code}, status {status!r}): "
                f"{diagnostics.strip()}")
        states = f", {len(trace)} states" if has_trace else ""
        write_block(f"[violation] {engine}: {invariant} ({elapsed:.2f}s{states})\n")
        return status


def partial_operators(expression):
    if isinstance(expression, dict):
        if expression.get("kind") == "name" and expression.get("name") in PARTIAL_OPERATORS:
            yield expression["name"]
        if expression.get("kind") == "app" and (operator := expression.get("opcode")) in PARTIAL_OPERATORS:
            args = expression["args"]
            if not (operator in ("idiv", "imod") and len(args) == 2
                    and args[1].get("kind") == "int" and args[1]["value"] > 0):
                yield operator
        for value in expression.values():
            yield from partial_operators(value)
    elif isinstance(expression, list):
        for value in expression:
            yield from partial_operators(value)


def validate_definedness(reviews):
    require(type(reviews) is dict and reviews, "definedness requires at least one reviewed syntax digest")
    for digest, review in reviews.items():
        require(re.fullmatch(r"[0-9a-f]{64}", digest), f"invalid definedness digest {digest!r}")
        fields(review, "operators argument")
        operators = array(review["operators"])
        require(all(type(name) is str and name in PARTIAL_OPERATORS for name in operators)
                and operators == sorted(set(operators)), "definedness operators must be known, sorted and unique")
        require(nonempty(review["argument"]).strip(), "definedness needs a proof argument")


def check_model_definedness(quint, root, cwd, env, temporary, arguments, reviews=None):
    # The compiler resolves imports and aliases before the scan. Bind each
    # reviewed proof to the compiled syntax and to the exact property checked.
    with tempfile.TemporaryDirectory(dir=temporary, prefix="definedness-") as output:
        report = Path(output) / "compiled.json"
        run([quint, "compile", *arguments, "--target", "json", "--out", report],
            cwd, env, timeout=MODEL_TIMEOUT,
            log=lambda block: write_block("\n".join(line for line in block.splitlines()
                                                     if not line.startswith('{"stage":"compiling"')) + "\n"))
        compiled = read_json(report)
    require(type(compiled) is dict and compiled.get("stage") == "compiling" and compiled.get("errors") == []
            and isinstance(compiled.get("modules"), list) and compiled["modules"],
            "Quint compiler gave no module syntax for the definedness check")
    modules = compiled["modules"]
    operators = sorted(set(partial_operators(modules)))
    if not operators:
        return
    digest = sha256(json.dumps([arguments, modules], sort_keys=True, separators=(",", ":")).encode()).hexdigest()
    proof = reviews.get(digest) if reviews else None
    if proof is None:
        proofs = read_json(root / "tests/vectors/foundation/quint-definedness.json")
        proof = proofs.get(digest)
    require(type(proof) is dict and proof.get("operators") == operators and proof.get("argument"),
            f"unreviewed partial Quint operators {', '.join(operators)} in {' '.join(arguments)} "
            f"(syntax digest {digest})")
    write_block(f"Matched definedness review {digest[:12]} ({', '.join(operators)})\n")


def exhaustive_model(entry, invariant, module, cwd, root=ROOT):
    arguments = [entry["spec"], "--main", module, "--step", entry.get("step", "step"), "--invariant", invariant]
    engine = entry.get("backend", "veil")
    reviews = entry.get("definedness")
    if engine == "tlc":
        require("reason" in entry and nonempty(entry["reason"]).strip(), "TLC requires a model-specific reason")
        write_block(f"Exhaustive backend TLC for {module}.{invariant} because {entry['reason']}\n")
        # TLC needs Java. Give it the caller's Java only for this explicit engine.
        with quint_workspace(root, need_veil=False) as (quint, _, env, temporary):
            check_model_definedness(quint, root, cwd, env, temporary, arguments, reviews)
            env["PATH"] = os.environ["PATH"]
            if "JAVA_HOME" in os.environ:
                env["JAVA_HOME"] = os.environ["JAVA_HOME"]
            with socket.socket() as reserved:
                reserved.bind(("127.0.0.1", 0))
                port = reserved.getsockname()[1]
            return model_verdict(quint, ["verify", *arguments, "--backend", "tlc",
                                        "--server-endpoint", f"127.0.0.1:{port}"],
                                 engine, invariant, cwd, env, temporary)
    require(engine == "veil", f"unknown exhaustive engine {engine!r}")
    write_block(f"Exhaustive backend Veil for {module}.{invariant}\n")
    with quint_workspace(root) as (quint, home, env, temporary):
        check_model_definedness(quint, root, cwd, env, temporary, arguments, reviews)
        return veil_verdict(quint, arguments, invariant, cwd, home, env, temporary)


def check_model_property(entry, module, invariant, cwd, root, *, witness=False):
    if witness:
        arguments = [entry["spec"], "--main", module, "--step", entry.get("step", "step"), "--invariant", invariant]
        with quint_workspace(root, need_veil=False) as (quint, _, env, temporary):
            status = model_verdict(quint, ["run", *arguments, "--backend", "rust", *SIMULATION],
                                   "rust", invariant, cwd, env, temporary)
        if status == "violation":
            return
        write_block(f"No simulated counterexample for {module}.{invariant}. Running the declared exhaustive backend.\n")
    status = exhaustive_model(entry, invariant, module, cwd, root)
    expected = "violation" if witness else "ok"
    require(status == expected, f"{module}.{invariant}: expected {expected}, got {status}")


def verify_model(entry, root=ROOT):
    spec = entry["spec"]
    main = entry.get("main", Path(spec).stem)
    extractions = entry.get("extracted", [])
    for ext in extractions:
        run([root / "bin/raven-ir", "check-quint", ext["kernel"], ext["file"]], cwd=root)
    if entry.get("tests"):
        with quint_workspace(root, need_veil=False) as (quint, _, env, _temporary):
            for module in entry["tests"]:
                run([quint, "test", spec, "--main", module, "--backend", "rust"],
                    root, env, timeout=MODEL_TIMEOUT)

    # Quint's exhaustive backends may write relative to their working directory.
    # Keeping normal models in private working directories also isolates
    # their output from concurrently running mutant and scaffold checks.
    with private_tree(root, writable=False) as work:
        check_model_property(entry, main, entry["invariant"], work, root)
        for witness in entry.get("witnesses", []):
            check_model_property(entry, main, witness, work, root, witness=True)
        source_count = 0
        source_seconds = 0.0
        for mutant in entry.get("mutants", []):
            if "main" in mutant:
                check_model_property(entry, mutant["main"], mutant["breaks"], work, root, witness=True)
                continue
            started = monotonic()
            with private_tree(root) as private:
                if "kernel" in mutant:
                    ext = next(item for item in extractions if item["kernel"] == mutant["kernel"])
                    change(private, sorted((private / ext["kernel"]).glob("*.odin")), mutant)
                    run([root / "bin/raven-ir", "extract-quint", ext["kernel"], "-o", ext["file"]], cwd=private)
                else:
                    change(private, [private / spec], mutant)
                check_model_property(entry, main, mutant["breaks"], private, root, witness=True)
            source_count += 1
            source_seconds += monotonic() - started
        if source_count:
            write_block(f"{spec}: {source_count} source mutant(s) checked in {source_seconds:.2f}s\n")


def shorten_trace(path):
    data = read_json(path)

    def names(keys):
        short = [key.rsplit("::", 1)[-1] if not key.startswith("#") else key for key in keys]
        require(len(set(short)) == len(short), f"{path}: repeated shortened variable name")
        return short

    data["vars"] = names(data["vars"])
    data["states"] = [dict(zip(names(state), state.values())) for state in data["states"]]
    path.write_text(json.dumps(data, separators=(",", ":")) + "\n", encoding="utf-8")


def joined_replay_coverage(outputs):
    # An opt-in adapter prints one report with all required categories and
    # whether each was exercised. The adapter owns the category definitions.
    combined = None
    for output in outputs:
        reports = re.findall(r"(?m)^\[replay coverage\] (.+)$", output)
        require(len(reports) == 1, "expected one replay coverage report per shard")
        def unique(pairs):
            require(len(dict(pairs)) == len(pairs), "duplicate replay coverage category")
            return dict(pairs)

        seen = json.loads(reports[0], object_pairs_hook=unique)
        require(type(seen) is dict and seen and all(name and type(hit) is bool for name, hit in seen.items()),
                "expected named replay coverage categories with boolean values")
        if combined is None:
            combined = seen
        else:
            require(combined.keys() == seen.keys(), "inconsistent replay coverage categories")
            for name, hit in seen.items():
                combined[name] |= hit
    missing = sorted(name for name, hit in combined.items() if not hit)
    require(not missing, f"missing replay coverage: {', '.join(missing)}")


# Some legacy adapters exit 1 for decode, setup and comparison failures.
# Count only their comparison diagnostic. New adapters can emit [violation].
REPLAY_MISMATCH = {
    "replay/bws_call": r"^call at state \d+ \([^)]+\): result ",
    "replay/cli_dispatch": (r"^(?:actual |operand count differs |parser published a handler payload for (?:help|error))"
                            r".*\n.+ step \d+ operation .+ expected "),
    "replay/folder_lifecycle": r"^actual / expected: record ",
    "replay/session_admin": r"^replay mismatch: ",
    "replay/sync_plan": r"^.+ step \d+ .+ format metadata ",
    "replay/sync_run": r"^sync replay differs: ",
    "replay/vault_lock": r"^.+ step \d+ action \S+ kind STATE_MISMATCH$",
    "replay/vault_replace": r"^.+ step \d+ action \S+ kind STATE_MISMATCH$",
}


class ReplayShard(NamedTuple):
    argv: list
    status: int | None
    output: str
    log: str
    rejected: bool
    cancelled: bool


def run_replay_shards(adapter, binary, traces, cwd, env, directory, jobs, *, coverage=None):
    count = min(jobs, len(traces))
    require(count > 0, "no replay traces")
    session = ACTIVE_RUN.get()
    stop = Event() if session is not None and coverage is None and count > 1 else None
    divergence = r"^\[violation\](?:\s|$)"
    if adapter in REPLAY_MISMATCH:
        divergence += "|" + REPLAY_MISMATCH[adapter]

    def shard(index):
        argv = [binary, *traces[index::count]]
        blocks = []
        with tempfile.TemporaryDirectory(dir=directory, prefix="shard-") as tmp:
            shard_env = dict(env, TMPDIR=tmp + os.sep, TMP=tmp, TEMP=tmp)
            if coverage is not None:
                shard_env["KINKO_REPLAY_COVERAGE"] = coverage
            token = REPLAY_STOP.set(stop)
            try:
                status, output = run(argv, cwd=cwd, env=shard_env, expect="result", log=blocks.append)
            except ReplayStopped:
                blocks.append(f"$ {shlex.join(map(os.fspath, argv))}\n")
                status, output = None, ""
            except CheckError as error:
                status, output = None, str(error)
                if not blocks:
                    blocks.append(f"$ {shlex.join(map(os.fspath, argv))}\n{output}\n")
            finally:
                REPLAY_STOP.reset(token)
        rejected = coverage is None and status == 1 and bool(re.search(divergence, output, re.MULTILINE))
        if rejected and stop is not None:
            session.stop_replay(stop)
        cancelled = stop is not None and stop.is_set() and (
            (status is None and not output) or status == -signal.SIGTERM)
        if cancelled:
            blocks.append("Shard stopped after another shard observed divergence\n")
        return ReplayShard(argv, status, output, "".join(blocks), rejected, cancelled)

    if count == 1:
        results = [shard(0)]
    else:
        with ThreadPoolExecutor(max_workers=count) as pool:
            work = [pool.submit(copy_context().run, shard, index) for index in range(count)]
            results = [future.result() for future in work]
    for result in results:
        write_block(result.log)

    if coverage is not None:
        for result in results:
            require(result.status == 0, f"replay failed with exit {result.status}: "
                    f"{shlex.join(map(os.fspath, result.argv))}")
        if coverage == "report":
            try:
                joined_replay_coverage(result.output for result in results)
            except (CheckError, ValueError) as exc:
                commands = "\n    ".join(shlex.join(map(os.fspath, result.argv)) for result in results)
                raise CheckError(f"{exc}; replay shard commands:\n    {commands}") from exc
        return

    for result in results:
        require(result.rejected or result.cancelled or result.status == 0,
                f"expected replay divergence, got exit {result.status}: {shlex.join(map(os.fspath, result.argv))}")
    require(any(result.rejected for result in results),
            f"expected replay divergence, got exit 0 in every shard: {binary}")
    write_block("[violation] replay observed a mutant divergence\n")


def verify_replay(entry, env, root=ROOT, *, binary):
    if not (root / ".raven").is_dir():
        run([root / "bin/raven", "builds", "prepare"], cwd=root, env=env)
    spec, adapter = entry["spec"], entry["adapter"]
    if (root / adapter / "raven.model.json").is_file():
        run([root / "bin/raven-quint", "check-codegen", str(Path(adapter) / "raven.model.json")], cwd=root)
    program = {"package": adapter}
    session = ACTIVE_RUN.get()
    jobs = session.jobs if session is not None else 1
    with tempfile.TemporaryDirectory(dir=root / ".raven", prefix="check-replay-") as temporary:
        directory = Path(temporary).resolve()
        with quint_workspace(root, need_veil=False) as (quint, _, quint_env, _temporary):
            run([quint, "run", spec, "--main", entry.get("main", Path(spec).stem),
                 "--step", entry.get("step", "step"), "--invariant", entry["invariant"],
                 "--backend", "rust", "--max-samples", str(entry.get("samples", entry["traces"])),
                 "--n-traces", str(entry["traces"]), "--max-steps", str(entry["steps"]),
                 "--seed", str(entry.get("seed", 42)), "--out-itf", directory / "trace-{seq}.itf.json"],
                cwd=root, env=quint_env, timeout=MODEL_TIMEOUT)
        traces = sorted(directory.glob("*.itf.json"))
        require(len(traces) == entry["traces"], f"expected {entry['traces']} traces, got {len(traces)}")
        for trace in traces:
            shorten_trace(trace)
        traces.extend(root / path for path in entry.get("fixed", []))
        replay_env = {name: value for name, value in env.items() if name != "KINKO_REPLAY_COVERAGE"}
        sharded = jobs > 1 and entry.get("coverage") == "sharded"
        # Legacy adapters check aggregate coverage inside one process.
        run_replay_shards(adapter, binary, traces, root, replay_env, directory,
                          jobs if sharded else 1, coverage="report" if sharded else "1")
        for mutant in entry.get("mutants", []):
            with private_tree(root) as private:
                change(private, [private / mutant["file"]], mutant)
                private_env = dict(replay_env, ODIN_BUILD_ROOT=str(private / ".private-builds/odin"))
                mutant_binary = build_program(program, private, env=private_env)
                run_replay_shards(adapter, mutant_binary, traces, private, replay_env, directory, jobs)


def check_odin(path, programs):
    if path in SPACE_INDENTED_REPLAYS:
        # Raven emits four-space indents. Normalize only its generated files
        # in the vet copy so handwritten code still gets every style check.
        with private_tree() as work:
            name = Path(path).name
            for part in ("adapter", "types"):
                source = work / path / f"{name}_{part}.gen.odin"
                require(source.is_file() and not source.is_symlink(),
                        f"{source.name}: expected a regular generated file")
                code = source.read_text(encoding="utf-8")
                require(code.startswith("// Code generated by raven-quint codegen "),
                        f"{source.name}: missing generated file header")
                code = re.sub(r"(?m)^(?: {4})+", lambda match: "\t" * (len(match[0]) // 4), code)
                source.write_text(code, encoding="utf-8")
            # The imported Raven runtime has its own formatting conventions.
            # All handwritten files in the adapter stay subject to strict vet.
            vet_odin(path, programs, cwd=work, extra_flags=("-vet-packages:main",))
        return
    vet_odin(path, programs)


def vet_odin(path, programs, *, cwd=ROOT, extra_flags=()):
    flags = [] if path in programs else ["-no-entry-point"]
    if path.endswith(".odin"):
        flags.append("-file")
    failures = []
    for target in ([], ["-target:linux_amd64"], ["-target:linux_arm64"]):
        try:
            run(["odin", "check", path, *VET, *extra_flags, *flags, *target], cwd=cwd)
        except CheckError as exc:
            failures.append(str(exc))
    require(not failures, "\n    ".join(failures))


def exclusive_check(kind, entry):
    if kind == "tests":
        # These packages cover real wait deadlines, mount helpers or keychains.
        return Path(entry["package"]).name in {"input", "process", "folder", "session", "cli", "acceptance"}
    if kind == "scripts":
        # Each of these tools can measure time or use an OS service.
        if "scripts/dev-e2e.sh" in entry:
            return True
        return any(re.search(r"(?:bench|timeout|keychain|hdiutil|differential|test_input|"
                             r"test_exchange|reference_check|oracle)", arg)
                   for arg in entry if arg.endswith(".py"))
    return False


def schedule_checks(submit, checked, programs, kinds, release, check_all, env, workspace):
    binaries = {}

    def normal_binary(identifier, package, label):
        path = (ROOT / package).resolve()
        if path not in binaries:
            build_env = dict(env, ODIN_BUILD_ROOT=str(workspace / "programs"))
            binaries[path] = submit(identifier, "programs", label, build_program,
                                    {"package": package}, ROOT, release, build_env)
        return binaries[path]

    def with_programs(helpers, function, entry, binary=None, *, output=None):
        job_env = dict(env, **{f"KINKO_TEST_{name.upper()}": str(future.result())
                              for name, future in helpers.items()})
        if function is run:
            # Scripts using the oracle must see both their own builds and the
            # registered helpers below the shared allowed output root.
            job_env["KINKO_CHECK_PROGRAM_ROOT"] = str(output)
            return function(entry, ROOT, job_env)
        if function is test_package:
            job_env["ODIN_BUILD_ROOT"] = str(output)
            return function(entry, release, job_env)
        return function(entry, job_env, binary=binary.result())

    def prepare(identifier, data):
        adapters = {Path(entry["adapter"]) for entry in data.get("replay", [])} if replay else set()
        if not all_programs and not adapters:
            return {}
        names = [entry["name"] for entry in data.get("programs", [])
                 if all_programs or Path(entry["package"]) in adapters] + data.get("uses", [])
        return {name: normal_binary(identifier, programs[name][1]["package"], f"program {name}")
                for name in dict.fromkeys(names)}

    selected_paths = [path for data in checked.values() for path in data.get("check", [])]
    if "imports" in kinds:
        submit("repository", "imports", "imports", verify_imports, selected_paths, check_all=check_all)
    program_paths = {entry["package"] for _, entry in programs.values()}
    all_programs = any(kind in kinds for kind in ("programs", "tests", "scripts"))
    replay = "replay" in kinds
    number = 0
    for identifier, data in checked.items():
        helpers = prepare(identifier, data)
        for kind in kinds:
            if kind not in ("check", "tests", "lean", "quint", "replay", "scripts"):
                continue
            for entry in data.get(kind, []):
                number += 1
                output = workspace / str(number)
                if kind == "check":
                    submit(identifier, kind, entry, check_odin, entry, program_paths)
                elif kind == "tests":
                    submit(identifier, kind, entry["package"], with_programs, helpers, test_package, entry,
                           output=output, exclusive=exclusive_check(kind, entry))
                elif kind == "lean":
                    submit(identifier, kind, entry["proof"], prove, entry)
                elif kind == "quint":
                    submit(identifier, kind, entry["spec"], verify_model, entry)
                elif kind == "replay":
                    adapter = entry["adapter"]
                    binary = normal_binary(identifier, adapter, f"program {adapter}")
                    submit(identifier, kind, adapter, with_programs, helpers, verify_replay, entry, binary)
                elif kind == "scripts":
                    submit(identifier, kind, shlex.join(entry), with_programs, helpers, run, entry,
                           output=output, exclusive=exclusive_check(kind, entry))


def run_checks(checked, programs, kinds, release, *, check_all=False, jobs=None):
    jobs = worker_count(os.environ.get("KINKO_CHECK_JOBS")) if jobs is None else jobs
    session = CheckRun(jobs)
    tasks = []
    timings = {}
    timing_lock = Lock()
    started = monotonic()
    write_block(f"Package checks with {jobs} worker(s)\n")
    if not (ROOT / ".raven").is_dir():
        run([ROOT / "bin/raven", "builds", "prepare"])

    def task(identifier, kind, exclusive, function, args, kwargs):
        begin = monotonic()
        active = ACTIVE_RUN.set(session)
        command_kind = COMMAND_KIND.set(kind)
        lock = EXCLUSIVE.set(exclusive)
        try:
            return function(*args, **kwargs)
        finally:
            EXCLUSIVE.reset(lock)
            COMMAND_KIND.reset(command_kind)
            ACTIVE_RUN.reset(active)
            end = monotonic()
            with timing_lock:
                first, last = timings.get(identifier, (begin, end))
                timings[identifier] = (min(begin, first), max(end, last))

    with (tempfile.TemporaryDirectory(dir=ROOT / ".raven", prefix="pc-") as tmp,
          check_workers(session) as pool):
        workspace = Path(tmp).resolve()
        env = dict(os.environ, ODIN_BUILD_ROOT=str(workspace))

        def submit(identifier, kind, label, function, *args, exclusive=False, **kwargs):
            future = pool.submit(task, identifier, kind, exclusive, function, args, kwargs)
            tasks.append((identifier, kind, label, future))
            return future

        failures = []
        schedule_checks(submit, checked, programs, kinds, release, check_all, env, workspace)
        for identifier, kind, label, future in tasks:
            try:
                future.result()
            except (CheckError, OSError, ValueError, KeyError) as exc:
                failures.append(f"{identifier} {kind} {label}: {exc}")

    write_block("Elapsed by package (overlapping wall times):\n" + "".join(
        f"  {name}: {last - first:.2f}s\n" for name, (first, last) in sorted(timings.items())))
    write_block("Elapsed by kind (sum of command times):\n" + "".join(
        f"  {kind}: {seconds:.2f}s in {count} command(s)\n"
        for kind, (count, seconds) in sorted(session.timings.items())))
    write_block(f"Total elapsed: {monotonic() - started:.2f}s\n")
    if failures:
        print("Failed checks:\n" + "\n".join(f"  {failure}" for failure in failures), file=sys.stderr)
    return int(bool(failures))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="action", required=True)
    job = sub.add_parser("run", help="run package checks",
                         epilog="Set KINKO_CHECK_JOBS to limit workers. The default is half the detected CPUs.")
    group = job.add_mutually_exclusive_group(required=True)
    group.add_argument("id", nargs="?")
    group.add_argument("--all", action="store_true")
    job.add_argument("--only", choices=KINDS, action="append")
    job.add_argument("--release", action="store_true")
    sub.add_parser("list")
    sub.add_parser("veil-path", help="print the physical Quint cache path for CI")
    sub.add_parser("prepare-veil", help="install the pinned Quint/Veil dependencies")
    program = sub.add_parser("program")
    program.add_argument("name")
    program.add_argument("--release", action="store_true")
    args = parser.parse_args()
    try:
        if args.action == "veil-path":
            print(quint_cache())
            return 0
        if args.action == "prepare-veil":
            with quint_workspace(ROOT, prepare=True):
                pass
            return 0
        paths = check_files()
        require(paths, "no package check files")
        if args.action == "program":
            with redirect_stdout(sys.stderr):
                programs = program_index(paths, {})
                require(args.name in programs, f"unknown program {args.name}")
                entry = programs[args.name][1]
                validate_program(entry, ROOT)
                env = os.environ.copy()
                if env.get("KINKO_CHECK_PROGRAM_ROOT"):
                    env["ODIN_BUILD_ROOT"] = env.pop("KINKO_CHECK_PROGRAM_ROOT")
                session = CheckRun(1)
                active = ACTIVE_RUN.set(session)
                try:
                    with check_workers(session) as pool:
                        binary = pool.submit(copy_context().run, build_program, entry,
                                             release=args.release, env=env).result()
                finally:
                    ACTIVE_RUN.reset(active)
            print(binary)
            return 0
        selected = paths if args.action == "list" or args.all else [p for p in paths if p.stem == args.id]
        require(selected, f"unknown package {getattr(args, 'id', None)}")
        checked = {p.stem: load_check(p) for p in selected}
        programs = program_index(paths, checked)
        check_uses(checked, programs)
        if args.action == "list":
            print("\n".join(checked))
            return 0
        release_kinds = ("programs", "tests")
        require(not args.release or not args.only or set(args.only) <= set(release_kinds),
                "--release accepts only programs and tests")
        kinds = args.only or (release_kinds if args.release else KINDS)
        return run_checks(checked, programs, kinds, args.release, check_all=args.all)
    except (CheckError, ValueError, OSError, KeyError) as exc:
        print(f"package_checks: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    def terminate(_signum, _frame):
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, terminate)
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        print("package_checks: interrupted", file=sys.stderr)
        sys.exit(130)
