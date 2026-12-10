with Ada_Quality.Assessment_Operations;
with Ada_Quality.Persistence;

--  Canonical private storage encoding of immutable assessment requests.
private package Ada_Quality.Operation_Records is
   --  Internal storage contract; it advertises no executable assessment capability.
   package O renames Ada_Quality.Assessment_Operations;
   Maximum_Payload_Bytes : constant Positive := 16_384;
   --  Bound checked before decoding any persisted request.
   Idempotency_Domain : constant String := "ada-quality-assessment-idempotency-v1";
   --  Separate domain for the stable database/caller lookup identity.

   type Operation_Key is private;
   --  Length-framed SHA-256 database/caller identity, distinct from request content.
   function Key_For (Database_Identity : String; Operation : O.Operation_Id) return Operation_Key;
   --  Compute the lookup identity without requiring the caller to repeat request contents.
   --  @param Database_Identity Exact authoritative database identity.
   --  @param Operation Present caller identity.
   --  @return Its framed SHA-256 lookup key; malformed identities raise Invalid_Request.
   function Key_For (Request : O.Assessment_Request) return Operation_Key;
   --  Compute the stable lookup identity of a valid request.
   --  @param Request Valid request whose database and caller identity select the lookup key.
   --  @return Key unchanged by other request bindings; malformed requests raise Invalid_Request.
   function Image (Key : Operation_Key) return String;
   --  Encode a present stable lookup key.
   --  @param Key Present key.
   --  @return Its lowercase SHA-256 spelling; absent keys raise Invalid_Request.

   function Encode_Request (Request : O.Assessment_Request) return String;
   --  Encode every immutable request field in the canonical internal field order.
   --  @param Request Structurally valid request; invalid requests raise Invalid_Request.
   --  @return Exact UTF-8 bytes with explicit empty optional fields.
   function Decode_Request (Payload : String; Request : out O.Assessment_Request) return Boolean;
   --  Decode a complete canonical persisted request without normalization.
   --  @param Payload Bounded version-1 request payload.
   --  @param Request Valid decoded request, or an empty request on failure.
   --  @return False for missing, duplicate, reordered, unknown or invalid fields.

   function Prepared_Event (Run_Id : Positive; Digest : O.Request_Digest) return String;
   --  Encode the initial operation event without claiming ownership or execution evidence.
   --  @param Run_Id Atomically allocated assessment run.
   --  @param Digest Exact immutable request digest.
   --  @return Version-1 prepared event with the explicit unowned fence zero.

   Invalid_Persisted_Operation : exception;
   --  An operation definition, allocation or initial event is missing, inconsistent or unsupported.
   procedure Validate_Preparations
     (Definitions, Events, Runs : Ada_Quality.Persistence.Entity_Vectors.Vector; Database_Identity : String);
   --  Validate complete prepared-operation tables independently of writable storage.
   --  @param Definitions Immutable operation bindings.
   --  @param Events Operation events, isolated from legacy assessment lifecycle events.
   --  @param Runs Assessment allocation rows referenced by the definitions.
   --  @param Database_Identity Authoritative UUID from validated database metadata.

private
   type Operation_Key is record
      Present : Boolean := False;
      Hex : String (1 .. 64) := [others => '0'];
   end record;
end Ada_Quality.Operation_Records;
