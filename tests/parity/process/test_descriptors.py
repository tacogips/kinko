"""Run child-process descriptor checks in an isolated parent process."""

import os
import subprocess


def main():
    probe = os.environ["KINKO_TEST_PROCESS_PROBE"]
    helper = os.environ["KINKO_TEST_CHILD_HELPER"]
    for mask in range(8):
        subprocess.run([probe, "closed", helper, str(mask)], check=True, timeout=15)
    print("Descriptor checks passed for all eight standard-stream combinations")


if __name__ == "__main__":
    main()
