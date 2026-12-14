---
name: impl-plan
description: Turn designs into scoped tasks and track deliverables, dependencies and acceptance evidence.
allowed-tools: Read, Write, Glob, Grep
---

# Execution plans

Read the relevant design section and existing work. Extend the matching plan when possible. Use `impl-plans/templates/plan-template.md` for new plans under `impl-plans/active/`. Keep the index in `impl-plans/README.md` current.

- State scope, exclusions, design link, dates and status. Identify deliverable paths, interfaces and observable acceptance criteria. Leave implementation details to the implementer.
- Use the smallest useful set of tasks. Give each a status, dependencies and completion checklist. Mark independent work only when files and side effects do not overlap.
- Keep plans within 400 lines, eight workstreams and ten tasks. Split larger work along deliverable boundaries and cross-link related plans.
- Record outcomes, evidence, decisions and blockers in a dated progress log. Preserve explicit acceptance gates. Archive completed plans under `impl-plans/completed/` and update references.
