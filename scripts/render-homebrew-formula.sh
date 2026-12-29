#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=scripts/build-target.sh
source "$(dirname "${BASH_SOURCE[0]}")/build-target.sh"

usage() {
  cat <<'USAGE'
Usage: scripts/render-homebrew-formula.sh VERSION [output-file]

RELEASE_DIR defaults to .raven/homebrew and holds the three .tar.gz.sha256 files.
Relative release directories are resolved from the repository root.
The default output is Formula/kinko.rb inside the release directory.
RELEASE_BASE_URL defaults to https://github.com/tacogips/kinko/releases/download/vVERSION.
USAGE
}

sha_for_target() {
  local archive="kinko-$version-$1.tar.gz"
  python -IB - "$directory/$archive.sha256" "$archive" <<'PY'
from pathlib import Path
import re
import sys

path, archive = sys.argv[1:]
try:
    fields = Path(path).read_text(encoding="ascii").split()
except (OSError, UnicodeError) as error:
    raise SystemExit(str(error)) from None
if (len(fields) not in (1, 2) or not re.fullmatch(r"[0-9a-fA-F]{64}", fields[0])
        or (len(fields) == 2 and fields[1] != archive)):
    raise SystemExit(f"invalid checksum file: {path}")
sys.stdout.reconfigure(newline="\n")
print(fields[0].lower())
PY
}

if [[ "${1:-}" == --help || "${1:-}" == -h ]]; then usage; exit 0; fi
if [[ "$#" -lt 1 || "$#" -gt 2 ]]; then usage >&2; exit 2; fi
version="$1"
validate_version "$version"
directory="$(release_directory .raven/homebrew)"
output="$(release_path "${2:-$directory/Formula/kinko.rb}" file)"
release_base_url="${RELEASE_BASE_URL:-https://github.com/tacogips/kinko/releases/download/v$version}"
release_base_url="${release_base_url%/}"
if [[ ! "$release_base_url" =~ ^https?://[0-9A-Za-z._~:/%+@?=,-]+$ ]]; then
  printf 'invalid release base URL\n' >&2
  exit 1
fi

darwin_arm64_sha="$(sha_for_target darwin-arm64)"
linux_arm64_sha="$(sha_for_target linux-arm64)"
linux_x64_sha="$(sha_for_target linux-x64)"

mkdir -p -- "$(dirname "$output")"
formula="$(mktemp "$(dirname "$output")/.kinko-formula.XXXXXXXX")"
trap 'rm -f -- "$formula"' EXIT
cat > "$formula" <<FORMULA
class Kinko < Formula
  desc "Local encrypted environment-variable manager"
  homepage "https://github.com/tacogips/kinko"
  version "$version"
  license "MIT"

  livecheck do
    url :stable
    strategy :github_latest
  end

  on_macos do
    depends_on arch: :arm64
    on_arm do
      url "$release_base_url/kinko-$version-darwin-arm64.tar.gz"
      sha256 "$darwin_arm64_sha"
    end
  end

  on_linux do
    if Hardware::CPU.arm?
      url "$release_base_url/kinko-$version-linux-arm64.tar.gz"
      sha256 "$linux_arm64_sha"
    else
      url "$release_base_url/kinko-$version-linux-x64.tar.gz"
      sha256 "$linux_x64_sha"
    end
  end

  def install
    bin.install "bin/kinko"
    libexec.install "libexec/kinko-iroh"
    prefix.install "THIRD_PARTY_LICENSES", "RUST_LIBRARY_LICENSES.html"
  end

  test do
    assert_predicate libexec/"kinko-iroh", :executable?
    ENV["KINKO_DATA_DIR"] = (testpath/"data").to_s
    ENV["KINKO_CONFIG"] = (testpath/"bootstrap.toml").to_s
    assert_equal "$version\n", shell_output("#{bin}/kinko --kinko-dir data --config bootstrap.toml version")
  end
end
FORMULA
chmod 0644 "$formula"
publish_file "$formula" "$output"
printf 'rendered %s\n' "$output"
