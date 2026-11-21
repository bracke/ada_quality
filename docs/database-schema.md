# Database schema

Schema version 6 contains exactly eight logical tables. Its metadata row binds the store to one canonical non-nil
UUID that remains stable across reopen, relocation, and faithful backup. The normalized typed row envelope has an integer key and
parent key plus kind, state, payload, and active fields; domain-specific mapping code encodes and decodes each
logical table. Measurement kind/value and assessment source/policy/toolchain fields are retained explicitly. New
assessment rows record UTC start and finish timestamps and identify lossless, escaped child evidence. Queries sort
by stable IDs. Completed-run aliases use validated append-only event rows.
