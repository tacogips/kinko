"""Check password-input parity on the compiled helper and private terminals."""

import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

TESTS = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(TESTS))
from oracle import ORACLE, Root, build


VECTORS = TESTS / "vectors" / "input" / "password_change.json"


def credential_vectors(probe, compare_oracle):
    count = 0
    for row in json.loads(VECTORS.read_text(encoding="utf-8")):
        if row.get("posix") and os.name != "posix":
            continue
        args = ["password", "change", *row["options"]]
        expected = (row["code"], b"", row["stderr"].encode())
        programs = [probe, ORACLE] if compare_oracle else [probe]
        for program in programs:
            with Root() as root:
                result = root.run(program, args, stdin=bytes.fromhex(row["stdin_hex"]), timeout=5)
            assert (result.code, result.stdout, result.stderr) == expected, (row["name"], program.name)
        count += 1
    print(f"{count} password input vectors matched" + (" the Go oracle" if compare_oracle else ""))


def password_fallback_cases(probe):
    command = [probe, "prompt-secret"]
    data = b" \ts3cret \r\n"
    expected = (0, b"", b"Password: \n")
    result = subprocess.run(command, input=data, capture_output=True, timeout=5)
    assert (result.returncode, result.stdout, result.stderr) == expected, "pipe password fallback"
    with tempfile.TemporaryFile() as source:
        source.write(data)
        source.seek(0)
        result = subprocess.run(command, stdin=source, capture_output=True, timeout=5)
    assert (result.returncode, result.stdout, result.stderr) == expected, "file password fallback"
    print("2 non-terminal password fallback cases matched")


def terminal_case(probe, mode, supplied, expected_stderr, hidden, *, expected_code=0):
    import pty
    import select
    import termios

    master, slave = pty.openpty()
    try:
        state = termios.tcgetattr(slave)
        state[3] |= termios.ECHO | termios.ICANON
        state[3] &= ~termios.ECHONL
        if hidden:
            # Verify that the password read enables canonical input, CR mapping and signals.
            state[3] &= ~(termios.ICANON | termios.ISIG)
            state[0] &= ~termios.ICRNL
            state[6][termios.VERASE] = b"\x7f"
            state[6][termios.VEOF] = b"\x04"
        termios.tcsetattr(slave, termios.TCSANOW, state)
        before = termios.tcgetattr(slave)
        with subprocess.Popen([probe, mode], stdin=slave, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE) as child:
            try:
                if hidden:
                    deadline = time.monotonic() + 5
                    while True:
                        active = termios.tcgetattr(slave)
                        if not active[3] & termios.ECHO:
                            assert active[3] & termios.ICANON and active[3] & termios.ISIG
                            assert active[0] & termios.ICRNL
                            break
                        assert child.poll() is None and time.monotonic() < deadline, mode
                        time.sleep(0.005)
                assert os.write(master, supplied) == len(supplied)
                stdout, stderr = child.communicate(timeout=5)
                assert (child.returncode, stdout, stderr) == (expected_code, b"", expected_stderr), mode
                assert termios.tcgetattr(slave) == before, mode
                if hidden:
                    assert not select.select([master], [], [], 0)[0], "password appeared on the PTY"
            finally:
                if child.poll() is None:
                    child.kill()
                    child.wait(timeout=5)
    finally:
        os.close(slave)
        os.close(master)


def confirmation_with_redirected_stdin(probe):
    import pty
    import select
    import termios

    result = subprocess.run([probe, "tty-confirm"], stdin=subprocess.DEVNULL,
                            capture_output=True, timeout=5, start_new_session=True)
    assert (result.returncode, result.stdout, result.stderr) == (
        1, b"", b"interactive confirmation requires tty input (use --yes or --confirm=false)\n"
    ), "confirmation without a controlling terminal"

    # Acquire a private controlling terminal while leaving stdin redirected.
    attach_terminal = """
import fcntl
import os
import sys
import termios

fd = int(sys.argv[1])
fcntl.ioctl(fd, termios.TIOCSCTTY, 0)
os.close(fd)
os.execv(sys.argv[2], sys.argv[2:])
"""
    prompt = b"Continue? "
    for answer, code in [(b"yEs\n", 0), (b"no\n", 2)]:
        master, slave = pty.openpty()
        child = None
        try:
            # macOS waits for pending terminal output when the session leader exits.
            state = termios.tcgetattr(slave)
            state[3] = (state[3] | termios.ICANON) & ~(termios.ECHO | termios.ECHONL)
            termios.tcsetattr(slave, termios.TCSANOW, state)
            command = [sys.executable, "-B", "-c", attach_terminal, str(slave), probe, "tty-confirm"]
            child = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                     stderr=subprocess.PIPE, start_new_session=True, pass_fds=(slave,))
            assert select.select([child.stderr], [], [], 5)[0], "confirmation prompt timed out"
            assert os.read(child.stderr.fileno(), len(prompt)) == prompt, "confirmation prompt on stderr"
            assert os.write(master, answer) == len(answer)
            stdout, stderr = child.communicate(timeout=5)
            assert (child.returncode, stdout, stderr) == (code, b"", b""), answer
        finally:
            os.close(slave)
            os.close(master)
            if child is not None:
                child.stdout.close()
                child.stderr.close()
                if child.poll() is None:
                    child.kill()
                    child.wait(timeout=5)
    print("3 confirmations with redirected stdin matched")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--oracle", action="store_true", help="also require the Go oracle to match the vectors")
    args = parser.parse_args()
    path = os.environ.get("KINKO_TEST_INPUT_PROBE")
    probe = Path(path) if path else build("input_probe")
    credential_vectors(probe, args.oracle)
    password_fallback_cases(probe)
    if os.name == "posix":
        terminal_case(probe, "tty-secret", b" s3X\bcret \r", b"Password: \n", hidden=True)
        terminal_case(probe, "tty-eof", b"\x04", b"Password: \n", hidden=True)
        terminal_case(probe, "tty-confirm", b"yEs\r", b"Continue? ", hidden=False)
        terminal_case(probe, "tty-change", b" old \r new \rnew\r",
                      b"Current password: \nNew password: \nConfirm new password: \n", hidden=True)
        for mode in ["prompt-secret", "prompt-answer-secret"]:
            terminal_case(probe, mode, b" \ts3X\bcret \r", b"Password: \n", hidden=True)
            terminal_case(probe, mode, b" \t\r", b"Password: \nempty secret not allowed\n",
                          hidden=True, expected_code=1)
        print("8 private pseudo-terminal cases matched")
        confirmation_with_redirected_stdin(probe)


if __name__ == "__main__":
    main()
