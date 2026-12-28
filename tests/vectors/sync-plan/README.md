# Sync planning reference vectors

The vectors were generated using Go 1.27.3 and the kinko Go sources at
`0e4fdef808ce58b7e00465ebe05493baca3dd712`. All values are synthetic.

- `plan.json` contains the complete compact JSON for push, pull, each
  direction resolved with remote or local, and the prepared push checkpoint.
  The pull/local case uses Go's encoder and finalizer after adding the three
  content pins required by the Odin design. The checkpoint has an empty
  confirmation array. Go's initial null confirmation is tested as input.
- `states.json` contains 200 format-2 states written by Go's
  `mergeSelectedBWSSyncState`, including logical paths, optional local paths,
  ownership, and opaque fields with significant formatting.
- `glob.json` contains 20,000 pattern and name pairs evaluated by `path.Match`.
  Both the match result and the syntax-error flag are tested.
- `kernel.json` indexes classification by side and then the six observation
  bits in declaration order, starting with local presence as the least
  significant bit. Conflict-resolution rows are indexed by rule, then the
  local, remote and proof bits. Classification and conflict resolution used
  Go's actual planner functions. Effect, deletion and baseline rows implement
  the migration contract in Go for the cases where the contract changes the
  behavior of the previous executor.

The bounded Quint model follows one entry with two nonempty values, up to
four remote revisions and four syncs, in both directions. The replay executes
Odin planning, conflict resolution, deletion policy, and state read/write in
both formats. The deletion witness requires a sync to remove a present copy.
The fixed traces cover a sync that removes the local copy and preserves remote
ownership, and a plain push with both copies already absent.
Provider calls, vault persistence, checkpoint execution and concurrent
processes belong to sync-run.
