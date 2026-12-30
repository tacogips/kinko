"""Check Odin source, active workflows, provider neutrality, and machine-specific data."""

import hashlib
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import sys
import tomllib

import documentation

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from odin_paths import _root as odin_build_root
from package_checks import odin_imports, strip_comments

ROOT = Path(__file__).resolve().parents[1]
EXCLUDED = {".git", ".raven", ".riela", "tmp", "vendor"}
STREAM_CALL = re.compile(r'\b(?:os\s*\.\s*to_(?:stream|reader|writer)|fmt\s*\.\s*(?:e|f)?print\w*)\b')
SDK = re.compile(r"(?:bitwarden/sdk-go|(?:bitwarden|bws)[_-]?sdk|sdk[_-]?(?:bitwarden|bws))", re.I)
VENDOR_WORDS = re.compile(r"bws|bitwarden|organization|project_id|iroh", re.I)
IROH_WORD = re.compile(r"iroh", re.I)
STRING = re.compile(r'"(?:\\.|[^"\\])*"|\x60[^\x60]*\x60|\x27(?:\\.|[^\x27\\])*\x27')
USER_PATH = re.compile(
    rb"(?<![\w/])(?:/(?:home|Users)/|[A-Za-z]:/Users/)([\w.~-]+)", re.I
)
VOLUME_PATH = re.compile(rb"(?<![\w/])/" rb"Volumes/[\w.-]", re.I)
TEMP_PATH = re.compile(
    rb"/(?:private/)?var/folders/[\w-]{2}/[\w-]{20,}/|"
    rb"(?<![\w/])/(?:private/|var/)?tmp/[\w.-]+\.[A-Za-z0-9]{6,}(?=[/\s'\"`]|$)"
)
PLACEHOLDER_USERS = {b"user", b"username", b"example", b"me", b"shared", b"public"}
ACTIVE_WORKFLOWS = {
    "README.md", "AGENTS.md", "CLAUDE.md", "mise.toml", "scripts/dev-e2e.sh",
    "design-docs/specs/command.md", "design-docs/specs/architecture.md",
    "design-docs/specs/notes.md", "design-docs/specs/design-bws-sync.md",
    "impl-plans/README.md", "packaging/homebrew/README.md",
}
ACTIVE_GUIDES = (".agents/skills/", ".agents/agents/", ".codex/skills/")
GO_WORKFLOW = re.compile(r"\bgo[ \t]+(?:build|test|run|install|vet)\b|\bcmd/kinko\b|^\s*```go\s*$", re.I)

MODEL_COMMAND = re.compile(r"\braven-quint[ \t]+verify\b|--backend[ =](?:tlc|apalache)\b", re.I)
MIGRATION_SPECS = "design-docs/specs/design-odin-*.md"
DELIVERY_SPEC = "design-docs/specs/design-odin-cli-delivery.md"
PLATFORM_NAME = re.compile(r"(?:^|/|_)windows(?:_[a-z0-9]+)?\.odin$", re.I)
PLATFORM_CODE = re.compile(
    r'\.Windows\b|\bcore:sys/windows\b|^\s*#\+build\b[^\n]*\bwindows\b', re.M
)
RUST_ROOT = "helper/kinko-iroh/"
CARGO_FILES = {"Cargo.toml", "Cargo.lock"}


def source_files(root):
    for directory, subdirs, files in os.walk(root, followlinks=False):
        subdirs[:] = sorted(name for name in subdirs if name not in EXCLUDED)
        for name in sorted(files):
            path = Path(directory) / name
            if path.suffix == ".go" or name in {"go.mod", "go.sum"}:
                yield path, None
            elif path.suffix in {".odin", ".rs"} or name in CARGO_FILES:
                yield path, path.read_text(encoding="utf-8")


def platform_findings(name, source):
    if not name.startswith(("src/", "replay/", "tests/")) or not name.endswith(".odin"):
        return
    if (PLATFORM_NAME.search(name) or PLATFORM_CODE.search(strip_comments(source))
            or any(foreign and re.fullmatch(r"system:.*\.lib", path, re.I)
                   for _, path, foreign in odin_imports(source))):
        yield f"{name}: Windows application code is not supported"


def rust_source_findings(name, source):
    path = Path(name)
    if path.suffix != ".rs" and path.name not in CARGO_FILES:
        return
    if not name.startswith(RUST_ROOT):
        yield f"{name}: Rust and Cargo files belong below {RUST_ROOT}"
    if path.suffix == ".rs" and len(source.splitlines()) > 1000:
        yield f"{name}: Rust source exceeds 1000 lines"


def toml_strings(value):
    if isinstance(value, dict):
        for key, child in value.items():
            yield key
            yield from toml_strings(child)
    elif isinstance(value, list):
        for child in value:
            yield from toml_strings(child)
    elif isinstance(value, str):
        yield value


def cargo_findings(name, source):
    if Path(name).name not in CARGO_FILES:
        return
    try:
        cargo = tomllib.loads(source)
    except tomllib.TOMLDecodeError:
        yield f"{name}: invalid Cargo TOML"
        return
    for value in toml_strings(cargo):
        if SDK.search(value) or "bitwarden" in value.lower() or value.lower() == "bws":
            yield f"{name}: unapproved Bitwarden SDK dependency"
            return


def rust_version_findings(mise, toolchain):
    if mise is None or toolchain is None:
        return
    try:
        tools = tomllib.loads(mise).get("tools", {})
        rust = tools.get("rust")
        expected = rust.get("version") if isinstance(rust, dict) else rust
        actual = tomllib.loads(toolchain).get("toolchain", {}).get("channel")
    except (AttributeError, tomllib.TOMLDecodeError):
        yield "cannot read the Rust version in mise.toml or rust-toolchain.toml"
        return
    if rust is None:
        return
    if not isinstance(expected, str) or actual != expected:
        yield "Rust versions in mise.toml and rust-toolchain.toml must match"


def stream_findings(source):
    code = strip_comments(source)
    for alias, path, foreign in odin_imports(source):
        if not foreign and path in {"core:os", "core:fmt"} and alias not in (None, path[5:]):
            yield f"alias for {path} hides stream calls"
    for match in STREAM_CALL.finditer(STRING.sub('""', code)):
        yield f"forbidden stream name {match[0]}"


def sync_findings(path, source):
    terms = IROH_WORD if path == "src/sync/model/json.odin" else VENDOR_WORDS
    if path in {"src/sync/selector.odin", "src/sync/run/collect.odin"}:
        source = re.sub(r"\bKINKO_BWS_ACCESS_TOKEN\b", "", source)
    for match in terms.finditer(source):
        yield f"provider-specific text {match[0]}"


def workflow_findings(path, source):
    active = path in ACTIVE_WORKFLOWS or (
        path.startswith(ACTIVE_GUIDES) and Path(path).suffix in {".md", ".yaml", ".yml"}
    )
    check_model = path != DELIVERY_SPEC and (active or Path(path).match(MIGRATION_SPECS))
    if not active and not check_model:
        return
    for number, line in enumerate(source.splitlines(), 1):
        if active and (match := GO_WORKFLOW.search(line)):
            yield f"line {number}: obsolete Go workflow reference {match[0]!r}"
        if check_model and (match := MODEL_COMMAND.search(line)):
            yield f"line {number}: obsolete model command {match[0]!r}"


def active_workflow_findings(root):
    paths = {root / name for name in ACTIVE_WORKFLOWS}
    for directory in ACTIVE_GUIDES:
        paths.update(path for path in (root / directory).rglob("*")
                     if path.suffix in {".md", ".yaml", ".yml"})
    paths.update(root.glob(MIGRATION_SPECS))
    for path in sorted(paths):
        if path.is_file():
            name = path.relative_to(root).as_posix()
            for problem in workflow_findings(name, path.read_text(encoding="utf-8")):
                yield f"{name}: {problem}"


def slap_findings(directory):
    if not directory.exists():
        return
    expected = {}
    lines = (directory / "UPSTREAM").read_text(encoding="utf-8").splitlines()
    if (len(lines) < 4 or lines[0] != "https://github.com/tacogips/slap"
            or not re.fullmatch(r"Revision: eda607e[0-9a-f]{33}", lines[1]) or lines[2]):
        yield "invalid slap upstream identity"
    for line in lines[3:]:
        entry = re.fullmatch(r"([0-9a-f]{64})  (.+)", line)
        if not entry or entry[2] in expected:
            yield f"invalid or repeated checksum: {line}"
            continue
        expected[entry[2]] = entry[1]
    if "LICENSE" not in expected:
        yield "slap/LICENSE is missing from UPSTREAM"
    actual = {path.relative_to(directory).as_posix(): path
              for path in directory.rglob("*") if path.is_file() or path.is_symlink()}
    actual.pop("UPSTREAM", None)
    for name in sorted(expected.keys() | actual.keys()):
        path = actual.get(name)
        if path is None:
            yield f"slap/{name}: file missing"
        elif name not in expected:
            yield f"slap/{name}: checksum missing"
        elif path.is_symlink() or hashlib.sha256(path.read_bytes()).hexdigest() != expected[name]:
            yield f"slap/{name}: checksum mismatch"


def machine_patterns(root):
    paths = {Path.home(), root, odin_build_root()}
    for variable in ("TMPDIR", "TMP", "TEMP", "RAVEN_BUILD_ROOT"):
        if value := os.environ.get(variable):
            paths.add(Path(value).expanduser())
    if (root / ".raven").is_symlink():
        paths.add((root / ".raven").resolve().parent)
    # Include configured spellings and resolved spellings, but keep portable roots usable.
    portable = {Path("/"), Path("/tmp"), Path("/private/tmp"), Path("/var/tmp")}
    paths = (paths | {path.resolve() for path in paths if path.is_absolute()}) - portable
    exact = {
        os.fsencode(path.as_posix()).lower(): rb"(?=$|[^\w.-])"
        for path in paths if path.is_absolute()
    }
    hostname = socket.gethostname().rstrip(".").lower()
    if hostname not in {"", "localhost", "localhost.localdomain"}:
        exact[os.fsencode(hostname)] = rb"(?=$|[^\w.-])"
    email = subprocess.run(
        ["git", "config", "--get", "user.email"], cwd=root, capture_output=True, check=False,
    ).stdout.strip().lower()
    if email:
        exact[email] = rb"(?=$|[^\w.+@-])"
    return {
        value: re.compile(rb"(?<![\w.+@-])" + re.escape(value) + boundary)
        for value, boundary in exact.items()
    }


def contains_machine_data(content, exact):
    # Handle native Windows paths and the doubled backslashes in JSON and source.
    if b"\\" in content:
        content = content.replace(b"\\\\", b"\\").replace(b"\\", b"/")
    lower = content.lower()
    if any(value in lower and pattern.search(lower) for value, pattern in exact.items()):
        return True
    if b"/home/" in lower or b"/users/" in lower:
        if any(match[1].lower() not in PLACEHOLDER_USERS for match in USER_PATH.finditer(content)):
            return True
    return bool(
        (b"/volumes/" in lower and VOLUME_PATH.search(content))
        or ((b"/tmp/" in content or b"/var/folders/" in content) and TEMP_PATH.search(content))
    )


def machine_data_findings(root):
    names = subprocess.check_output(
        ["git", "ls-files", "-z", "--deduplicate", "--cached", "--others", "--exclude-standard"],
        cwd=root,
    )
    exact = machine_patterns(root)
    for name in filter(None, names.split(b"\0")):
        path = root / os.fsdecode(name)
        if path.is_symlink():
            content = os.fsencode(os.readlink(path))
        elif path.is_file():
            content = path.read_bytes()
        else:
            # A deleted tracked entry or a submodule has no file contents here.
            continue
        if contains_machine_data(name, exact):
            yield "repository filename contains a machine-specific path or identity"
        elif contains_machine_data(content, exact):
            yield f"{os.fsdecode(name)!r}: contains a machine-specific path or identity"


def findings(root):
    for path, source in source_files(root):
        name = path.relative_to(root).as_posix()
        if source is None:
            yield f"{name}: Go source and module files are forbidden"
            continue
        if path.suffix != ".odin":
            yield from rust_source_findings(name, source)
            yield from cargo_findings(name, source)
            continue
        yield from platform_findings(name, source)
        if len(source.splitlines()) > 1000:
            yield f"{name}: Odin source exceeds 1000 lines"
        for _, path, _ in odin_imports(source):
            if SDK.search(path):
                yield f"{name}: unapproved Bitwarden SDK dependency"
        if name.startswith("src/"):
            for problem in stream_findings(source):
                yield f"{name}: {problem}"
        if name.startswith("src/sync/"):
            for problem in sync_findings(name, source):
                yield f"{name}: {problem}"
    mise, toolchain = root / "mise.toml", root / RUST_ROOT / "rust-toolchain.toml"
    yield from rust_version_findings(
        mise.read_text(encoding="utf-8") if mise.is_file() else None,
        toolchain.read_text(encoding="utf-8") if toolchain.is_file() else None,
    )
    yield from slap_findings(root / "slap")
    yield from active_workflow_findings(root)
    yield from documentation.findings(root)
    yield from machine_data_findings(root)


def self_test():
    cases = ROOT / "tests/policy_cases"
    yield from documentation.self_test(cases / "status")
    for group, function in (("stream", lambda n, s: stream_findings(s)), ("sync", sync_findings),
                            ("workflow", workflow_findings), ("platform", platform_findings),
                            ("rust", rust_source_findings), ("cargo", cargo_findings),
                            ("rust_version", lambda _, s: rust_version_findings(*json.loads(s)))):
        for path in sorted((cases / group).glob("*.txt")):
            lines = path.read_text(encoding="utf-8").splitlines(keepends=True)
            expected = path.name.startswith("bad_")
            actual = bool(list(function(lines[0].strip(), "".join(lines[1:]))))
            if actual != expected:
                yield f"{path}: self-test expected policy violation={expected}, got {actual}"
    machine_cases = {
        "POSIX home": (b"/" + b"Users/desktop-account/checkout", True),
        "Windows home": (b"C:\\" + rb"Users\desktop-account\checkout", True),
        "mounted disk": (b"/" + b"Volumes/Personal Drive/builds", True),
        "private scratch": (b"/tmp/" + b"kinko-review.Ab12cd", True),
        "placeholder home": (b"/home/user/checkout", False),
        "documented scratch": (b"/tmp/kinko-dev", False),
        "system volume": (b"/System/Volumes/Data", False),
    }
    for label, (content, expected) in machine_cases.items():
        if contains_machine_data(content, {}) != expected:
            yield f"{label}: self-test expected machine data violation={expected}"


if __name__ == "__main__":
    problems = [*findings(ROOT), *self_test()]
    for message in problems:
        print(message, file=sys.stderr)
    sys.exit(1 if problems else 0)
