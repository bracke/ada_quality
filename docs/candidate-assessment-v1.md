# Candidate assessment API

This contract measures immutable native candidates in an explicitly separate assessment scope. Model Runner owns
candidate execution, export and provenance. Ada Quality owns measurements, inherited assessment policy, fenced
execution and publication. A completed measurement run does not mean that quality requirements passed, and does
not authorize integration or completion of a native task.

The producer prerequisite is Model Runner's `native-candidate-v1` contract. The explicit executable supplied to
`Candidate_Sources.Resolve` must be a qualified producer. Resolution uses its read-only `work capabilities`,
`work candidate-status` and `work inspect` JSON APIs through the existing bounded process executor. Unsupported
versions, duplicate keys, missing fields, stale original source, another execution generation, changed workspace,
unsafe paths and changed immutable bytes are errors. No native private records are opened by the consumer.

The capability decoder accepts the declared `qualified_integration_contract` versions 1 and 2, and
`qualified_recovery_contract` version 1, with recovery requiring integration. Native integration v2
adds an original-source binding to its separate authority request; immutable candidate export remains
`native-candidate-v1`. Candidate assessment does not consume an integration request or mint a permit. It continues to
refuse undeclared fields, unsupported versions, wrong types and duplicate keys. These capabilities do
not grant assessment or integration authority.

The native `.model_runner` directory is owner-controlled runtime metadata, excluded from portable
registered source identity and assessment staging. Its task records, workspaces and candidate copies
cannot make the registered source appear to change. Other hidden authored inputs remain measured.
Changing this selection requires a fresh registered assessment and plan; retained assessment and plan
identities are never rewritten. Native execution and configuration identities remain independently
bound by the candidate contract.

`Candidate_Sources.View` is private. Its native identity, AQ source fingerprint, AQ manifest digest and producer
fingerprint have different meanings. The manifest digest length-frames the canonical registered and exported
paths, all seventeen native metadata fields and every sorted file descriptor in the
`ada-quality-native-candidate-manifest-v1` SHA-256 domain. The producer binding includes the explicit executable
path and SHA-256 of its bytes. AQ does not reconstruct the native candidate identity or substitute its source
fingerprint for a native SHA-256 identity.

Use `Operation_Execution.Bind_Candidate_Request` with the enabled registered project and its trusted effective
policy. The policy argument has the same trust boundary as registered assessment: the host derives it from the
registered configuration. Candidate files never select a weaker policy. The complete request binds the native
identity, immutable manifest, candidate source, policy, toolchain, recursive solved dependencies, full execution
profile and native producer. `Execute_Candidate` uses the ordinary operation allocation, fenced lease, heartbeat,
recovery and atomic terminal publication path. Exact terminal replay retains the original run and fence.
`Execute` continues to accept registered-source requests only.
The storage capability likewise separates `Prepare_Candidate` from registered-only `Prepare`; existing registered
callers continue to refuse candidate allocation through their original API.

Candidate staging copies only the owner-declared files into a private workspace. Local pins retain their original
registered path context; candidate manifests and sources overlay that context, while the registered solved locks
remain required evidence. Staging and dependency binding use the existing recursive pin traversal. All declared
bytes and executable bits are verified before tools execute. Afterwards authored inputs retain their bindings;
the existing generated-file policy allows Alire to regenerate its configuration. Tools execute in staging, and
the immutable export and registered source are rechecked before publication.

Candidate allocations use the versioned `candidate-assessment-v1` row kind and the existing schema-8 operation
request and journal. Every candidate row must have a canonical operation head and matching immutable candidate
request. Registered row kinds, payload bytes and request encodings remain unchanged. Candidate rows cannot be
published through legacy assessment publication, aliased as registered assessments, recovered by legacy recovery,
or included in registered history, latest selection and comparisons. Explicit run reads retain the typed
`Reporting.Run_Record.Candidate_Source` marker; the durable receipt retains the full candidate request. Legacy
JSON, HTML, SARIF and JUnit assessment rendering refuses candidate values rather than erasing their scope.

The six-action registered CLI continues to advertise `candidate_source=false`. This API addition does not advertise
a candidate CLI, migrate the schema, activate a production campaign or qualify its own implementation. Protocol
fault fixtures exercise refusal paths and do not replace integration with the qualified native producer or the
required real-model evidence.
