"""Check replay exit handling and require the reported native mutants to fail."""

from contextlib import redirect_stdout
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "scripts"))
from package_checks import CheckError, change, private_tree, require, run

TRACE = ROOT / "tests/regression/session_admin.itf.json"


def expect_infrastructure_failure(binary, trace, env, diagnostic):
    log = io.StringIO()
    try:
        with redirect_stdout(log):
            run([binary, trace], env=env, expect="replay")
    except CheckError as exc:
        require("expected replay, got exit 2:" in str(exc), str(exc))
    else:
        raise CheckError(f"the package runner accepted {diagnostic} as a state mismatch")
    finally:
        print(log.getvalue(), end="", flush=True)
    require(diagnostic in log.getvalue(), f"replay did not report {diagnostic}")
    print("The package runner rejected the infrastructure failure (exit 2).", flush=True)


def replay_exit_regressions():
    binary = Path(os.environ["KINKO_TEST_SESSION_ADMIN"])
    env = dict(os.environ)
    env.pop("KINKO_REPLAY_COVERAGE", None)
    with tempfile.TemporaryDirectory(prefix="admin-replay-exits-", dir=env["RAVEN_RUN_DIR"]) as work:
        directory = Path(work)
        doc = json.loads(TRACE.read_text(encoding="utf-8"))
        initial = directory / "initial-state.itf.json"
        initial.write_text(json.dumps(dict(doc, states=doc["states"][:1])), encoding="utf-8")
        run([binary, initial], env=env)
        # A regular file cannot serve as a parent directory for a replay vault.
        blocked = directory / "not-a-directory"
        blocked.touch()
        expect_infrastructure_failure(
            binary, TRACE, dict(env, TMPDIR=str(blocked), TMP=str(blocked), TEMP=str(blocked)),
            "could not initialize replay vault",
        )
        invalid = directory / "invalid-json.itf.json"
        invalid.write_text('{"states":', encoding="utf-8")
        expect_infrastructure_failure(binary, invalid, env, "could not parse trace")
        doc["states"][-1]["op"] = "unknown-operation"
        malformed = directory / "invalid-action.itf.json"
        malformed.write_text(json.dumps(doc), encoding="utf-8")
        expect_infrastructure_failure(binary, malformed, env, "invalid trace state")
        expect_infrastructure_failure(
            binary, initial, dict(env, KINKO_REPLAY_COVERAGE="1"), "replay coverage incomplete",
        )


def native_mutant(label, file, edits, expected):
    with private_tree(ROOT) as private:
        for find, replace in edits:
            change(private, [private / file], {"find": find, "replace": replace})
        # Resolve the parity package's relative imports within the mutant tree.
        parity = private / "tests/parity"
        parity.unlink()
        parity.mkdir()
        shutil.copytree(ROOT / "tests/parity/admin", parity / "admin")
        binary = private / ("admin_mutant.exe" if os.name == "nt" else "admin_mutant")
        names = ",".join(f"parity_admin.{name}" for name in expected)
        cmd = ["odin", "test", "tests/parity/admin", "-o:none", "-vet",
               "-ignore-unknown-attributes", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
               f"-define:ODIN_TEST_NAMES={names}", f"-out:{binary}"]
        print(f"Running {label} against {names}", flush=True)
        result = subprocess.run(cmd, cwd=private, text=True, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, timeout=120)
        print(result.stdout, end="", flush=True)
        print(f"exit {result.returncode}", flush=True)
        require(result.returncode == 1, f"{label} did not exit 1")
        lines = [line.strip().split(maxsplit=2) for line in result.stdout.splitlines()]
        for name, diagnostic in expected.items():
            require(any(fields[:2] == ["-", f"parity_admin.{name}"] for fields in lines)
                    and diagnostic in result.stdout, f"{label} did not fail {name} as expected")


def main():
    replay_exit_regressions()
    config_calls = (
        "vault.load_config(h.env.sys, dir, &dek, h.backing)",
        "vault.load_config(sys, dir, &dek, h.backing)",
        "vault.save_config(sys, dir, &dek, &config, h.backing)",
    )
    native_mutant(
        "config backing bypass", "src/admin/config.odin",
        [(call, call.replace("h.backing", "context.allocator")) for call in config_calls],
        {"TestAdminWipesConfigShowOnHostBacking": "config show did not load sensitive values",
         "TestAdminWipesConfigSetOnHostBacking": "config set did not allocate save plaintext"},
    )
    guard = "if err := require_mount_guard(h); err.kind != .None do return err"
    native_mutant(
        "init rejecting implicit directories and normal preflight", "src/admin/lifecycle.odin",
        [(guard, guard + '\n\tmode := h.rt.opts.keychain_preflight\n'
          '\tif !h.rt.opts.data_dir_explicit || mode == "" || mode == "required" {\n'
          '\t\treturn fault.fixed(1, "init preflight mutant refused")\n\t}')],
        {"TestRunInit_WithForceSucceeds": "init preflight mutant refused",
         "TestRunInit_WritesConfigWhenNoneExists": "init preflight mutant refused",
         "TestRunInit_KeychainPreflightOffSkipsCheck": "init preflight mutant refused"},
    )


if __name__ == "__main__":
    main()
