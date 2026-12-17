# Assessment state snapshot quiescence, version 1

`Ada_Quality.Reporting.Snapshots` provides an owner-held, noncopyable guard over an
existing assessment database. `Hold` requires the exact persistent UUID obtained
from validated owner discovery. It retains a shared database process lock before
loading and validating the reporting snapshot. Writable opens are excluded until
`Release` or scope finalization, including when another process requests a writer.
Independent read-only reporting remains available.

The guard exposes the authoritative UUID, persistent schema, database commit
generation, opaque reporting snapshot identity, and absolute carrier location.
The reporting identity retains its `fnv1a64:` domain; it is not a SHA-256 manifest
digest or a substitute for the persistent UUID. Descriptor queries return empty
or zero values after release, and `Ready` becomes false. Release is idempotent.

Missing state, missing or mismatched identities, unsupported schemas, corrupt
state and a pending WAL are refused without creation, migration, recovery or
changes to authoritative files. A failed acquisition releases its process hold.
The producer validates operation journals before deriving external-work status.
Legacy running assessments and running, interrupted or recovering managed
operations prevent quiescence. Prepared operations have not launched external
work; reconciled terminal operations retain their historical outcomes while
permitting a stable snapshot. A legacy interrupted run records ended execution.

An ordinary `Reporting.Session` keeps its existing immutable-snapshot behavior:
it closes the database before returning. Coordinated collection must retain the
separate guard for the complete collection interval and acquire every required
owner guard before collecting state. A guard does not publish a recovery point,
complete an assessment, grant production authority, or start a scheduled-day
qualification window. Full backup closure and atomic publication remain the
coordinated backup contracts.

Permanent AUnit cases use disposable stores and actual separate probe processes.
They cover writer exclusion in both directions, concurrent readers, failure and
scope cleanup, identity/schema/WAL refusal, byte preservation, and prepared,
running, interrupted, recovering and cancelled operation histories. These fixtures
provide no production project, remediation, availability or scheduled-day credit.
