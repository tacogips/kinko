"""Compare the production parser's pre-handler output with the isolated Go CLI."""

from argparse import ArgumentParser
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
import hashlib
import json
import os
from pathlib import Path
import random
import sys

import oracle

HANDLER_REQUIRED = 90
VECTORS = Path(__file__).resolve().parent / "vectors/cli-parser/darwin-oracle.json"
PROVIDER_USAGE = (
    b"sync provider (required; bws)",
    b"sync provider (bws; default: sync.provider or the only configured one)",
)
EXTENSIONS = {
    "peer": {
        "peer": "Manage devices that may receive secrets from this vault",
        "allow": "Allow a device to receive sends",
        "id": "Print the public id of this device",
        "list": "List allowed devices",
        "revoke": "Stop allowing a device",
    },
    "push": {
        "--timeout": ("duration", "how long to wait for the device (iroh)", "10m0s"),
        "--to": ("string", "allowed device that receives the send (iroh)", ""),
    },
    "pull": {
        "--from": ("string", "ticket printed by the sending device (iroh)", ""),
        "--timeout": ("duration", "how long to try to reach the sender (iroh)", "1m0s"),
    },
}


def go_inventory(tree):
    peer = {("peer",), *(("peer", leaf) for leaf in EXTENSIONS["peer"] if leaf != "peer")}
    flags = {("sync", leaf): set(EXTENSIONS[leaf]) for leaf in ("push", "pull")}
    entries = []
    for node in tree:
        path = tuple(node["path"] or ())
        if path in peer:
            peer.remove(path)
            continue
        if path in flags:
            removed = flags.pop(path)
            if not removed.issubset(node["flags"]):
                raise ValueError(f"missing extension flag in {path}")
            node = dict(node, flags=[flag for flag in node["flags"] if flag not in removed])
        entries.append(node)
    if peer or flags:
        raise ValueError("missing extension in CLI inventory")
    return entries


# The replaced Go program stays at its last version.
GO_VERSION = b"0.1.11\n"
VERSION = (Path(__file__).resolve().parents[1] / "VERSION").read_bytes()


def go_output(args, result):
    # The help widths are the renderer's minimum command width (11)
    # and the longest preexisting sync flag including its type (29).
    removed = Counter()
    lines = {}

    def include(name, usage, help_line, identity):
        for kind, line in (("help", help_line), ("description", f"{name}\t{usage}"), ("name", name)):
            lines[(line + "\n").encode()] = f"{identity}.{kind}"

    for name, usage in EXTENSIONS["peer"].items():
        if name == "peer" or "peer" in args:
            include(name, usage, f"  {name:11} {usage}", "peer")
    direction = next((leaf for first, leaf in zip(args, args[1:])
                      if first == "sync" and leaf in ("push", "pull")), None)
    if direction:
        for name, (word, usage, default) in EXTENSIONS[direction].items():
            label = f"{name} {word}"
            suffix = f" (default {default})" if default else ""
            include(name, usage, f"      {label:29}   {usage}{suffix}", f"sync-{direction}")
    if result[1] == VERSION:
        return (result[0], GO_VERSION, *result[2:]), removed
    stdout = []
    for line in result[1].splitlines(keepends=True):
        if line in lines:
            removed[lines[line]] += 1
            continue
        if direction and b"sync provider (bws|iroh; default:" in line:
            line = line.replace(b"(bws|iroh; default:", b"(bws; default:", 1)
            removed["provider-usage"] += 1
        stdout.append(line)
    return (result[0], b"".join(stdout), *result[2:]), removed


def check_extensions():
    line = b"      --timeout duration              how long to wait for the device (iroh) (default 10m0s)\n"
    case = ["sync", "push", "--help"]
    clean, counts = go_output(case, (0, line, b"", b""))
    assert clean[1] == b"" and counts == {"sync-push.help": 1}
    changed = line.replace(b"device", b"Device")
    result = (0, changed, b"", b"")
    assert go_output(case, result) == (result, Counter())
    unlock = (0, line, b"", b"")
    assert go_output(["unlock", "--help"], unlock) == (unlock, Counter())


COMMAND_WORDS = (
    "", "x", "-", "--", "--=", "---a", "--bad", "--bad=x", "-x", "-é", "-hy",
    "-test.v", "-test.", "--force", "--force=false", "--confirm=0", "--help",
    "--help=false", "-h", "-h=0", "--path", "--path=", "--profile", "--profile=p",
    "--yes", "-y=maybe", "-yy", "get", "push", "sync", "copy", "help", "x,y",
    'a"b', '"a,""b"', '"a\nb"x', "010", "0x10", "-1", "9h", "∞",
)
COMPLETION_PREFIXES = ("", "-", "--", "-h", "--help", "--fo", "--profile=", "--bad=", "s", "x")


@dataclass
class Case:
    args: list[str]
    must_compare: bool = True
    env: dict[str, str] = field(default_factory=dict)
    debug: bool = False
    cwd_alias: bool = False


def generate(tree, seed, count):
    for node in tree:
        path = node["path"] or []
        yield Case([*path, "--help"])
        yield Case(["help", *path])
        for name in ("__complete", "__completeNoDesc"):
            for prefix in COMPLETION_PREFIXES:
                yield Case([name, *path, prefix])

    for args in [
        [], ["version"], ["--keychain-preflight=unknown", "version"], ["help", "not-found"],
        ["completion"], ["help", "sync", "bogus"], ["--", "x", "sync", "--force", "push", "y"],
        ["get", "--key=x"], ["get", "x", "y"], ["copy", "local-to-local"],
        ["profile", "list", "x"], ["folder", "unlock", "--hold=bad"],
        ["migration", "--bad-flag"], ["migration", "--bad-flag", "--help"],
        ["migration", "--yes=zz"], ["migration", "-x"], ["migration", "--profile"],
        ["--bad-flag", "migration"], ["migration", "--help", "x"], ["migration", "x"],
        ["sync", "push", "--help", "--bad"], ["sync", "--bad", "push"],
        ["sync", "bootstrap", "--bad"], ["sync", "pull", "x"],
        ["unlock", "--timeout=bad"], ["unlock", "--timeout=5"], ["unlock", "--timeout=5x"],
        ["export", '--exclude=a"', "--help"], ["export", '--exclude="a\nb"x', "--help"],
        ["backup", "--current-fd=9223372036854775808"], ["backup", "--current-fd=0o8"],
        ["backup", "--current-fd=0x_FF", "--help"], ["backup", "--current-fd=07", "--help"],
    ]:
        yield Case(args)

    for raw in ("", "\n", "\r", "\r\n", "\n\r", "\n\r\n", "\n\n\n", '\n"A,B",C'):
        yield Case(["export", f"--exclude={raw}", "--help"])
    yield Case(["direnv", "export", "--exclude=\n", "--help"])

    for words in [
        [], ["sync", "--", ""], ["--", ""], ["sync", "--", "-"], ["--", "-"],
        ["get", "--", "-"], ["get", "--", ""], ["exec", "foo", "-"], ["get", "foo", "-"],
        ["get", "foo", ""], ["sync", "bogus", ""], ["--", "sync", ""],
        ["--help"], ["get", "--help"], ["get", "--help", ""], ["get", "--help=false", "-"],
        ["--profile", ""], ["get", "--profile=x"], ["--profile", "-"], ["get", "--profile", "--f"],
        ["sync", "push", "--provider", "bws", "--bad", ""], ["sync", "--bad", "push", ""],
        ["--bad=x", "sync", ""], ["get", "--bogus="], ["help", "sync", "pu"],
        ["help", "--", "sync", ""], ["sync", "--force", "push", ""], ["sync", "push", "--select-key=x", "-"],
        ["export", "--exclude=x", "-"], ["export", "--exclude=\n", ""], ["__complete", "-"],
    ]:
        yield Case(["__complete", *words])

    yield Case(["--force", "__complete", "-"])
    yield Case(["__complete", "get", "-"], env={"KINKO_COMPLETION_DESCRIPTIONS": "false"})
    yield Case(["__complete", "get", "-"], env={"COBRA_COMPLETION_DESCRIPTIONS": "false"})
    yield Case(["__complete", "get", "-"], env={
        "KINKO_COMPLETION_DESCRIPTIONS": "1", "COBRA_COMPLETION_DESCRIPTIONS": "false",
    })
    yield Case(["__complete", "get", "--xyz="], debug=True)
    yield Case(["unlock", "--help"], env={"KINKO_PROFILE": 'quoted"\nprofile', "KINKO_PATH": "false"})

    yield Case(["--help"], cwd_alias=True)

    rng = random.Random(seed)
    for i in range(count):
        node = rng.choice(tree)
        path = list(node["path"] or [])
        if rng.randrange(8) == 0:
            path = []
        words = list(COMMAND_WORDS)
        for flag in node["flags"]:
            if flag in ("--kinko-dir", "--config"):
                continue
            words.extend((flag, f"{flag}={rng.choice(COMMAND_WORDS)}"))
        tail = rng.choices(words, k=rng.randrange(7))
        for word in path:
            tail.insert(rng.randrange(len(tail) + 1) if rng.randrange(5) == 0 else 0, word)
        if path and all(tail.count(word) == 1 for word in path):
            # Usually keep the selected command path intact, and still vary
            # which words are seen as values by the two command walks.
            if rng.randrange(4) != 0:
                tail = path + [word for word in tail if word not in path]
        if i % 3 == 0:
            yield Case([rng.choice(("__complete", "__completeNoDesc")), *tail, rng.choice(words)])
        else:
            yield Case(tail, must_compare=False)


def invoke(program, case):
    with oracle.Root() as root:
        env = case.env.copy()
        debug_file = root.path / "completion.log"
        if case.debug:
            debug_file.write_bytes(b"existing\n")
            env["BASH_COMP_DEBUG_FILE"] = str(debug_file)
        if case.cwd_alias:
            alias = root.path / "cwd through symlink"
            alias.symlink_to(root.path / "work", target_is_directory=True)
            env["PWD"] = str(alias)
        result = root.run(program, case.args, env=env)
        marker = str(root.path).encode()

        def normalize(stream):
            return stream.replace(marker, b"{root}")

        outputs = tuple(normalize(stream) for stream in (result.stdout, result.stderr))
        debug = normalize(debug_file.read_bytes()) if case.debug else b""
        return (result.code, *outputs, debug)


def compare(binary, case):
    actual = invoke(binary, case)
    if actual[0] == HANDLER_REQUIRED and not case.must_compare:
        return ("handler", None, Counter())
    return compare_output(case, *go_output(case.args, actual))


def compare_output(case, actual, removed):
    expected = invoke(oracle.ORACLE, case)
    expected = (expected[0], expected[1].replace(*PROVIDER_USAGE), expected[2], expected[3])
    if actual == expected:
        return ("compared", expected, removed)
    return ("mismatch", (case.args, case.env, expected, actual), removed)


def vector_output(binary, case):
    actual = invoke(binary, case)
    if actual[0] == HANDLER_REQUIRED and not case.must_compare:
        return ("handler", None, Counter())
    actual, removed = go_output(case.args, actual)
    return ("compared", actual, removed)


def digest_case(digest, case, result):
    streams = [value.hex() for value in result[1:]] if result else []
    data = (case.args, case.env, case.must_compare, case.debug, case.cwd_alias,
            result[0] if result else HANDLER_REQUIRED, streams)
    digest.update(json.dumps(data, sort_keys=True).encode() + b"\n")


def main(argv=None):
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("--seed", type=int, default=7)
    parser.add_argument("--cases", type=int, default=1800)
    options = parser.parse_args(argv)
    if options.cases < 0:
        parser.error("--cases must be nonnegative")
    check_extensions()
    binary = oracle.build("cli_parse")
    inventory = invoke(binary, Case(["__cli_parse_inventory"]))
    if inventory[0] != 0:
        raise RuntimeError(f"could not read the parser's command tree: {inventory[2]!r}")
    tree = go_inventory(json.loads(inventory[1]))
    vectors = oracle.vector_mode()
    expected_vector = json.loads(VECTORS.read_bytes()) if vectors else None
    if vectors and (sys.platform, options.seed, options.cases) != (
        expected_vector["platform"], expected_vector["seed"], expected_vector["cases"],
    ):
        parser.error("no checked-in CLI vector for this platform, seed and case count")
    for program in ((binary,) if vectors else (binary, oracle.ORACLE)):
        help_result = invoke(program, Case(["--help"]))
        if help_result[0] != 0 or b"Available Commands:\n" not in help_result[1]:
            raise RuntimeError(f"the isolated CLI did not reach help: {help_result[2]!r}")
    print(f"seed {options.seed}, {options.cases} random cases, {len(tree)} command paths", flush=True)
    counts = Counter()
    extensions = Counter()
    digest = hashlib.sha256()
    evaluate = vector_output if vectors else compare
    with ThreadPoolExecutor(max_workers=6) as executor:
        cases = list(generate(tree, options.seed, options.cases))
        results = executor.map(lambda case: evaluate(binary, case), cases)
        for case, (kind, detail, removed) in zip(cases, results, strict=True):
            counts[kind] += 1
            extensions.update(removed)
            if kind != "mismatch":
                digest_case(digest, case, detail)
            elif counts["mismatch"] <= 30:
                args, env, expected, actual = detail
                print(f"argv {args!r}, env {env!r}\n  Go:   {expected!r}\n  Odin: {actual!r}")
    print(f"{counts['compared']} compared, {counts['handler']} handler cases skipped, "
          f"{counts['mismatch']} mismatches")
    print(f"CLI extensions removed: {dict(sorted(extensions.items()))}")
    expected_extensions = {"provider-usage", *(f"{name}.{kind}"
                           for name in ("peer", "sync-push", "sync-pull")
                           for kind in ("help", "description", "name"))}
    if options.cases == 1800 and expected_extensions - extensions.keys():
        print(f"CLI extension lines missing: {sorted(expected_extensions - extensions.keys())}", file=sys.stderr)
        return 1
    if counts["mismatch"] == 0:
        observed = dict(platform=sys.platform, seed=options.seed, cases=options.cases,
                        compared=counts["compared"], handler=counts["handler"], sha256=digest.hexdigest())
        if vectors:
            oracle.omitted_live(expected_vector["compared"] + 1, f"CLI parser launches for seed {options.seed}")
            if observed != expected_vector:
                print(f"CLI parser vector mismatch: expected {expected_vector!r}, got {observed!r}", file=sys.stderr)
                return 1
            print("CLI parser outcomes match the checked-in Go digest.")
        else:
            print(f"Go parser vector: {json.dumps(observed, sort_keys=True)}")
        print("[effective]", json.dumps(observed, sort_keys=True))
    return int(counts["mismatch"] != 0)


if __name__ == "__main__":
    sys.exit(main())
