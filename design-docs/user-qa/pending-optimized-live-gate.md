# Optimized kinko in the live gate

**Status** Pending decision

**Created** 2026-12-30

**Category** Verification of the Odin migration

## Decision needed

May the live comparison with Go (`tests/parity/cli/differential_gate.py`) and `scripts/dev-e2e.sh` test the shipped `-o:speed` build of `kinko` instead of a `-o:none` build?

## Background

`AGENTS.md` and the workflow constraints allow `-o:speed` only for the release check, benchmarks and shipped binaries. The gate therefore tests a `-o:none` build. One key derivation costs 1.15 s of CPU there and 0.09 s in the shipped build, and the gate does little else. The full test suite meets its target of 900 seconds under this rule. With six workers it took 564.15 and 560.11 s (I194) and 484.03 s (I204), at one-minute loads between 4 and 15.

The [verification design](../specs/design-odin-verification.md#question-for-the-user) has an older projection. It was simulated from runs of iteration 2 at loads between 27 and 58, before the changes of iteration 3 were measured. It covers only the part of the suite that the check runner controls, so its figures cannot be compared with the measured times above:

| Durations taken from | Today's rule | Optimized gate |
|---|---:|---:|
| Run with one worker | 796 s | 720 s |
| Run with six workers | 1,155 s | 1,022 s |
| Reviewed run with six workers | 1,289 s | 1,128 s |

The limit for this part was 838 s. The suite was not measured again at such a load.

## Alternatives

| Option | Effect |
|---|---|
| Keep `-o:none` (default until an answer) | No change of the rule. The target is met, and the gate stays the slower of the two |
| Use `-o:speed` in the gate and in `dev-e2e.sh` | Tests the program that users get, with the same key derivation, scenarios and comparisons. Unit tests keep `-o:none` and both sanitizers. `AGENTS.md` needs one more exception |

## Impact

The simulation projects a saving of 76 to 161 s on a busy host and a shorter use of the real keychain. The saving was not measured, and the target does not depend on it.

## Awaiting

The user's choice. No work waits for it. Until then the live gate and `dev-e2e.sh` test the `-o:none` build.
