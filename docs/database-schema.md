# Database schema

Schema version 7 contains exactly ten logical tables. Its metadata row binds the store to one canonical non-nil
UUID that remains stable across reopen, relocation, and faithful backup. The normalized typed row envelope has an integer key and
parent key plus kind, state, payload, and active fields; domain-specific mapping code encodes and decodes each
logical table. Measurement kind/value and assessment source/policy/toolchain fields are retained explicitly. New
assessment rows record UTC start and finish timestamps and identify lossless, escaped child evidence. Queries sort
by stable IDs. Completed-run aliases use validated append-only event rows.

`assessment_operations` stores immutable, canonically encoded requests and their exact request and database/caller
SHA-256 identities. `assessment_operation_events` stores a separate append-only operation journal. Preparation
allocates the operation, assessment run and both initial events in one transaction. Exact replay returns that run;
conflicting contents do not allocate another run. Prepared operations are unowned and carry fencing generation zero.
Legacy publication, interruption and recovery cannot take ownership of these runs. Execution and fenced publication
require their separately qualified service; preparation alone provides no quality result or candidate capability.

Schema creation and migration register the additional tables inside the metadata transaction. A failed migration
rolls back both table registration and metadata. Migration from schema 6 preserves its database UUID and all existing
row identities and evidence; schemas 1–5 receive the original normalization and UUID migration. Unknown versions or
table inventories fail closed. Read-only reporting accepts schema 7 and never migrates a database. Operation-bearing
databases require identity-preserving backup/restore; cross-database merge refuses to discard their operation journal.
