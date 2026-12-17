# Dependency inventory v1

`Ada_Quality.Dependency_Inventory` supplies the TASK-12C-01 producer
contract. Import `dependency_inventory.gpr` with the Ada Quality and
Tomllib projects on the project path. The AUnit crate declares the
sibling Tomllib dependency. The reader uses the TOML 1.0 parser, Ada
Quality's existing direct requirement consistency check and its project
input exclusions and resource bounds.

## Calling the reader

Call `Inspect` once for each canonical production, test, build or tool
crate directory, supplying the role of that manifest. For example, a
separate test crate uses `Inspect (Tests_Root, Test)`. The reader returns
the solved states in crate order, including indirect dependencies.
Compiler and GPRbuild entries have tool scope. The consumer must retain
the manifest context and the exact source identities. A package name or
version alone cannot identify a dependency.

Local sources are mutable. A length-framed SHA-256 binds the canonical
path and each included relative file name, executable mask and complete
file content in lexical order. This intentionally distinguishes two
different checkouts with identical names and versions. Manifest and lock
digests are recorded separately. A Git pin also requires a matching
detached HEAD, a locally resolvable commit object and matching declared
repository and commit when the manifest contains a pin. The working tree
digest remains significant even at the same commit. A Git checkout may
contain local edits. No fetch, checkout or repository update is requested.

A solved release must name the same crate and provide an origin URL and
a SHA-256 or SHA-512 archive digest. If both are present the SHA-512
digest identifies the archive. This is the identity recorded by the
solver. Download and independent validation of installed archive bytes
are outside this read-only contract.

## Refusals and invalidation

Missing or stale direct requirements, unsolved states, unsupported pin
forms, missing files, duplicate resolutions, unsafe links, inconsistent
identities and changes between the two inspections raise `Unavailable`.
Use `Current` immediately before relying on an observation. It returns
false if the full inventory cannot be reproduced. The scans detect
persistent changes and do not lock external checkouts.

Run `tests/dependency_inventory_tests.gpr` for focused AUnit coverage.
Both groups also run under the main test executable. The coverage driver
runs the separate snapshot suite as well to include the reporting
snapshot implementation in the production inventory.
