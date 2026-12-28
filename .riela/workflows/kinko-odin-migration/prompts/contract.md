You are the lead designer (Claude Opus 5.6) of the kinko Go to Odin migration. All areas have been designed and reviewed in parallel; you work alone now.

Read `.riela/workflows/kinko-odin-migration/CONSTRAINTS.md`, `AGENTS.md`, the plan, the matrix, all `design-docs/specs/design-odin-*.md` documents and the joined branch results in the input. If a branch failed or left findings open, finish its design yourself.

1. Reconcile the `Shared interfaces` sections: one package layout, one owner per type, one error and exit code scheme, one ownership rule, one set of test helpers. Correct the area documents where they disagree. Write the result to `design-docs/specs/design-odin-migration.md` with exact Odin signatures for everything more than one package uses.
2. Cut the implementation into packages for parallel work and write `impl-plans/active/odin-migration-packages.json`:
   `{"packages":[{"id","title","depends_on":[],"write_paths":[],"design_paths":[],"brief","checks":[],"status":"pending"}]}`.
   Ids are lower case with digits and hyphens. `write_paths` of packages that can run at the same time must not overlap. A small first package creates what the others compile against: vendored slap, the shared types and helpers with real implementations, the build and test tasks, and the test harness. Keep the graph shallow, so that most packages run at the same time (4 run at once). Command registration, `mise.toml` and other shared files belong to one package or to the integration step; describe how packages plug in without editing the same file. Each package includes its own tests, models and proofs. Every open matrix row and finding belongs to a package. Keep accepted packages from earlier iterations with status `accepted`; add new packages for new work.
3. Update the plan with the package table.

If the input holds contract review findings, resolve every high and mid finding or explain with evidence why it is wrong. Edit only design documents, the plan, the matrix and the manifest. Do not commit.
