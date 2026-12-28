#!/bin/sh
# Start the migration workflow with an allowlisted environment, so that the
# agents see no secrets from the caller and no default kinko data directory.
set -eu
cd "$(dirname "$0")/../../.."
# Temporary files belong on the build volume, where the tests run much faster.
if mkdir -p .raven/tmp 2>/dev/null; then TMPDIR=$(cd .raven/tmp && pwd -P); fi
sandbox=$(mktemp -d "${TMPDIR:-/tmp}/kinko-odin-guard.XXXXXX")
exec env -i HOME="$HOME" USER="$USER" LOGNAME="$USER" SHELL=/bin/zsh LANG=en_US.UTF-8 TERM=dumb \
  TMPDIR="${TMPDIR:-/tmp}" PATH="$HOME/.local/share/mise/shims:$HOME/.local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
  MISE_TRUSTED_CONFIG_PATHS="$PWD:$HOME/gits/tacogips/slap:$HOME/gits/tacogips/raven" \
  KINKO_DATA_DIR="$sandbox/data" KINKO_CONFIG="$sandbox/config/bootstrap.toml" \
  riela "$@"
