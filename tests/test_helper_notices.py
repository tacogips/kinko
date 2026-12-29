"""Licence inventory checks with invented Cargo metadata."""
import copy
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from helper_notices import allowed, linked_packages, render, write_notices


class NoticesTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="helper-notices tests ")
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.rust = self.root / "rust"
        self.zig = self.root / "zig"
        (self.rust / "share/doc/rust").mkdir(parents=True)
        (self.rust / "share/doc/rust/COPYRIGHT-library.html").write_bytes(b"<html>preserve\r\n")
        (self.zig / "libc/musl").mkdir(parents=True)
        (self.zig / "libc/musl/COPYRIGHT").write_bytes(b"musl licence\r\n")
        self.doc = {
            "packages": [],
            "resolve": {"root": "root", "nodes": [{"id": "root", "deps": []}]},
        }

    def add(self, name, expr="MIT", kind=None, parent="root", files=()):
        path = self.root / name
        path.mkdir()
        for filename, text in files:
            source = path / filename
            source.parent.mkdir(parents=True, exist_ok=True)
            source.write_bytes(text)
        self.doc["packages"].append({
            "name": name, "id": name, "version": "1.2.3", "license": expr,
            "manifest_path": str(path / "Cargo.toml"),
        })
        nodes = self.doc["resolve"]["nodes"]
        owner = next(node for node in nodes if node["id"] == parent)
        owner["deps"].append({"pkg": name, "dep_kinds": [{"kind": kind}]})
        nodes.append({"id": name, "deps": []})

    def test_expressions(self):
        for expr in (
            "MIT OR Nonfree", "(MIT AND ISC) OR Nonfree", "MIT AND (Nonfree OR BSD-2-Clause)",
            "Apache-2.0 WITH LLVM-exception AND Unicode-3.0",
        ):
            self.assertTrue(allowed(expr), expr)
        for expr in (
            "Unknown", "Unknown AND MIT", "MIT AND Nonfree OR Unknown", "MIT AND (ISC OR Unknown",
            "Apache-2.0 WITH Other", "MIT OR", "MIT OR (ISC AND)", "MIT/Apache-2.0", "",
        ):
            self.assertFalse(allowed(expr), expr)
        self.add("fictional", "Unknown", files=[("LICENSE", b"text")])
        with self.assertRaisesRegex(ValueError, "Unapproved licence expression for fictional"):
            render([self.doc], b"musl", no_text={})

    def test_missing_and_needless_text_entries(self):
        key = ("fictional", "1.2.3")
        self.add(key[0])
        for table in ({}, {key: "BSD-2-Clause"}, {("fictional", "1.2.2"): "MIT"}):
            with self.assertRaisesRegex(ValueError, "No licence text for fictional"):
                render([self.doc], b"musl", no_text=table)
        contents = render([self.doc], b"musl", no_text={key: "MIT"})
        self.assertIn(b"Declaration in the published Cargo.toml", contents)
        (self.root / "fictional/LICENCE").write_bytes(b"now present")
        with self.assertRaisesRegex(ValueError, "Unused NO_TEXT rows: fictional 1.2.3"):
            render([self.doc], b"musl", no_text={key: "MIT"})

    def test_union_transitive_normal_edges_and_equal_texts_are_deterministic(self):
        shared = b"identical licence text\r\n"
        self.add("z-normal", files=[("COPYING", shared)])
        self.add("inner", parent="z-normal", files=[("nested/UNLICENSE", shared)])
        self.add("build-only", kind="build", expr="Unknown")
        self.add("test-only", kind="dev", expr="Unknown")
        self.add("normal-below-dev", parent="test-only", expr="Unknown")
        first = copy.deepcopy(self.doc)
        self.add("a-normal", files=[("NoTiCe.txt", b"different text"), ("README", b"skip me")])
        self.assertEqual(set(linked_packages([first, self.doc])), {
            ("a-normal", "1.2.3"), ("inner", "1.2.3"), ("z-normal", "1.2.3"),
        })
        self.add("feature-only", expr="Unknown")
        production = {("a-normal", "1.2.3"), ("inner", "1.2.3"), ("z-normal", "1.2.3")}
        outputs = [self.root / "first", self.root / "second"]
        with patch("helper_notices.NO_TEXT", {}):
            write_notices([first, self.doc], self.rust, self.zig, outputs[0], production)
            write_notices([self.doc, first], self.rust, self.zig, outputs[1], production)
        for filename in ("THIRD_PARTY_LICENSES", "RUST_LIBRARY_LICENSES.html"):
            self.assertEqual((outputs[0] / filename).read_bytes(), (outputs[1] / filename).read_bytes())
        notice = (outputs[0] / "THIRD_PARTY_LICENSES").read_bytes()
        self.assertLess(notice.index(b"a-normal 1.2.3"), notice.index(b"z-normal 1.2.3"))
        self.assertEqual(notice.count(shared), 1)
        self.assertIn(b"COPYING [text 2]", notice)
        self.assertIn(b"nested/UNLICENSE [text 2]", notice)
        self.assertIn(b"musl licence\r\n", notice)
        self.assertNotIn(b"skip me", notice)
        self.assertEqual((outputs[0] / "RUST_LIBRARY_LICENSES.html").read_bytes(), b"<html>preserve\r\n")


if __name__ == "__main__":
    unittest.main()
