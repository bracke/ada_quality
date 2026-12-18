# Reproducibility

Stable project IDs are processed in sorted order and one at a time. Source inventories and database queries are
sorted. Generated Alire workspace state, including ignored `alire/alire.lock` files and a runner-local
`alire_install` tool directory, is excluded from source identity; the tracked release manifest remains included and
DEP-03 measures resolved-dependency consistency independently. Policy and toolchain fingerprints define comparison
compatibility. The toolchain fingerprint hashes the normalized `GNATLS <version>` banner, so transient Alire
workspace synchronization diagnostics and platform line endings cannot split otherwise compatible assessments.
Tool output is bounded and digested independently as execution evidence.
TST-04 snapshots the staged project after the test build, restores that same baseline before the second execution,
and requires both executions to have equal normalized output and equal project-state fingerprints. Only
lines whose normalized text begins with an elapsed-time, duration, timestamp, or `time:` presentation label are
omitted from output comparison; assertions that merely mention those words remain exact. The state fingerprint
combines source files with conventional `bin`, `obj`, coverage, library, and proof artifact trees, so runtime
artifact changes are visible. Artifact files are hashed as a stream, so large executables count only toward the
1 GiB aggregate artifact limit. Source fingerprints stream 16 KiB chunks and allow 256 MiB per file and
4 GiB per source tree, matching the staging byte ceilings. When the
artifacts cannot be fingerprinted within those limits, TST-04 is blocked with the reason and the assessment
continues. Tree fingerprints hash a version marker and length-framed kind, relative-path, and content records, so
neither filename/content boundaries nor embedded delimiter bytes can alias another tree. JSON member order is
deterministic.
