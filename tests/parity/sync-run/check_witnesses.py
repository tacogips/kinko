"""Check that each sync witness depends on its executor transition."""

from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "scripts"))
from package_checks import change, private_tree, require, run


SPEC = "specs/sync_run.qnt"
SEND_GUARD = 'm != Move_Send implies reply == "ok",'
DISABLED_TRANSITIONS = (
    ("never_deleted", "not(m == Move_Send and act.kind == K::Kind_Delete)"),
    ("never_updated", "not(m == Move_Send and act.kind == K::Kind_Update)"),
    ("never_adopted", "m != Move_Confirm"),
)


def main():
    for witness, guard in DISABLED_TRANSITIONS:
        with private_tree(ROOT) as private:
            change(private, [private / SPEC], {
                "find": SEND_GUARD,
                "replace": f"{SEND_GUARD}\n      {guard},",
            })
            output = run([ROOT / "bin/raven-quint", "verify", SPEC, "--backend", "tlc",
                          "--main", "sync_run", "--step", "step", "--invariant", witness],
                         cwd=private, capture=True, retry_apalache_bind=True)
            require(any(line.startswith("[ok]") for line in output.splitlines()),
                    f"TLC did not establish {witness} with the transition disabled")


if __name__ == "__main__":
    main()
