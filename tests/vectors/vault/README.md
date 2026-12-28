# Vault interoperability vectors

The reference is Go 1.27.3 and the kinko Go formats at revision `0e4fdef`.
The vectors use public, synthetic test input.

`go.tsv` contains one category and one compact Go JSON object per line. A
temporary module run with `mise exec go@1.27.3 -- go -C <generator-directory>
run .` generated the rows. It used `crypto/aes`, `crypto/cipher`,
`crypto/ed25519`, `encoding/json`, and `golang.org/x/crypto/argon2` v0.42.0.
The generator compiled the legacy struct shapes with package `main`.
The expected JSON diagnostics use the corresponding production package `kinko`.
The `config_error` rows come from Go 1.27.3's `json.Unmarshal` into a
`map[string]string`, using each row's `input` and recording `err.Error()`.

AES uses keys with bytes 0 through 31, truncated to the requested key
length, and a nonce with bytes 32 through 43. Argon2id uses the password
`fixture`, salt `fixed salt value`, and a 32-byte output. Ed25519 uses
seed bytes 0 through 31 and message `fixture`.

The oracle exchange suite also generates fresh Go vaults, checks metadata
re-encoding byte for byte, and runs backup, restore, and migration on the
exchanged files.
