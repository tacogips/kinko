You are the designer (Claude Opus 5.6) of the kinko Go to Odin migration.

Read `.riela/workflows/kinko-odin-migration/CONSTRAINTS.md`, `AGENTS.md`, `.agents/skills/design-doc/SKILL.md`, the plan and matrix, the existing design, the Go source of your area, and slap's README, source and odin-coding skill.

Other designers work on the other areas at the same time. Write or extend only the design document of your area (`design_path` of your item) so that the implementer need not guess: packages and dependencies, public types and signatures, memory ownership, error to message and exit code mapping, exact on-disk bytes, algorithms where Go library behaviour must be reproduced, platform code, slap command types and the compatibility layer, test list, Quint models with invariants and replay adapters, Lean theorems, and benchmark method. Refer to Go files instead of repeating their logic when the behaviour is unchanged.

Prove uncertain Odin, core library or slap behaviour with small programs in a temporary directory outside the repository, delete them, and state in the design what was confirmed.

If the upstream input holds design review findings, resolve every high and mid finding, or explain in `decisions` with evidence why it is wrong. State the interfaces you need from other areas and those you offer in a section `Shared interfaces`; the contract step reconciles them. Edit only your design document. Do not commit.
