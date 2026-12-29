#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=scripts/build-target.sh
source "$(dirname "${BASH_SOURCE[0]}")/build-target.sh"

usage() {
  cat <<'USAGE'
Usage: scripts/build-homebrew-release.sh [--package PACKAGE [--helper-dir DIR]] [target ...]

Targets: darwin-arm64 linux-arm64 linux-x64
With no targets, build for the host. PACKAGE defaults to src.
DIR supplies test helpers at DIR/OS_ARCH/kinko-iroh and requires --package.
RELEASE_VERSION overrides VERSION. RELEASE_DIR defaults to .raven/homebrew.
Relative release directories are resolved from the repository root.
USAGE
}

if [[ "${1:-}" == --help || "${1:-}" == -h ]]; then usage; exit 0; fi
parse_archive_options "$@"
if [[ "$archive_target_count" == 0 ]]; then
  case "$(uname -s):$(uname -m)" in
    Darwin:arm64) set -- darwin-arm64 ;;
    Linux:arm64|Linux:aarch64) set -- linux-arm64 ;;
    Linux:x86_64) set -- linux-x64 ;;
    *) printf 'unsupported Homebrew host platform\n' >&2; exit 1 ;;
  esac
else
  set -- "${archive_targets[@]}"
fi
for target in "$@"; do
  case "$target" in
    darwin-arm64|linux-arm64|linux-x64) ;;
    *) printf 'unsupported Homebrew target: %s\n' "$target" >&2; exit 1 ;;
  esac
done

version="$(release_version)"
directory="$(prepare_release_directory .raven/homebrew)"
stage="$(mktemp -d "$directory/.build-homebrew.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT

python -IB "$delivery_scripts/build-helper.py" --notices "$stage"
for target in "$@"; do
  arch="${target##*-}"
  if [[ "$arch" == x64 ]]; then arch=amd64; fi
  archive="kinko-$version-$target.tar.gz"
  RELEASE_VERSION="$version" build_target "${target%-*}" "$arch" "$stage/kinko" "$archive_package" "$stage/zig-global-cache"
  helper="$(archive_helper "${target%-*}" "$arch" "$stage/kinko-iroh" "$helper_dir")"
  python -IB "$delivery_scripts/pack-archive.py" "$stage/$archive" \
    bin/kinko "$stage/kinko" 0755 libexec/kinko-iroh "$helper" 0755 \
    README.md "$delivery_root/README.md" 0644 \
    THIRD_PARTY_LICENSES "$stage/THIRD_PARTY_LICENSES" 0644 \
    RUST_LIBRARY_LICENSES.html "$stage/RUST_LIBRARY_LICENSES.html" 0644
  archive_checksums "$stage/$archive.sha256" "$stage/$archive"
done

for path in "$stage"/kinko-*.tar.gz; do
  archive="${path##*/}"
  publish_file "$path" "$directory/$archive"
  publish_file "$path.sha256" "$directory/$archive.sha256"
  printf 'built %s\n' "$directory/$archive"
done

printf 'Render the formula with scripts/render-homebrew-formula.sh %s\n' "$version"
