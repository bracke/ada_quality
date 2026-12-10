# Database migrations

New databases are version 7. Opening version 1 scans legacy assessment rows and converts legacy `source|policy`
payloads into named source/policy/toolchain fields. Versions 1 through 6 then advance to version 7 atomically.
Existing measurement payloads remain byte-identical. Bare measurement states produced by early schema-3 builds are
normalized to their explicit legacy `indicator_version=1;method_version=1` semantic identity in the migration
transaction; already-versioned states are unchanged. Delimiter-based finding identities from early lossless schema-3
evidence are converted from their canonical structured payload to the unambiguous length-framed v2 form. Newly
published runs record timestamps and use lossless escaped child payloads.
Version 4 adds validated append-only alias events without changing the eight-table layout. A migration commit fault
leaves the prior version intact for retry. Version 5 converts raw project paths to canonical path-and-tag payloads;
existing projects receive an empty tag set. Version 6 generates a canonical non-nil database UUID in the same
transaction that advances schema metadata. The UUID is stable across reopening, relocation, and physical backup
restoration; read-only reporting validates but never creates or repairs it. Unknown versions fail closed.
Version 7 transactionally registers `assessment_operations` and `assessment_operation_events` together with the
metadata update. A schema-6 database retains its UUID and every existing row byte; a failed migration retains its
original eight-table catalog and metadata. No prepared operation is inferred from historical assessment rows.
