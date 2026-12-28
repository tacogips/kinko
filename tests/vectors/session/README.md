# Session fixtures

The Go source at `main@0e4fdef` produced the session token, vault metadata, and account-name fixtures. The live token was created by Go's regular unlock path in a temporary vault with the in-memory secret store. These are synthetic test inputs. The fixture password is `session-vector-password`, the data key is 32 bytes of `0x58`, and the store's wrap key is 32 bytes of `0x7e` encoded as standard base64.

The permanent and bounded byte vectors use an Ed25519 seed containing bytes 0 through 31. The bounded vector includes JSON escaping for embedded quotes and for the characters `<&>`. The account table uses the corresponding public key and Go's Unix `filepath.Clean`.

The D-Bus tables contain hexadecimal request and reply frames encoded by godbus v5.1.0. The transport tests compare header fields and the exact argument bytes. The prompt fixtures deliver a signal on an unrelated path before the matching completion and return the method reply after both signals.

The benchmark baseline is the median of five samples of 10,000 consecutive Go `loadUnlockedDEK` calls on macOS arm64 after 100 warmup calls. The benchmark used Go 1.27.3, the temporary vault, and the in-memory store.

The Darwin command vectors run with an injected subprocess runner. The Linux and Windows stores have compiler coverage, and native store behavior on those platforms is unverified. The D-Bus protocol tests run against a scripted peer on the host.

`go-doctor.json` records seven Go `doctor` results for token files in a temporary vault without keychain access. The unreadable-file case replaces the temporary root with `{root}` and retains the rest of the diagnostic exactly.
