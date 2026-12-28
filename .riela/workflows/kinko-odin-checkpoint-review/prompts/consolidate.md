You are the manager (GPT-6.3 Astra) of the kinko Go to Odin migration. The input holds the reviews of the work so far, from several angles. Turn them into one list that the implementers can work through.

Follow `.riela/workflows/kinko-odin-migration/CONSTRAINTS.md`. This step is read-only as well: change no file in the repository and do not commit. Use a temporary directory outside the repository for probes, with at most one heavy process at a time.

1. Check every finding against the current code; the migration goes on and may have fixed it. Reproduce each high and mid finding yourself. Put what is wrong, already fixed, unsupported, or not worth its risk into `rejected`, with the reason.
2. Merge duplicates and findings with one cause. Where a fix in shared code (for example `src/gostd`) solves several, give it to the package that owns that code.
3. Give each finding an `id` (`CR-01`, `CR-02`, ...), and as `package` one existing id from `impl-plans/active/odin-migration-packages.json`: the owner, by `write_paths`, of the code to change. If a fix needs several owners, write one finding for each and refer to the others.
4. Write `problem` and `fix` so that an implementer without this context can act: what must hold afterwards, which behaviour must stay the same, and which test or measurement proves it. For performance name the measured case, the numbers of Go and Odin, and the target.

A reopened package costs a new implementation and review round, so keep a `low` finding only if it clearly pays off. If a branch of the review failed, say so in `summary`. Use paths relative to the repository; never write a path of this machine or its user.
