"""Check the proofs that raven.json skips and tests/checks marks as direct.

Raven 1527f16 refuses an extraction with a word-bits line in `raven verify`. Its
own check-lean and prove accept it. Remove this script, the marks and the skips
once `raven verify` reads that line.
"""
from concurrent.futures import ThreadPoolExecutor
import sys

from formal_plan import ROOT, entries
from package_checks import complete_phases, lean_work


def main():
    direct = [entry for entry in entries("lean", ROOT) if entry.get("direct")]
    with ThreadPoolExecutor(2) as pool:
        for entry, _ in zip(direct, pool.map(lambda entry: complete_phases(lean_work(entry, ROOT)), direct)):
            print(f"ok      direct proof {entry['proof']}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
