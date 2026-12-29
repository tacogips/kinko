"""Exercise the loopback race harness when revoke hits a live mutation lock."""

from pathlib import Path
import sys
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import MagicMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))

import iroh_loopback as loopback


def revoke_result(code, *, stdout=b"", stderr=b"", log=None):
    command = MagicMock()
    command.__enter__.return_value.finish.return_value = SimpleNamespace(
        code=code, stdout=stdout, stderr=stderr,
    )
    if log is not None:
        command.__enter__.return_value.logs = [SimpleNamespace(name=log)]
    return command


class RevokeRetryTests(unittest.TestCase):
    def setUp(self):
        self.pair = SimpleNamespace(sender=object(), binary=object())

    def test_retries_busy_and_uses_successful_revoke_timestamp(self):
        with TemporaryDirectory() as directory:
            revoked = Path(directory) / "revoked"
            revoked.write_bytes(b'Revoked peer "laptop".\n')
            busy = revoke_result(12, stderr=b"Vault mutation in progress.\n")
            success = revoke_result(0, stdout=revoked.read_bytes(), log=revoked)
            with patch.object(loopback, "Command", side_effect=[busy, success]) as command:
                timestamp, retries = loopback.revoke_during_send(self.pair)
            self.assertEqual(timestamp, revoked.stat().st_mtime_ns)
            self.assertEqual(retries, 1)
            self.assertEqual(command.call_count, 2)

    def test_other_failures_are_not_retried(self):
        failures = [
            revoke_result(12, stderr=b"The vault is busy. Nothing was changed.\n"),
            revoke_result(11, stderr=b"Vault mutation in progress.\n"),
            revoke_result(0, stderr=b'Revoked peer "laptop".\n'),
        ]
        for failure in failures:
            with self.subTest(failure=failure), patch.object(loopback, "Command", return_value=failure) as command:
                with self.assertRaises(AssertionError):
                    loopback.revoke_during_send(self.pair)
                command.assert_called_once()

    def test_retry_deadline(self):
        busy = revoke_result(12, stderr=b"Vault mutation in progress.\n")
        clock = SimpleNamespace(monotonic=MagicMock(side_effect=[0, 1, 10]))
        with patch.object(loopback, "time", clock), patch.object(loopback, "Command", return_value=busy) as command:
            with self.assertRaisesRegex(AssertionError, "did not acquire the mutation lock"):
                loopback.revoke_during_send(self.pair)
            command.assert_called_once()


if __name__ == "__main__":
    unittest.main()
