#!/usr/bin/python3 -I
"""Keep the last review and write the new findings where the dispatch step of the migration picks them up."""
import json
import os
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[4]
MANIFEST = ROOT / "impl-plans/active/odin-migration-packages.json"
REVIEW = ROOT / "impl-plans/active/odin-migration-checkpoint-review.json"


def find(node):
    """Return the output of the consolidate step inside the input envelope."""
    if isinstance(node, dict):
        if {"findings", "rejected", "summary"} <= node.keys():
            return node
        node = list(node.values())
    if isinstance(node, list):
        for item in node:
            if (hit := find(item)) is not None:
                return hit
    return None


def main():
    review = find(json.loads(sys.stdin.readline()))
    if review is None:
        sys.exit("publish: no consolidated review in the input")
    known = {p["id"] for p in json.loads(MANIFEST.read_text())["packages"]}
    packages = sorted({f["package"] for f in review["findings"]})
    if unknown := set(packages) - known:
        sys.exit(f"publish: unknown packages {sorted(unknown)}")
    if REVIEW.exists():
        if not json.loads(REVIEW.read_text())["applied"]:
            sys.exit("publish: an earlier review is not applied yet")
        number = 1
        while (kept := REVIEW.with_name(f"{REVIEW.stem}-{number}.json")).exists():
            number += 1
        os.replace(REVIEW, kept)
    text = json.dumps({"applied": not packages, **review}, indent=2, ensure_ascii=False)
    text = text.replace(str(ROOT) + "/", "").replace(str(Path.home()), "~")
    temporary = REVIEW.with_suffix(".tmp")
    temporary.write_text(text + "\n")
    os.replace(temporary, REVIEW)
    print(json.dumps({"when": {"always": True}, "payload": {"published": len(review["findings"]), "packages": packages}}))


main()
