with Ada.Streams;
with Ada.Strings.Unbounded;
with Interfaces;

--  Versioned identities and pure lifecycle rules for durable assessment requests.
package Ada_Quality.Assessment_Operations is
   --  Typed immutable request bindings and lifecycle rules for durable assessments.
   Contract_Version : constant Positive := 1;
   --  Version of the canonical request encoding and domain contract.
   Canonical_Domain : constant String := "ada-quality-assessment-operation-v1";
   --  Exact domain separator framed before every version-1 request.
   Maximum_Operation_Id_Bytes : constant Positive := 128;
   --  Maximum caller identity length in bytes.
   Maximum_Binding_Bytes : constant Positive := 512;
   --  Maximum authoritative opaque fingerprint length in bytes.
   Maximum_Project_Path_Bytes : constant Positive := 4_096;
   --  Maximum canonical registered-project path length in bytes.

   type Operation_Id is private;
   --  Immutable caller identity; its default value is absent.
   type Worker_Id is private;
   --  Lease-holder identity, distinct from the caller-owned operation identity.
   type Lease_Instant is new Interfaces.Unsigned_64;
   --  UTC milliseconds since the Unix epoch; zero denotes no leased instant.
   type Request_Digest is private;
   --  SHA-256 of the canonical, length-framed request; its default value is absent.
   type Manifest_Digest is private;
   --  Explicit SHA-256 candidate-manifest identity, distinct from a request digest.
   type Project_Id is new Natural;
   --  Registered project identity; zero denotes missing input.
   type Fencing_Token is new Interfaces.Unsigned_64;
   --  Monotonically increasing ownership generation; zero never owns an operation.

   function Parse_Worker_Id (Text : String; Value : out Worker_Id) return Boolean;
   --  Parse a bounded worker identity with the same spelling rules as caller identities.
   --  @param Text Exact worker spelling.
   --  @param Value Present identity, or absent on failure.
   --  @return Whether Text is a supported worker identity.
   function Is_Present (Value : Worker_Id) return Boolean;
   --  Test whether a worker identity is present.
   --  @param Value Worker identity.
   --  @return Whether it has a spelling.
   function Image (Value : Worker_Id) return String;
   --  Encode a present worker identity; absence raises Invalid_Request.
   --  @param Value Present worker.
   --  @return Exact original spelling.

   function Parse_Operation_Id (Text : String; Value : out Operation_Id) return Boolean;
   --  Parse an exact ASCII caller token without case folding or trimming.
   --  @param Text One to 128 letters, digits, dots, colons, hyphens or underscores.
   --  @param Value Parsed identity, or an absent identity on failure.
   --  @return True only for a complete valid identity.
   function Parse_Request_Digest (Text : String; Value : out Request_Digest) return Boolean;
   --  Parse a canonical request digest.
   --  @param Text Exactly 64 lowercase hexadecimal characters.
   --  @param Value Parsed digest, or an absent digest on failure.
   --  @return True only for a complete SHA-256 spelling.
   function Parse_Manifest_Digest (Text : String; Value : out Manifest_Digest) return Boolean;
   --  Parse an explicit candidate-manifest SHA-256 identity.
   --  @param Text Exactly 64 lowercase hexadecimal characters.
   --  @param Value Parsed digest, or an absent digest on failure.
   --  @return True only for a complete SHA-256 spelling.

   function Is_Present (Value : Operation_Id) return Boolean;
   --  Test whether a caller identity was supplied.
   --  @param Value Caller identity to inspect.
   --  @return Whether it was successfully parsed.
   function Is_Present (Value : Request_Digest) return Boolean;
   --  Test whether a request digest was supplied or computed.
   --  @param Value Request digest to inspect.
   --  @return Whether it was parsed or computed.
   function Is_Present (Value : Manifest_Digest) return Boolean;
   --  Test whether a candidate-manifest digest was supplied.
   --  @param Value Manifest digest to inspect.
   --  @return Whether it was successfully parsed.

   Invalid_Request : exception;
   --  Raised when absent identities or invalid requests are encoded.
   function Image (Value : Operation_Id) return String;
   --  Encode a present caller identity without transformation.
   --  @param Value Present caller identity.
   --  @return Its exact bytes; raises Invalid_Request when absent.
   function Image (Value : Request_Digest) return String;
   --  Encode a present request digest in canonical hexadecimal.
   --  @param Value Present request digest.
   --  @return Its canonical hexadecimal spelling; raises Invalid_Request when absent.
   function Image (Value : Manifest_Digest) return String;
   --  Encode a present candidate-manifest digest in canonical hexadecimal.
   --  @param Value Present manifest digest.
   --  @return Its canonical hexadecimal spelling; raises Invalid_Request when absent.

   type Assessment_Scope is (Registered_Source, Candidate_Source);
   --  Evidence namespace selected by the request.
   --  @enum Registered_Source Authoritative registered-source assessment.
   --  @enum Candidate_Source Isolated immutable candidate assessment.

   type Operation_State is (Prepared, Running, Interrupted, Recovering, Completed, Failed, Cancelled);
   --  Durable operation state, independent of quality compliance.
   --  @enum Prepared Operation and assessment identity have been allocated atomically.
   --  @enum Running A fenced worker owns execution.
   --  @enum Interrupted Ownership ended before terminal publication.
   --  @enum Recovering A new fenced owner reconciles the existing assessment before any execution resumes.
   --  @enum Completed Complete assessment evidence was published.
   --  @enum Failed Execution or publication ended unsuccessfully.
   --  @enum Cancelled Cancellation was reconciled and published.

   function Image (Scope : Assessment_Scope) return String;
   --  Encode the assessment evidence namespace.
   --  @param Scope Assessment evidence namespace.
   --  @return Exact lowercase protocol spelling.
   function Parse_Scope (Text : String; Scope : out Assessment_Scope) return Boolean;
   --  Decode a supported assessment evidence namespace without normalization.
   --  @param Text Exact version-1 protocol spelling.
   --  @param Scope Parsed scope, or Registered_Source on failure.
   --  @return False for unknown, differently cased or padded scopes.

   type Assessment_Request is record
      Version                : Natural := Contract_Version;
      Operation              : Operation_Id;
      Database_Identity      : Ada.Strings.Unbounded.Unbounded_String;
      Project                : Project_Id := 0;
      Project_Path           : Ada.Strings.Unbounded.Unbounded_String;
      Scope                  : Assessment_Scope := Registered_Source;
      Scope_Identity         : Ada.Strings.Unbounded.Unbounded_String;
      Candidate_Manifest     : Manifest_Digest;
      Source_Fingerprint     : Ada.Strings.Unbounded.Unbounded_String;
      Policy_Fingerprint     : Ada.Strings.Unbounded.Unbounded_String;
      Toolchain_Fingerprint  : Ada.Strings.Unbounded.Unbounded_String;
      Dependency_Fingerprint : Ada.Strings.Unbounded.Unbounded_String;
      Profile_Fingerprint    : Ada.Strings.Unbounded.Unbounded_String;
      Attempt_Identity       : Ada.Strings.Unbounded.Unbounded_String;
   end record;
   --  Immutable request binding. Authoritative fingerprints remain opaque owner identities, not inferred SHA-256.
   --  @field Version Exact supported contract version.
   --  @field Operation Caller-owned idempotency identity.
   --  @field Database_Identity Stable identity of the authoritative registry database.
   --  @field Project Registered project identity within that database.
   --  @field Project_Path Exact canonical registered-project path, checked against the registry before execution.
   --  @field Scope Registered-source or isolated-candidate evidence namespace.
   --  @field Scope_Identity Immutable candidate identity; absent for registered source.
   --  @field Candidate_Manifest Candidate-manifest SHA-256; absent for registered source.
   --  @field Source_Fingerprint Exact requested source identity.
   --  @field Policy_Fingerprint Exact policy identity.
   --  @field Toolchain_Fingerprint Exact available toolchain identity.
   --  @field Dependency_Fingerprint Exact resolved dependency identity.
   --  @field Profile_Fingerprint Exact resolved execution plan, limits and tool-configuration identity.
   --  @field Attempt_Identity Logical attempt identity, preserved across retries and recovery.

   type Request_Field is
     (No_Field, Version_Field, Operation_Field, Database_Field, Project_Field, Project_Path_Field,
      Scope_Field, Scope_Identity_Field, Manifest_Field, Source_Field, Policy_Field, Toolchain_Field,
      Dependency_Field, Profile_Field, Attempt_Field);
   --  Request field associated with a validation result.
   --  @enum No_Field No invalid field.
   --  @enum Version_Field Contract version.
   --  @enum Operation_Field Caller operation identity.
   --  @enum Database_Field Registry database identity.
   --  @enum Project_Field Registered project identity.
   --  @enum Project_Path_Field Canonical registered-project path.
   --  @enum Scope_Field Evidence namespace.
   --  @enum Scope_Identity_Field Candidate identity.
   --  @enum Manifest_Field Candidate-manifest identity.
   --  @enum Source_Field Source fingerprint.
   --  @enum Policy_Field Policy fingerprint.
   --  @enum Toolchain_Field Toolchain fingerprint.
   --  @enum Dependency_Field Dependency fingerprint.
   --  @enum Profile_Field Execution-profile fingerprint.
   --  @enum Attempt_Field Logical attempt identity.
   type Validation_Code is
     (Not_Validated, Valid_Request, Unsupported_Version, Missing_Identity, Invalid_Identity, Oversized_Identity);
   --  Normalized request-validation outcome.
   --  @enum Not_Validated No validation was performed; this is never a successful result.
   --  @enum Valid_Request Every required binding is structurally complete.
   --  @enum Unsupported_Version Contract version is unsupported.
   --  @enum Missing_Identity Mandatory evidence or identity is absent.
   --  @enum Invalid_Identity Identity syntax or scope binding is invalid.
   --  @enum Oversized_Identity Identity exceeds its declared byte bound.
   type Validation_Result is record
      Code  : Validation_Code := Not_Validated;
      Field : Request_Field := No_Field;
   end record;
   --  Structured validation outcome; it grants no execution or publication authority.
   --  @field Code Normalized validation result.
   --  @field Field First invalid field in deterministic validation order.

   function Validate (Request : Assessment_Request) return Validation_Result;
   --  Check complete bindings without filesystem access or state mutation.
   --  @param Request Proposed immutable request.
   --  @return First invalid field, or Valid_Request; runtime bindings still require authoritative verification.
   function Canonical_Bytes (Request : Assessment_Request) return Ada.Streams.Stream_Element_Array;
   --  Encode domain, field names and values in fixed order, each prefixed by an eight-byte big-endian byte length.
   --  Project numbers use unsigned decimal and scopes use their exact lowercase protocol names.
   --  @param Request Structurally valid request; otherwise raises Invalid_Request.
   --  @return Version-1 canonical bytes, including every immutable binding and explicit empty optional fields.
   function Digest (Request : Assessment_Request) return Request_Digest;
   --  Compute SHA-256 through CryptoLib over Canonical_Bytes.
   --  @param Request Structurally valid immutable request.
   --  @return Canonical request digest; invalid requests raise Invalid_Request.

   function Image (State : Operation_State) return String;
   --  Encode a durable operation state.
   --  @param State Durable operation state.
   --  @return Exact lowercase protocol spelling.
   function Parse_State (Text : String; State : out Operation_State) return Boolean;
   --  Decode a supported operation state without normalization.
   --  @param Text Exact version-1 protocol spelling.
   --  @param State Parsed state, or Prepared on failure.
   --  @return False for unknown, differently cased or padded states.
   function Is_Terminal (State : Operation_State) return Boolean;
   --  Classify states whose outcome must be resolved rather than executed again.
   --  @param State Durable operation state.
   --  @return True for completed, failed or cancelled operations.
   function Transition_Allowed (From, Into : Operation_State) return Boolean;
   --  Check the pure lifecycle transition rule.
   --  @param From Existing durable state.
   --  @param Into Proposed next state.
   --  @return Whether the lifecycle permits the transition; leases and exact evidence must also be checked.
   function Is_Current_Fence (Current, Presented : Fencing_Token) return Boolean;
   --  Compare the worker's ownership generation to the persisted generation.
   --  @param Current Persisted ownership generation.
   --  @param Presented Worker's ownership generation.
   --  @return True only for an equal, nonzero generation; lease expiry remains an authoritative storage check.
   function Next_Fence (Previous : Fencing_Token) return Fencing_Token;
   --  Allocate a strictly greater generation without wraparound.
   --  @param Previous Last allocated generation.
   --  @return Its strictly greater successor; exhaustion raises Invalid_Request instead of wrapping.

private
   type Operation_Id is record
      Text : Ada.Strings.Unbounded.Unbounded_String;
   end record;
   type Worker_Id is record
      Text : Ada.Strings.Unbounded.Unbounded_String;
   end record;
   type Digest_Value is record
      Present : Boolean := False;
      Hex     : String (1 .. 64) := [others => '0'];
   end record;
   type Request_Digest is new Digest_Value;
   type Manifest_Digest is new Digest_Value;
end Ada_Quality.Assessment_Operations;
