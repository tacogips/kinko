"""Exercise production iroh sends with isolated vaults and local sockets."""

from argparse import ArgumentParser
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack, contextmanager
from datetime import datetime, timezone
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import resource
import shlex
import shutil
import signal
import socket
import statistics
import subprocess
import sys
import tempfile
import threading
import time

import oracle

PASSWORD = b"peer-loopback-fixture-password\n"
VALUE = b"peer-fixture-A"
OTHER = b"peer-fixture-B"
PRIVATE = (PASSWORD.strip(), VALUE, OTHER)
KEY = "LOOPBACK_SELECTED"
ENV = {"KINKO_KEYCHAIN_PREFLIGHT": "off"}
USED = b"The send is used up. Ask for a new ticket to pull again."
REFUSED = b"The sender refused this device or ticket."
SENDING = b'Sending to "laptop". This send cannot be used again.'
MISSING = b"The helper program kinko-iroh was not found."
STOP = threading.Event()


def require(condition, message):
    if not condition:
        raise AssertionError(message)


def check(result, code=0, text=b"", *, reveal=False):
    if not reveal:
        require(not any(needle in result.stdout + result.stderr for needle in PRIVATE),
                "a fixture value appeared in command output")
    require(result.code == code and text in result.stdout + result.stderr,
            f"expected exit {code} and {text!r}, got exit {result.code}: "
            f"{result.stderr[-1500:]!r}")
    return result


def wait_for(predicate, message, seconds=25):
    until = time.monotonic() + seconds
    while not STOP.is_set() and time.monotonic() < until:
        value = predicate()
        if value:
            return value
        STOP.wait(0.005)
    raise RuntimeError(message)


def snapshot(root):
    return {path.name: path.read_bytes() for path in (root.path / "data/vault").iterdir()
            if not path.name.startswith(".mutation.lock")}


def check_locks(root):
    for relative in ("vault/.mutation.lock", "lock/.session.lock"):
        for suffix in ("", ".takeover"):
            require(not (root.path / "data" / (relative + suffix)).exists(), "a lock was left behind")


def group_members(group):
    # macOS /bin/ps is setuid and cannot run inside Seatbelt. pgrep
    # can report the command lines of the test's own process group.
    detail = "-lf" if sys.platform == "darwin" else "-a"
    result = subprocess.run(["pgrep", detail, "-g", str(group), "."], capture_output=True, timeout=5)
    require(result.returncode in (0, 1), "could not inspect the fixture process group")
    entries = [line.split(maxsplit=1) for line in result.stdout.splitlines()]
    return {int(pid): argv for pid, argv in entries}


def inspect_child(pid, binary, *, network=False):
    argv = group_members(os.getpgid(pid)).get(pid)
    require(argv == os.fsencode(binary), "expected a real helper with zero arguments")
    if network:
        sockets = subprocess.run(["lsof", "-nP", "-a", "-p", str(pid), "-i", "-Fn"],
                                 capture_output=True, timeout=5)
        addresses = [line[1:] for line in sockets.stdout.splitlines() if line.startswith(b"n")]
        require(sockets.returncode == 0 and addresses and all(
            re.fullmatch(rb"127\.0\.0\.1:[0-9]+(?:->127\.0\.0\.1:[0-9]+)?", addr)
            for addr in addresses), "expected only IPv4 loopback sockets")


class Command:
    """Own the CLI and its children while the test interacts with an active transfer."""

    def __init__(self, root, binary, args, *, stdin=PASSWORD, env=ENV):
        self.root = root
        self.binary = Path(binary).resolve(strict=True)
        require(self.binary.is_file() and self.binary.is_relative_to(oracle.output_root()),
                "expected an Odin program below the check output root")
        self.stdin, self.env = stdin, env
        self.data = oracle._safe_path(root.path, root.path / "data")
        self.config = oracle._safe_path(root.path, root.path / "bootstrap.toml")
        self.tmp = root.path / "tmp"
        oracle._safe_args(args)
        self.argv = [str(self.binary), "--kinko-dir", str(self.data), "--config", str(self.config), *args]
        require(not any(needle in os.fsencode(arg) for arg in self.argv for needle in PRIVATE),
                "a fixture value appeared in CLI arguments")

    def __enter__(self):
        self.files = ExitStack()
        try:
            stdin = self.files.enter_context(tempfile.TemporaryFile(dir=self.tmp))
            stdin.write(self.stdin)
            stdin.seek(0)
            # Reopen named outputs to observe them without moving the child's file offset.
            self.logs = [self.files.enter_context(tempfile.NamedTemporaryFile(dir=self.tmp)) for _ in range(2)]
            self.started = datetime.now(timezone.utc)
            self.initial = time.monotonic()
            self.process = subprocess.Popen(self.argv, cwd=self.root.path / "work",
                                            env=oracle._child_env(self.tmp, self.data, self.config, self.env),
                                            stdin=stdin, stdout=self.logs[0], stderr=self.logs[1], process_group=0)
        except BaseException:
            self.files.close()
            raise
        return self

    @property
    def pid(self):
        return self.process.pid

    def output(self, index=0):
        return Path(self.logs[index].name).read_bytes()

    def finish(self, seconds=60, *, check_lock=True):
        usage = oracle._collect(self.process, time.monotonic() + seconds)
        result = oracle.Result(self.process.returncode, self.output(), self.output(1), self.started,
                               datetime.now(timezone.utc), time.monotonic() - self.initial, *usage)
        wait_for(lambda: not group_members(self.pid), "a transfer child was left behind", 5)
        if check_lock:
            check_locks(self.root)
        return result

    def inspect(self, helper):
        members = group_members(self.pid)
        require(members.get(self.pid) == os.fsencode(" ".join(self.argv)),
                "transfer argv did not match isolated invocation")
        for pid in members:
            if pid != self.pid:
                inspect_child(pid, helper, network=True)
                return
        raise AssertionError("no helper process while the sender was waiting")

    def __exit__(self, *exc):
        try:
            if group_members(self.pid):
                try:
                    os.killpg(self.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
            self.process.wait(timeout=5)
            oracle._record_accounts(self.root.path)
        finally:
            self.files.close()


def ticket_address(ticket):
    raw = ticket.removeprefix("kinko1").upper()
    data = base64.b32decode(raw + "=" * (-len(raw) % 8))
    require(data[0] == 1 and data[65:68] == b"\x00\x01\x04" and data[68:72] == b"\x7f\x00\x00\x01",
            "the ticket advertised a non-loopback address or a relay")
    return data


class Pair:
    def __init__(self, stack, directory, binary, helper, *, seed=None):
        self.stack, self.directory, self.binary, self.helper = stack, directory, binary, helper
        self.seed = seed
        self.sender = self.vault()
        self.receiver = self.vault(identity=False)
        self.receiver_id = self.call(self.receiver, "peer", "id").stdout.strip().decode()
        self.allow()
        self.put(self.sender, KEY, VALUE)

    def call(self, root, *args, stdin=b"", code=0, text=b"", binary=None, env=None, reveal=False):
        if args[0] == "sync":
            with Command(root, binary or self.binary, list(args), stdin=stdin, env=ENV | (env or {})) as command:
                result = command.finish(seconds=90)
        else:
            result = root.run(binary or self.binary, list(args), env=ENV | (env or {}), stdin=stdin, timeout=90)
            check_locks(root)
        return check(result, code, text, reveal=reveal)

    def vault(self, *, identity=True):
        root = oracle.Root()
        self.stack.callback(root.close)
        if self.seed is None:
            self.call(root, "init", stdin=PASSWORD * 2)
        else:
            self.call(root, "seed", binary=self.seed)
        self.call(root, "unlock", "--permanent", stdin=PASSWORD)
        self.call(root, "config", "set", "sync.iroh.relay", "loopback")
        if identity:
            self.call(root, "peer", "id")
        return root

    def allow(self):
        self.call(self.sender, "peer", "allow", "laptop", self.receiver_id)

    def put(self, root, key, value):
        self.call(root, "set-key", "--shared", key, stdin=value + b"\n")

    def value(self, root, expected=VALUE):
        result = self.call(root, "get", KEY, "--force", "--confirm=false", "--reveal", reveal=True)
        require(result.stdout == expected + b"\n", "the expected fixture value was not stored")

    def push_args(self, *args, timeout="60s"):
        return ["sync", "push", "--provider=iroh", "--to=laptop", f"--timeout={timeout}", *args]

    @contextmanager
    def send(self, *args, timeout="60s", binary=None, inspect=True):
        with Command(self.sender, binary or self.binary, self.push_args(*args, timeout=timeout)) as running:
            def published():
                if running.process.poll() is not None:
                    raise RuntimeError(f"sender exited before the ticket: {running.output(1)[-1500:]!r}")
                match = re.search(rb"(?:^ticket=|\"ticket\":\")(kinko1[a-z2-7]+)[\n\"]",
                                  running.output(), re.M)
                return match and match[1].decode()

            ticket = wait_for(published, "sender did not print the ticket", 45)
            ticket_address(ticket)
            if inspect:
                running.inspect(self.helper)
            check_locks(self.sender)
            yield running, ticket

    def pull_args(self, ticket, *args):
        return ["sync", "pull", "--provider=iroh", "--from=" + ticket, "--timeout=2s", *args]

    def pull(self, ticket, *args, root=None, **kwargs):
        return self.call(root or self.receiver, *self.pull_args(ticket, *args), stdin=PASSWORD, **kwargs)

    def deliver(self, *pull_args, code=0, text=b""):
        with self.send() as (sender, ticket):
            self.pull(ticket, *pull_args, code=code, text=text)
            check(sender.finish(), text=b"delivered=true")

    def copy_cli(self, name):
        directory = self.directory / name
        directory.mkdir()
        return shutil.copy2(self.binary, directory / "kinko")


def allow_push_pull(pair):
    state = (pair.sender.path / "data/vault/config.v1.bin").read_bytes()
    peer_state = (pair.receiver.path / "data/vault/config.v1.bin").read_bytes()
    probe = WireProbe(pair, "inspect-receiver", "connected")
    with pair.send("--json") as (sender, ticket):
        with Command(pair.receiver, probe.binary, pair.pull_args(ticket, "--json")) as receiver:
            probe.wait("connected")
            probe.inspect()
            probe.resume()
            check(receiver.finish())
        result = check(sender.finish(), text=b'{"delivered":true}')
        require(json.loads(result.stdout.splitlines()[-1]) == {"delivered": True}, "missing JSON result")
    pair.value(pair.receiver)
    require(state == (pair.sender.path / "data/vault/config.v1.bin").read_bytes() and
            peer_state == (pair.receiver.path / "data/vault/config.v1.bin").read_bytes(),
            "one-shot transfer wrote sync state")


def stranger(pair):
    other = pair.vault()
    before = snapshot(other)
    with pair.send() as (sender, ticket):
        refused = pair.pull(ticket, root=other, code=16, text=REFUSED)
        require(KEY.encode() not in refused.stdout + refused.stderr, "refused peer saw an entry name")
        require(before == snapshot(other), "refused peer wrote the vault")
        pair.pull(ticket)
        result = check(sender.finish(), text=b"delivered=true")
        require(result.stderr.count(b"Refused a connection that is not for this send.") == 1,
                "the sender did not report the refused connection once")
    pair.value(pair.receiver)


def older_ticket(pair):
    with pair.send(timeout="1s") as (sender, earlier):
        check(sender.finish(), 16, b'did not connect in time. Nothing was sent.')
    with pair.send() as (sender, ticket):
        # Preserve the old send ID and use the current local address so the
        # active sender receives the old ticket even if its socket changed.
        old = ticket_address(earlier)
        current = ticket_address(ticket)
        address = old[:65] + current[65:-4]
        digest = hashlib.sha256(b"kinko.iroh.ticket.v1\0" + address).digest()[:4]
        reused = "kinko1" + base64.b32encode(address + digest).decode().lower().rstrip("=")
        pair.pull(reused, code=16, text=REFUSED)
        pair.pull(ticket)
        check(sender.finish(), text=b"delivered=true")


def used_ticket(pair):
    with pair.send() as (sender, ticket):
        pair.pull(ticket)
        check(sender.finish(), text=b"delivered=true")
    before = snapshot(pair.receiver)
    pair.pull(ticket, code=16, text=b"The sender could not be reached.")
    require(before == snapshot(pair.receiver), "reusing a ticket changed the vault")


def sender_change(pair, action, code, text):
    before = snapshot(pair.receiver)
    with pair.send("--select-key=" + KEY) as (sender, ticket):
        action()
        pair.pull(ticket, code=16 if code else 0)
        check(sender.finish(), code, text)
    if code:
        require(before == snapshot(pair.receiver), "a send that failed changed the receiving vault")
    else:
        pair.value(pair.receiver)


def revoked(pair):
    sender_change(pair, lambda: pair.call(pair.sender, "peer", "revoke", "laptop"),
                  11, b'"laptop" is no longer allowed. Nothing was sent.')


def changed(pair):
    sender_change(pair, lambda: pair.put(pair.sender, KEY, OTHER), 11,
                  b"The selected secrets changed while waiting. Nothing was sent.")


def unrelated(pair):
    sender_change(pair, lambda: pair.put(pair.sender, "LOOPBACK_UNRELATED", OTHER), 0, b"delivered=true")


def damaged(pair):
    sender_change(pair, lambda: pair.call(pair.sender, "config", "set", "sync.iroh.v1", "damaged"),
                  14, b"Encrypted peer settings are invalid.")


def conflicts(pair):
    pair.put(pair.receiver, KEY, OTHER)
    before = snapshot(pair.receiver)
    pair.deliver(code=15, text=b"Synchronization has unresolved conflicts.")
    require(before == snapshot(pair.receiver), "conflicted pull wrote the vault")
    pair.deliver("--on-conflict=remote", "--dry-run", text=USED)
    require(before == snapshot(pair.receiver), "dry-run wrote the vault")
    pair.deliver("--on-conflict=remote")
    pair.value(pair.receiver)


def no_device(pair):
    other = pair.vault(identity=False)
    before = snapshot(other)
    binary = Path(pair.copy_cli("no-device"))
    started = binary.with_name("started")
    executable(binary.with_name("kinko-iroh"), f"touch {shlex.quote(str(started))}; exit 1")
    with pair.send() as (sender, ticket):
        for args in ((), ("--dry-run",)):
            pair.pull(ticket, *args, root=other, binary=binary, code=11, text=b"This device has no peer id yet.")
            require(not started.exists(), "pull without a device id started the helper")
            require(sender.process.poll() is None, "sender stopped when the receiver had no id")
        require(before == snapshot(other), "pull without a device id wrote the vault")
        pair.pull(ticket)
        check(sender.finish(), text=b"delivered=true")


def timeout(pair):
    with pair.send(timeout="1s") as (sender, _):
        check(sender.finish(), 16, b'did not connect in time. Nothing was sent.')


def interrupted(pair):
    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGKILL):
        with pair.send() as (sender, _):
            sender.process.send_signal(sig)
            check(sender.finish(), -sig)


def size_data(limit, count):
    # The wire includes the payload header and 11 bytes per entry plus each key.
    keys = [f"LOOPBACK_BULK_{i:04d}".encode() for i in range(count)]
    total = limit - (17 + len(b"secret-entry/v1")) - sum(11 + len(key) for key in keys)
    size, remainder = divmod(total, count)
    return b"".join(key + b"=" + (VALUE + b"x" * (size - len(VALUE) + (i < remainder))) + b"\n"
                    for i, key in enumerate(keys))


def large(pair):
    pair.call(pair.sender, "set", "--shared", stdin=size_data(64 * 1024**2 + 1, 32))
    for args in ((), ("--dry-run",)):
        result = pair.call(pair.sender, *pair.push_args(*args), stdin=PASSWORD, code=11,
                           text=b"The selection is too large for one send.")
        require(result.stdout == b"", "oversized selection printed a preview or a ticket")


def executable(path, body):
    path.write_text("#!/bin/sh\n" + body + "\n")
    path.chmod(0o755)


def bad_helper(pair):
    binary = Path(pair.copy_cli("missing"))
    for label, script, text in (
        ("missing", "", MISSING),
        ("protocol", "printf '\\001\\002\\000\\000\\000\\002\\000'", b"does not match this kinko."),
        ("early", "exit 0", b"The peer connection could not be prepared. Nothing was sent."),
    ):
        if script:
            binary = Path(pair.copy_cli(label))
            executable(binary.with_name("kinko-iroh"), script)
        pair.call(pair.sender, *pair.push_args(), binary=binary, stdin=PASSWORD, code=16, text=text)
    binary = pair.directory / "missing/kinko"
    for parent in (pair.sender.path / "work", pair.sender.path / "tmp"):
        executable(parent / "kinko-iroh", 'exit 9')
    pair.call(pair.sender, *pair.push_args(), binary=binary, stdin=PASSWORD, code=16, text=MISSING,
              env={"PATH": str(pair.sender.path / "tmp") + ":/usr/bin:/bin"})


def revoke_during_send(pair):
    deadline = time.monotonic() + 10
    contentions = 0
    while not STOP.is_set() and time.monotonic() < deadline:
        with Command(pair.sender, pair.binary, ["peer", "revoke", "laptop"], stdin=b"") as revoke:
            result = revoke.finish(seconds=5, check_lock=False)
            if result.code == 0:
                check(result)
                require(result.stdout == b'Revoked peer "laptop".\n',
                        "successful revoke did not print its receipt on stdout")
                return Path(revoke.logs[0].name).stat().st_mtime_ns, contentions
            check(result, 12, b"Vault mutation in progress.")
            require(result.stdout == b"" and result.stderr == b"Vault mutation in progress.\n",
                    "unexpected output from a contended revoke")
        contentions += 1
        STOP.wait(0.005)
    raise AssertionError("peer revoke did not acquire the mutation lock within 10 seconds")


def race(pair, rounds):
    wins, contentions = 0, 0
    before = snapshot(pair.receiver)
    for turn in rounds:
        pair.allow()
        with pair.send("--progress=none", inspect=turn == rounds.start) as (sender, ticket):
            with Command(pair.receiver, pair.binary,
                         pair.pull_args(ticket, "--dry-run", "--progress=jsonl")) as receiver:
                # Race both near authentication and near the first content.
                if turn % 4 in (1, 2):
                    wait_for(lambda: b'"phase":"transfer"' in receiver.output(1),
                             "receiver did not start the transfer")
                if turn % 4 == 3:
                    wait_for(lambda: SENDING in sender.output(1), "sender did not release the transfer")
                # Release can hold the sender's mutation lock through the first
                # content write. Only a successful revoke supplies an ordering point.
                revoked_ns, retries = revoke_during_send(pair)
                contentions += retries
                pulled = receiver.finish()
            sent = sender.finish()
            if sent.code == 0:
                announced = sent.stderr.endswith(SENDING + b"\n")
                announced_ns = Path(sender.logs[1].name).stat().st_mtime_ns
                # Revoke writes its result before returning, while it still
                # owns the mutation lock. Use the two writes as ordering points.
                require(announced and announced_ns <= revoked_ns,
                        "delivery after revoke reported success before Sending to")
                check(pulled, text=USED)
                check(sent, text=b"delivered=true")
                wins += 1
            else:
                check(sent, 11, b"is no longer allowed.")
                check(pulled, 16)
    require(snapshot(pair.receiver) == before, "the race dry runs changed the receiver")
    return wins, contentions


class WireProbe:
    """Forward real frames and optionally pause at a receiver-side boundary."""

    def __init__(self, pair, name, hold=""):
        self.binary = Path(pair.copy_cli(name))
        self.directory = self.binary.parent
        command = [sys.executable, "-B", str(Path(__file__).resolve()), "--wire-probe",
                   str(pair.helper), str(self.directory), hold]
        executable(self.directory / "kinko-iroh", "exec " + shlex.join(command))

    def event(self, name):
        path = self.directory / name
        return int(path.read_text()) if path.exists() else None

    def wait(self, name):
        return wait_for(lambda: self.event(name), f"helper did not reach {name}")

    def inspect(self):
        helper = (self.directory / "real-helper").read_text()
        inspect_child(self.wait("helper-pid"), helper, network=True)

    def resume(self):
        (self.directory / "resume").touch()


def write_event(directory, name, value=None):
    path = directory / name
    pending = path.with_suffix(".tmp")
    pending.write_text(str(time.monotonic_ns() if value is None else value))
    pending.replace(path)


def forward_wire(helper, directory, hold):
    import selectors

    labels = {0x02: "ready", 0x04: "connected", 0x05: "first", 0x06: "end",
              0x07: "done", 0x44: "release"}
    observed = set()
    parent = os.getppid()
    write_event(directory, "launch")
    with subprocess.Popen([helper], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env={}) as child:
        (directory / "real-helper").write_text(helper)
        write_event(directory, "helper-pid", child.pid)
        try:
            with selectors.DefaultSelector() as selector:
                selector.register(sys.stdin.buffer, selectors.EVENT_READ, child.stdin)
                selector.register(child.stdout, selectors.EVENT_READ, sys.stdout.buffer)
                buffers = {key.fileobj: bytearray() for key in selector.get_map().values()}
                while os.getppid() == parent:
                    for key, _ in selector.select(0.1):
                        block = os.read(key.fd, 65536)
                        if not block:
                            return
                        pending = buffers[key.fileobj]
                        pending.extend(block)
                        while len(pending) >= 5:
                            size = int.from_bytes(pending[1:5], "little")
                            require(size <= 65536, "invalid real helper frame")
                            if len(pending) < 5 + size:
                                break
                            kind = pending[0]
                            name = labels.get(kind)
                            first = name and name not in observed
                            pause_before = first and name == hold and name in ("connected", "end")
                            if first and name != "first":
                                write_event(directory, name)
                            if pause_before:
                                until_resume(parent, directory)
                            key.data.write(pending[:5 + size])
                            key.data.flush()
                            del pending[:5 + size]
                            if first:
                                observed.add(name)
                                if name == "first":
                                    write_event(directory, name)
                                    if hold == name:
                                        until_resume(parent, directory)
        except BrokenPipeError:
            pass
        finally:
            # Abruptly ending the proxy simulates a lost process without leaving
            # the real helper around. The normal path has already reached done.
            child.stdin.close()
            try:
                child.wait(timeout=2)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait()
            peak = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
            write_event(directory, "helper-peak", peak * (1 if sys.platform == "darwin" else 1024))


def until_resume(parent, directory):
    until = time.monotonic() + 10
    while os.getppid() == parent and not (directory / "resume").exists():
        if time.monotonic() >= until:
            raise TimeoutError("frame checkpoint was never released")
        time.sleep(0.005)


def killed_receiver(pair):
    probe = WireProbe(pair, "kill-after-content", "first")
    pair.call(pair.sender, "set", "--shared", stdin=size_data(512 * 1024, 4))
    with pair.send() as (sender, ticket):
        with Command(pair.receiver, probe.binary, pair.pull_args(ticket)) as receiver:
            probe.wait("first")
            probe.inspect()
            receiver.process.kill()
            probe.resume()
            check(receiver.finish(), -signal.SIGKILL)
        check(sender.finish(), 16, b'The connection ended before "laptop" confirmed. '
                                 b'It may have the secrets. Start a new send to try again.')


def locked_receiver(pair):
    probe = WireProbe(pair, "lock-after-content", "end")
    before = snapshot(pair.receiver)
    with pair.send() as (sender, ticket):
        with Command(pair.receiver, probe.binary, pair.pull_args(ticket)) as receiver:
            probe.wait("end")
            probe.inspect()
            path = pair.receiver.path / "data/vault/.mutation.lock"
            descriptor = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
            with os.fdopen(descriptor, "w") as lock:
                json.dump({"pid": os.getpid(), "hostname": socket.gethostname(),
                           "created_at": datetime.now(timezone.utc).isoformat()}, lock)
            try:
                probe.resume()
                check(receiver.finish(seconds=55, check_lock=False), 12, b"The vault is busy. Nothing was changed.")
                require(USED in receiver.output(1), "completed receiver did not say the send was used up")
            finally:
                path.unlink()
        check(sender.finish(), text=b"delivered=true")
    require(snapshot(pair.receiver) == before, "busy receiver wrote the vault")
    check_locks(pair.receiver)


def interrupted_signal(sig, _frame):
    STOP.set()
    raise SystemExit(128 + sig)


@contextmanager
def staged(install, bench):
    root = oracle.output_root()
    root.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="kinko-loopback-", dir=root) as name:
        place = Path(name)
        if install:
            installed = place / "installed"
            shutil.copytree(install, installed, symlinks=True)
            helper = next(iter(sorted(installed.rglob("kinko-iroh"))), None)
            require(helper is not None and helper.is_file(), "archive did not contain kinko-iroh")
            directory = helper.parent.parent / "bin" if helper.parent.name == "libexec" else helper.parent
            candidates = [p for p in directory.glob("kinko*") if
                          p != helper and p.is_file() and os.access(p, os.X_OK)]
            require(len(candidates) == 1, "archive must contain one kinko for kinko-iroh")
            require(all(p.resolve().is_relative_to(installed) for p in (candidates[0], helper)),
                    "archive executables must stay inside the copied installation")
            return_path = candidates[0], helper
        else:
            programs = []
            for name in ("kinko", "kinko_iroh"):
                supplied = os.environ.get("KINKO_TEST_" + name.upper())
                program = Path(supplied) if supplied else oracle.build(name, release=bench)
                target = place / name.replace("_", "-")
                shutil.copy2(program, target)
                programs.append(target)
            return_path = tuple(programs)
        yield place, *return_path


def run_cases(place, binary, helper, seed):
    def run(name, case, *args):
        if STOP.is_set():
            return
        started = time.monotonic()
        directory = place / name
        directory.mkdir()
        with ExitStack() as stack:
            fixture = None if case is allow_push_pull else seed
            result = case(Pair(stack, directory, binary, helper, seed=fixture), *args)
        print(f"{name}: passed ({time.monotonic() - started:.2f}s)", flush=True)
        return result

    with ThreadPoolExecutor(max_workers=4) as pool:
        jobs = [pool.submit(run, case.__name__, case) for case in (
            allow_push_pull, large, locked_receiver, stranger, older_ticket, used_ticket,
            revoked, changed, unrelated, conflicts, killed_receiver, interrupted, timeout,
            no_device, damaged, bad_helper,
        )]
        races = [pool.submit(run, f"race-{i + 1}", race, range(25 * i, 25 * (i + 1))) for i in range(4)]
        for job in jobs:
            job.result()
        delivered, contentions = 0, 0
        for job in races:
            wins, retries = job.result()
            delivered += wins
            contentions += retries
        require(0 < delivered < 100, "expected both release and revoke outcomes")
        print(f"race: {delivered} sends released before revoke in 100 rounds "
              f"with {contentions} contended revoke attempts", flush=True)


def benchmarks(place, binary, helper):
    samples = {name: [] for name in ("helper start to ready", "release to done (14 bytes)",
                                    "64 MiB release to done", "1000 entries, push without password preflight")}
    memory = {name: [] for name in samples}
    for kind in ("small", "64MiB", "1000"):
        with ExitStack() as stack:
            directory = place / kind
            directory.mkdir()
            pair = Pair(stack, directory, binary, helper)
            flags = ()
            if kind != "small":
                if kind == "64MiB":
                    data = size_data(64 * 1024**2, 32)
                else:
                    data = b"".join(f"LOOPBACK_BULK_{i:04d}=".encode() + VALUE +
                                    b"x" * (1024 - len(VALUE)) + b"\n" for i in range(1000))
                pair.call(pair.sender, "set", "--shared", stdin=data)
                flags = ("--select-key=glob:LOOPBACK_BULK_*",)
                del data
            else:
                require(len(VALUE) == 14, "small benchmark expects 14 bytes")
            for sample in range(21):
                probe = WireProbe(pair, f"sample-{sample}")
                ready_before = None
                if kind == "1000":
                    ready_before = pair.call(pair.sender, "sync", "push", "--provider=iroh",
                                             "--to=unlisted", stdin=PASSWORD, code=11).seconds
                with pair.send(*flags, binary=probe.binary, inspect=False) as (sender, ticket):
                    probe.inspect()
                    pulled = pair.pull(ticket, "--dry-run", text=USED)
                    result = check(sender.finish(), text=b"delivered=true")
                if not sample:
                    continue
                peak = max(result.peak_bytes, pulled.peak_bytes, probe.wait("helper-peak"))
                spans = {
                    "small": ("release to done (14 bytes)", (probe.wait("done") - probe.wait("release")) / 1e9),
                    "64MiB": ("64 MiB release to done", (probe.wait("done") - probe.wait("release")) / 1e9),
                    "1000": ("1000 entries, push without password preflight", result.seconds - (ready_before or 0)),
                }
                name, value = spans[kind]
                samples[name].append(value)
                memory[name].append(peak)
                if kind == "small":
                    samples["helper start to ready"].append((probe.wait("ready") - probe.wait("launch")) / 1e9)
                    memory["helper start to ready"].append(probe.wait("helper-peak"))
    for name, values in samples.items():
        print(f"{name}: median {statistics.median(values):.4f}s, "
              f"range {min(values):.4f}–{max(values):.4f}s, peak process RSS {max(memory[name])} bytes")


def memory_verdict(old, new):
    if any(sample.footprint_bytes <= 0 for archive in (old, new)
           for samples in archive.values() for sample in samples):
        return "failed: peak footprint is unavailable"
    old_sender, new_sender = ([sample.footprint_bytes for sample in archive["sender"]]
                              for archive in (old, new))
    if statistics.median(new_sender) >= statistics.median(old_sender):
        return "failed: sender median footprint did not decrease"
    if max(new_sender) >= min(old_sender):
        return "failed: sender footprint ranges overlap or touch"
    old_receiver, new_receiver = (statistics.median(sample.footprint_bytes for sample in archive["receiver"])
                                  for archive in (old, new))
    if new_receiver * 100 > old_receiver * 102:
        return "failed: receiver median footprint increased by more than 2%"
    if statistics.median(sample.peak_bytes for sample in new["sender"]) >= statistics.median(
            sample.peak_bytes for sample in old["sender"]):
        return "inconclusive: sender median RSS did not decrease"
    return "passed"


def memory_trial(before, install, size):
    def show_load(when):
        load = " ".join(f"{value:.2f}" for value in os.getloadavg())
        print(f"{size} MiB load {when}: {load}", flush=True)

    show_load("before")
    try:
        with ExitStack() as stack:
            _, old, _ = stack.enter_context(staged(before, False))
            place, new, helper = stack.enter_context(staged(install, False))
            helper = helper.resolve()
            binaries = {"OLD": old, "NEW": new}
            helpers = {}
            for archive, binary in binaries.items():
                beside = binary.resolve().with_name("kinko-iroh")
                if beside != helper:
                    beside.unlink(missing_ok=True)
                    os.link(helper, beside)
                helpers[archive] = beside
            pair = Pair(stack, place, new, helpers["NEW"])
            pair.call(pair.sender, "set", "--shared", stdin=size_data(size * 1024**2, 32))
            samples = {archive: {"sender": [], "receiver": []} for archive in binaries}

            for round_number in range(6):
                order = ("OLD", "NEW") if round_number % 2 == 0 else ("NEW", "OLD")
                for archive in order:
                    binary = binaries[archive]
                    with pair.send("--select-key=glob:LOOPBACK_BULK_*",
                                   binary=binary, inspect=False) as (sender, ticket):
                        sender.inspect(helpers[archive])
                        received = pair.pull(ticket, "--dry-run", binary=binary, text=USED)
                        sent = check(sender.finish(), text=b"delivered=true")
                    if round_number:
                        samples[archive]["sender"].append(sent)
                        samples[archive]["receiver"].append(received)

        for archive, roles in samples.items():
            for role, results in roles.items():
                summaries = []
                for metric, field in (("footprint", "footprint_bytes"), ("RSS", "peak_bytes")):
                    values = [getattr(result, field) for result in results]
                    summaries.append(f"{metric} median {statistics.median(values)}, "
                                     f"min {min(values)}, max {max(values)} bytes")
                print(f"{size} MiB {role} {archive}: " + "; ".join(summaries))
        verdict = memory_verdict(samples["OLD"], samples["NEW"])
        print(f"{size} MiB: {verdict}")
        return 0 if verdict == "passed" else 1
    finally:
        show_load("after")


def parse_args(argv=None):
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("--install", type=Path, help="directory containing an unpacked release archive")
    parser.add_argument("--bench", action="store_true", help="measure release executables, 20 samples per case")
    parser.add_argument("--memory", action="store_true", help="compare memory by role across two release archives")
    parser.add_argument("--before", type=Path, help="unpacked baseline release archive for --memory")
    parser.add_argument("--size", type=int, choices=(8, 32, 64), help="payload size in MiB for --memory")
    args = parser.parse_args(argv)
    if args.memory:
        if args.bench:
            parser.error("--memory and --bench cannot be combined")
        if args.before is None or args.install is None or args.size is None:
            parser.error("--memory requires --before, --install and --size")
    elif args.before is not None or args.size is not None:
        parser.error("--before and --size require --memory")
    return args


def main(argv=None):
    args = parse_args(argv)
    for sig in (signal.SIGTERM, signal.SIGINT):
        signal.signal(sig, interrupted_signal)
    if args.memory:
        return memory_trial(args.before, args.install, args.size)
    with staged(args.install, args.bench) as (place, binary, helper):
        if args.bench:
            benchmarks(place, binary, helper)
        else:
            seed = None if args.install else oracle.build("peer_cli_seed")
            run_cases(place, binary, helper, seed)


if __name__ == "__main__":
    if len(sys.argv) == 5 and sys.argv[1] == "--wire-probe":
        forward_wire(sys.argv[2], Path(sys.argv[3]), sys.argv[4])
    else:
        sys.exit(main())
