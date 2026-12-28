"""Run the folder scenarios locally, with an explicit vector-only CI mode."""

import subprocess
import sys


def main():
    return subprocess.call([sys.executable, "-B", "tests/differential.py", "--scenarios",
                            "tests/scenarios/folder", "--reference-only"])


if __name__ == "__main__":
    sys.exit(main())
