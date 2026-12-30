"""Exercise process isolation without opening a keychain session."""

import hashlib
import json
import os
import shlex
import signal
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

import oracle

ROOT = Path(__file__).resolve().parents[1]


class Isolation(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="foundation-oracle-", dir=ROOT / ".raven")
        self.addCleanup(directory.cleanup)
        self.base = Path(directory.name).resolve()

    def test_build_reuses_only_valid_runner_programs(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            build_root = root / "build"
            build_root.mkdir()
            inside = build_root / "program"
            inside.touch()
            outside = root / "outside"
            outside.touch()
            env = {"ODIN_BUILD_ROOT": str(build_root), "KINKO_TEST_PROBE": str(inside)}
            with (patch.dict(os.environ, env), patch.object(oracle.subprocess, "run") as run):
                os.environ.pop("KINKO_CHECK_PROGRAM_ROOT", None)
                run.return_value.stdout = os.fsencode(inside) + b"\n"
                with patch.dict(os.environ, {"KINKO_CHECK_PROGRAM_ROOT": str(root / "nested")}):
                    self.assertEqual(oracle.build("probe"), inside.resolve())
                    run.assert_not_called()
                    self.assertEqual(oracle.build("probe", release=True), inside.resolve())
                    self.assertEqual(run.call_args.args[0][-1], "--release")
                    run.reset_mock()
                    with patch.dict(os.environ, {"KINKO_TEST_PROBE": str(outside)}):
                        self.assertEqual(oracle.build("probe"), inside.resolve())
                    run.assert_called_once()
                run.reset_mock()
                self.assertEqual(oracle.build("probe"), inside.resolve())
                run.assert_called_once()

    @unittest.skipIf(oracle.vector_mode(), "CI vector mode omits 1 live Go version check")
    def test_reference_version(self):
        with oracle.Root(self.base / "reference") as root:
            result = root.run(oracle.ORACLE, ["version"])
            self.assertEqual(result.code, 0, result.stderr)
            self.assertEqual(result.stdout.strip(), b"0.1.11")
            self.assertEqual(result.stderr, b"")
            self.assertGreater(result.peak_bytes, 0)
            self.assertGreater(result.seconds, 0)
            self.assertGreaterEqual(result.ended, result.started)

    @unittest.skipIf(oracle.vector_mode(), "CI vector mode omits 1 live Go completion check")
    def test_completion_can_receive_a_config_flag_as_a_word(self):
        with oracle.Root(self.base / "completion") as root:
            result = root.run(oracle.ORACLE, ["__complete", "--config", ""])
            self.assertEqual(result.code, 0, result.stderr)
            self.assertRegex(result.stdout, rb":\d+\n$")

    def test_clean_environment_and_managed_paths(self):
        with oracle.Root(self.base / "private") as root, patch.object(
                oracle, "_program", return_value=Path(sys.executable)):
            for name in ("HOME", "Home", "KINKO_DATA_DIR", "KINKO_CONFIG",
                         "KINKO_ORACLE_NO_KEYCHAIN", "LD_PRELOAD", "DYLD_INSERT_LIBRARIES"):
                with self.subTest(name=name), self.assertRaises(ValueError):
                    root.run(Path(sys.executable), ["unused"], env={name:"synthetic"})
            with self.assertRaises(ValueError):
                root.run(Path(sys.executable), ["--config=/elsewhere"])
            with self.assertRaises(ValueError):
                root.run(Path(sys.executable), [], at="../outside")
            with patch.object(oracle.subprocess, "Popen", wraps=subprocess.Popen) as popen:
                result = root.run(Path(sys.executable), [], at="copy", env={"EXTRA":"synthetic"})
            # Python rejects the CLI's fixed flags, but the spawned process has the exact contract.
            self.assertEqual(result.code, 2)
            argv = popen.call_args.args[0]
            self.assertEqual(argv[1:], ["--kinko-dir", str(root.path / "at/copy/data"),
                                        "--config", str(root.path / "at/copy/bootstrap.toml")])
            env = popen.call_args.kwargs["env"]
            self.assertEqual(env["KINKO_DATA_DIR"], argv[2])
            self.assertEqual(env["KINKO_CONFIG"], argv[4])
            self.assertEqual(env["EXTRA"], "synthetic")
            self.assertEqual(env["HOME"], str(oracle.REAL_HOME))
        self.assertFalse((self.base / "private").exists())

    def test_recovery_replays_captured_accounts_only(self):
        private = self.base / "ledger"
        root = oracle.Root(private)
        for parent, public in (("", "public-test-key"), ("at/copy", "another-test-key")):
            meta = private / parent / "data/vault/meta.v1.json"
            meta.parent.mkdir(parents=True)
            meta.write_text(json.dumps({"session_pub_key_b64":public}))
        paths = ["data", "at/copy/data"]
        keys = ["public-test-key", "another-test-key"]
        expected = {
            oracle.SERVICE + ":" + hashlib.sha256(
                f"kinko.session.wrap.account.v1:{private / p}:{k}".encode()).hexdigest()
            for p,k in zip(paths,keys)
        }
        with patch.object(oracle, "_delete_account") as delete:
            oracle._record_accounts(private)
            oracle.recover(private)
            self.assertEqual({call.args[0] for call in delete.call_args_list}, expected)
            kept = self.base / "retained"
            root.close(keep=kept)
            self.assertEqual(set((kept / "accounts.txt").read_text().splitlines()), expected)
        self.assertFalse(private.exists())

    def test_invalid_metadata_preserves_recorded_accounts_for_cleanup(self):
        for kind in ("directory", "unreadable"):
            with self.subTest(kind=kind):
                private = self.base / kind
                with (patch.object(oracle, "_delete_account") as delete,
                      patch.object(oracle, "_program", return_value=Path(sys.executable)),
                      oracle.Root(private) as root):
                    meta = private / "data/vault/meta.v1.json"
                    meta.parent.mkdir(parents=True)
                    meta.write_text('{"session_pub_key_b64":"public-test-key"}')
                    oracle._record_accounts(private)
                    account, = oracle._accounts(private)
                    with patch.object(Path, "read_bytes", autospec=True) as read_bytes:
                        if kind == "directory":
                            meta.unlink()
                            meta.mkdir()
                            read_bytes.side_effect = IsADirectoryError
                        else:
                            meta.chmod(0)
                            read_bytes.side_effect = PermissionError
                        self.assertEqual(root.run(Path(sys.executable), []).code, 2)
                        meta.parent.chmod(0o500)
                        root.close()
                        if kind == "directory":
                            read_bytes.assert_not_called()
                        else:
                            self.assertEqual(read_bytes.call_count, 2)
                delete.assert_called_once_with(account)
                self.assertFalse(private.exists())

    def test_close_recovers_even_when_recording_fails(self):
        private = self.base / "recording-failure"
        root = oracle.Root(private)
        with (patch.object(oracle, "_record_accounts", side_effect=ValueError("invalid metadata root")),
              patch.object(oracle, "recover", wraps=oracle.recover) as recover):
            with self.assertRaisesRegex(ValueError, "invalid metadata root"):
                root.close()
            recover.assert_called_once_with(private)
            self.assertTrue(private.is_dir())
        root.close()

    def test_refuses_existing_and_nonbuild_programs(self):
        with self.assertRaises(FileExistsError):
            oracle.Root(self.base)
        with oracle.Root(self.base / "temporary") as root, self.assertRaises(ValueError):
            root.run(Path(sys.executable), [])

    def fake_program(self, name, source):
        file = self.base / name
        file.write_text("#!/bin/sh\n" + source + "\n")
        file.chmod(0o700)
        return file

    def test_unguarded_oracle_retries_failures(self):
        guard, binary = self.base / "guard", self.base / "binary"
        self.addCleanup(oracle.unguarded_oracle.cache_clear)
        with patch.multiple(oracle, ORACLE=guard, ORACLE_BIN=binary):
            for source, error in ((None, FileNotFoundError), ("exit 97", RuntimeError),
                                  ("exit 0", FileNotFoundError)):
                if source is not None:
                    self.fake_program(guard.name, source)
                for _ in range(2):
                    oracle.unguarded_oracle.cache_clear()
                    for _ in range(2):
                        with self.assertRaises(error):
                            oracle.unguarded_oracle()

    def test_unguarded_oracle_caches_success_and_root_controls_home(self):
        log = self.base / "guard-calls"
        guard = self.fake_program("guard", f'printf "%s\\n" "$5" >> {shlex.quote(str(log))}')
        binary = self.fake_program("binary", 'test "$5" = version && printf "%s" "$HOME"')
        oracle.unguarded_oracle.cache_clear()
        self.addCleanup(oracle.unguarded_oracle.cache_clear)
        with patch.multiple(oracle, ORACLE=guard, ORACLE_BIN=binary):
            self.assertEqual(oracle.unguarded_oracle(), binary)
            self.assertEqual(oracle.unguarded_oracle(), binary)
            self.assertEqual(log.read_text(), "version\n")
            with oracle.Root(self.base / "root") as root:
                result = root.run(binary, ["version"], poll=0.0005)
                self.assertEqual(result.code, 0)
                self.assertEqual(os.fsdecode(result.stdout), str(oracle.REAL_HOME))
                with self.assertRaisesRegex(ValueError, "reserved environment variable"):
                    root.run(binary, ["version"], env={"HOME": str(self.base)})

    def test_collect_measures_touched_memory_and_cpu(self):
        size = 32 * 1024 * 1024
        code = f"data = bytearray({size}); data[::4096] = bytes([1]) * ({size} // 4096)"
        with subprocess.Popen([sys.executable, "-c", code]) as child:
            usage = oracle._collect(child, time.monotonic() + 10, poll=0.0005)
            self.assertEqual(child.returncode, 0)
        self.assertGreaterEqual(usage.peak_bytes, size)
        self.assertGreater(usage.cpu_seconds, 0)
        if sys.platform == "darwin":
            self.assertGreaterEqual(usage.footprint_bytes, size)
        else:
            self.assertEqual(usage.footprint_bytes, 0)

    def test_collect_uses_wait4_without_macos_call(self):
        with (patch.object(oracle, "_proc_pid_rusage", return_value=None),
              subprocess.Popen([sys.executable, "-c", "pass"]) as child):
            usage = oracle._collect(child, time.monotonic() + 10)
            self.assertEqual(child.returncode, 0)
        self.assertEqual(usage.footprint_bytes, 0)
        self.assertGreater(usage.cpu_seconds, 0)

    def test_root_returns_cpu_and_footprint_from_collect(self):
        binary = self.fake_program("binary", "exit 0")
        collect = oracle._collect
        with (patch.multiple(oracle, ORACLE=self.base / "unavailable", ORACLE_BIN=binary),
              patch.object(oracle, "_collect", wraps=collect) as measured,
              oracle.Root(self.base / "root") as root):
            result = root.run(binary, ["version"], poll=0.001)
        self.assertEqual(measured.call_args.args[2], 0.001)
        self.assertGreater(result.cpu_seconds, 0)
        self.assertEqual(result.footprint_bytes > 0, sys.platform == "darwin")

    def test_collect_timeout_reaps_process(self):
        with subprocess.Popen([sys.executable, "-c", "import time; time.sleep(30)"]) as child:
            with self.assertRaises(subprocess.TimeoutExpired):
                oracle._collect(child, time.monotonic() + 0.03)
            self.assertEqual(child.returncode, -signal.SIGKILL)
            with self.assertRaises(ChildProcessError):
                os.waitpid(child.pid, os.WNOHANG)

    @unittest.skipUnless(hasattr(os, "wait4"), "POSIX wait4")
    def test_timeout_reaps_process(self):
        with subprocess.Popen([sys.executable, "-c", "import time; time.sleep(30)"]) as child:
            with self.assertRaises(subprocess.TimeoutExpired):
                oracle._reap(child, oracle.time.monotonic() + 0.03)
            self.assertLess(child.returncode, 0)
            with self.assertRaises(ChildProcessError):
                os.waitpid(child.pid, os.WNOHANG)


if __name__ == "__main__":
    unittest.main(verbosity=2)
