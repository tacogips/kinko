#!/usr/bin/env python3
"""Each rule reports its mistake and accepts the safe form."""
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

CHECK = Path(__file__).resolve().with_name("check.py")
sys.dont_write_bytecode = True
sys.path.insert(0, str(CHECK.parent))
import check  # noqa: E402

UNSAFE = {
    "THREAD-RAW": "f :: proc() {\n\tt := thread.create(w)\n\tif t == nil do return\n\tt.data = &x\n}\n",
    "THREAD-PTR": "f :: proc() {\n\tt := thread.create_and_start_with_poly_data(&x, w)\n\tif t == nil do return\n}\n",
    "THREAD-NIL": "f :: proc() {\n\tt := thread.create_and_start_with_poly_data(x, w)\n\tthread.join(t)\n}\n",
    "DEFER-RESULT": "f :: proc() -> (out: []int, err: E) {\n\tout = make([]int, 4)\n\tdefer if err != .None {\n\t\tdelete(out)\n\t}\n\treturn\n}\n",
    "SHORT-SLICE": "f :: proc() -> (out: []int, ok: bool) {\n\tlist: [dynamic]int\n\treturn list[:], true\n}\n",
    "VOLATILE": "f :: proc() {\n\tfor !intrinsics.volatile_load(&stop) {}\n}\n",
    "BOUNDS": "f :: proc() #no_bounds_check {\n}\n",
}
SAFE = {
    "value": "f :: proc() {\n\tt := thread.create_and_start_with_poly_data(Job{1}, w)\n\tif t == nil do return\n}\n",
    "lifetime": "f :: proc() {\n\t// lifetime: x lives until the destroy below.\n\tt := thread.create_and_start_with_poly_data(&x, w)\n\tif t == nil do return\n}\n",
    "local": "f :: proc() -> (out: []int, err: E) {\n\tb := make([]int, 4)\n\tkeep := false\n\tdefer if !keep { delete(b) }\n\tkeep = true\n\treturn b, .None\n}\n",
    "pointer": "f :: proc(out: ^B) -> (err: E) {\n\tdefer if err != .None { destroy(out) }\n\treturn\n}\n",
    "text": "// thread.create(w) and #no_bounds_check\ns := \"thread.create(\"\nr := `volatile_load`\n",
    "temporary": "f :: proc() -> (out: []int, ok: bool) {\n\tlist := make([dynamic]int, context.temp_allocator)\n\treturn list[:], true\n}\n",
    "compare": "f :: proc() -> (ok: bool) {\n\tdefer if ok == true { log() }\n\treturn true\n}\n",
}


class CheckTest(unittest.TestCase):
    def rules(self, text, **options):
        return {rule for _, rule, _ in check.scan(text, options.get("test", False), options.get("strict", False))}

    def test_unsafe(self):
        for rule, text in UNSAFE.items():
            with self.subTest(rule):
                self.assertEqual(self.rules(text), {rule})

    def test_safe(self):
        for name, text in SAFE.items():
            with self.subTest(name):
                self.assertEqual(self.rules(text), set())

    def test_reason_accepts_and_empty_reason_does_not(self):
        text = UNSAFE["BOUNDS"]
        self.assertEqual(self.rules("// safety: i < len by the loop\n" + text), set())
        self.assertEqual(self.rules("// safety:\n" + text), {"BOUNDS"})
        self.assertEqual(self.rules("// lifetime: no\n" + text), {"BOUNDS"})

    def test_assignment_in_defer(self):
        text = "f :: proc() -> (n: int, err: E) {\n\tdefer if close() != 0 { err = .Close }\n\treturn 1, .None\n}\n"
        self.assertEqual(self.rules(text), {"DEFER-RESULT"})

    def test_strict_allocation(self):
        text = "f :: proc() {\n\tp := new(T)\n\tp.x = 1\n}\n"
        self.assertEqual(self.rules(text), set())
        self.assertEqual(self.rules(text, strict=True), {"ALLOC"})
        self.assertEqual(self.rules(text, strict=True, test=True), set())
        self.assertEqual(self.rules("f :: proc() {\n\tp, e := new(T)\n\tif e != nil do return\n}\n", strict=True), set())

    def test_base_reports_changed_lines_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)

            def git(*args):
                subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.invalid",
                                "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null", *args],
                               cwd=root, check=True, capture_output=True)

            def run(*args):
                done = subprocess.run([sys.executable, "-B", str(CHECK), *args], cwd=root,
                                      capture_output=True, text=True)
                return done.returncode, done.stdout

            (root / "sub").mkdir()
            old = root / "sub/old.odin"
            old.write_text(UNSAFE["BOUNDS"])
            git("init", "-q")
            git("add", ".")
            git("commit", "-qm", "base")
            self.assertEqual(run("--base", "HEAD")[0], 0)
            self.assertEqual(run()[0], 1)
            old.write_text(UNSAFE["BOUNDS"] + UNSAFE["THREAD-NIL"])
            (root / "new.odin").write_text(UNSAFE["VOLATILE"])
            code, out = run("--base", "HEAD")
            self.assertEqual(code, 1)
            self.assertIn("sub/old.odin:4: THREAD-NIL", out)
            self.assertIn("new.odin:2: VOLATILE", out)
            self.assertNotIn("BOUNDS", out)
            self.assertEqual(run("--base", "missing")[0], 2)


if __name__ == "__main__":
    unittest.main()
