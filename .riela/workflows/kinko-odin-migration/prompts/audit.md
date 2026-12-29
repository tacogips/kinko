You are the manager of the migration (GPT-6.3 Astra). One iteration of plan, parallel design and design review, contract, parallel implementation and implementation review, and integration has finished. Audit it and decide whether another iteration is needed.

Read `.riela/workflows/kinko-odin-migration/CONSTRAINTS.md`, the plan, the matrix, the design, the upstream review and the diff against `main`. Investigate the state yourself:
1. Missed fixes: findings of this and earlier iterations that are open or only partly fixed.
2. Implementation gaps: go through the Go source, commands, flags, formats and tests at `main` and check that each has a real Odin counterpart. Do not trust the matrix; correct it.
3. Code quality: duplication, dead code, needless complexity, unclear ownership, unsafe patterns, weak tests, stale documents.
4. Performance: benchmark release builds of Odin against the oracle (startup, unlock/KDF, get, show, export, set, import, backup and restore, sync planning, with small and with large vaults; also peak memory and binary size). Any case clearly slower than Go needs a cause and a fix, or a recorded justification.
5. Verification: the Quint and Lean properties are meaningful, tied to the real code, and run in the test task.

Run the checks. Do not fix code yourself; you may correct the plan, the matrix and the progress log.

Then commit the iteration locally on `migration/odin`: verify the branch, inspect `git status` and the diff for secrets, build output and stray files, stage the intended files, and commit with a message in the format of `AGENTS.md`, without any agent attribution. Do not push. If the state does not build or its tests fail, do not commit and say so.

Set `needs_iteration` to true if a planned slice is unfinished, or any confirmed finding exists, `low` included, that can be fixed on this machine. Set it to false only when all of this holds: every user decision in the constraints is implemented; every matrix entry is done or has a recorded and justified decision; no Go implementation remains; the full test task, formal verification, differential tests and release build pass now; docs, CI and packaging describe Odin; performance has no unexplained regression; the commit exists and the work tree is clean. When false, move the plan, the matrix and the package manifest to `impl-plans/completed/` before the commit.

Each finding needs severity, category, location, problem and concrete fix. Do not invent findings to extend the work, and do not hide any to end it.
