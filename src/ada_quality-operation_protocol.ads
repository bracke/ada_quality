with Ada_Quality.Assessment_Operations;
with Ada_Quality.Storage.Operations;

--  Strict machine protocol for the producer-owned assessment operation service.
package Ada_Quality.Operation_Protocol is
   --  Versioned request and response documents; no caller verdict is accepted.
   package O renames Assessment_Operations;
   --  Typed assessment identities and immutable request bindings.
   type Action is (Capabilities, Request_Bind, Start, Status, Recover, Cancel);
   --  Supported command discriminators.
   --  @enum Capabilities Inspect the supported producer contract without opening a database.
   --  @enum Request_Bind Derive an immutable request from current owner bindings without allocating work.
   --  @enum Start Prepare or execute an exact caller request.
   --  @enum Status Resolve an existing durable operation.
   --  @enum Recover Reconcile the original request under renewed ownership.
   --  @enum Cancel Retain an explicit cancellation under its current fence.
   Contract : constant String := "assessment-operation-v1";
   --  Exact supported wire contract.
   Maximum_Request_Bytes : constant Positive := 16_384;
   --  Bound applied before parsing an untrusted request document.
   Invalid_Message : exception;
   --  Malformed, incomplete, duplicate, mistyped or oversized document.
   Unsupported_Contract : exception;
   --  Unknown schema, discriminator, domain version or scope.

   function Image (Command : Action) return String;
   --  Return the exact command discriminator.
   --  @param Command Supported action.
   --  @return Canonical lowercase command name.
   function Render_Request (Value : O.Assessment_Request) return String;
   --  Encode a structurally valid immutable request without changing owner identity bytes.
   --  @param Value Complete request.
   --  @return Canonical version-1 JSON request envelope.
   function Parse_Request (Text : String) return O.Assessment_Request;
   --  Parse every mandatory binding with strict types and no additional fields.
   --  @param Text Bounded UTF-8 JSON request envelope.
   --  @return Complete validated request, or an explicit protocol/domain exception.
   function Render_Capabilities return String;
   --  Report available actions and registered-source support without claiming candidate support.
   --  @return Canonical version-1 capabilities envelope.
   function Render_Result
     (Command : Action; Operation : O.Operation_Id; Value : Storage.Operations.Snapshot) return String;
   --  Encode a durable service result, keeping lifecycle classification distinct from quality compliance.
   --  @param Command Command that produced this response.
   --  @param Operation Exact requested caller identity, including for a missing lookup.
   --  @param Value Producer-derived snapshot; missing or inconsistent evidence is refused.
   --  @return Canonical response with complete bindings when Found is true.
   function Render_Error (Command : Action; Code, Message : String) return String;
   --  Encode an explicit command-bound protocol failure.
   --  @param Command Requested supported action.
   --  @param Code Stable nonempty failure category.
   --  @param Message Bounded diagnostic text.
   --  @return Canonical error envelope with no success or assessment claim.
   function Render_Error (Command, Code, Message : String) return String;
   --  Encode rejection of an unknown command discriminator without pretending it was a supported action.
   --  @param Command Exact requested discriminator, bounded to 128 bytes.
   --  @param Code Stable nonempty failure category.
   --  @param Message Bounded diagnostic text.
   --  @return Canonical command-bound error envelope.
end Ada_Quality.Operation_Protocol;
