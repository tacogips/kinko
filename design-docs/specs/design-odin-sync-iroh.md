# Peer Sync over iroh in Odin

One encrypted transfer per command from one kinko vault to one allowed device.

## Overview

The second production sync provider, `iroh`, sends selected secrets directly to another device. Each send is one command, goes to one device that the sender has allowed, and can be received once. There is no server process, mailbox, sync history or deletion. The [user decision of 2026-12-27](../../.riela/workflows/kinko-odin-migration/CONSTRAINTS.md#user-decision-2026-12-27-selectable-sync-providers) sets this scope.

This document covers matrix rows C65 to C71, F36, F37, X20 and X24 and audit findings A1 and A9. Go has no peer transfer, so the transfer extends Go. [Vault snapshot memory](#vault-snapshot-memory-x24) (X24, A9) changes shared code with a Go counterpart, whose behaviour stays the same. Shared names follow the [migration contract](design-odin-migration.md). The engine side of a transfer belongs to [sync-run](design-odin-sync-run.md), registration and helper delivery to [cli-delivery](design-odin-cli-delivery.md). What this area needs from both is in [Shared interfaces](#shared-interfaces).

### Terms

| Term | Meaning |
|---|---|
| device key | Ed25519 private key of this vault, 32 bytes |
| peer ID | The public key of a device key, 64 lower-case hex digits. iroh calls it endpoint ID |
| send | One run of `sync push --provider=iroh` |
| send ID | 32 random bytes that name one send |
| ticket | Text that tells the receiver whom to reach, where, and for which send. Not a secret |
| helper | `kinko-iroh`, a Rust program that kinko starts for one transfer |
| release | The decision to give the content to the helper. From then on the send is used up |

### Promises

1. Content goes only to a connection whose TLS identity is the peer ID allowed under `NAME`, and which presents the send ID of this send.
2. At most one connection gets content. After the release the send is used up, whatever happens next.
3. A refused device learns only that it was refused. It gets no name, count or reason, and the send stays usable.
4. A `peer revoke` that has returned before the first content leaves kinko prevents the send.
5. What is sent is what the preview showed.
6. The sender reports one of three results: nothing was sent, delivered, or unclear.
7. The receiver's vault changes only through its own plan, conflict policy and save.

## Packages

| Directory | Package | Imports | Content |
|---|---|---|---|
| `src/iroh/kernel` | `iroh_kernel` | none | Pure decisions of the sender and a bounds check. Proved in Lean, used by the model |
| `src/iroh/peers` | `iroh_peers` | `secret`, `fault`, `gostd` | Peer IDs, names, the stored state and its codec |
| `src/iroh` | `iroh` | `iroh/kernel`, `iroh/peers`, `provider`, `process`, `sync/model`, `app`, `secret`, `fault`, `gostd` | Descriptor, ticket, frames, payload, send controller, receiver, record format |
| `src/peer` | `peer` | `iroh/peers`, `session`, `vault`, `storage`, `app`, `secret`, `fault`, `gostd` | Handlers of `kinko peer` |
| `helper/kinko-iroh` | Rust crate | iroh, tokio, zeroize | Transport only. The only directory with Rust |

Two files are added to other packages: `src/process/helper_path.odin` finds the [helper](#finding-the-helper), and `src/vault/sealed.odin` seals one [config value](#sealed-config-value). The work packages `child-conversation` and `sealed-value` write them with their tests.

| Work package | Delivers |
|---|---|
| `iroh-helper` | The crate and its [tests](#helper-1), the build scripts |
| `iroh-formats` | `src/iroh/kernel`, `src/iroh/peers`, `src/peer`, and `relay`, `ticket`, `payload`, `frame` and `format` of `src/iroh`; the model and the theorems |
| `iroh-transfer` | `link`, `send`, `receive` and `open` of `src/iroh`, the scripted `Link`, the [replay](#replay) with its mutants |
| `peer-cli` | Registration in `src/cli`, [two vaults](#two-vaults), the comparison [with Go](#with-go), the measurements |

`src/iroh` does not import `src/cli`, which imports `src/iroh`.

`src/cli/providers.odin` gets the grant for `src/iroh`, `src/cli` the row for `src/peer`. `src/sync` and `src/sync/run` import none of these. `tests/repository_policy.py` adds `iroh` to the vendor terms that are refused below `src/sync`.

| File in `src/iroh` | Content |
|---|---|
| `open.odin` | `DESCRIPTOR`, `check_leaf`, `configured`, `open`, `open_with`, `close`, `check` |
| `relay.odin` | The relay setting, `check_relay_url` and `usable_address` |
| `ticket.odin`, `payload.odin`, `frame.odin` | The three byte formats below |
| `link.odin` | `Link` over `process.Piped`, and the production `Starter` |
| `send.odin`, `receive.odin` | The two controllers |
| `format.odin` | `FORMAT`, a `model.Format` without state |

## Commands

### slap types

`src/cli/peer_commands.odin` gets one group and four leaves, all with `parse_leaf`:

```odin
Peer        :: struct { _: slap.Cmd `cmd:"peer" usage:"Manage devices that may receive secrets from this vault"` }
Peer_Allow  :: struct {
	_: slap.Cmd `cmd:"allow" usage:"Allow a device to receive sends"`,
	name: string `args:"pos=0"`, id: string `args:"pos=1"`,
}
Peer_Id     :: struct { _: slap.Cmd `cmd:"id" usage:"Print the public id of this device"` }
Peer_List   :: struct { _: slap.Cmd `cmd:"list" usage:"List allowed devices"` }
Peer_Revoke :: struct { _: slap.Cmd `cmd:"revoke" usage:"Stop allowing a device"`, name: string `args:"pos=0"` }
```

| Node | Operands | Arity |
|---|---|---|
| `peer` | group | None |
| `peer allow` | ` NAME ID` | Exact 2 |
| `peer id`, `peer list` | none | None |
| `peer revoke` | ` NAME` | Exact 1 |

The group sorts between `path` and `profile` (`password`, `path`, `peer`, `profile`). Unknown subcommands, help, completion and global options need no new code. All four run the full preflight.

New fields of the existing leaves:

| Struct | Field | Usage |
|---|---|---|
| `Sync_Push` | `to: string` | `allowed device that receives the send (iroh)` |
| `Sync_Push` | `timeout: time.Duration`, `args:"indistinct" default:"600000000000"` | `how long to wait for the device (iroh)` |
| `Sync_Pull` | `from: string` | `ticket printed by the sending device (iroh)` |
| `Sync_Pull` | `timeout: time.Duration`, `args:"indistinct" default:"60000000000"` | `how long to try to reach the sender (iroh)` |

`fmt` prints a `time.Duration` as Go does (`10m0s`, confirmed), so `provider_options` passes it on unchanged and `check_leaf` reads it with `gostd.parse_duration`.

### `kinko peer`

The commands use the unlocked session, like `config set`. Reading needs no lock. Writing takes the mutation lock, loads the config again under it, and replaces the config file once.

| Command | Effect | stdout |
|---|---|---|
| `peer id` | Creates the device key if there is none, under the lock and after a second look. Otherwise only reads | `<64 hex>` and newline |
| `peer allow NAME ID` | Adds the device. Creates the device key too if there is none | `Allowed peer "laptop".` |
| `peer allow` with the same name and ID again | No write | `Peer "laptop" is already allowed.` |
| `peer list` | Reads. Sorted by the bytes of the name | `NAME ID` per line, nothing if empty |
| `peer revoke NAME` | Removes the device | `Revoked peer "laptop".` |

| Situation | Code | Text |
|---|---:|---|
| Vault locked, session errors | as `config set` | as `config set` |
| Lock taken | 12 | `Vault mutation in progress.` |
| Bad name | 11 | `Peer name must be 1 to 64 letters, digits, ".", "_" or "-" and start with a letter or digit.` |
| Bad ID | 11 | `Peer id must be the 64 hex digits printed by 'kinko peer id'.` |
| Own ID | 11 | `That is the id of this device.` |
| Name has another ID | 11 | `Peer "laptop" already has another id. Revoke it first.` |
| ID has another name | 11 | `This id is already allowed as "desk".` |
| 256 peers exist | 11 | `Too many allowed peers.` |
| `revoke` of an unknown name | 11 | `No allowed peer named "laptop".` |
| State cannot be opened or read | 14 | `Encrypted peer settings are invalid.` |

- Names are ASCII and compared exactly. The rule excludes a leading `-`, spaces, quotes and control characters, so a name is safe in messages. Every command checks it with `check_name` first, `peer revoke` and `sync push` included, so no message contains an unchecked name.
- An ID may have upper-case digits. It is stored in lower case. It must decode to a curve point that is not of small order. In `core:crypto/ed25519`, `public_key_set_bytes` alone accepts small-order points and only sets `_is_valid` to false (confirmed with six of them), so check both.
- If the config was replaced but the directory sync failed, the command returns that error, as `config set` does. For `revoke` the text gets the prefix `The device may still be allowed: `.

### Checks of the arguments

`DESCRIPTOR.check_args` is nil. `check_leaf` checks in this order, and the first error counts:

| Step | `push` | `pull` |
|---|---|---|
| 1 | `--to` absent or empty: `sync push --provider=iroh requires --to NAME.` | `--from` absent or empty: `sync pull --provider=iroh requires --from TICKET.` |
| 2 | `iroh_peers.check_name` refuses `--to`: the text for a bad name, `iroh_peers.BAD_NAME` | `decode_ticket` refuses `--from`: one of the two texts for tickets |
| 3 | `--timeout` | `--timeout` |

`--to` is not trimmed. Whether the name is in the list is known only to `open`, so that error comes after the password.

| Reason | Effect of using `check_args` instead |
|---|---|
| `common_options` runs it for every row, whatever provider is chosen | `push --provider=bws --timeout=0s` would fail before `check_foreign_args` can say that the option does not apply |
| `prepare_sync` replaces its text | The user would read `Invalid sync options.` |

`choose` of sync-run calls `check_leaf` only for the chosen row, after `check_foreign_args`, and returns its error unchanged. With `--provider` on the command line this is before the password. Otherwise the choice needs the encrypted config, so the same checks run after it. Both are before `open`.

sync-run refuses the options that do not apply and lists them in [its table](design-odin-sync-run.md#options). `--progress` is allowed for `push` and `pull`. Arguments of `bws` with `iroh`, and `--to`, `--from` and `--timeout` with `bws`, are refused by `check_foreign_args`. `bootstrap`, `status`, `reset`, `reconcile` and `prune` fail through `Descriptor.leaves` with the existing leaf text. `doctor` is nil, so `doctor --provider=iroh` fails as for any provider without one.

### `sync push --provider=iroh --to NAME`

sync-run owns the [steps](design-odin-sync-run.md#push) and [everything on stdout](design-odin-sync-run.md#output). This area adds what stands here.

1. `check_leaf`, then password, lock and snapshot as in every push.
2. `open` reads the state, finds `NAME`, pins its peer ID, reads the relay setting and draws the send ID.
3. The selection is planned. `Exchange.check` refuses what cannot be sent, before the preview, so also for `--dry-run`.
4. The preview goes to stdout. `--dry-run` ends here with 0. No helper was started and no ticket made.
5. The mutation lock is released. The DEK and the digest of the plan stay in memory, the values do not.
6. `send` starts the helper, prints the ticket through `offer.invite` and then the wait on stderr.
7. The [send controller](#send-controller) answers connections until release, timeout or error.
8. The result is printed and the helper ends.

| stderr, same with `--json` | When |
|---|---|
| `Waiting up to 10m0s for "laptop". Press Ctrl-C to cancel.` | After the ticket |
| `Refused a connection that is not for this send.` | First refusal only |
| `Sending to "laptop". This send cannot be used again.` | Right before the release |

### `sync pull --provider=iroh --from TICKET`

sync-run owns the [steps](design-odin-sync-run.md#pull) here too.

1. `check_leaf`, then password, lock and snapshot.
2. `open` reads the state. **Without a device key it fails** with 11, also for `--dry-run`: `This device has no peer id yet. Run 'kinko peer id' first.` It never creates a key, because `pull --dry-run` writes nothing, and a new key could not be the one that the sender allowed. It fails before the lock is released, so no helper sees an empty key. The lock is released after `open`.
3. The helper connects. iroh proves that the other side has the peer ID of the ticket. kinko compares the reported ID with the ticket again.
4. stderr: `Receiving from "desk".`, or `Receiving from <peer ID>, which is not in your peer list.` The receiver need not allow the sender. The ticket names it. `open` looks up the name.
5. The whole payload is received and decoded. Only then does the helper confirm it.
6. sync-run takes the lock again, loads the vault again, plans, shows and saves.

- For step 6 a busy vault, a changed password, a `logical:` path without a map and a batch without a selected entry have [codes and texts of sync-run](design-odin-sync-run.md#pull).
- From the moment `receive` has returned a batch, every end without applying it says `The send is used up. Ask for a new ticket to pull again.` on stderr. That includes the errors above, conflicts and `--dry-run`. sync-run prints it.
- Without a baseline, a value that differs on both sides is always a conflict. The default ends with 15. `--on-conflict=remote` or `skip`, `--resolve` and `--force` work as usual. No plan contains a deletion.

### Results

| Situation | Code | Text |
|---|---:|---|
| `--to` missing | 11 | `sync push --provider=iroh requires --to NAME.` |
| `--from` missing | 11 | `sync pull --provider=iroh requires --from TICKET.` |
| Bad name in `--to` | 11 | As for [`kinko peer`](#kinko-peer): `Peer name must be 1 to 64 letters, ...` |
| Bad `--timeout` | 11 | `--timeout must be between 1s and 1h.` |
| Bad ticket | 11 | `The ticket is not valid.` |
| Ticket of a newer format | 11 | `The ticket needs a newer kinko.` |
| `pull` without a device key | 11 | `This device has no peer id yet. Run 'kinko peer id' first.` |
| Own ticket | 11 | `The ticket is from this device.` |
| Valid `NAME` that is not in the list | 11 | `No allowed peer named "laptop".` |
| Bad relay setting, see [relay URLs](#relay-urls) | 11 | `sync.iroh.relay must be default, none, loopback or an https URL.` |
| Ticket has only a relay, relay is off | 11 | `This ticket needs a relay, but sync.iroh.relay turns it off.` |
| State invalid | 14 | `Encrypted peer settings are invalid.` |
| Helper missing | 16 | `The helper program kinko-iroh was not found.` |
| Helper does not speak this protocol | 16 | `The helper program kinko-iroh does not match this kinko.` |
| Helper failed or stopped before the release | 16 | `The peer connection could not be prepared. Nothing was sent.` |
| Wait ended | 16 | `"laptop" did not connect in time. Nothing was sent.` |
| Revoked while waiting | 11 | `"laptop" is no longer allowed. Nothing was sent.` |
| Selection above a [limit](#payload), before the preview | 11 | `The selection is too large for one send.` |
| Any failure after the release | 16 | `The connection ended before "laptop" confirmed. It may have the secrets. Start a new send to try again.` |
| Pull: helper failed before it could connect | 16 | `The peer connection could not be prepared.` |
| Pull: no connection | 16 | `The sender could not be reached. Check that its command is still waiting.` |
| Pull: refused | 16 | `The sender refused this device or ticket.` |
| Pull: lost or incomplete | 16 | `The transfer was incomplete. Nothing was changed. Ask for a new ticket.` |
| Pull: malformed content | 16 | `The sender's data is not valid. Nothing was changed.` |

`open` checks in this order: state, then `NAME` or the device key, relay setting, own ticket, relay needed. The errors of `offer.commit` for a busy vault (12), a changed password (10), an unreadable vault (13 or 14), an error of [`approve`](#commit-and-revocation) (14) and changed secrets (11) come through [sync-run](design-odin-sync-run.md#push), and `send` returns them unchanged.

A wrong key at the address of the ticket gives the text for an unreachable sender. iroh reports it as a failed handshake, and its error text is not a stable interface.

**Ctrl-C.** kinko installs no signal handler. While it waits it holds no lock and has changed nothing, so the default action is safe. If the line `Sending to` was not printed, nothing was sent. After it, kinko holds the lock until the first content is written, and an interrupted command leaves a lock file of a dead process, which the next command takes over as usual. The helper ends by itself, see [Lifetime](#lifetime). This also covers SIGKILL and a crash.

### Selection of the provider

- `configured` is true if the config key `sync.iroh.v1` is not empty, which means that a `peer` command has written it. The relay setting alone does not count.
- `iroh` then takes part in the usual [choice](design-odin-cli-delivery.md#sync-providers). If BWS is configured too and nothing selects one, the command fails and lists both. A user of BWS alone who runs `peer id` must therefore use `--provider` or set `sync.provider` from then on. The user documentation says so next to `peer id`.
- Even as the only configured provider, `iroh` sends nothing without `--to`.

## Stored state (F36)

Everything is one entry of the encrypted config, so it is replaced atomically with fsync and mode 0600.

| Config key | Content | Written by |
|---|---|---|
| `sync.iroh.v1` | Sealed value, see below | `kinko peer` |
| `sync.iroh.relay` | `default` or empty, `none`, `loopback`, or an `https://` URL | `kinko config set` |

### Why sealed inside the encrypted config

`config show` prints every value, in Go, in Odin and in older versions. A plain device key there would be shown. The value is therefore encrypted a second time with the DEK, and `config show` prints only ciphertext. No output code has to know the key.

| Alternative | Problem |
|---|---|
| Member of `vault.v1.bin` | Go's `vaultData` has two fields and drops others when it saves |
| Shared secret | `export` and `exec` would hand it out, sync would copy it to another device |
| Plain config value hidden by the new `config show` | Go and older Odin versions still print it |
| File of its own | Go's backup omits it, and Go's `explosion` refuses unknown files |

### Bytes

The value is a [sealed config value](#sealed-config-value) for the key `sync.iroh.v1`. The plaintext has this form, without spaces:

```json
{"format":1,"secret_key":"<standard Base64 of 32 bytes>","peers":[{"name":"laptop","id":"<64 hex>"}]}
```

- `peers` is sorted by the bytes of `name`. Strings are written with `gostd.json_append_string`.
- The reader is strict: exactly these members, each once, format 1, canonical Base64, a key that is not 32 zero bytes, valid names and IDs, strictly rising names, no ID twice, at most 256 peers and 64 KiB. Anything else is code 14. An unknown member is refused, so that an older kinko never drops what a newer one stored.
- The peer ID of the device is computed from the key and not stored.
- An absent or empty value means: no key, no peers, `present = false`. It is recognized before anything is decrypted, because the empty text is no sealed value. `key` must not be used then; `public_id` and the encoder of the `serve` and `fetch` frames assert that it is not zero. So `kinko config set sync.iroh.v1 ""` discards the identity and the list. This is the way out of code 14, and the way to give a copied vault its own identity.

```odin
package iroh_peers
CONFIG_KEY :: "sync.iroh.v1"
BAD_NAME   :: "Peer name must be 1 to 64 letters, digits, \".\", \"_\" or \"-\" and start with a letter or digit."
Id    :: distinct [32]byte
Peer  :: struct { name: string, id: Id }
State :: struct { present: bool, key: [32]byte, peers: [dynamic]Peer, allocator: mem.Allocator }

parse_id   :: proc(s: string) -> (Id, bool)
id_text    :: proc(id: Id) -> [64]byte
check_name :: proc(s: string) -> bool
public_id  :: proc(key: ^[32]byte) -> Id
decode     :: proc(text: string, out: ^State, allocator: mem.Allocator) -> fault.Error // "" gives the empty state
encode     :: proc(s: ^State, out: ^secret.Secret) -> fault.Error
find       :: proc(s: ^State, name: string) -> (Peer, bool)
allow      :: proc(s: ^State, name: string, id: Id) -> (changed: bool, err: fault.Error)
revoke     :: proc(s: ^State, name: string) -> fault.Error
destroy    :: proc(s: ^State) // wipes key
```

`State` owns its names. `key` is wiped by `destroy`. The JSON text lives in a `secret.Secret`, the parse tree in a `secret.Arena` on `Host.backing`. New keys come from `env.sys.random`.

### Sealed config value

`src/vault/sealed.odin`. The text is the JSON blob of `vault.seal_blob`, with the additional data `kinko.config_value.v1:` and the config key. The key name in it stops a value from being moved to another key.

```odin
package vault
seal_value :: proc(sys: ^storage.System, dek: ^Dek, key: string, plain: []byte, allocator: mem.Allocator) -> (string, fault.Error)
open_value :: proc(dek: ^Dek, key, sealed: string, out: ^secret.Secret) -> fault.Error // out is initialized and empty

@(private) // crypto.odin: the body of today's open_blob
open_bound :: proc(key: []byte, blob, aad: string, need_aad: bool, allocator: mem.Allocator) -> ([]byte, fault.Error)
```

`open_blob` accepts a blob without `aad_b64`, because old Go vaults have such blobs (T75:79). Confirmed: a blob sealed with the same key and empty additional data opens, whatever `aad` the caller names. The new format has no old values, so it must not inherit this.

- `open_blob` becomes `open_bound(key, blob, aad, false, allocator)`. Its behaviour and texts do not change.
- With `need_aad`, a blob whose decoded `aad_b64` is empty or differs from `aad` is `Decrypt_Failed`, before the decryption. The comparison is `crypto.compare_constant_time`.
- `open_value` calls it with `need_aad = true` and `out.allocator`, copies the plaintext into `out`, and wipes and frees the buffer on every path. If the copy fails, `out` is destroyed.
- Nonce, ciphertext and additional data are not secret. They are freed without wiping, as in `open_blob` today.
- `seal_value` does not keep `plain`. `iroh_peers.encode` gives it a `secret.Secret` that `kinko peer` destroys.
- Every error except lack of memory becomes 14 `Encrypted peer settings are invalid.` in `src/iroh` and `src/peer`.

### Other commands

| Event | Effect |
|---|---|
| Config or BWS state written by Go or Odin | Both treat config as a map of strings, so the value is kept byte for byte |
| `password change` | The DEK does not change. The value stays readable |
| `backup`, `restore` | The config file is included, so key and list come back. This also brings back a peer that was revoked after the backup |
| Restored on a second machine | Both machines have the same peer ID and could receive each other's sends. Discard the identity on one of them |
| `explosion`, new `init` | Key and list are gone |

The user documentation names the two restore effects.

## Ticket (F37)

```text
kinko1<Base32, lower case, no padding>
```

| Bytes | Field |
|---:|---|
| 1 | Format, 1 |
| 32 | Peer ID of the sender |
| 32 | Send ID |
| 1 + n | [Relay URL](#relay-urls), n from 0 to 255 |
| 1 | Number of addresses, 0 to 8 |
| each | 4 or 6, then 4 or 16 bytes in network order, then the port as u16 |
| 4 | First 4 bytes of SHA-256 of `kinko.iroh.ticket.v1`, a zero byte and all bytes before this field |

All integers in this document are little-endian. The largest ticket has 478 bytes and 771 characters.

- Decoding uses `core:encoding/base32` with a lower-case table and `{.Strict, .No_Padding}`. Confirmed: every length from 1 to 478 survives a round trip, and upper case, padding, impossible lengths and unused bits that are not zero are refused.
- `decode_ticket` works in this order. Every failure is `Invalid`, except in step 5:
  1. Trim surrounding white space. Refuse more than 1,024 bytes.
  2. Remove `kinko1`, decode the Base32 text.
  3. Refuse fewer than 5 bytes.
  4. Compare the checksum in the last 4 bytes.
  5. Look at the format: 0 is `Invalid`, above 1 is `Newer`.
  6. Read the fields. A ticket needs a relay or an address. Refuse a relay that `check_relay_url` refuses, an address that is not [usable](#addresses), the same address twice, missing or trailing bytes, and a peer ID that `parse_id` would refuse.
- The checksum comes before the format, so a typing error in the first characters is never reported as a newer format. Every later format must therefore keep the prefix, the encoding, the limit of 1,024 bytes, the format in the first byte and this checksum with the same text at the end. The checksum is no protection.
- **A ticket is not a secret.** It holds no private material, and without the device key of the allowed receiver it gives nothing. It may appear in argv. It does show the peer ID and network addresses of the sender, and the documentation says so.

### Relay URLs

`check_relay_url` checks the setting, the relay in a ticket and the relay in a `ready` frame. A bad setting or ticket therefore fails with 11 before the helper starts.

```text
https://HOST[:PORT][PATH]
```

| Part | Rule |
|---|---|
| Whole | At most 255 bytes. A setting has at most 254, because iroh adds a final `/` |
| Letters, digits | ASCII only: `a` to `z`, `A` to `Z`, `0` to `9`. The rule works on bytes, and a byte above 0x7F is refused everywhere |
| `HOST` | A name: labels of letters, digits and `-`, 1 to 63 bytes, no `-` at either end, 253 bytes in all, one final dot allowed, last label starts with a letter, no label starts with `xn--` **in any case**, so `XN--` and `Xn--` are refused too. Or four decimal numbers from 0 to 255 without leading zeros |
| `PORT` | 1 to 65535 without leading zeros |
| `PATH` | `/`, then letters, digits, `-`, `.`, `_`, `~` and `/` |

This excludes user names, queries, fragments, percent signs, white space and control characters. IPv6 literals and names in Punycode are refused too, to keep the rule small. The user documentation says so. White space around the setting is trimmed, as for `sync.provider`.

iroh writes the host in lower case, drops `:443` and adds the final `/`. So the relay in `ready` can differ from the setting. kinko checks it with the rule and does not compare it with the setting.

Confirmed with `RelayUrl` of iroh 1.7.0, for this rule on settings and the limit of 255 bytes on iroh's normal form:

| Text | Rule | iroh |
|---|---|---|
| `https://use1-1.relay.n0.iroh.link./`, a public relay | accepts | unchanged |
| `https://Relay.Example/Path` | accepts | `https://relay.example/Path/`, which the rule accepts |
| `https://XN--a.com` | refuses | does not parse it |
| `https://XN--bcher-kva.example`, or the same name with a non-ASCII letter | refuses | `https://xn--bcher-kva.example/`, which the rule refuses |
| 20 million texts of near-valid parts, with upper case, `XN--` and non-ASCII letters | accepts 1,204,488 | parses all of them, and the rule accepts every normal form |

With a comparison of `xn--` that respects case, the rule would have accepted 122,349 more of these texts.

### Addresses

`usable_address` refuses port 0, the unspecified address, multicast, the IPv4 broadcast address, IPv6 link-local addresses, which need a zone, and IPv4 addresses mapped into IPv6. With `loopback` it accepts only loopback addresses, otherwise it refuses them. `check_leaf` does not know the relay setting, so it accepts an address that is usable in one of the two modes. `open` applies the setting and gives `The ticket is not valid.` for an address of the other mode.

A machine with containers, VPNs or several IPv6 addresses has more than eight. The helper chooses for `ready`:

1. Take the IP addresses of `endpoint.addr()`, turn mapped addresses into IPv4, drop unusable ones and repetitions.
2. Sort them into four groups: public IPv4, other IPv4 (`is_private` or `is_link_local`), public IPv6, other IPv6 (`is_unique_local`). Within a group sort by address bytes, then port.
3. Take one from each group in turn, until there are eight or none is left.

So neither many container networks nor many temporary IPv6 addresses can push out the only address in the local network or the only public one. If neither a relay nor an address is left, the helper sends `failed` 1. kinko checks `ready` with the same rules, and an address or relay that breaks them means that the helper does not match.

```odin
package iroh
Relay_Mode :: enum u8 { None, Default, Url, Loopback }                 // values of the serve frame
Relay      :: struct { mode: Relay_Mode, url: string }
Address    :: struct { ip: [16]byte, v6: bool, port: u16 }             // IPv4 in the first 4 bytes
Ticket     :: struct { sender: iroh_peers.Id, send_id: [32]byte, relay: string, addresses: [8]Address, count: int }
Ticket_End :: enum u8 { None, Invalid, Newer, Out_Of_Memory }

parse_relay     :: proc(text: string) -> (Relay, bool)                 // borrows text
check_relay_url :: proc(s: string) -> bool
usable_address  :: proc(x: ^Address, loopback: bool) -> bool
encode_ticket   :: proc(t: ^Ticket, allocator: mem.Allocator) -> (string, fault.Error)
decode_ticket   :: proc(text: string, allocator: mem.Allocator) -> (Ticket, Ticket_End) // relay is owned by allocator
```

## Helper

### Role

The helper only moves bytes. It does not know names, peers or rules, and it decides nothing: it reports an authenticated peer ID, and kinko answers. It writes no file and no log.

| Setting | Value | Reason |
|---|---|---|
| Crate | `iroh = "=1.7.0"`, `default-features = false`, `features = ["tls-ring"]` | Without metrics and port mapping |
| Others | `tokio` with only the features needed, `zeroize` | |
| Lock | `Cargo.lock` is committed, all builds use `--locked` | |
| Toolchain | `rust-toolchain.toml` with 1.99.1. iroh 1.7.0 needs 1.91 | |
| Profile | `panic = "abort"`, `lto = true`, `codegen-units = 1`, `opt-level = "s"` | 5.5 MB on Darwin arm64 |
| Source | `#![forbid(unsafe_code)]`, no tracing subscriber | |

A panic hook prints nothing. kinko discards whatever the helper writes to stderr and never shows it. The helper starts no other process.

### Endpoint

`Endpoint::builder(presets::Minimal)`, which has no address lookup service. The preset `N0` is never used, because it publishes the peer ID and addresses to a public DNS service.

| `sync.iroh.relay` | Relay | Sockets |
|---|---|---|
| `default` | iroh's public relays | all interfaces |
| `https://` URL | only this one | all interfaces |
| `none` | none | all interfaces |
| `loopback` | none | `127.0.0.1` only, after `clear_ip_transports`. For tests on one machine |

The receiver uses its own setting and also contacts the relay of the ticket, unless its setting is `none` or `loopback`.

- ALPN `kinko/sync/1`, no TLS session tickets (`max_tls_tickets(0)`), so that every connection proves its key again and no early data exists.
- One bidirectional stream, no unidirectional ones, idle timeout 10 s, keep-alive 3 s.
- The sender waits at most 10 s for the relay. After that it goes on with direct addresses. Without any address or relay it fails.
- **At most 8 incoming connections at a time, counted together**: in the handshake, in the greeting, queued for a report, and reported. A connection takes a place before the handshake starts. It frees the place when either side has closed it, when it is lost after the idle timeout, or when the handshake or greeting fails or takes more than 5 s. So the queue has at most 8 entries too.
- A connection above this is refused with `Incoming::refuse`, before any handshake. It gets no close code 1, because there is no connection yet. The helper of a receiver sees this as a failed connection attempt and sends `failed` 2, not 3. Its user can run the command again, and the send stays usable. Confirmed: the ninth attempt ended after 2 ms with a refusal by the server, and after one of the eight was closed the next one succeeded.

### On the network

| Step | From | Bytes |
|---|---|---|
| 1 | Receiver | Opens the stream, sends the 32 bytes of the send ID |
| 2 | Sender | Refused: closes the connection with code 1 and an empty reason, always the same |
| 3 | Sender | Released: the [payload](#payload), then the end of the stream |
| 4 | Receiver | One byte 1 after its kinko has accepted the payload |
| 5 | Sender | Closes with code 0. The receiver waits for this up to 3 s |

### Frames between kinko and the helper

A frame is a type byte, the length of the body as u32, and the body. A body has at most 65,536 bytes. An unknown type, wrong length or wrong order ends the transfer.

| Type | From | Name | Body |
|---:|---|---|---|
| 0x01 | helper | `hello` | u16 protocol, 1 |
| 0x02 | helper | `ready` | Relay URL and addresses, as in the ticket |
| 0x03 | helper | `peer` | u32 connection, 32 bytes peer ID, 32 bytes send ID |
| 0x04 | helper | `connected` | 32 bytes peer ID of the sender |
| 0x05 | helper | `content` | 1 to 65,536 bytes |
| 0x06 | helper | `end` | empty |
| 0x07 | helper | `done` | empty. Sender: the receiver confirmed. Receiver: finished after `accept` |
| 0x0F | helper | `failed` | u8: 1 setup, 2 unreachable, 3 refused (only after close code 1), 4 lost, 5 protocol |
| 0x41 | kinko | `serve` | 32 bytes device key, u8 relay mode, u8 and URL, u32 `--timeout` in milliseconds, rounded up. The helper uses it only for its [own end](#lifetime) |
| 0x42 | kinko | `fetch` | Like `serve`, then peer ID, send ID, relay and addresses of the ticket |
| 0x43 | kinko | `refuse` | u32 connection |
| 0x44 | kinko | `release` | u32 connection |
| 0x45 | kinko | `content` | 1 to 65,536 bytes |
| 0x46 | kinko | `end` | empty |
| 0x47 | kinko | `accept` | empty. Receiver: the payload is complete and valid |

```text
sender:   hello, [serve], ready, { peer, [refuse] }, peer, [release], [content]..., [end], done
receiver: hello, [fetch], connected, content..., end, [accept], done
```

Frames of kinko are in brackets. `failed` can take the place of any frame of the helper and is its last one. Relay modes are 0 `none`, 1 `default`, 2 URL, 3 `loopback`. `hello` comes first, so kinko checks the protocol before it hands over the device key. `failed` carries no text, because iroh's texts contain addresses and IDs.

### One question at a time

After `peer(c)` the helper sends nothing until it has the answer for `c`, whatever happens to that connection. Every `peer` gets exactly one answer. So no two frames about connections can cross on the pipes, and kinko can write its answer without reading again.

| State of the connection | Rule for the helper |
|---|---|
| Greeted, waiting to be reported | Queued, within the [limit of 8](#endpoint). If it closes, drop it from the queue without a frame |
| Reported, then closed, answer `refuse(c)` | Not an error. Report the next one |
| Reported, then closed, answer `release(c)` | Close all others and send `failed` 4 |
| Reported and open, `refuse(c)` | Close it with code 1. Report the next one |
| Reported and open, `release(c)` | Close all others with code 1, accept no more, send the content |
| Answer for another number than `c`, or without an open question | `failed` 5 |

There is no frame that tells kinko that a connection has gone. An earlier draft had one, and a stranger who closed at the right moment could have ended the send with it. Now a stranger who connects and leaves costs one refusal. If the allowed device leaves in the moment between `peer` and `release`, the send is used up and its result is unclear, although nothing arrived. This errs on the safe side and needs the device key and the ticket.

A thread of the helper reads frames into a queue of 16. While it is full, reading pauses, so memory stays bounded when the network is slower than the pipe.

### After `accept`

The payload is whole, authentic and decoded when kinko sends `accept`. The sender may report "delivered" from the moment the confirmation byte arrives. So the receiver never throws the batch away from here on.

| Side | Rule |
|---|---|
| Helper | Writes the byte, ends its side of the stream and waits up to 3 s for close code 0. Then it sends `done` **in every case**: close code 0, any other close, a reset, a lost connection or the end of the 3 s. If the byte cannot be written, also `done`. Never `failed` |
| `run_receive` | Waits up to 10 s for `done`. It returns the batch without a fault whatever comes: `done`, another frame, `Closed` or `Timeout`, also if writing `accept` failed |

If the byte was lost, the sender reports an unclear result, which is true. Its user sends again, and the receiver adopts equal values.

### Lifetime

- kinko starts it with `argv` of only its path and an **empty environment**. iroh and its libraries read proxy, key log and test variables. Confirmed: the helper works without any variable.
- The thread that reads stdin notices its end. Then the helper closes every connection with code 1 and the endpoint, at most 500 ms, and exits. If the queue is full at that moment, it notices when there is room again, at the latest when the connection has failed after the idle timeout. So it ends with kinko, however that ends. The other side sees a refusal if it has no content yet, otherwise an incomplete transfer.
- It exits after `done` or `failed`.
- **kinko alone enforces `--timeout`**, for `serve` and for `fetch`. The helper never stops waiting, accepting or connecting because of the milliseconds in these frames, and it has no frame that says "timed out". When kinko's wait ends, kinko ends the helper, see the last point of this list. A timer in the helper would start before the ticket exists, so it would end too early. It would also give a wrong text, and could cut a connection while `commit` runs.
- The helper uses the number once: it exits without a frame at the time of reading `serve` or `fetch`, plus this number, plus 30 minutes, in case kinko hangs. All [deadlines](#deadlines) of kinko together end earlier.
- kinko ends every transfer with `stop`, which is `process.stop_piped` with a grace time of 5 s: it closes stdin, waits, kills if needed and reaps. The exit status is ignored. The outcome is already decided then.
- If a deadline passes in a read or write, the adapter calls `stop_piped(p, 0)`, which kills the helper at once, and returns `Timeout`. The later `stop` does nothing. The other side then notices the loss after the idle timeout of 10 s.

### Finding the helper

```odin
package process // helper_path.odin, darwin and linux
helper_path :: proc(name: string, allocator: mem.Allocator) -> (string, fault.Error)
```

It takes `os.get_executable_path`, which gives the real file also when kinko was started through a link, and tries `DIR/name`, then `DIR/../libexec/name`, each with `find_program`. The first executable file wins. Otherwise the error has kind `Not_Found`.

- **No override.** `PATH`, the working directory, the config and environment variables are not used, in no build. The helper gets the device key, so a variable that names it would let any caller of kinko take the key out of the vault. Both places belong to the installation of kinko. Whoever can write there can normally replace kinko itself, so this adds no new trust.
- **Tests** use the same lookup. `tests/iroh_loopback.py` copies the built kinko into a new directory below `oracle.output_root()` and puts the real helper, a fake one or none beside it. `oracle.Root.run` refuses programs elsewhere, and `TMPDIR` is elsewhere. It must be a copy: a symbolic link leads back to the original directory. Confirmed on Darwin with a copy, a link, a link found through `PATH` and a hard link. Unit tests and replay do not start a process and pass their own `Starter`.
- **Homebrew** installs the helper into `libexec`, so that it is no command of the user. The link in `bin` is resolved first.

### Deadlines

| Phase | Limit | Then |
|---|---:|---|
| `hello` | 5 s | Helper does not match |
| `ready` | 20 s | Not prepared |
| Wait of the sender | `--timeout`, from the ticket on | Nothing was sent |
| Receiver until `connected` | `--timeout` | Unreachable |
| Receiver until the first `content` | 30 s | Incomplete |
| Each frame during a transfer, both ways | 30 s | Unclear or incomplete |
| Sender from `end` to `done` | 60 s | Unclear |
| Release to `done`, or `connected` to `accept`, in total | 25 minutes | Unclear or incomplete |
| Receiver from `accept` to `done` | 10 s | The batch counts all the same |

kinko enforces all of these. The helper has only the limits named in [Endpoint](#endpoint), [After `accept`](#after-accept) and [Lifetime](#lifetime): 10 s for the relay, 5 s for handshake and greeting, 10 s idle, 3 s for the close, 500 ms to shut down, and its own end.

## Payload

```odin
check_payload  :: proc(items: []provider.Mutation) -> (size: int, err: fault.Error)                // limits and texts; keeps nothing
encode_payload :: proc(items: []provider.Mutation, out: ^secret.Secret, a: mem.Allocator) -> fault.Error // a: only for the order
decode_payload :: proc(bytes: []byte, arena: mem.Allocator) -> ([]model.Record, bool) // records borrow bytes
```

| Bytes | Field |
|---:|---|
| 8 | `kinkopl1` |
| 4 | u32 size of the whole payload |
| 1 + n | Kind, `secret-entry/v1`, checked with `provider.payload_supported` |
| 4 | u32 number of entries, 1 to 65,536 |
| each | u8 scope (0 shared, 1 path), u16 length and profile, u16 length and path, u16 length and key, u32 length and value |

- `Exchange.check` is `check_payload`. It refuses more than 65,536 entries, a profile, path or key above 65,535 bytes and a total above 64 MiB with 11 `The selection is too large for one send.` sync-run calls it before the preview, so a dry run finds this too, and nothing can turn up as too large after the release.
- Limit: 64 MiB in total. The receiver checks the size as soon as it has 12 bytes, makes one buffer of that size, and refuses more or fewer bytes.
- `path` has its prefix `local:` or `logical:`. A shared entry has empty profile and path. Every entry passes `model.check_identity`, and all text is valid UTF-8.
- Entries rise strictly: first by the scope byte, so shared entries (0) come before path entries (1), then by the bytes of `profile`, `path` and `key`. This makes the bytes canonical and excludes duplicates. Items arrive in the order of entry IDs, so the encoder sorts an index list first.
- Machine ID and provider identity are not sent. The receiver puts entries into its own machine namespace.
- The reserved key `KINKO_BWS_ACCESS_TOKEN` is never selected, neither when sending nor when receiving, because the existing selector excludes it.
- All reads go through `iroh_kernel.fits`.

### Record format

`FORMAT` has `has_metadata = false` and nil for `infer_context`, `state_context`, `check_scopes`, `survey`, `intended`, `check_prune_pin`, `read_state`, `write_state` and `forget`. `open_state` returns `peer sync keeps no state`. A record has empty `id`, `name`, `metadata` and `revision`, and the attributes `scope`, `profile`, `path` and `key`, which borrow the payload.

- `observe` builds the identity from the attributes with provider, realm and machine of the context, checks it, and refuses two records of one entry. The pin has the hash of the value and otherwise only boundary and machine.
- `check_pin(pin, record)`: a `Pin` has no entry and a `Record` no provider, so build the identity from the attributes of the record with `pin.boundary.identity`, an empty realm and `pin.machine`, and check it with `model.check_identity`. Then `pin.id`, `pin.name`, `pin.revision` and `pin.metadata_sha256` must be empty, and `pin.value_sha256` must be the hash of `record.value`. Which entry a record belongs to is decided by `observe`.
- `check_context` demands an empty realm, no attributes and `model.check_boundary`. `in_boundary` is true if the identity built from the attributes is valid. `put_identity` and `put_pin` write the fields that `tests/fixture/sync_plan/peer_format.odin` writes.
- `Boundary.identity` is SHA-256 of `kinko.iroh.provider.v1`, a zero byte and the 64 digits of the other device's peer ID. `realm` and `attributes` are empty.

Paths: without path maps, a path scope arrives under the same absolute path. With `--map-path` or `sync.paths.v1` on both sides, it arrives below the receiver's root of the same anchor. A `logical:` entry without a map on the receiver fails before the preview with 11, see [sync-run](design-odin-sync-run.md#pull).

## Send controller

### Interfaces

The controller sees the helper only through `Link`, and the vault only through [`provider.Offer`](design-odin-sync-run.md#neutral-interface). `link.odin` implements `Link` with [`process.Piped`](design-odin-platform-cleanup.md#conversation-with-a-child):

| `Link` | `Piped` |
|---|---|
| `read`, `write`, `now` | `piped_read`, `piped_write`, `piped_now`. The deadline is the one of the [phase](#deadlines) |
| `None`, `Timeout` | The same. After `Timeout` the adapter calls `stop_piped(p, 0)` |
| `Closed` | `Closed` and `Io` |
| `stop` | `stop_piped(p, 5 * 1_000_000_000)` |

`run_send` and `run_receive` get both as arguments. Tests of one controller pass a scripted `Link` and a scripted `Offer`. Tests of `open` and the [replay](#replay) go through `open_with` and differ from production only in the `Starter` and the send ID.

```odin
package iroh
Link_End :: enum u8 { None, Closed, Timeout }
Link :: struct {
	data:  rawptr,
	read:  proc(data: rawptr, out: []byte, deadline: i64) -> Link_End, // fills out
	write: proc(data: rawptr, bytes: []byte, deadline: i64) -> Link_End,
	now:   proc(data: rawptr) -> i64, // monotonic nanoseconds
	stop:  proc(data: rawptr), // once, on every path
}
Starter :: struct { data: rawptr, start: proc(data: rawptr, allocator: mem.Allocator) -> (Link, fault.Error) }

Send_Job :: struct {
	key: ^[32]byte, peer: iroh_peers.Peer, send_id: [32]byte,
	relay: Relay, timeout: i64, stderr: ^app.Output,
}
Receive_Job :: struct {
	key: ^[32]byte, ticket: ^Ticket, sender_name: string, // "" if the sender is not in the list
	relay: Relay, timeout: i64, stderr: ^app.Output,
}
run_send    :: proc(link: ^Link, job: ^Send_Job, offer: ^provider.Offer, backing, allocator: mem.Allocator) -> provider.Fault
run_receive :: proc(link: ^Link, job: ^Receive_Job, backing, allocator: mem.Allocator) -> (provider.Batch, provider.Fault)

Session :: struct { // Provider.data
	leaf: provider.Leaf, key: [32]byte, peer: iroh_peers.Peer, send_id: [32]byte,
	ticket: Ticket, sender_name: string, relay: Relay, timeout: i64,
	stderr: app.Output, starter: Starter, backing: mem.Allocator,
}

// open.odin. DESCRIPTOR.open calls it with the starter of link.odin and fresh random bytes.
open_with :: proc(s: ^provider.Settings, starter: Starter, send_id: [32]byte, allocator: mem.Allocator) -> (provider.Provider, provider.Fault)
```

`open` draws `send_id` with `crypto.rand_bytes`. Tests and replay pass it to `open_with` or set it in the job, so ticket and comparison are known in advance. `open_with` is no override for users: no option, variable or config value reaches it, and `DESCRIPTOR` uses only `open`. `Exchange.send` and `Exchange.receive` start the `Link` and call `run_send` or `run_receive` with the fields of the session.

### Kernel

```odin
package iroh_kernel
Phase    :: enum u8 { Waiting, Spent, Over }
Look     :: enum u8 { Refuse, Ask }                    // Ask: check the vault under its lock
Vault    :: enum u8 { Same, Revoked, Changed, Failed } // what the check found
Decision :: enum u8 { Refuse, Release, Stop }
Ending   :: enum u8 { Nothing_Sent, Delivered, Unclear }

look_at     :: proc(phase: Phase, same_device, same_send: bool) -> Look
judge       :: proc(phase: Phase, look: Look, vault: Vault) -> Decision
phase_after :: proc(phase: Phase, d: Decision) -> Phase
ending_of   :: proc(phase: Phase, confirmed: bool) -> Ending
fits        :: proc(at, need, size: u64) -> bool // need <= size && at <= size - need
```

| Procedure | Rule |
|---|---|
| `look_at` | `Ask` only if waiting, same device and same send |
| `judge` | `Refuse` unless waiting and `Ask`. Then `Release` for `Same`, else `Stop` |
| `phase_after` | From `Waiting`: `Release` gives `Spent`, `Stop` gives `Over`, `Refuse` changes nothing. Other phases never change |
| `ending_of` | `Nothing_Sent` unless `Spent`. Then `Delivered` if confirmed, else `Unclear` |

The names avoid `decide` and `after`, which clash with Lean.

### Loop

```text
phase = Waiting; defer offer.done()
hello; write serve; ready; offer.invite(ticket)
for each frame until the deadline:
	peer(c, id, send):
		look = look_at(phase, id == job.peer.id, send == job.send_id)   // both compared in constant time
		vault = Failed
		if look == Ask: vault, err = offer.commit(approve, &items)
		d = judge(phase, look, vault); phase = phase_after(phase, d)
		Refuse:  write refuse(c); first time: tell the user
		Stop:    end with err, for Revoked with the own text
		Release: say "Sending to"; encode the payload; write release(c) and the first content
		         offer.done(); write the other content and end; the next frame must be done
	anything else: fail
result = ending_of(phase, done received)
```

- `phase` becomes `Spent` as soon as `commit` has answered `Same`, before `release` is written. Every later error therefore gives `Unclear`: a failed write, no memory for the payload, `failed`, another frame than `done`, or a timeout.
- One thread handles one connection at a time and answers each `peer` before it reads again. Two connections of the allowed device cannot both be released, and after a release no `peer` can come.
- If the deadline passes while `commit` runs, the answer still counts.
- `offer.done` gives the mutation lock back. It is called after the first content was written or that write failed, and by `defer` on every other path. The payload is a copy in a `secret.Secret`, so `items` is not used after `done`. Between `commit` and `done` stand one encoding and two writes with 30 s each at most.
- The fault has class `Rejected` before the release, also after a timeout, and `Bad_Response` after it. So `outcome_unknown` is right, and nothing is retried.
- Writing content from the payload buffer makes no further copy in kinko.

### Commit and revocation

[`offer.commit`](design-odin-sync-run.md#push) belongs to sync-run: it takes the mutation lock within about 5 s, checks that password and vault are still the same, loads vault and config again, asks `approve`, plans again and compares `Plan.digest` with the previewed one. This digest covers provider, selector, path maps, every identity and the hash of every value. sync-run knows nothing of the payload format. With `Same` it returns with the lock **held**.

`approve` is the part of this area. It reads `sync.iroh.v1` from the new config with `Private.read`, decodes it and answers `(allowed, err)`: whether `NAME` still has the pinned peer ID. An absent or empty state means `false`, which is reported as revoked. What keeps it from deciding is an error and never `false`: a state that cannot be opened or decoded gives 14 `Encrypted peer settings are invalid.`, and missing memory is reported as such. `commit` then answers `Failed`, and nothing is sent. `NAME` allowed again with another ID counts as revoked, with the same ID as allowed.

`peer revoke` writes under the same lock. If it has returned, it came either before `commit`, which then sees it, or after the first content had left kinko. There is no order in which a finished revoke is missed.

The mutation lock is not held while waiting. Otherwise no other command could change the vault, `peer revoke` included.

## Memory

| Data | Owner and end |
|---|---|
| Device key | `iroh.Session` on `Settings.backing`, wiped by `close`. Copied once into the `serve` or `fetch` frame, which is wiped after the write |
| DEK | [`Access`](design-odin-sync-run.md#between-the-two-looks-at-the-vault) of sync-run, wiped when the command ends. It stays in memory while waiting, because `commit` loads the vault again |
| Values when sending | Borrowed from the snapshot of sync-run between `commit` and `done` |
| Payload when sending | `secret.Secret`, exists from the release to `end`, then wiped |
| Payload when receiving | `Batch.arena`. Records borrow it. Wiped by `destroy_batch` |
| Frame buffer for reading | 64 KiB, wiped on return |
| Helper | Frames in `Zeroizing<Vec<u8>>`. iroh wipes its `SecretKey`. QUIC buffers are not wiped and end with the process |

`open` never starts the helper. It copies all it needs into the `Session`, because the snapshot is closed before `send` and `receive`.

## Vault snapshot memory (X24)

At 64 MiB the sender peaked at 654,262,272 bytes and the receiver at 138,510,336 (I178). The sender loads the whole vault twice. The second load, under the lock at the release, is required and stays. What changes is the cost of each load and of the password check.

| Cause | Cost | Change |
|---|---|---|
| `storage.read_file` grows a dynamic array and then clones it | 2.5 to 3 times the envelope while reading | [Read into one buffer of the file size](#reading-the-envelope) |
| `vault.open_bound` copies the Base64 text into the JSON document | One more envelope for as long as the blob is open | [Borrow the text](#opening-the-envelope) |
| `session.verify_password` derives in the command arena, where a release has no effect | 64 MiB until the command ends | [Derive outside the arena](#password-check) |

The remaining peak of a load is the envelope, the ciphertext and the plaintext together, about 3.33 times the payload instead of 4.67. The payload buffer and its single copy in kinko do not change.

These parts have Go counterparts in `vault.go` and `session.go` (G70, G43). `io.go` (G29), which reads passwords and prompts, is not changed. No file, message, exit code, prompt or authenticated byte changes, with the one exception for lack of memory in [Password check](#password-check).

### Reading the envelope

```odin
package storage // tree.odin
// Same bytes and errors as read_file, without a growing buffer. The caller owns the result.
read_envelope :: proc(sys: ^System, path: string, allocator: mem.Allocator) -> ([]byte, Error)
```

`vault.load_encrypted` is its only caller, so it serves `vault.v1.bin` and `config.v1.bin`. Every other caller keeps `read_file`.

```text
open with mode Read                      an error is returned as today
file_stat of the open handle
  failed, or not a regular file          read_contents, as read_file does
  regular                                file_read_sized(info.size)
    Exact                                the result
    read error, no memory                returned
    Short, Grown                         file_read: rewind, then read to the end
close with merge_close                   a close error frees the data and is returned
```

- **Links.** The mode is `Read`, not `open_regular`. Go's `os.ReadFile` follows a link at this path, and so must kinko. Kind and size come from the open handle, never from the path, so a file that is replaced in between cannot give the size of another one.
- **Failed `file_stat`.** It is no error. Go ignores it in `os.ReadFile` too. The error is destroyed.
- **Changed size.** Unlike a backup, a load does not refuse such a file. kinko itself only replaces envelopes by rename, so only a foreign writer can cause it. The second read gives what `read_file` would give. Authentication decides whether it is valid.
- **Size limit.** There is none, as in Go.
- **Wiping.** The envelope is ciphertext and public Base64. The caller frees it without wiping, as today. `file_read_sized` still wipes what it does not hand out.
- **Injected faults.** `Open` and `Close` come once, as before. New are one `Stat` and one `Read` for each chunk of 1 MiB plus one for the end. A `Read` fault at any of them gives the same text.

### Opening the envelope

`vault.parse_json` gets a last parameter `borrow := false` and calls `gostd.json_parse_borrowed` if it is set. Only `open_bound` sets it. So `open_blob`, `open_value`, `unwrap_dek`, `session_private_key`, the session token and `restore` all profit without a change of their own.

| Value | Lives in | Until |
|---|---|---|
| Plain ASCII field name or value | The caller's `blob` | The caller frees it, after `open_bound` has returned |
| Name or value with an escape, a byte above 0x7F or invalid UTF-8 | The JSON document | `json_destroy`, in the `defer` of `open_bound` |
| Nonce, ciphertext, additional data after Base64 | Own buffers | The `defer` of `open_bound` |
| Plaintext | Own buffer | The caller wipes and frees it |
| Error text | `allocator` | The caller |

- The parser decides for each string whether it can be borrowed. `open_bound` has no rule of its own and accepts exactly what it accepted before.
- Nothing that borrows `blob` leaves `open_bound`. Every error text is built by concatenation, also those with a number or an escape from the input.
- `parse_meta`, `decode_vault_document` and `decode_config_document` keep `json_parse`. Metadata is small, and the other two are fallbacks for unusual plaintext.
- The order of the checks in [`open_blob`](design-odin-vault.md#blobs-and-keys), the rule for blobs without additional data and `need_aad` do not change.

### Password check

```odin
package session // verify.odin
verify_password    :: proc(env: ^Env, dir, password: string, dek: ^vault.Dek) -> (result: Password_Result, err: fault.Error) // unchanged
verify_password_in :: proc(env: ^Env, dir, password: string, dek: ^vault.Dek, scratch: mem.Allocator) -> (result: Password_Result, err: fault.Error)
```

`verify_password` makes a growing `virtual.Arena` of its own, calls `verify_password_in` with it and destroys it before it returns. If `arena_init_growing` fails, `dek` is zero and the result is `Unreadable` with `fault.out_of_memory()`. Its callers in `src/secrets/validate.odin` and `src/sync/run/snapshot.odin` stay as they are, so `show`, bulk delete, path prune and both sync providers get the change at once. Tests call the second form to inject failures.

| Memory | Allocator | End |
|---|---|---|
| Argon2id blocks, salt, blob and plaintext of the wrapped DEK | `scratch`, passed to `vault.unwrap_dek` | Freed before `verify_password_in` returns, on every path |
| Metadata and the returned error | `context.allocator` | As today |
| KEK | Stack of `unwrap_dek` | Wiped there |

- **The scratch ends with the call.** An arena that outlives it, such as the command arena, a `secret.Arena` of the handler or `context.temp_allocator`, is not allowed: it keeps the 64 MiB.
- **Why not the heap.** macOS keeps a large freed heap block resident and does not use it for smaller ones, so `sync status --online` with 10,000 entries would stay at Go's peak ([measured](design-odin-sync-run.md#what-else-the-peak-needs) by sync-run). A destroyed `virtual.Arena` gives the pages back at once. The later loads of a 64 MiB transfer do not need this, but they lose nothing.
- `verify_password_in` still releases each block itself, so a test can pass an allocator that tracks them.
- `argon2id.derive` with `sanitize = true` wipes its blocks before it frees them. `unwrap_dek` wipes the plaintext. `dek` is zero on every result except `Ok`.
- `fault.fail` clones the texts into `context.allocator`, so no returned error points into `scratch`.
- **Correction.** Lack of memory in `unwrap_dek` is today reported as 14 `vault password metadata is invalid`. It becomes `Unreadable` with `fault.out_of_memory()`. Go has no such case, because it stops the process. The callers map it as they do today and are not edited:

  | Command | Text | Code |
  |---|---|---|
  | `show --all-scopes` | `out of memory` | 1, unchanged from the session |
  | `path prune-missing` | `out of memory` | 1, by its `recode`. Its own text for invalid metadata applies only to code 14 |
  | `delete --all` | `out of memory` | 10, because `verify_delete_password` gives this code to every error of the check |
  | `sync` | `Could not read or verify the vault password.` | 13 |

- `session.unlock` still derives in the arena. It loads no vault afterwards, so its peak would not change. The admin, folder and archive handlers already pass their own backing.

### What must stay

| Rule | Where | Guarded by |
|---|---|---|
| The first snapshot is closed before the wait | `push_batch` | [Order of the reads](#order-of-the-reads) |
| The vault is read again after the lock was taken, and access is compared before | `reopen_snapshot` | The same test, and the existing tests for a changed password |
| `approve` sees the new config, and `Plan.digest` is compared | `commit_batch` | [Replay](#replay) and its two mutants for these lines |
| The lock is held until the first content was written | `send_payload`, `done_batch` | Replay and its mutant |

`src/sync/run/batch_send.odin`, `batch.odin`, `snapshot.odin` and `src/iroh` are not edited for X24. Reusing the first snapshot, or comparing only file times or hashes instead of reading again, is not allowed.

The Quint model and the Lean theorems do not change. The change adds no state, transition or decision, and the model already treats `commit` as one step under the lock. Neither covers memory, allocators or file reads. These have the tests below. The replay runs the changed production code in all 1,000 traces, because it loads real vault files.

## Security

| Threat | Answer |
|---|---|
| Ticket seen by others | Only the allowed device key can use it |
| Another device connects | Its TLS identity differs. It gets close code 1 |
| Old ticket used for a new send | Other send ID, refused, the send stays usable |
| Another program answers at the sender's address | iroh accepts only the key of the ticket |
| Relay | Sees peer IDs, addresses, time and amount. Content is encrypted end to end. The user can choose or turn it off |
| Flood of connections | 8 connections in all, queued ones included, 5 s for each handshake and greeting, one question at a time, and the timeout ends it. It can stop a send but not misdirect it |
| Large or malformed data from the allowed sender | Limits are checked before memory is reserved, then strict decoding |
| Harmful values from an allowed sender | Preview, selectors and conflict policy of the receiver. Added entries apply without a question, as in every pull. `--dry-run` shows them first |
| Another helper program | The helper gets the device key. The [lookup](#finding-the-helper) accepts only files of kinko's own installation, without any override |
| Sealed value without or with other additional data | [`open_value`](#sealed-config-value) refuses it. It has no rule for old blobs |
| A device without a key | `pull` fails in `open`. A state with a key of zeros is refused |
| A stranger who connects and leaves | One refusal. No state of a refused connection can [end the send](#one-question-at-a-time) |

Not covered: a device that is compromised itself, traffic analysis, and content that was delivered before a revoke. Two sends from one vault at the same time share one peer ID. Over a relay one of them may then be unreachable. It cannot get the wrong receiver, because the send IDs differ.

## Quint model (X20)

`specs/iroh_send.qnt` ([draft](#appendix-checked-model)) with `specs/extracted/iroh_kernel.qnt`, invariant `safe`.

| State | Values |
|---|---|
| `phase` | From the kernel |
| `peer` | The connection that has greeted and waits: device A or B, this send or an old one |
| `named` | Device now listed under the name: A, C or none |
| `drift`, `busy` | A selected secret changed, another process holds the lock |
| `result` | Empty while running, then `nothing`, `delivered` or `unclear` |
| ghosts | Who got content and what the vault said then, number of releases, devices that got more than a refusal |

| Action | Enabled | Stands for |
|---|---|---|
| `arrive` | `Waiting`, no `peer` | A device connects and sends a send ID |
| `leave` | A `peer` | It closes before the helper has reported it |
| `answer` | A `peer` | Report, `commit`, answer, first content and `done`. One step, because kinko holds the lock from `commit` to `done` and reads nothing in between |
| `edit_vault`: revoke, allow A or C, edit | Lock free | Another process changes the vault under the lock, also between `arrive` and `answer` |
| `lock_vault`: block, free | always | Another process takes or gives back the lock |
| `finish`: confirm, lost, timeout | confirm only when `Spent` | The end. A connection that dies after the report is `answer` and then `lost` |

`arrive` needs `Waiting`, because the helper reports nobody after a release. This does not hide a second release: with the mutant that stays `Waiting`, `arrive` stays enabled and `once` breaks.

| Invariant | Says |
|---|---|
| `only_the_device` | Content went only to A with this send ID |
| `once` | At most one release |
| `listed_and_shown` | At the release, the name still meant A, the selection was unchanged and the lock was ours |
| `refused_learn_nothing` | B got nothing but refusals |
| `refusal_keeps_send` | After a refusal without an earlier release the send still waits |
| `honest` | `nothing` only without a release, the other results only after one |

Witnesses that must be violated: `never_delivered`, `never_after_refusal`, `never_unclear`, `never_stopped`, `never_relisted`.

| Kernel mutant | Breaks |
|---|---|
| `look_at` without `same_device` | `only_the_device`, `refused_learn_nothing` |
| `look_at` without `same_send` | `only_the_device` |
| `judge` stops only for `Failed` | `listed_and_shown` |
| `judge` releases for `Failed` too | `listed_and_shown` |
| `phase_after` stays `Waiting` after `Release` | `once` |
| `phase_after` gives `Spent` after `Refuse` | `refusal_keeps_send` |
| `ending_of` gives `Nothing_Sent` instead of `Unclear` | `honest` |

All of this was run on the draft with the kernel extracted from Odin by `raven-ir`: `safe` holds in Veil, and the simulator with the limits of `package_checks.py` found all five witnesses and all eight pairs of mutant and invariant.

The model itself uses no partial operator. The extracted `fits` brings `imod` with it, so the entry in the check file needs a `definedness` review: `wrap_modulo` is called only by `wrap_u64` with a fixed positive modulus, and the model does not call `fits`.

**Not covered:** bytes and limits of the formats, time as a number, the helper and iroh, two sends at once, the check of the password, which the [models of sync-run](design-odin-sync-run.md#one-shot-models) cover, and the receiver's plan.

### Replay

`replay/iroh_send` calls [`run.sync_direction`](design-odin-sync-run.md#push) once per trace, for a push on a temporary vault. sync-run exports no constructor for an `Offer`, and none is needed: the engine makes the real one, with the real snapshot, digest, `approve` and lock. The provider table of the adapter has one row, a copy of `iroh.DESCRIPTOR` with another `open`:

```odin
row := iroh.DESCRIPTOR
row.open = proc(s: ^provider.Settings, _: provider.Purpose, a: mem.Allocator) -> (provider.Provider, provider.Fault) {
	t := cast(^Trace)s.runner.data // Host.runner.data. This provider never uses the runner
	return iroh.open_with(s, {t, start_link}, t.send_id, a)
}
```

So `open.odin`, `send.odin` and the push of sync-run all run as in production. Only `link.odin` and the random send ID are replaced. `Host` has the in-memory key store, a cheap KDF and an input with the password. The setup allows device A with `peer.allow`, and this also creates the device key.

`sync_direction` calls `run_send`, which is synchronous: when `read` returns a `peer`, it commits and answers before it reads again. So the adapter walks the trace **inside `Link.read`**. When `run_send` asks for the next frame, the adapter takes steps until one of them produces a frame.

| Model | In the adapter |
|---|---|
| `arrive` | Notes the connection. Nothing is given to `run_send` yet |
| `leave` | Drops the note. kinko never hears of it, as with a queued connection in the helper |
| `edit_vault` | `peer.revoke`, `peer.allow` or `vault.save_vault` through the real files and the real lock, at once. The model has no such step while `busy` |
| `lock_vault` | Creates or removes the lock file of another live process |
| `answer` | `read` returns `peer` with the noted connection. At the next `read`, or when `sync_direction` returns, the frames written since then are compared: exactly one `refuse(c)`, or `release(c)`, content and `end`, or none and the end of the command |
| `confirm`, `timeout` | `read` returns `done` or `Timeout` |
| `lost` | `read` returns `Closed`. After a release, every second trace lets the first content write fail with `Closed` instead. The adapter looks ahead for this, and takes the vault steps in between after `sync_direction` has returned |

- `sys.pause` of the `storage.System` returns at once, so a busy lock costs no time.
- `done` has no step of its own. After an `answer` with `release`, the adapter checks in the next `read` that the lock file is gone, and in the first `write` of content that it is there.
- Compared after each step: the answer and the number of `release` frames. After a release the bytes must equal the payload of the previewed selection.
- Compared at the end: exit code, whole error text and stdout of `sync_direction`, by the table below. The engine passes the provider's error on only if its class fits the outcome, and otherwise uses [a text of its own](design-odin-sync-run.md#push). So a wrong class is found as a wrong text, and the adapter does not need to see the `Fault`.
- If the trace ends before a result, the next `read` returns `Closed` and the end is not compared.
- A model step that the adapter cannot take is an error, not a skip. At least 1,000 traces with 15 steps, seed 42. Coverage: every action, every `edit_vault` between `arrive` and `answer`, `leave` followed by another `arrive`, every answer, every result, and `lost` by read and by write.

| End in the model | Expected from `sync_direction` |
|---|---|
| `delivered` | No error. The last line on stdout is `delivered=true` |
| `unclear` | 16 with the text for a failure after the release in [Results](#results) |
| `nothing` by `timeout`, `lost` | 16 with the text for the end of the wait, or for a helper that stopped before the release |
| `nothing` after `Revoked`, `Changed`, or a busy lock | 11 with the text for a revoked device, 11 and 12 with the texts of [`commit`](design-odin-sync-run.md#push) |

In the last three rows stdout ends with the line `ticket=TICKET`, whose ticket has the known send ID.

| Mutant of production code | Effect that the replay must find |
|---|---|
| `send.odin`: compare the send ID with itself | Release for an old ticket |
| `send.odin`: write `release` before `commit` | Release after revoke |
| `send.odin`: set `Spent` only after `end` was written | After a failed content write the engine's text `The result of the transfer is unknown. ...` in place of the provider's, because the class is `Rejected` although the send is spent |
| `send.odin`: call `offer.done` before the first content | The lock file is missing at the first content write |
| `open.odin`: `approve` looks for the name only | Release for C's entry |
| `src/sync/run/batch_send.odin`: `commit` without the comparison of `Plan.digest` | Release of changed content |

## Lean theorems

`proofs/IrohKernelProofs.lean` on `proofs/extracted/IrohKernel.lean`. All were proved in a draft with Lean 4.36.0.

| Theorem | Says |
|---|---|
| `release_is_authorized` | `judge` after `look_at` gives `Release` exactly if waiting, same device, same send and `Same` |
| `release_is_final` | After a release and any further decision there is no second release |
| `stranger_is_refused` | Another device gets `Refuse` in every phase and vault state |
| `refusal_changes_nothing` | `Refuse` keeps the phase |
| `ending_is_honest` | `Nothing_Sent` exactly if the phase is not `Spent` |
| `fits_is_safe` | `fits` implies `at + need <= size` as natural numbers, so without overflow |

Mutants: the seven of the table above, each against the theorem for the same property, and `fits` as `at + need <= size`, which overflows, against `fits_is_safe`.

## Tests

### Odin

| Package | Cases |
|---|---|
| `tests/parity/iroh-formats` | **IDs:** vectors made with iroh for the public key, small-order and invalid points, upper case. **State:** canonical bytes, each strict rule, wiped key after `destroy`, allocation failure at each allocation. **Ticket:** vectors, each rule. Every change of one byte or one character is `Invalid`, never `Newer`. `kinko1`, `kinko1qq` and 4 bytes are `Invalid`. With a right checksum format 0 is `Invalid` and format 2 is `Newer`, also when it has only 5 bytes. Format 2 with a wrong checksum is `Invalid`. **Payload:** vectors, each rule, limits at the limit and one above, truncation at every byte. **Frames:** split reads, unknown type, wrong length, wrong order |
| `tests/parity/iroh-transfer` | Each row of [Results](#results), each deadline, no key or value in any output. The cases of `open` and `check` use `open_with` with a scripted `Starter`, those of the controllers `run_send` and `run_receive` |
| `tests/parity/iroh-transfer`, state | `open` for `pull` with an absent value, with `""` and in a dry run: 11 with the text for a missing id, the scripted `Starter` is not called, the config bytes are unchanged. A state with 32 zero bytes as key: 14 |
| `tests/parity/iroh-transfer`, arguments; `parse_relay`, `check_relay_url` and `usable_address` in `tests/parity/iroh-formats` | `check_leaf`: both leaves, `--timeout` of 0s, 999ms, 1s, 1h and 1h1s. `--to` absent, empty, with a quote, a line feed, an escape character, a space, a leading `-`, a non-ASCII letter, 64 and 65 letters: the bad ones give 11 with the exact text, which does not contain the name. A bad name together with a bad `--timeout` gives the text for the name. `parse_relay` and `check_relay_url`: each row of the [grammar](#relay-urls), among them `https://`, `https:///x`, a space, a line feed, `u@h`, `https://XN--a.com`, `https://XN--bcher-kva.example`, `https://xN--a.com`, a non-ASCII letter in host and in path, `https://Relay.Example` (accepted), ports 0 and 65536, `1.2.3`, `0x1f`, 254 and 255 bytes. `usable_address`: each refused kind in both modes |
| `tests/parity/iroh-transfer`, controllers | `run_receive`: `done`, `failed`, `Closed` and `Timeout` after `accept`, and a failed write of `accept`, all return the batch. The same before `accept` return none. `run_send`: 1,000 refused connections, then the right one is delivered. `check` refuses each limit plus one without a call of the `Starter`. `FORMAT.check_pin` with each wrong field |
| `tests/parity/vault/sealed_test.odin` | `open_value` with the same DEK: a valid state sealed with empty additional data, without `aad_b64`, with the data of another key, with a changed byte: always `Decrypt_Failed` and `out` empty. These cases and a successful one run on `fixture.wiping_allocator` with the JSON text, the raw key and its Base64 text as needles: no freed buffer contains one. `open_blob` still opens the first two, as in Go |
| `tests/parity/process/helper_path_test.odin` | `helper_path` with the helper beside, in `libexec`, in both, as a directory, not executable, absent, and present only in `PATH` or the working directory |
| `tests/parity/peer` | Each row of [`kinko peer`](#kinko-peer), stable ID over lock, unlock and password change, two concurrent `peer id`, failed save, `config show` without key or list |
| `tests/parity/cli` | Help, completion, arity, options that do not apply for both providers, choice with neither, either and both configured. The exact texts of `push --provider=iroh --to laptop --timeout=0s` and `push --provider=bws --timeout=0s`, both 11 and neither `Invalid sync options.` The first also with `iroh` chosen from the config, after the password. `push --provider=iroh` with a quote in `--to`: 11 without reading a password |
| `tests/fixture/iroh_link` | Scripted `Link` for tests and replay |

T11, T48, T64 and T75 stay unchanged. They show that commands, flags, payload kinds and vault bytes of `bws` keep their behaviour with a second provider.

### Tests of the snapshot memory

T28, T43, T74 and T75 keep all their cases. New ones:

| File | Cases |
|---|---|
| `tests/parity/vault/envelope_read_test.odin` | `read_envelope` and `read_file` give the same bytes, kind and text for: 0 bytes, 1 byte, 1 MiB, 2 MiB + 5, a link, a missing file, a directory, a file that grows or shrinks during the second read, a failed `Stat`, a failed first and later `Read`, a failed `Close`. An allocator that fails at each allocation gives `Out_Of_Memory` and leaves nothing. For a regular file the peak is the file size plus at most 4 KiB |
| `tests/parity/vault/envelope_open_test.odin` | A valid blob, one with an escape in the ciphertext, one with an escape in a member name, `NONCE_B64`, repeated and `null` members, each malformed form of the [table](#what-was-confirmed). The test overwrites `blob` with `#` after the call and only then compares plaintext and error text. [Peak while opening](#peak-while-opening) |
| `tests/parity/session/verify_memory_test.odin` | Right and wrong password, damaged metadata, and failure of each allocation in `scratch`: the last gives `Unreadable`, `Out_Of_Memory` and a zero DEK. After each call `scratch` has no live block, and each freed block of 8 KiB or more is all zero. `verify_password` asks `context.allocator` for no block of 8 KiB or more. The returned error is read after `scratch` is gone |
| `tests/parity/iroh-transfer/read_order_test.odin` | [Order of the reads](#order-of-the-reads) in a real push with refused connections |

The cheap KDF has blocks of 8 KiB in total, so the tests need no 64 MiB. All of them run normally and with `address` and `thread`.

#### Peak while opening

The `mem.Tracking_Allocator` is passed to `open_blob` and to nothing else. `blob` comes from another allocator, because `open_blob` does not allocate it, and is not counted. The plaintext has 1 MiB, so `len(ciphertext)` is 1 MiB + 16. The case runs once with and once without `aad_b64`, both made by `seal_blob`.

- `peak_memory_allocated` must be at most `2 * len(ciphertext)` plus 64 KiB: ciphertext and plaintext, and a small rest for JSON nodes, nonce and additional data.
- After the call only the plaintext is live. After its release nothing is.

| `open_bound` | Measured peak above `2 * len(ciphertext)` | Verdict |
|---|---:|---|
| With `borrow = true` | 196 bytes, 300 with `aad_b64` | Passes |
| Mutant without it | 1,463,969 bytes, 1,463,985 with `aad_b64` | Fails by about 1.33 MiB, the copied Base64 text |

`len(blob)` must not be part of the limit. With it the mutant would be only about 250 bytes above, and only because of a spare JSON block.

#### Order of the reads

The test lies in `tests/parity/iroh-transfer`, because only `src/iroh/send.odin` can refuse a connection. The `Exchange_Fixture` of sync-run has no connections. It calls `run.sync_direction` for a push, with a table of one row: a copy of `iroh.DESCRIPTOR` whose `open` calls `iroh.open_with` with the scripted `Starter`, as in `dry_run_test.odin`.

- **Setup.** `engine.prepare_disk`, then through `engine.load_disk`: the state of `make_state` sealed with `vault.seal_value` under `sync.iroh.v1`, relay `loopback`, and the shared secret `TOKEN`. A selector for `TOKEN`. `context.allocator` is a `secret.Arena` during the command, as in the CLI, because plans are freed with it. `sys.pause` returns at once.
- **Script.** `hello`, `ready`, two `peer` frames with an old send ID (`deny_count = 2`), the right `peer`, `done`.
- **Observer.** `sys.fault` always returns 0. It counts `Create` on the mutation lock and `Open` on `vault.v1.bin`. At each `Open` it notes whether the lock file exists and whether stdout already has `ticket=`. The script's `sent` notes both counts and the lock file at each `refuse`.

| Point | Expected |
|---|---|
| Each of the two `refuse` frames | One `Open`, one lock attempt, no lock file. So the first snapshot is closed, and a refused connection reads nothing |
| First `Open` | Lock file there, no ticket printed yet |
| Second `Open` | Lock file there, ticket printed |
| End | Exactly two `Open` and two lock attempts, no error, last line `delivered=true` |

`tests/parity/vault/test_memory_mutants.py`, built like `tests/parity/archive/test_read_mutants.py`, requires the named test to fail with its own message for each of these changes:

| Mutant | Failing test |
|---|---|
| `open_bound` without `borrow = true` | Peak while opening |
| `read_envelope` calls `read_contents` for a regular file | Peak while reading |
| `read_envelope` returns nothing on `Short` and `Grown` | Growing and shrinking file |
| `read_envelope` returns the error of `file_stat` | Failed `Stat` |
| `verify_password` passes `context.allocator` | No large block from `context.allocator` |
| The case for `Out_Of_Memory` in `verify_password_in` is missing | Failure of each allocation |

Interchange with Go is covered by the existing `tests/parity/vault/test_oracle_exchange.py` and `tests/parity/session/test_oracle.py`, which run unchanged.

### With Go

`tests/parity/peer-cli/test_oracle.py`, through `tests/oracle.py` with the resource `keychain`: Go's `config show` prints the value of `sync.iroh.v1` byte for byte and nothing that decrypts to the test key; Go's `config set`, `sync` with the fake `bws` and `password change` keep it, and Odin then prints the same peer ID; backup and restore in both directions keep it.

The script is part of `mise run test`, so it also runs in hosted CI, where there is no oracle. It follows the [two modes](design-odin-migration.md#programs-of-other-work-packages) of the other oracle scripts:

| Mode | Behaviour |
|---|---|
| Default | All comparisons. If the oracle is missing, the script fails |
| `oracle.vector_mode()` | Never starts or opens the oracle. Odin takes the place of Go: `config show` prints the sealed value and nothing that decrypts to the test key, and `config set`, `sync` with the fake `bws`, `password change`, backup and restore keep value and peer ID. Then it prints what it left out: `oracle.omitted_live(1, "peer state display comparison")`, `omitted_live(3, "peer state rewrites")` and `omitted_live(2, "peer state archive interchange directions")` |

`peer-cli` runs it in vector mode with the oracle made unreadable, and shows that the default mode fails under the same condition.

### Helper

`python -B scripts/build-helper.py --test`, the only way to run cargo here, on loopback:

- Frame reader with split, oversized and unknown frames.
- Each row of [One question at a time](#one-question-at-a-time). A connection that closes while it is queued, and one that closes after `peer` and before `refuse`: the next connection is still reported. The same with `release`: `failed` 4.
- After `accept`: close code 0, a sender that vanishes, a sender that never closes. `done` each time, at the latest after 3 s.
- Choice of the addresses as a pure function: 20 container networks and one local address, 12 temporary IPv6 addresses and one IPv4 address, repetitions, unusable ones, none left.
- `serve` and `fetch` with 1 ms as the number: the sender still reports a connection that comes after 2 s, and the receiver still connects to a sender that starts to answer after 2 s. The time of the helper's own end is a pure function with its own test.
- Eight open connections: the ninth is refused, its helper sends `failed` 2, and no `peer` is reported for it. Each way to [free a place](#endpoint) then lets the next one in.
- One transfer over a relay only.

For the relay, the test uses `iroh::test_utils::run_relay_server` on `127.0.0.1`, with `test-utils` as a development dependency and its certificate accepted only in the test. Confirmed: a connection with all IP transports removed works through it.

### Two vaults

`tests/iroh_loopback.py` starts the real kinko and the real helper with two `oracle.Root` directories, `sync.iroh.relay` set to `loopback`, and never another relay setting. It runs a [copy of kinko](#finding-the-helper) with the helper beside it.

- The copies are in `tempfile.mkdtemp(prefix="kinko-loopback-", dir=oracle.output_root())`. With `--install DIR` the script copies DIR there too, so DIR itself can be anywhere. The directory is removed at the end, also after an exception, SIGINT and SIGTERM. The vaults stay in the `Root` directories below `TMPDIR`.
- The test needs no Go. In the vector mode of hosted CI it runs in full.

| Case | Expected |
|---|---|
| Allow, push, pull | Same values, `delivered=true`, both 0 |
| Third vault pulls first, then the right one | First: refused, 16, and its output has no name. Second: delivered |
| Ticket of an earlier send | Refused, the new send still works |
| Ticket used twice | Second pull fails |
| Revoke while waiting, then pull | Sender 11, receiver 16, vault unchanged |
| Secret changed while waiting | Sender 11, nothing sent |
| Unrelated secret changed while waiting | Delivered |
| Conflict, `--on-conflict=remote`, `--dry-run` | 15 or applied or unchanged file bytes |
| Receiver killed after the first content | Sender 16 with the unclear text |
| Sender interrupted or killed while waiting | No helper and no lock file left |
| Timeout of 1 s | 16, nothing sent |
| `pull` in a vault without a peer ID, with and without `--dry-run` | 11, no helper started, the sender still waits |
| Selection above 64 MiB, `--dry-run` and real | 11, no preview, no ticket |
| Lock of the receiver taken after the transfer | Receiver 12 and the notice that the send is used up, sender delivered |
| State damaged while waiting | Sender 14, nothing sent |
| `peer revoke` in a loop against the release, 100 rounds | A revoke that returned before the sender printed `Sending to` is never followed by a delivery |
| Copy of kinko without a helper, with a script that sends a wrong protocol, with one that exits early | Text and code of [Results](#results) |
| No helper beside kinko, but one in `PATH` and in the working directory | `The helper program kinko-iroh was not found.` |

Every case also checks: `lsof` shows only `127.0.0.1` for the helper, argv of both processes has no key and no value, and neither output has a value. The script never binds another address, because macOS could then ask the user about the firewall.

Independent cases run at the same time in separate directories, at most four together.

### Check files

Each work package has one file. Finds and replacements of the mutants follow the tables above.

| File in `tests/checks` | Content |
|---|---|
| `iroh-helper.json` | `scripts`: `tests/test_build_helper.py`, `tests/test_helper_notices.py`, `scripts/build-helper.py --test`. Later `helper-delivery` adds the program `kinko_iroh` with its `build` command and marks the heavy entries |
| `iroh-formats.json` | `check` for `src/iroh/kernel`, `src/iroh/peers`, `src/iroh`, `src/peer`; `tests` for `tests/parity/iroh-formats` and `tests/parity/peer` with `address` and `thread`; `lean` for `src/iroh/kernel`; `quint` for `iroh_send` with the `definedness` review of `fits`; `check.py --strict` |
| `iroh-transfer.json` | `check` for `tests/fixture/iroh_link` and `replay/iroh_send`; the program `iroh_send_replay`; `tests` for `tests/parity/iroh-transfer` with `address` and `thread`; `replay` with 1,000 traces, 15 steps, seed 42; `check.py --strict` |
| `peer-cli.json` | `uses` `kinko`, `kinko_iroh` and `fake_bws`; `tests/iroh_loopback.py` and `tests/parity/peer-cli/test_oracle.py` with `keychain`. The second has a [vector mode](#with-go). For X24 also `tests/test_iroh_memory.py` |

X24 adds `tests/parity/vault/test_memory_mutants.py` to the `scripts` of `vault.json`, and `tests/test_iroh_memory.py` to those of `peer-cli.json`, without `needs`. The new Odin tests lie in packages that are already registered, `read_order_test.odin` in that of `iroh-transfer.json`. The [memory measurement](#memory-by-role) is in no check file.

## Benchmarks

`tests/iroh_loopback.py --bench` measures release builds of both programs on loopback, 20 samples after one warm-up, and prints median, spread and peak memory. It is a mode of the loopback test and no case of `scripts/bench.py`, because each sample needs two vaults and two programs at once. There is no Go value to compare with. It runs alone on the machine and is no part of `mise run test`.

| Case | Measured in the probe | Target |
|---|---:|---:|
| Helper start to `ready` | 277 ms, first start of a new binary | median 300 ms |
| Release to `done`, 14 bytes | 29 ms with the start of the receiver | median 100 ms |
| 64 MiB from kinko to kinko | 0.39 s between two helpers | median 2 s |
| 1,000 entries of 1 KiB, push start to exit without KDF | not measured | record |

### Memory by role

A second mode of `tests/iroh_loopback.py` compares two unpacked release archives:

```sh
python -B tests/iroh_loopback.py --memory --before OLD --install NEW --size 64
```

`--size` is 8, 32 or 64, in MiB. Each size is a command of its own, so a run stays short and an inconclusive size can be repeated alone. At most two may run at once.

`--memory` requires `--before`, `--install` and `--size`. Without one of them, with `--bench`, or with another size it is a usage error. So are `--before` and `--size` without `--memory`. Usage errors come from `parser.error` with exit code 2, before anything is copied or started. `--install` alone and with `--bench` works as before.

1. Copy both archives with `staged`. The helper of NEW is put beside both copies of kinko, so only kinko differs. OLD is built from `ae1971b`, NEW from the tree under test, with the same toolchain and release flags.
2. Make one pair of vaults with relay `loopback`. Fill the sender through `set --shared` with `size_data(size * 1024**2, 32)`. The encoded payload of these 32 entries then has exactly `size` MiB.
3. One warm-up for each archive, then five rounds. A round is one send and one `pull --dry-run` with OLD and the same with NEW. The order alternates. Every send has `--select-key=glob:LOOPBACK_BULK_*`, as in `--bench`. Without it the send would include `LOOPBACK_SELECTED`, which `Pair` always stores, and at 64 MiB it would end with 11 because it is over the limit.
4. Measure the kinko process of the sender and of the receiver separately. Helpers are not part of either number. `--bench` still reports them.

| Metric | Source | Use |
|---|---|---|
| Peak footprint | macOS: `proc_pid_rusage` with flavour 4, field `ri_lifetime_max_phys_footprint`, read from the ended child between `waitid` with `WNOWAIT` and `wait4` | Verdict |
| Peak RSS | `ru_maxrss` of `wait4`, as today | Reported, comparable with I178 |

Peak RSS alone is not enough. Under memory pressure macOS compresses or swaps pages of a running process, and they no longer count. On the loaded host a build of the old code showed 413 MiB RSS with a footprint of 472, where I178 had 624 MiB RSS. The footprint includes such pages. `oracle._collect` returns it beside the RSS, and `oracle.Result` gets the last field `footprint_bytes`, 0 by default and where the system does not offer it. `check-runner-3` writes both, because it changes the same loop.

The output has one line for each size, role and archive with median, minimum and maximum of both metrics, and the load average before and after. A size passes if

- the median footprint of the sender is lower with NEW, and its largest sample is below the smallest with OLD,
- the median footprint of the receiver with NEW is at most 1.02 times OLD,
- the median RSS of the sender is lower with NEW. If only this point fails, the size is inconclusive and is repeated.

The exit code is 0 only if the size passed. A self-test in `tests/test_iroh_memory.py` gives the verdict procedure fixed samples: a pass, a sender that did not improve, a receiver that got worse, overlapping samples, and the inconclusive case. It also checks each usage error above. It starts neither kinko nor the helper and needs no keychain. X24 needs all three sizes.

Expected from the prototype, not built with release flags:

| Size | Sender footprint | Receiver footprint |
|---|---:|---:|
| 8 MiB | 135 to 101 MiB | 74 to 74 MiB |
| 32 MiB | 301 to 141 MiB | 98 to 66 MiB |
| 64 MiB | 472 to 280 MiB | 130 to 66 MiB |

The targets of the time table above stay as they are and are measured again with `--bench`.

## What was confirmed

Small programs outside the repository, deleted afterwards. Darwin arm64, Odin dev-2026-12, Rust 1.99.1, iroh 1.7.0.

| Question | Result |
|---|---|
| Does the helper work with an empty environment? | Yes, for both sides |
| Can the sender know the device before it sends anything? | Yes. `remote_id()` is there after the handshake. A stranger got only close code 1, then the allowed device got the content from the same process |
| Loopback only? | Yes. `lsof` showed one UDP socket on `127.0.0.1` |
| Odin and iroh agree on keys? | Yes. Two seeds gave the same 32 bytes, and iroh prints an ID as 64 lower-case hex digits |
| Wrong peer ID in the ticket | Handshake fails in 0.1 s |
| Nobody at the address | Only our timeout ends the attempt |
| Receiver killed after content | The sender noticed after 10 s, the idle timeout |
| kinko gone | The helper exited 2 ms after the end of its input |
| Blob without additional data | `vault.open_blob` opens it although the caller names some, with the same key. With other additional data it refuses. So `open_value` needs its own rule |
| Path of the running program | `os.get_executable_path` gives the original file for a link, also through `PATH`, and the own path for a copy and a hard link. Darwin only. On Linux it reads `/proc/self/exe`, by its source |
| Connection above the limit of 8 | See [Endpoint](#endpoint). Refused before the handshake, and a closed connection frees its place |
| Relay URL rule against iroh's parser | See [relay URLs](#relay-urls) |
| Model and kernel mutants | See [the model](#quint-model-x20) |
| `strip = true` in Cargo | Cargo only warned that the `rust-objcopy` of this toolchain cannot load `libLLVM`, and still succeeded. Delivery must strip and check the result itself |
| Dependencies | 357 packages in the lock file for all platforms, 230 in the build |

For X24, on 2026-12-30 at a load of 45 to 65, with copies of the tree at `ae1971b` before and after the three changes. The numbers of single transfers are one sample each.

| Question | Result |
|---|---|
| Does the heap give a freed derivation buffer back? | To later large blocks, yes. After 64 MiB were allocated, touched and freed, later loads of 214 MiB peaked at the same 216 MiB as without it. Kept alive, it added 64. For smaller blocks see [Password check](#password-check) |
| Live heap at the peak of one load, 64 MiB of values | 298.7 MiB with the copied text, 213.3 with the borrowed one. At 8 MiB 37.4 and 26.7. The second load costs the same as the first |
| Command arena after the password check | 64.0 MiB before, 0.0 after |
| Peak while reading a file | `read_file` 2.50 times the size at 11.2 and 89.5 MB, 2.97 times at 17.0 MB. By size 1.00 each time. Without this change, reading would cost as much as opening or more |
| Do both ways to read agree? | Yes, for bytes, kind and text: growing and shrinking file, failed `Stat`, `Read` and `Close`, link, directory, empty and missing file |
| Do copied and borrowed envelopes agree? | Yes, for 14 inputs, among them escapes in value and name, upper-case name, cut off, empty, `null`, `[]`, number and object as value, bad escape, bad Base64, non-ASCII, trailing text. Results stayed right after the input was overwritten |
| Is the scratch wiped and freed? | Yes, for right and wrong password and for a failure at each of its 9 allocations: no live block, every freed derivation buffer was zero |
| What does lack of memory report today? | 14 `vault password metadata is invalid`, see [Password check](#password-check) |
| Does the limit for opening reject the copied text? | Yes, see [Peak while opening](#peak-while-opening). Same result at 1 MiB + 7 |
| Does the test for the order of the reads work? | Yes, normally and with `address`. It failed for each of three changes: `commit` also for a refused connection, the first snapshot kept open while waiting, and the lock given back before the second load |
| Can the footprint of an ended child be read? | Yes, with `waitid` and `WNOWAIT`, without special rights |

## Decisions and deviations

| No. | Decision | Reason |
|---|---|---|
| I1 | State is sealed again inside the encrypted config | `config show` of every version prints values |
| I2 | No address lookup, addresses are in the ticket | Nothing is published, and the ticket is needed anyway |
| I3 | The lock is free while waiting, and the vault is read again at the release | Revoke must work, and only previewed content may leave |
| I4 | The receiver need not allow the sender | The user decided on one list, at the sender. The ticket names the sender |
| I5 | "Delivered" means received and valid, not applied | The receiver may refuse or change its plan. The sender must not learn it |
| I6 | No signal handler | Nothing needs cleaning up |
| I7 | Peer IDs in iroh's hex form, without a checksum | A typing error allows a key that nobody has |
| I8 | Binary payload | Strict limits, no escaping, records can borrow the buffer |
| I9 | No `doctor` for `iroh` | Not asked for. Push and pull name a missing or wrong helper |
| I10 | `Piped` of platform-cleanup instead of an own child primitive | One place for kill and reap rules |
| I11 | The interfaces of [sync-run](design-odin-sync-run.md#differences-from-the-proposal-of-sync-iroh) are accepted as they stand, all nine differences | The lock until the first content closes the gap between permission and content |
| I12 | No frame for a lost connection | Two frames could cross on the pipes, and a stranger could end the send |
| I13 | `accept` is final for the receiver | The sender may already say "delivered" |
| I14 | No override for the path of the helper, not even for tests | It would hand the device key to any program |
| I15 | `pull` does not create a device key | It could not be the one that the sender allowed, and a dry run writes nothing |
| I16 | Relay URLs without IPv6 literals and Punycode, at most eight addresses by a fixed rule | Errors before the helper starts, and the same ticket on each run |
| I17 | Only kinko enforces `--timeout` | One clock that starts with the ticket, and one text for its end |
| I18 | One limit of 8 for all incoming connections | A limit for handshakes alone would leave the queue without a bound |
| I19 | The checksum of a ticket is checked before its format | A typing error must not ask for a newer kinko |
| I20 | `read_envelope` is a new procedure, `read_file` stays | Locks, tokens and archives keep their sequence of steps, on which fault tests depend |
| I21 | A changed size leads to a second read, not to an error | Go reads what is there. Refusing would be a new failure |
| I22 | `verify_password` makes and destroys its own scratch arena | Both sync providers and `show` profit without edits in their packages, and no caller can pass the arena by mistake |
| I23 | Lack of memory in the password check is reported as such | The old text sent the user to repair valid metadata |
| I24 | The verdict on memory uses the footprint, RSS is reported beside it | RSS leaves out swapped pages and depends on other programs |
| I25 | No decryption in place, no early release of the envelope | The target is met without them. They would need a buffer whose size differs from its slice, or a blob that `open_blob` frees for its caller |

## Shared interfaces

### Offered

| To | Interface |
|---|---|
| cli-delivery | `iroh.DESCRIPTOR`: name `iroh`, label `iroh`, prefix `sync.iroh.`, no state key, leaves `{.Push, .Pull}`, flags `to`, `from`, `timeout`, `exchange` true, `check_leaf` set, `check_args` and `doctor` nil. `peer.Host :: struct { rt: ^app.Runtime, env: ^session.Env, backing: mem.Allocator }` and `peer.show_id(h)`, `peer.allow(h, name, id)`, `peer.list(h)`, `peer.revoke(h, name)`, each returning `fault.Error`. The slap types above. The crate with its lock file and protocol number |
| sync-run | A provider with all three procedures of `exchange`, the capability `{.Read}` and an empty transfer policy, `FORMAT` without state, a `boundary.identity` that is the same for each send to a device, and the texts and codes of [Results](#results) |
| vault | `seal_value` and `open_value` in `src/vault/sealed.odin`, and the private `open_bound` in `crypto.odin`, written by the work package `sealed-value` |
| platform-cleanup | `process.helper_path`, written by the work package `child-conversation` |
| verification | `tests/iroh_loopback.py` needs loopback, several processes and the keychain, but no exclusive machine. `--memory` has the same needs and is started by hand, at most two sizes at once |
| vault | `storage.read_envelope`, `borrow` in `vault.parse_json`, and the lifetimes in [Opening the envelope](#opening-the-envelope). Signatures of `load_vault`, `load_config`, `open_blob`, `open_value` and `unwrap_dek` do not change |
| session-admin, secrets-shell | `session.verify_password` with the same signature, texts and codes, except for lack of memory. `verify_password_in` for tests |
| sync-run (X23, X25) | The password check leaves nothing in the command arena, and each load peaks lower, for `bws` as for `iroh`. No edit in `src/sync/run` is needed. Measure X23 and X25 only after this change |
| folder-archive | `open_blob` borrows its text, so `restore` peaks lower. `file_read_sized` and `Read_End` keep their contract. Archive code is not edited |
| cli-delivery | `--memory --before OLD --install NEW --size N` for packaged evidence. NEW is the unpacked Darwin arm64 release archive of the final tree |

### Needed

**From sync-run:** `Exchange`, `Offer`, `Approve`, `Private`, `Vault_Check`, `Descriptor.exchange`, `Descriptor.check_leaf`, `Settings.leaf` and `Settings.private` as in its [neutral interface](design-odin-sync-run.md#neutral-interface), with the [steps of push](design-odin-sync-run.md#push) and [pull](design-odin-sync-run.md#pull). This replaces the proposal that stood here. This design depends on these points:

- `Exchange.check` runs before the preview, also for `--dry-run`, and its error is returned unchanged.
- `commit` compares `Plan.digest` and returns `Same` with the lock held. `done` gives it back.
- `choose` calls `check_leaf` after `check_foreign_args` and returns its text unchanged.
- `open` runs before the snapshot is closed.
- After a batch was received, every end without applying it prints the notice of the used send.
- `Private.read` gives empty text without calling `vault.open_value` for an absent value and for the empty string, which `kinko config set sync.iroh.v1 ""` writes.
- `Approve.run` can return an error, which `commit` passes on unchanged.
- `sync_direction` is the only entry, also for the [replay](#replay). `Host.runner` reaches `Settings.runner` unchanged, as today.

- For X24: `prepare_send` and `commit_batch` keep both loads, the second in `reopen_snapshot` after the lock was taken, and `push_batch` closes the first snapshot before `send`. If X25 shortens the time under the lock, these points still hold.
- The test for the [order of the reads](#order-of-the-reads) needs no file of sync-run. It uses the public `run.sync_direction`, `Snapshot` and `close_snapshot`, and `prepare_disk` and `load_disk` of `tests/fixture/sync_engine`, all as they are.

**From others:**

| From | Need |
|---|---|
| platform-cleanup | [`Piped`](design-odin-platform-cleanup.md#conversation-with-a-child) as designed there, with the [mapping](design-odin-platform-cleanup.md#names-for-sync-iroh). Nothing is missing |
| cli-delivery | `peer` in the command tree. Helper builds for Darwin arm64 and Linux amd64 and arm64, stripped and checked, with dependency licences. Release archives put `kinko-iroh` beside `kinko`. Homebrew archives contain `bin/kinko` and `libexec/kinko-iroh`. Helper discovery uses these fixed layouts. |
| verification, foundation | Rust 1.99.1 in the helper's `rust-toolchain.toml`, `helper:prepare` for `cargo fetch --locked`, offline builds with the target directory and `CARGO_HOME` below `.raven`, import rows and package names of [Packages](#packages), `kinko_iroh` as a program for `uses`, the policy term `iroh` and a rule that Rust files exist only in `helper/` |
| cli-delivery | An unpacked release archive built from `ae1971b` as OLD. The Rust crate does not change for X24 |
| contract | Two work packages for X24. `vault-memory` writes `src/storage/tree.odin`, `src/vault/json.odin`, `crypto.odin`, `data.odin`, `src/session/verify.odin`, their new tests and `tests/checks/vault.json`. It comes first, because X23 and X25 build on it. `peer-memory` depends on it and on `check-runner-3`, which writes `tests/oracle.py`. It writes `tests/iroh_loopback.py`, `tests/test_iroh_memory.py` with its registration in `tests/checks/peer-cli.json`, and `tests/parity/iroh-transfer/read_order_test.odin`. X24 edits no file of `tests/parity/sync-run`. The vault design names `read_envelope`, the session design `verify_password_in` and the corrected error |
| contract | [iroh](https://github.com/n0-computer/iroh) in `design-docs/references/README.md`, links in `architecture.md` and `command.md` |

## Usage Examples

```bash
# On both devices, once
kinko peer id
# On the sender: the id that the laptop printed
kinko peer allow laptop 3f0c...9a
# See what would be sent, then send
kinko sync push --provider=iroh --to laptop --select-profile default --dry-run
kinko sync push --provider=iroh --to laptop --select-profile default
# On the laptop, while the sender waits
kinko sync pull --provider=iroh --from kinko1...
```

The user documentation also states: both devices must be online during the send. A relay may help to connect. It sees metadata but no content and can be changed or turned off. A send is not a backup.

## References

See `design-docs/references/README.md` for external references.

- [Migration contract](design-odin-migration.md)
- [Child conversations](design-odin-platform-cleanup.md#conversation-with-a-child)
- [Sync execution](design-odin-sync-run.md), [sync planning](design-odin-sync-plan.md), [providers](design-odin-bws.md)
- [Plan, finding A1](../../impl-plans/completed/odin-migration.md#audit-resolutions-and-acceptance-checks) and [parity matrix](../../impl-plans/completed/odin-migration-parity.md)

## Appendix: checked model

The whole draft that Veil and the simulator checked. The kernel module is what `raven-ir extract-quint` makes from the procedures in [Kernel](#kernel).

```quint
// One send that waits for its device. The kernel is extracted from src/iroh/kernel.
module iroh_send {
  import iroh_kernel.* from "./extracted/iroh_kernel"

  type Conn = { dev: str, send: int }               // send 1 is this send, 0 an old one
  type Got = { dev: str, send: int, listed: str, drift: bool, busy: bool }
  type Step = { op: str, dev: str, send: int, reply: str }
  val NONE: Conn = { dev: "", send: 0 }

  var phase: Phase
  var peer: Conn        // greeted, not yet answered. Kept by the helper
  var named: str        // device under the name: "A", "C" or ""
  var drift: bool       // a selected secret differs from the preview
  var busy: bool        // another process holds the mutation lock
  var result: str       // "" while running
  var got: Set[Got]     // who got content, and what the vault said then
  var releases: int
  var told: Set[str]    // devices that got more than a refusal
  var refused: bool     // some connection was refused
  var refused_ok: bool  // each refusal of a waiting send left it waiting
  var moved: bool       // the name meant C at some time
  var last: Step

  action init = all {
    phase' = Phase_Waiting, peer' = NONE, named' = "A", drift' = false, busy' = false, result' = "",
    got' = Set(), releases' = 0, told' = Set(), refused' = false, refused_ok' = true, moved' = false,
    last' = { op: "init", dev: "", send: 0, reply: "" },
  }

  action note(op: str, dev: str, send: int, reply: str): bool =
    last' = { op: op, dev: dev, send: send, reply: reply }
  action keep_vault = all { named' = named, drift' = drift, busy' = busy, moved' = moved }
  action keep_send = all {
    phase' = phase, result' = result, got' = got, releases' = releases, told' = told,
    refused' = refused, refused_ok' = refused_ok,
  }

  // After a release the helper reports no connection any more.
  action arrive = {
    nondet dev = Set("A", "B").oneOf()
    nondet send = Set(0, 1).oneOf()
    all { result == "", phase == Phase_Waiting, peer == NONE, peer' = { dev: dev, send: send },
      keep_vault, keep_send, note("arrive", dev, send, "") }
  }
  // A connection closes before the helper has reported it.
  action leave = all { result == "", peer != NONE, peer' = NONE, keep_vault, keep_send,
    note("leave", peer.dev, peer.send, "") }

  // Order of the checks as in commit: lock, permission, content.
  val vault = if (busy) Vault_Failed else if (named != "A") Vault_Revoked
    else if (drift) Vault_Changed else Vault_Same
  pure def reply(d: Decision): str =
    if (d == Decision_Release) "release" else if (d == Decision_Stop) "stop" else "refuse"

  // The helper reports the connection and kinko answers: commit, release, content and done
  // are one step, because kinko holds the mutation lock from commit to done.
  action answer = {
    val d = judge(phase, look_at(phase, peer.dev == "A", peer.send == 1).ret, vault).ret
    val after_it = phase_after(phase, d).ret
    all {
      result == "", peer != NONE, phase' = after_it, peer' = NONE, keep_vault,
      result' = if (d == Decision_Stop) "nothing" else result,
      got' = if (d == Decision_Release)
        got.union(Set({ dev: peer.dev, send: peer.send, listed: named, drift: drift, busy: busy })) else got,
      releases' = if (d == Decision_Release) releases + 1 else releases,
      told' = if (d == Decision_Release) told.union(Set(peer.dev)) else told,
      refused' = (refused or d == Decision_Refuse),
      refused_ok' = (refused_ok and (d != Decision_Refuse or releases > 0 or after_it == Phase_Waiting)),
      note("answer", peer.dev, peer.send, reply(d)),
    }
  }

  // Other processes change the vault, each through the mutation lock.
  action edit_vault = all { result == "", not(busy), peer' = peer, keep_send, busy' = busy, any {
    all { named != "", named' = "", drift' = drift, moved' = moved, note("revoke", "", 0, "") },
    all { named == "", named' = "C", drift' = drift, moved' = true, note("allow", "C", 0, "") },
    all { named == "", named' = "A", drift' = drift, moved' = moved, note("allow", "A", 0, "") },
    all { named' = named, drift' = not(drift), moved' = moved, note("edit", "", 0, "") },
  } }
  action lock_vault = all { result == "", peer' = peer, keep_send, named' = named, drift' = drift, moved' = moved,
    busy' = not(busy), note(if (busy) "free" else "block", "", 0, "") }

  action finish = {
    nondet how = Set("confirm", "lost", "timeout").oneOf()
    val e = ending_of(phase, how == "confirm").ret
    all {
      result == "", how != "confirm" or phase == Phase_Spent,
      result' = if (e == Ending_Nothing_Sent) "nothing" else if (e == Ending_Delivered) "delivered" else "unclear",
      phase' = phase, peer' = NONE, got' = got, releases' = releases, told' = told,
      refused' = refused, refused_ok' = refused_ok, keep_vault, note(how, "", 0, ""),
    }
  }

  action step = any { arrive, leave, answer, edit_vault, lock_vault, finish }

  val only_the_device = got.forall(g => g.dev == "A" and g.send == 1)
  val once = releases <= 1
  val listed_and_shown = got.forall(g => g.listed == "A" and not(g.drift) and not(g.busy))
  val refused_learn_nothing = told.subseteq(Set("A"))
  val refusal_keeps_send = refused_ok
  val honest = and {
    result == "nothing" implies releases == 0,
    (result == "delivered" or result == "unclear") implies releases > 0,
  }
  val safe = and { only_the_device, once, listed_and_shown, refused_learn_nothing, refusal_keeps_send, honest }

  // Must be violated.
  val never_delivered = result != "delivered"
  val never_after_refusal = not(refused and result == "delivered")
  val never_unclear = result != "unclear"
  val never_stopped = last.reply != "stop"
  val never_relisted = not(moved and named == "A" and releases == 1)
}
```
