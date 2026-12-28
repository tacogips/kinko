"""Check that each sync witness depends on its executor transition."""

from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "scripts"))
from package_checks import change, check_model_property, private_tree


SPEC = "specs/sync_run.qnt"
SEND_GUARD = 'm != Move_Send implies reply == "ok",'
DISABLED_TRANSITIONS = (
    ("never_deleted", "not(m == Move_Send and act.kind == K::Kind_Delete)"),
    ("never_updated", "not(m == Move_Send and act.kind == K::Kind_Update)"),
    ("never_adopted", "m != Move_Confirm"),
)


def main():
    for witness, guard in DISABLED_TRANSITIONS:
        with private_tree(ROOT, writable=False) as private:
            change(private, [private / SPEC], {
                "find": SEND_GUARD,
                "replace": f"{SEND_GUARD}\n      {guard},",
            })
            check_model_property({"spec": SPEC}, "sync_run", witness, private, ROOT)


if __name__ == "__main__":
    main()
