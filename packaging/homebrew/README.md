# Homebrew packaging

The formula installs the Odin CLI and its optional iroh transfer helper
from a GitHub release archive. Each Homebrew archive contains `bin/kinko`,
`libexec/kinko-iroh`, `README.md`, `THIRD_PARTY_LICENSES`, and
`RUST_LIBRARY_LICENSES.html`. The formula puts the helper in `libexec`
and the licenses at the formula prefix.

On macOS arm64, use the tool versions from `mise.toml` to stage the three archives.

```bash
mise run helper:prepare
mise run build:homebrew -- darwin-arm64 linux-arm64 linux-x64
mise run homebrew:formula -- "$(cat VERSION)"
```

Use the Rust version pinned in `helper/kinko-iroh/rust-toolchain.toml` with
both Linux musl targets available to stage all three archives.

The builder writes the archives and their SHA-256 sidecars to `.raven/homebrew/`.
The renderer reads the same directory and writes `.raven/homebrew/Formula/kinko.rb`.
Set `RELEASE_DIR` to stage in another directory. Relative values resolve from
the repository root. Copy the staged files before Raven cleans up its output.
Use `RELEASE_VERSION` on the builder and pass that same version to the renderer
when preparing a version other than the one in `VERSION`.

Check the staged archive members, both programs' architectures and linkage,
checksum sidecars, and candidate formula locally. The archive verifier also
runs the macOS arm64 CLI and checks the helper's protocol greeting.

```bash
mise exec -- python -B tests/release_scripts.py --check-homebrew .raven/homebrew
ruby -c .raven/homebrew/Formula/kinko.rb
```

When the matching archives are available on the authorized GitHub release,
render the formula into the tap checkout and verify installation there.

```bash
mise run homebrew:tap-formula -- "$(cat VERSION)"
brew audit --strict --formula tacogips/tap/kinko
brew install tacogips/tap/kinko
brew test tacogips/tap/kinko
```
