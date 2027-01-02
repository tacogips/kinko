"""Compare raven.json with the formal work declared in tests/checks.

`raven verify` gives the verdict. This guard keeps its plan at full strength and
keeps the text that the fault controls replace present exactly once.
"""
import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]


def entries(kind, root):
    for path in sorted((root / "tests/checks").glob("*.json")):
        yield from json.loads(path.read_text(encoding="utf-8")).get(kind, [])


def model_configs(config, spec):
    found = config.get("models", {}).get(spec, {})
    return found if isinstance(found, list) else [found]


def named(options, spec):
    return options.get("main", Path(spec).stem), options.get("step", "step")


def targets(kind, entry, root):
    """Yield the replaced text of each control with the files that may hold it."""
    for mutant in [*entry.get("mutants", []), *entry.get("holds", [])]:
        if "find" not in mutant:
            continue
        if kind == "replay":
            files = [root / mutant["file"]]
        elif kernel := mutant.get("kernel", entry.get("kernel")):
            files = sorted((root / kernel).glob("*.odin"))
        else:
            files = [root / entry["spec"]]
        yield mutant["find"], files


def problems(config, root=ROOT):
    skipped = [Path(path) for path in config.get("skip", {})]

    def hidden(path):
        return any(Path(path).is_relative_to(skip) for skip in skipped)

    for entry in entries("lean", root):
        for path in (entry["proof"], entry["extracted"]):
            # direct_proofs.py checks exactly the entries that raven.json skips.
            if hidden(path) != entry.get("direct", False) or not (root / path).is_file():
                yield f"{path}: verified neither or twice by raven.json and direct_proofs.py"
    for entry in entries("quint", root):
        spec, want = entry["spec"], named(entry, entry["spec"])
        configs = model_configs(config, spec)
        if hidden(spec):
            yield f"{spec}: skipped in raven.json"
        verified, refuted = set(), set()
        for options in configs:
            if named(options, spec) == want and "engine" not in options:
                verified.update(options.get("verify", []))
                refuted.update(options.get("refute", []))
        if entry["invariant"] not in verified:
            yield f"{spec}: {entry['invariant']} is not verified for {want}"
        for witness in sorted(set(entry.get("witnesses", [])) - refuted):
            yield f"{spec}: witness {witness} is not refuted for {want}"
        for module in entry.get("tests", []):
            if not any(named(options, spec)[0] == module and "runs" not in options for options in configs):
                yield f"{spec}: the runs of {module} are not listed"
    for entry in entries("replay", root):
        spec, adapter = entry["spec"], entry["adapter"]
        if hidden(adapter) or config.get("replays", {}).get(adapter, {}).get("models") != [spec]:
            yield f"{adapter}: does not replay {spec}"
        # Raven takes the traces from the first entry of a model.
        options = model_configs(config, spec)[0]
        actual = (*named(options, spec), options.get("seed"))
        want = (*named(entry, spec), entry.get("seed", 42))
        if actual != want:
            yield f"{spec}: replays {actual}, expected {want}"
        for name, least in (("samples", entry.get("samples", entry["traces"])),
                            ("traces", entry["traces"]), ("steps", entry["steps"])):
            if options.get(name, 0) < least:
                yield f"{spec}: {name} below {least}"
        for trace in entry.get("fixed", []):
            if hidden(trace) or config.get("traces", {}).get(trace) != adapter:
                yield f"{trace}: not replayed by {adapter}"
    for kind in ("lean", "quint", "replay"):
        for entry in entries(kind, root):
            for text, files in targets(kind, entry, root):
                found = sum(path.read_text(encoding="utf-8").count(text) for path in files)
                if found != 1:
                    yield f"{kind} control text occurs {found} times: {text!r}"


def main():
    config = json.loads((ROOT / "raven.json").read_text(encoding="utf-8"))
    found = list(problems(config))
    for problem in found:
        print(f"formal_plan: {problem}", file=sys.stderr)
    if found:
        return 1
    controls = sum(1 for kind in ("lean", "quint", "replay") for entry in entries(kind, ROOT)
                   for _ in targets(kind, entry, ROOT))
    print(f"raven.json covers the declared formal work; {controls} fault control texts are current")
    return 0


if __name__ == "__main__":
    sys.exit(main())
