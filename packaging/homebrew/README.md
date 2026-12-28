# Homebrew packaging

The formula installs the standalone Odin CLI from a GitHub release archive.
Each archive contains `bin/kinko` and `README.md`.

On macOS, use the tool versions from `mise.toml` to stage all four archives.

```bash
mise run build:homebrew -- darwin-arm64 darwin-x64 linux-arm64 linux-x64
mise run homebrew:formula -- "$(cat VERSION)"
```

The builder writes the archives and their SHA-256 sidecars to `.raven/homebrew/`.
The renderer reads the same directory and writes `.raven/homebrew/Formula/kinko.rb`.
Set `RELEASE_DIR` to stage in another directory. Relative values resolve from
the repository root. Copy the staged files before Raven cleans up its output.
Use `RELEASE_VERSION` on the builder and pass that same version to the renderer
when preparing a version other than the one in `VERSION`.

Check the staged archive members, binary architectures, checksum sidecars,
and candidate formula locally.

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
