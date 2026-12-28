# Administration fixtures

The migration scenario uses the synthetic Go metadata in
`tests/vectors/session/go_meta.json` with its machine ID removed. Its empty
configuration was sealed with Go 1.27.3 AES-GCM using the fixture's 32-byte
`0x58` data key, a nonce of twelve `0x36` bytes and `kinko.config.v1` as AAD.
The scenario embeds both files so the differential runner can install exactly
the same state for each writer order.

The explosion token for the cleaned Unix path `/tmp/kinko-kat` is
`D66EBAFCE936`, recorded from the Go reference.
