# Archive oracle vectors

`go-backup.b64` contains a locked-vault backup from the immutable Go oracle at `main@0e4fdef`. Its data and password were created for the test. The hosted test restores it, writes a new Odin backup, and compares the ZIP headers and decrypted entries with the Go backup. The manifest timestamp is normalized by the same comparison used in the live interchange.

`go-corpus.json` fixes the three-entry synthetic archive used to generate all truncated and changed inputs. `distinct` is the count after deduplication. `sha256` hashes the Go exit codes and diagnostics in mutation order, using the same little-endian frames as the Odin peer. The test reads 60,000 frames and checks repeated outcomes as well as the digest.
