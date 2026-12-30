"""Compare Go and Odin command scenarios against the same isolated vault path."""

from argparse import ArgumentParser
import base64
from collections import Counter
from contextlib import contextmanager
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from fnmatch import fnmatchcase
from glob import translate
import hashlib
from itertools import islice
import json
import os
from pathlib import Path
import re
import shutil
import socket
import stat
import struct
import subprocess
import sys
import tempfile
import zipfile

import oracle


PLATFORMS = {"darwin", "linux"}
COMMON_FIELDS = "name platforms keychain secrets files links env"
COMMAND_FIELDS = "args exit stdin env at masks save archives differs"
ROLE_PAIRS = {1: ("Go", "Go"), 2: ("Odin", "Odin"), 3: ("Go", "Odin"), 4: ("Odin", "Go")}
PLACEHOLDER = re.compile(r"\{([A-Za-z_][A-Za-z_0-9]*)\}")
IDENTIFIER = re.compile(r"[A-Za-z_][A-Za-z_0-9]*")
UTC_TIME = rb"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,9})?(?:Z|\+00:00)"
LOCAL_TIME = (rb"[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2} "
              rb"(?:[A-Za-z][A-Za-z0-9+_-]*|[+-][0-9]{2}(?:[0-9]{2})?)")
NUMBER = rb"-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?"
ABSENT = object()
VAULT_FILES = {
    "vault/.kinko-vault-marker", "vault/meta.v1.json", "vault/vault.v1.bin", "vault/config.v1.bin",
    "vault/.mutation.lock", "vault/.mutation.lock.takeover", "lock/session.token",
}
SPARSE_MEMBER = re.compile(r"folders/[^/]+/macos\.sparsebundle/(bands/[0-9a-f]+|token)")


class Invalid(ValueError):
    """A malformed fixture or a failed comparison."""


def require(condition, message):
    if not condition:
        raise Invalid(message)


def fields(value, allowed, required=""):
    require(isinstance(value, dict), "expected an object")
    unknown = set(value) - set(allowed.split())
    missing = set(required.split()) - set(value)
    require(not unknown, f"unknown fields: {', '.join(sorted(unknown))}")
    require(not missing, f"missing fields: {', '.join(sorted(missing))}")


def check_type(value, kind, label):
    require(type(value) is kind, f"{label} must be {kind.__name__}")


def strings(value, label):
    check_type(value, list, label)
    for item in value:
        check_type(item, str, label)


def mapping(value, label):
    check_type(value, dict, label)
    return value


def string_map(value, label):
    for item in mapping(value, label).values():
        check_type(item, str, label)


def validate_env(value):
    string_map(value, "env")
    for name in value:
        upper = name.upper()
        require(upper not in oracle.RESERVED and not upper.startswith(("DYLD_", "LD_")),
                f"reserved environment variable: {name}")


def regex_group(source):
    check_type(source, str, "regex")
    pattern = re.compile(source.encode())
    require(pattern.groups == 1, "regex must have exactly one capture group")
    return pattern


def validate_masks(masks):
    check_type(masks, list, "masks")
    for mask in masks:
        if isinstance(mask, str):
            require(mask in ("time", "local-time"), "unknown mask")
        else:
            fields(mask, "find as", "find as")
            regex_group(mask["find"])
            require(mask["as"] in ("time", "base64", "hex", "number"), "unknown capture mask")


def validate_common(case, *, generated=False):
    check_type(case["name"], str, "name")
    require(bool(case["name"].strip()), "empty name")
    strings(case.get("platforms", sorted(PLATFORMS)), "platforms")
    require(bool(case.get("platforms", PLATFORMS)) and
            set(case.get("platforms", PLATFORMS)) <= PLATFORMS, "invalid platforms")
    check_type(case.get("keychain", False), bool, "keychain")
    strings(case.get("secrets", []), "secrets")
    require(all(case.get("secrets", [])), "secrets must not contain an empty string")
    mapping(case.get("files", {}), "files")
    if not generated:
        string_map(case.get("files", {}), "files")
    string_map(case.get("links", {}), "links")
    validate_env(case.get("env", {}))


def validate_step(step, *, roles=True):
    require(isinstance(step, dict), "step must be an object")
    if "write" in step:
        fields(step, "write", "write")
        string_map(step["write"], "write")
    elif "remove" in step:
        fields(step, "remove", "remove")
        strings(step["remove"], "remove")
    elif "machine_id" in step:
        fields(step, "machine_id at", "machine_id")
        check_type(step["machine_id"], str, "machine_id")
    else:
        allowed, required = COMMAND_FIELDS, "args exit"
        if roles:
            allowed += " by"
            required += " by"
        fields(step, allowed, required)
        if roles:
            require(step["by"] in ("a", "b"), "by must name role a or b")
        strings(step["args"], "args")
        check_type(step["exit"], int, "exit")
        check_type(step.get("stdin", ""), str, "stdin")
        validate_env(step.get("env", {}))
        validate_masks(step.get("masks", []))
        string_map(step.get("archives", {}), "archives")
        for name, source in mapping(step.get("save", {}), "save").items():
            require(IDENTIFIER.fullmatch(name) and name not in ("root", "hostname"),
                    "invalid or reserved saved name")
            fields(source, "path stdout stderr")
            require(len(source) == 1, "save needs exactly one source")
            key, value = next(iter(source.items()))
            check_type(value, str, "save source")
            if key != "path":
                regex_group(value)
        check_type(step.get("differs", []), list, "differs")
        for change in step.get("differs", []):
            validate_change(change)
            require(roles or change.get("runs", [2]) == [2],
                    "benchmark deviations apply to standalone Odin (run 2)")
    check_type(step.get("at", ""), str, "at")


def validate_change(change):
    fields(change, "reason runs exit stdout stderr files", "reason")
    check_type(change["reason"], str, "reason")
    require(change["reason"].strip(), "empty deviation reason")
    if "runs" in change:
        runs = change["runs"]
        check_type(runs, list, "runs")
        require(runs and all(type(run) is int and run in (2, 3, 4) for run in runs)
                and len(set(runs)) == len(runs), "runs must list distinct numbers from 2 to 4")
    for key in ("exit", "stdout", "stderr"):
        if key in change:
            check_type(change[key], int if key == "exit" else str, key)
    files = mapping(change.get("files", {}), "deviation files")
    require(files or any(key in change for key in ("exit", "stdout", "stderr")),
            "deviation names no observable")
    for expectation in files.values():
        if isinstance(expectation, dict):
            fields(expectation, "text", "text")
            check_type(expectation["text"], str, "text")
        else:
            require(expectation in ("absent", "other", "same"), "unknown file expectation")


def load_json(path):
    def unique(pairs):
        value = {}
        for key, item in pairs:
            require(key not in value, f"duplicate JSON field {key!r}")
            value[key] = item
        return value

    try:
        return json.loads(path.read_bytes(), object_pairs_hook=unique)
    except (OSError, ValueError) as exc:
        raise Invalid(f"{path}: {exc}") from exc


def validate_scenario(case):
    fields(case, COMMON_FIELDS + " masks steps", "name steps")
    validate_common(case)
    for masks in mapping(case.get("masks", {}), "file masks").values():
        validate_masks(masks)
    check_type(case["steps"], list, "steps")
    require(case["steps"], "scenario has no steps")
    for step in case["steps"]:
        validate_step(step)
    validate_observers(case["steps"])


def validate_observers(steps):
    later_command = False
    for step in reversed(steps):
        for change in step.get("differs", []):
            if "other" in change.get("files", {}).values():
                require(later_command, "other file deviation needs a later observing command")
        later_command = later_command or "args" in step


def platform():
    return sys.platform


def private_keychain():
    if platform() == "darwin":
        return True
    if os.environ.get("KINKO_TEST_PRIVATE_KEYCHAIN") != "1":
        return False
    if platform() == "linux":
        address = os.environ.get("DBUS_SESSION_BUS_ADDRESS", "")
        return address.startswith(("unix:path=", "unix:abstract=")) and bool(
            shutil.which("secret-tool", path="/usr/bin:/bin"))
    return False


def skip_reason(case):
    host = platform()
    if host not in case.get("platforms", PLATFORMS):
        return f"platform {host} is outside the fixture's platform list"
    if case.get("keychain") and not private_keychain():
        return "requires a private keychain service (KINKO_TEST_PRIVATE_KEYCHAIN=1)"
    return ""


class Redactor:
    def __init__(self, secrets):
        self.values = set(secrets)

    def __call__(self, text):
        if not self.values:
            return text
        pattern = "|".join(map(re.escape, sorted(self.values, key=lambda s: (-len(s), s))))
        return re.sub(pattern, "<secret>", text)


def relative(value, *, pattern=False):
    # Keep fixture paths portable across the supported hosts.
    require(value and not value.startswith("/") and not any(c in value for c in "\\:\0"),
            "expected a portable path below the root")
    parts = value.split("/")
    require(all(part and part not in (".", "..") for part in parts), "invalid relative path")
    if not pattern:
        require(parts[0].casefold() != "accounts.txt", "accounts.txt is reserved for the oracle")
    return value


def at_name(value):
    if value:
        require("/" not in relative(value), "at must be a single directory name")
    return value


def is_link(path):
    return path.is_symlink()


def guarded(root, name, *, leaf_link=False):
    relative(name)
    current = root
    parts = name.split("/")
    for index, part in enumerate(parts):
        current /= part
        if index < len(parts) - 1 or not leaf_link:
            require(not is_link(current), f"path traverses a link: {name}")
    return current


def private_dirs(root, path):
    for parent in reversed(path.relative_to(root).parents):
        if parent.parts:
            (root / parent).mkdir(mode=0o700, exist_ok=True)


def write_file(root, name, data):
    path = guarded(root, name)
    private_dirs(root, path)
    if path.exists():
        require(stat.S_ISREG(path.lstat().st_mode), f"cannot write over a non-file: {name}")
        path.unlink()
    with os.fdopen(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb") as file:
        file.write(data)


def remove_path(path, *, missing_ok=False):
    if is_link(path):
        path.unlink()
    elif path.is_dir():
        oracle._remove_tree(path)
    else:
        path.unlink(missing_ok=missing_ok)


@contextmanager
def result_area(prefix):
    path = Path(tempfile.mkdtemp(prefix=prefix)).resolve()
    try:
        yield path
    finally:
        # A failed Root.close leaves its active tree and credential ledger for recovery.
        retained = [child for child in path.iterdir() if child.name.startswith("active")]
        if retained:
            for child in retained:
                print(f"Retained oracle root for --recover {child}", file=sys.stderr)
        else:
            oracle._remove_tree(path)


def paths_in(root, directory=None):
    directory = root if directory is None else directory
    for path in sorted(directory.iterdir()):
        if path != root / "accounts.txt":
            yield path
            if not is_link(path) and path.is_dir():
                yield from paths_in(root, path)


def matches(pattern, path):
    return re.fullmatch(translate(pattern, recursive=True, include_hidden=True, seps="/"), path)


def as_bytes(value):
    return value.encode("utf-8", errors="surrogateescape")


def as_text(value):
    return value.decode("utf-8", errors="surrogateescape")


@dataclass(frozen=True)
class Window:
    started: datetime
    ended: datetime

    def time(self, value):
        require(re.fullmatch(UTC_TIME, value), "invalid RFC 3339 UTC time")
        parsed = datetime.fromisoformat(value.decode("ascii"))
        # Go omits the fraction on whole seconds; seconds-only fields are truncated.
        lower = self.started.replace(microsecond=0) if b"." not in value else self.started
        require(lower <= parsed <= self.ended, "time outside the run")
        return b"<time>"

    def dos(self, value):
        parsed = datetime(*value, tzinfo=timezone.utc)
        lower = self.started.replace(microsecond=0) - timedelta(seconds=self.started.second % 2)
        require(lower <= parsed <= self.ended and parsed.second % 2 == 0,
                "DOS time outside the run or off its two-second grid")


def checked(value, kind, window):
    if kind == "time":
        return window.time(value)
    if kind == "local-time":
        datetime.strptime(value[:19].decode("ascii"), "%Y-%m-%d %H:%M:%S")
        zone = value[20:]
        if zone.startswith((b"+", b"-")):
            require(int(zone[1:3]) < 24 and (len(zone) == 3 or int(zone[3:]) < 60),
                    "invalid local time zone")
        return b"<local-time>"
    if kind == "base64":
        decoded = base64.b64decode(value, validate=True)
        require(base64.b64encode(decoded) == value, "invalid canonical base64")
        return f"<base64:{len(decoded)}>".encode()
    if kind == "hex":
        require(len(value) % 2 == 0 and re.fullmatch(rb"[0-9a-fA-F]*", value), "invalid hex")
        return f"<hex:{len(value) // 2}>".encode()
    require(re.fullmatch(NUMBER, value), "invalid number")
    return b"<number>"


def replace_groups(data, pattern, replacement, *, required=False):
    pieces = []
    end = 0
    for match in pattern.finditer(data):
        first, last = match.span(1)
        require(first >= end and last > first, "mask or field matched an empty or overlapping group")
        pieces.extend((data[end:first], replacement(match[1])))
        end = last
    require(not required or pieces, "mask found no matches")
    return b"".join((*pieces, data[end:]))


def apply_masks(data, masks, window, *, require_match=True):
    # Evaluate all expressions against the original bytes. A stream expression can
    # match either stream; each matching capture still gets checked independently.
    spans = {}
    for mask in masks:
        if isinstance(mask, dict):
            pattern, kind = regex_group(mask["find"]), mask["as"]
        else:
            pattern = re.compile(rb"(?<![0-9])(" + (UTC_TIME if mask == "time" else LOCAL_TIME) +
                                 rb")(?![A-Za-z0-9])")
            kind = mask
        found = False
        for match in pattern.finditer(data):
            found = True
            start, stop = match.span(1)
            require(start >= 0 and stop > start, "mask captured no value")
            normalized = checked(match[1], kind, window)
            require((start, stop) not in spans or spans[start, stop] == normalized,
                    "conflicting masks")
            spans[start, stop] = normalized
        require(not (isinstance(mask, dict) and require_match and not found),
                "mask found no matches")
    end = 0
    pieces = []
    for (start, stop), value in sorted(spans.items()):
        require(start >= end, "masks overlap")
        pieces.extend((data[end:start], value))
        end = stop
    return b"".join((*pieces, data[end:]))


def mask_streams(stdout, stderr, masks, window):
    for mask in masks:
        if isinstance(mask, dict):
            expression = regex_group(mask["find"])
            require(expression.search(stdout) or expression.search(stderr), "stream mask found no matches")
    return tuple(apply_masks(value, masks, window, require_match=False) for value in (stdout, stderr))


def json_field(data, key, value, replacement, *, quoted=True, escaped=False):
    quote = rb'\\"' if escaped else b'"'
    prefix = quote + key.encode() + quote + rb"\s*:\s*"
    pattern = prefix + (quote if quoted else b"") + b"(" + value + b")"
    pattern += quote if quoted else rb"(?=[,}\s]|$)"
    return replace_groups(data, re.compile(pattern), replacement)


def stable_file(data, name, window, *, fixed_id=False, variable_config=False):
    b64 = rb'[^"\\]*'
    def base64_value(value):
        return checked(value, "base64", window)

    def blob(data, *, escaped=False, variable=False):
        data = json_field(data, "nonce_b64", b64, base64_value, escaped=escaped)

        def ciphertext(value):
            length = base64_value(value)
            return b"<config-ciphertext>" if variable else length

        return json_field(data, "ciphertext_b64", b64, ciphertext, escaped=escaped)

    if name == "vault/meta.v1.json":
        for key in ("salt_password_b64", "session_pub_key_b64"):
            data = json_field(data, key, b64, base64_value)
        data = blob(data, escaped=True)
        data = json_field(data, "updated_at", rb'[^"]+', window.time)
        if not fixed_id:
            def machine(value):
                require(re.fullmatch(rb"[0-9a-f]{16}", value), "invalid machine ID")
                return b"<hex:8>"
            data = json_field(data, "machine_id", b64, machine)
    elif name in ("vault/vault.v1.bin", "vault/config.v1.bin"):
        data = blob(data, variable=variable_config and name == "vault/config.v1.bin")
    elif name == "vault/.mutation.lock":
        def pid(value):
            require(re.fullmatch(rb"[1-9][0-9]*", value), "invalid lock process ID")
            return b"<number>"
        data = json_field(data, "pid", NUMBER, pid, quoted=False)
        data = json_field(data, "created_at", rb'[^"]+', window.time)
    elif name == "lock/session.token":
        def payload(value):
            size = base64_value(value)
            decoded = base64.b64decode(value, validate=True)
            normalized = blob(decoded, escaped=True)

            def expires(seconds):
                require(re.fullmatch(rb"(?:0|[1-9][0-9]*)", seconds), "invalid token expiry")
                return b"<expiry>" if seconds != b"0" else seconds

            normalized = json_field(normalized, "expires_at_unix", NUMBER, expires, quoted=False)
            return size + b":" + base64.b64encode(normalized)

        data = json_field(data, "payload_b64", b64, payload)
        data = json_field(data, "sig_b64", b64, base64_value)
    elif re.fullmatch(r"folders/[^/]+/meta\.json", name):
        for key in ("created_at", "updated_at"):
            data = json_field(data, key, rb'[^"]+', window.time)
    return data


@dataclass(frozen=True)
class Entry:
    kind: str
    mode: int
    content: object = None


@dataclass(frozen=True)
class ArchiveEntry:
    name: str
    headers: tuple
    data: bytes


@dataclass
class Archive:
    parent: str
    password: bytes
    fingerprint: bytes | None = None
    comparison: tuple = ()


@dataclass(frozen=True)
class Snapshot:
    exit: int | None
    stdout: bytes
    stderr: bytes
    tree: dict[str, Entry]


class Programs:
    def __init__(self, *, release=False):
        self.release = release
        self.paths = {}

    def __call__(self, name):
        if name not in self.paths:
            self.paths[name] = oracle.build(name, release=self.release)
        return self.paths[name]


class Trial:
    def __init__(self, root, case, programs, redact, *, generate=None, normalize_root=False):
        self.root = root
        self.path = root.path
        self.case = case
        self.redact = redact
        self.normalize_root = normalize_root
        self.started = datetime.now(timezone.utc)
        self.saved = {}
        self.written = {}
        self.fixed_ids = set()
        self.variable_config = False
        self.archives = {}
        self.sparse_members = {}
        self.add_secrets()
        for name, data in case.get("files", {}).items():
            name = self.expand(name)
            self.write(name, as_bytes(self.expand(data) if generate is None else generate(data, self.expand)))
        for name, target in case.get("links", {}).items():
            path = guarded(self.path, self.expand(name))
            private_dirs(self.path, path)
            path.symlink_to(programs(target))

    def expand(self, text, *, regex=False):
        known = {"root": str(self.path), "hostname": socket.gethostname(), **self.saved}
        def replacement(match):
            if match[1] not in known:
                return match[0]
            value = known[match[1]]
            return re.escape(value) if regex else value
        return PLACEHOLDER.sub(replacement, text)

    def normalize(self, data):
        aliases = {as_bytes(value): f"<{name}>".encode() for name, value in self.saved.items()}
        if self.normalize_root:
            aliases[as_bytes(str(self.path))] = b"<root>"
        if not aliases:
            return data
        pattern = b"|".join(re.escape(value) for value in sorted(aliases, key=len, reverse=True))
        return re.sub(pattern, lambda match: aliases[match[0]], data)

    def add_secrets(self):
        self.redact.values.update(self.expand(value) for value in self.case.get("secrets", []))

    def canonical(self, name):
        return as_text(self.normalize(as_bytes(name)))

    def write(self, name, data):
        write_file(self.path, name, data)
        self.archives.pop(name, None)
        self.written[name] = data

    def setup(self, step):
        if step.keys().isdisjoint(("write", "remove", "machine_id")):
            return False
        try:
            self.apply_setup(step)
        finally:
            # Root.run records command steps; setup steps can also replace metadata.
            oracle._record_accounts(self.path)
        return True

    def apply_setup(self, step):
        if "write" in step:
            for name, content in step["write"].items():
                self.write(self.expand(name), as_bytes(self.expand(content)))
        elif "remove" in step:
            for name in step["remove"]:
                name = self.expand(name)
                remove_path(guarded(self.path, name, leaf_link=True))
                for tracked in (self.written, self.archives):
                    for path in list(tracked):
                        if path == name or path.startswith(name + "/"):
                            del tracked[path]
                for parent in list(self.fixed_ids):
                    metadata = parent + "data/vault/meta.v1.json"
                    if metadata == name or metadata.startswith(name + "/"):
                        self.fixed_ids.remove(parent)
        else:
            at = at_name(self.expand(step.get("at", "")))
            parent = f"at/{at}/" if at else ""
            name = parent + "data/vault/meta.v1.json"
            value = self.expand(step["machine_id"])
            require(re.fullmatch("[0-9a-f]{16}", value), "machine_id must have 16 lower hex characters")
            data = guarded(self.path, name).read_bytes()
            pattern = re.compile(rb'"machine_id"\s*:\s*"([^"]*)"')
            old = list(pattern.finditer(data))
            require(len(old) == 1 and "machine_id" in json.loads(data),
                    "machine_id needs a metadata file with one machine_id member")
            write_file(self.path, name, replace_groups(data, pattern, lambda _: as_bytes(value), required=True))
            self.fixed_ids.add(parent)

    def environment(self, extra):
        env = {key: self.expand(value) for key, value in (self.case.get("env", {}) | extra).items()}
        if platform() == "linux" and "DBUS_SESSION_BUS_ADDRESS" in env:
            require(private_keychain() and env["DBUS_SESSION_BUS_ADDRESS"] ==
                    os.environ.get("DBUS_SESSION_BUS_ADDRESS"), "child and cleanup must use the same private bus")
        fake = env.get("KINKO_BWS_BIN") or str(self.path / "bin" / "missing-bws")
        env["KINKO_BWS_BIN"] = fake
        # LookPath only treats names with a separator as relative to the working directory.
        path = self.path / "work" / fake
        require((path.is_absolute() and path.is_relative_to(self.path) and ".." not in path.parts)
                and (Path(fake).is_absolute() or "/" in fake or os.sep in fake),
                "KINKO_BWS_BIN must name a fake inside the root")
        name = path.relative_to(self.path).as_posix()
        guarded(self.path, name, leaf_link=True)
        if is_link(path):
            require(path.resolve().is_relative_to(oracle.output_root()), "fake bws link must target a built program")
        return env

    def read_metadata(self, parent):
        path = guarded(self.path, parent + "data/vault/meta.v1.json")
        return path.read_bytes() if path.is_file() else None

    def command(self, step, program, *, timeout=oracle.DEFAULT_TIMEOUT, poll: float = 0.002):
        at = at_name(self.expand(step.get("at", "")))
        args = [self.expand(arg) for arg in step["args"]]
        parent = f"at/{at}/" if at else ""
        action = command_name(args)
        check_metadata = parent in self.fixed_ids and action in ("init", "explosion")
        previous_metadata = self.read_metadata(parent) if check_metadata else None
        result = self.root.run(program, args, at=at,
                               stdin=as_bytes(self.expand(step.get("stdin", ""))),
                               env=self.environment(step.get("env", {})), timeout=timeout, poll=poll)
        # Both lifecycle commands can abort successfully and leave the metadata intact.
        if check_metadata and self.read_metadata(parent) != previous_metadata:
            self.fixed_ids.discard(parent)
        if action in ("sync", "folder"):
            self.variable_config = True
        for name, source in step.get("save", {}).items():
            self.save(name, source, result)
        self.add_secrets()
        for name, value in step.get("archives", {}).items():
            name = self.expand(name)
            password = self.expand(value)
            require(password, "archive password is empty")
            self.redact.values.add(password)
            require(guarded(self.path, name).is_file(), f"named archive is missing: {name}")
            self.archives[name] = Archive(parent, as_bytes(password))
        return result

    def save(self, name, source, result):
        kind, expression = next(iter(source.items()))
        expression = self.expand(expression) if kind == "path" else expression
        if kind == "path":
            relative(expression, pattern=True)
            values = [path.name for path in paths_in(self.path)
                      if matches(expression, path.relative_to(self.path).as_posix())
                      and (is_link(path) or path.is_file() or path.is_dir())]
        else:
            captures = list(regex_group(self.expand(expression, regex=True)).finditer(getattr(result, kind)))
            values = [as_text(captures[0][1])] if len(captures) == 1 and captures[0][1] is not None else []
        require(len(values) == 1, f"save {name} must match exactly once")
        value = values[0]
        require(len(value) >= 8, f"save {name} captured fewer than eight characters")
        require(all(key == name or saved != value for key, saved in self.saved.items()),
                f"save {name} duplicates another saved value")
        self.saved[name] = value

    def contents(self, name, data, window):
        if self.written.get(name) == data:
            return self.normalize(data)
        parent, local = data_name(name)
        if local in VAULT_FILES or re.fullmatch(r"folders/[^/]+/meta\.json", local):
            data = stable_file(data, local, window, fixed_id=parent in self.fixed_ids,
                               variable_config=self.variable_config)
        else:
            masks = [mask for pattern, rules in self.case.get("masks", {}).items()
                     if matches(relative(self.expand(pattern), pattern=True), name) for mask in rules]
            data = apply_masks(data, masks, window)
        return self.normalize(data)

    def archive(self, path, record, window):
        with path.open("rb") as file:
            fingerprint = hashlib.file_digest(file, "sha256").digest()
        if fingerprint == record.fingerprint:
            return record.comparison
        backup = fnmatchcase(path.name, "kinko-backup-*.zip")
        entries = []
        try:
            with zipfile.ZipFile(path) as archive:
                for entry in archive.infolist():
                    require(not backup or entry.flag_bits & 1, "backup entry is not encrypted")
                    window.dos(entry.date_time)
                    local_extra = local_header(archive, entry, window)
                    plain = archive.read(entry, pwd=record.password)
                    if entry.filename == "kinko-backup/manifest.json":
                        content = json_field(plain, "created_at_utc", rb'[^"]+', window.time)
                        content = self.normalize(content)
                    elif entry.filename.startswith("kinko-backup/"):
                        source = entry.filename.removeprefix("kinko-backup/")
                        name = record.parent + (source.removeprefix("config/") if source == "config/bootstrap.toml"
                                                else "data/" + source)
                        content = self.contents(name, plain, window)
                    else:
                        content = self.normalize(plain)
                    adjustment = len(content) - len(plain)
                    headers = (entry.flag_bits, entry.compress_type, entry.create_system,
                               entry.create_version, entry.extract_version, entry.reserved,
                               entry.volume, entry.internal_attr, entry.external_attr,
                               local_extra, entry.extra, entry.comment, entry.file_size + adjustment,
                               entry.compress_size + (adjustment if entry.compress_type == zipfile.ZIP_STORED else 0))
                    entries.append(ArchiveEntry(self.canonical(entry.filename), headers, content))
                archive_comment = archive.comment
                require(not backup or (entries and entries[0].name == "kinko-backup/manifest.json"),
                        "backup manifest is missing or out of order")
        except (zipfile.BadZipFile, RuntimeError, NotImplementedError, ValueError) as exc:
            raise Invalid(f"invalid archive {path.relative_to(self.path)}: {exc}") from exc
        record.fingerprint = fingerprint
        record.comparison = archive_comment, tuple(entries)
        return record.comparison

    def snapshot(self, step, result, *, require_archives=True):
        window = Window(self.started, datetime.now(timezone.utc))
        stdout, stderr = (b"", b"")
        if result is not None:
            stdout, stderr = mask_streams(result.stdout, result.stderr, step.get("masks", []),
                                          Window(self.started, result.ended))
        tree = {}
        sparse_members = {}
        args = step.get("args", [])
        added_folder = ("steps" in self.case and result is not None and result.code == 0
                        and command_name(args, depth=2) == "folder add")
        for path in paths_in(self.path):
            name = path.relative_to(self.path).as_posix()
            canonical = self.canonical(name)
            require(canonical not in tree, f"saved names collide at {canonical}")
            mode = path.lstat().st_mode
            if is_link(path):
                entry = Entry("link", stat.S_IMODE(mode), self.canonical(os.readlink(path)))
            elif stat.S_ISDIR(mode):
                entry = Entry("directory", stat.S_IMODE(mode))
            elif stat.S_ISREG(mode):
                if name in self.archives:
                    content = self.archive(path, self.archives[name], window)
                    if name in self.written and self.written[name] == path.read_bytes():
                        entry = Entry("file", stat.S_IMODE(mode), self.normalize(self.written[name]))
                    else:
                        entry = Entry("archive", stat.S_IMODE(mode), content)
                else:
                    data = path.read_bytes()
                    # A fixture may deliberately put invalid bytes at a backup path.
                    require(not require_archives or self.written.get(name) == data
                            or not fnmatchcase(path.name, "kinko-backup-*.zip"),
                            f"unnamed backup archive: {name}")
                    local = data_name(name)[1]
                    member = SPARSE_MEMBER.fullmatch(local)
                    if member and (name in self.sparse_members or
                                   (added_folder and name not in self.written)):
                        # hdiutil creates independent encrypted bytes on every add.
                        # Within a run these unmounted images must remain byte-identical.
                        digest = hashlib.sha256(data).digest()
                        require(self.sparse_members.get(name, digest) == digest,
                                f"encrypted sparse-bundle member changed: {name}")
                        valid = data.startswith(b"encrcdsa") if member[1] == "token" else bool(data)
                        require(valid, f"invalid encrypted sparse-bundle member: {name}")
                        sparse_members[name] = digest
                        content = f"<sparse-bundle:{len(data)}>".encode()
                    else:
                        content = self.contents(name, data, window)
                    entry = Entry("file", stat.S_IMODE(mode), content)
            else:
                entry = Entry("special", mode)
            tree[canonical] = entry
        self.sparse_members = sparse_members
        return Snapshot(result.code if result else None, self.normalize(stdout), self.normalize(stderr), tree)


def local_header(archive, entry, window):
    header = struct.Struct("<4s5H3I2H")
    archive.fp.seek(entry.header_offset)
    raw = archive.fp.read(header.size)
    require(len(raw) == header.size, "truncated local archive header")
    signature, version, flags, method, time, date, crc, encrypted, plain, names, extra = header.unpack(raw)
    require(signature == b"PK\x03\x04", "invalid local archive header")
    require((version, flags, method) == (entry.extract_version, entry.flag_bits, entry.compress_type),
            "local and central archive headers disagree")
    if not flags & 8:
        require((crc, encrypted, plain) == (entry.CRC, entry.compress_size, entry.file_size),
                "local and central archive sizes or CRC disagree")
    window.dos((1980 + (date >> 9), (date >> 5) & 15, date & 31,
                time >> 11, (time >> 5) & 63, (time & 31) * 2))
    archive.fp.seek(names, os.SEEK_CUR)
    local_extra = archive.fp.read(extra)
    require(len(local_extra) == extra, "truncated local archive extra data")
    return local_extra


def data_name(path):
    match = re.fullmatch(r"(at/[^/]+/)?data/(.+)", path)
    return (match[1] or "", match[2]) if match else ("", "")


class ScenarioRoot(oracle.Root):
    """Keep a completed run after cleanup while using one active root path."""

    def __init__(self, area, run):
        super().__init__(area / "active")
        self.destination = area / f"run-{run}"
        self.completed = False

    def close(self, keep=None):
        super().close(self.destination if self.completed else keep)


def command_words(args):
    takes_value = {"--profile", "--path", "--keychain-preflight", "--config", "--kinko-dir"}
    words = iter(args)
    for word in words:
        if word in takes_value:
            next(words, None)
        elif not word.startswith("-"):
            yield word


def command_name(args, *, depth=1):
    return " ".join(islice(command_words(args), depth))


def scenario_needs(case) -> frozenset[str]:
    resources = {"keychain"} if case.get("keychain") else set()
    for step in case["steps"]:
        args = step.get("args", [])
        command = command_name(args, depth=2)
        if command in ("folder add", "folder unlock", "folder lock"):
            resources.add("disk-image")
        if command == "password change" or command_name(args) == "unlock":
            resources.add("keychain")
        if command_name(args) == "init":
            mode = step.get("env", {}).get("KINKO_KEYCHAIN_PREFLIGHT",
                       case.get("env", {}).get("KINKO_KEYCHAIN_PREFLIGHT", "required"))
            words = iter(args)
            for option in words:
                if option == "--":
                    break
                if option == "--keychain-preflight":
                    mode = next(words, "")
                elif option.startswith("--keychain-preflight="):
                    mode = option.partition("=")[2]
                elif option in ("--profile", "--path", "--config", "--kinko-dir"):
                    next(words, None)
            if mode != "off":
                resources.add("keychain")
    return frozenset(resources)


def effective_scenario(case, roles, counts, redact):
    print("[effective]", json.dumps(dict(name=redact(case["name"]), steps=len(case["steps"]),
          roles=roles, deviations={redact(reason): count for reason, count in counts.items()}),
          sort_keys=True))


def response_matches(key, want, got, redact):
    if want == got:
        return
    if isinstance(want, bytes) and isinstance(got, bytes):
        left, right = (redact(as_text(value)) for value in (want, got))
        first = difference_offset(left, right)
        start = max(0, first - 40)
        end = first + 120
        raise Invalid(f"{key} differs at character {first}: expected {left[start:end]!r}, got {right[start:end]!r}")
    raise Invalid(f"{key}: expected {want}, got {got}")


def difference_offset(left, right):
    return next((index for index, (a, b) in enumerate(zip(left, right)) if a != b),
                min(len(left), len(right)))


def compare_bytes(label, want, got):
    if want != got:
        offset = difference_offset(want, got)
        raise Invalid(f"{label} at byte {offset} ({len(want)} expected bytes, {len(got)} observed)")


def compare_entry(path, want, got):
    require(want is not ABSENT, f"unexpected path: {path}")
    require(got is not ABSENT, f"missing path: {path}")
    require(want.kind == got.kind, f"file type differs: {path}")
    require(want.mode == got.mode, f"file mode differs: {path} ({want.mode:o} vs {got.mode:o})")
    if want.kind == "archive":
        want_comment, want_entries = want.content
        got_comment, got_entries = got.content
        require(want_comment == got_comment, f"archive comment differs: {path}")
        require(len(want_entries) == len(got_entries), f"archive entry count differs: {path}")
        for number, (left, right) in enumerate(zip(want_entries, got_entries), 1):
            require(left.name == right.name,
                    f"archive entry name or order differs: {path}, entry {number} ({left.name} vs {right.name})")
            compare_bytes(f"archive entry bytes differ: {path}, {left.name}", left.data, right.data)
            require(left.headers == right.headers, f"archive entry headers differ: {path}, {left.name}")
    elif want.kind == "file":
        compare_bytes(f"file bytes differ: {path}", want.content, got.content)
    elif want.kind == "link":
        require(want.content == got.content, f"link targets differ: {path}")


def deviation_runs(change, step):
    if "by" not in step:
        return [2]
    role = 0 if step["by"] == "a" else 1
    return change.get("runs", [run for run in (2, 3, 4) if ROLE_PAIRS[run][role] == "Odin"])


def expectations(step, run, trial, active):
    fields = {}
    fresh = set()
    ended = set()
    reasons = []
    for change in step.get("differs", []):
        if run not in deviation_runs(change, step):
            continue
        reasons.append(change["reason"])
        for key in ("exit", "stdout", "stderr"):
            if key in change:
                require(key not in fields, f"multiple deviations for {key} in run {run}")
                fields[key] = (change[key] if key == "exit" else
                               trial.normalize(as_bytes(trial.expand(change[key]))))
        for name, value in change.get("files", {}).items():
            name = trial.canonical(relative(trial.expand(name)))
            require(name not in fresh, f"multiple deviations for {name} in run {run}")
            fresh.add(name)
            if value == "same":
                require(name in active, f"same deviation has no prior deviation for {name}")
                del active[name]
                ended.add(name)
            else:
                active[name] = (trial.normalize(as_bytes(trial.expand(value["text"])))
                                if isinstance(value, dict) else value)
    return fields, reasons, ended


def compare(step, run, trial, reference, actual, active, *, reference_only=False, strict=True):
    fields, reasons, ended = expectations(step, run, trial, active)
    for key in ("exit", "stdout", "stderr"):
        original = getattr(reference, key)
        want = fields.get(key, original)
        require(key not in fields or want != original, f"deviation for {key} equals Go in run {run}")
        if not reference_only and (strict or key == "exit" or key in fields):
            response_matches(key, want, getattr(actual, key), trial.redact)

    paths = (reference.tree.keys() | actual.tree.keys() | active.keys() if strict else active.keys() | ended)
    for path in sorted(paths):
        original = reference.tree.get(path, ABSENT)
        got = actual.tree.get(path, ABSENT)
        if path not in active:
            if not reference_only and original != got:
                compare_entry(path, original, got)
            continue
        want = active[path]
        if want == "absent":
            require(original is not ABSENT, f"deviation for {path} equals Go in run {run}")
            if not reference_only:
                require(got is ABSENT, f"deviation expected an absent path: {path}")
        elif want == "other":
            if not reference_only:
                require(got is not ABSENT and original != got,
                        f"deviation expected a present, different path: {path}")
        else:
            require(original is ABSENT or original.kind != "file" or original.content != want,
                    f"deviation text for {path} equals Go in run {run}")
            if not reference_only:
                require(got is not ABSENT and got.kind == "file" and got.content == want,
                        f"deviation expected specific file bytes: {path}")
                if original is not ABSENT and original.kind == "file":
                    require(original.mode == got.mode, f"file mode differs: {path}")
    return reasons


def run_scenario(case, programs, *, reference_only=False):
    redact = Redactor(case.get("secrets", []))
    reference = []
    deviations = Counter()
    trial_run, number = 1, 0
    try:
        with result_area("kinko-harness-") as area:
            for trial_run, labels in ROLE_PAIRS.items():
                number = 0
                if reference_only and trial_run != 1:
                    break
                active = {run: {} for run in (2, 3, 4)}
                with ScenarioRoot(area, trial_run) as root:
                    trial = Trial(root, case, programs, redact)
                    for number, step in enumerate(case["steps"], 1):
                        result = None
                        if not trial.setup(step):
                            label = labels[0 if step["by"] == "a" else 1]
                            program = oracle.ORACLE if label == "Go" else programs("kinko")
                            result = trial.command(step, program)
                        snapshot = trial.snapshot(step, result)
                        if trial_run == 1:
                            if result is not None and result.code != step["exit"]:
                                raise Invalid(f"Go exit: expected {step['exit']}, got {result.code}; "
                                              f"stderr={redact(as_text(snapshot.stderr))!r}; "
                                              f"stdout={redact(as_text(snapshot.stdout))!r}")
                            reference.append(snapshot)
                            for run in active:
                                compare(step, run, trial, snapshot, snapshot, active[run], reference_only=True)
                        else:
                            reasons = compare(step, trial_run, trial, reference[number - 1], snapshot,
                                              active[trial_run])
                            deviations.update(reasons)
                    root.completed = True
    except (OSError, ValueError, RuntimeError, re.error, subprocess.SubprocessError) as exc:
        raise Invalid(redact(f"{case['name']} run {trial_run}, step {number}: {exc}")) from exc
    return reference, deviations


def discover(paths, *, recursive):
    files = set()
    for path in paths:
        if path.is_dir():
            files.update(path.rglob("*.json") if recursive else path.glob("*.json"))
        else:
            require(path.is_file(), f"missing fixture path: {path}")
            files.add(path)
    require(bool(files), "no fixture files found")
    return sorted(files)


@contextmanager
def isolated_bus():
    # Without an explicitly prepared private bus, the child and the oracle's
    # cleanup must never use a Linux desktop session's Secret Service.
    if platform() != "linux" or private_keychain():
        yield
        return
    saved = os.environ.pop("DBUS_SESSION_BUS_ADDRESS", None)
    try:
        yield
    finally:
        if saved is not None:
            os.environ["DBUS_SESSION_BUS_ADDRESS"] = saved


def main(argv=None, *, vectors=False):
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("--scenarios", nargs="+", type=Path,
                        help="scenario JSON files or directories (default: tests/scenarios)")
    parser.add_argument("--reference-only", action="store_true", help="run Go in both roles")
    parser.add_argument("--recover", type=Path, metavar="ROOT", help="clean a retained oracle ledger")
    options = parser.parse_args(argv)
    if options.recover:
        if options.scenarios or options.reference_only:
            parser.error("--recover cannot be combined with scenario options")
        try:
            require(private_keychain(), "recovery requires the original private keychain service")
            oracle.recover(options.recover)
        except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as exc:
            print(f"Recovery failed: {exc}", file=sys.stderr)
            return 1
        print("Recovered temporary keychain accounts.")
        return 0

    skipped = compared = reference_checked = failed = 0
    vector_only = options.reference_only and vectors
    vector_scenarios = 0
    programs = Programs()
    deviations = Counter()
    try:
        paths = discover(options.scenarios or [oracle.ROOT / "tests/scenarios"], recursive=True)
    except Invalid as exc:
        print(exc, file=sys.stderr)
        return 1

    with isolated_bus():
        for path in paths:
            redact = Redactor([])
            try:
                case = load_json(path)
                validate_scenario(case)
                redact = Redactor(case.get("secrets", []))
                reason = skip_reason(case)
                if reason:
                    print(redact(f"SKIP {case['name']}: {reason}"))
                    skipped += 1
                    continue
                if vector_only:
                    effective_scenario(case, 0, {}, redact)
                    oracle.omitted_live(sum("args" in step for step in case["steps"]),
                                        redact(f"commands for scenario {case['name']}"))
                    vector_scenarios += 1
                    skipped += 1
                    continue
                _, counts = run_scenario(case, programs, reference_only=options.reference_only)
                deviations.update(counts)
                effective_scenario(case, 1 if options.reference_only else len(ROLE_PAIRS), counts, redact)
                if options.reference_only:
                    reference_checked += 1
                    print(redact(f"REFERENCE {case['name']} ({len(case['steps'])} steps)"))
                else:
                    compared += 1
                    print(redact(f"PASS {case['name']} ({len(case['steps'])} steps, 4 role combinations)"))
                for reason, count in sorted(counts.items()):
                    print(redact(f"  {reason}: {count}"))
            except (OSError, ValueError, re.error) as exc:
                failed += 1
                print(redact(f"FAIL {path.name}: {exc}"), file=sys.stderr)
    if vector_only:
        print(f"Validated {vector_scenarios} reference scenario definitions in CI vector mode.")
    print(f"Scenarios: {compared} compared, {reference_checked} reference-only, "
          f"{skipped} skipped, {failed} failed. Deviation uses: {sum(deviations.values())}.")
    return int(failed > 0)


if __name__ == "__main__":
    sys.exit(main(vectors=oracle.vector_mode()))
