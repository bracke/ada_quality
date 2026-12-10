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
The legacy policy owner's canonical unsigned-decimal Ada `'Image` includes one leading blank; that exact format is
accepted and preserved. Noncanonical numeric images, controls and arbitrary whitespace remain invalid bindings.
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
It requires the authoritative database UUID and an enabled registered project at the exact requested path.
One transaction commits the immutable request, allocated assessment and initial assessment/operation events. No
external work runs inside that transaction. `Lookup` resolves the same database/caller identity after restart or a
lost response; exact replay returns its original run, including after the project is disabled. Different request
contents conflict before allocation. A missing lookup has `Found=False` and `Run_Id=0`.

The lookup key hashes three eight-byte length frames: `ada-quality-assessment-idempotency-v1`, the database UUID,
and the caller operation ID. It deliberately excludes the other immutable request fields: their separate request
digest detects conflicting reuse of the same caller identity. Stored request fields use a complete canonical
versioned encoding; missing, duplicate, reordered, unknown or invalid fields are compatibility errors.

Preparation creates `prepared`, with fence zero. It supplies no quality result or candidate-source service.
Legacy assessment lifecycle calls cannot publish or interrupt these
allocated runs, and legacy recovery leaves them for their operation executor. A busy handle raises `Operation_Busy`;
controlled finalization releases its guard if a caller is aborted while waiting for a database transaction. AUnit
checks atomic commit failure, restart/replay, concurrent callers, task abort, journal corruption, migration rollback,
disabled projects, legacy ownership boundaries and identity-preserving backup/restore. Cross-database merge refuses
operation-bearing sources or targets rather than losing their journal or rebinding their database identity.

## Execution and reconciliation (TASK-12A-03)

The execution contract uses schema 8. `Storage.Operations` commits short, guarded transactions for
claim, renewal, recovery, interruption, cancellation, failure and terminal publication. Lease durations are 1–3,600
seconds and use producer-sampled Unix UTC milliseconds. A live lease refuses another claim, including a duplicate
claim by the same worker. Renewal requires the current worker and nonzero fence and extends its deadline without
changing the fence. At expiry, takeover appends `interrupted` followed by `recovering` with a strictly larger fence.
The recovery owner resumes the original run; terminal replay returns the original outcome without executing again.
Clock regression, expiry at the exact deadline, stale fences and unknown journal formats refuse publication.

Each new event binds its predecessor SHA-256, operation, run, immutable request digest, worker, fence, timestamp,
deadline, reason and terminal evidence digest. The allocation retains a redundant canonical head. Writable lookup,
integrity checks and read-only reporting independently replay the complete journal and compare it with that head.
Missing tails, orphaned allocations, duplicate identities and changed terminal evidence are corruption. Evidence
hashing binds the exact persisted run and its result, measurement, finding, execution and legacy event rows, sorted
by table and row identity, under a separate length-framed SHA-256 domain. Later alias events are separately validated
append-only labels, excluded from terminal assessment evidence. Publication writes all evidence and its
terminal operation event in one transaction using the existing assessment publisher.

`Operation_Execution.Bind_Request` derives current identities from the registry and owner APIs.
`Operation_Inputs.Dependencies` inspects the staging engine's same recursive local-pin graph, binds each original
crate path, exact manifest and solved lock bytes, and source fingerprint, and refuses inconsistent dependency
evidence. The full profile binds all indicators, coverage-enabled execution, policy limits, clean-process
environment fields and available tool paths and executable SHA-256 digests. Missing optional tools remain explicit
profile inputs; the existing assessor determines their applicable blocked results.

`Operation_Execution.Execute` prepares or adopts the original request, claims ownership, checks the active registry
and every immutable execution binding, and calls the existing `Checks.Assess` engine outside database transactions.
An Ada heartbeat renews the lease during work. The executor checks bindings again, joins the heartbeat, and publishes
only under a still-live fence. Binding drift or an exception retains a failed disposition; loss of ownership cannot
publish. Completed describes execution of the assessment contract, independently of its indicator compliance.
Candidate execution and the operation CLI remain separate dependent tasks. Qualification receipts and their current
state are recorded in Quality Manager's Phase 12 implementation status.
