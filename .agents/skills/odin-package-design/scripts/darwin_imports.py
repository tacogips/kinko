"""Check direct Apple framework imports alongside compiler dependency checks."""
import argparse
import os
from pathlib import Path
import re

IMPORT = re.compile(r'^\s*(?:foreign\s+)?import\s+(?:\w+\s+)?"([^"]+)"', re.M)


def sources(root):
    for directory, folders, files in os.walk(root, onerror=fail):
        folders[:] = [p for p in folders if not p.startswith(".") and p != "vendor"]
        for name in files:
            if name.endswith(".odin") and not name.endswith("_test.odin"):
                yield Path(directory) / name


def fail(error):
    raise error


def audit(root, portable):
    root = root.resolve(strict=True)
    if not root.is_dir():
        raise ValueError(root)
    dirs = [(root / folder).resolve(strict=True) for folder in portable]
    if any(not d.is_dir() or not d.is_relative_to(root) for d in dirs):
        raise ValueError("portable paths must be directories inside the source root")
    count = 0
    problems = []
    for file in sorted(sources(root)):
        text = file.read_text()
        header = text.partition("package ")[0].splitlines()
        if "#+test" in header:
            continue
        count += 1
        target = file.stem.endswith("_darwin") or "#+build darwin" in header
        for name in IMPORT.findall(text):
            if not (name.startswith(("vendor:darwin/", "core:sys/darwin/")) or name.endswith(".framework")):
                continue
            if not target or any(file.is_relative_to(d) for d in dirs):
                problems.append(f"{file.relative_to(root)} imports {name}")
    if not count:
        raise ValueError("no production Odin sources found")
    if problems:
        raise ValueError("Keep Apple imports in target-specific adapter files.\n" + "\n".join(problems))
    return count


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("--portable", action="append", default=[], help="subtree relative to root")
    args = parser.parse_args()
    print("Darwin imports checked in", audit(args.root, args.portable), "production files")
