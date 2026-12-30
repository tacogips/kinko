"""Check the Odin compiler's local source closure for one entry package."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("entry")
    parser.add_argument("--collection", action="append", default=[], metavar="NAME=DIR")
    parser.add_argument("--attribute", action="append", default=[], metavar="NAME")
    parser.add_argument("--forbid-tests-under", action="append", default=[], metavar="DIR",
                        help="reject *_test.odin in the production source closure below DIR")
    for rule in ("require", "forbid"):
        parser.add_argument("--" + rule, action="append", default=[], metavar="DIR")
    args = parser.parse_args()
    root = Path.cwd().resolve()

    def local_dir(name):
        path = Path(name).resolve()
        if not path.is_dir() or not path.is_relative_to(root):
            parser.error(f"expected a directory in the repository: {name}")
        return path

    entry = local_dir(args.entry)
    required = [local_dir(p) for p in args.require]
    forbidden = [local_dir(p) for p in args.forbid]
    production = [local_dir(p) for p in args.forbid_tests_under]
    collections = []
    for item in args.collection:
        name, sep, path = item.partition("=")
        if not (sep and name.isidentifier() and path):
            parser.error("expected --collection NAME=DIR")
        collections.append(f"-collection:{name}={local_dir(path)}")
    if any(not name.isidentifier() for name in args.attribute):
        parser.error("expected an attribute name")
    attributes = ["-custom-attribute:" + ",".join(args.attribute)] if args.attribute else []
    active = root / ".raven"
    sources = (root / "vendor/raven/cli/main.odin", root / "cli/main.odin")
    metadata = root / ".gitmodules"
    declared = False
    if metadata.is_file():
        try:
            result = subprocess.run(
                ["git", "config", "--null", "--file", str(metadata), "--list"],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True)
            sections = {}
            for item in result.stdout.split(b"\0"):
                if not item:
                    continue
                key, separator, value = item.partition(b"\n")
                key = os.fsdecode(key)
                if key.startswith("submodule.") and "." in key[10:]:
                    section, field = key.rsplit(".", 1)
                    if field in ("path", "url"):
                        sections.setdefault(section, {})[field] = os.fsdecode(value) if separator else ""
            for section, values in sections.items():
                path = values.get("path", "")
                url = values.get("url", "").rstrip("/")
                repository = url.rsplit("/", 1)[-1].rsplit(":", 1)[-1]
                if (path == "vendor/raven" or section == "submodule.raven"
                        or repository in ("raven", "raven.git")):
                    if not path or not (root / path / "cli/main.odin").is_file():
                        print(f"Raven submodule is not initialized; initialize {path or section} before continuing", file=sys.stderr)
                        return 1
                    declared = True
        except (OSError, subprocess.CalledProcessError, ValueError) as error:
            print(f"Cannot read submodule declarations: {error}", file=sys.stderr)
            return 1
    command = next((str(p) for p in (root / "bin/raven", root / ".raven/raven")
                    if p.is_file() and os.access(p, os.X_OK)), None) or shutil.which("raven")
    if command is None and (declared or any(p.is_file() for p in sources)):
        print("Raven command not found; build or install raven before continuing", file=sys.stderr)
        return 1
    if command:
        command = os.path.abspath(command)

        def query(*verb):
            result = subprocess.run([command, *verb, "--project", str(root)], stdout=subprocess.PIPE)
            if result.returncode:
                raise RuntimeError("Raven path lookup failed")
            value = os.fsdecode(result.stdout.removesuffix(b"\n"))
            if not value or not Path(value).is_absolute():
                raise RuntimeError("Raven returned an invalid absolute path")
            return Path(value)

        try:
            expected = query("builds", "path")
            if expected.is_symlink():
                raise RuntimeError("configured Raven destination is a symlink")
            if os.path.lexists(active):
                if not active.is_symlink() or not active.is_dir() or active.resolve(strict=True) != expected:
                    raise RuntimeError("active Raven home does not match configured placement")
            result = subprocess.run([command, "builds", "prepare", "--project", str(root)])
            if result.returncode:
                return result.returncode
            work = query("home")
            if (expected.is_symlink() or not active.is_symlink() or not active.is_dir()
                    or work != expected or active.resolve(strict=True) != expected):
                raise RuntimeError("prepared Raven home does not match configured placement")
        except (OSError, RuntimeError) as error:
            print(f"Invalid Raven home: {error}", file=sys.stderr)
            return 1
    else:
        work = active
        if os.path.lexists(work) and (work.is_symlink() or not work.is_dir()):
            print("Invalid local Raven scratch directory", file=sys.stderr)
            return 1
        work.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=work, prefix="deps.") as tmp:
        report = Path(tmp) / "files.json"
        status = subprocess.run([
            "odin", "build", str(entry), *collections, *attributes,
            "-o:none", "-build-mode:obj", "-no-entry-point",
            f"-out:{tmp}/entry.o", "-export-dependencies:json",
            f"-export-dependencies-file:{report}",
        ])
        if status.returncode:
            return 1
        sources = {Path(f).resolve() for f in json.loads(report.read_text())["source_files"]}
    dirs = {path.parent for path in sources}
    if entry not in dirs:
        parser.error("no entry package sources in compiler output")
    for path in sorted(dirs):
        if path.is_relative_to(root):
            print(path.relative_to(root))
    failed = False
    for path in sorted(sources):
        if path.name.endswith("_test.odin") and any(path.is_relative_to(p) for p in production):
            print("test source in production", path.relative_to(root))
            failed = True
    for want, rules in ((True, required), (False, forbidden)):
        for rule in rules:
            if any(path.is_relative_to(rule) for path in dirs) != want:
                print("missing" if want else "forbidden", rule.relative_to(root))
                failed = True
    return int(failed)


if __name__ == "__main__":
    raise SystemExit(main())
