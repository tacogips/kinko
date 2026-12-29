#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=scripts/build-target.sh
source "$(dirname "${BASH_SOURCE[0]}")/build-target.sh"

usage() {
  cat <<'USAGE'
Usage: scripts/build-release.sh [--package PACKAGE [--helper-dir DIR]] [OS_ARCH ...]

Targets: darwin_arm64 linux_arm64 linux_amd64
With no targets, build all three. PACKAGE defaults to src.
DIR supplies test helpers at DIR/OS_ARCH/kinko-iroh and requires --package.
RELEASE_VERSION overrides VERSION. RELEASE_DIR defaults to .raven/release.
Relative release directories are resolved from the repository root.
USAGE
}

if [[ "${1:-}" == --help || "${1:-}" == -h ]]; then usage; exit 0; fi
parse_archive_options "$@"
if [[ "$archive_target_count" == 0 ]]; then
  set -- darwin_arm64 linux_arm64 linux_amd64
else
  set -- "${archive_targets[@]}"
fi
for target in "$@"; do
  validate_release_target "${target%_*}" "${target##*_}"
done
version="$(release_version)"
directory="$(prepare_release_directory .raven/release)"
stage="$(mktemp -d "$directory/.build-release.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT

python -IB "$delivery_scripts/build-helper.py" --notices "$stage"
for target in "$@"; do
  base="kinko_${version}_$target"
  RELEASE_VERSION="$version" build_target "${target%_*}" "${target##*_}" "$stage/$base" "$archive_package" "$stage/zig-global-cache"
  helper="$(archive_helper "${target%_*}" "${target##*_}" "$stage/kinko-iroh" "$helper_dir")"
  python -IB "$delivery_scripts/pack-archive.py" "$stage/$base.tar.gz" \
    "$base" "$stage/$base" 0755 kinko-iroh "$helper" 0755 \
    THIRD_PARTY_LICENSES "$stage/THIRD_PARTY_LICENSES" 0644 \
    RUST_LIBRARY_LICENSES.html "$stage/RUST_LIBRARY_LICENSES.html" 0644
done

# Include every retained release archive in the directory-wide manifest.
shopt -s nullglob
staged=("$stage"/kinko_*.tar.gz)
archives=("${staged[@]}")
for path in "$directory"/kinko_*.tar.gz; do
  if [[ -f "$path" && ! -L "$path" && ! -e "$stage/${path##*/}" ]]; then archives+=("$path"); fi
done
archive_checksums "$stage/SHA256SUMS" "${archives[@]}"
for path in "${staged[@]}"; do
  publish_file "$path" "$directory/${path##*/}"
  printf 'built %s\n' "$directory/${path##*/}"
done
publish_file "$stage/SHA256SUMS" "$directory/SHA256SUMS"
