---
name: go-coding-standards
description: Use when writing, reviewing, or refactoring Go code. Provides error handling patterns, project layout, concurrency, and interface design guidelines.
allowed-tools: Read, Grep, Glob
---

# Go Coding Standards

Go conventions for this project. Apply when writing, reviewing, or refactoring Go code.

## File size

Split touched files of 1000+ lines by responsibility unless the user explicitly excludes that work. Keep public entry points stable.

## Quick Reference

### Must-Use Patterns

| Pattern | Use Case |
|---------|----------|
| Error wrapping | `fmt.Errorf("context: %w", err)` for error chains |
| Table-driven tests | Multiple test cases in structured format |
| Functional options | Configurable constructors with defaults |
| Interface segregation | Small, focused interfaces (1-3 methods) |
| Context propagation | Pass `context.Context` as first parameter |

### Must-Avoid Anti-Patterns

| Anti-Pattern | Alternative |
|--------------|-------------|
| Ignoring errors | Always handle: `if err != nil { return err }` |
| Panic for expected failures | Return `error` type |
| Package-level state | Dependency injection |
| Large interfaces | Small, composable interfaces |
| Deep package nesting | Flat, focused packages |
| `init()` functions | Explicit initialization |

## Detailed Guidelines

For comprehensive guidance, see:
- [Error Handling Patterns](./error-handling.md) - Error wrapping, sentinel errors, custom types
- [Project Layout Conventions](./project-layout.md) - Standard layout, layered architecture
- [Concurrency Patterns](./concurrency.md) - Goroutines, channels, sync primitives
- [Interface Design](./interfaces-design.md) - Composition, small interfaces, mocking
- [Security Guidelines](./security.md) - Credential protection, path sanitization, sensitive data handling
