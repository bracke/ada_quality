# Read-only project discovery

`ada-quality --database REGISTRY project discover ROOT --format json` reads the existing authoritative project
registry through the immutable reporting snapshot. It uses the existing bounded discovery walk and returns the
unchanged version-one `project-discovery` contract. Found projects are not registered automatically, and disabled
project eligibility remains owned by the registry.

A missing registry, unsupported schema, corrupt evidence or conflicting writer is a refusal. Discovery without
`--add` never creates, migrates or recovers a database. Initialize or migrate state through an explicit owner
operation before discovery. `project discover ROOT --add` and `project sync ROOT` retain their existing writable
registration authority; this read-only path does not grant it.

The permanent `DISCOVERY_READONLY_TEST` covers missing-registry refusal without file creation, successful existing
registry discovery, exact database-byte preservation, disabled eligibility, no implicit registration and refusal of
an older schema without migration. No fixture establishes production project or remediation credit.

Automated consumers should request `project discover ROOT --read-only --format json`. This explicit flag is a
supported nonmutating contract: producers that do not support it reject the option before opening any store.
Consumers must not retry without the flag. Combining `--read-only` with `--add` is rejected before registration,
creation or migration; ordinary explicit `--add` and synchronization retain their existing authority.
