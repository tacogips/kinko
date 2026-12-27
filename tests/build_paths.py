"""Exercise per-checkout output links and safe migration in disposable trees."""
import errno
import hashlib
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "vendor/raven/cli"))
import build_paths
from build_paths import active_home, checkout_dir, configured_dir, prepare


class BuildPaths(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="build paths ")
        self.addCleanup(tmp.cleanup)
        base = Path(tmp.name).resolve()
        self.root = base / "external volume"
        self.project = base / "one" / "same"
        self.project.mkdir(parents=True)
        self.local = self.project / ".raven"
        self.target = checkout_dir(self.project, self.root)

    def test_active_home_is_read_only_and_tracks_actual_storage(self):
        with patch.dict(os.environ, RAVEN_BUILD_ROOT=str(self.root)):
            self.assertEqual(active_home(self.project), self.target)
            self.assertFalse(self.local.exists())
            self.assertFalse(self.target.exists())
            self.local.mkdir()
            self.assertEqual(active_home(self.project), self.local)
            self.assertNotEqual(active_home(self.project), configured_dir(self.project))
            self.local.rmdir()
            self.root.mkdir()
            self.local.symlink_to(os.path.relpath(self.root, self.project))
            self.assertEqual(active_home(self.project), self.root)
            self.root.rmdir()
            with self.assertRaises(FileNotFoundError):
                active_home(self.project)
            self.local.unlink()
            self.local.write_text("not a directory")
            with self.assertRaises(ValueError):
                active_home(self.project)

    def test_checkout_identity(self):
        other = self.project.parents[1] / "two" / "same"
        other.mkdir(parents=True)
        alias = other.parent / "alias"
        alias.symlink_to(self.project)
        for project in (alias, other, self.project):
            prepare(project, self.root)
        digest = hashlib.sha256(os.fsencode(self.project)).hexdigest()[:16]
        self.assertEqual(self.local.resolve(), self.root / f"same-{digest}")
        self.assertEqual(checkout_dir(alias, self.root), self.target)
        self.assertNotEqual((other / ".raven").resolve(), self.target)
        self.assertEqual((alias / "_apalache-out").resolve(), self.target / "_apalache-out")

    def test_fallback_pin_to_checkout_ancestor_is_rejected(self):
        self.local.symlink_to(self.project.parent)
        with patch.dict(os.environ, {"HOME": str(self.root), "XDG_CONFIG_HOME": str(self.root),
                                     "RAVEN_BUILD_ROOT": ""}):
            with self.assertRaises(ValueError) as error:
                prepare(self.project)
        for detail in (str(self.local), str(self.project.parent), "outside the checkout ancestry", "raven home", "raven builds path"):
            self.assertIn(detail, str(error.exception))
        self.assertFalse((self.project / "_apalache-out").exists())

    def test_fallback_local_unusable_pair_diagnostic(self):
        self.local.mkdir()
        paired = self.project / "_apalache-out"
        paired.write_text("keep")
        with patch.dict(os.environ, {"HOME": str(self.root), "XDG_CONFIG_HOME": str(self.root),
                                     "RAVEN_BUILD_ROOT": ""}):
            with self.assertRaises(ValueError) as error:
                prepare(self.project)
        for detail in (str(paired), "file", "usable directory", "raven home", "raven builds path"):
            self.assertIn(detail, str(error.exception))
        self.assertEqual(paired.read_text(), "keep")

    def test_destination_arriving_after_preflight_diagnostic(self):
        import build_paths
        original = build_paths.link_output

        def competing(path, target):
            if path == self.local:
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_text("keep")
            return original(path, target)

        with patch.object(build_paths, "link_output", competing):
            with self.assertRaises(ValueError) as error:
                prepare(self.project, self.root)
        for detail in (str(self.target), "file", "real directory", "raven home", "raven builds path"):
            self.assertIn(detail, str(error.exception))
        self.assertEqual(self.target.read_text(), "keep")

    def test_destination_arrives_during_mkdir(self):
        for kind in ("symlink", "file", "directory"):
            with self.subTest(kind=kind):
                project = self.project / kind
                project.mkdir()
                target = checkout_dir(project, self.root)
                other = self.root / ("other-" + kind)
                other.mkdir(parents=True)
                original = Path.mkdir
                injected = False

                def competing(path, *args, **kwargs):
                    nonlocal injected
                    if path == target and not injected:
                        injected = True
                        if kind == "symlink":
                            path.symlink_to(other)
                        elif kind == "file":
                            path.write_text("keep")
                        else:
                            original(path)
                    return original(path, *args, **kwargs)

                with patch.object(Path, "mkdir", competing):
                    if kind == "directory":
                        prepare(project, self.root)
                    else:
                        with self.assertRaises(ValueError) as error:
                            prepare(project, self.root)
                        for detail in (str(target), "real directory", "raven home", "raven builds path"):
                            self.assertIn(detail, str(error.exception))
                        self.assertFalse(os.path.lexists(project / ".raven"))
                        self.assertFalse(os.path.lexists(project / "_apalache-out"))
                        self.assertEqual(list(other.iterdir()), [])
                        if kind == "file":
                            self.assertEqual(target.read_text(), "keep")
                        else:
                            self.assertTrue(target.is_symlink())
                self.assertTrue(injected)

    def test_fallback_pin_survives_home_change(self):
        with patch.dict(os.environ, {"HOME": str(self.root), "XDG_CONFIG_HOME": str(self.root),
                                     "RAVEN_BUILD_ROOT": ""}):
            prepare(self.project)
            pinned = self.local.resolve()
        with patch.dict(os.environ, {"HOME": str(self.root / "other"),
                                     "XDG_CONFIG_HOME": str(self.root / "other"),
                                     "RAVEN_BUILD_ROOT": ""}):
            prepare(self.project)
            self.assertEqual(self.local.resolve(), pinned)
            self.assertEqual(active_home(self.project), pinned)

    def test_peer_publication_at_each_slot(self):
        for name in (".raven", "_apalache-out"):
            for matching in (True, False):
                with self.subTest(name=name, matching=matching):
                    project = self.project / (name.replace(".", "dot") + str(matching))
                    project.mkdir()
                    target = checkout_dir(project, self.root)
                    other = self.root / ("other-" + name.replace(".", "dot"))
                    other.mkdir(parents=True, exist_ok=True)
                    slot = project / name
                    original = Path.symlink_to
                    published = False

                    def publish(path, destination, *args, **kwargs):
                        nonlocal published
                        if path == slot and not published:
                            published = True
                            original(path, destination if matching else other, *args, **kwargs)
                        return original(path, destination, *args, **kwargs)

                    with patch.object(Path, "symlink_to", publish):
                        if matching:
                            prepare(project, self.root)
                        else:
                            with self.assertRaises(ValueError) as error:
                                prepare(project, self.root)
                            for detail in (str(slot), str(other), str(target if name == ".raven" else target / "_apalache-out"), "raven home", "raven builds path"):
                                self.assertIn(detail, str(error.exception))
                    self.assertTrue(published)
                    self.assertEqual(slot.resolve(), (target if name == ".raven" else target / "_apalache-out") if matching else other)
                    if matching:
                        self.assertEqual((project / ".raven").resolve(), target)
                        self.assertEqual((project / "_apalache-out").resolve(), target / "_apalache-out")
                        self.assertTrue((project / ".raven").is_symlink())
                        self.assertTrue((project / "_apalache-out").is_symlink())
                        prepare(project, self.root)

    def test_local_replaced_after_publication_is_rejected(self):
        import build_paths
        original = build_paths.link_output

        def replace_local(path, target):
            original(path, target)
            if path == self.local:
                path.unlink()
                path.mkdir()

        with patch.object(build_paths, "link_output", replace_local):
            with self.assertRaises(ValueError) as error:
                prepare(self.project, self.root)
        for detail in (str(self.local), str(self.target), "raven home", "raven builds path"):
            self.assertIn(detail, str(error.exception))
        self.assertTrue(self.local.is_dir())
        self.assertFalse(self.local.is_symlink())

    def test_paired_destination_replaced_after_publication_is_rejected(self):
        import build_paths
        original = build_paths.link_output
        replacement = self.root / "replacement"
        replacement.mkdir(parents=True)

        def replace_destination(path, target):
            original(path, target)
            if path == self.project / "_apalache-out":
                target.rmdir()
                target.symlink_to(replacement)

        with patch.object(build_paths, "link_output", replace_destination):
            with self.assertRaises(ValueError) as error:
                prepare(self.project, self.root)
        self.assertIn(str(self.target / "_apalache-out"), str(error.exception))
        self.assertIn("real directory at the destination", str(error.exception))
        self.assertIn("raven builds path", str(error.exception))
        self.assertTrue((self.target / "_apalache-out").is_symlink())

    def test_recursive_root_identifies_configured_destination_and_slot(self):
        target = checkout_dir(self.project, self.local)
        with self.assertRaises(ValueError) as error:
            prepare(self.project, self.local)
        for detail in (str(target), str(self.local), "outside", "raven home", "raven builds path"):
            self.assertIn(detail, str(error.exception))
        self.assertFalse(self.local.exists())

    def test_entry_arriving_after_preflight_reports_conflict(self):
        import build_paths
        original = build_paths.link_output

        def competing(path, target):
            if path == self.local:
                path.write_text("keep")
            return original(path, target)

        with patch.object(build_paths, "link_output", competing):
            with self.assertRaises(ValueError) as error:
                prepare(self.project, self.root)
        for detail in (str(self.local), "file", str(self.target), "raven home", "raven builds path"):
            self.assertIn(detail, str(error.exception))
        self.assertEqual(self.local.read_text(), "keep")
        self.assertFalse(self.target.exists())

    def test_explicit_symlink_destination_is_rejected_before_publication(self):
        external = self.root / "external"
        external.mkdir(parents=True)
        (external / "sentinel").write_text("keep")
        self.target.symlink_to(external)
        self.local.symlink_to(external)
        with self.assertRaises(ValueError) as error:
            prepare(self.project, self.root)
        self.assertIn(f"expected output {self.target}", str(error.exception))
        self.assertIn("real directory at the destination", str(error.exception))
        self.assertIn("raven home", str(error.exception))
        self.assertTrue(self.target.is_symlink())
        self.assertEqual(self.local.resolve(), external)
        self.assertFalse((self.project / "_apalache-out").exists())
        self.assertEqual(list(external.iterdir()), [external / "sentinel"])

    def test_paired_mismatch_reports_destination(self):
        other = self.root / "other"
        other.mkdir(parents=True)
        (self.project / "_apalache-out").symlink_to(other)
        with self.assertRaises(ValueError) as error:
            prepare(self.project, self.root)
        self.assertIn(str(other), str(error.exception))
        self.assertFalse(self.local.exists())
        self.assertFalse(self.target.exists())

    def test_paired_conflict_does_not_create_output(self):
        paired = self.project / "_apalache-out"
        paired.mkdir()
        (paired / "sentinel").write_text("keep")
        with self.assertRaises(ValueError):
            prepare(self.project, self.root)
        self.assertFalse(self.local.exists())
        self.assertFalse(self.target.exists())
        self.assertEqual((paired / "sentinel").read_text(), "keep")

    def test_environment_root_rejects_local_output_without_mutation(self):
        self.local.mkdir()
        (self.local / "sentinel").write_text("keep")
        with patch.dict(os.environ, {"RAVEN_BUILD_ROOT": str(self.root),
                                     "XDG_CONFIG_HOME": str(self.root / "config")}):
            with self.assertRaisesRegex(ValueError, "conflicts"):
                prepare(self.project)
        self.assertEqual((self.local / "sentinel").read_text(), "keep")
        self.assertFalse(self.target.exists())
        self.assertFalse((self.project / "_apalache-out").exists())

    def test_fallback_symlink_loop_is_rejected_without_writes(self):
        self.local.symlink_to(".raven")
        with patch.dict(os.environ, {"HOME": str(self.root), "XDG_CONFIG_HOME": str(self.root),
                                     "RAVEN_BUILD_ROOT": ""}):
            with self.assertRaises(ValueError) as error:
                prepare(self.project)
            for detail in (str(self.local), "symlink to .raven", str(configured_dir(self.project)), "raven home", "raven builds path"):
                self.assertIn(detail, str(error.exception))
        self.assertTrue(self.local.is_symlink())
        self.assertFalse((self.project / "_apalache-out").exists())
        self.assertFalse(self.root.exists())

    def check_move(self):
        for name in (".raven", "_apalache-out"):
            p = self.project / name
            p.mkdir()
            (p / "old").write_text(name)
            (p / "ref").symlink_to("old")
            if hasattr(os, "mkfifo"):
                os.mkfifo(p / "fifo")
        with self.assertRaises(ValueError):
            prepare(self.project, self.root)
        self.assertFalse(self.local.is_symlink())
        prepare(self.project, self.root, migrate=True)
        prepare(self.project, self.root, migrate=True)
        for name in (".raven", "_apalache-out"):
            p = self.project / name
            self.assertTrue(p.is_symlink())
            self.assertTrue((p / "ref").is_symlink())
            self.assertEqual((p / "ref").read_text(), name)
            if hasattr(os, "mkfifo"):
                self.assertTrue((p / "fifo").is_fifo())

    def test_user_build_dir(self):
        config = self.root / "config/raven/config.toml"
        config.parent.mkdir(parents=True)
        config.write_text('[build]\nbuild-dir = "~/external volume/{workspace-name}-{workspace-path-hash}"\n')
        with patch.dict(os.environ, {"HOME": str(self.root.parent),
                                      "XDG_CONFIG_HOME": str(config.parent.parent),
                                      "RAVEN_BUILD_ROOT": ""}):
            self.assertEqual(configured_dir(self.project), self.target)
            other = self.project.parent.parent / "other/same"
            other.mkdir(parents=True)
            prepare(other)
            prepare(self.project)
            self.assertEqual(self.local.resolve(), self.target)
            self.assertNotEqual((other / ".raven").resolve(), self.target)
            config.write_text('[build]\nbuild-dir = "~/another root"\n')
            self.assertEqual(configured_dir(other), checkout_dir(other, self.root.parent / "another root"))
            with patch.dict(os.environ, {"RAVEN_BUILD_ROOT": str(self.root)}):
                self.assertEqual(configured_dir(other), checkout_dir(other, self.root))

    def test_bad_policy_creates_no_output(self):
        config = self.root / "raven/config.toml"
        config.parent.mkdir(parents=True)
        with patch.dict(os.environ, {"XDG_CONFIG_HOME": str(self.root), "RAVEN_BUILD_ROOT": ""}):
            for value in ('"relative"', '""', '"~/builds/{workspace-name}"', 'false',
                          '"~/builds/{unknown}-{workspace-path-hash}"', '"unterminated'):
                config.write_text('[build]\nbuild-dir = ' + value)
                with self.assertRaises(ValueError):
                    prepare(self.project)
                self.assertFalse(self.local.is_symlink() or self.local.exists())

    def test_explicit_config_rejects_local_output_without_mutation(self):
        config = self.root / "config/raven/config.toml"
        config.parent.mkdir(parents=True)
        config.write_text(f'[build]\nbuild-dir = "{self.root}/outputs"\n')
        self.local.mkdir()
        (self.local / "sentinel").write_text("keep")
        with patch.dict(os.environ, {"XDG_CONFIG_HOME": str(config.parent.parent),
                                      "RAVEN_BUILD_ROOT": ""}):
            target = configured_dir(self.project)
            with self.assertRaisesRegex(ValueError, "conflicts"):
                prepare(self.project)
            self.assertEqual(active_home(self.project), self.local)
            self.assertFalse(target.exists())
            self.assertEqual((self.local / "sentinel").read_text(), "keep")

    def test_explicit_live_setup_is_idempotent(self):
        config = self.root / "config/raven/config.toml"
        config.parent.mkdir(parents=True)
        config.write_text(f'[build]\nbuild-dir = "{self.root}/outputs"\n')
        with patch.dict(os.environ, {"XDG_CONFIG_HOME": str(config.parent.parent),
                                     "RAVEN_BUILD_ROOT": ""}):
            target = configured_dir(self.project)
            self.assertEqual(active_home(self.project), target)
            self.assertFalse(target.exists())
            self.assertFalse(self.local.exists())
            prepare(self.project)
            (self.local / "sentinel").write_text("keep")
            (self.project / "_apalache-out" / "sentinel").write_text("paired")
            prepare(self.project)
            self.assertEqual(active_home(self.project), target)
            self.assertEqual((self.local / "sentinel").read_text(), "keep")
            self.assertEqual((self.project / "_apalache-out" / "sentinel").read_text(), "paired")

    def test_move(self):
        self.check_move()

    def test_cross_volume(self):
        rename = build_paths.rename_exclusive
        calls = []

        def cross_volume(src, dst):
            if src.name == "output" and src.parent.parent == self.project and dst.is_relative_to(self.root):
                calls.append(src)
                raise OSError(errno.EXDEV, "different device")
            return rename(src, dst)

        with patch.object(build_paths, "rename_exclusive", cross_volume):
            self.check_move()
        self.assertEqual(len(calls), 2)

    def test_second_link_failure_restores_pair(self):
        paired = self.project / "_apalache-out"
        for path in (self.local, paired):
            path.mkdir()
            (path / "old").write_text(path.name)
        symlink = Path.symlink_to

        def fail_second(path, target, *args, **kwargs):
            if path == paired:
                raise OSError("injected publication failure")
            return symlink(path, target, *args, **kwargs)

        with patch.object(Path, "symlink_to", fail_second):
            with self.assertRaisesRegex(RuntimeError, "publication failure"):
                prepare(self.project, self.root, migrate=True)
        for path in (self.local, paired):
            self.assertEqual((path / "old").read_text(), path.name)

    def test_blocked_restoration_reports_retained_original(self):
        self.check_blocked_restoration(False)

    def test_cross_volume_blocked_restoration(self):
        self.check_blocked_restoration(True)

    def check_blocked_restoration(self, cross_volume):
        paired = self.project / "_apalache-out"
        for path in (self.local, paired):
            path.mkdir()
            (path / "old").write_text(path.name)
        symlink = Path.symlink_to

        def fail_second(path, target, *args, **kwargs):
            if path == paired:
                paired.mkdir()
                raise OSError("second link failed")
            return symlink(path, target, *args, **kwargs)

        rename = build_paths.rename_exclusive

        def maybe_cross(src, dst):
            if cross_volume and src.name == "output" and src.parent.parent == self.project and dst.is_relative_to(self.root):
                raise OSError(errno.EXDEV, "different device")
            return rename(src, dst)

        with patch.object(Path, "symlink_to", fail_second), patch.object(build_paths, "rename_exclusive", maybe_cross):
            with self.assertRaisesRegex(RuntimeError, "original retained at") as raised:
                prepare(self.project, self.root, migrate=True)
        self.assertEqual(list(paired.iterdir()), [])
        self.assertEqual((self.local / "old").read_text(), ".raven")
        retained = list(self.project.glob(".move-*/output/old"))
        self.assertEqual(len(retained), 1)
        self.assertEqual(retained[0].read_text(), "_apalache-out")
        self.assertIn(str(retained[0].parent), str(raised.exception))

    def test_second_directory_publication_failure_restores_pair(self):
        paired = self.project / "_apalache-out"
        for path in (self.local, paired):
            path.mkdir()
            (path / "old").write_text(path.name)
        rename = build_paths.rename_exclusive
        calls = []

        def fail_second(src, dst):
            if dst == self.target / "_apalache-out":
                calls.append(dst)
                raise OSError("second directory publication failed")
            return rename(src, dst)

        with patch.object(build_paths, "rename_exclusive", fail_second):
            with self.assertRaisesRegex(RuntimeError, "second directory publication failed"):
                prepare(self.project, self.root, migrate=True)
        self.assertEqual(len(calls), 1)
        for path in (self.local, paired):
            self.assertEqual((path / "old").read_text(), path.name)
        self.assertFalse(self.target.exists())

    def test_occupied_destination_is_not_overwritten(self):
        self.local.mkdir()
        (self.local / "old").write_text("original")
        rename = build_paths.rename_exclusive

        def occupy(src, dst):
            if dst == self.target:
                dst.mkdir()
            return rename(src, dst)

        with patch.object(build_paths, "rename_exclusive", occupy):
            with self.assertRaises(RuntimeError):
                prepare(self.project, self.root, migrate=True)
        self.assertEqual((self.local / "old").read_text(), "original")
        self.assertEqual(list(self.target.iterdir()), [])

    def test_nested_publication_collision_preserves_occupant(self):
        for cross_volume in (False, True):
            with self.subTest(cross_volume=cross_volume), tempfile.TemporaryDirectory() as tmp:
                project = Path(tmp).resolve() / "project"
                project.mkdir()
                root = Path(tmp).resolve() / "builds"
                target = checkout_dir(project, root)
                for name in (".raven", "_apalache-out"):
                    (project / name).mkdir()
                    (project / name / "old").write_text(name)
                rename = build_paths.rename_exclusive
                calls = []
                def collision(src, dst):
                    if cross_volume and src.name == "output" and src.parent.parent == project and dst.is_relative_to(root):
                        calls.append(src)
                        raise OSError(errno.EXDEV, "different device")
                    if dst == target / "_apalache-out":
                        dst.mkdir()
                        (dst / "sentinel").write_text("occupant")
                    return rename(src, dst)
                with patch.object(build_paths, "rename_exclusive", collision):
                    with self.assertRaises(RuntimeError) as raised:
                        prepare(project, root, migrate=True)
                self.assertEqual((target / "_apalache-out" / "sentinel").read_text(), "occupant")
                self.assertIn(str(target), str(raised.exception))
                self.assertEqual((project / "_apalache-out" / "old").read_text(), "_apalache-out")
                if cross_volume:
                    self.assertTrue(calls)
                    self.assertEqual((project / ".raven" / "old").read_text(), ".raven")
                else:
                    self.assertEqual((target / "old").read_text(), ".raven")

    def test_destination_creation_collision_preserves_directory(self):
        paired = self.project / "_apalache-out"
        self.local.mkdir()
        (self.local / "old").write_text("original")
        mkdir = Path.mkdir
        def collide(path, *args, **kwargs):
            if path == self.target / "_apalache-out":
                mkdir(path)
            return mkdir(path, *args, **kwargs)
        with patch.object(Path, "mkdir", collide):
            with self.assertRaises(RuntimeError):
                prepare(self.project, self.root, migrate=True)
        self.assertTrue((self.target / "_apalache-out").is_dir())

    def test_copy_failure_preserves_original(self):
        self.local.mkdir()
        (self.local / "old").write_text("original")
        (self.local / "other").write_text("second")
        rename = build_paths.rename_exclusive
        copy = build_paths.copy_artifact
        copied = []

        def fail_copy(src, dst):
            if copied:
                raise OSError("copy failed")
            result = copy(src, dst)
            copied.append(src)
            return result

        def cross(src, dst):
            if src.name == "output" and dst == self.target:
                raise OSError(errno.EXDEV, "different device")
            return rename(src, dst)

        with patch.object(build_paths, "rename_exclusive", cross), patch.object(build_paths, "copy_artifact", side_effect=fail_copy):
            with self.assertRaisesRegex(RuntimeError, "copy failed"):
                prepare(self.project, self.root, migrate=True)
        self.assertEqual(len(copied), 1)
        self.assertEqual((self.local / "old").read_text(), "original")
        self.assertEqual((self.local / "other").read_text(), "second")
        self.assertFalse(self.target.exists())

    def test_rollback_lookup_error_continues(self):
        paired = self.project / "_apalache-out"
        for path in (self.local, paired):
            path.mkdir()
            (path / "old").write_text(path.name)
        rename = build_paths.rename_exclusive
        exists = Path.exists
        def fail_rename(src, dst):
            if dst == self.target / "_apalache-out":
                raise OSError("publication failed")
            return rename(src, dst)
        def fail_lookup(path):
            if path.name == "output" and path.parent.name.startswith(".move-") and (path / "old").read_text() == paired.name:
                raise PermissionError("lookup denied")
            return exists(path)
        with patch.object(build_paths, "rename_exclusive", fail_rename), patch.object(Path, "exists", fail_lookup):
            with self.assertRaisesRegex(RuntimeError, "lookup denied") as raised:
                prepare(self.project, self.root, migrate=True)
        self.assertEqual((self.local / "old").read_text(), self.local.name)
        retained = next(self.project.glob(".move-*/output/old"))
        self.assertIn(str(retained.parent), str(raised.exception))

    def test_nested_retained_original_location(self):
        paired = self.project / "_apalache-out"
        for path in (self.local, paired):
            path.mkdir()
            (path / "old").write_text(path.name)
        rename = build_paths.rename_exclusive
        symlink = Path.symlink_to
        def fail_rename(src, dst):
            if src == self.target / "_apalache-out":
                raise PermissionError("rollback denied")
            return rename(src, dst)
        def fail_link(path, target, *args, **kwargs):
            if path == paired:
                raise OSError("link failed")
            return symlink(path, target, *args, **kwargs)
        with patch.object(build_paths, "rename_exclusive", fail_rename), patch.object(Path, "symlink_to", fail_link):
            with self.assertRaises(RuntimeError) as raised:
                prepare(self.project, self.root, migrate=True)
        retained = self.target / "_apalache-out"
        self.assertEqual((retained / "old").read_text(), paired.name)
        self.assertIn(str(retained), str(raised.exception))
        self.assertEqual((self.target / "old").read_text(), self.local.name)

    def test_staging_cleanup_failure_unwinds_publication(self):
        self.local.mkdir()
        (self.local / "old").write_text("original")
        rename = build_paths.rename_exclusive
        cleanup = tempfile.TemporaryDirectory.__exit__
        def cross(src, dst):
            if src.name == "output" and dst == self.target:
                raise OSError(errno.EXDEV, "different device")
            return rename(src, dst)
        def fail_cleanup(instance, *args):
            cleanup(instance, *args)
            raise OSError("cleanup failed")
        with patch.object(build_paths, "rename_exclusive", cross), patch.object(tempfile.TemporaryDirectory, "__exit__", fail_cleanup):
            with self.assertRaisesRegex(RuntimeError, "cleanup failed"):
                prepare(self.project, self.root, migrate=True)
        self.assertEqual((self.local / "old").read_text(), "original")
        self.assertFalse(self.target.exists())

    def test_rollback_removes_created_pair_directory(self):
        self.local.mkdir()
        (self.local / "old").write_text("original")
        paired = self.project / "_apalache-out"
        symlink = Path.symlink_to
        def fail(path, target, *args, **kwargs):
            if path == paired:
                raise OSError("second link failed")
            return symlink(path, target, *args, **kwargs)
        with patch.object(Path, "symlink_to", fail):
            with self.assertRaises(RuntimeError):
                prepare(self.project, self.root, migrate=True)
        self.assertEqual(sorted(p.name for p in self.local.iterdir()), ["old"])

    def test_failed_created_directory_removal_retains_parent(self):
        for cross_volume in (False, True):
            with self.subTest(cross_volume=cross_volume), tempfile.TemporaryDirectory() as tmp:
                project = Path(tmp).resolve() / "project"
                project.mkdir()
                root = Path(tmp).resolve() / "builds"
                target = checkout_dir(project, root)
                local = project / ".raven"
                paired = project / "_apalache-out"
                local.mkdir()
                (local / "old").write_text("original")
                rename = build_paths.rename_exclusive
                symlink = Path.symlink_to
                exdev = []

                def cross(src, dst):
                    if cross_volume and src.name == "output" and src.parent.parent == project and dst == target:
                        exdev.append(src)
                        raise OSError(errno.EXDEV, "different device")
                    return rename(src, dst)

                def fail(path, dest, *args, **kwargs):
                    if path == paired:
                        (target / "_apalache-out" / "sentinel").write_text("occupant")
                        raise OSError("second link failed")
                    return symlink(path, dest, *args, **kwargs)

                with patch.object(build_paths, "rename_exclusive", cross), patch.object(Path, "symlink_to", fail):
                    with self.assertRaises(RuntimeError) as raised:
                        prepare(project, root, migrate=True)
                self.assertEqual((target / "_apalache-out" / "sentinel").read_text(), "occupant")
                self.assertEqual((target / "old").read_text(), "original")
                self.assertIn(f"created directory retained at {target / '_apalache-out'}", str(raised.exception))
                self.assertIn(f"retained at {target}", str(raised.exception))
                if cross_volume:
                    self.assertTrue(exdev)
                    self.assertEqual((local / "old").read_text(), "original")
                else:
                    self.assertFalse(local.exists())

    def test_preflight_scan_and_parent_obstruction(self):
        self.local.mkdir()
        (self.local / "old").write_text("original")
        with patch.object(build_paths.os, "scandir", side_effect=PermissionError("scan denied")):
            with self.assertRaises(PermissionError):
                prepare(self.project, self.root, migrate=True)
        self.root.write_text("blocker")
        with self.assertRaises(ValueError):
            prepare(self.project, self.root, migrate=True)
        self.assertEqual((self.local / "old").read_text(), "original")

    def test_preflight_rejects_socket(self):
        import socket
        self.local.mkdir()
        sock = socket.socket(socket.AF_UNIX)
        self.addCleanup(sock.close)
        previous = os.getcwd()
        try:
            os.chdir(self.local)
            try:
                sock.bind("socket")
            except PermissionError:
                self.skipTest("sandbox disallows Unix sockets")
        finally:
            os.chdir(previous)
        with self.assertRaises(ValueError):
            prepare(self.project, self.root, migrate=True)
        self.assertFalse(self.target.exists())

    def test_cross_volume_rollback_removes_copies(self):
        paired = self.project / "_apalache-out"
        for path in (self.local, paired):
            path.mkdir()
            (path / "old").write_text(path.name)
        rename = build_paths.rename_exclusive
        symlink = Path.symlink_to
        calls = []
        def cross(src, dst):
            if src.name == "output" and src.parent.parent == self.project and dst.is_relative_to(self.root):
                calls.append(src)
                raise OSError(errno.EXDEV, "different device")
            return rename(src, dst)
        def fail(path, target, *args, **kwargs):
            if path == paired:
                raise OSError("second link failed")
            return symlink(path, target, *args, **kwargs)
        with patch.object(build_paths, "rename_exclusive", cross), patch.object(Path, "symlink_to", fail):
            with self.assertRaises(RuntimeError):
                prepare(self.project, self.root, migrate=True)
        self.assertEqual(len(calls), 2)
        self.assertFalse(self.target.exists())
        self.assertEqual((paired / "old").read_text(), paired.name)
        prepare(self.project, self.root, migrate=True)

    def test_migration_rejects_pair_conflict_before_moving_local_output(self):
        self.local.mkdir()
        (self.local / "sentinel").write_text("keep")
        paired = self.project / "_apalache-out"
        paired.write_text("conflict")
        with self.assertRaises(ValueError):
            prepare(self.project, self.root, migrate=True)
        self.assertFalse(self.local.is_symlink())
        self.assertEqual((self.local / "sentinel").read_text(), "keep")
        self.assertEqual(paired.read_text(), "conflict")
        self.assertFalse(self.target.exists())

    def test_migration_rejects_dangling_carried_pair_before_move(self):
        self.local.mkdir()
        (self.local / "sentinel").write_text("keep")
        (self.local / "_apalache-out").symlink_to("missing")
        with self.assertRaises(ValueError):
            prepare(self.project, self.root, migrate=True)
        self.assertFalse(self.local.is_symlink())
        self.assertEqual((self.local / "sentinel").read_text(), "keep")
        self.assertTrue((self.local / "_apalache-out").is_symlink())
        self.assertFalse(self.target.exists())

    def test_nonempty_destination(self):
        self.local.mkdir()
        self.target.mkdir(parents=True)
        for p in (self.local, self.target):
            (p / "old").write_text(str(p))
        with self.assertRaises(ValueError):
            prepare(self.project, self.root, migrate=True)
        for p in (self.local, self.target):
            self.assertEqual((p / "old").read_text(), str(p))

    def test_custom_link_and_invalid_inputs(self):
        self.local.write_text("preserve")
        with self.assertRaises(ValueError):
            prepare(self.project, self.root, migrate=True)
        self.assertEqual(self.local.read_text(), "preserve")
        self.local.unlink()
        with self.assertRaises(ValueError):
            prepare(self.project, self.local)
        custom = self.root / "custom"
        self.local.symlink_to(custom)
        with self.assertRaises(ValueError):
            prepare(self.project, self.root)
        custom.mkdir(parents=True)
        (custom / "sentinel").write_text("keep")
        with self.assertRaises(ValueError):
            prepare(self.project, self.root)
        self.assertTrue(self.local.is_symlink())
        self.assertEqual(self.local.resolve(), custom)
        self.assertEqual((custom / "sentinel").read_text(), "keep")
        self.assertFalse(os.path.lexists(self.project / "_apalache-out"))
        self.assertFalse(self.target.exists())
        with self.assertRaises(ValueError):
            prepare(self.project, self.root, migrate=True)
        self.assertEqual(self.local.resolve(), custom)


if __name__ == "__main__":
    unittest.main()
