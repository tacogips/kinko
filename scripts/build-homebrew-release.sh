#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=scripts/build-target.sh
source "$(dirname "${BASH_SOURCE[0]}")/build-target.sh"

usage() {
  cat <<'USAGE'
Usage: scripts/build-homebrew-release.sh [--package PACKAGE] [target ...]

Targets: darwin-arm64 darwin-x64 linux-arm64 linux-x64
With no targets, build for the host. PACKAGE defaults to src.
RELEASE_VERSION overrides VERSION. RELEASE_DIR defaults to .raven/homebrew.
Relative release directories are resolved from the repository root.
USAGE
}

if [[ "${1:-}" == --help || "${1:-}" == -h ]]; then usage; exit 0; fi
package=src
if [[ "${1:-}" == --package ]]; then
  package="${2:?--package requires a package path}"
  shift 2
fi
if [[ "$#" == 0 ]]; then
  case "$(uname -s):$(uname -m)" in
    Darwin:arm64) set -- darwin-arm64 ;;
    Darwin:x86_64) set -- darwin-x64 ;;
    Linux:arm64|Linux:aarch64) set -- linux-arm64 ;;
    Linux:x86_64) set -- linux-x64 ;;
    *) printf 'unsupported Homebrew host platform\n' >&2; exit 1 ;;
  esac
fi
for target in "$@"; do
  case "$target" in
    darwin-arm64|darwin-x64|linux-arm64|linux-x64) ;;
    *) printf 'unsupported Homebrew target: %s\n' "$target" >&2; exit 1 ;;
  esac
done

version="$(release_version)"
directory="$(prepare_release_directory .raven/homebrew)"
stage="$(mktemp -d "$directory/.build-homebrew.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT

for target in "$@"; do
  arch="${target##*-}"
  if [[ "$arch" == x64 ]]; then arch=amd64; fi
  archive="kinko-$version-$target.tar.gz"
  RELEASE_VERSION="$version" build_target "${target%-*}" "$arch" "$stage/kinko" "$package" "$stage/zig-global-cache"
  python -IB "$delivery_scripts/pack-archive.py" "$stage/$archive" \
    bin/kinko "$stage/kinko" 0755 README.md "$delivery_root/README.md" 0644
  archive_checksums "$stage/$archive.sha256" "$stage/$archive"
done

for path in "$stage"/kinko-*.tar.gz; do
  archive="${path##*/}"
  publish_file "$path" "$directory/$archive"
  publish_file "$path.sha256" "$directory/$archive.sha256"
  printf 'built %s\n' "$directory/$archive"
done

printf 'Render the formula with scripts/render-homebrew-formula.sh %s\n' "$version"
