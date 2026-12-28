"""Mount only fixture images and check that every attachment has been removed."""

import os
from pathlib import Path
import plistlib
import shutil
import signal
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import oracle

HDIUTIL = "/usr/bin/hdiutil"
PASSWORD = b"folder-fixture-password\n"
EXCHANGE = b"folder image interchange\n"


def own_images(root: Path):
    info = subprocess.run([HDIUTIL, "info", "-plist"], check=True, capture_output=True, timeout=20)
    for image in plistlib.loads(info.stdout).get("images", []):
        path = image.get("image-path")
        if path and Path(path).resolve().is_relative_to(root):
            yield image


def detach_owned(root: Path):
    for image in own_images(root):
        devices = [entry["dev-entry"] for entry in image["system-entities"] if "dev-entry" in entry]
        if not devices:
            raise RuntimeError("a fixture image has no detach device")
        # The first entity is the whole image device, before its partitions.
        subprocess.run([HDIUTIL, "detach", devices[0]], check=True, capture_output=True, timeout=30)
    if list(own_images(root)):
        raise RuntimeError("a fixture image is still attached")


def terminate_group(child):
    try:
        os.killpg(child.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    child.wait()


def native(*args):
    with subprocess.Popen([os.environ["KINKO_TEST_HDIUTIL_TEST"], *args], process_group=0) as child:
        try:
            code = child.wait(timeout=120)
        except BaseException:
            terminate_group(child)
            raise
        if code:
            raise RuntimeError(f"native image check exited {code}")


def go(root, args, stdin=b""):
    result = root.run(oracle.ORACLE, args, stdin=stdin, env={"KINKO_KEYCHAIN_PREFLIGHT": "off"})
    if result.code:
        raise RuntimeError(f"oracle {args} exited {result.code}: {result.stderr.decode(errors='replace')}")


def read_through_oracle(root):
    path = root.path
    work, data, config = (path / name for name in ("work", "data", "bootstrap.toml"))
    env = oracle._child_env(path / "tmp", data, config, {"KINKO_KEYCHAIN_PREFLIGHT": "off"})
    argv = [str(oracle.ORACLE), "--kinko-dir", str(data), "--config", str(config), "folder", "unlock", "private"]
    marker = work / "private/interchange.txt"
    with subprocess.Popen(argv, cwd=work, env=env, stdin=subprocess.DEVNULL,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, process_group=0) as child:
        try:
            deadline = time.monotonic() + 30
            while not marker.is_file() and child.poll() is None and time.monotonic() < deadline:
                time.sleep(0.03)
            if not marker.is_file() or marker.read_bytes() != EXCHANGE:
                raise RuntimeError("oracle did not read the fixture bytes through the mounted image")
            child.terminate()
            output, error = child.communicate(timeout=20)
            if child.returncode or b"folder locked: private\n" not in output:
                raise RuntimeError(f"oracle failed to release its mount: {error.decode(errors='replace')}")
        except BaseException:
            terminate_group(child)
            raise
    if list(own_images(path)):
        raise RuntimeError("oracle left its fixture image attached")


def exchange(parent):
    for direction in ("consume", "publish"):
        root = oracle.Root(parent / direction)
        try:
            go(root, ["init"], PASSWORD * 2)
            if direction == "consume":
                go(root, ["unlock", "--permanent"], PASSWORD)
                go(root, ["folder", "add", "private"])
            native(root.path, direction)
            go(root, ["unlock", "--permanent"], PASSWORD)
            read_through_oracle(root)
            go(root, ["folder", "remove", "--yes", "private"])
            go(root, ["lock"])
        finally:
            # Root.close deletes the tree, so keep it when detaching fails.
            detach_owned(root.path)
            root.close()
    print("Go and Odin each mounted the other implementation's temporary image")


def main():
    if sys.platform != "darwin":
        print("Skipped the temporary image test on a platform without hdiutil")
        return 0
    root = Path(tempfile.mkdtemp(prefix="kinko-folder-image-")).resolve()
    try:
        native(root)
        if oracle.vector_mode():
            oracle.omitted_live(2, "folder image interchange comparisons")
        else:
            exchange(root)
    finally:
        try:
            detach_owned(root)
        except Exception:
            print(f"Preserved image test root for cleanup: {root}", file=sys.stderr)
            raise
        else:
            # Retry temporary account cleanup if a first detach failed during exchange.
            for ledger in root.glob("*/accounts.txt"):
                oracle.recover(ledger.parent)
            shutil.rmtree(root)
    return 0


if __name__ == "__main__":
    sys.exit(main())
