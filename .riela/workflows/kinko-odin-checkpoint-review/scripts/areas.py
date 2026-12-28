#!/usr/bin/python3 -I
"""List the angles of the checkpoint review."""
import json
import sys

AREAS = [
    {"id": "logic-storage", "title": "Logic bugs in vault data, sessions and files",
     "scope": "src/vault, src/storage, src/session, src/archive, src/folder, src/admin, src/secret, src/input. Look for wrong results, lost updates, crash and lock windows, error paths, expiry and time handling, ownership and lifetime of memory, wiping of secrets, and platform branches for Linux and Windows."},
    {"id": "logic-commands", "title": "Logic bugs in commands, child processes and sync",
     "scope": "src/cli, src/app, src/secrets, src/shell, src/process, src/provider, src/bws, src/sync, src/gostd, src/fault, slap. Look for differences from Go in results, messages, exit codes and precedence, quoting, partial sync, resume and conflict handling, error paths, and ownership and lifetime of memory. Check also that nothing specific to Bitwarden leaks through the provider boundary."},
    {"id": "performance", "title": "Performance against Go",
     "scope": "All Odin code. Build with -o:speed and compare with the oracle under the same load, alternating both. Known suspects: loading a vault with 100,000 entries, decoding 20,000 Bitwarden records, and JSON and Base64 in src/gostd. Find the causes, not only the numbers: repeated parsing, copies, allocation patterns, quadratic loops, needless fsync or child processes. Cover small vaults, large vaults and peak memory."},
    {"id": "maintainability", "title": "Maintainability",
     "scope": "All Odin code, tests, checks, scripts, proofs and models. Look for duplication between packages, dead code, needless layers, unclear ownership of memory, misleading names, large procedures, tests that prove nothing or are fragile, properties that do not reach the real code, leftovers of the template, and documents that disagree with the code."},
]

sys.stdin.readline()
print(json.dumps({"when": {"always": True}, "payload": {"areas": AREAS}}))
