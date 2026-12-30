"""Exercise the scenario and benchmark drivers with real foreground child processes."""

from contextlib import redirect_stderr, redirect_stdout
from copy import deepcopy
from datetime import datetime, timedelta, timezone
import importlib.util
import io
import json
import os
from pathlib import Path
import signal
import tempfile
import unittest
from unittest.mock import patch

import differential as runner
import oracle


bench_spec = importlib.util.spec_from_file_location("kinko_bench", oracle.ROOT / "scripts/bench.py")
bench = importlib.util.module_from_spec(bench_spec)
bench_spec.loader.exec_module(bench)
SCENARIOS = oracle.ROOT / "tests/scenarios/harness"

FAKE = r"""#!/usr/bin/env python3
import base64
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import time
import zipfile

program = Path(sys.argv[0]).name
odin = program == "odin-fixture"
base = Path(sys.argv[2])
config = Path(sys.argv[4])
assert sys.argv[1:5:2] == ["--kinko-dir", "--config"]
assert str(base) == os.environ["KINKO_DATA_DIR"]
assert str(config) == os.environ["KINKO_CONFIG"]
root = base.parent.parent.parent if base.parent.parent.name == "at" else base.parent
assert Path.cwd() == root / "work"
assert Path(os.environ["TMPDIR"]) == root / "tmp"
args = sys.argv[5:]
if args[:3] == ["--profile", "folder", "--path=."]:
    args = args[3:]
action, *args = args or ["internal"]
mutation = os.environ.get("MUTATION", "") if odin else ""

def write(path, contents):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    path.write_bytes(contents)
    path.chmod(0o600)

def archive():
    names = ["kinko-backup/manifest.json", "kinko-backup/notes.txt", "kinko-backup/other.txt"]
    if mutation == "archive-order":
        names.reverse()
    date = (2000, 1, 1, 0, 0, 0) if mutation == "time" else time.gmtime()[:6]
    with zipfile.ZipFile("test.zip", "w") as out:
        for name in names:
            value = b"plain"
            if name.endswith("manifest.json"):
                stamp = datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")
                value = json.dumps({"created_at_utc": stamp}).encode()
            elif name.endswith("notes.txt") and (mutation == "archive" or action == "rewrite-archive" and odin):
                value = b"alter"
            out.writestr(zipfile.ZipInfo(name, date), value)
    if mutation == "local-header":
        path = Path("test.zip")
        data = bytearray(path.read_bytes())
        data[6] ^= 2
        path.write_bytes(data)

if action == "produce":
    written = Path("written")
    if mutation == "link":
        written.symlink_to("fixture")
    else:
        write(written, b"ABce\n" if mutation == "byte" else b"ABcd\n")
        if mutation == "mode":
            written.chmod(0o644)
    if mutation == "link-target":
        Path("tracking").symlink_to("written")
    else:
        Path("tracking").symlink_to("fixture")
    print("operator-fixture-secret " + str(root) + (" edited" if mutation == "message" else ""))
    if mutation == "exit":
        sys.exit(8)
elif action == "consume":
    assert sys.stdin.buffer.read() == b""
    assert Path("written").read_bytes() == b"ABcd\n"
    assert (root / "work/fixture").read_bytes() == b"old time: 1980-01-02T03:04:05Z\n"
    assert base == root / "at/copy/data"
    assert os.environ["CHILD_MARKER"] == "step literal {untouched}"
    assert Path(os.environ["KINKO_BWS_BIN"]).is_symlink()
    output = subprocess.check_output([os.environ["KINKO_BWS_BIN"], "stub"])
    sys.stdout.buffer.write(output)
elif action == "save":
    value = "folder-" + ("odinform" if odin else "gorecord")
    (base / "folders" / value).mkdir(mode=0o700, parents=True)
    write(Path("saved"), ("saved " + value).encode())
    print(value)
    print("warning: archive-id-" + ("odinform" if odin else "gorecord"), file=sys.stderr)
elif action == "reuse":
    assert args[0].startswith("folder-") and (root / "data/folders" / args[0]).is_dir()
    assert args[1].startswith("archive-id-")
    assert sys.stdin.read().strip() == args[1]
    assert os.environ["CAPTURED"] == args[0]
    assert Path("alias-" + args[0]).read_text() == socket.gethostname() + " {ordinary}\n"
    print(args[0], args[1])
elif action in ("archive", "rewrite-archive"):
    archive()
elif action == "write-plain":
    write(Path(args[0]), b"plain bytes\n")
elif action == "folder" and args in (["add", "image"], ["status", "image"]):
    image = base / "folders/fixture-folder/macos.sparsebundle"
    if args[0] == "add":
        content = b"new" if odin else b"old"
        if mutation == "band-length":
            content += b"!"
        write(image / "bands/0", content)
        write(image / "token", b"encrcdsa" + content)
        write(image / "Info.plist", b"changed plist" if mutation == "plist" else b"fixed plist")
    elif mutation == "band-rewrite":
        write(image / "bands/0", b"bad")
elif action in ("folder", "sync", "config"):
    ciphertext = "AQIDBA==" if mutation == "config-length" else "AQID"
    write(base / "vault/config.v1.bin",
          json.dumps({"nonce_b64": "AQID", "ciphertext_b64": ciphertext}).encode())
elif action in ("backup", "restore"):
    config_entry = "kinko-backup/vault/config.v1.bin"
    blob = base / "vault/config.v1.bin"
    if action == "backup":
        with zipfile.ZipFile("test.zip", "w") as out:
            out.writestr(zipfile.ZipInfo(config_entry, time.gmtime()[:6]), blob.read_bytes())
    else:
        with zipfile.ZipFile("test.zip") as src:
            write(blob, src.read(config_entry))
elif action == "policy":
    write(Path("policy"), b"candidate" if odin else b"reference")
    if odin:
        write(Path("extra"), b"new file")
        print("alternate")
        print("new warning", file=sys.stderr)
        sys.exit(7)
    if args:
        write(Path(args[0]), b"reference location\n")
    write(Path("obsolete"), b"removed by Odin")
    print("baseline")
elif action == "describe":
    print(Path("policy").read_text())
elif action == "reconcile":
    write(Path("policy"), b"settled")
    Path("extra").unlink(missing_ok=True)
    Path("obsolete").unlink(missing_ok=True)
elif action in ("metadata", "init", "explosion"):
    if args == ["abort"]:
        sys.exit(0)
    meta = base / "vault/meta.v1.json"
    if action == "explosion":
        meta.unlink()
        sys.exit(0)
    key = base64.b64encode(b"P" * 32).decode()
    machine_id = "b" * 16 if odin else "a" * 16
    write(meta, json.dumps({"session_pub_key_b64": key, "machine_id": machine_id}).encode())
    if action == "metadata":
        sys.exit(int(args[0]))
elif action == "file-mask":
    time_value = datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")
    write(Path("dynamic"), ("generated " + time_value + " " + ("abcd" if odin else "dead")).encode())
    print("generated " + time_value)
    print("bytes: " + ("AQID" if odin else "BAUG"), file=sys.stderr)
elif action == "bench":
    assert Path("generated").read_text() == "prefix\n0:0\n0:1\n1:0\n1:1\n"
    assert Path("state").read_text() == "initial"
    assert not Path("new").exists()
    write(Path("state"), b"changed")
    write(Path("new"), b"count me\n")
    with Path("calls").open("ab") as calls:
        calls.write(b"call\n")
elif action == "internal":
    print("load-10\t15")
    print("load-1000\t31")
else:
    sys.exit(88)
"""

HELPER = """#!/usr/bin/env python3
import sys
assert sys.argv[0].endswith("/bin/stub-success")
print("linked fake bws")
"""


class FakeTests(unittest.TestCase):
    def setUp(self):
        build = Path(self.enterContext(tempfile.TemporaryDirectory(prefix="kinko-harness-fakes-"))).resolve()
        self.go = build / "go-fixture"
        self.odin = build / "odin-fixture"
        self.helper = build / "helper"
        for path, text in ((self.go, FAKE), (self.odin, FAKE), (self.helper, HELPER)):
            path.write_text(text)
            path.chmod(0o700)
        self.enterContext(patch.dict(os.environ, {"ODIN_BUILD_ROOT": str(build)}))
        self.enterContext(patch.object(oracle, "ORACLE", self.go))
        self.enterContext(patch.object(oracle, "ORACLE_BIN", self.go))
        self.deleted = self.enterContext(patch.object(oracle, "_delete_account"))
        self.requirements = []

    def programs(self, name):
        self.requirements.append(name)
        return {"kinko": self.odin, "fake_bws": self.helper, "bench_fake": self.odin}[name]

    def run_case(self, case, reference_only=False):
        runner.validate_scenario(case)
        return runner.run_scenario(case, self.programs, reference_only=reference_only)

    def fixture(self, mutation=""):
        return {
            "name": "fake-cross-role",
            "secrets": ["operator-fixture-secret"],
            "files": {"work/fixture": "old time: 1980-01-02T03:04:05Z\n"},
            "links": {"bin/stub-success": "fake_bws"},
            "env": {"KINKO_BWS_BIN": "{root}/bin/stub-success", "MUTATION": mutation, "CHILD_MARKER": "base"},
            "masks": {"work/fixture": ["time"]},
            "steps": [
                {"by": "a", "args": ["produce"], "exit": 0},
                {"by": "b", "args": ["consume"], "exit": 0, "at": "copy",
                 "env": {"CHILD_MARKER": "step literal {untouched}"}},
                {"remove": ["work/tracking"]},
            ],
        }

    def test_same_absolute_path_and_four_role_combinations(self):
        invoked = []
        original = oracle.Root.run

        def observe(root, program, args, **kwargs):
            invoked.append((root.path, program.name, args[0]))
            return original(root, program, args, **kwargs)

        with patch.object(oracle.Root, "run", observe):
            snapshots, counts = self.run_case(self.fixture())
        self.assertEqual(len({path for path, _, _ in invoked}), 1)
        self.assertEqual([program for _, program, _ in invoked],
                         ["go-fixture", "go-fixture", "odin-fixture", "odin-fixture",
                          "go-fixture", "odin-fixture", "odin-fixture", "go-fixture"])
        self.assertEqual(snapshots[1].stdout, b"linked fake bws\n")
        self.assertNotIn("work/tracking", snapshots[-1].tree)
        self.assertEqual(counts, {})
        self.assertIn("fake_bws", self.requirements)

    def test_reference_uses_go_in_both_roles_without_building_kinko(self):
        snapshots, _ = self.run_case(self.fixture(), reference_only=True)
        self.assertEqual(len(snapshots), 3)
        self.assertNotIn("kinko", self.requirements)

    def test_message_byte_exit_mode_type_and_link_target_mutants(self):
        for mutation, description in (
            ("message", "stdout differs"), ("byte", "file bytes differ"),
            ("exit", "exit: expected 0, got 8"), ("mode", "file mode differs"),
            ("link", "file type differs"), ("link-target", "link targets differ"),
        ):
            with self.subTest(mutation=mutation), self.assertRaisesRegex(runner.Invalid, description) as failed:
                self.run_case(self.fixture(mutation))
            self.assertNotIn("operator-fixture-secret", str(failed.exception))

    def test_fresh_encrypted_sparsebundle_preserves_size_and_detects_rewrites(self):
        case = {"name": "sparse-bundle", "steps": [
            {"by": "a", "args": ["folder", "add", "image"], "exit": 0},
            {"by": "b", "args": ["folder", "status", "image"], "exit": 0},
        ]}
        self.run_case(case)
        for mutation, diagnostic in (
            ("band-length", r"bands/0"),
            ("band-rewrite", "encrypted sparse-bundle member changed"),
            ("plist", r"Info\.plist"),
        ):
            case["env"] = {"MUTATION": mutation}
            with self.subTest(mutation=mutation), self.assertRaisesRegex(runner.Invalid, diagnostic):
                self.run_case(case)

    def test_folder_add_recognizes_global_flags_before_command(self):
        case = {"name": "sparse-bundle-global-options", "steps": [
            {"by": "a", "args": ["--profile", "folder", "--path=.", "folder", "add", "image"], "exit": 0},
            {"by": "b", "args": ["folder", "status", "image"], "exit": 0},
        ]}
        snapshots, _ = self.run_case(case)
        band = "data/folders/fixture-folder/macos.sparsebundle/bands/0"
        self.assertEqual(snapshots[-1].tree[band].content, b"<sparse-bundle:3>")

    def archive_case(self, mutation=""):
        return {"name": "fake-archive", "env": {"MUTATION": mutation},
                "steps": [{"by": "a", "args": ["archive"], "exit": 0, "archives": {"work/test.zip": "fake-pw"}},
                          {"by": "b", "args": ["describe"], "exit": 0}],
                "files": {"work/policy": "archived"}}

    def test_archive_bytes_order_header_and_dos_time_mutants(self):
        self.run_case(self.archive_case())
        for mutation, description in (
            ("archive", "archive entry bytes differ"),
            ("archive-order", "archive entry name or order differs"),
            ("local-header", "local and central archive headers disagree"),
            ("time", "DOS time outside the run"),
        ):
            with self.subTest(mutation=mutation), self.assertRaisesRegex(runner.Invalid, description):
                self.run_case(self.archive_case(mutation))

    def test_archive_comparison_survives_later_steps_and_detects_rewrite(self):
        case = self.archive_case()
        case["steps"][1]["args"] = ["rewrite-archive"]
        with self.assertRaisesRegex(runner.Invalid, "step 2: archive entry bytes differ"):
            self.run_case(case)

    def test_write_replaces_a_registered_archive_with_literal_bytes(self):
        case = self.archive_case()
        case["masks"] = {"work/test.zip": ["time"]}
        text = "corrupted archive fixture: 1980-01-02T03:04:05Z\n"
        case["steps"].insert(1, {"write": {"work/test.zip": text}})
        snapshots, _ = self.run_case(case)
        self.assertEqual(snapshots[0].tree["work/test.zip"].kind, "archive")
        self.assertEqual(snapshots[1].tree["work/test.zip"].kind, "file")
        self.assertEqual(snapshots[1].tree["work/test.zip"].content, text.encode())
        self.assertEqual(snapshots[2].tree["work/test.zip"], snapshots[1].tree["work/test.zip"])

    def test_removing_an_archive_or_its_directory_clears_registration(self):
        for target in ("work/test.zip", "work"):
            with self.subTest(target=target):
                case = self.archive_case()
                case["steps"][1:] = [{"remove": [target]},
                                     {"write": {"work/ready": "ready\n"}},
                                     {"by": "b", "args": ["write-plain", "test.zip"], "exit": 0}]
                snapshots, _ = self.run_case(case)
                self.assertNotIn("work/test.zip", snapshots[1].tree)
                self.assertEqual(snapshots[-1].tree["work/test.zip"].kind, "file")
                self.assertEqual(snapshots[-1].tree["work/test.zip"].content, b"plain bytes\n")

    def test_variable_config_comparison_follows_archive_into_alternate_directory(self):
        case = {"name": "restore-config", "env": {"MUTATION": "config-length"}, "steps": [
            {"by": "a", "args": ["folder", "add"], "exit": 0},
            {"by": "a", "args": ["backup"], "exit": 0, "archives": {"work/test.zip": "fake-pw"}},
            {"by": "b", "args": ["restore"], "at": "copy", "exit": 0},
        ]}
        for args in (["folder", "add"], ["sync", "push"]):
            with self.subTest(args=args):
                case["steps"][0]["args"] = args
                snapshots, _ = self.run_case(case)
                config = snapshots[-1].tree["at/copy/data/vault/config.v1.bin"].content
                self.assertIn(b"<config-ciphertext>", config)

        case["steps"][0]["args"] = ["config", "set"]
        with self.assertRaisesRegex(runner.Invalid, "step 1: file bytes differ: data/vault/config.v1.bin"):
            self.run_case(case)

    def test_saved_values_find_path_and_streams_and_interpolate(self):
        case = {"name": "save-name", "steps": [
            {"by": "a", "args": ["save"], "exit": 0,
             "save": {"folder": {"path": "data/folders/*"}, "archive": {"stderr": "warning: (archive-id-\\w+)\\n"}}},
            {"write": {"work/alias-{folder}": "{hostname} {ordinary}\n",
                       "work/written": "{folder} {archive} 1980-01-02T03:04:05Z\n"}},
            {"by": "b", "args": ["reuse", "{folder}", "{archive}"], "stdin": "{archive}\n",
             "env": {"CAPTURED": "{folder}"}, "exit": 0},
        ]}
        case["masks"] = {"work/written": ["time"]}
        snapshots, _ = self.run_case(case)
        self.assertEqual(snapshots[-1].stdout, b"<folder> <archive>\n")
        self.assertEqual(snapshots[0].tree["work/saved"].content, b"saved <folder>")
        self.assertIn("work/alias-<folder>", snapshots[-1].tree)
        self.assertEqual(snapshots[-1].tree["work/written"].content,
                         b"<folder> <archive> 1980-01-02T03:04:05Z\n")
        alternatives = [
            ({"folder": {"path": "data/no-match*"}}, "must match exactly once"),
            ({"folder": {"path": "**"}}, "must match exactly once"),
            ({"folder": {"stdout": "(folder)"}}, "fewer than eight"),
            ({"folder": {"stdout": "(folder-\\w+)(\\n)"}}, "exactly one capture"),
            ({"folder": {"stdout": "folder-\\w+"}}, "exactly one capture"),
            ({"folder": {"stdout": "(o)"}}, "must match exactly once"),
            ({"folder": {"stdout": "(folder-\\w+)|(never)"}}, "exactly one capture"),
            ({"folder": {"stdout": "folder(-other)?"}}, "must match exactly once"),
            ({"folder": {"stdout": "(folder-\\w+)", "path": "work/saved"}}, "exactly one source"),
            ({"root": {"stdout": "(folder-\\w+)"}}, "reserved saved name"),
            ({"hostname": {"stdout": "(folder-\\w+)"}}, "reserved saved name"),
        ]
        for save, description in alternatives:
            bad = deepcopy(case)
            bad["steps"][0]["save"] = save
            with self.subTest(save=save), self.assertRaisesRegex(runner.Invalid, description):
                self.run_case(bad)

    def test_checked_stream_and_file_masks(self):
        case = {"name": "dynamic", "files": {"work/dynamic": "generated 1980-01-02T03:04:05Z ffff"},
                "masks": {"work/dynamic": [
            "time", {"find": " ([0-9a-f]{4})$", "as": "hex"}]}, "steps": [
            {"by": "a", "args": ["file-mask"], "exit": 0, "masks": [
                "time", {"find": "bytes: (.*)", "as": "base64"}]},
        ]}
        snapshots, _ = self.run_case(case)
        self.assertEqual(snapshots[0].stdout, b"generated <time>\n")
        self.assertEqual(snapshots[0].stderr, b"bytes: <base64:3>\n")
        self.assertEqual(snapshots[0].tree["work/dynamic"].content, b"generated <time> <hex:2>")
        case["steps"][0]["masks"] = [{"find": "missing: (.*)", "as": "base64"}]
        with self.assertRaisesRegex(runner.Invalid, "stream mask found no matches"):
            self.run_case(case, reference_only=True)

    def test_machine_id_applies_to_selected_data_directory(self):
        case = {"name": "alternate-machine", "steps": [
            {"by": "a", "args": ["metadata", "0"], "at": "copy", "exit": 0},
            {"machine_id": "0123456789abcdef", "at": "copy"},
        ]}
        snapshots, _ = self.run_case(case)
        metadata = snapshots[-1].tree["at/copy/data/vault/meta.v1.json"].content
        self.assertIn(b'"machine_id": "0123456789abcdef"', metadata)
        self.assertNotIn("data/vault/meta.v1.json", snapshots[-1].tree)

    def test_machine_id_is_masked_after_metadata_is_replaced(self):
        for replacement in ([{"by": "b", "args": ["init"], "exit": 0}],
                            [{"by": "b", "args": ["explosion"], "exit": 0},
                             {"by": "a", "args": ["metadata", "0"], "exit": 0}]):
            with self.subTest(replacement=replacement):
                case = {"name": "replace-machine-id", "steps": [
                    {"by": "a", "args": ["init"], "exit": 0},
                    {"machine_id": "0123456789abcdef"},
                    {"by": "a", "args": ["init"], "at": "copy", "exit": 0},
                    {"machine_id": "fedcba9876543210", "at": "copy"},
                    *replacement,
                ]}
                snapshots, _ = self.run_case(case)
                tree = snapshots[-1].tree
                self.assertIn(b'"machine_id": "<hex:8>"', tree["data/vault/meta.v1.json"].content)
                alternate = tree["at/copy/data/vault/meta.v1.json"].content
                self.assertIn(b'"machine_id": "fedcba9876543210"', alternate)

    def test_machine_id_stays_fixed_after_aborted_commands(self):
        case = {"name": "keep-machine-id", "steps": [
            {"by": "a", "args": ["init"], "exit": 0},
            {"machine_id": "0123456789abcdef"},
            {"by": "b", "args": ["init", "abort"], "exit": 0},
            {"by": "b", "args": ["explosion", "abort"], "exit": 0},
        ]}
        snapshots, _ = self.run_case(case)
        for snapshot in snapshots[2:]:
            self.assertIn(b'"machine_id": "0123456789abcdef"', snapshot.tree["data/vault/meta.v1.json"].content)

    def policy(self):
        return {"name": "policy-change", "steps": [
            {"by": "a", "args": ["policy"], "exit": 0,
             "differs": [{"reason": "sync-run 5", "exit": 7, "stdout": "alternate\n", "stderr": "new warning\n",
                          "files": {"work/policy": {"text": "candidate"}, "work/extra": "other",
                                    "work/obsolete": "absent"}}]},
            {"by": "b", "args": ["describe"], "exit": 0,
             "differs": [{"reason": "sync-run 5", "runs": [2, 4], "stdout": "candidate\n"}]},
            {"by": "b", "args": ["reconcile"], "exit": 0,
             "differs": [{"reason": "sync-run 5", "runs": [2, 4],
                          "files": {"work/policy": "same", "work/extra": "same", "work/obsolete": "same"}}]},
        ]}

    def test_deviations_persist_and_can_be_ended_for_selected_runs(self):
        _, deviations = self.run_case(self.policy())
        self.assertEqual(deviations, {"sync-run 5": 6})
        _, deviations = self.run_case(self.policy(), reference_only=True)
        self.assertEqual(deviations, {})

    def test_stale_or_incorrect_deviations_fail(self):
        for key, value, reason, reference_only in (
            ("exit", 0, "deviation for exit equals Go", True),
            ("stdout", "baseline\n", "deviation for stdout equals Go", True),
            ("stderr", "", "deviation for stderr equals Go", True),
            ("files", {"work/policy": {"text": "reference"}}, "deviation text .* equals Go", True),
            ("files", {"work/missing": "absent"}, "deviation for .* equals Go", True),
            ("files", {"work/policy": "same"}, "no prior deviation", True),
            ("runs", [1, 3], "distinct numbers from 2 to 4", True),
            ("reason", " ", "empty deviation reason", True),
            ("stdout", "invented\n", "stdout differs", False),
            ("files", {"work/extra": {"text": "invented"}}, "specific file bytes", False),
            ("files", {"work/missing": "other"}, "present, different path", False),
            ("files", {"work/policy": "absent"}, "absent path", False),
        ):
            case = self.policy()
            delta = case["steps"][0]["differs"][0]
            delta[key] = delta[key] | value if key == "files" and not reference_only else value
            with self.subTest(key=key, value=value), self.assertRaisesRegex(runner.Invalid, reason):
                self.run_case(case, reference_only=reference_only)
        case = self.policy()
        case["steps"][0]["differs"].append({"reason": "example 2", "exit": 9})
        with self.assertRaisesRegex(runner.Invalid, "multiple deviations for exit"):
            self.run_case(case, reference_only=True)
        case["steps"].pop(2)
        case["steps"][1]["differs"][0]["files"] = {"work/policy": "other"}
        with self.assertRaisesRegex(runner.Invalid, "needs a later observing command"):
            self.run_case(case, reference_only=True)

    def test_unmentioned_differences_are_compared(self):
        case = self.policy()
        del case["steps"][0]["differs"][0]["stderr"]
        with self.assertRaisesRegex(runner.Invalid, "stderr differs"):
            self.run_case(case)

    def test_setup_and_failed_commands_record_distinct_accounts(self):
        key = "UFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFA="
        files = {"data/vault/meta.v1.json": json.dumps({"session_pub_key_b64": key})}
        case = {"name": "accounts", "keychain": True, "steps": [
            {"write": files}, {"remove": list(files)},
            {"by": "a", "args": ["metadata", "19"], "at": "copy", "exit": 0},
        ]}
        with self.assertRaisesRegex(runner.Invalid, "Go exit: expected 0, got 19"):
            self.run_case(case, reference_only=True)
        accounts = [args[0] for args, _ in self.deleted.call_args_list]
        self.assertEqual(len(set(accounts)), 2)
        self.assertTrue(all(oracle.ACCOUNT.fullmatch(account) for account in accounts))

    def test_signal_and_failed_cleanup_leave_ledger_recoverable(self):
        case = {"name": "cleanup", "steps": [{"by": "a", "args": ["metadata", "0"], "exit": 0}]}
        original = runner.Trial.command

        def signal_after_command(trial, *args):
            original(trial, *args)
            signal.raise_signal(signal.SIGTERM)

        with patch.object(runner.Trial, "command", signal_after_command), self.assertRaises(SystemExit) as sig:
            self.run_case(case, reference_only=True)
        self.assertEqual(sig.exception.code, 128 + signal.SIGTERM)
        self.deleted.assert_called_once()

        self.deleted.reset_mock()
        self.deleted.side_effect = RuntimeError("cleanup refused by test")
        stderr = io.StringIO()
        with redirect_stderr(stderr), self.assertRaisesRegex(runner.Invalid, "cleanup refused by test"):
            self.run_case(case, reference_only=True)
        retained = Path(stderr.getvalue().strip().split(" --recover ", 1)[1])
        self.addCleanup(oracle._remove_tree, retained.parent)
        ledger = (retained / "accounts.txt").read_text().splitlines()
        self.assertEqual(len(ledger), 1)
        self.deleted.assert_called_once_with(ledger[0])
        self.deleted.reset_mock(side_effect=True)
        with patch.object(runner, "private_keychain", return_value=True), redirect_stdout(io.StringIO()):
            self.assertEqual(runner.main(["--recover", str(retained)]), 0)
        self.deleted.assert_called_once_with(ledger[0])

    def test_remove_unlinks_leaf_and_rejects_link_traversal_and_escape(self):
        case = self.fixture()
        case["steps"][-1] = {"remove": ["bin/stub-success"]}
        self.run_case(case, reference_only=True)
        self.assertTrue(self.helper.exists())
        for name in ("bin/stub-success/victim", "../live", "C:/outside", "accounts.txt"):
            case["steps"][-1] = {"remove": [name]}
            with self.subTest(name=name), self.assertRaises(runner.Invalid):
                self.run_case(case, reference_only=True)

    def test_program_resolver_builds_each_named_program_once_with_release_mode(self):
        with patch.object(oracle, "build", side_effect=lambda name, release: self.programs(name)) as build:
            normal = runner.Programs()
            release = runner.Programs(release=True)
            self.assertEqual(normal("kinko"), normal("kinko"))
            self.assertEqual(normal("fake_bws"), self.helper)
            self.assertEqual(release("bench_fake"), self.odin)
            self.assertEqual([call.kwargs for call in build.call_args_list],
                             [{"release": False}, {"release": False}, {"release": True}])

    def test_benchmark_alternates_after_reset_and_counts_only_measured_lines(self):
        case = {
            "name": "fake-bench", "warmup": 2, "runs": 3,
            "files": {"work/generated": ["prefix\n", {"count": 2, "as": "i", "parts": [
                {"count": 2, "as": "j", "parts": ["{i}:{j}\n"]}]}]},
            "setup": [{"write": {"work/state": "initial"}},
                      {"write": {"work/obsolete": "remove me"}},
                      {"remove": ["work/obsolete"]}],
            "reset": ["work/state", "work/new"],
            "lines": ["work/calls"],
            "run": {"args": ["bench"], "exit": 0},
        }
        bench.validate_case(case)
        original = oracle.Root.run
        invoked = []

        def observe(root, program, args, **kwargs):
            invoked.append((root.path, program.name))
            return original(root, program, args, **kwargs)

        with patch.object(oracle.Root, "run", observe):
            measured, sizes = bench.benchmark(case, self.programs)
        self.assertEqual(len({path for path, _ in invoked}), 2)
        self.assertEqual([name for _, name in invoked], ["go-fixture", "odin-fixture"] * 5)
        self.assertEqual({label: len(result.timing["fake-bench"]) for label, result in measured.items()},
                         {"Go": 3, "Odin": 3})
        self.assertEqual(measured["Go"].line_deltas, {"work/calls": [1, 1, 1]})
        self.assertEqual(measured["Odin"].line_deltas, {"work/calls": [1, 1, 1]})
        self.assertEqual(set(sizes), {"Go", "Odin"})
        measured, _ = bench.benchmark(case, self.programs, reference_only=True, quick=True)
        self.assertEqual(len(measured["Go"].timing["fake-bench"]), 1)
        self.assertNotIn("Odin", measured)

    def test_in_process_labels_baseline_and_quick(self):
        case = {"name": "in-process", "program": "bench_fake", "go_ns": {"load-10": 10, "load-1000": 38}}
        bench.validate_case(case)
        measured, sizes = bench.benchmark(case, self.programs, quick=True)
        self.assertEqual(measured["Odin"].timing, {"load-10": [15], "load-1000": [31]})
        lines = []
        bench.report(case, measured, sizes, lines.append)
        self.assertTrue(any("1.500x Go" in line for line in lines))
        self.assertFalse(any("(slower)" in line for line in lines))
        self.assertTrue(any("recorded 38 ns, historical Go value, not measured in this run"
                            in line for line in lines))
        self.assertEqual(bench.benchmark(case, self.programs, reference_only=True), ({}, {}))
        for data in (b"load-10 12\n", b"load-10\t12\n", b"load-10\t0\n",
                     b"load-10\t12\nload-10\t34\n"):
            with self.subTest(data=data), self.assertRaises(runner.Invalid):
                bench.parse_timings(data, case["go_ns"])

    def test_benchmark_without_go_baseline(self):
        case = {"name": "odin-only", "program": "bench_fake",
                "labels": ["load-10", "load-1000"], "no_reference": "fixture has no Go equivalent"}
        bench.validate_case(case)
        measured, sizes = bench.benchmark(case, self.programs, quick=True)
        lines = []
        bench.report(case, measured, sizes, lines.append)
        self.assertEqual(set(measured["Odin"].timing), set(case["labels"]))
        self.assertIn(case["no_reference"], "\n".join(lines))
        self.assertNotIn("x Go", "\n".join(lines))

    def test_rejects_invalid_benchmark_baselines(self):
        base = {"name": "odin-only", "program": "bench_fake"}
        valid = {"labels": ["sample"], "no_reference": "no Go sample"}
        for fields in ({}, {"labels": ["sample"]}, {"no_reference": "no Go sample"},
                       dict(valid, go_ns={"sample": 1}), dict(valid, labels=[]),
                       dict(valid, labels=["sample", "sample"]), dict(valid, labels="sample"),
                       dict(valid, labels=[123]), dict(valid, labels=[""]),
                       dict(valid, labels=["bad\tlabel"]), dict(valid, no_reference=""),
                       dict(valid, no_reference="   "), dict(valid, no_reference=12)):
            with self.subTest(fields=fields), self.assertRaises(runner.Invalid):
                bench.validate_case(dict(base, **fields))
        for field, value in valid.items():
            with self.subTest(field=field), self.assertRaises(runner.Invalid):
                bench.validate_case({"name": "command", "run": {"args": ["status"], "exit": 0},
                                     field: value})

    def test_benchmark_timeout_reaches_setup_and_measurement(self):
        case = {"name": "bench-timeout", "timeout": 1800,
                "setup": [{"args": ["write-plain", "setup"], "exit": 0}],
                "run": {"args": ["write-plain", "measured"], "exit": 0}}
        bench.validate_case(case)
        original = oracle.Root.run
        invoked = []

        def observe(root, program, args, **kwargs):
            invoked.append((args[-1], kwargs["timeout"]))
            return original(root, program, args, **kwargs)

        with patch.object(oracle.Root, "run", observe):
            bench.benchmark(case, self.programs, reference_only=True, quick=True)
            del case["timeout"]
            bench.benchmark(case, self.programs, reference_only=True, quick=True)
        self.assertEqual(invoked, [("setup", 1800), ("measured", 1800),
                                   ("setup", oracle.DEFAULT_TIMEOUT), ("measured", oracle.DEFAULT_TIMEOUT)])

    def test_fake_startup_runs_independently_of_oracle(self):
        self.helper.write_text("""#!/usr/bin/env python3
import os
import sys
assert sys.argv[1:] == ["--version"]
assert os.environ["BWS_ACCESS_TOKEN"] == "fixture-kinko-token"
print("bws 2.0.0", end="")
""")
        case = {"name": "startup", "startup": "fake_bws", "warmup": 1, "runs": 2}
        bench.validate_case(case)
        measured, sizes = bench.benchmark(case, self.programs, reference_only=True)
        self.assertEqual(self.requirements, ["fake_bws"])
        self.assertEqual(len(measured["fake_bws"].timing["startup"]), 2)
        self.assertFalse(sizes)
        lines = []
        bench.report(case, measured, sizes, lines.append)
        self.assertIn("fake_bws startup: median", lines[0])
        self.assertNotIn("x Go", lines[0])

    def test_benchmark_recognizes_scenario_deviations_in_setup_and_run(self):
        setup, observed, _ = self.policy()["steps"]
        setup.pop("by")
        observed.pop("by")
        observed["differs"][0]["runs"] = [2]
        case = {"name": "bench-deviations", "setup": [setup], "run": observed}
        bench.validate_case(case)
        samples, _ = bench.benchmark(case, self.programs, quick=True)
        self.assertEqual(set(samples), {"Go", "Odin"})
        observed["differs"][0]["stdout"] = "unobserved text\n"
        with self.assertRaisesRegex(runner.Invalid, "stdout differs"):
            bench.benchmark(case, self.programs, quick=True)

    def test_benchmark_compares_written_root_placeholder_in_file_deviation(self):
        step = self.policy()["steps"][0]
        step.pop("by")
        step["args"].append("location")
        text = "{root}/work\n"
        step["differs"][0]["files"].update({"work/location": {"text": text},
                                           "work/extra": {"text": "new file"}})
        case = {"name": "bench-written-root", "files": {"work/location": text}, "run": step}
        bench.validate_case(case)
        samples, _ = bench.benchmark(case, self.programs, quick=True)
        self.assertEqual(set(samples), {"Go", "Odin"})

    def test_benchmark_reset_restores_mask_state_with_data(self):
        with runner.result_area("kinko-harness-reset-") as area, oracle.Root(area / "active-Go") as root:
            trial = runner.Trial(root, {}, self.programs, runner.Redactor([]))
            trial.command({"args": ["init"]}, self.go)
            trial.setup({"machine_id": "0123456789abcdef"})
            reset = bench.Reset(trial, ["data"], area / "reset-Go")
            for _ in range(2):
                trial.command({"args": ["init"]}, self.go)
                trial.command({"args": ["folder", "add"]}, self.go)
                self.assertFalse(trial.fixed_ids)
                self.assertTrue(trial.variable_config)
                reset.restore()
                self.assertEqual(trial.fixed_ids, {""})
                self.assertFalse(trial.variable_config)
                self.assertIn(b"0123456789abcdef", trial.read_metadata(""))

    def test_main_counts_skipped_reference_and_compared_separately(self):
        with tempfile.TemporaryDirectory(prefix="kinko-harness-counts-") as folder:
            paths = Path(folder)
            platform_case = self.fixture()
            platform_case["platforms"] = sorted(runner.PLATFORMS - {runner.platform()})
            keychain_case = self.fixture()
            keychain_case["keychain"] = True
            cases = {"ok": self.fixture(), "platform": platform_case, "keychain": keychain_case}
            for name, case in cases.items():
                (paths / f"{name}.json").write_text(json.dumps(case))
            with patch.object(runner, "private_keychain", return_value=False):
                for reference_only in (False, True):
                    output = io.StringIO()
                    args = ["--scenarios", folder] + (["--reference-only"] if reference_only else [])
                    with patch.object(runner, "Programs", return_value=self.programs), redirect_stdout(output):
                        self.assertEqual(runner.main(args), 0)
                    counts = "0 compared, 1 reference-only" if reference_only else "1 compared, 0 reference-only"
                    self.assertIn(counts + ", 2 skipped, 0 failed", output.getvalue())

    def test_vector_mode_validates_reference_cases_without_running_go(self):
        with tempfile.TemporaryDirectory(prefix="kinko-harness-vectors-") as folder:
            fixture = Path(folder) / "scenario.json"
            case = self.fixture()
            fixture.write_text(json.dumps(case))
            args = ["--scenarios", str(fixture), "--reference-only"]
            with patch.object(runner, "run_scenario") as run_scenario:
                output = io.StringIO()
                with redirect_stdout(output):
                    self.assertEqual(runner.main(args, vectors=True), 0)
                count = sum("args" in step for step in case["steps"])
                self.assertIn(f"omitted {count} live Go commands for scenario", output.getvalue())
                self.assertIn("0 compared, 0 reference-only, 1 skipped, 0 failed", output.getvalue())
                case["unknown-field"] = True
                fixture.write_text(json.dumps(case))
                with redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
                    self.assertEqual(runner.main(args, vectors=True), 1)
                run_scenario.assert_not_called()


class MaskAndFormatTests(unittest.TestCase):
    def test_unknown_fields_in_every_nested_format(self):
        scenarios = [
            {"name": "typo", "steps": [{"write": {"work/x": "x"}}], "extra": []},
            {"name": "typo", "steps": [{"write": {"work/x": "x"}, "at": "copy"}]},
            {"name": "typo", "steps": [{"by": "b", "args": [], "exit": 0, "timeout": 900}]},
            {"name": "typo", "steps": [{"by": "b", "args": [], "exit": 0,
                                        "differs": [{"reason": "example 1", "extra": "word"}]}]},
        ]
        for scenario in scenarios:
            with self.subTest(scenario=scenario), self.assertRaisesRegex(runner.Invalid, "unknown fields"):
                runner.validate_scenario(scenario)
        for case in (
            {"name": "typo", "setup": [], "run": {"args": [], "exit": 0}, "extra": 1},
            {"name": "typo", "run": {"args": [], "exit": 0}, "files": {"x": [
                {"count": 1, "as": "i", "parts": [], "extra": 1}]}},
        ):
            with self.subTest(case=case), self.assertRaisesRegex(runner.Invalid, "unknown fields"):
                bench.validate_case(case)
        for value in (0, -1, True, 1.5):
            with self.subTest(timeout=value), self.assertRaisesRegex(runner.Invalid, "timeout"):
                bench.validate_case({"name": "timeout", "timeout": value, "run": {"args": [], "exit": 0}})

    def test_checked_masks_fail_on_bad_values_and_preserve_structure(self):
        start = datetime(2026, 1, 2, 3, 4, 5, 314159, tzinfo=timezone.utc)
        window = runner.Window(start, start + timedelta(seconds=2))
        for value, mask, pattern in (
            (b"2026-01-02T03:04:04Z", "time", "outside the run"),
            (b"2026-01-02T03:04:08Z", "time", "outside the run"),
            (b"2026-02-30 03:04:05 UTC", "local-time", "day is out of range"),
            (b"2026-01-02 03:04:05 -25", "local-time", "invalid local time zone"),
            (b"2026-01-02 03:04:05 -0399", "local-time", "invalid local time zone"),
            (b"2026-01-02 03:04:05 -2599", "local-time", "invalid local time zone"),
            (b"bad!", {"find": "(.+)", "as": "base64"}, "base64"),
            (b"Yf==", {"find": "(.+)", "as": "base64"}, "canonical base64"),
            (b"abc", {"find": "(.+)", "as": "hex"}, "invalid hex"),
            (b"NaN", {"find": "(.+)", "as": "number"}, "invalid number"),
            (b"other", {"find": "missing (.+)", "as": "number"}, "no matches"),
            (b"other", {"find": "other( missing)?", "as": "number"}, "captured no value"),
        ):
            with self.subTest(value=value), self.assertRaisesRegex(ValueError, pattern):
                runner.apply_masks(value, [mask], window)
        self.assertEqual(runner.apply_masks(b"2026-01-02T03:04:05Z 2026-01-02T03:04:06.000123456Z",
                                            ["time"], window), b"<time> <time>")
        self.assertEqual(runner.apply_masks(b"2026-01-02 03:04:05 UTC", ["local-time"], window), b"<local-time>")
        for zone in (b"-03", b"+04", b"+0430"):
            with self.subTest(zone=zone):
                value = b"expires 2026-01-02 03:04:05 " + zone + b"\n"
                self.assertEqual(runner.apply_masks(value, ["local-time"], window), b"expires <local-time>\n")
        value = runner.apply_masks(b'"one": "AQID","two": "AQIDBA=="',
                                   [{"find": '": "([A-Za-z0-9=]+)"', "as": "base64"}], window)
        self.assertEqual(value, b'"one": "<base64:3>","two": "<base64:4>"')
        value = runner.apply_masks(b'"count": 13, "id": "0aAb"',
                                   [{"find": "count\\\": (\\d+)", "as": "number"},
                                    {"find": 'id": "([0-9a-fA-F]+)"', "as": "hex"}], window)
        self.assertEqual(value, b'"count": <number>, "id": "<hex:2>"')

    def test_known_file_masks_keep_aad_key_order_and_fixed_machine_id(self):
        now = datetime.now(timezone.utc)
        window = runner.Window(now, now)
        body = b'{"nonce_b64":"AQID","ciphertext_b64":"AQIDBA==","aad_b64":"c3ludGhldGlj"}'
        self.assertEqual(runner.stable_file(body, "vault/vault.v1.bin", window),
                         b'{"nonce_b64":"<base64:3>","ciphertext_b64":"<base64:4>","aad_b64":"c3ludGhldGlj"}')
        self.assertIn(b"<config-ciphertext>",
                      runner.stable_file(body, "vault/config.v1.bin", window, variable_config=True))
        meta = b'{"wrapped_dek_pass_b64":"{\\"nonce_b64\\":\\"AQID\\"}","machine_id":"0123456789abcdef"}'
        self.assertIn(b'\\"<base64:3>\\"', runner.stable_file(meta, "vault/meta.v1.json", window))
        self.assertIn(b"<hex:8>", runner.stable_file(meta, "vault/meta.v1.json", window))
        self.assertIn(b"0123456789abcdef", runner.stable_file(meta, "vault/meta.v1.json", window, fixed_id=True))

    @unittest.skipIf(oracle.vector_mode(), "CI vector mode omits 2 live Go stale-lock scenarios")
    def test_go_stale_lock_outcomes_and_fixture_bytes(self):
        for fixture, stale in (("stale-local-lock.json", True), ("foreign-lock.json", False)):
            case = runner.load_json(SCENARIOS / fixture)
            if runner.skip_reason(case):
                self.skipTest("requires a platform with process-liveness checks")
            with runner.isolated_bus():
                steps, _ = runner.run_scenario(case, runner.Programs(), reference_only=True)
            lock = "data/vault/.mutation.lock"
            self.assertNotIn("data/vault/.mutation.lock.takeover", steps[-1].tree)
            self.assertIn(lock, steps[1].tree)
            if stale:
                self.assertNotIn(lock, steps[-1].tree)
            else:
                self.assertEqual(steps[-1].tree[lock], steps[1].tree[lock])
                self.assertIn(b"2026-01-02T03:04:05Z", steps[-1].tree[lock].content)

    @unittest.skipIf(oracle.vector_mode(), "CI vector mode omits 2 live Go encrypted archive scenario runs")
    def test_real_encrypted_archive_and_wrong_password(self):
        case = runner.load_json(SCENARIOS / "backup-with-stray-file.json")
        with runner.isolated_bus():
            steps, _ = runner.run_scenario(case, runner.Programs(), reference_only=True)
            archive = steps[4].tree["backups/<archive>"]
            self.assertEqual(archive, steps[5].tree["backups/<archive>"])
            self.assertEqual(archive.kind, "archive")
            _, entries = archive.content
            self.assertEqual(entries[0].name, "kinko-backup/manifest.json")
            self.assertTrue(all(entry.headers[0] & 1 for entry in entries))
            self.assertEqual(next(entry.data for entry in entries if entry.name.endswith("/notes.txt")), b"x\n")
            self.assertIn(b"0123456789abcdef", steps[4].tree["data/vault/meta.v1.json"].content)
            case["steps"][4]["archives"]["backups/{archive}"] = "wrong-synthetic-password"
            with self.assertRaisesRegex(runner.Invalid, "invalid archive.*Bad password"):
                runner.run_scenario(case, runner.Programs(), reference_only=True)

    @unittest.skipIf(oracle.vector_mode(), "CI vector mode omits 2 live Go corrupt archive scenario runs")
    def test_named_backup_can_be_replaced_by_a_corrupt_fixture(self):
        case = runner.load_json(SCENARIOS / "backup-with-stray-file.json")
        case["steps"].append({"write": {"backups/{archive}": "broken ZIP fixture\n"}})
        with runner.isolated_bus():
            steps, _ = runner.run_scenario(case, runner.Programs(), reference_only=True)
            self.assertEqual(steps[-1].tree["backups/<archive>"].kind, "file")
            self.assertEqual(steps[-1].tree["backups/<archive>"].content, b"broken ZIP fixture\n")
            del case["steps"][4]["archives"]
            with self.assertRaisesRegex(runner.Invalid, "unnamed backup archive"):
                runner.run_scenario(case, runner.Programs(), reference_only=True)


if __name__ == "__main__":
    unittest.main(verbosity=2)
