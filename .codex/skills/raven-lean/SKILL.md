---
name: raven-lean
description: Prove Lean 4 functions, maintain scalar Odin bindings and test native calls.
---

Define the full mathematical contract first. Extract the Odin kernel into `proofs/extracted` and import the extraction
from the handwritten proof. See `proofs/EnvKeyProofs.lean` and the kernel in
`src/secrets/envkey`. Prove the contract without sorry, admits or new axioms.
Register extraction freshness, proof and mutant checks in the area's file
under `tests/checks`. Run `mise run prove` and exercise zero, boundary and
maximum inputs in the native tests.
