#!/usr/bin/env bash
set -euo pipefail

delivery_scripts="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
delivery_root="$(cd "$delivery_scripts/.." && pwd -P)"

validate_version() {
  if [[ "$1" == *..* || ! "$1" =~ ^[0-9]+[.][0-9]+[.][0-9]+([-+][0-9A-Za-z][0-9A-Za-z.+-]*)?$ ]]; then
    printf 'unsafe release version: %s\n' "$1" >&2
    return 1
  fi
}

release_version() {
  local version
  version="$(python -IB - "$delivery_root/VERSION" <<'PY'
import os
from pathlib import Path
import sys

sys.stdout.reconfigure(newline="\n")
print(os.environ.get("RELEASE_VERSION") or Path(sys.argv[1]).read_text(encoding="utf-8").strip())
PY
)" || return
  validate_version "$version" || return
  printf '%s\n' "$version"
}

# Check before creating the directory or allocating compiler scratch space.
release_path() {
  local path
  path="$(python -IB - "$delivery_root/dist" "$1" "${2:-directory}" <<'PY'
from pathlib import Path
import sys

dist, requested = map(Path, sys.argv[1:3])
dist, output = dist.resolve(), requested.resolve()
if any(parent == dist or (dist.exists() and parent.exists() and parent.samefile(dist))
       for parent in (output, *output.parents)):
    raise SystemExit("refusing to write under dist/")
path = requested.parent.resolve() / requested.name if sys.argv[3] == "file" else output
sys.stdout.reconfigure(newline="\n")
print(path.as_posix())
PY
)" || return
  printf '%s\n' "$path"
}

release_directory() {
  local path="${RELEASE_DIR:-$1}"
  (cd "$delivery_root" && release_path "$path")
}

prepare_release_directory() {
  local directory
  if [[ -z "${RELEASE_DIR:-}" ]]; then
    (
      cd "$delivery_root" || exit
      local expected active
      expected="$(python -IB vendor/raven/cli/build_paths.py --project . --print-path)" || exit
      release_path "$expected" > /dev/null || exit
      if [[ -L "$expected" ]]; then
        printf 'invalid configured Raven destination\n' >&2
        return 1
      fi
      if [[ -e .raven || -L .raven ]]; then
        active="$(python -IB vendor/raven/cli/build_paths.py --project . --print-home)" || exit
        if [[ ! -L .raven || ! -d .raven || "$active" != "$expected" ]]; then
          printf 'invalid Raven placement\n' >&2
          return 1
        fi
      fi
      python -IB vendor/raven/cli/build_paths.py --project . >&2 || exit
      active="$(python -IB vendor/raven/cli/build_paths.py --project . --print-home)" || exit
      if [[ -L "$expected" || ! -L .raven || ! -d .raven || "$active" != "$expected" ]]; then
        printf 'invalid Raven placement\n' >&2
        return 1
      fi
    ) || return
  fi
  directory="$(release_directory "$1")" || return
  mkdir -p -- "$directory" || return
  printf '%s\n' "$directory"
}

publish_file() {
  python -IB -c 'import os, sys; os.replace(*sys.argv[1:])' "$1" "$2"
}

archive_checksums() {
  python -IB - "$@" <<'PY'
import hashlib
from pathlib import Path
import sys

manifest, *archives = map(Path, sys.argv[1:])
with Path(manifest).open("w", encoding="ascii", newline="\n") as sums:
    for path in sorted(archives, key=lambda item: item.name):
        with path.open("rb") as archive:
            digest = hashlib.file_digest(archive, "sha256").hexdigest()
        print(f"{digest}  {path.name}", file=sums)
PY
}

validate_release_target() {
  case "$1:$2" in
    darwin:arm64|linux:amd64|linux:arm64) ;;
    *) printf 'unsupported release target: %s/%s\n' "$1" "$2" >&2; return 1 ;;
  esac
}

# The options are consumed by both scripts that source this file.
# shellcheck disable=SC2034
parse_archive_options() {
  archive_package=src
  helper_dir=
  local package_set=0
  while [[ "${1:-}" == --package || "${1:-}" == --helper-dir ]]; do
    if [[ -z "${2:-}" || "$2" == --* ]]; then
      printf '%s requires a path\n' "$1" >&2
      return 2
    fi
    case "$1" in
      --package) archive_package="$2"; package_set=1 ;;
      --helper-dir) helper_dir="$2" ;;
    esac
    shift 2
  done
  if [[ -n "$helper_dir" ]]; then
    if [[ "$package_set" == 0 ]]; then
      printf '%s\n' '--helper-dir requires --package' >&2
      return 2
    fi
    helper_dir="$(cd -- "$helper_dir" && pwd -P)" || return
  fi
  archive_targets=("$@") archive_target_count=$#
}

build_helper() {
  python -IB "$delivery_scripts/build-helper.py" --target "$1" "$2" "$3"
}

archive_helper() {
  local platform="$1" arch="$2" output="$3" fixtures="$4"
  if [[ -z "$fixtures" ]]; then
    build_helper "$platform" "$arch" "$output" >&2 || return
  else
    output="$fixtures/${platform}_${arch}/kinko-iroh"
    if [[ ! -f "$output" || -L "$output" || ! -x "$output" ]]; then
      printf 'expected an executable helper fixture: %s\n' "$output" >&2
      return 1
    fi
  fi
  printf '%s\n' "$output"
}

build_target() (
  local platform="$1" arch="$2" output="$3" package="$4" version
  local host work binary zig_arch toolchain output_dir source_root package_dir
  local -a flags
  validate_release_target "$platform" "$arch"
  version="$(release_version)"
  host="$(uname -s)"
  if [[ "$platform" == darwin && "$host" != Darwin ]]; then
    printf 'Darwin release builds require a macOS host\n' >&2
    return 1
  fi
  output="$(release_path "$output" file)"
  output_dir="$(dirname "$output")"
  cd "$delivery_root"
  toolchain="$(odin root)"
  toolchain="${toolchain%/}"
  # The compiler splits each map at its first "=".
  if [[ "$delivery_root$toolchain$output_dir" == *=* ]]; then
    printf 'a release build needs checkout, Odin and output directory paths without "="\n' >&2
    return 1
  fi
  mkdir -p -- "$output_dir"
  work="$(mktemp -d "$output_dir/.build-target.XXXXXXXX")"
  trap 'rm -rf -- "$work"' EXIT
  export TMPDIR="$work" TMP="$work" TEMP="$work"
  export ZIG_LOCAL_CACHE_DIR="$work/zig-cache"
  export ZIG_GLOBAL_CACHE_DIR="${5:-$work/zig-global-cache}"
  source_root="$delivery_root"
  package_dir="$(CDPATH='' cd -- "$package" 2>/dev/null && pwd -P)" || package_dir=
  if [[ "$package_dir" == "$delivery_root/"* ]]; then
    package="${package_dir#"$delivery_root/"}"
    source_root="$work/kinko"
    # Odin orders symbols by the original paths before applying the maps.
    # Keep the checkout and toolchain in the same order in every build.
    python -IB - "$delivery_root" "$source_root" "$package" <<'PY'
from pathlib import Path
import shutil
import sys

root, staged, package = map(Path, sys.argv[1:])
sources = (Path("src"), Path("slap"))
if not any(source == package or source in package.parents for source in sources):
    sources += (package,)


def ignore_work(directory, _names):
    # OUT may be inside a source directory being copied.
    return {staged.parent.name} if Path(directory) == staged.parent.parent else set()


for source in sources:
    shutil.copytree(root / source, staged / source, symlinks=True, ignore=ignore_work)
PY
    ln -s -- "$toolchain" "$work/odin"
    toolchain="$work/odin"
    export ODIN_ROOT="$toolchain"
    cd "$source_root"
  fi
  flags=(-o:speed -vet -ignore-unknown-attributes "-target:${platform}_${arch}" "-define:KINKO_VERSION=$version")
  flags+=("-path-prefix-map:$source_root=/kinko" "-path-prefix-map:$toolchain=/odin")
  binary="$work/bin/kinko"
  mkdir -- "$work/bin"
  case "$platform" in
    darwin)
      odin build "$package" "${flags[@]}" -minimum-os-version:13.0 \
        '-extra-linker-flags:-Wl,-dead_strip_dylibs' "-out:$binary"
      ;;
    linux)
      zig_arch=x86_64
      if [[ "$arch" == arm64 ]]; then zig_arch=aarch64; fi
      odin build "$package" "${flags[@]}" -build-mode:obj -use-single-module "-out:$work/kinko.o"
      zig build-exe "$work/kinko.o" -target "$zig_arch-linux-musl" -static -fstrip -lc -lm "-femit-bin=$binary"
      ;;
  esac
  chmod 0755 "$binary"
  # Replace a previous binary only after a successful build.
  publish_file "$binary" "$output"
)

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  if [[ "$#" -lt 3 || "$#" -gt 4 || "${1:-}" == --help || "${1:-}" == -h ]]; then
    printf 'Usage: scripts/build-target.sh OS ARCH OUT [PACKAGE]\n'
    if [[ "${1:-}" == --help || "${1:-}" == -h ]]; then exit 0; fi
    exit 2
  fi
  build_target "$1" "$2" "$3" "${4:-src}"
fi
