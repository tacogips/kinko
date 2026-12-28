---
name: release-workflow
description: Stage and verify kinko's Odin release archives and prepare authorized GitHub and Homebrew publication.
allowed-tools: Read, Write, Edit, Bash, Grep, Glob
user-invocable: true
---

# kinko release workflow

The root `VERSION` file supplies the release version. A full local build needs
a macOS host and the toolchain pinned in `mise.toml`. The four release targets
are macOS and Linux, each on amd64 and arm64.

## Verify and stage

Use the intended release checkout and follow the repository's data safety and
Raven placement rules. Verify the planned revision before building.

```bash
mise run test
ODIN_CHECK_RELEASE=1 mise run verify:safety
mise run smoke
mise exec -- scripts/build-release.sh
mise exec -- python -B tests/release_scripts.py --check-release .raven/release
(cd .raven/release && shasum -a 256 -c SHA256SUMS)
```

The release builder writes one `kinko_<version>_<os>_<arch>.tar.gz` for each
target. Each archive contains a platform-named executable. The verifier checks
the member, permissions, architecture, macOS 13.0 minimum deployment target and
static Linux musl linkage. Verify `version` against `VERSION` on each native
runner using isolated data and bootstrap paths. `SHA256SUMS` covers all retained
release tarballs in the staging directory. Set `RELEASE_DIR` to stage elsewhere.
The historical archives in `dist/` stay out of staging.

## Homebrew

Follow the [Homebrew release skill](../homebrew-release/SKILL.md) and
[packaging instructions](../../../packaging/homebrew/README.md). The formula
uses separate tarballs containing `bin/kinko` and `README.md`.

```bash
mise run build:homebrew -- darwin-arm64 darwin-x64 linux-arm64 linux-x64
mise run homebrew:formula -- "$(cat VERSION)"
mise exec -- python -B tests/release_scripts.py --check-homebrew .raven/homebrew
ruby -c .raven/homebrew/Formula/kinko.rb
```

## Publish only with user authorization

Confirm the tag's commit and the version in each archive before publication.
Publish the verified staged assets to the authorized GitHub release and confirm
their SHA-256 digests. Update the tap formula from the published Homebrew
assets and test it through `tacogips/tap/kinko`. Follow the applicable repository
and tap policies for commits, tags and pushes. The first Odin release notes
must record that Windows support ended on amd64 and arm64, name each release
target still awaiting native execution, and explain when to reset affected sync
baselines before the first push. See the
[Odin release notes](../../../README.md#odin-release-notes).
