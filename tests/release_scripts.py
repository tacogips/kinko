"""Check release packaging and hosted verification with local fixtures."""

import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import platform
import re
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
import tomllib
import unittest
from unittest.mock import patch
import zipfile

import oracle

ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = ROOT / "scripts"
PACKAGE = "tests/errno_vectors"
TARGETS = ("darwin_arm64", "linux_amd64", "linux_arm64")
BREW_TARGETS = {
    "darwin_arm64": "darwin-arm64",
    "linux_arm64": "linux-arm64",
    "linux_amd64": "linux-x64",
}
NOTICES = ("THIRD_PARTY_LICENSES", "RUST_LIBRARY_LICENSES.html")

# Use the build's checks on the archived bytes as well as on the first publication.
HELPER_SPEC = importlib.util.spec_from_file_location("build_helper", SCRIPTS / "build-helper.py")
BUILD_HELPER = importlib.util.module_from_spec(HELPER_SPEC)
HELPER_SPEC.loader.exec_module(BUILD_HELPER)


def command(*args, cwd=ROOT, env=None, expect_success=True, umask=-1):
    result = subprocess.run(args, cwd=cwd, env=env, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True, timeout=480, umask=umask)
    if (result.returncode == 0) != expect_success:
        raise AssertionError(f"{args}: unexpected exit {result.returncode}\n{result.stdout}")
    return result.stdout


def script(name, *args, **kwargs):
    return command("bash", SCRIPTS / name, *args, **kwargs)


def pack(path, *members, **kwargs):
    return command(sys.executable, "-IB", SCRIPTS / "pack-archive.py", path, *members, **kwargs)


def workflow():
    return json.loads(command(
        "ruby", "-ryaml", "-rjson", "-e", "puts JSON.generate(YAML.load_file(ARGV.fetch(0)))",
        ROOT / ".github/workflows/verify.yml",
    ))


def digest(archive):
    with archive.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def checksum_line(path):
    return f"{digest(path)}  {path.name}\n"


def archive_members(path):
    """Validate the deterministic metadata and return member contents and modes."""
    if path.suffix == ".zip":
        with zipfile.ZipFile(path) as archive:
            entries = archive.infolist()
            assert [entry.filename for entry in entries] == sorted({entry.filename for entry in entries})
            result = {}
            for entry in entries:
                assert entry.date_time == (1980, 1, 1, 0, 0, 0)
                assert entry.create_system == 3
                assert entry.compress_type == zipfile.ZIP_DEFLATED
                mode = entry.external_attr >> 16
                assert stat.S_ISREG(mode)
                result[entry.filename] = (archive.read(entry), stat.S_IMODE(mode))
            return result
    with path.open("rb") as stream:
        header = stream.read(10)
    assert header == bytes.fromhex("1f8b08000000000002ff")
    with tarfile.open(path, "r:gz") as archive:
        entries = archive.getmembers()
        assert [entry.name for entry in entries] == sorted({entry.name for entry in entries})
        result = {}
        for entry in entries:
            assert entry.isfile() and not entry.pax_headers
            assert (entry.uid, entry.gid, entry.uname, entry.gname, entry.mtime) == (0, 0, "", "", 0)
            with archive.extractfile(entry) as stream:
                result[entry.name] = (stream.read(), entry.mode)
        return result


def check_target(binary, target):
    description = command("file", "-b", binary)
    machine = "ARM aarch64" if target == "linux_arm64" else "arm64" if target.endswith("arm64") else "x86-64"
    if target.startswith("darwin_"):
        assert "Mach-O 64-bit executable" in description, description
        assert machine.replace("-", "_") in description, description
        commands = command("otool", "-l", binary)
        assert re.search(r"cmd LC_BUILD_VERSION\s+cmdsize \d+\s+platform \S+\s+minos 13\.0\b",
                         commands), commands
        for line in command("otool", "-L", binary).splitlines()[1:]:
            assert line.strip().startswith(("/usr/lib/", "/System/Library/")), line
    else:
        assert "ELF 64-bit" in description and machine in description, description
        assert "statically linked" in description, description


def archive_program_names(archive, homebrew):
    if homebrew:
        return ("bin/kinko", "libexec/kinko-iroh")
    return (archive.name.removesuffix(".tar.gz"), "kinko-iroh")


def archive_payload(archive, homebrew):
    programs = archive_program_names(archive, homebrew)
    expected = dict.fromkeys(programs, 0o755) | dict.fromkeys(NOTICES, 0o644)
    if homebrew:
        expected["README.md"] = 0o644
    members = archive_members(archive)
    assert set(members) == set(expected), f"{archive.name}: unexpected inventory {members.keys()}"
    for name, mode in expected.items():
        assert members[name][1] == mode, f"{archive.name}: wrong mode for {name}"
    for name in NOTICES:
        assert members[name][0], f"{archive.name}: empty {name}"
    return {name: content for name, (content, _) in members.items()}


def check_version(binary, version, directory):
    data, config = directory / "data", directory / "bootstrap.toml"
    environment = dict(os.environ, KINKO_DATA_DIR=str(data), KINKO_CONFIG=str(config))
    probe = subprocess.run(
        [binary, "--kinko-dir", data, "--config", config, "version"],
        cwd=directory, env=environment, capture_output=True, timeout=10,
    )
    assert (probe.returncode, probe.stdout) == (0, (version + "\n").encode()), probe


def inspect_archive(archive, target, version, homebrew, expected_notices=None):
    payload = archive_payload(archive, homebrew)
    notices = {name: payload[name] for name in NOTICES}
    if expected_notices is not None:
        for name in NOTICES:
            assert notices[name] == expected_notices[name], f"{archive.name}: different {name}"
    if homebrew:
        assert payload["README.md"] == (ROOT / "README.md").read_bytes(), archive

    native = target == native_target()
    cli_name, helper_name = archive_program_names(archive, homebrew)
    with tempfile.TemporaryDirectory(prefix="kinko-delivery-inspect-") as tmp:
        directory = Path(tmp)
        binary, helper = directory / cli_name, directory / helper_name
        for executable, name in ((binary, cli_name), (helper, helper_name)):
            executable.parent.mkdir(parents=True, exist_ok=True)
            executable.write_bytes(payload[name])
            executable.chmod(0o755)
        check_target(binary, target)
        BUILD_HELPER.check_release(
            helper, tuple(target.split("_")), native,
            (Path.home(), ROOT, BUILD_HELPER._root(), ROOT / ".raven", archive.parent, directory),
        )
        if native:
            check_version(binary, version, directory)
    return notices


def release_archive(directory, version, target):
    return directory / f"kinko_{version}_{target}.tar.gz"


def homebrew_archive(directory, version, target):
    return directory / f"kinko-{version}-{BREW_TARGETS[target]}.tar.gz"


def check_release(directory, version):
    archives = {target: release_archive(directory, version, target) for target in TARGETS}
    all_archives = sorted(
        path for path in directory.iterdir()
        if path.is_file() and not path.is_symlink() and path.name.startswith("kinko_")
        and path.name.endswith(".tar.gz")
    )
    assert set(archives.values()) <= set(all_archives), "Missing release archives"
    assert (directory / "SHA256SUMS").read_text() == "".join(map(checksum_line, all_archives))
    notices = None
    for target, archive in archives.items():
        notices = inspect_archive(archive, target, version, False, notices)
        print(f"Verified {archive.name} for {target}")


def check_homebrew(directory, version):
    formula = (directory / "Formula/kinko.rb").read_text()
    assert f'version "{version}"' in formula
    assert "depends_on arch: :arm64" in formula
    assert "darwin-x64" not in formula
    notices = None
    for target in TARGETS:
        archive = homebrew_archive(directory, version, target)
        checksum = checksum_line(archive)
        assert archive.with_name(archive.name + ".sha256").read_text() == checksum
        assert f'/{archive.name}"\n      sha256 "{checksum.split()[0]}"' in formula
        notices = inspect_archive(archive, target, version, True, notices)
        print(f"Verified {archive.name}, sidecar and formula entry")


def compare_archives(release_dir, homebrew_dir, version):
    for target in TARGETS:
        release = release_archive(release_dir, version, target)
        homebrew = homebrew_archive(homebrew_dir, version, target)
        release_payload = archive_payload(release, False)
        homebrew_payload = archive_payload(homebrew, True)
        sources = (*archive_program_names(release, False), *NOTICES)
        destinations = (*archive_program_names(homebrew, True), *NOTICES)
        for source, destination in zip(sources, destinations, strict=True):
            assert release_payload[source] == homebrew_payload[destination], (
                f"{target}: {source} differs from {destination}"
            )
        print(f"Matched independent programs and notices for {target}")


def native_target():
    kernels = {"Darwin": "darwin", "Linux": "linux"}
    arch = "arm64" if platform.machine().lower() in ("arm64", "aarch64") else "amd64"
    return f"{kernels[platform.system()]}_{arch}"


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory(prefix="kinko-delivery- "))).resolve()
        self.version = "0.2026.12-test+fixture"
        self.env = dict(os.environ, RELEASE_VERSION=self.version)
        self.env.pop("RELEASE_BASE_URL", None)

    def helper_fixture(self, name, protocol=1, embed_path=None):
        directory = self.root / name / native_target()
        directory.mkdir(parents=True)
        source = directory / "hello.c"
        declaration = ""
        if embed_path:
            literal = json.dumps(str(embed_path), ensure_ascii=False)
            declaration = f"volatile const char local_path[] = {literal};"
        guard = "if (!local_path[0]) return 1;" if embed_path else ""
        source.write_text(f"""#include <unistd.h>
{declaration}
int main(void) {{
    {guard}
    const unsigned char hello[] = {{1, 2, 0, 0, 0, {protocol}, 0}};
    return write(STDOUT_FILENO, hello, sizeof hello) != sizeof hello;
}}
""", encoding="utf-8")
        binary = directory / "kinko-iroh"
        flags = ["-mmacosx-version-min=13.0"] if platform.system() == "Darwin" else ["-static", "-s"]
        command("cc", *flags, source, "-o", binary)
        return binary

    def test_version_uses_an_isolated_directory(self):
        binary = self.root / "fake kinko"
        binary.write_text(f"""#!/bin/sh
printf '%s\n' "$PWD" "$HOME" "$KINKO_DATA_DIR" "$KINKO_CONFIG" "$@" > version-call
printf '%s\n' '{self.version}'
""", encoding="ascii")
        binary.chmod(0o755)
        check_version(binary, self.version, self.root)
        data, config = str(self.root / "data"), str(self.root / "bootstrap.toml")
        self.assertEqual((self.root / "version-call").read_text().splitlines(), [
            str(self.root), os.environ["HOME"], data, config, "--kinko-dir", data, "--config", config, "version",
        ])
        with self.assertRaises(AssertionError):
            check_version(binary, "0.0.0", self.root)

    def test_release_raven_paths(self):
        checkout = self.root / "checkout"
        target_script = checkout / "scripts/build-target.sh"
        raven_script = checkout / "vendor/raven/cli/build_paths.py"
        for path in (target_script, raven_script):
            path.parent.mkdir(parents=True)
            shutil.copyfile(ROOT / path.relative_to(checkout), path)

        environment = dict(self.env, RAVEN_BUILD_ROOT=str(self.root / "builds"))
        environment.pop("RELEASE_DIR", None)
        expected = Path(command(sys.executable, "-IB", raven_script, "--project", checkout,
                                "--print-path", env=environment).strip())
        expected.parent.mkdir()
        expected.symlink_to(self.root, target_is_directory=True)
        argv = ("bash", "-ec", 'source "$1"; prepare_release_directory .raven/release',
                "release-test", target_script)
        self.assertIn("invalid configured Raven destination",
                      command(*argv, env=environment, expect_success=False))
        expected.unlink()

        for _ in range(2):
            self.assertEqual(command(*argv, env=environment).strip(), str(expected / "release"))
            self.assertTrue((checkout / ".raven/release").samefile(expected / "release"))

    @unittest.skipUnless(shutil.which("mise") and shutil.which("ruby"),
                         "The secret scan job test needs mise and Ruby on Unix")
    def test_secret_scan_uses_only_installed_gitleaks(self):
        steps = workflow()["jobs"]["secrets"]["steps"]
        scan = next(step for step in steps if "run" in step)
        workspace = self.root / "checkout"
        workspace.mkdir()
        shutil.copyfile(ROOT / "mise.toml", workspace / "mise.toml")
        mise_data = self.root / "mise-data"
        gitleaks = mise_data / "installs/gitleaks/8.24.0/gitleaks"
        gitleaks.parent.mkdir(parents=True)
        gitleaks.write_text("""#!/bin/sh
test "$#" -eq 3 && test "$1" = dir && test "$2" = --redact && test "$3" = . &&
    printf '%s\\n' 'gitleaks fixture ran'
""", encoding="ascii")
        gitleaks.chmod(0o755)
        global_config = self.root / "global-mise.toml"
        global_config.touch()
        environment = dict(self.env, MISE_OFFLINE="1", MISE_TRUSTED_CONFIG_PATHS=str(workspace),
                           MISE_DATA_DIR=str(mise_data), MISE_CONFIG_DIR=str(self.root / "mise-config"),
                           MISE_CACHE_DIR=str(self.root / "mise-cache"), MISE_STATE_DIR=str(self.root / "mise-state"),
                           MISE_GLOBAL_CONFIG_FILE=str(global_config))
        environment.pop("RAVEN_TOOL_LEAN", None)
        environment.update(scan.get("env", {}))
        output = command("bash", "-ec", scan["run"], cwd=workspace, env=environment)
        self.assertIn("gitleaks fixture ran\n", output)
        self.assertEqual(sorted(path.name for path in (mise_data / "installs").iterdir()), ["gitleaks"])

    def test_secret_scan_keeps_detecting_secrets_in_allowed_files(self):
        config = ROOT / ".gitleaks.toml"
        rules = tomllib.loads(config.read_text())["rules"]
        workspace = self.root / "scan-fixtures"
        workspace.mkdir()
        shutil.copyfile(config, workspace / config.name)
        fixture_paths = set()
        for allowlist in rules[0]["allowlists"]:
            for pattern in allowlist["paths"]:
                self.assertRegex(pattern, r"^\^.+\$$")
                relative = pattern[1:-1].replace(r"\.", ".").replace(r"\-", "-")
                self.assertEqual(pattern, f"^{re.escape(relative)}$")
                target = workspace / relative
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(ROOT / relative, target)
                fixture_paths.add(relative)
        self.assertTrue(fixture_paths)
        command("gitleaks", "dir", "--redact", ".", cwd=workspace)

        for relative in fixture_paths:
            dummy = hashlib.sha256(relative.encode()).hexdigest()
            with (workspace / relative).open("a", encoding="utf-8") as fixture:
                fixture.write('\napi_key = "' + dummy + '"\n')
        report = self.root / "planted-findings.json"
        command("gitleaks", "dir", "--redact", "--report-format", "json", "--report-path", report, ".",
                cwd=workspace, expect_success=False)
        findings = json.loads(report.read_text())
        self.assertEqual({(finding["File"], finding["RuleID"]) for finding in findings},
                         {(path, "generic-api-key") for path in fixture_paths})

    @unittest.skipUnless(shutil.which("ruby"), "The workflow test needs Ruby")
    def test_only_hosted_macos_test_selects_oracle_vectors(self):
        config = workflow()
        mode = "KINKO_CI_ORACLE_MODE"
        self.assertNotIn(mode, config.get("env", {}))
        selections = []
        for job, entry in config["jobs"].items():
            self.assertNotIn(mode, entry.get("env", {}))
            for step in entry["steps"]:
                if mode in step.get("env", {}):
                    selections.append((job, step.get("run"), step["env"][mode]))
        self.assertEqual(selections, [("macos", "mise run test", "vectors")])
        commands = [step["run"] for step in config["jobs"]["macos"]["steps"] if "run" in step]
        self.assertLess(commands.index("mise run test"),
                        commands.index("ODIN_CHECK_RELEASE=1 mise run verify:safety"))

    @unittest.skipUnless(shutil.which("ruby"), "The workflow test needs Ruby")
    def test_hosted_jobs_prepare_only_the_toolchains_they_need(self):
        config = workflow()
        self.assertEqual(config["permissions"], {"contents": "read"})
        macos, archives = (config["jobs"][name] for name in ("macos", "archives"))
        self.assertEqual(macos["timeout-minutes"], 180)
        self.assertEqual(archives["timeout-minutes"], 60)
        self.assertEqual(archives["strategy"]["matrix"], {"kind": ["release", "homebrew"]})
        for name, job in config["jobs"].items():
            for step in job["steps"]:
                if "uses" in step:
                    self.assertRegex(step["uses"], r"@[0-9a-f]{40}$")
                    if step["uses"].startswith("actions/checkout@"):
                        self.assertFalse(step["with"]["persist-credentials"])
            commands = [step["run"] for step in job["steps"] if "run" in step]
            if name in ("macos", "archives"):
                preparation = commands.index("mise run helper:prepare")
                setup = next(i for i, run in enumerate(commands) if "rustup toolchain install" in run)
                self.assertLess(setup, preparation)
                for i, run in enumerate(commands):
                    if "mise run test" in run or "scripts/build-" in run:
                        self.assertLess(preparation, i)
                self.assertEqual("--target" in commands[setup], name == "archives")
            if name == "linux":
                self.assertEqual(commands, ["mise run vet"])
        cache = next(step for step in macos["steps"] if step.get("uses", "").startswith("actions/cache@"))
        self.assertIn("'scripts/check_run.py'", cache["with"]["key"])

    def test_missing_live_oracle_is_an_error_by_default(self):
        guard = self.root / "kinko-go"
        binary = self.root / "kinko-go.bin"
        with (patch.dict(os.environ), patch.object(oracle, "ORACLE", guard),
              patch.object(oracle, "ORACLE_BIN", binary), oracle.Root(self.root / "scenario") as root,
              patch.object(oracle.subprocess, "Popen") as launch):
            os.environ.pop("KINKO_CI_ORACLE_MODE", None)
            for program in (guard, binary):
                with self.subTest(program=program.name), self.assertRaises(FileNotFoundError):
                    root.run(program, ["version"])
            launch.assert_not_called()

    def test_archive_metadata_and_reproducibility(self):
        text = self.root / "readme"
        executable = self.root / "app"
        text.write_bytes(b"release fixture\n")
        executable.write_bytes(bytes(range(256)) * 30)
        for extension in (".tar.gz", ".zip"):
            first, second = [self.root / (name + extension) for name in ("first", "second")]
            entries = ("bin/kinko", executable, "0755", "README.md", text, "0644")
            pack(first, *entries, umask=0o077)
            executable.chmod(0o600)
            text.chmod(0o700)
            os.utime(executable, (123456789, 123456789))
            os.utime(text, (946684800, 946684800))
            # Reversing the input order and changing the output name also leaves bytes equal.
            pack(second, *entries[3:], *entries[:3], umask=0o022)
            self.assertEqual(first.read_bytes(), second.read_bytes())
            self.assertEqual(archive_members(first), {
                "README.md": (text.read_bytes(), 0o644),
                "bin/kinko": (executable.read_bytes(), 0o755),
            })

    def test_invalid_archive_members_preserve_output(self):
        source = self.root / "source"
        source.write_bytes(b"payload")
        output = self.root / "archive.tar.gz"
        output.write_bytes(b"previous archive")
        cases = (
            ("../escape", source, "0644"),
            ("bin//name", source, "0644"),
            ("bin/name", source, "0644", "bin/name", source, "0644"),
            ("bin", source, "0644", "bin/name", source, "0644"),
            ("directory", self.root, "0644"),
            ("mode", source, "04755"),
            ("file", source),
        )
        for args in cases:
            with self.subTest(args=args):
                pack(output, *args, expect_success=False)
                self.assertEqual(output.read_bytes(), b"previous archive")
        link = self.root / "link"
        link.symlink_to(source)
        pack(output, "link", link, "0644", expect_success=False)
        self.assertEqual(output.read_bytes(), b"previous archive")

    def test_output_path_guards_and_arguments(self):
        target = native_target()
        system, arch = target.split("_")
        commands = (
            ("build-release.sh", "--package", PACKAGE, target),
            ("build-homebrew-release.sh", "--package", PACKAGE, "linux-x64"),
        )
        for argv in commands:
            result = script(*argv, cwd=self.root, env=dict(self.env, RELEASE_DIR="dist/no-write"),
                            expect_success=False)
            self.assertIn("refusing to write under dist/", result)
            self.assertIn("--helper-dir requires --package",
                          script(argv[0], "--helper-dir", self.root, argv[-1], env=self.env,
                                 expect_success=False))
        link = self.root / "alias"
        link.symlink_to(ROOT / "dist", target_is_directory=True)
        for argv in commands:
            self.assertIn("refusing to write under dist/",
                          script(*argv, env=dict(self.env, RELEASE_DIR=str(link / "no-write")),
                                 expect_success=False))
        self.assertIn("refusing to write under dist/",
                      script("build-target.sh", system, arch, link / "no-write", PACKAGE,
                             expect_success=False))
        output = self.root / "must not exist"
        self.assertIn("unsupported release target",
                      script("build-target.sh", system, "unsupported-arch", output, PACKAGE,
                             expect_success=False))
        self.assertIn("unsupported release target",
                      script("build-target.sh", "darwin", "amd64", output, PACKAGE,
                             expect_success=False))
        self.assertIn("unsupported Homebrew target",
                      script("build-homebrew-release.sh", "--package", PACKAGE, "darwin-x64",
                             expect_success=False))
        self.assertIn("unsafe release version",
                      script(*commands[0], env=dict(self.env, RELEASE_VERSION="../unsafe",
                                                    RELEASE_DIR=str(output)), expect_success=False))
        self.assertFalse(output.exists())

    def test_release_builder_and_manifest(self):
        target = native_target()
        output = self.root / "release output"
        output.mkdir()
        retained = output / "kinko_0.0.1_linux_arm64.tar.gz"
        sample = self.root / "retained binary"
        sample.write_bytes(b"older build")
        pack(retained, "kinko_0.0.1_linux_arm64", sample, "0755")
        # Use a relative RELEASE_DIR when the checkout and temp directory share a drive.
        try:
            release_dir = os.path.relpath(output, ROOT)
        except ValueError:
            release_dir = str(output)
        environment = dict(self.env, RELEASE_DIR=release_dir)
        fixture = self.helper_fixture("test helpers")
        script("build-release.sh", "--package", PACKAGE, "--helper-dir", fixture.parents[1],
               target, cwd=self.root, env=environment)
        name = f"kinko_{self.version}_{target}"
        archive = output / (name + ".tar.gz")
        member = name
        members = archive_members(archive)
        self.assertEqual(set(members), {member, "kinko-iroh", *NOTICES})
        self.assertEqual(members["kinko-iroh"], (fixture.read_bytes(), 0o755))
        content, mode = members[member]
        self.assertEqual(mode, 0o755)
        binary = self.root / member
        binary.write_bytes(content)
        binary.chmod(mode)
        notices = inspect_archive(archive, target, self.version, False)
        self.assertIn("native storage errors matched", command(binary))
        self.assertEqual((output / "SHA256SUMS").read_text(),
                         checksum_line(retained) + checksum_line(archive))
        registered = os.environ.get("KINKO_TEST_ERRNO_VECTORS")
        if registered:
            self.assertIn("native storage errors matched", command(registered))
            check_version(registered, (ROOT / "VERSION").read_text().strip(), self.root)

        entries = (member, binary, "0755")
        for license_name in NOTICES:
            path = self.root / license_name
            path.write_bytes(notices[license_name])
            entries += (license_name, path, "0644")
        bad_hello = self.helper_fixture("wrong protocol", protocol=2)
        local_path = self.helper_fixture("local path", embed_path=output)
        wrong_arch = self.root / "wrong architecture"
        image = bytearray(fixture.read_bytes())
        if target.startswith("darwin_"):
            self.assertEqual(image[:4], bytes.fromhex("cffaedfe"))
            image[4:8] = (0x01000012).to_bytes(4, "little")  # Mach-O PowerPC64
        else:
            self.assertEqual(image[:4], b"\x7fELF")
            image[18:20] = (243).to_bytes(2, "little")  # ELF RISC-V
        wrong_arch.write_bytes(image)
        cases = (
            (entries, AssertionError, "unexpected inventory"),
            ((*entries, "kinko-iroh", fixture, "0644"), AssertionError, "wrong mode for kinko-iroh"),
            ((*entries, "kinko-iroh", fixture, "0755", "extra", sample, "0644"),
             AssertionError, "unexpected inventory"),
            ((*entries, "kinko-iroh", wrong_arch, "0755"), BUILD_HELPER.BuildError, "Wrong helper architecture"),
            ((*entries, "kinko-iroh", bad_hello, "0755"), BUILD_HELPER.BuildError, "did not send its hello"),
            ((*entries, "kinko-iroh", local_path, "0755"), BUILD_HELPER.BuildError, "embeds a local path"),
        )
        for layout, error, message in cases:
            with self.subTest(message=message):
                pack(archive, *layout)
                with self.assertRaisesRegex(error, message):
                    inspect_archive(archive, target, self.version, False)
        path = self.root / NOTICES[0]
        path.write_bytes(b"different terms\n")
        pack(archive, *entries, "kinko-iroh", fixture, "0755")
        with self.assertRaisesRegex(AssertionError, f"different {NOTICES[0]}"):
            inspect_archive(archive, target, self.version, False, notices)

    def test_homebrew_builder_and_formula(self):
        system, arch = native_target().split("_")
        native = f"{system}-{'x64' if arch == 'amd64' else arch}"
        output = self.root / "homebrew output"
        environment = dict(self.env, RELEASE_DIR=os.path.relpath(output, ROOT))
        fixture = self.helper_fixture("test helpers")
        script("build-homebrew-release.sh", "--helper-dir", fixture.parents[1], "--package", PACKAGE,
               cwd=self.root, env=environment)
        expected = {}
        sample = self.root / "small binary"
        sample.write_bytes(b"foreign target fixture")
        for target in BREW_TARGETS.values():
            archive = output / f"kinko-{self.version}-{target}.tar.gz"
            sidecar = archive.with_name(archive.name + ".sha256")
            if target == native:
                self.assertEqual(sidecar.read_text(), checksum_line(archive))
                members = archive_members(archive)
                self.assertEqual(set(members), {"README.md", "bin/kinko", "libexec/kinko-iroh", *NOTICES})
                self.assertEqual(members["README.md"], ((ROOT / "README.md").read_bytes(), 0o644))
                self.assertEqual(members["libexec/kinko-iroh"], (fixture.read_bytes(), 0o755))
                inspect_archive(archive, native_target(), self.version, True)
            else:
                pack(archive, "bin/kinko", sample, "0755", "README.md", ROOT / "README.md", "0644")
                sidecar.write_text(checksum_line(archive), encoding="ascii")
            expected[archive.name] = digest(archive)
        script("render-homebrew-formula.sh", self.version, cwd=self.root, env=environment)
        formula = output / "Formula/kinko.rb"
        rendered = formula.read_text()
        for name, check in expected.items():
            url = f"https://github.com/tacogips/kinko/releases/download/v{self.version}/{name}"
            self.assertIn(f'url "{url}"\n      sha256 "{check}"', rendered)
        self.assertIn(f'version "{self.version}"', rendered)
        self.assertIn('bin.install "bin/kinko"', rendered)
        self.assertIn('libexec.install "libexec/kinko-iroh"', rendered)
        self.assertIn('prefix.install "THIRD_PARTY_LICENSES", "RUST_LIBRARY_LICENSES.html"', rendered)
        self.assertIn('assert_predicate libexec/"kinko-iroh", :executable?', rendered)
        if shutil.which("ruby"):
            self.assertIn("Syntax OK", command("ruby", "-c", formula))
        other_formula = self.root / "custom Formula.rb"
        custom = dict(environment, RELEASE_BASE_URL="https://example.com/releases/")
        script("render-homebrew-formula.sh", self.version, other_formula, env=custom)
        self.assertIn('url "https://example.com/releases/kinko-', other_formula.read_text())
        sidecar.write_text("invalid checksum\n", encoding="ascii")
        self.assertIn("invalid checksum file",
                      script("render-homebrew-formula.sh", self.version, cwd=self.root,
                             env=environment, expect_success=False))
        self.assertEqual(formula.read_text(), rendered)

    def test_compare_archives_rejects_either_changed_program(self):
        release_dir, homebrew_dir = self.root / "release", self.root / "homebrew"
        release_dir.mkdir()
        homebrew_dir.mkdir()
        binary, helper, changed, notice = (self.root / name for name in ("binary", "helper", "changed", "notice"))
        for path in (binary, helper, changed, notice):
            path.write_text(path.name, encoding="ascii")
        licenses = tuple(item for name in NOTICES for item in (name, notice, "0644"))
        for target in TARGETS:
            release = release_archive(release_dir, self.version, target)
            homebrew = homebrew_archive(homebrew_dir, self.version, target)
            pack(release, release.name.removesuffix(".tar.gz"), binary, "0755",
                 "kinko-iroh", helper, "0755", *licenses)
            pack(homebrew, "bin/kinko", binary, "0755", "libexec/kinko-iroh", helper, "0755",
                 "README.md", ROOT / "README.md", "0644", *licenses)
        compare_archives(release_dir, homebrew_dir, self.version)
        for app, sidecar, expected in ((changed, helper, "bin/kinko"), (binary, changed, "libexec/kinko-iroh")):
            pack(homebrew, "bin/kinko", app, "0755", "libexec/kinko-iroh", sidecar, "0755",
                 "README.md", ROOT / "README.md", "0644", *licenses)
            with self.assertRaisesRegex(AssertionError, f"differs from {expected}"):
                compare_archives(release_dir, homebrew_dir, self.version)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--check-release", type=Path)
    mode.add_argument("--check-homebrew", type=Path)
    mode.add_argument("--compare", nargs=2, type=Path, metavar=("RELEASE_DIR", "HOMEBREW_DIR"))
    parser.add_argument("--version", default=(ROOT / "VERSION").read_text().strip())
    args = parser.parse_args()
    if args.check_release:
        check_release(args.check_release, args.version)
    elif args.check_homebrew:
        check_homebrew(args.check_homebrew, args.version)
    elif args.compare:
        compare_archives(*args.compare, args.version)
    else:
        unittest.main(argv=[sys.argv[0]], verbosity=2)
