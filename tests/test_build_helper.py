"""Exercise build-helper's process and publication contracts without a toolchain."""
from contextlib import chdir, redirect_stdout
import importlib.util
import io
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import tomllib
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
SPEC = importlib.util.spec_from_file_location("build_helper", ROOT / "scripts/build-helper.py")
build = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(build)


class BuildHelperTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="build-helper tests ")
        self.addCleanup(tmp.cleanup)
        self.directory = Path(tmp.name).resolve()
        self.root = self.directory / "checkout with spaces"
        self.crate = self.root / "helper/kinko-iroh"
        self.crate.mkdir(parents=True)
        self.record = self.directory / "record.jsonl"
        self.root.joinpath("mise.toml").write_text('[tools]\nzig = "0.17.0"\n')
        self.crate.joinpath("rust-toolchain.toml").write_text('[toolchain]\nchannel = "1.99.1"\n')
        self.crate.joinpath("Cargo.toml").touch()
        self.sysroot = self.directory / "private toolchain"
        self.bin = self.sysroot / "bin"
        self.bin.mkdir(parents=True)
        for target in (*build.TARGETS.values(), "x86_64-unknown-linux-gnu"):
            library = self.sysroot / "lib/rustlib" / target / "lib"
            library.mkdir(parents=True)
            (library / "libstd-fixture.rlib").write_bytes(b"stdlib fixture")
        self.tool_settings = self.directory / "settings.json"
        self.settings = {"version": "1.99.1", "host": "aarch64-apple-darwin", "cache": True}
        self.persist()
        self.zig = self.directory / "zig's folder" / "zig-real"
        self.zig.parent.mkdir()
        self.zig_lib = self.zig.parent / "lib"
        (self.zig_lib / "libc/musl").mkdir(parents=True)
        (self.zig_lib / "libc/musl/COPYRIGHT").touch()

        patcher = patch.multiple(build, ROOT=self.root, CRATE=self.crate)
        patcher.start()
        self.addCleanup(patcher.stop)
        env = patch.dict(os.environ, {
            "HOME": str(self.directory / "home"),
            "PATH": str(self.bin),
            "RAVEN_BUILD_ROOT": str(self.directory / "raven build"),
            "ODIN_BUILD_ROOT": str(self.directory / "odin output"),
            "RUSTC_WRAPPER": "/never/run",
            "RUSTC_WORKSPACE_WRAPPER": "/never/run",
            "ZIG_LIB_DIR": "/never/use",
            "UNRELATED_VAR": "ignored",
            "KINKO_HELPER_JOBS": "3",
        }, clear=True)
        env.start()
        self.addCleanup(env.stop)

        raven = self.root / "bin/raven"
        raven.parent.mkdir(parents=True)
        shutil.copy2(ROOT / "bin/raven", raven)
        subprocess.run([raven, "builds", "prepare", "--project", self.root], check=True, stdout=subprocess.DEVNULL)
        self.raven = (self.root / ".raven").resolve()
        self.make_tools()

    def persist(self):
        self.tool_settings.write_text(json.dumps(self.settings))

    def fake(self, executable, source):
        executable.write_text(
            f"#!/bin/sh\nexec {shlex.quote(sys.executable)} -IB -c {shlex.quote(source)} \"$@\"\n"
        )
        executable.chmod(0o700)

    def make_tools(self):
        header = f"""import json, os, subprocess, sys
from pathlib import Path
record = Path({str(self.record)!r})
settings = json.loads(Path({str(self.tool_settings)!r}).read_text())
args = sys.argv[1:]
def log(name):
    with record.open("a") as stream:
        print(json.dumps(dict(tool=name, args=args, cwd=os.getcwd(), env=dict(os.environ))), file=stream)
"""
        self.fake(self.bin / "rustc", header + f"""log("rustc")
if args == ["--print", "sysroot"]:
    print({str(self.sysroot)!r})
elif args == ["--version"]:
    print("rustc", settings["version"], "(fake)")
elif args == ["-vV"]:
    print("host:", settings["host"])
else:
    sys.exit(7)
""")
        self.fake(self.bin / "cargo", header + """log("cargo")
if args[0] == "fetch" and "--offline" in args and not settings["cache"]:
    sys.exit(91)
if args[0] in ["build", "test"]:
    target = args[args.index("--target") + 1]
    for name, extra in [("CC", ["--target=drop", "unchanged space"]), ("AR", ["unchanged space"])]:
        wrapper = os.environ.get(name + "_" + target.replace("-", "_"))
        if wrapper:
            subprocess.run([wrapper, *extra], check=True)
    target_dir = Path(args[args.index("--target-dir") + 1])
    binary = target_dir / target / ("release" if "--release" in args else "debug") / "kinko-iroh"
    binary.parent.mkdir(parents=True, exist_ok=True)
    binary.write_bytes(("fake program " + target + settings.get("payload", "")).encode())
    binary.chmod(0o755)
""")
        self.fake(self.bin / "zig", header + f"""log("zig-shim")
print('.{{')
print('    .zig_exe = "' + {str(self.zig)!r} + '",')
print('    .lib_dir = "' + {str(self.zig_lib)!r} + '",')
print('    .version = "' + settings.get("zig", "0.17.0") + '",')
print('}}')
""")
        self.fake(self.zig, header + 'log("zig-real")\n')

    def records(self, tool=None):
        if not self.record.exists():
            return []
        rows = [json.loads(line) for line in self.record.read_text().splitlines()]
        return [row for row in rows if tool is None or row["tool"] == tool]

    def invoke(self, args, system="Darwin", machine="arm64"):
        with patch.object(build.platform, "system", return_value=system), (
            patch.object(build.platform, "machine", return_value=machine)
        ):
            with redirect_stdout(io.StringIO()) as stdout:
                result = build.main(args)
            return result, stdout.getvalue().splitlines()

    def test_host_matrix_and_build_environments(self):
        for (system, machine), key in build.HOSTS.items():
            with self.subTest(system=system, machine=machine):
                target = build.TARGETS[key]
                linux = system == "Linux"
                actual_host = target.replace("-musl", "-gnu")
                self.settings["host"] = actual_host
                self.persist()
                for args in ([], ["--release"], ["--test", "name", "--", "--nocapture"]):
                    with patch.object(build, "check_release") as checks:
                        code, output = self.invoke(args, system, machine)
                    self.assertEqual(code, 0)
                    argv = self.records("cargo")[-1]["args"]
                    self.assertEqual(argv[:7], [
                        "test" if args[:1] == ["--test"] else "build",
                        "--locked", "--offline", "-j", "3", "--target", target,
                    ])
                    self.assertEqual(argv[9:11], ["--manifest-path", str(self.crate / "Cargo.toml")])
                    self.assertEqual(argv[11:], args[1:] if args[:1] == ["--test"] else args)
                    env = self.records("cargo")[-1]["env"]
                    # The shell, Python and macOS add these inside the fake tool.
                    for added in ("LC_CTYPE", "PWD", "SHLVL", "__CF_USER_TEXT_ENCODING"):
                        env.pop(added, None)
                    expected = {
                        "HOME", "PATH", "TMPDIR", "CARGO_HOME", "RUSTC",
                        "CARGO_NET_OFFLINE", "CARGO_BUILD_BUILD_DIR", "CARGO_ENCODED_RUSTFLAGS",
                    }
                    if linux:
                        suffix = target.replace("-", "_")
                        expected.update({
                            f"CC_{suffix}", f"AR_{suffix}", "ZIG_LOCAL_CACHE_DIR", "ZIG_GLOBAL_CACHE_DIR",
                        })
                    else:
                        expected.add("MACOSX_DEPLOYMENT_TARGET")
                        self.assertEqual(env["MACOSX_DEPLOYMENT_TARGET"], "13.0")
                    self.assertEqual(set(env), expected)
                    self.assertEqual(self.records("cargo")[-1]["cwd"], "/")
                    self.assertEqual(env["CARGO_NET_OFFLINE"], "true")
                    self.assertEqual(env["PATH"], f"{self.bin}:/usr/bin:/bin")
                    self.assertEqual(env["CARGO_HOME"], str(self.raven / "cargo/home"))
                    self.assertFalse(Path(env["TMPDIR"]).exists())
                    self.assertEqual(argv[8], str(self.raven / "cargo" / ("release" if args == ["--release"] else "dev")))
                    flags = env["CARGO_ENCODED_RUSTFLAGS"].split("\x1f")
                    if args == ["--release"]:
                        self.assertIn(f"--remap-path-prefix={self.crate}=/kinko-iroh", flags)
                        self.assertEqual(checks.call_args.args[1:3], (key, True))
                    else:
                        checks.assert_not_called()
                    if linux:
                        self.assertIn("-Clinker=rust-lld", flags)
                        self.assertIn("-Clink-self-contained=yes", flags)
                        self.assertEqual("ZIG_LIB_DIR" in self.records("zig-shim")[-1]["env"], False)
                        self.assertEqual(self.records("zig-real")[-2]["args"], [
                            "cc", "-target", f"{target.split('-')[0]}-linux-musl", "unchanged space",
                        ])
                        self.assertEqual(self.records("zig-real")[-1]["args"], ["ar", "unchanged space"])
                    elif args != ["--release"]:
                        self.assertEqual(flags, [""])
                    if args[:1] == ["--test"]:
                        self.assertEqual(output, [])
                    else:
                        self.assertEqual(len(output), 1)
                        prefix, program = output[0].split(": ", 1)
                        self.assertEqual(prefix, "Program")
                        binary = Path(program)
                        self.assertEqual(binary.name, "kinko-iroh")
                        self.assertTrue(binary.is_relative_to(Path(os.environ["ODIN_BUILD_ROOT"])))
                        self.assertTrue(os.access(binary, os.X_OK))

        count = len(self.records())
        self.assertEqual(self.invoke([], "Plan9", "amd64")[0], 1)
        self.assertEqual(len(self.records()), count)

    def test_fetch_uses_all_targets_and_needs_network_only_on_cache_miss(self):
        for system, machine, extra in (("Darwin", "arm64", []), ("Linux", "x86_64", ["x86_64-unknown-linux-gnu"])):
            self.settings["host"] = extra[0] if extra else "aarch64-apple-darwin"
            self.settings["cache"] = False
            self.persist()
            self.assertEqual(self.invoke(["--fetch"], system, machine), (0, []))
            offline, online = self.records("cargo")[-2:]
            self.assertEqual(offline["args"], [*online["args"], "--offline"])
            self.assertIn("--locked", online["args"])
            targets = [online["args"][i + 1] for i, arg in enumerate(online["args"]) if arg == "--target"]
            self.assertEqual(targets, [*build.TARGETS.values(), *extra])
            self.assertNotIn("CARGO_NET_OFFLINE", online["env"])
            self.settings["cache"] = True
            self.persist()
            previous = len(self.records("cargo"))
            self.assertEqual(self.invoke(["--fetch"], system, machine), (0, []))
            self.assertEqual(len(self.records("cargo")), previous + 1)

    def test_incomplete_cache_never_uses_network(self):
        self.settings["cache"] = False
        self.persist()
        out = self.directory / "existing release"
        out.write_bytes(b"old")
        for args in ([], ["--release"], ["--test"], ["--notices", str(out)], [
            "--target", "linux", "arm64", str(out),
        ]):
            self.assertEqual(self.invoke(args), (1, []))
        self.assertEqual(out.read_bytes(), b"old")
        self.assertEqual(len(self.records("cargo")), 5)
        for row in self.records("cargo"):
            self.assertEqual(row["args"][0], "fetch")
            self.assertIn("--offline", row["args"])
            self.assertEqual(row["env"]["CARGO_NET_OFFLINE"], "true")

    def test_tool_diagnostics_and_darwin_does_not_call_zig(self):
        self.settings["version"] = "0.0.0"
        self.persist()
        self.assertEqual(self.invoke([]), (1, []))
        self.assertFalse(self.records("cargo"))
        self.settings["version"] = "1.99.1"
        self.settings["zig"] = "0.0.1"
        self.persist()
        missing = self.sysroot / "lib/rustlib/aarch64-unknown-linux-musl/lib"
        std = missing / "libstd-fixture.rlib"
        std.unlink()
        self.assertEqual(self.invoke([], "Linux", "arm64"), (1, []))
        std.touch()
        self.assertEqual(self.invoke([], "Linux", "arm64"), (1, []))
        self.assertFalse(self.records("cargo"))
        self.assertEqual(self.invoke(["--fetch"]), (0, []))
        std.write_bytes(b"stdlib fixture")
        self.assertEqual(self.invoke([], "Linux", "arm64"), (1, []))
        (self.bin / "zig").unlink()
        self.assertEqual(self.invoke([], "Linux", "arm64"), (1, []))
        previous = len(self.records("zig-shim"))
        self.assertEqual(self.invoke([])[0], 0)
        self.assertEqual(len(self.records("zig-shim")), previous)
        shim = self.records("rustc")[0]
        self.assertEqual(shim["cwd"], str(self.crate))
        self.assertEqual(shim["env"]["RUSTUP_AUTO_INSTALL"], "0")
        self.assertNotIn("CARGO_HOME", shim["env"])

    def test_mise_provides_the_pinned_rust(self):
        with (ROOT / "mise.toml").open("rb") as tools, (ROOT / "helper/kinko-iroh/rust-toolchain.toml").open("rb") as pin:
            self.assertEqual(tomllib.load(tools)["tools"]["rust"], tomllib.load(pin)["toolchain"]["channel"])

    def test_rustup_shim_preserves_caller_homes(self):
        caller_homes = {
            "RUSTUP_HOME": str(self.directory / "caller rustup"),
            "CARGO_HOME": str(self.directory / "caller cargo"),
        }
        with patch.dict(os.environ, caller_homes):
            self.assertEqual(self.invoke(["--fetch"]), (0, []))
        shim, *direct = self.records("rustc")
        self.assertEqual(shim["args"], ["--print", "sysroot"])
        self.assertEqual(shim["env"]["RUSTUP_AUTO_INSTALL"], "0")
        for variable, value in caller_homes.items():
            self.assertEqual(shim["env"][variable], value)
            for call in direct:
                self.assertNotIn(variable, call["env"])
        cargo = self.records("cargo")[-1]
        self.assertNotIn("RUSTUP_HOME", cargo["env"])
        self.assertEqual(cargo["env"]["CARGO_HOME"], str(self.raven / "cargo/home"))

    def test_isolated_python_reaches_notice_metadata(self):
        scripts = self.root / "scripts"
        scripts.mkdir()
        for name in ("build-helper.py", "odin_paths.py", "helper_notices.py"):
            shutil.copyfile(ROOT / "scripts" / name, scripts / name)
        # Stop at metadata after the notice generator has been imported.
        self.fake(self.bin / "cargo", "import sys\nsys.exit(91 if sys.argv[1] == 'metadata' else 0)\n")
        output = self.directory / "notices"
        reply = subprocess.run(
            [sys.executable, "-IB", scripts / "build-helper.py", "--notices", output],
            cwd=self.directory, capture_output=True, text=True,
        )
        self.assertEqual(reply.returncode, 91, reply.stderr)

    def test_target_checks_before_replace_and_removes_independent_build(self):
        out = self.directory / "archive staging" / "old program"
        out.parent.mkdir()
        out.write_bytes(b"old")
        self.assertEqual(self.invoke(["--target", "darwin", "amd64", str(out)]), (2, []))
        self.assertEqual(self.invoke([], "Darwin", "x86_64"), (1, []))
        args = ["--target", "darwin", "arm64", str(out)]
        with patch.object(build, "check_release", side_effect=build.BuildError("a rejected binary")):
            self.assertEqual(self.invoke(args), (1, []))
        self.assertEqual(out.read_bytes(), b"old")
        with patch.object(build, "check_release") as check:
            self.assertEqual(self.invoke(args), (0, []))
        checked, key, native, _ = check.call_args.args
        self.assertEqual((key, native), (("darwin", "arm64"), True))
        self.assertTrue(checked.is_relative_to(out.parent))
        self.assertFalse(checked.parent.exists())
        self.assertEqual(list(out.parent.iterdir()), [out])
        self.assertEqual(out.read_bytes(), b"fake program aarch64-apple-darwin")
        self.assertEqual(out.stat().st_mode & 0o777, 0o755)

    def test_refuses_bad_raven_placements_without_writing(self):
        link = self.root / ".raven"
        link.unlink()
        self.assertEqual(self.invoke([]), (1, []))
        self.assertFalse(link.exists())
        link.mkdir()
        self.assertEqual(self.invoke([]), (1, []))
        self.assertEqual(list(link.iterdir()), [])
        link.rmdir()
        link.symlink_to(self.directory)
        self.assertEqual(self.invoke([]), (1, []))
        self.assertEqual(link.resolve(), self.directory)
        self.assertFalse(self.records())

    def test_default_output_and_invalid_arguments(self):
        del os.environ["ODIN_BUILD_ROOT"]
        code, output = self.invoke([])
        self.assertEqual(code, 0)
        binary = Path(output[0].removeprefix("Program: "))
        self.assertTrue(binary.is_relative_to(Path.home() / ".builds/odin/helper"))
        before = len(self.records())
        with chdir(self.directory):
            for args in (
                ["--bogus"], ["--release", "--bogus"], ["--release", "--test"],
                ["--target", "linux", "wrong", "output"],
                ["--target", "darwin", "arm64", ""], ["--notices", ""],
            ):
                with self.subTest(args=args):
                    self.assertEqual(self.invoke(args), (2, []))
        self.assertEqual(len(self.records()), before)

    def test_published_programs_survive_later_builds(self):
        code, output = self.invoke([])
        self.assertEqual(code, 0)
        first = Path(output[0].removeprefix("Program: "))
        original = first.read_bytes()
        self.settings["payload"] = " changed"
        self.persist()
        code, output = self.invoke([])
        self.assertEqual(code, 0)
        second = Path(output[0].removeprefix("Program: "))
        self.assertNotEqual(first, second)
        self.assertEqual(first.read_bytes(), original)
        self.assertEqual(second.read_bytes(), original + b" changed")


if __name__ == "__main__":
    unittest.main()
