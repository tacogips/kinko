#!/usr/bin/env bash

set -euo pipefail
if [ -z "${KINKO_DEV_E2E_PASSWORD:-}" ]; then
  if command -v openssl >/dev/null 2>&1; then
    KINKO_DEV_E2E_PASSWORD="$(openssl rand -hex 16)"
  else
    KINKO_DEV_E2E_PASSWORD="$(head -c 24 /dev/urandom | base64 | tr -d '\n' | tr '/+' 'ab')"
  fi
fi

cd "$(dirname "${BASH_SOURCE[0]}")/.."
checkout="$(pwd -P)"
python_bin="$(mise which python)"
binary="${KINKO_TEST_KINKO:-}"
if [[ -z "$binary" ]]; then
  binary="$(mise exec -- python -B scripts/package_checks.py program kinko)"
fi
[[ "$binary" = /* && -x "$binary" ]]

# Use the real HOME for the keychain and a private directory for vault state.
umask 077
E2E_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/kinko-dev-e2e.XXXXXX")"
E2E_ROOT="$(cd "$E2E_ROOT" && pwd -P)"
E2E_KINKO_DIR="$E2E_ROOT/data"
E2E_CONFIG_PATH="$E2E_ROOT/config/bootstrap.toml"
E2E_LOG_DIR="$E2E_ROOT/logs"
mkdir -p "$E2E_KINKO_DIR" "$E2E_ROOT/config" "$E2E_LOG_DIR"
export KINKO_DATA_DIR="$E2E_KINKO_DIR" KINKO_CONFIG="$E2E_CONFIG_PATH"
cd "$E2E_ROOT"

kinko() {
  "$binary" --kinko-dir "$E2E_KINKO_DIR" --config "$E2E_CONFIG_PATH" "$@"
}

cleanup() {
  local status=$?
  if [[ -f "$E2E_LOG_DIR/bootstrap.bak" ]]; then
    mv -f -- "$E2E_LOG_DIR/bootstrap.bak" "$E2E_CONFIG_PATH"
  fi
  if [[ -f "$E2E_KINKO_DIR/vault/meta.v1.json" ]] && ! kinko lock >/dev/null 2>&1; then
    printf 'Keychain cleanup failed for the isolated vault at %s\n' "$E2E_KINKO_DIR" >&2
    exit 1
  fi
  cd "$checkout"
  rm -rf -- "$E2E_ROOT"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'printf "dev-e2e failed in scenario %s (line %s)\n" "$scenario" "$LINENO" >&2' ERR

# 1) no-arg invocation shows help
scenario=1
kinko 2>&1 | grep -E '^Usage:'

# 2) init with password confirmation
scenario=2
printf "%s\n%s\n" "$KINKO_DEV_E2E_PASSWORD" "$KINKO_DEV_E2E_PASSWORD" | kinko --force --confirm=false init >"$E2E_LOG_DIR/init.out" 2>/dev/null
grep -E 'initialized' "$E2E_LOG_DIR/init.out"

# 3) re-init must fail
scenario=3
WRONG_PASS="${KINKO_DEV_E2E_WRONG_PASSWORD:-__wrong_password__}"
cp "$E2E_KINKO_DIR/vault/meta.v1.json" "$E2E_LOG_DIR/meta.before"
if printf "%s\n" "$WRONG_PASS" | kinko --confirm=false init >"$E2E_LOG_DIR/reinit.out" 2>"$E2E_LOG_DIR/reinit.err"; then
  echo "re-init unexpectedly succeeded"
  exit 1
fi
grep -Eq 'already initialized' "$E2E_LOG_DIR/reinit.err"
grep -E 'password is invalid' "$E2E_LOG_DIR/reinit.err"
cmp "$E2E_LOG_DIR/meta.before" "$E2E_KINKO_DIR/vault/meta.v1.json"

# 4) unlock failure boundary: 3 wrong attempts must fail and stay locked
scenario=4
if printf "%s\n%s\n%s\n" "$WRONG_PASS" "$WRONG_PASS" "$WRONG_PASS" | kinko unlock --timeout 5m >"$E2E_LOG_DIR/unlock-wrong.out" 2>"$E2E_LOG_DIR/unlock-wrong.err"; then
  echo "unlock unexpectedly succeeded with wrong password"
  exit 1
else
  test "$?" -eq 10
fi
test "$(grep -c 'Unlock failed\. Try again' "$E2E_LOG_DIR/unlock-wrong.err")" -eq 2
grep -E 'unlock failed after 3 attempts' "$E2E_LOG_DIR/unlock-wrong.err"
kinko status | grep -E '^locked$'

# 5) unlock success path
scenario=5
printf "%s\n" "$KINKO_DEV_E2E_PASSWORD" | kinko unlock --timeout 5m >"$E2E_LOG_DIR/unlock-ok.out" 2>"$E2E_LOG_DIR/unlock-ok.err"
grep -E 'unlocked' "$E2E_LOG_DIR/unlock-ok.out"
kinko status | grep -E '^unlocked'

# 6) set/get/show basics
scenario=6
kinko set-key FOO --value bar
MASKED="$(kinko get FOO)"
test "$MASKED" != "bar"
REVEAL="$(kinko --force --confirm=false get --reveal FOO)"
test "$REVEAL" = "bar"
WEIRD_VALUE="a'b \$() \`tick\`"
kinko set-key WEIRD --value "$WEIRD_VALUE"
WEIRD_ASSIGN="$(kinko --force --confirm=false export bash | grep -E '^export WEIRD=')"
EXPECTED="$WEIRD_VALUE" ASSIGN="$WEIRD_ASSIGN" bash -c 'eval "$ASSIGN"; test "$WEIRD" = "$EXPECTED"'

# 7) bulk delete scope
scenario=7
kinko set-key BAR --value baz
printf "%s\n" "$KINKO_DEV_E2E_PASSWORD" | kinko delete --all --yes
SHOW_OUT="$(kinko show)"
test -z "$SHOW_OUT"

# 8) sensitive output deny path: non-tty redirection without --force must fail
scenario=8
kinko set-key FOO --value bar
if kinko get --reveal FOO >"$E2E_LOG_DIR/reveal-denied.out" 2>"$E2E_LOG_DIR/reveal-denied.err"; then
  echo "reveal unexpectedly succeeded without --force on redirected output"
  exit 1
fi
grep -E 'sensitive output blocked for non-tty/redirection' "$E2E_LOG_DIR/reveal-denied.err"
if kinko export bash >"$E2E_LOG_DIR/export-denied.out" 2>"$E2E_LOG_DIR/export-denied.err"; then
  echo "export unexpectedly succeeded without --force on redirected output"
  exit 1
fi
grep -E 'sensitive output blocked for non-tty/redirection' "$E2E_LOG_DIR/export-denied.err"

# 9) export/exec success checks
scenario=9
kinko --force --confirm=false export bash >"$E2E_LOG_DIR/export.out"
grep -Eq '^export FOO=' "$E2E_LOG_DIR/export.out"
test "$(kinko exec --all -- sh -c 'printf "%s" "$FOO"')" = bar

# 10) shared/repo export->import round-trip with default import behavior
scenario=10
kinko set --shared SHARED_ONLY=shared DUP=shared
kinko set DUP=repo REPO_ONLY=repo
ROUNDTRIP_EXPORT="$(
  kinko --force --confirm=false export bash
)"
printf "%s\n" "$KINKO_DEV_E2E_PASSWORD" | kinko delete --all --yes
printf "%s\n" "$KINKO_DEV_E2E_PASSWORD" | kinko delete --shared --all --yes
SHOW_OUT="$(kinko show)"
test -z "$SHOW_OUT"
printf "%s\n" "$ROUNDTRIP_EXPORT" | kinko import bash --yes
DUP_RESOLVED="$(kinko --force --confirm=false get --reveal DUP)"
test "$DUP_RESOLVED" = "repo"
kinko delete --yes DUP
DUP_FALLBACK="$(kinko --force --confirm=false get --reveal DUP)"
test "$DUP_FALLBACK" = "shared"
SHARED_ONLY_VAL="$(kinko --force --confirm=false get --reveal SHARED_ONLY)"
test "$SHARED_ONLY_VAL" = "shared"
REPO_ONLY_VAL="$(kinko --force --confirm=false get --reveal REPO_ONLY)"
test "$REPO_ONLY_VAL" = "repo"

# 11) lock + enforcement checks
scenario=11
kinko lock
kinko status | grep -E '^locked$'
for command_text in "get FOO" "show" "set-key FOO --value x" "exec --all -- env"; do
  read -r -a command_args <<< "$command_text"
  log_name="${command_text// /-}"
  if kinko "${command_args[@]}" >"$E2E_LOG_DIR/locked-$log_name.out" 2>"$E2E_LOG_DIR/locked-$log_name.err"; then
    echo "locked-state command unexpectedly succeeded: $command_text"
    exit 1
  fi
  grep -E '^locked$' "$E2E_LOG_DIR/locked-$log_name.err"
done
if printf "%s\n" "$KINKO_DEV_E2E_PASSWORD" | kinko delete --all --yes >"$E2E_LOG_DIR/locked-delete.out" 2>"$E2E_LOG_DIR/locked-delete.err"; then
  echo "locked-state bulk delete unexpectedly succeeded"
  exit 1
else
  test "$?" -eq 13
fi
grep -E '^Re-enter password: Failed to load vault\.$' "$E2E_LOG_DIR/locked-delete.err"
if kinko --force --confirm=false export bash >"$E2E_LOG_DIR/locked-export.out" 2>"$E2E_LOG_DIR/locked-export.err"; then
  echo "locked-state export unexpectedly succeeded"
  exit 1
fi
grep -E '^locked$' "$E2E_LOG_DIR/locked-export.err"

# 12) timeout expiry should auto-lock
scenario=12
printf "%s\n" "$KINKO_DEV_E2E_PASSWORD" | kinko unlock --timeout 1s >"$E2E_LOG_DIR/unlock-short.out" 2>"$E2E_LOG_DIR/unlock-short.err"
sleep 2
kinko status | grep -E '^locked$'

# 13) unlock for explosion negative and positive scenarios
scenario=13
printf "%s\n" "$KINKO_DEV_E2E_PASSWORD" | kinko unlock --timeout 5m >"$E2E_LOG_DIR/unlock-exp.out" 2>"$E2E_LOG_DIR/unlock-exp.err"
if printf "%s\ny\nBADTOKEN\n" "$WRONG_PASS" | kinko explosion >"$E2E_LOG_DIR/explosion-wrong-pass.out" 2>"$E2E_LOG_DIR/explosion-wrong-pass.err"; then
  echo "explosion unexpectedly succeeded with wrong password"
  exit 1
fi
grep -E 'password is invalid' "$E2E_LOG_DIR/explosion-wrong-pass.err"
test -f "$E2E_KINKO_DIR/vault/meta.v1.json"

printf "%s\nn\n" "$KINKO_DEV_E2E_PASSWORD" | kinko explosion >"$E2E_LOG_DIR/explosion-cancel-1.out" 2>"$E2E_LOG_DIR/explosion-cancel-1.err"
grep -E '^aborted$' "$E2E_LOG_DIR/explosion-cancel-1.out"
test -f "$E2E_KINKO_DIR/vault/meta.v1.json"

printf "%s\ny\nWRONGTOKEN\n" "$KINKO_DEV_E2E_PASSWORD" | kinko explosion >"$E2E_LOG_DIR/explosion-cancel-2.out" 2>"$E2E_LOG_DIR/explosion-cancel-2.err"
grep -E '^aborted$' "$E2E_LOG_DIR/explosion-cancel-2.out"
test -f "$E2E_KINKO_DIR/vault/meta.v1.json"

EXPLOSION_TOKEN="$("$python_bin" -IB -c 'import hashlib, sys; print(hashlib.sha256(("kinko.explosion.v1:" + sys.argv[1]).encode()).hexdigest()[:12].upper())' "$E2E_KINKO_DIR")"
printf "%s\ny\n%s\n" "$KINKO_DEV_E2E_PASSWORD" "$EXPLOSION_TOKEN" | kinko explosion >"$E2E_LOG_DIR/explosion-ok.out" 2>"$E2E_LOG_DIR/explosion-ok.err"
grep -E 'explosion completed' "$E2E_LOG_DIR/explosion-ok.out"
test ! -e "$E2E_KINKO_DIR/vault/meta.v1.json"

# 14) post-reset no-arg invocation shows help
scenario=14
kinko 2>&1 | grep -E '^Usage:'

# 15) bootstrap tamper should be blocked
scenario=15
printf "%s\n%s\n" "$KINKO_DEV_E2E_PASSWORD" "$KINKO_DEV_E2E_PASSWORD" | kinko --force --confirm=false init >"$E2E_LOG_DIR/init2.out" 2>/dev/null
cp "$E2E_CONFIG_PATH" "$E2E_LOG_DIR/bootstrap.bak"
printf "api_key=\"forbidden\"\n" >> "$E2E_CONFIG_PATH"
if kinko status >"$E2E_LOG_DIR/bootstrap-status.out" 2>"$E2E_LOG_DIR/bootstrap-status.err"; then
  echo "status unexpectedly succeeded with tampered bootstrap config"
  exit 1
fi
grep -E 'bootstrap config contains sensitive-looking key' "$E2E_LOG_DIR/bootstrap-status.err"
mv "$E2E_LOG_DIR/bootstrap.bak" "$E2E_CONFIG_PATH"

# F30) preview and apply a legacy path metadata upgrade through public dispatch
scenario=F30
fake_bws="${KINKO_TEST_FAKE_BWS:-}"
if [[ -z "$fake_bws" ]]; then
  fake_bws="$(cd "$checkout" && mise exec -- python -B scripts/package_checks.py program fake_bws)"
fi
[[ "$fake_bws" = /* && -x "$fake_bws" ]]
mkdir "$E2E_ROOT/project" "$E2E_ROOT/bin"
export KINKO_BWS_BIN="$E2E_ROOT/bin/stub-stateful"
export KINKO_BWS_ACCESS_TOKEN=fixture-kinko-token
ln -s -- "$fake_bws" "$KINKO_BWS_BIN"
bws=(--provider=bws --project-id=fixture-project --bws-server-url=https://example.invalid
     --bws-transport=cli-legacy --allow-secret-argv --json)
printf "%s\n" "$KINKO_DEV_E2E_PASSWORD" | kinko unlock --timeout 5m >"$E2E_LOG_DIR/upgrade-unlock.out"
kinko --path "$E2E_ROOT/project" set-key UPGRADE --value fixture-upgrade-value
printf "%s\n" "$KINKO_DEV_E2E_PASSWORD" | kinko sync push "${bws[@]}" \
  --map-path="work=$E2E_ROOT" --progress=none >"$E2E_LOG_DIR/upgrade-push.json"
kinko config show >"$E2E_LOG_DIR/upgrade-config.out"

# Keep the logical baseline and substitute the remote record it used to point
# at. The test uses the shipped CLI to store the resulting encrypted state.
legacy_state="$("$python_bin" -IB - "$E2E_ROOT" <<'PY'
import hashlib
import json
from pathlib import Path
import sys

root = Path(sys.argv[1])
state_line, = (root / "logs/upgrade-config.out").read_text().splitlines()
key, payload = state_line.split("=", 1)
assert key == "sync.bws.v1"
state = json.loads(payload)
baseline, = state["entries"].values()
assert baseline["logical_path"] == "work/project" and baseline["key"] == "UPGRADE"
remote_file = root / "bin/state.json"
record, = json.loads(remote_file.read_text())
note = json.loads(record["note"])
assert note.pop("logical_path") == "work/project"
note["kinko_sync_format"] = 1
note["path"] = baseline["local_path"]
scope = "\0".join(("kinko.scope.v1", note["profile"], "path", note["path"]))
suffix = hashlib.sha256(scope.encode()).hexdigest()[:8]
name = f"{note['machine_id']}_{suffix}_UPGRADE"
record.update(id="legacy-upgrade-record", key=name, note=json.dumps(note, separators=(",", ":")))
baseline.update(name=name, secret_id=record["id"])
state.pop("ownership", None)
remote_file.write_text(json.dumps([record], separators=(",", ":")))
print(json.dumps(state, separators=(",", ":")))
PY
)"
kinko config set sync.bws.v1 "$legacy_state"
cp "$E2E_ROOT/bin/state.json" "$E2E_LOG_DIR/upgrade-before.json"
cp "$E2E_KINKO_DIR/vault/config.v1.bin" "$E2E_LOG_DIR/upgrade-config-before.bin"
: >"$E2E_ROOT/bin/mutations.log"
printf "%s\n" "$KINKO_DEV_E2E_PASSWORD" | kinko sync reconcile "${bws[@]}" \
  --upgrade-metadata >"$E2E_LOG_DIR/upgrade-preview.json"
cmp "$E2E_LOG_DIR/upgrade-before.json" "$E2E_ROOT/bin/state.json"
cmp "$E2E_LOG_DIR/upgrade-config-before.bin" "$E2E_KINKO_DIR/vault/config.v1.bin"
test ! -s "$E2E_ROOT/bin/mutations.log"
printf "%s\n" "$KINKO_DEV_E2E_PASSWORD" | kinko sync reconcile "${bws[@]}" \
  --upgrade-metadata --yes >"$E2E_LOG_DIR/upgrade-apply.json"
kinko config show >"$E2E_LOG_DIR/upgrade-config.out"
"$python_bin" -IB - "$E2E_ROOT" <<'PY'
import json
from pathlib import Path
import sys

root = Path(sys.argv[1])
preview = json.loads((root / "logs/upgrade-preview.json").read_text())
applied = json.loads((root / "logs/upgrade-apply.json").read_text())
assert preview["applied"] is False and len(preview["actions"]) == 1
assert applied["applied"] is True and len(applied["actions"]) == 1
record, = json.loads((root / "bin/state.json").read_text())
note = json.loads(record["note"])
assert note["kinko_sync_format"] == 2 and note["logical_path"] == "work/project"
assert record["value"] == "fixture-upgrade-value"
assert (root / "bin/mutations.log").read_text().splitlines() == [f"create {record['key']}", "delete"]
state_line, = (root / "logs/upgrade-config.out").read_text().splitlines()
state = json.loads(state_line.split("=", 1)[1])
baseline, = state["entries"].values()
assert baseline["secret_id"] == record["id"] != "legacy-upgrade-record"
assert state.get("metadata_upgrade") is None
PY
echo "production metadata upgrade passed"

echo "dev-e2e passed"
