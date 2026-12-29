# iroh format vectors

The public IDs, point decompression results, normalized relay and socket addresses
came from a standalone Rust program linked with the Darwin arm64 build of
iroh 1.7.0. The program used `SecretKey::from_bytes` with the public fixture
seeds `00..1f` and 32 copies of `09`, and `PublicKey::from_bytes` on the four
encoded test points. kinko adds a small-order check, so successful iroh point
decompression alone does not imply acceptance by kinko.

The program parsed `https://Relay.Example:443/Path` with `RelayUrl` and
`192.0.2.1:4123` and `[2001:db8::7]:65000` with `SocketAddr`. It wrote the
relay and addresses using the helper's byte layout. Python's standard-library
JSON, struct, Base32, Base64, and SHA-256 functions generated the kinko-layer
encodings independently of Odin.

- `points.txt` holds the two public IDs and the point decompression cases.
- `ready.bin` holds consecutive version-1 hello and ready frames.
- `ticket.bin` and `ticket.txt` describe the same contact with send ID `20..3f`.
- `state.json` is a canonical state with the first device key and the second ID
  allowed as `laptop`.
- `payload.bin` holds one shared entry and one logical-path entry, including a
  UTF-8 and NUL-containing synthetic value.

No network endpoints were contacted to generate these files.
