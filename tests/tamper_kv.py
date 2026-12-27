"""Corrupts a kv_lease ITF trace in one specific way so tests can assert the
exact failure kind the driver reports.

    python tamper_kv.py IN OUT reject|decode|state
"""

import json
import sys


def main(argv: list[str]) -> int:
    inp, out, mode = (argv + [None, None, None])[:3]
    try:
        with open(inp, "rb") as handle:
            trace = json.loads(handle.read().decode("utf-8", errors="replace"))
        states = trace["states"]

        def find(pred):
            for i, s in enumerate(states):
                if i > 0 and pred(s):
                    return i
            return -1

        if mode == "reject":  # a Tick the implementation cannot perform (clock would pass MAX_CLOCK)
            i = find(lambda s: s["last"]["tag"] == "Tick")
            if i < 0:
                raise RuntimeError("no Tick in trace")
            states[i]["last"]["value"] = {"#bigint": "9"}
        elif mode == "decode":  # unknown action tag
            i = find(lambda s: True)
            if i < 0:
                raise RuntimeError("trace has no state to tamper")
            states[i]["last"]["tag"] = "Bogus"
        elif mode == "state":  # wrong expected clock
            i = find(lambda s: True)
            if i < 0:
                raise RuntimeError("trace has no state to tamper")
            states[i]["clock"] = {"#bigint": "5"}
        else:
            raise RuntimeError(f"unknown mode {mode}")
        with open(out, "wb") as handle:
            handle.write(json.dumps(trace, separators=(",", ":"), ensure_ascii=False).encode("utf-8"))
        print(f"tampered state {i} ({mode})")
        return 0
    except (RuntimeError, OSError, ValueError, KeyError, TypeError) as exc:
        print(f"tamper_kv: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
