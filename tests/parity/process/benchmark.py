"""Measure CR-21 and CR-22. Run from the checkout with a prepared .raven.

ODIN_CHECK_RELEASE=1 python -B tests/parity/process/benchmark.py
"""

import os
from pathlib import Path
import subprocess
import sys
import tempfile


def make_fixture(path):
    value = b"x" * 1024
    with path.open("wb") as fixture:
        fixture.write(b"[")
        for i in range(20_000):
            if i:
                fixture.write(b",")
            fixture.write(
                b'{"id":"%d","organizationId":"org","projectId":"project","key":"K%d",'
                b'"value":"%s","note":"","revisionDate":"r1"}' % (i, i, value)
            )
        fixture.write(b"]")


def main():
    if os.environ.get("ODIN_CHECK_RELEASE") != "1":
        raise SystemExit("Set ODIN_CHECK_RELEASE=1 for the optimized benchmark")
    if sys.platform not in ("darwin", "linux"):
        raise SystemExit("Peak RSS measurement requires macOS or Linux")
    with tempfile.TemporaryDirectory(prefix="process-benchmark-", dir=".raven") as scratch:
        root = Path(scratch).absolute()
        exe = root / "process-benchmark"
        subprocess.run(["odin", "build", "tests/parity/process/benchmark", "-o:speed",
                        f"-out:{exe}", "-ignore-unknown-attributes"], check=True, timeout=180)
        env_run = subprocess.run([exe, "env"], stdout=subprocess.PIPE, text=True,
                                 check=True, timeout=30)
        print(env_run.stdout, end="", flush=True)
        timings = {}
        for line in env_run.stdout.splitlines():
            name, count, ms, _ = line.split()
            timings[name, int(count)] = float(ms)
        fixture = root / "records.json"
        make_fixture(fixture)
        rss = {}
        for mode in ("capture", "decode", "combined"):
            # Each mode gets a fresh RSS counter. BSD reports bytes, GNU time reports KiB.
            timer = ["-l"] if sys.platform == "darwin" else ["-f", "%M"]
            result = subprocess.run(["/usr/bin/time", *timer, exe, mode, fixture],
                                    stderr=subprocess.PIPE, text=True, check=True, timeout=45)
            if sys.platform == "darwin":
                peak = next(line.split()[0] for line in result.stderr.splitlines()
                            if "maximum resident set size" in line)
                rss[mode] = int(peak) / (1 << 20)
            else:
                rss[mode] = int(result.stderr.strip()) / 1024
            print(f"{mode} peak RSS {rss[mode]:.2f} MiB", flush=True)
        overhead = rss["combined"] - rss["decode"]
        print(f"combined minus direct decode {overhead:.2f} MiB", flush=True)
        for name in ("unique", "inherited", "folded"):
            small = timings[name, 5_000]
            large = timings[name, 10_000]
            if large >= 5 or large >= 3 * small:
                raise SystemExit(f"{name} exceeded the environment merge target")
        if rss["capture"] > 72 or overhead > 35:
            raise SystemExit("Capture exceeded the checkpoint RSS target")


if __name__ == "__main__":
    main()
