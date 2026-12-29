# Design References

This directory contains reference materials for system design and implementation.

## External References

| Name | URL | Description |
|------|-----|-------------|
| Go Documentation | https://go.dev/doc/ | Official Go documentation |
| Effective Go | https://go.dev/doc/effective_go | Go best practices and idioms |
| Standard Go Project Layout | https://github.com/golang-standards/project-layout | Standard project structure conventions |
| Argon2 (RFC 9106) | https://www.rfc-editor.org/rfc/rfc9106 | Password hashing and key derivation guidance |
| libsodium Secretbox / AEAD Guidance | https://doc.libsodium.org/secret-key_cryptography/aead | Practical AEAD cryptography reference |
| HashiCorp Vault Concepts | https://developer.hashicorp.com/vault/docs/concepts | Secret lifecycle and threat-model design ideas |
| Bitwarden Security Whitepaper | https://bitwarden.com/help/bitwarden-security-white-paper/ | Client-side encryption and key handling reference |
| 1Password Security Design | https://support.1password.com/1password-security/ | Security architecture reference for local+sync vault models |
| gocryptfs | https://nuetzlich.net/gocryptfs/ | Linux encrypted overlay filesystem backend candidate |
| hdiutil manual | https://keith.github.io/xcode-man-pages/hdiutil.1.html | macOS disk image creation, attach, and detach backend reference |
| Apple Disk Utility disk images | https://support.apple.com/guide/disk-utility/create-a-disk-image-dskutl11888/mac | macOS encrypted disk image user-facing behavior reference |
| Cryptomator | https://cryptomator.org/ | Comparable encrypted folder vault product |
| VeraCrypt | https://veracrypt.io/ | Comparable encrypted volume/container product |
| Bitwarden Secrets Manager CLI | https://bitwarden.com/help/secrets-manager-cli/ | `bws` auth, secret/project syntax, config files, profiles, server settings, and encrypted state |
| Bitwarden Secrets Manager SDK repository | https://github.com/bitwarden/sdk-sm | Official SDK/CLI source and language-binding architecture |
| Bitwarden Go SDK v2 | https://github.com/bitwarden/sdk-go/tree/v2.1.0 | Inspected in-process Go API, CGO target requirements, CRUD request shapes, and lack of revision preconditions |
| Bitwarden SDK license | https://github.com/bitwarden/sdk-go/blob/v2.1.0/LICENSE.txt | Restrictive redistribution/use terms that gate any SDK-enabled kinko artifact |
| Bitwarden Secrets Manager Overview | https://bitwarden.com/help/secrets-manager-overview/ | Concepts: organizations, projects, machine accounts, access tokens |
| Bitwarden Access Tokens | https://bitwarden.com/help/access-tokens/ | Machine-account access token format, scoping, and rotation |
| Bitwarden Machine Accounts | https://bitwarden.com/help/machine-accounts/ | Project assignment and read versus read/write permission model |
| iroh | https://github.com/n0-computer/iroh | Peer-to-peer connections of the helper program `kinko-iroh` |
| Cargo configuration | https://doc.rust-lang.org/cargo/reference/config.html | Offline and isolated builds of the helper program |

## Reference Documents

Reference documents should be organized by topic:

```text
references/
├── README.md              # This index file
├── golang/                # Go patterns and practices
└── <topic>/               # Other topic-specific references
```

## Adding References

When adding new reference materials:

1. Create a topic directory if it does not exist.
2. Add reference documents with clear naming.
3. Update this README.md with the reference entry.
