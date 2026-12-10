# Release readiness

Release gates are `alr build --validation -- -f`, `alr test`, `alr exec -- ./bin/coverage`, GNATdoc generation, and
`./bin/check_all`. The coverage driver is the exact >=90% gate. The standard checker independently requires all
AQ-000 through AQ-008 records, every published JSON schema, exactly 33 indicators, the coverage artifact, and a passing
49-case AUnit binary. Keeping these gates
separate allows a failed coverage artifact to be replaced by a fresh measurement.

The crate is ready for AQ-009 independent review when `phase-8-verification.md` records all gates passing. No
critical/high AQ-008 audit defect is open.

Known non-blocking limitations:

- this exported workspace has no Git metadata, so its checked-in policy disables the optional Git gate while REL-04
  still requires the source fingerprint to remain unchanged; Git-backed deployments may enable the stronger gate;
- schema version 7 has atomic version-1 through version-6 migrations, preserves the durable database UUID, and tests
  migration-commit rollback and retry; unknown versions
  fail closed;
- PRF-01 is not applicable to Ada Quality itself because its sources do not declare `SPARK_Mode`;
- AQ-000 through AQ-007 reports are current reconstruction records, explicitly not fabricated historical logs;
- the release manifest contains no local workspace pins; deterministic development links remain in Alire's generated
  workspace lock and are staged recursively without weakening DEP-02. CI recreates those links from sibling checkouts.

AQ-009 must remain read-only and independently confirm requirement coverage, database safety, CLI/JSON behavior,
and release evidence.
