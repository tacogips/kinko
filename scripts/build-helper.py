"""Build, test or inventory the pinned kinko-iroh helper."""
from contextlib import ExitStack
import fcntl
import hashlib
import os
from pathlib import Path
import platform
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import tomllib

# The release scripts use Python's isolated mode, which omits this directory.
sys.path.insert(0, str(Path(__file__).resolve().parent))
from odin_paths import _root

ROOT = Path(__file__).resolve().parents[1]
CRATE = ROOT / "helper/kinko-iroh"
TARGETS = {
    ("darwin", "arm64"): "aarch64-apple-darwin",
    ("linux", "arm64"): "aarch64-unknown-linux-musl",
    ("linux", "amd64"): "x86_64-unknown-linux-musl",
}
HOSTS = {
    ("Darwin", "arm64"): ("darwin", "arm64"),
    ("Linux", "aarch64"): ("linux", "arm64"),
    ("Linux", "arm64"): ("linux", "arm64"),
    ("Linux", "x86_64"): ("linux", "amd64"),
}
HELLO = bytes.fromhex("01 02 00 00 00 01 00")
BIN_NAME = "kinko-iroh"


class BuildError(Exception):
    pass


def parse(argv):
    match argv:
        case []:
            return "dev", None
        case ["--release"] | ["--fetch"]:
            return argv[0][2:], None
        case ["--test", *args]:
            return "test", args
        case ["--target", system, arch, out] if (system, arch) in TARGETS and out and not out.startswith("-"):
            return "target", ((system, arch), Path(out).absolute())
        case ["--notices", out] if out and not out.startswith("-"):
            return "notices", Path(out).absolute()
    raise ValueError("usage: build-helper.py [--release | --target OS ARCH OUT | --fetch | --test [ARGS] | --notices DIR]")


def host_target():
    system, machine = platform.system(), platform.machine()
    key = HOSTS.get((system, machine))
    if key is None:
        raise BuildError(f"The helper program cannot be built on {system} {machine}.")
    return key


def raven_home():
    link = ROOT / ".raven"
    try:
        script = ROOT / "vendor/raven/cli/build_paths.py"
        cmd = [sys.executable, "-IB", script, "--project", ROOT]
        expected, active = (
            Path(subprocess.check_output([*cmd, flag], text=True, stderr=subprocess.DEVNULL).rstrip("\n"))
            for flag in ("--print-path", "--print-home")
        )
        if link.is_symlink() and link.is_dir() and not expected.is_symlink() and active == expected == link.resolve():
            return active
    except (OSError, subprocess.CalledProcessError):
        pass
    raise BuildError('Invalid Raven placement. Run "mise run builds:prepare".')


def read_toml(path):
    with path.open("rb") as source:
        return tomllib.load(source)


def toolchain(raven, version, targets, host):
    missing = targets[0]
    try:
        host_triple = TARGETS[host].removesuffix("-musl") + "-gnu" if host[0] == "linux" else TARGETS[host]
        sysroot = raven / "rust/rustup/toolchains" / f"{version}-{host_triple}"
        if not sysroot.exists():
            shim_env = dict(os.environ, RUSTUP_AUTO_INSTALL="0")
            sysroot = Path(subprocess.check_output(
                ["rustc", "--print", "sysroot"], cwd=CRATE, env=shim_env, text=True,
                stderr=subprocess.DEVNULL,
            ).rstrip("\n"))
        rustc = sysroot / "bin/rustc"
        cargo = sysroot / "bin/cargo"
        if not sysroot.is_absolute() or not all(p.is_file() and os.access(p, os.X_OK) for p in (rustc, cargo)):
            raise ValueError
        env = {"HOME": os.environ["HOME"], "PATH": f"{sysroot}/bin:/usr/bin:/bin"}
        reply = subprocess.check_output([rustc, "--version"], cwd="/", env=env, text=True)
        if reply.split()[:2] != ["rustc", version]:
            raise ValueError
        for target in targets:
            missing = target
            library = sysroot / "lib/rustlib" / target / "lib"
            if not any(path.is_file() and path.stat().st_size for path in library.glob("libstd-*.rlib")):
                raise ValueError
        return sysroot, env
    except (OSError, subprocess.CalledProcessError, ValueError):
        raise BuildError(
            f"Rust {version} with the standard library for {missing} is required by the helper."
        ) from None


def zig_paths(version):
    try:
        env = {key: value for key, value in os.environ.items() if not key.startswith("ZIG_")}
        reply = subprocess.check_output(["zig", "env"], cwd=ROOT, env=env, text=True, stderr=subprocess.DEVNULL)
        values = []
        for name in ("zig_exe", "lib_dir", "version"):
            matches = re.findall(rf'^    \.{name} = "([^"\\\r\n]+)",$', reply, re.MULTILINE)
            if len(matches) != 1:
                raise ValueError
            values.append(matches[0])
        exe, lib = map(Path, values[:2])
        if values[2] == version and exe.is_absolute() and lib.is_absolute() and (
            exe.is_file() and os.access(exe, os.X_OK) and lib.is_dir()
        ):
            return exe, lib
    except (OSError, subprocess.CalledProcessError, ValueError):
        pass
    raise BuildError(f'Zig {version} is not installed. Run "mise install".')


def make_wrappers(scratch, zig, target):
    arch = target.split("-", 1)[0]
    exe = shlex.quote(str(zig))
    cc, ar = scratch / "cc", scratch / "ar"
    cc.write_text(f'''#!/bin/sh
n=$#
while [ "$n" -gt 0 ]; do
  a=$1; shift; n=$((n - 1))
  case "$a" in --target=*) ;; *) set -- "$@" "$a" ;; esac
done
exec {exe} cc -target {arch}-linux-musl "$@"
''')
    ar.write_text(f'#!/bin/sh\nexec {exe} ar "$@"\n')
    cc.chmod(0o700)
    ar.chmod(0o700)
    return cc, ar


class Cargo:
    def __init__(self, sysroot, env, home, directory, scratch, target, release, zig):
        self.exe = sysroot / "bin/cargo"
        self.manifest = ["--manifest-path", CRATE / "Cargo.toml"]
        self.env = dict(
            env,
            TMPDIR=str(scratch),
            CARGO_HOME=str(home),
            RUSTC=str(sysroot / "bin/rustc"),
            CARGO_NET_OFFLINE="true",
            CARGO_BUILD_BUILD_DIR=str(directory / "build"),
        )
        flags = []
        if release:
            flags = [
                f"--remap-path-prefix={home / 'registry/src'}=/cargo",
                f"--remap-path-prefix={CRATE}=/kinko-iroh",
                f"--remap-path-prefix={directory}=/build",
            ]
        if target.endswith("-linux-musl") and zig is not None:
            cc, ar = make_wrappers(scratch, zig, target)
            suffix = target.replace("-", "_")
            self.env[f"CC_{suffix}"] = str(cc)
            self.env[f"AR_{suffix}"] = str(ar)
        if target.endswith("-linux-musl"):
            flags.extend(["-Clinker=rust-lld", "-Clink-self-contained=yes"])
            if release:
                flags.append("-Cstrip=symbols")
            if zig is not None:
                self.env.update(
                    ZIG_LOCAL_CACHE_DIR=str(scratch / "zig-local"),
                    ZIG_GLOBAL_CACHE_DIR=str(home.parent / "zig-cache"),
                )
        else:
            self.env["MACOSX_DEPLOYMENT_TARGET"] = "13.0"
            if release:
                flags.append("-Clink-arg=-Wl,-S,-x,-dead_strip_dylibs")
        self.env["CARGO_ENCODED_RUSTFLAGS"] = "\x1f".join(flags)

    def run(self, args, *, capture=False, quiet=False, online=False):
        env = self.env.copy()
        if online:
            del env["CARGO_NET_OFFLINE"]
        return subprocess.run(
            [self.exe, *args], cwd="/", env=env,
            stdout=subprocess.PIPE if capture else subprocess.DEVNULL if quiet else sys.stderr,
            stderr=subprocess.DEVNULL if quiet else None,
            check=False,
        )

    def fetch(self, targets, online=False):
        args = ["fetch", "--locked", *self.manifest]
        for target in targets:
            args.extend(["--target", target])
        if self.run([*args, "--offline"], quiet=True).returncode == 0:
            return 0
        if online:
            print("Downloading the locked crates of kinko-iroh from crates.io", file=sys.stderr)
            return self.run(args, online=True).returncode
        raise BuildError('The crate cache is incomplete. Run "mise run helper:prepare".')


def host_rust_triple(sysroot, env):
    version = subprocess.check_output([sysroot / "bin/rustc", "-vV"], cwd="/", env=env, text=True)
    for line in version.splitlines():
        if line.startswith("host: "):
            return line.removeprefix("host: ")
    raise BuildError("Could not read the Rust host target.")


def notices(cargo, targets, sysroot, zig_lib, output):
    import json
    from helper_notices import write_notices

    metadata, production = [], set()
    for target in targets:
        reply = cargo.run([
            "metadata", "--locked", "--offline", "--format-version", "1",
            "--filter-platform", target, *cargo.manifest,
        ], capture=True)
        if reply.returncode:
            return reply.returncode
        metadata.append(json.loads(reply.stdout))
        # Metadata activates iroh's test-utils features even along normal edges.
        # A normal-edge tree resolves features for the production build.
        tree = cargo.run([
            "tree", "--locked", "--offline", "--target", target, "--edges", "normal",
            "--prefix", "none", "--format", "{p}", *cargo.manifest,
        ], capture=True)
        if tree.returncode:
            return tree.returncode
        for package in tree.stdout.decode().splitlines():
            name, version, *_ = package.split()
            if name != BIN_NAME:
                production.add((name, version.removeprefix("v")))
    write_notices(metadata, sysroot, zig_lib, output, production)
    return 0


def output_of(argv):
    return subprocess.check_output(argv, cwd="/", text=True, env={"PATH": "/usr/bin:/bin"})


def check_release(program, key, native, paths):
    system, arch = key
    description = output_of(["file", "-b", program])
    if system == "linux":
        cpu = "ARM aarch64" if arch == "arm64" else "x86-64"
        if (
            "ELF 64-bit" not in description or cpu not in description
            or not re.search(r"\b(?:statically|static-pie) linked\b", description)
            or not re.search(r", stripped(?:,|\s*$)", description)
        ):
            raise BuildError(f"Wrong helper architecture or linkage: {description.strip()}")
    else:
        if "Mach-O 64-bit executable arm64" not in description:
            raise BuildError(f"Wrong helper architecture: {description.strip()}")
        load = output_of(["otool", "-l", program])
        if re.findall(r"^\s+minos\s+(\S+)$", load, re.MULTILINE) != ["13.0"]:
            raise BuildError("The helper must target macOS 13.0.")
        links = output_of(["otool", "-L", program]).splitlines()[1:]
        allowed = {
            "/usr/lib/libSystem.B.dylib",
            "/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation",
            "/System/Library/Frameworks/SystemConfiguration.framework/Versions/A/SystemConfiguration",
        }
        libraries = {line.strip().split(" (", 1)[0] for line in links}
        if not libraries <= allowed or "/usr/lib/libSystem.B.dylib" not in libraries:
            raise BuildError("The helper links an unexpected Darwin library.")
        output_of(["codesign", "--verify", "--strict", program])
    data = program.read_bytes()
    for path in paths:
        for spelling in {path.absolute(), path.resolve()}:
            if os.fsencode(spelling) in data:
                raise BuildError(f"The helper embeds a local path: {spelling}")
    if native:
        probe = subprocess.run(
            [program], cwd="/", env={}, stdin=subprocess.DEVNULL,
            capture_output=True, timeout=5,
        )
        if probe.returncode != 0 or not probe.stdout.startswith(HELLO) or probe.stderr:
            raise BuildError("The helper did not send its hello in an empty environment.")


def publish_copy(program, root):
    with program.open("rb") as source:
        digest = hashlib.file_digest(source, "sha256").hexdigest()
    folder = root / "helper" / digest[:16]
    folder.mkdir(parents=True, exist_ok=True)
    output = folder / BIN_NAME
    with tempfile.TemporaryDirectory(dir=folder) as stage:
        copy = Path(stage) / BIN_NAME
        shutil.copyfile(program, copy)
        copy.chmod(0o755)
        try:
            os.link(copy, output)
        except FileExistsError:
            with output.open("rb") as existing:
                if hashlib.file_digest(existing, "sha256").hexdigest() != digest:
                    raise BuildError("The helper output directory already holds a different program.")
            if output.is_symlink() or not os.access(output, os.X_OK):
                raise BuildError("The cached helper is not an executable file.")
    print(f"Program: {output}")


def build(mode, value):
    host = host_target()
    raven = raven_home()
    tool = read_toml(CRATE / "rust-toolchain.toml")["toolchain"]
    key, archive = value if mode == "target" else (host, None)
    target = TARGETS[key]
    targets = list(TARGETS.values()) if mode in {"fetch", "notices"} else [target]
    installed_targets = [target] if mode not in {"fetch", "notices"} else [
        TARGETS[host].replace("-musl", "-gnu"),
    ]
    sysroot, env = toolchain(raven, tool["channel"], installed_targets, host)
    zig, zig_lib = (None, None)
    if mode != "fetch" and (key[0] == "linux" or mode == "notices"):
        zig, zig_lib = zig_paths(read_toml(ROOT / "mise.toml")["tools"]["zig"])

    release = mode in {"release", "target"}
    cargo_home = raven / "cargo/home"
    cargo_dir = raven / "cargo" / ("release" if release else "dev")
    cargo_dir.mkdir(parents=True, exist_ok=True)
    output_root = _root()
    if archive is not None:
        archive.parent.mkdir(parents=True, exist_ok=True)
    scratch_parent = archive.parent if archive is not None else cargo_dir

    with ExitStack() as resources:
        if mode in {"dev", "test", "release"}:
            # Cargo's own lock ends before the binary has been checked and copied.
            lock = resources.enter_context((cargo_dir / ".helper.lock").open("a"))
            fcntl.flock(lock, fcntl.LOCK_EX)
        scratch = Path(resources.enter_context(
            tempfile.TemporaryDirectory(prefix="helper-", dir=scratch_parent),
        ))
        directory = scratch / "target" if archive is not None else cargo_dir
        cargo = Cargo(sysroot, env, cargo_home, directory, scratch, target, release, zig)
        rust_host = host_rust_triple(sysroot, env)
        fetch_targets = list(dict.fromkeys([*targets, rust_host]))
        result = cargo.fetch(fetch_targets, online=mode == "fetch")
        if result or mode == "fetch":
            return result
        if mode == "notices":
            return notices(cargo, targets, sysroot, zig_lib, value)

        jobs = os.environ.get("KINKO_HELPER_JOBS", "4")
        if not re.fullmatch(r"[1-9][0-9]*", jobs):
            raise BuildError("KINKO_HELPER_JOBS must be a positive integer.")
        action = "test" if mode == "test" else "build"
        args = [
            action, "--locked", "--offline", "-j", jobs, "--target", target,
            "--target-dir", directory, *cargo.manifest,
        ]
        if release:
            args.append("--release")
        if mode == "test":
            args.extend(value)
        result = cargo.run(args).returncode
        if result or mode == "test":
            return result
        program = directory / target / ("release" if release else "debug") / BIN_NAME
        if release:
            check_release(
                program, key, key == host,
                (Path.home(), ROOT, output_root, directory, scratch, cargo_home, raven),
            )
        if archive is not None:
            program.chmod(0o755)
            os.replace(program, archive)
        else:
            publish_copy(program, output_root.resolve())
        return 0


def main(argv):
    try:
        mode, value = parse(argv)
    except ValueError as error:
        print(error, file=sys.stderr)
        return 2
    try:
        return build(mode, value)
    except (BuildError, OSError, ValueError, subprocess.SubprocessError) as error:
        print(error, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
