---
name: homebrew-release
description: Prepare, validate, or publish Odin CLI releases through GitHub Releases and a Homebrew tap. Use for binary archives, formula updates, brew install tests, and tap API metadata verification.
---

# Homebrew formula releases

Use the generated project defaults below. Resolve any sample values or changed
names from the project's remotes, release configuration and existing formula
before using them. Keep the source repository and tap checkout distinct.

- Source repository `tacogips/kinko`
- Tap `tacogips/tap` (GitHub repository `owner/homebrew-tapname` for `owner/tapname`)
- Default formula and executable `kinko`

## Prepare the release

1. Identify the requested version, release commit, executable package and
   supported platforms. Follow the project's version source and tag convention
   (normally `v<version>`). Check any existing tag against the commit.
2. Respect the requested scope. Local preparation ends with staged archives,
   checksums and a candidate formula. Publish, tag, commit or push only within
   the user's authorization. Apply each checkout's Git email privacy checks
   before Git operations, including automated release steps. Check effective
   identities, staged content, messages, raw commit/tag metadata and outgoing
   history. Stop on private addresses or incomplete privacy checks.
3. Run `mise run test` from the release checkout. Prefer existing project release
   automation. For a standalone package use `mise run odin build <package> -o:speed`
   with a fresh `ODIN_BUILD_ROOT` for each target. Take the executable from the
   printed package directory. Use a native runner or a verified cross toolchain
   for each target and check architecture with `file`.

## Stage portable archives

Use `<formula>-<version>-<platform>.tar.gz` with a top-level `bin/<executable>`.
The tap suffixes for macOS are `darwin-arm64` and `darwin-x64`. Include
`linux-arm64` or `linux-x64` when supported and tested. Odin calls x64 `amd64`.
Only advertise platforms backed by verified artifacts.

For the starter's Lean-linked `src`, use `mise run build`. The resulting
`.raven/app` links to `.raven/libraven.dylib` (Linux `.so`) and the pinned Lean
runtime. Inspect transitive dependencies and runtime search paths with
`otool -L` and `otool -l` on macOS or `readelf -d` on Linux. Supply required
libraries via declared formula dependencies or redistributable bundled libraries
in `lib/`. Resolve bundled libraries relative to the installed executable and
libraries. Re-sign modified Mach-O files as required. Test the unpacked program
on a clean target without the build checkout or developer mise environment.
Block publication if it still depends on local paths or missing runtimes.

Archive only the staging tree, preserving executable permissions. Record the
SHA-256 of each final archive. Keep build products and verification traces out
of the source commit.

## Publish and update the tap

1. Inspect `gh release view <tag> --repo tacogips/kinko`.
   For an authorized release, create it at the verified commit if missing and
   upload missing archives. Reuse matching assets. Stop on a conflicting digest
   before replacing any published file. Download the public assets and compare
   their SHA-256 values with the local manifest before updating the live tap.
2. In the tap checkout update `Formula/kinko.rb`.
   Match the tap's class naming, description, homepage and license conventions.
   Set the stable version and select each asset by OS and CPU. Use the exact
   GitHub release URL and SHA-256 for each branch. Restrict unsupported targets.
   Install the staged binary with `bin.install`, install required libraries,
   and add a `test do` block that runs a real command and asserts its output.
   The starter app prints `11 -> 10` for its clamp example.
3. Run the following against the candidate tap in a clean Homebrew environment.
   Confirm Homebrew resolves the candidate checkout and the expected version.
   Use the actual formula token if it differs from the default.

```text
ruby -c Formula/kinko.rb
brew audit --strict --formula tacogips/tap/kinko
brew install tacogips/tap/kinko
brew test tacogips/tap/kinko
```

4. For an authorized tap publication, commit the reviewed formula change and
   push according to the tap's branch policy. Verify installation from the
   published tap with `brew tap tacogips/tap` and repeat the
   install and test checks in a fresh environment.

## Verify tap API metadata

For taps with `update-api-metadata.yml`, wait for the workflow run matching
the published formula commit. Fetch `api/formula/kinko.json`
from GitHub Raw on the updated tap branch. Require `.versions.stable` to match
the release version and `.ruby_source_checksum.sha256` to match the SHA-256 of
the committed formula bytes. Report the release URL, tap commit, verified
platforms and any pending or failed checks.
