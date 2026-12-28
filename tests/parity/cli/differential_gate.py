"""Run production CLI scenarios and the additional parser seed."""
from pathlib import Path
import sys

TESTS = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(TESTS))

import cli_differential
import differential
import oracle


def main():
    scenarios = TESTS / "scenarios"
    vector_mode = oracle.vector_mode()
    scenario_args = ["--scenarios", str(scenarios)]
    if vector_mode:
        scenario_args.append("--reference-only")
        paths = differential.discover([scenarios], recursive=True)
        print(f"CI vector mode omitted all four-role comparisons for {len(paths)} scenario definitions.", flush=True)
    scenario_code = differential.main(scenario_args, vectors=vector_mode)

    cli_differential.VECTORS = TESTS / "vectors" / "cli" / "darwin-oracle.json"
    # The parser runner reads argv and owns validation of the recorded digest.
    original_argv = sys.argv
    try:
        sys.argv = [str(TESTS / "cli_differential.py"), "--seed", "11", "--cases", "1800"]
        parser_code = cli_differential.main()
    finally:
        sys.argv = original_argv
    return scenario_code or parser_code


if __name__ == "__main__":
    sys.exit(main())
