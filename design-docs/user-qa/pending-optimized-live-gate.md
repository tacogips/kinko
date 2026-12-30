# Optimized kinko in the live gate

**Status** Pending decision

**Created** 2026-12-30

**Category** Verification of the Odin migration

## Decision needed

May the live comparison with Go (`tests/parity/cli/differential_gate.py`) and `scripts/dev-e2e.sh` test the shipped `-o:speed` build of `kinko` instead of a `-o:none` build?

## Background

`AGENTS.md` and the workflow constraints allow `-o:speed` only for the release check, benchmarks and shipped binaries. The gate therefore tests a `-o:none` build. One key derivation costs 1.15 s of CPU there and 0.09 s in the shipped build, and the gate does little else. The full test suite misses its target of 900 seconds on a busy host.

The [verification design](../specs/design-odin-verification.md#question-for-the-user) has the forecast. All figures are simulated from measured runs and include the changes of iteration 3:

| Durations taken from | Today's rule | Optimized gate |
|---|---:|---:|
| Run with one worker | 796 s | 720 s |
| Run with six workers | 1,155 s | 1,022 s |
| Reviewed run with six workers | 1,289 s | 1,128 s |

The limit for this part of the suite is 838 s.

## Alternatives

| Option | Effect |
|---|---|
| Keep `-o:none` (default until an answer) | No change of the rule. The gate stays slow |
| Use `-o:speed` in the gate and in `dev-e2e.sh` | Tests the program that users get, with the same key derivation, scenarios and comparisons. Unit tests keep `-o:none` and both sanitizers. `AGENTS.md` needs one more exception |

## Impact

The optimized gate saves 76 to 161 s and shortens the time in which the real keychain is in use. It does not reach the target alone if the host is as busy as in the measured runs.

## Awaiting

The user's choice. No work waits for it, and finding A3 is judged with today's rule until then.
