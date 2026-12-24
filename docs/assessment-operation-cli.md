# Assessment operation CLI v1

`assessment-operation` is the machine interface for registered-source assessment operations. Every document names
`assessment-operation-v1`, schema version 1 and its request/response kind. Receipts also identify the command and
caller operation. Candidate execution is explicitly unavailable. Legacy `check` and assessment reporting remain
supported.

## Commands

```text
ada-quality assessment-operation capabilities
ada-quality assessment-operation request --project ID --operation ID --attempt ID --database DB --policy POLICY
ada-quality assessment-operation start --request FILE --worker ID --database DB --policy POLICY
ada-quality assessment-operation status --operation ID --database DB
ada-quality assessment-operation recover --operation ID --worker ID --database DB --policy POLICY
ada-quality assessment-operation cancel --operation ID --worker ID --fence TOKEN --reason TEXT --database DB
```

Output is JSON by default; `--json` and `--format json` are accepted. Success documents go to stdout or `--output FILE`;
command-bound error documents go to stderr. `capabilities` opens no database. Other commands require an existing,
integrity-valid schema-8 database. Their read-only preflight refuses older/newer schemas without migrating or creating
a database. Use the existing database administration commands to perform supported upgrades explicitly.

`request` derives every binding through the producer's public APIs without allocating an assessment. The same API
is available as `Operation_Execution.Bind_Request`; `Operation_Protocol.Render_Request` encodes its result. Clients
must not reimplement dependency/profile fingerprints. An example sequence is:

```text
ada-quality assessment-operation request --project 1 --operation qm:assessment:1 --attempt cycle:1 \
  --database quality.db --policy quality-policy.toml --output /tmp/qm-assessment-request.json
ada-quality assessment-operation start --request /tmp/qm-assessment-request.json --worker qm:worker:1 \
  --database quality.db --policy quality-policy.toml
```

Keep request/output files outside the assessed source tree, or in its excluded private artifact directory. Writing a
new ordinary file inside the source tree after request binding changes the source identity and correctly invalidates
the request. `--profile NAME` selects the same effective policy overlay supported by legacy checks.

For a registered assessment, the worker copies the project, local pins, lockfiles and supported coverage
evidence into a private reference tree. It checks the captured source and dependency fingerprints against the
request before measurement and again before publication. The digest uses registered paths so a random scratch
directory cannot change the identity. The build directory shares dependency files with the private reference
using hard links where available. This saves space while keeping the checkout isolated. In-place changes to
shared inputs fail final verification. The assessed project, lockfiles and coverage reports get separate copies. Git
cleanliness, when required, still refers to the registered checkout. Both trees are cleaned up on return.

A live edit after capture does not invalidate the measured snapshot. A completed receipt describes the inputs
in its request, and says nothing about later edits. Consumers needing current results must compare the request
with current inputs. Recovery that needs to capture the tree again still requires matching inputs. Candidate
assessments retain their separate ownership and currency checks.

`start` validates the complete immutable request before opening the database or allocating work. Exact replay returns
the original terminal operation/run; conflicting contents are rejected. `recover` reads the original request from
authoritative persistence, refuses live ownership, and reconciles expired/interrupted work under a fresh fence.
It never invents a new logical attempt or run. `cancel` requires the exact retained fence and a present worker;
prepared cancellation uses fence zero. Terminal cancellation replay returns the original terminal disposition.

Registered and candidate assessments release the database file lock during the external checks.
The operation keeps its durable fence. Lookups use shared sessions, and a heartbeat opens a short
writer session to renew the lease. Publication reopens the existing store, verifies its identity,
refreshes identifier counters and checks the project and worker fence again. Reopening never creates
or migrates a replacement database. A competing command can still see contention during a transaction.
It must respect its existing retry budget. No command bypasses the store lock.

## Strict documents and classification

Request envelopes require `schema_version`, `contract`, `kind` and a fourteen-field `request`. Every source, policy,
selected-toolchain, dependency, complete-profile and attempt binding is mandatory. The request input bound is 16,384
UTF-8 bytes, with bounded nesting. Duplicate members, unknown members, wrong types, unknown scope/state/version values,
missing evidence and noncanonical identity spellings are rejected. The owner's legacy policy image retains its exact
leading blank. A known candidate-domain request can be represented structurally, but the service refuses its execution.

Found receipts contain the complete request, request SHA-256, authoritative run, state, terminal flag, fence, worker
and lease deadline. Missing lookups say `found=false` and `classification=absent`, with no invented request/run evidence.
Unsigned 64-bit fences and millisecond deadlines use canonical decimal strings to preserve every bit. Empty worker and
deadline `"0"` identify unowned states. `completed` means the assessment contract executed; indicator compliance and
missing evidence must be inspected through the authoritative assessment report. There is no implicit quality-pass
claim.

| Exit | Meaning |
| --- | --- |
| 0 | Delivered a successful protocol response; inspect its explicit lifecycle/classification |
| 2 | Invalid request/options or response-output destination |
| 3 | Busy/lost ownership, execution error, or a start/recover result whose durable state is failed |
| 4 | Unsupported contract/schema, identity conflict, missing recovery/cancellation operation, or storage fault |

Classification is independent of exit status. A failed response delivery can follow a committed assessment; retrying
the same immutable request resolves that assessment rather than executing again. Unknown or incomplete responses are
compatibility failures for consumers and must never be treated as automatic success or model-strategy evidence.

The shipped schemas are `assessment-operation-request.schema.json`, `assessment-operation-capabilities.schema.json`,
`assessment-operation.schema.json` and `assessment-operation-error.schema.json`. Semantic domain validation additionally
enforces exact canonical paths, unsigned ranges and byte bounds. TASK-12A-04 qualification, the compatible producer
revision and owner gate receipts are recorded in Quality Manager's Phase 12 implementation status.
