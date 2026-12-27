"""A timed-out checker must not leave its server running."""
import os
import sys
import time
import unittest
from pathlib import Path
from unittest.mock import patch

import _port_base_common as common


class HarnessTest(unittest.TestCase):
    def test_exit_and_output(self):
        with common.Harness("status") as h:
            cmd = [sys.executable, "-c", "import sys; print('error', file=sys.stderr); sys.exit(7)"]
            self.assertEqual(h.run_to_log(cmd), 7)
            self.assertEqual(h.log_text().strip(), "error")
            with self.assertRaises(common.TestFailure) as failure:
                h.run([sys.executable, "-c", "raise SystemExit(7)"])
            self.assertEqual(failure.exception.code, 7)

    @unittest.skipUnless(os.name == "posix", "POSIX process groups")
    def test_timeout_releases_descendant_lock(self):
        import fcntl

        child = """
import fcntl, sys, time
with open(sys.argv[1], 'w') as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    lock.write('ready')
    lock.flush()
    time.sleep(15)
"""
        parent = """
import subprocess, sys
subprocess.run([sys.executable, '-c', sys.argv[1], sys.argv[2]], check=True)
"""
        with common.Harness("timeout") as h, patch.object(common, "CMD_TIMEOUT", 2):
            for run in (h.run, h.run_to_log):
                with self.subTest(mode=run.__name__):
                    lock = Path(h.path(run.__name__))
                    with self.assertRaisesRegex(common.TestFailure, "timed out"):
                        run([sys.executable, "-c", parent, child, str(lock)])
                    with lock.open() as stream:
                        self.assertEqual(stream.read(), "ready")
                        deadline = time.monotonic() + 2
                        while True:
                            try:
                                fcntl.flock(stream, fcntl.LOCK_EX | fcntl.LOCK_NB)
                                break
                            except BlockingIOError:
                                if time.monotonic() >= deadline:
                                    self.fail("server still owns lock after timeout")
                                time.sleep(0.02)


if __name__ == "__main__":
    unittest.main()
