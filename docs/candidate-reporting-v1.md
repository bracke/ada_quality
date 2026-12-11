# Candidate reporting API

`Reporting.Candidates` is the explicit read-only view of isolated candidate evidence. It uses the same validated,
snapshot-consistent reporting session as registered reports and never opens a writable database or invokes tools.
`Runs` lists candidate allocations separately. The ordinary `Reporting.Runs`, registered history, comparisons,
aliases and current/latest selection continue to exclude them.

`Read` requires a completed candidate run, the exact expected native identity and a present matching AQ manifest
digest. It returns the complete original `Assessment_Request`, its canonical request SHA-256 and all measurement
evidence. The request is decoded from the operation definitions validated against the allocation, journal and
terminal evidence in that same snapshot. No native identity is reconstructed from a run number or source hash.
Missing, registered, unfinished and mismatched subjects are reporting errors; unsupported or corrupt storage is
rejected while opening the snapshot. Closing the session discards the candidate bindings with the other evidence.

The contract changes neither logical schema 8 nor any persisted row or request encoding. Existing explicit
`Read_Assessment` values retain their candidate marker, while the separate candidate API additionally preserves
the full provenance needed by a candidate-aware consumer. Legacy renderers continue to refuse candidate values.
A passing candidate describes its own source alone and cannot certify the unchanged registered project.
