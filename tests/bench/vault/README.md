# Vault benchmarks

`vault.json` registers the CLI startup and backup cases and the in-process
`bench_vault` program. The program emits one timing per operation. The
benchmark runner owns warm-up and repetition.

The Go in-process reference used Go 1.27.3 and the unmodified
`loadVault`, `saveVault` and `write0600Atomically` procedures from
`main:internal/kinko/vault.go` at `0e4fdef`. A temporary driver supplied
one profile and scope, decimal keys, and the same fixed values as
`bench_vault`. Each in-process run discarded one warm-up and used the
median of 20 measurements on macOS arm64. The Odin binary was compiled
with `-o:speed`, including the shared JSON and base64 checkpoint fixes.
The plaintext decode row uses the separately recorded checkpoint Go
median for the same 2,588,929-byte fixture.

| Operation | Go median | Odin median |
|---|---:|---:|
| Load 10 secrets | 0.083 ms | 0.083 ms |
| Load 1,000 secrets | 0.266 ms | 0.295 ms |
| Load 100,000 secrets | 19.903 ms | 15.676 ms |
| Decode plaintext with 100,000 secrets | 28.121 ms | 13.324 ms |
| Save 10 secrets | 10.272 ms | 7.983 ms |
| Save 1,000 secrets | 11.612 ms | 8.453 ms |
| Save 100,000 secrets | 41.645 ms | 51.853 ms |
| Replace 1 KiB | 8.810 ms | 8.504 ms |
| Replace 10 MiB | 19.171 ms | 11.761 ms |

Peak resident memory was 55,836,672 bytes for the Go driver and
42,549,248 bytes for the Odin program. The CLI startup and backup timings
require the integrated executable and benchmark runner.

## Checkpoint measurements

For operation-specific peak RSS, run each operation in a fresh process.
The Odin checkpoint rerun used the system temporary filesystem for vault
files and timed seven samples after one warm-up. It used recorded Go
checkpoint timings for comparison. Peak RSS is the largest measured
sample and includes the whole process.

| Operation | Go median | Odin median | Go peak RSS | Odin peak RSS |
|---|---:|---:|---:|---:|
| Decode 100,000 plaintext entries | 28.121 ms | 11.777 ms | 17.70 MiB | 24.70 MiB |
| Load 100,000 encrypted entries | 35.631 ms | 17.543 ms | 19.77 MiB | 36.55 MiB |
| Save 100,000 entries | 58.525 ms | 43.953 ms | 39.02 MiB | 35.44 MiB |
| Load 10 encrypted entries | 0.141 ms | 0.082 ms | 6.03 MiB | 6.00 MiB |
| Save 10 entries | 8.120 ms | 7.807 ms | 6.06 MiB | 6.06 MiB |
