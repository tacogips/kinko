"""Exercise mise task argument handling with an isolated checkout and CLI fixture."""

import os
from pathlib import Path
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[2]


def main():
    with tempfile.TemporaryDirectory(prefix="kinko-dev-tasks-") as scratch:
        area = Path(scratch).resolve()
        checkout = area / "checkout"
        scripts = checkout / "scripts"
        scripts.mkdir(parents=True)
        shutil.copy2(ROOT / "mise.toml", checkout)
        for script in ("build-target.sh", "render-homebrew-formula.sh"):
            shutil.copy2(ROOT / "scripts" / script, scripts)

        # The capture program verifies the managed paths without opening a vault.
        fixture = checkout / "capture argv"
        fixture.write_text(
            '#!/bin/sh\n'
            'set -eu\n'
            'test "$1" = --kinko-dir\n'
            'test "$2" = "$KINKO_DEV_ROOT/data"\n'
            'test "$2" = "$KINKO_DATA_DIR"\n'
            'test "$3" = --config\n'
            'test "$4" = "$KINKO_DEV_ROOT/config/bootstrap.toml"\n'
            'test "$4" = "$KINKO_CONFIG"\n'
            'shift 4\n'
            'for argument in "$@"; do printf "%s\\n" "$argument"; done\n',
            encoding="utf-8",
        )
        fixture.chmod(0o700)
        (scripts / "package_checks.py").write_text(
            f"print({str(fixture)!r})\n", encoding="utf-8",
        )

        release = area / "staged archives"
        release.mkdir()
        version = (ROOT / "VERSION").read_text(encoding="utf-8").strip()
        for target in ("darwin-arm64", "linux-arm64", "linux-x64"):
            archive = f"kinko-{version}-{target}.tar.gz"
            (release / f"{archive}.sha256").write_text(f"{'0' * 64}  {archive}\n", encoding="ascii")

        env = dict(os.environ, KINKO_DEV_ROOT=str(area / "dev root"), RELEASE_DIR=str(release),
                   MISE_TRUSTED_CONFIG_PATHS=str(checkout), MISE_TASK_OUTPUT="interleave")

        def task(name, *args, reject=False):
            result = subprocess.run(
                ["mise", "run", name, *(["--", *args] if args else [])], cwd=checkout,
                env=env, stdin=subprocess.DEVNULL, text=True, capture_output=True, timeout=60,
            )
            if reject:
                assert result.returncode == 1 and not result.stdout, (name, result)
                assert "Development tasks manage the data and config paths" in result.stderr, result
            else:
                assert result.returncode == 0, (name, result)
            return result.stdout.splitlines()

        override = str(area / "other root")
        for flag in ("--kinko-dir", "--config"):
            task("dev-run-args", flag, override, "version", reject=True)
            task("dev-run-args", "version", f"{flag}={override}", reject=True)
        task("dev-set", "--kinko-dir", override, "A=1", reject=True)
        task("dev-run-args", "version", "--path", "--", f"--config={override}", reject=True)

        assert task("dev-run") == []
        assert task("dev-version") == ["version"]
        child = ["exec", "--all", "--", "echo", "--kinko-dir", "a b", ""]
        assert task("dev-run-args", *child) == child
        export = ["--force", "--confirm=false", "export"]
        assert task("dev-export") == [*export, "posix"]
        assert task("dev-export", "fish") == [*export, "fish"]

        task("homebrew:tap-formula", version)
        default = area / "homebrew-tap" / "Formula" / "kinko.rb"
        output = area / "formula output" / "kinko.rb"
        task("homebrew:tap-formula", version, str(output))
        formula = default.read_text(encoding="utf-8")
        assert f"/v{version}/kinko-{version}-darwin-arm64.tar.gz" in formula
        assert output.read_text(encoding="utf-8") == formula
        print("Development task isolation, argument forwarding, export and tap formula passed")


if __name__ == "__main__":
    main()
