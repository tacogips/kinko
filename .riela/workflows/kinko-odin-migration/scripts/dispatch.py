#!/usr/bin/python3 -I
"""Select the next implementation wave from the package manifest."""
import json
import os
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[4]
MANIFEST = ROOT / "impl-plans/active/odin-migration-packages.json"
REVIEW = ROOT / "impl-plans/active/odin-migration-checkpoint-review.json"


def write(path, data):
    temporary = path.with_suffix(".tmp")
    temporary.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n")
    os.replace(temporary, path)


def reopen(manifest, review):
    """Reopen the packages with findings of the checkpoint review."""
    packages = {p["id"]: p for p in manifest["packages"]}
    for f in review["findings"]:
        p = packages[f["package"]]
        p["status"] = "pending"
        p["reopened"] = True
        note = (f"Checkpoint review {f['id']} ({f['severity']}, {f['category']}) at {f['location']}: "
                f"{f['problem']} Evidence: {f['evidence']} Fix: {f['fix']}")
        if note not in p["brief"]:
            p["brief"] += "\n\n" + note


def load():
    manifest = json.loads(MANIFEST.read_text())
    if REVIEW.exists():
        review = json.loads(REVIEW.read_text())
        if not review["applied"]:
            reopen(manifest, review)
            write(MANIFEST, manifest)
            write(REVIEW, {**review, "applied": True})
    return manifest


def route(manifest):
    packages = manifest["packages"]
    ids = [p["id"] for p in packages]
    if not ids or len(ids) != len(set(ids)):
        raise ValueError("package ids must be present and unique")
    accepted = {p["id"] for p in packages if p["status"] == "accepted"}
    for p in packages:
        missing = set(p["depends_on"]) - set(ids)
        if missing:
            raise ValueError(f"{p['id']} depends on unknown {sorted(missing)}")
    pending = [i for i in ids if i not in accepted]
    # The code of a reopened package exists, so reopened packages need not wait for each other.
    reopened = {p["id"] for p in packages if p.get("reopened")}
    waits = {p["id"]: [d for d in p["depends_on"] if p["id"] not in reopened or d not in reopened] for p in packages}
    ready = [i for i in pending if set(waits[i]) <= accepted]
    if pending and not ready:
        raise ValueError(f"no pending package is ready: {pending}")
    # An accepted package never waits, so reopening one does not strand others.
    items = [{**{k: v for k, v in p.items() if k != "reopened"},
              "depends_on": [d for d in waits[p["id"]] if p["id"] not in accepted or d in accepted]} for p in packages]
    flags = {"dispatch_ready": bool(pending)}
    payload = {**flags, "packages": items, "accepted_ids": [i for i in ids if i in accepted], "wave": ready}
    return {"when": flags, "payload": payload}


if __name__ == "__main__":
    sys.stdin.readline()
    try:
        print(json.dumps(route(load())))
    except (OSError, KeyError, TypeError, ValueError) as error:
        sys.exit(f"dispatch: {error}")
