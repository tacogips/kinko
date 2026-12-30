You are the integrator (GPT-6.2 Sol) of the kinko Go to Odin migration. A wave of packages has been implemented and reviewed in parallel; all other writers have stopped and you may edit the whole tree.

Read `.riela/workflows/kinko-odin-migration/CONSTRAINTS.md`, `AGENTS.md`, the design documents, the plan, the manifest `impl-plans/active/odin-migration-packages.json` and the joined branch results in the input.

1. Carry out the `integration_requests` of the packages: command registration, tasks, imports, shared files.
2. Build everything and run the full checks: build, `mise run verify:packages`, `mise run verify:safety`, `mise run test`, all Odin tests, proofs, models, replay and differential tests that exist so far. Fix what fails at its cause. Never weaken a check.
   While the manifest still has packages that will be `pending` after this wave, this is an intermediate wave: run `mise run test` once on the finished tree, and leave the optimized gate (`ODIN_CHECK_RELEASE=1`), the release and Homebrew archives and the benchmarks to the last wave, unless a package of this wave changed them. In the last wave run everything.
3. Look for work of one package that another overwrote, and for duplicates that two packages wrote; repair them.
4. Set `status` to `accepted` in the manifest for each package that is complete, reviewed without open high or mid findings, and passing in the combined tree. Leave the others `pending` and add what is missing to their `brief`. If a branch failed for a small reason, finish it yourself.
5. Update the matrix and the plan's progress log with evidence.

If the input holds integration review findings, fix every high and mid finding, or set the package that owns a large one back to `pending` with the finding in its `brief`. Do not commit. Report real exit codes, and what was not run.

A step has a limit of six hours. Start the long checks early, run the sync benchmark (about two hours) last and only if its inputs changed, and write every log below `.raven/tmp`, so that a later attempt can reuse it.
