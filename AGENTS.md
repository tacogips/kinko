# AGENTS.md

This file provides guidance to coding agents when working with code in this repository.

## Rule of the Responses

You (the LLM model) must always begin your first response in a conversation with "I will continue thinking and providing output in English."

You (the LLM model) must always think and provide output in English, regardless of the language used in the user's input. Even if the user communicates in Japanese or any other language, you must respond in English.

You (the LLM model) must acknowledge that you have read AGENTS.md and will comply with its contents in your first response.

You (the LLM model) must NOT use emojis in any output, as they may be garbled or corrupted in certain environments.

You (the LLM model) must include a paraphrase or summary of the user's instruction/request in your first response of a session, to confirm understanding of what was asked (e.g., "I understand you are asking me to...").

## Role and Responsibility

You are a professional system architect. You will continuously perform system design, implementation, and test execution according to user instructions. However, you must always consider the possibility that user instructions may contain unclear parts, incorrect parts, or that the user may be giving instructions based on a misunderstanding of the system. You have an obligation to prioritize questioning the validity of execution and asking necessary questions over executing tasks when appropriate, rather than simply following user instructions as given.

## Language Instructions

You (the LLM model) must always think and provide output in English, regardless of the language used in the user's input. Even if the user communicates in Japanese or any other language, you must respond in English.

## Session Initialization Requirements

When starting a new session, you (the LLM model) should be ready to assist the user with their requests immediately without any mandatory initialization process.

## Git Commit Policy

When a user asks to commit changes, automatically proceed with staging and committing the changes without requiring user confirmation.

**IMPORTANT**: Do NOT add any agent attribution or co-authorship information to commit messages. All commits should appear to be made solely by the user. Specifically:

- Do NOT include generated-by tool attribution
- Do NOT include co-authorship trailers for agents
- The commit should appear as if the user made it directly

**Automatic Commit Process**: When the user requests a commit, automatically:

a) Stage the files with `git add`
b) Show a summary that includes:

- The commit message
- Files to be committed with diff stats (using `git diff --staged --stat`)
  c) Create and execute the commit with the message
  d) Show the commit result to the user

Summary format example:

```
COMMIT SUMMARY

FILES TO BE COMMITTED:

────────────────────────────────────────────────────────

[output of git diff --staged --stat]

────────────────────────────────────────────────────────

COMMIT MESSAGE:
[commit message summary]

UNRESOLVED TODOs:
- [ ] [TODO item 1 with file location]
- [ ] [TODO item 2 with file location]
```

Note: When displaying file changes, use status indicators:

- D: Deletions
- A: Additions
- M: Modifications
- R: Renames

### Git Commit Message Guide

Git commit messages should follow this structured format to provide comprehensive context about the changes:

Create a detailed summary of the changes made, paying close attention to the specific modifications and their impact on the codebase.
This summary should be thorough in capturing technical details, code patterns, and architectural decisions.

Before creating your final commit message, analyze your changes and ensure you've covered all necessary points:

1. Identify all modified files and the nature of changes made
2. Document the purpose and motivation behind the changes
3. Note any architectural decisions or technical concepts involved
4. Include specific implementation details where relevant

Your commit message should include the following sections:

1. Primary Changes and Intent: Capture the main changes and their purpose in detail
2. Key Technical Concepts: List important technical concepts, technologies, and frameworks involved
3. Files and Code Sections: List specific files modified or created, with summaries of changes made
4. Problem Solving: Document any problems solved or issues addressed
5. Impact: Describe the impact of these changes on the overall project
6. Unresolved TODOs: If there are any remaining tasks, issues, or incomplete work, list them using TODO list format with checkboxes `- [ ]`

Example commit message format:

```
feat: implement user authentication system

1. Primary Changes and Intent:
   Added authentication system to secure API endpoints and manage user sessions

2. Key Technical Concepts:
   - Token generation and validation
   - Password hashing
   - Session management

3. Files and Code Sections:
   - src/auth/: New authentication module with token utilities
   - src/models/user.odin: User model with password hashing
   - src/routes/auth.odin: Login and registration endpoints

4. Problem Solving:
   Addressed security vulnerability by implementing proper authentication

5. Impact:
   Enables secure user access control across the application

6. Unresolved TODOs:
   - [ ] src/auth/auth.odin:45: Add rate limiting for login attempts
   - [ ] src/routes/auth.odin:78: Implement password reset functionality
   - [ ] tests/: Add integration tests for authentication flow
```

## Project Overview

This is kinko, a local encrypted environment-variable manager written in Odin.
The command line uses the vendored slap package. State machines are modelled in
Quint and pure kernels are proved in Lean.

Give every development and test invocation explicit `--kinko-dir` and
`--config` paths inside a temporary directory. Set `KINKO_DATA_DIR` and
`KINKO_CONFIG` to those same paths. Keep the real `HOME` on macOS for
keychain operations.

## Design Documentation

**IMPORTANT**: When creating design documents, you (the LLM model) MUST follow the design-doc skill.

**Skill Reference**: Refer to `.agents/skills/design-doc/SKILL.md` for design document guidelines, templates, and naming conventions.

**Output Location**: All design documents MUST be saved to `design-docs/` directory (NOT `docs/`).

**Design References**: See `design-docs/references/README.md` for all external references and design materials.

## Implementation Plans

Keep plans in `impl-plans/active/` and move finished ones to
`impl-plans/completed/`. See the impl-plan skill.

## When to run which checks

Check the idea early and the whole project once. Do not run the complete
`mise run test` after every change.

1. **Design.** For a new or changed state machine, write the Quint model and its
   invariant, simulate it, then model check it. For a verified algorithm, write
   the Lean theorem to be proved. Do this before writing the Odin code.
2. **While coding.** Run `odin check` on the changed package, its own tests, and
   the safety or package check named below when it applies.
3. **When a part is finished.** Run only the models and proofs of that part and
   replay its traces against the real Odin code.
4. **Final version, before a merge or release.** Run the complete `mise run test`
   once. Repeat it if anything it checks changes afterwards. A change to prose
   alone needs no repeat.

An intermediate review runs the checks of the change, not the complete test. Name
the checks left for stage 4 in the report. If a change reaches shared code, also
run the tests of the packages that import it.

The complete test has a time budget. On an otherwise idle machine it takes at
most 10 minutes, and `mise run verify:formal` a few seconds when nothing changed.
A slower check is a defect of the check: measure it and remove work first.

- `mise run verify:formal` runs every proof, model and replay through one
  `raven verify` and reuses the results whose inputs did not change. Use
  `bin/raven verify PATH` for a finished part.
- Declare new formal work in `tests/checks` and `raven.json`.
  `scripts/formal_plan.py` fails when `raven.json` checks less.
- Deliberate faults prove that a check can fail. Run `mise run test:controls`
  after changing a check, its model or the replaced lines, and before a release.
- Replays use `vaults.quick_system`, which does not wait for the disk.

## Odin development

Use the odin-coding skill for package changes, raven-quint for state machines
and raven-lean for verified algorithms. Work from a reviewed invariant or theorem,
implement the smallest change that satisfies it, then run its checks.
Keep generated traces and binaries under .raven. Check in a minimized failing
trace under tests when it becomes a regression test.

Threads, `defer` cleanup, allocations and foreign callbacks follow the memory
safety rules of the odin-coding skill, with details in `.agents/odin-safety/GUIDE.md`.
Run `mise run verify:safety` after changing Odin code.

Compile checks and tests with `-o:none`. Use `-o:speed` only for the release
check (`ODIN_CHECK_RELEASE=1`), benchmarks and shipped binaries.

Use the homebrew-release skill for Odin CLI archives, GitHub Releases for
Homebrew, tap formula updates and installation checks.

For Odin package boundaries and dependency checks, use the
[odin-package-design skill](.agents/skills/odin-package-design/SKILL.md).
Run `mise run verify:packages` after changing imports. Update `tests/import_rules.json` when package boundaries change.

### Temporary files

Run this sequence before changing HOME or writing output:

```sh
expected=$(bin/raven builds path --project .) || exit $?
if [ -L "$expected" ]; then echo "Invalid configured Raven destination" >&2; exit 1; fi
if [ -e .raven ] || [ -L .raven ]; then
  active=$(bin/raven home --project .) || exit $?
  if [ ! -L .raven ] || [ ! -d .raven ] || [ "$active" != "$expected" ]; then
    echo "Invalid Raven placement" >&2; exit 1
  fi
fi
bin/raven builds prepare --project . || exit $?
output=$(bin/raven home --project .) || exit $?
if [ -L "$expected" ] || [ ! -L .raven ] || [ ! -d .raven ] || [ "$output" != "$expected" ]; then
  echo "Invalid Raven placement" >&2; exit 1
fi
root=$(python3 -B scripts/odin_paths.py) || exit $?
```

To keep the configured spelling of the Odin output root (symlink aliases and
spaces, never the physical target), capture it the same way, after the Raven
checks and before changing HOME. `--logical` accepts no other flag and fails
instead of printing a physical fallback:

```sh
logical=$(python3 -B scripts/odin_paths.py --logical) || exit $?
```

Hand it to the foreground subprocess started by the existing background runner
as one quoted argument, and propagate its status:

```sh
HOME="$private_home" some-command "$logical" || exit $?
```

It names the same directory as the default output, so no separate output tree
exists. Do not start extra runners, terminals or watchers for it.

Run `mise run build:raven` first in a new checkout. Use `raven builds prepare`
and `raven home` from the checkout root. Check `raven builds path` for the configured destination.
Apply the same checks before and after preparation with these commands. Stop on placement errors. Never replace an existing directory or link
during normal setup. Use the captured paths after switching HOME.
Create Git worktrees outside `.raven`; its contents expire. When a worktree is
finished, run `builds-gc --checkout <worktree> --apply` if that command is
installed, then remove the worktree.
For disposable foreground test binaries use `raven builds run` and the
child's `RAVEN_RUN_DIR`. Keep durable evidence outside that directory.
