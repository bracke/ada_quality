# Assessment operation domain v1

TASK-12A-01 defines `Ada_Quality.Assessment_Operations`, the producer-owned request identities and lifecycle rules
for durable assessments. Persistence, execution and CLI publication use this domain through their separate gates.
The domain itself performs no registry changes, assessment execution, publication or authorization.

A request binds the exact caller operation ID, database identity, registered project ID and canonical path,
evidence scope, source, policy, toolchain, dependencies, resolved execution profile and logical attempt.
The profile fingerprint must identify the complete resolved check plan, execution limits and tool configuration.
Services must verify these authoritative bindings before execution and publication; structural validation does not
establish that a caller's fingerprints match the actual project or configuration.

Candidate requests additionally require an immutable candidate identity and explicit SHA-256 manifest digest.
Registered-source requests reject both candidate fields. Authoritative source and other owner fingerprints remain
opaque identities and retain their original algorithms. Absent identities and unvalidated results cannot represent
success. Unsupported versions, unknown scope/state spellings, malformed paths and oversized inputs fail closed.

## Canonical request encoding

Every frame contains an unsigned eight-byte big-endian byte length followed by exactly that many bytes.
The first frame is `ada-quality-assessment-operation-v1`. Subsequent frames alternate these field names and values:

```text
version, operation, database, project, project_path, scope, scope_identity,
candidate_manifest_sha256, source_fingerprint, policy_fingerprint,
toolchain_fingerprint, dependency_fingerprint, profile_fingerprint, attempt_identity
```

Version and project use unsigned decimal without leading zeroes. Scope is exactly `registered` or `candidate`.
UTF-8 path bytes and opaque fingerprint bytes are preserved without trimming, case folding or Unicode normalization.
Empty optional values still have explicit zero-length frames. CryptoLib computes the SHA-256 request digest.
Reusing a caller operation ID with different canonical request bytes is a conflict for the persistence layer.

## Lifecycle and ownership

| Existing state | Permitted next states |
| --- | --- |
| prepared | running, cancelled |
| running | completed, failed, interrupted, cancelled |
| interrupted | recovering, cancelled |
| recovering | running, completed, failed, interrupted, cancelled |
| completed, failed, cancelled | none |

Recovery reconciles the original allocated assessment under a fresh fence before execution can resume. A completed
or failed assessment found during reconciliation can publish its bound terminal result directly from `recovering`.
An exact terminal replay resolves the existing outcome rather than performing another transition. Recovery must
retain the operation, allocated assessment and logical attempt identities. Ownership generations increase without
wrapping; zero and stale generations cannot publish. The authoritative storage service must also enforce lease
expiry, atomic claims, immutable requests, exact evidence binding and fenced terminal publication.

AUnit checks complete and missing bindings, byte bounds, malformed UTF-8, strict scope/state parsing, all lifecycle
edges, fence exhaustion, and exact framing. An independent SHA-256 tool verifies the digest of independently decoded
canonical bytes. These domain checks do not substitute for the persistence, recovery or production qualification gates.

## Durable preparation

`Ada_Quality.Storage.Operations.Prepare` implements the preparation boundary of TASK-12A-02 for registered source.
It requires the authoritative schema-7 database UUID and an enabled registered project at the exact requested path.
One transaction commits the immutable request, allocated assessment and initial assessment/operation events. No
external work runs inside that transaction. `Lookup` resolves the same database/caller identity after restart or a
lost response; exact replay returns its original run, including after the project is disabled. Different request
contents conflict before allocation. A missing lookup has `Found=False` and `Run_Id=0`.

The lookup key hashes three eight-byte length frames: `ada-quality-assessment-idempotency-v1`, the database UUID,
and the caller operation ID. It deliberately excludes the other immutable request fields: their separate request
digest detects conflicting reuse of the same caller identity. Stored request fields use a complete canonical
versioned encoding; missing, duplicate, reordered, unknown or invalid fields are compatibility errors.

Preparation currently supports only `prepared`, with fence zero. It provides no execution, lease claim, terminal
publication, or candidate-source service. Legacy assessment lifecycle calls cannot publish or interrupt these
allocated runs, and legacy recovery leaves them for their operation executor. A busy handle raises `Operation_Busy`;
controlled finalization releases its guard if a caller is aborted while waiting for a database transaction. AUnit
checks atomic commit failure, restart/replay, concurrent callers, task abort, journal corruption, migration rollback,
disabled projects, legacy ownership boundaries and identity-preserving backup/restore. Cross-database merge refuses
operation-bearing sources or targets rather than losing their journal or rebinding their database identity.
