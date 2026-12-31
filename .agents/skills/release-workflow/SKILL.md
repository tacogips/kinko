---
name: release-workflow
description: Stage and verify kinko's Odin release archives and prepare authorized GitHub and Homebrew publication.
allowed-tools: Read, Write, Edit, Bash, Grep, Glob
user-invocable: true
---

# kinko release workflow

The root `VERSION` file supplies the release version. A full local build needs
a macOS host and the toolchains pinned by the project. The three release targets
are macOS arm64 and Linux amd64 and arm64.

## Verify and stage

Use the intended release checkout and follow the repository's data safety and
Raven placement rules. Verify the planned revision before building.

```bash
mise run helper:prepare
mise run test
mise run test:controls
ODIN_CHECK_RELEASE=1 mise run verify:safety
mise run smoke
mise exec -- scripts/build-release.sh
mise exec -- python -B tests/release_scripts.py --check-release .raven/release
(cd .raven/release && shasum -a 256 -c SHA256SUMS)
```

The release builder writes one `kinko_<version>_<os>_<arch>.tar.gz` for each
target. Each archive contains a platform-named executable, `kinko-iroh`,
`THIRD_PARTY_LICENSES`, and `RUST_LIBRARY_LICENSES.html`. The verifier checks
the members, permissions, architectures, macOS 13.0 minimum deployment target,
and static Linux musl linkage. It also checks the macOS arm64 CLI's `version`
using isolated data and bootstrap paths, and the helper's protocol greeting.
`SHA256SUMS` covers all retained
release tarballs in the staging directory. Set `RELEASE_DIR` to stage elsewhere.
The historical archives in `dist/` stay out of staging.

## Homebrew

Follow the [Homebrew release skill](../homebrew-release/SKILL.md) and
[packaging instructions](../../../packaging/homebrew/README.md). The formula
uses separate tarballs containing `bin/kinko`, `libexec/kinko-iroh`,
`README.md`, and the two license files.

```bash
mise run build:homebrew -- darwin-arm64 linux-arm64 linux-x64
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
must record the removal of Intel Mac and Windows support, describe Linux
amd64 and arm64 as compiler- and artifact-checked, and explain when to reset affected sync
baselines before the first push. See the
[Odin release notes](../../../README.md#odin-release-notes).
