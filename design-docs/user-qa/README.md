# User Q&A

This directory contains items requiring user confirmation or decision.

## Purpose

Store questions, pending decisions, and items awaiting user approval.

## File Naming Convention

| Prefix | Use Case |
|--------|----------|
| `qa-` | Questions/confirmation items |
| `pending-` | Pending decisions |

## Current Items

- [qa-bws-sync.md](./qa-bws-sync.md) - BWS sync design decisions taken by default (scope hashing, deletion propagation, token precedence, force-pull)
- [qa-kinko-mvp-decisions.md](./qa-kinko-mvp-decisions.md) - Kinko MVP design decisions
- [qa-example.md](./qa-example.md) - Example: Database Selection (template example)
- [pending-example.md](./pending-example.md) - Example: CLI Output Format (template example)
- [pending-optimized-live-gate.md](./pending-optimized-live-gate.md) - May the live comparison with Go test the shipped optimized build?

## Resolved decisions

- [Windows support](./pending-windows-arm64.md) records the release target decision for the Odin migration.

## Adding New Items

1. Create a new file with appropriate prefix (`qa-` or `pending-`)
2. Include clear description of the question or decision needed
3. List available options if applicable
4. Update this README.md with a reference to the new item
