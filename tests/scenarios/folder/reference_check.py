"""Run the folder scenarios locally, with an explicit vector-only CI mode."""

import subprocess
import sys


def main():
    scenarios = sys.argv[1:] or ["tests/scenarios/folder"]
    return subprocess.call([sys.executable, "-B", "tests/differential.py", "--scenarios",
                            *scenarios, "--reference-only"])


if __name__ == "__main__":
    sys.exit(main())
