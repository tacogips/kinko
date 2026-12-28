"""Exercise process streams with actual descriptors using the test helper."""

import os
import signal
import subprocess
import tempfile
import unittest

PROGRAM = os.environ["KINKO_TEST_FOUNDATION_STREAMS"]


class Pipes(unittest.TestCase):
    def run_helper(self, *args, **kwargs):
        return subprocess.run([PROGRAM, *args], timeout=10, **kwargs)

    def test_read_from_closed_pipe_and_file(self):
        content = b"alpha\n" * 4000
        received = self.run_helper("read", input=content, capture_output=True)
        self.assertEqual(received.returncode, 0, received.stderr)
        self.assertEqual(received.stdout, content)
        received = self.run_helper("read", input=b"", capture_output=True)
        self.assertEqual((received.returncode, received.stdout, received.stderr), (0, b"", b""))
        with tempfile.TemporaryFile() as source:
            source.write(content)
            source.seek(0)
            received = self.run_helper("read", stdin=source, capture_output=True)
            self.assertEqual((received.returncode, received.stdout, received.stderr), (0, content, b""))
        with open(os.devnull, "rb") as null:
            received = self.run_helper("read", stdin=null, capture_output=True)
            self.assertEqual((received.returncode, received.stdout, received.stderr), (0, b"", b""))

    @unittest.skipUnless(os.name == "posix", "POSIX signal and descriptor numbers")
    def test_sigpipe_default_ignored_and_blocked_on_standard_output(self):
        for fd in (1, 2):
            for mode in ("default", "ignore", "blocked", "quiet"):
                with self.subTest(fd=fd, mode=mode):
                    reader, writer = os.pipe()
                    os.close(reader)
                    try:
                        target = {"stdout" if fd == 1 else "stderr":writer}
                        result = self.run_helper("write", str(fd), mode, "1", **target)
                    finally:
                        os.close(writer)
                    self.assertEqual(result.returncode, 0 if mode == "quiet" else -signal.SIGPIPE)

    @unittest.skipUnless(os.name == "posix", "POSIX broken pipe text")
    def test_other_descriptor_reports_error(self):
        result = self.run_helper("write", "3", "default", "1", capture_output=True)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stderr, b"write other: broken pipe\n")

    @unittest.skipUnless(os.name == "posix", "POSIX nonblocking descriptors")
    def test_nonblocking_read_and_short_writes(self):
        reader, writer = os.pipe()
        os.set_blocking(reader, False)
        os.set_blocking(writer, False)
        message = b"x" * (1 << 20)
        try:
            with subprocess.Popen([PROGRAM, "read"], stdin=reader,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE) as consumer:
                with subprocess.Popen([PROGRAM, "write", "1", "default", str(len(message))],
                                      stdout=writer, stderr=subprocess.PIPE) as producer:
                    os.close(writer)
                    writer = -1
                    try:
                        stdout, read_error = consumer.communicate(timeout=10)
                        _, write_error = producer.communicate(timeout=10)
                    finally:
                        for child in (producer, consumer):
                            if child.poll() is None:
                                child.kill()
                        for child in (producer, consumer):
                            child.wait()
                    self.assertEqual((producer.returncode, write_error), (0, b""))
                    self.assertEqual((consumer.returncode, read_error), (0, b""))
                    self.assertEqual(stdout, message)
        finally:
            os.close(reader)
            if writer != -1:
                os.close(writer)


if __name__ == "__main__":
    unittest.main()
