"""Run production CLI scenarios and the additional parser seed."""

from argparse import ArgumentParser
import json
from pathlib import Path
import sys

TESTS = Path(__file__).resolve().parents[2]
SCENARIOS = TESTS / "scenarios"
sys.path.insert(0, str(TESTS))

import cli_differential
import differential
import oracle


def list_shards():
    shards = []
    for path in differential.discover([SCENARIOS], recursive=True):
        case = differential.load_json(path)
        differential.validate_scenario(case)
        relative = path.relative_to(SCENARIOS)
        shard = dict(id=relative.with_suffix("").as_posix(),
                     args=["--scenario", relative.as_posix()])
        needs = differential.scenario_needs(case)
        if needs:
            shard["needs"] = sorted(needs)
        shards.append(shard)
    return [*shards, dict(id="parser-seed-11", args=["--parser-seed", "11"], slots=2)]


def scenarios(path):
    vectors = oracle.vector_mode()
    args = ["--scenarios", str(path)]
    if vectors:
        args.append("--reference-only")
    code = differential.main(args, vectors=vectors)
    if vectors and code == 0:
        for file in differential.discover([path], recursive=True):
            case = differential.load_json(file)
            if not differential.skip_reason(case):
                redact = differential.Redactor(case.get("secrets", []))
                oracle.omitted_live(len(differential.ROLE_PAIRS),
                                    redact(f"role combinations for scenario {case['name']}"))
    return code


def parser_check():
    cli_differential.VECTORS = TESTS / "vectors/cli/darwin-oracle.json"
    return cli_differential.main(["--seed", "11", "--cases", "1800"])


def main(argv=None):
    parser = ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--list-shards", action="store_true")
    mode.add_argument("--scenario", type=Path)
    mode.add_argument("--parser-seed", choices=["11"])
    options = parser.parse_args(argv)
    if options.list_shards:
        print(json.dumps(list_shards()))
        return 0
    if options.scenario is not None:
        path = (SCENARIOS / options.scenario).resolve()
        if not path.is_relative_to(SCENARIOS) or path.suffix != ".json" or not path.is_file():
            parser.error("scenario must identify one file below tests/scenarios")
        return scenarios(path)
    if options.parser_seed is not None:
        return parser_check()
    scenario_code = scenarios(SCENARIOS)
    parser_code = parser_check()
    return scenario_code or parser_code


if __name__ == "__main__":
    sys.exit(main())
