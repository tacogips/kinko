"""Initialize the generated checkout's pinned Raven submodule."""
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
RAVEN = Path("vendor/raven")
INITIAL_REVISION = "9fb5bc05a5e8e5299daec843e15e59b1f72c0258"
LINKS = (Path("ir"), Path("quint-odin"), *(
    Path("lean-odin") / name for name in ("Audit.lean", "runtime.c")
))


def git(*args, capture=False):
    result = subprocess.run(
        ["git", *args], cwd=ROOT, check=True, text=True,
        stdout=subprocess.PIPE if capture else None,
    )
    return result.stdout.strip() if capture else None


def setup():
    for link in LINKS:
        path = ROOT / link
        target = RAVEN / link if link.parent == Path(".") else Path("..") / RAVEN / link
        if path.is_symlink():
            if path.readlink() != target:
                raise ValueError(f"{link} points outside the Raven submodule layout")
        elif path.exists():
            raise ValueError(f"{link} already exists; move the old Raven copy before setup")

    if not (ROOT / ".git").exists():
        git("init")

    entries = git("ls-files", "--stage", "--", str(RAVEN), capture=True)
    if not entries:
        git("add", "--", ".gitmodules")
        git("update-index", "--add", "--cacheinfo", f"160000,{INITIAL_REVISION},{RAVEN}")
    elif len(entries.splitlines()) != 1 or not entries.startswith("160000 ") or not entries.endswith(f" 0\t{RAVEN}"):
        raise ValueError(f"{RAVEN} must be a Git submodule")

    git("submodule", "update", "--init", "--", str(RAVEN))
    for link in LINKS:
        path = ROOT / link
        if path.is_symlink():
            continue
        target = RAVEN / link if link.parent == Path(".") else Path("..") / RAVEN / link
        path.parent.mkdir(exist_ok=True)
        source = path.parent / target
        if not source.exists():
            raise ValueError(f"missing Raven submodule source {source}")
        path.symlink_to(target, target_is_directory=source.is_dir())


if __name__ == "__main__":
    try:
        setup()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"Raven setup: {error}")
