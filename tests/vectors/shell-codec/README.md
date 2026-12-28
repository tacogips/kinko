# Shell codec reference cases

The TSV values came from Go 1.27.3 using the unchanged codec and scanner
functions of `internal/kinko/runtime_io_commands.go` at main revision
`0e4fdef808ce58b7e00465ebe05493baca3dd712`. A disposable driver called
`parseImportScopes`, `renderShellAssignment`, `escapeShellComment` and
`normalizeShell`. It used hand-written boundary cases and 320 seeded cases
per shell (Go `math/rand.NewSource(378039)`). The driver ran without a vault.

The six scanner columns are shell, allow-shared, document, error, shared map
and repository map. The document and error are base64. Each map is a
comma-separated list of byte-sorted `KEY:base64(VALUE)` pairs. A dash as an entire field
represents an empty string or map. Base64 preserves invalid UTF-8 and
embedded NUL bytes.

The five codec columns are operation, shell or scope, and three base64 fields.
For assignments these fields are key, value and output. For scopes they are
profile, path and output. For normalization they are input, error and
canonical name.

The Odin tests compare all rows. The live Go CLI check uses distinct failing
inputs in an isolated temporary directory with preflight disabled. The
successful Go reference rows come from the pure functions.
