"""Run the migration's package checks and build shared test programs."""

import argparse
import ast
from collections import Counter, defaultdict
from contextlib import ExitStack, contextmanager, nullcontext, redirect_stdout
from contextvars import ContextVar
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
from threading import Event, Lock
from time import monotonic, time
from types import GeneratorType
from typing import NamedTuple

from check_run import (
    ACTIVE_RUN, COMMAND_KIND, CURRENT, DECLARED_NEEDS, GROUP_FINISH, REPLAY_STOP,
    CheckError, CheckRun, Needs, ReplayStopped, append_report, command_needs, compare_reports,
    digest, report_path, require, stable_json, tree_digest, work_reports,
)
from odin_paths import _root

ROOT = Path(__file__).resolve().parents[1]
KINDS = ("check", "imports", "programs", "tests", "lean", "quint", "replay", "scripts")
VET = ["-vet", "-vet-nil-deref", "-vet-uninitialized", "-vet-atomic-access",
       "-vet-style", "-vet-semicolon", "-vet-tabs", "-ignore-unknown-attributes"]
TEST_FLAGS = ["-vet", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-ignore-unknown-attributes"]
SPACE_INDENTED_REPLAYS = {"replay/vault_lock", "replay/vault_replace"}
NAME = re.compile(r"[a-z][a-z0-9_-]*\Z")
SYMBOL = re.compile(r"[A-Za-z_][A-Za-z_0-9]*\Z")
COMMAND_LOG = ContextVar("command_log", default=None)
EXPLORED = ContextVar("explored_states", default=None)
DEFINEDNESS = ContextVar("definedness", default=None)
RESOURCES = frozenset({"keychain", "disk-image", "veil", "machine"})
DIFFERENTIAL_GATE = "tests/parity/cli/differential_gate.py"
TARGETS = ("darwin_arm64", "linux_amd64", "linux_arm64")
OUTPUT_LOCK = Lock()
QUINT_VERSION = "0.35.1"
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
                fields(item, "package", "sanitize threads needs")
                registration_needs(item, machine=False)
                package_path(item["package"], root)
                if "threads" in item:
                    number(item["threads"], 0)
                if "sanitize" in item:
                    sanitizers = array(item["sanitize"])
                    require(all(s in ("address", "thread") for s in sanitizers),
                            f"unknown sanitizer in {sanitizers}")
            elif key == "lean":
                fields(item, "kernel extracted proof", "mutants direct")
                require(item.get("direct", True) is True, "direct must be true when given")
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
                validate_script(item, root)
    scripts = [script_object(item) for item in data.get("scripts", [])]
    for script in scripts:
        if script.get("shards"):
            prefix = script["argv"]
            require(not any(other is not script and other["argv"][:len(prefix)] == prefix
                            for other in scripts),
                    f"sharded script argv is a prefix of another script: {shlex.join(prefix)}")
    return data


def arguments(argv, root=None):
    require(type(argv) is list and argv, "expected a nonempty argument array")
    for arg in argv:
        require(type(arg) is str and "\0" not in arg, f"invalid command argument {arg!r}")
        if root is not None and arg.endswith((".py", ".sh")) and not arg.startswith("-"):
            pathname(arg, root)
    nonempty(argv[0])
    return argv


def registration_needs(item, *, machine=True):
    names = array(item["needs"]) if "needs" in item else []
    require(all(type(name) is str and name in RESOURCES for name in names)
            and len(names) == len(set(names)), f"invalid resources: {names!r}")
    require("machine" not in names or (machine and len(names) == 1), "machine must stand alone")
    slots = item.get("slots", 1)
    require(type(slots) is int and 1 <= slots <= 6, "slots must be an integer from 1 to 6")
    require("heavy" not in item or item["heavy"] is True, "heavy must be true or absent")
    return Needs(slots, item.get("heavy", False), frozenset(names))


def script_object(item):
    return {"argv": item} if type(item) is list else item


def scenario_module():
    if str(ROOT / "tests") not in sys.path:
        sys.path.insert(0, str(ROOT / "tests"))
    import differential
    return differential


def validate_script(item, root):
    item = script_object(item)
    fields(item, "argv", "needs heavy slots shards covered_by")
    argv = arguments(item["argv"], root)
    needs = registration_needs(item).resources
    if "shards" in item:
        require(item["shards"] is True and not {"needs", "heavy", "slots", "covered_by"} & item.keys(),
                "shards must be true and requires per-shard needs")
    if "covered_by" in item:
        covering = nonempty(item["covered_by"])
        require(NAME.fullmatch(covering), "invalid covered_by package")
        covered_scenarios(argv, root)
        check = read_json(root / "tests/checks" / f"{covering}.json")
        require(check.get("id") == covering and any(is_differential_gate(script_object(entry))
                for entry in check.get("scripts", [])), f"{covering} has no sharded differential gate")
    require("scripts/bench.py" not in argv or "machine" in needs, "scripts/bench.py requires machine")
    require(not any(arg.startswith("tests/hdiutil/") for arg in argv) or "disk-image" in needs,
            "tests/hdiutil requires disk-image")
    if "tests/differential.py" in argv:
        paths = []
        for index, arg in enumerate(argv):
            if arg.startswith("--scenarios="):
                paths.append(root / arg.partition("=")[2])
            elif arg == "--scenarios":
                for token in argv[index + 1:]:
                    if token.startswith("-"):
                        break
                    paths.append(root / token)
        if not paths:
            require("--scenarios" not in argv, "--scenarios requires a path")
            paths.append(root / "tests/scenarios")
        differential = scenario_module()
        try:
            for scenario in differential.discover(paths, recursive=True):
                case = differential.load_json(scenario)
                differential.validate_scenario(case)
                missing = differential.scenario_needs(case) - needs
                require(not missing, f"{scenario.name} also requires {', '.join(sorted(missing))}")
        except ValueError as exc:
            raise CheckError(str(exc)) from exc


def is_differential_gate(config):
    return config.get("shards") is True and config["argv"][-1:] == [DIFFERENTIAL_GATE]


def covered_scenarios(argv, root):
    if "tests/differential.py" in argv:
        tail = argv[argv.index("tests/differential.py") + 1:]
        require(len(tail) >= 3 and tail[0] == "--scenarios" and tail[-1] == "--reference-only",
                "covered_by requires --scenarios PATH... --reference-only")
        paths = tail[1:-1]
    elif "tests/scenarios/folder/reference_check.py" in argv:
        paths = argv[argv.index("tests/scenarios/folder/reference_check.py") + 1:]
    else:
        raise CheckError("covered_by requires a reference-only scenario script")
    require(paths and all(path and not path.startswith("-") for path in paths),
            "covered_by requires explicit scenario paths")
    scenarios = root.resolve() / "tests/scenarios"
    result = {}
    for file in scenario_module().discover([root / path for path in paths], recursive=True):
        file = file.resolve()
        require(file.is_relative_to(scenarios) and file.suffix == ".json",
                f"covered scenario is outside tests/scenarios: {file}")
        relative = file.relative_to(scenarios)
        result[relative.with_suffix("").as_posix()] = ["--scenario", relative.as_posix()]
    return result


def validate_shards(output):
    def unique(pairs):
        require(len(dict(pairs)) == len(pairs), "duplicate shard field")
        return dict(pairs)

    shards = json.loads(output, object_pairs_hook=unique)
    identifiers = set()
    for shard in array(shards):
        fields(shard, "id args", "needs heavy slots")
        name = nonempty(shard["id"])
        require(name not in identifiers, f"repeated shard id {name!r}")
        identifiers.add(name)
        require(type(shard["args"]) is list, "shard args must be an array")
        arguments(["shard", *shard["args"]])
        registration_needs(shard, machine=False)
    return shards


def validate_program(item, root):
    fields(item, "name", "package build heavy slots needs")
    program_name(item["name"])
    require(("package" in item) != ("build" in item), "expected exactly one of package and build")
    if "package" in item:
        fields(item, "name package")
        package_path(item["package"], root)
    else:
        arguments(item["build"], root)
        require("--release" not in item["build"], "build must omit --release")
        registration_needs(item, machine=False)


def validate_model(key, item, root):
    if key == "quint":
        fields(item, "spec invariant", "main step extracted tests witnesses mutants backend reason definedness holds")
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
        fields(item, "spec invariant adapter traces steps", "main step samples seed fixed mutants coverage shards")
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
        for hold in array(item["holds"]) if "holds" in item else []:
            fields(hold, "find replace property")
            replacement(hold)
            symbol(hold["property"])
    else:
        pathname(item["adapter"], root, directory=True)
        if "coverage" in item:
            require(item["coverage"] == "sharded", "replay coverage must be 'sharded'")
        if "shards" in item:
            require(item.get("coverage") == "sharded" and type(item["shards"]) is int
                    and 1 <= item["shards"] <= 64, "shards requires sharded coverage and an integer from 1 to 64")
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
    local = COMMAND_LOG.get()
    if local is not None:
        local.append(block)
        return
    emit_block(block)


def emit_block(block):
    with OUTPUT_LOCK:
        print(block, end="", flush=True)


def worker_count(value):
    if value is None:
        return max(1, (os.cpu_count() or 1) // 2)
    require(re.fullmatch(r"[1-9][0-9]*", value), "KINKO_CHECK_JOBS must be a positive integer")
    return int(value)


def run(argv, cwd=ROOT, env=None, *, expect="ok", capture=False, theorem_location=None,
        timeout=None, log=write_block):
    require(not GROUP_FINISH.get(), "a group completion cannot start a command")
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
    build_root = Path(env["ODIN_BUILD_ROOT"]) if env.get("ODIN_BUILD_ROOT") else _root()
    return dict(env, ODIN_BUILD_ROOT=str((build_root / "release" if release else build_root).resolve()))


def program_flags(entry, root, release):
    flags = build_flags(root, release)
    if release and (root / entry["package"]).resolve() == root.resolve() / "src" and platform.system() == "Darwin":
        flags.extend(("-minimum-os-version:13.0", "-extra-linker-flags:-Wl,-dead_strip_dylibs"))
    return flags


def build_program(entry, root=ROOT, release=False, env=None):
    env = version_env(root, release, dict(os.environ if env is None else env))
    if "build" in entry:
        argv = [*entry["build"], *(["--release"] if release else [])]
        token = DECLARED_NEEDS.set(program_needs(entry, release))
        try:
            output = run(argv, cwd=root, env=env, capture=True)
        finally:
            DECLARED_NEEDS.reset(token)
        prefix = "Program: "
        lines = [line.removeprefix(prefix) for line in output.splitlines() if line.startswith(prefix)]
        require(len(lines) == 1 and Path(lines[0]).is_absolute(),
                f"{entry['name']}: expected exactly one absolute Program: path")
        binary = Path(lines[0]).resolve(strict=True)
        require(binary.is_relative_to(Path(env["ODIN_BUILD_ROOT"])) and binary.is_file()
                and os.access(binary, os.X_OK), f"{entry['name']}: invalid built program {binary}")
        return binary
    package = root / package_path(entry["package"], root)
    flags = program_flags(entry, root, release)
    return build_odin(package, flags, root, env)


def build_odin(package, flags, root, env):
    output = run([sys.executable, "-B", ROOT / "scripts/odin-build.py", "build", package,
                  *flags], cwd=root, env=env, capture=True)
    package = root / package
    prefix = "Odin output directory: "
    locations = [line.removeprefix(prefix) for line in output.splitlines() if line.startswith(prefix)]
    require(len(locations) == 1, f"missing Odin output directory for {package}")
    name = package.stem if package.is_file() else package.name
    binary = Path(locations[0]) / name
    require(binary.is_absolute() and binary.is_file(), f"built program is missing: {binary}")
    return binary


def program_needs(entry, release):
    needs = registration_needs(entry, machine=False)
    return needs._replace(heavy=True) if release else needs


def test_variants(entry, release):
    return [None] if release else [None, *entry.get("sanitize", [])]


def test_flags(entry, release, sanitizer, root):
    flags = list(dict.fromkeys([*build_flags(root, release), *TEST_FLAGS]))
    if "threads" in entry:
        flags.append(f"-define:ODIN_TEST_THREADS={entry['threads']}")
    if sanitizer:
        flags.extend(["-debug", f"-sanitize:{sanitizer}"])
    return flags


def test_count(output):
    counts = re.findall(r"(?m)^Finished (\d+) tests? in ", output)
    require(len(counts) == 1 and int(counts[0]) > 0, "expected exactly one nonzero Odin test count")
    return int(counts[0])


def test_run_needs(entry, sanitizer):
    return registration_needs(entry, machine=False)._replace(heavy=bool(sanitizer))


def test_variant(entry, release, env, sanitizer, root=ROOT):
    flags = test_flags(entry, release, sanitizer, root)
    test_env = version_env(root, release, env)
    binary = build_odin(entry["package"], ["-build-mode:test", *flags], root, test_env)
    yield test_run_needs(entry, sanitizer)
    if sanitizer == "address":
        test_env["ASAN_OPTIONS"] = "detect_stack_use_after_return=1"
    with tempfile.TemporaryDirectory(dir=binary.parent, prefix="run-") as work:
        test_env.update(TMPDIR=work + os.sep, TMP=work, TEMP=work)
        output = run([binary], cwd=root, env=test_env, capture=True)
    if CURRENT.get() is not None:
        effective("tests", package=entry["package"], sanitizer=sanitizer, flags=flags, count=test_count(output))


def test_package(entry, release, env, root=ROOT):
    for sanitizer in test_variants(entry, release):
        complete_phases(test_variant(entry, release, env, sanitizer, root))


def effective(kind, **record):
    job = CURRENT.get()
    if job is not None:
        job.effective.append(dict(kind=kind, **record))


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


LEAN_PREFIX = re.compile(r"(?:set_option|open|omit|include|attribute)\s+.+\s+in$")
LEAN_COMMENT = re.compile(r"/-|-/")
LEAN_ATTRIBUTE = re.compile(r"@\[.*\]$")


def theorem_end(lines, first, last):
    end = last - 1
    while end > first:
        line = lines[end - 1].strip()
        if not line or line.startswith("--") or LEAN_PREFIX.fullmatch(line) or LEAN_ATTRIBUTE.fullmatch(line):
            end -= 1
        elif line.endswith("-/"):
            depth = 0
            opening = None
            for index in range(end - 1, first - 2, -1):
                for token in reversed(list(LEAN_COMMENT.finditer(lines[index]))):
                    depth += 1 if token[0] == "-/" else -1
                    if depth == 0:
                        opening = (index, token.start())
                        break
                if opening is not None:
                    break
            if opening is None:
                break
            index, column = opening
            if lines[index][:column].strip():
                break
            end = max(first, index)
        else:
            break
    return end


def cut_proof(file, theorem):
    first, last = theorem_span(file, theorem)
    lines = file.read_text(encoding="utf-8").splitlines()
    end = theorem_end(lines, first, last)
    file.write_text("\n".join(lines[:end]) + "\n", encoding="utf-8")
    return first, end + 1


def complete_phases(iterator):
    for _ in iterator:
        pass


def lean_work(entry, root, mutant=None):
    kernel, extracted, proof = (entry[k] for k in ("kernel", "extracted", "proof"))
    # The extraction names its fragment. A private tree links raven.json, which Raven refuses as a marker.
    header = (root / extracted).read_text(encoding="utf-8").partition("\nnamespace ")[0].splitlines()
    advanced = "-- fragment: advanced" in header
    flags = ["--fragment=advanced", "--workspace-root", "."] if advanced else []
    env = {**os.environ, "RAVEN_SPEC_ROOT": str(root / "vendor/raven/tests/parity_native")} if advanced else None
    scope = private_tree(root) if mutant else nullcontext(root)
    with scope as cwd:
        if mutant:
            change(cwd, sorted((cwd / kernel).glob("*.odin")), mutant)
            run([root / "bin/raven-ir", "extract-lean", *flags, kernel, "-o", extracted], cwd=cwd, env=env)
            first, last = cut_proof(cwd / proof, mutant["theorem"])
        else:
            run([root / "bin/raven-ir", "check-lean", *flags, kernel, extracted], cwd=cwd, env=env)
        yield Needs(heavy=True)
        if mutant:
            run([root / "bin/raven-lean", "prove", proof], cwd=cwd,
                expect="theorem", theorem_location=(proof, first, last))
            effective("lean", kernel=kernel, extracted=extracted, proof=proof,
                      mutant=digest(mutant), theorem=mutant["theorem"], rejected=True)
        else:
            run([root / "bin/raven-lean", "prove", proof], cwd=cwd)
            effective("lean", kernel=kernel, extracted=extracted, proof=proof)


def prove(entry, root=ROOT):
    complete_phases(lean_work(entry, root))
    for mutant in entry.get("mutants", []):
        complete_phases(lean_work(entry, root, mutant))


def quint_cache(root=ROOT):
    # Use the physical Raven output for persistence. Only Quint needs an alias.
    return ((root / ".raven").resolve(strict=True) / "quint" /
            f"{QUINT_VERSION}-{platform.system().lower()}-{platform.machine()}").resolve()


def quint_home(cache):
    cache = cache.resolve()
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
        def read_version():
            return run([quint, "--version"], root, env, capture=True, timeout=30)

        session = ACTIVE_RUN.get()
        version = (session.compile([str(quint), "--version"], root, {}, read_version, write_block)
                   if session is not None else read_version())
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
    with session.lock_time():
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
        EXPLORED.set(result.get("exploredStates") if engine == "veil" else None)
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
    syntax = sha256(json.dumps([arguments, modules], sort_keys=True, separators=(",", ":")).encode()).hexdigest()
    proof = reviews.get(syntax) if reviews else None
    if proof is None:
        proofs = read_json(root / "tests/vectors/foundation/quint-definedness.json")
        proof = proofs.get(syntax)
    require(type(proof) is dict and proof.get("operators") == operators and proof.get("argument"),
            f"unreviewed partial Quint operators {', '.join(operators)} in {' '.join(arguments)} "
            f"(syntax digest {syntax})")
    DEFINEDNESS.set(digest(dict(syntax=syntax, review=proof)))
    write_block(f"Matched definedness review {syntax[:12]} ({', '.join(operators)})\n")


def property_arguments(entry, module, invariant):
    return [entry["spec"], "--main", module, "--step", entry.get("step", "step"), "--invariant", invariant]


def exhaustive_phases(entry, invariant, module, cwd, root):
    args = property_arguments(entry, module, invariant)
    engine = entry.get("backend", "veil")
    require(engine in ("tlc", "veil"), f"unknown exhaustive engine {engine!r}")
    if engine == "tlc":
        require("reason" in entry and nonempty(entry["reason"]).strip(), "TLC requires a model-specific reason")
        write_block(f"Exhaustive backend TLC for {module}.{invariant} because {entry['reason']}\n")
    else:
        write_block(f"Exhaustive backend Veil for {module}.{invariant}\n")
    with quint_workspace(root, need_veil=False) as (quint, _, env, temporary):
        check_model_definedness(quint, root, cwd, env, temporary, args, entry.get("definedness"))
    yield Needs(heavy=True, resources=frozenset({"veil"}) if engine == "veil" else frozenset())
    with quint_workspace(root, need_veil=engine == "veil") as (quint, home, env, temporary):
        if engine == "veil":
            return veil_verdict(quint, args, invariant, cwd, home, env, temporary)
        # TLC needs Java. Give it the caller's Java only for this explicit engine.
        env["PATH"] = os.environ["PATH"]
        if "JAVA_HOME" in os.environ:
            env["JAVA_HOME"] = os.environ["JAVA_HOME"]
        with socket.socket() as reserved:
            reserved.bind(("127.0.0.1", 0))
            port = reserved.getsockname()[1]
        return model_verdict(quint, ["verify", *args, "--backend", "tlc",
                                    "--server-endpoint", f"127.0.0.1:{port}"],
                             engine, invariant, cwd, env, temporary)


def exhaustive_model(entry, invariant, module, cwd, root=ROOT):
    return finish_phases(exhaustive_phases(entry, invariant, module, cwd, root))


def finish_phases(iterator):
    while True:
        try:
            next(iterator)
        except StopIteration as end:
            return end.value


def property_phases(entry, module, invariant, cwd, root, *, witness=False, mutant=None, scheduled=False):
    engine = entry.get("backend", "veil")
    limits = SIMULATION if witness else None
    verdict = None
    EXPLORED.set(None)
    DEFINEDNESS.set(None)
    if witness:
        args = property_arguments(entry, module, invariant)
        with quint_workspace(root, need_veil=False) as (quint, _, env, temporary):
            verdict = model_verdict(quint, ["run", *args, "--backend", "rust", *SIMULATION],
                                    "rust", invariant, cwd, env, temporary)
        if verdict == "violation":
            engine = "rust"
        else:
            write_block(f"No simulated counterexample for {module}.{invariant}. "
                        "Running the declared exhaustive backend.\n")
            yield Needs()
    if verdict != "violation":
        if scheduled:
            verdict = yield from exhaustive_phases(entry, invariant, module, cwd, root)
        else:
            verdict = exhaustive_model(entry, invariant, module, cwd, root)
    expected = "violation" if witness else "ok"
    require(verdict == expected, f"{module}.{invariant}: expected {expected}, got {verdict}")
    effective("quint", spec=entry["spec"], main=module, step=entry.get("step", "step"),
              property=invariant, engine=engine, verdict=verdict, simulation=limits,
              explored=EXPLORED.get(), mutant=digest(mutant) if mutant else None,
              definedness=DEFINEDNESS.get())


def check_model_property(entry, module, invariant, cwd, root, *, witness=False):
    return finish_phases(property_phases(entry, module, invariant, cwd, root, witness=witness))


def model_test_names(report):
    require(type(report) is dict and report.get("stage") == "testing"
            and all(report.get(key) == [] for key in ("errors", "failed", "ignored")),
            "invalid Quint test report")
    names = report.get("passed")
    require(type(names) is list and names and all(type(name) is str and name for name in names),
            "expected at least one passing Quint test")
    return sorted(names)


def model_freshness(entry, root):
    spec = entry["spec"]
    for ext in entry.get("extracted", []):
        run([root / "bin/raven-ir", "check-quint", ext["kernel"], ext["file"]], cwd=root)
        effective("quint", spec=spec, kernel=ext["kernel"], extracted=ext["file"])
    if entry.get("tests"):
        yield Needs()
        with quint_workspace(root, need_veil=False) as (quint, _, env, temporary):
            for index, module in enumerate(entry["tests"]):
                report = temporary / f"tests-{index}.json"
                run([quint, "test", spec, "--main", module, "--backend", "rust", "--out", report],
                    root, env, timeout=MODEL_TIMEOUT)
                if CURRENT.get() is not None:
                    effective("quint", spec=spec, main=module, tests=model_test_names(read_json(report)))


def model_property_work(entry, root, invariant, *, witness=False, mutant=None, scheduled=True):
    spec = entry["spec"]
    main = entry.get("main", Path(spec).stem)
    source_mutant = mutant is not None and "main" not in mutant
    with private_tree(root, writable=source_mutant) as private:
        if mutant is not None and "main" in mutant:
            main = mutant["main"]
        if source_mutant:
            if "kernel" in mutant:
                ext = next(item for item in entry.get("extracted", []) if item["kernel"] == mutant["kernel"])
                change(private, sorted((private / ext["kernel"]).glob("*.odin")), mutant)
                run([root / "bin/raven-ir", "extract-quint", ext["kernel"], "-o", ext["file"]], cwd=private)
            else:
                change(private, [private / spec], mutant)
            yield Needs()
        if scheduled:
            yield from property_phases(entry, main, invariant, private, root, witness=witness,
                                       mutant=mutant, scheduled=True)
        else:
            check_model_property(entry, main, invariant, private, root, witness=witness)


def verify_model(entry, root=ROOT):
    complete_phases(model_freshness(entry, root))
    complete_phases(model_property_work(entry, root, entry["invariant"], scheduled=False))
    for witness in entry.get("witnesses", []):
        complete_phases(model_property_work(entry, root, witness, witness=True, scheduled=False))
    for mutant in entry.get("mutants", []):
        complete_phases(model_property_work(entry, root, mutant["breaks"], witness=True,
                                            mutant=mutant, scheduled=False))
    for hold in entry.get("holds", []):
        complete_phases(model_property_work(entry, root, hold["property"], mutant=hold, scheduled=False))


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
    require(combined is not None, "no replay coverage reports")
    missing = sorted(name for name, hit in combined.items() if not hit)
    require(not missing, f"missing replay coverage: {', '.join(missing)}")
    return sorted(combined)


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


def run_replay_shards(adapter, binary, traces, cwd, env, directory, jobs, *, count, coverage=None):
    # Standalone exercises use the same admission and judgement as suite groups.
    session = ACTIVE_RUN.get() or CheckRun(jobs)
    stop = Event() if coverage is None and len(traces) > 1 else None
    shards = []
    for index, part in enumerate(replay_partitions(traces, count)):
        def work(part=part):
            return replay_shard(adapter, binary, part, cwd, env, directory, coverage=coverage, stop=stop)

        after = (shards[0],) if stop is not None and shards else ()
        shards.append(session.submit((index,), ("standalone", "replay", adapter, str(index)), work,
                                     after=after, stop=stop))
    session.wait()
    results = []
    for shard in shards:
        if shard.error is not None:
            raise shard.error
        if shard.state == "passed":
            log = shard.value.log
            write_block(log)
            results.append(shard.value)
    return replay_results(results, coverage, binary)


def replay_partitions(traces, count):
    require(traces and len(traces) == len(set(traces)), "expected distinct replay traces")
    require(type(count) is int and 1 <= count <= 64, "invalid replay shard count")
    count = min(count, len(traces))
    parts = [traces[index::count] for index in range(count)]
    require(Counter(path for part in parts for path in part) == Counter(traces),
            "replay shards must contain each trace exactly once")
    return parts


def shard_count(entry):
    return min(entry.get("shards", 6), entry["traces"] + len(entry.get("fixed", [])))


def trace_digest(traces):
    return digest(sorted(digest(read_json(trace)["states"]) for trace in traces))


def replay_shard(adapter, binary, traces, cwd, env, directory, *, coverage=None, stop=None):
    argv = [binary, *traces]
    blocks = []
    with tempfile.TemporaryDirectory(dir=directory, prefix="shard-") as tmp:
        shard_env = dict(env, TMPDIR=tmp + os.sep, TMP=tmp, TEMP=tmp)
        shard_env["KINKO_REPLAY_COVERAGE"] = coverage or "0"
        token = REPLAY_STOP.set(stop)
        try:
            status, output = run(argv, cwd=cwd, env=shard_env, expect="result", log=blocks.append)
        finally:
            REPLAY_STOP.reset(token)
    divergence = r"^\[violation\](?:\s|$)"
    if adapter in REPLAY_MISMATCH:
        divergence += "|" + REPLAY_MISMATCH[adapter]
    rejected = coverage is None and status == 1 and bool(re.search(divergence, output, re.MULTILINE))
    session = ACTIVE_RUN.get()
    cancelled = session is not None and session.cancelled_output.get()
    if rejected and stop is not None:
        session.stop_replay(stop)
    if cancelled:
        blocks.append("Shard stopped after another shard observed divergence\n")
    return ReplayShard(argv, status, output, "".join(blocks), rejected, cancelled)


def replay_results(results, coverage, binary):
    if coverage is not None:
        for result in results:
            require(result.status == 0, f"replay failed with exit {result.status}: "
                    f"{shlex.join(map(os.fspath, result.argv))}")
        if coverage == "report":
            try:
                return joined_replay_coverage(result.output for result in results)
            except (CheckError, ValueError) as exc:
                commands = "\n    ".join(shlex.join(map(os.fspath, result.argv)) for result in results)
                raise CheckError(f"{exc}; replay shard commands:\n    {commands}") from exc
        return []
    for result in results:
        require(result.rejected or result.cancelled or result.status == 0,
                f"expected replay divergence, got exit {result.status}: {shlex.join(map(os.fspath, result.argv))}")
    require(any(result.rejected for result in results),
            f"expected replay divergence, got exit 0 in every shard: {binary}")
    write_block("[violation] replay observed a mutant divergence\n")
    return None


def prepare_replay(entry, root, directory):
    spec, adapter = entry["spec"], entry["adapter"]
    codegen = (Path(adapter) / "raven.model.json").as_posix()
    if (root / codegen).is_file():
        run([root / "bin/raven-quint", "check-codegen", codegen], cwd=root)
    else:
        codegen = None
    yield Needs()
    with quint_workspace(root, need_veil=False) as (quint, _, env, _temporary):
        run([quint, "run", spec, "--main", entry.get("main", Path(spec).stem),
             "--step", entry.get("step", "step"), "--invariant", entry["invariant"],
             "--backend", "rust", "--max-samples", str(entry.get("samples", entry["traces"])),
             "--n-traces", str(entry["traces"]), "--max-steps", str(entry["steps"]),
             "--seed", str(entry.get("seed", 42)), "--out-itf", directory / "trace-{seq}.itf.json"],
            cwd=root, env=env, timeout=MODEL_TIMEOUT)
    traces = sorted(directory.glob("*.itf.json"))
    require(len(traces) == entry["traces"], f"expected {entry['traces']} traces, got {len(traces)}")
    for trace in traces:
        shorten_trace(trace)
    traces = [*(root / path for path in entry.get("fixed", [])), *traces]
    return traces, codegen, trace_digest(traces)


def verify_replay(entry, env, root=ROOT, *, binary):
    # Direct verification used by callers outside a registered check run.
    with tempfile.TemporaryDirectory(dir=root / ".raven", prefix="check-replay-") as tmp:
        directory = Path(tmp)
        traces, _, _ = finish_phases(prepare_replay(entry, root, directory))
        env = {key: value for key, value in env.items() if key != "KINKO_REPLAY_COVERAGE"}
        sharded = entry.get("coverage") == "sharded"
        count = shard_count(entry)
        coverage = "report" if sharded else "1"
        run_replay_shards(entry["adapter"], binary, traces, root, env, directory, 1,
                          count=count if sharded else 1, coverage=coverage)
        for mutant in entry.get("mutants", []):
            with private_tree(root) as private:
                change(private, [private / mutant["file"]], mutant)
                private_env = dict(env, ODIN_BUILD_ROOT=str(private / ".private-builds/odin"))
                program = build_program({"package": entry["adapter"]}, private, env=private_env)
                run_replay_shards(entry["adapter"], program, traces, private, env, directory, 1, count=count)


def check_odin(path, programs):
    if path in SPACE_INDENTED_REPLAYS:
        # Only Raven's generated files need indentation normalization.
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
            vet_odin(path, programs, cwd=work, extra_flags=("-vet-packages:main",))
        return
    vet_odin(path, programs)


def vet_odin(path, programs, *, cwd=ROOT, extra_flags=()):
    flags = [*VET, *extra_flags]
    if path not in programs:
        flags.append("-no-entry-point")
    if path.endswith(".odin"):
        flags.append("-file")
    failures = []
    for target in TARGETS:
        try:
            run(["odin", "check", path, *flags, f"-target:{target}"], cwd=cwd)
            effective("check", package=path, target=target, flags=flags)
        except CheckError as exc:
            failures.append(str(exc))
    require(not failures, "\n    ".join(failures))


def build_identity(entry, root, release, env):
    output = version_env(root, release, env)["ODIN_BUILD_ROOT"]
    if "build" in entry:
        return entry["name"], release, output
    return (root / entry["package"]).resolve(), tuple(program_flags(entry, root, release)), output


def script_work(argv, shard, env, needs):
    token = DECLARED_NEEDS.set(needs)
    try:
        output = run(argv, ROOT, env, capture=True)
    finally:
        DECLARED_NEEDS.reset(token)
    records = []
    for line in (output or "").splitlines():
        if line.startswith("[effective]"):
            require(line.startswith("[effective] "), "invalid [effective] record")
            record = json.loads(line.removeprefix("[effective] "))
            require(type(record) is dict, "expected an [effective] JSON object")
            stable_json(record)
            records.append(record)
    effective("scripts", argv=argv, shard=shard, records=records)


def schedule_replay(session, submit, entry, binary, helpers, env_for, workspace, order, identifier):
    adapter = entry["adapter"]
    label = (identifier, "replay", adapter)
    shared = ExitStack()
    trace_dir = workspace / ("replay-" + "-".join(map(str, order)))

    def finish_entry(_members):
        shared.close()

    entry_group = session.group((*label, "cleanup"), finish_entry)
    entry_group.order = (*order, 999)

    def prepare():
        directory = Path(shared.enter_context(tempfile.TemporaryDirectory(dir=workspace, prefix=trace_dir.name)))
        data = yield from prepare_replay(entry, ROOT, directory)
        return directory, data

    traces_job = submit((*order, 0), (*label, "prepare"), prepare, group=entry_group)
    count = shard_count(entry)
    sharded = entry.get("coverage") == "sharded"

    def add_variant(index, mutant=None):
        owned = ExitStack()
        stop = Event() if mutant else None
        variant = "normal" if mutant is None else f"mutant {index}"
        coverage = None if mutant else ("report" if sharded else "1")

        def finish(members):
            try:
                failures = [member for member in members if member.state in ("skipped", "failed")]
                if failures:
                    return None
                results = [member.value for member in shards if member.state == "passed"]
                _, (_, codegen, offered) = traces_job.result()
                program, _ = variant_binary.result() if mutant else (binary.result(), ROOT)
                categories = replay_results(results, coverage, program)
                if mutant:
                    return dict(kind="replay", adapter=adapter, mutant=digest(mutant),
                                trace_digest=offered, rejected=True)
                return dict(kind="replay", adapter=adapter, codegen_checked=codegen,
                            samples=entry.get("samples", entry["traces"]), steps=entry["steps"],
                            seed=entry.get("seed", 42), traces=entry["traces"],
                            fixed=len(entry.get("fixed", [])), trace_digest=offered, coverage=categories)
            finally:
                owned.close()

        group = session.group((*label, variant, "result"), finish, entry_group)
        group.order = (*order, index, 999)
        variant_binary = binary
        if mutant is not None:
            def build():
                private = owned.enter_context(private_tree(ROOT))
                change(private, [private / mutant["file"]], mutant)
                env = dict(env_for(helpers), ODIN_BUILD_ROOT=str(private / ".private-builds/odin"))
                return build_program({"package": adapter}, private, env=env), private

            variant_binary = submit((*order, index, 0), (*label, variant, "build"), build,
                                    after=(traces_job, binary, *helpers.values()), group=group)

        def shard(number):
            directory, (traces, _, _) = traces_job.result()
            parts = replay_partitions(traces, count if sharded or mutant else 1)
            path, cwd = variant_binary.result() if mutant else (binary.result(), ROOT)
            env = env_for(helpers)
            env.pop("KINKO_REPLAY_COVERAGE", None)
            result = replay_shard(adapter, path, parts[number], cwd, env, directory, coverage=coverage, stop=stop)
            write_block(result.log)
            return result

        shards = []
        dependencies = (traces_job, variant_binary, *helpers.values())
        for number in range(count if sharded or mutant else 1):
            after = (*dependencies, shards[0]) if mutant and shards else dependencies
            shards.append(submit((*order, index, number + 1), (*label, variant, f"shard {number + 1}"),
                                 shard, number, after=after, group=group, stop=stop))

    add_variant(1)
    for index, mutant in enumerate(entry.get("mutants", []), 2):
        add_variant(index, mutant)


def schedule_checks(session, checked, programs, kinds, release, check_all, env, workspace):
    def submit(order, label, function, *args, **registration):
        def work():
            blocks = []
            token = COMMAND_LOG.set(blocks)
            try:
                result = function(*args)
                if isinstance(result, GeneratorType):
                    return (yield from result)
                return result
            finally:
                COMMAND_LOG.reset(token)
                if blocks:
                    emit_block(f"[{' '.join(label)}]\n" + "".join(blocks))
        return session.submit(order, label, work, **registration)

    binaries = {}
    reused = {}
    build_env = dict(env, ODIN_BUILD_ROOT=str(workspace))

    def normal_binary(order, identifier, entry, label):
        key = build_identity(entry, ROOT, release, build_env)
        record = (dict(name=entry["name"], build=entry["build"], release=release) if "build" in entry else
                  dict(package=entry["package"], flags=list(key[1])))
        if key not in binaries:
            def build():
                result = build_program(entry, ROOT, release, build_env)
                effective("programs", **record)
                return result

            binaries[key] = submit(order, (identifier, "programs", label), build,
                                   needs=program_needs(entry, release))
            return binaries[key]

        original = binaries[key]
        alias = (identifier, label, key)
        if alias not in reused:
            def reuse():
                with session.condition:
                    session.reused += 1
                template = original.commands[0]["argv"] if original.commands else [label]
                write_block(f"Reused {shlex.join(template)}\n")
                effective("programs", **record)
                return original.result()

            reused[alias] = submit(order, (identifier, "programs", label), reuse, after=(original,))
        return reused[alias]

    def env_for(helpers, fallback=None):
        job_env = dict(build_env, **{f"KINKO_TEST_{name.upper()}": str(job.result())
                                      for name, job in helpers.items()})
        if fallback is not None:
            job_env["KINKO_CHECK_PROGRAM_ROOT"] = str(fallback)
        return job_env

    def imports():
        paths = [path for data in checked.values() for path in data.get("check", [])]
        verify_imports(paths, check_all=check_all)
        effective("imports", packages=sorted(set(paths)))

    if "imports" in kinds:
        submit((0,), ("repository", "imports", "imports"), imports)
    program_paths = {entry["package"] for _, entry in programs.values() if "package" in entry}
    selected_programs = any(kind in kinds for kind in ("programs", "tests", "scripts"))
    requested = set(kinds)

    gate_listings = {}
    covered_scripts = []

    def add_script(identifier, root_order, entry, helpers):
        config = script_object(entry)
        argv = config["argv"]
        label = (identifier, "scripts", shlex.join(argv))
        after = tuple(helpers.values())
        needs = registration_needs(config)
        fallback = workspace / ("script-" + "-".join(map(str, root_order)))
        if config.get("covered_by") in checked:
            covered_scripts.append((root_order, label, argv, config["covered_by"]))
            return
        if not config.get("shards"):
            submit(root_order, label, lambda: script_work(argv, None, env_for(helpers, fallback), needs),
                   needs=needs, after=after)
            return

        def list_work():
            token = DECLARED_NEEDS.set(needs)
            try:
                listing = run([*argv, "--list-shards"], ROOT, env_for(helpers, fallback), capture=True)
            finally:
                DECLARED_NEEDS.reset(token)
            shards = validate_shards(listing)
            for number, shard in enumerate(shards, 1):
                shard_needs = registration_needs(shard, machine=False)
                command = [*argv, *shard["args"]]
                shard_root = fallback / str(number)
                submit((*root_order, number), (*label, shard["id"]), script_work,
                       command, shard["id"], env_for(helpers, shard_root), shard_needs,
                       needs=shard_needs, after=(listing_job,))
            return {shard["id"]: shard["args"] for shard in shards}

        listing_job = submit(root_order, (*label, "list"), list_work, needs=needs, after=after)
        if is_differential_gate(config):
            require(identifier not in gate_listings, f"{identifier} lists multiple differential gates")
            gate_listings[identifier] = listing_job

    for package_number, (identifier, data) in enumerate(checked.items(), 1):
        adapters = {entry["adapter"] for entry in data.get("replay", [])} if "replay" in requested else set()
        names = [entry["name"] for entry in data.get("programs", [])
                 if selected_programs or entry.get("package") in adapters]
        if selected_programs or adapters:
            names += data.get("uses", [])
        helpers = {}
        for number, name in enumerate(dict.fromkeys(names)):
            entry = programs[name][1]
            validate_program(entry, ROOT)
            helpers[name] = normal_binary((package_number, 0, number), identifier, entry, name)
        for kind_number, kind in enumerate(KINDS, 1):
            if kind not in requested or kind in ("programs", "imports"):
                continue
            for number, entry in enumerate(data.get(kind, [])):
                order = (package_number, kind_number, number)
                if kind == "check":
                    submit(order, (identifier, kind, entry), check_odin, entry, program_paths)
                elif kind == "tests":
                    for index, sanitizer in enumerate(test_variants(entry, release)):
                        test_root = workspace / ("test-" + "-".join(map(str, (*order, index))))
                        def test(item, sanitizer, test_root, helpers):
                            return test_variant(item, release,
                                                dict(env_for(helpers), ODIN_BUILD_ROOT=str(test_root)), sanitizer)

                        label = (identifier, kind, entry["package"], sanitizer or "normal")
                        needs = Needs(heavy=release)
                        submit((*order, index), label, test, entry, sanitizer, test_root, helpers,
                               needs=needs, after=tuple(helpers.values()))
                elif kind == "lean":
                    label = (identifier, kind, entry["proof"])
                    submit(order, label, lean_work, entry, ROOT)
                    for index, mutant in enumerate(entry.get("mutants", []), 1):
                        submit((*order, index), (*label, f"mutant {index} {mutant['theorem']}"),
                               lean_work, entry, ROOT, mutant)
                elif kind == "quint":
                    label = (identifier, kind, entry["spec"])
                    if entry.get("tests") or entry.get("extracted"):
                        submit((*order, 0), (*label, "freshness and tests"), model_freshness, entry, ROOT)
                    def property_work(model, invariant, witness, mutant):
                        return model_property_work(model, ROOT, invariant, witness=witness, mutant=mutant)

                    properties = [(entry["invariant"], False, None)]
                    properties += [(witness, True, None) for witness in entry.get("witnesses", [])]
                    properties += [(mutant["breaks"], True, mutant) for mutant in entry.get("mutants", [])]
                    properties += [(hold["property"], False, hold) for hold in entry.get("holds", [])]
                    for index, (invariant, witness, mutant) in enumerate(properties, 1):
                        submit((*order, index), (*label, f"{index} {invariant}"),
                               property_work, entry, invariant, witness, mutant)
                elif kind == "replay":
                    adapter = entry["adapter"]
                    binary = next((job for name, job in helpers.items()
                                   if programs[name][1].get("package") == adapter), None)
                    if binary is None:
                        binary = normal_binary((*order, 0), identifier, {"package": adapter}, adapter)
                    schedule_replay(session, submit, entry, binary, helpers, env_for, workspace, (*order, 1), identifier)
                elif kind == "scripts":
                    add_script(identifier, order, entry, helpers)

    def verify_covered(argv, covering, listing):
        offered = listing.result()
        expected = covered_scenarios(argv, ROOT)
        missing = [name for name, args in expected.items() if offered.get(name) != args]
        require(not missing, f"{covering} differential gate is missing scenario shards: {', '.join(missing)}")
        effective("scripts", argv=argv, covered_by=covering)

    for order, label, argv, covering in covered_scripts:
        require(covering in gate_listings, f"{covering} has no scheduled differential gate")
        listing = gate_listings[covering]
        submit(order, label, verify_covered, argv, covering, listing, after=(listing,))


def report_normalizer(root, workspace):
    replacements = []
    for base, replacement in ((workspace, "{build}"), (root.resolve(), ""),
                              ((root / ".raven").resolve(), "{tmp}"),
                              (Path(tempfile.gettempdir()).resolve(), "{tmp}"),
                              (Path("/private/tmp"), "{tmp}"), (Path("/tmp"), "{tmp}"),
                              (Path.home(), "{tool}"), (Path("/opt/homebrew"), "{tool}")):
        pattern = re.escape(str(base)) + r"(?=/|$)" + ("/?" if not replacement else "")
        replacements.append((re.compile(pattern), replacement))

    def normalize(value):
        if isinstance(value, str):
            for pattern, replacement in replacements:
                value = pattern.sub(replacement, value)
            if value.startswith("/"):
                return "{tool}/" + Path(value).name
            return value
        if isinstance(value, list):
            return [normalize(item) for item in value]
        if isinstance(value, tuple):
            return tuple(normalize(item) for item in value)
        if isinstance(value, dict):
            return {key: normalize(item) for key, item in value.items()}
        return value

    return normalize


def describe_run(session, outcomes, elapsed, workspace):
    packages, kinds = defaultdict(Counter), defaultdict(Counter)
    resources = Counter()
    longest = []
    commands = []
    job_results = []
    records = []
    failures = []
    chains = {}

    def active_seconds(job):
        return sum(phase["held"] for phase in job.phases)

    def chain(job):
        if job not in chains:
            preceding = [chain(dep) for dep in job.after]
            duration, path = max(preceding, default=(0, []), key=lambda pair: pair[0])
            chains[job] = duration + active_seconds(job), [*path, str(job)]
        return chains[job]

    for item in outcomes:
        result = {"label": str(item), "state": item.state}
        if getattr(item, "started", 0):
            result.update(first=item.started - session.started, last=item.ended - session.started, phases=item.phases)
        if item.error is not None:
            result["error"] = str(item.error)
        job_results.append(result)
        if item.error is not None:
            details = "\n".join("    $ " + shlex.join(command["argv"]) for command in getattr(item, "commands", []))
            failures.append(f"{item}: {item.error}" + ("\n" + details if details else ""))
        if not hasattr(item, "commands"):
            if isinstance(item.value, dict):
                records.append(item.value)
            continue
        records.extend(item.effective)
        package, kind, *_ = item.label
        total = sum(command["run"] for command in item.commands)
        lock = sum(command["lock"] for command in item.commands) + item.lock
        values = Counter(run=total, dependency=item.dependency, lock=lock,
                         admission=sum(item.admission.values()), commands=len(item.commands),
                         cpu=sum(command["cpu"] for command in item.commands))
        packages[package].update(values)
        kinds[kind].update(values)
        resources.update(item.admission)
        if item.started:
            first = item.started - session.started
            last = item.ended - session.started
            packages[package]["first"] = min(first, packages[package].get("first", first))
            packages[package]["last"] = max(packages[package]["last"], last)
            longest.append((active_seconds(item), str(item)))
        for index, command in enumerate(item.commands):
            commands.append(dict(command, job=str(item), start=command["start"] - session.started,
                                 end=command["end"] - session.started,
                                 dependency=item.dependency if index == 0 else 0))
        chain(item)

    cancelled = sum(item.state == "cancelled before start" for item in session.items)
    utilization = 100 * session.slot_seconds / (elapsed * session.jobs) if elapsed else 0
    resource_times = {name: dict(held=session.held[name], wait=resources[name])
                      for name in sorted(session.held.keys() | resources.keys())}
    critical = max(chains.values(), key=lambda pair: pair[0], default=(0, []))
    top = sorted(longest, reverse=True)[:10]
    for axis, rows in (("package", packages), ("kind", kinds), ("resource", resource_times)):
        write_block(f"Elapsed by {axis}:\n" + "".join(
            "  " + name + ": " + ", ".join(f"{key} {value:.2f}s" if key != "commands" else f"{value} commands"
                                           for key, value in row.items()) + "\n"
            for name, row in sorted(rows.items())))
    cpu = sum(row["cpu"] for row in kinds.values())
    cpu_share = cpu / session.slot_seconds if session.slot_seconds else 0
    write_block(f"Slots {utilization:.1f}%, CPU {cpu:.2f}s ({cpu_share:.1%} of slot time), reused {session.reused}, nested builds {session.nested}, "
                f"shards cancelled before start {cancelled}\nLongest jobs:\n" +
                "".join(f"  {duration:.2f}s {label}\n" for duration, label in top) +
                f"Longest dependency chain: {critical[0]:.2f}s {' -> '.join(critical[1])}\n"
                f"Total elapsed: {elapsed:.2f}s\n")
    if failures:
        print("Failed or skipped checks:\n" + "\n".join(f"  {failure}" for failure in failures), file=sys.stderr)
    normalize = report_normalizer(ROOT, workspace)
    return dict(commands=normalize(commands), outcomes=normalize(job_results),
                effective=sorted(normalize(records), key=stable_json),
                packages=packages, kinds=kinds, resources=resource_times, utilization=utilization,
                cpu=cpu, cpu_share=cpu_share, slot_seconds=session.slot_seconds,
                reused=session.reused, nested_builds=session.nested, cancelled_before_start=cancelled,
                longest=normalize(top), critical_path=normalize(critical), failures=normalize(failures))


def run_checks(checked, programs, kinds, release, *, check_all=False, jobs=None):
    jobs = worker_count(os.environ.get("KINKO_CHECK_JOBS")) if jobs is None else jobs
    report = report_path(os.environ.get("KINKO_CHECK_REPORT"), ROOT)
    start_tree = tree_digest(ROOT) if report else None
    load = os.getloadavg()
    heavy_limit = int(os.environ.get("KINKO_CHECK_HEAVY_LIMIT", "2"))
    require(heavy_limit in (1, 2), "KINKO_CHECK_HEAVY_LIMIT must be 1 or 2")
    session = CheckRun(jobs, heavy_limit=heavy_limit)
    write_block(f"Package checks with {jobs} worker(s)\n")
    if not (ROOT / ".raven").is_dir():
        run([ROOT / "bin/raven", "builds", "prepare"])
    build_root = _root().resolve()
    build_root.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=build_root, prefix="package-checks-") as tmp:
        workspace = Path(tmp)
        env = os.environ.copy()
        env.pop("KINKO_CHECK_REPORT", None)
        schedule_checks(session, checked, programs, kinds, release, check_all, env, workspace)
        outcomes = session.wait()
        elapsed = monotonic() - session.started
        status = 130 if session.stopped else int(any(item.error is not None for item in outcomes))
        details = describe_run(session, outcomes, elapsed, workspace)
        if report:
            end_tree = tree_digest(ROOT)
            append_report(report, dict(schema=1, jobs=jobs, platform=f"{platform.system()}-{platform.machine()}",
                                       tree=start_tree, tree_changed=start_tree != end_tree,
                                       load={"start": load, "end": os.getloadavg()}, elapsed=elapsed,
                                       exit=status, heavy_limit=heavy_limit, **details))
    return status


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
    compare = sub.add_parser("compare")
    compare.add_argument("left")
    compare.add_argument("right")
    work = sub.add_parser("work", help="compare the work in two check reports")
    work.add_argument("left")
    work.add_argument("right")
    sub.add_parser("veil-path", help="print the physical Quint cache path for CI")
    sub.add_parser("prepare-veil", help="install the pinned Quint/Veil dependencies")
    program = sub.add_parser("program")
    program.add_argument("name")
    program.add_argument("--release", action="store_true")
    args = parser.parse_args()
    try:
        if args.action == "compare":
            return compare_reports(args.left, args.right)
        if args.action == "work":
            return work_reports(args.left, args.right)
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
                if os.environ.get("KINKO_CHECK_PROGRAM_ROOT"):
                    print(f"[nested build] {args.name}", file=sys.stderr)
                session = CheckRun(1)
                job = session.submit((0,), ("repository", "programs", args.name),
                                     lambda: build_program(entry, release=args.release, env=env),
                                     needs=program_needs(entry, args.release))
                session.wait()
                if session.stopped:
                    return 130
                binary = job.result()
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
