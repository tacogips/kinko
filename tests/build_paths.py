"""Check that a generated project can repeatedly prepare its existing output."""

import subprocess
from pathlib import Path
import unittest


class GeneratedPlacementTest(unittest.TestCase):
    def test_repeated_prepare_keeps_both_links(self):
        raven = ["bin/raven"]
        links = [Path(".raven"), Path("_apalache-out")]
        before = [(path.lstat().st_ino, path.readlink()) for path in links]
        subprocess.run([*raven, "builds", "prepare", "--project", "."], check=True, timeout=1800)
        after = [(path.lstat().st_ino, path.readlink()) for path in links]
        self.assertEqual(before, after)
        home = subprocess.check_output([*raven, "home"], text=True, timeout=1800)
        self.assertEqual(Path(home.removesuffix("\n")), links[0].resolve(strict=True))
        self.assertEqual(links[1].resolve(strict=True), links[0].resolve() / "_apalache-out")


if __name__ == "__main__":
    unittest.main()
