private with CryptoLib.Hashes;
with Ada_Quality.Assessment_Operations;
with Ada_Quality.Persistence;

--  Pure canonical lease-event encoding and replay; this package grants no database or execution authority.
private package Ada_Quality.Operation_Journal is
   --  Canonical ownership history and independent replay without persistence or execution authority.
   package O renames Ada_Quality.Assessment_Operations;
   --  Operation lifecycle and typed identity domain.
   package P renames Ada_Quality.Persistence;
   --  Canonical persistent entity envelope.
   Invalid_Journal : exception;
   --  A journal event, head, transition or evidence stream violates the supported contract.
   function Failure_Reason (Name, Message : String) return String;
   --  Format an exception as a printable operation event reason, limited to 512 bytes.
   --  @param Name Exception name.
   --  @param Message Exception message, possibly multiline.
   --  @return A single line accepted by the journal, with the exception name first.

   Maximum_Lease_Milliseconds : constant O.Lease_Instant := 3_600_000;
   --  Maximum admitted lease duration.
   type Event_Digest is private;
   --  Present SHA-256 identity of one canonical operation event.
   type Evidence_Digest is private;
   --  Distinct SHA-256 identity of terminal persisted assessment evidence.
   No_Evidence : constant Evidence_Digest;
   --  Explicit absence of terminal evidence.
   type Evidence_Context is limited private;
   --  Single-use streaming hash state for exact persisted assessment rows.

   type Head is record
      State : O.Operation_State := O.Prepared;
      Fence : O.Fencing_Token := 0;
      Owner : O.Worker_Id;
      At_Time : O.Lease_Instant := 0;
      Until_Time : O.Lease_Instant := 0;
      Last_Event : Natural := 0;
      Last_Hash : Event_Digest;
      Outcome : Evidence_Digest;
      Operation : Natural := 0;
      Run : Natural := 0;
      Request : O.Request_Digest;
   end record;
   --  Redundant durable journal head: event loss must not silently reset an ownership generation.
   --  @field State Last durable lifecycle state.
   --  @field Fence Last ownership generation, retained after ownership is relinquished.
   --  @field Owner Current worker, absent when unowned.
   --  @field At_Time Last event's authoritative UTC millisecond clock sample.
   --  @field Until_Time Current lease deadline, zero when unowned.
   --  @field Last_Event Last appended event identity.
   --  @field Last_Hash Exact canonical event digest.
   --  @field Outcome Immutable terminal evidence digest, absent before terminal publication.
   --  @field Operation Exact immutable operation-row identity.
   --  @field Run Exact assessment allocation.
   --  @field Request Exact original request digest.

   function Prepared (Event : P.Entity; Operation, Run : Positive; Request : O.Request_Digest) return Head;
   --  Validate the unchanged schema-7 initial event and derive its canonical head.
   --  @param Event Original canonical initial event.
   --  @param Operation Immutable operation-row identity.
   --  @param Run Allocated assessment identity.
   --  @param Request Exact immutable request digest.
   --  @return Unowned prepared head with fence zero and the exact initial event digest.
   function Make_Event
     (Previous : Head; Event_Id, Operation, Run : Positive; Request : O.Request_Digest;
      Into : O.Operation_State; Worker : O.Worker_Id; At_Time, Until_Time : O.Lease_Instant;
      Reason : String := ""; Outcome : Evidence_Digest := No_Evidence; Renew : Boolean := False) return P.Entity;
   --  Encode an admitted lifecycle or renewal event; ownership, expiry and transition rules remain mandatory.
   --  @param Previous Exact validated predecessor head.
   --  @param Event_Id Strictly larger append identity.
   --  @param Operation Original operation-row identity.
   --  @param Run Original assessment identity.
   --  @param Request Original request digest.
   --  @param Into Admitted destination lifecycle state.
   --  @param Worker Present actor, subject to current ownership rules.
   --  @param At_Time Producer's current UTC millisecond sample.
   --  @param Until_Time Lease deadline for leased states, otherwise zero.
   --  @param Reason Bounded printable explanation, required for interruption, failure and cancellation.
   --  @param Outcome Exact persisted evidence identity, present only for terminal states.
   --  @param Renew Whether to encode a same-state lease extension.
   --  @return Canonical event bound to its exact predecessor and immutable allocation.
   function Apply
     (Previous : Head; Event : P.Entity; Operation, Run : Positive; Request : O.Request_Digest) return Head;
   --  Independently decode and replay one canonical append, refusing unknown or inconsistent evidence.
   --  @param Previous Exact validated predecessor head.
   --  @param Event Canonical persisted event to replay.
   --  @param Operation Original operation-row identity.
   --  @param Run Original assessment identity.
   --  @param Request Original request digest.
   --  @return Validated successor head including this event's exact digest.
   function Encode (Value : Head) return String;
   --  Encode a present, structurally valid redundant head.
   --  @param Value Validated head bound to an immutable operation, run and request.
   --  @return Canonical versioned head text.
   function Decode (Text : String; Value : out Head) return Boolean;
   --  Decode a complete canonical head, clearing Value on malformed or unsupported input.
   --  @param Text Exact versioned persistent head text.
   --  @param Value Decoded head, or an empty head on failure.
   --  @return Whether every field and the complete canonical encoding are supported.

   procedure Begin_Evidence (Context : out Evidence_Context; Request : O.Request_Digest);
   --  Start a distinct length-framed SHA-256 evidence domain bound to the exact request.
   --  @param Context New single-use streaming context.
   --  @param Request Present exact immutable request digest.
   procedure Add_Evidence (Context : in out Evidence_Context; Table : String; Row : P.Entity);
   --  Hash one existing canonical persisted row in the caller's deterministic table/identity order.
   --  @param Context Active unfinalized evidence context.
   --  @param Table Supported assessment evidence table name.
   --  @param Row Exact persisted canonical row.
   function End_Evidence (Context : in out Evidence_Context) return Evidence_Digest;
   --  Finish exactly once; an absent or already finalized context is never evidence.
   --  @param Context Active context containing at least one evidence row.
   --  @return Present terminal evidence digest; the context becomes inactive.

private
   type Digest_Value is record
      Present : Boolean := False;
      Hex : String (1 .. 64) := [others => '0'];
   end record;
   type Event_Digest is new Digest_Value;
   type Evidence_Digest is new Digest_Value;
   No_Evidence : constant Evidence_Digest := (Present => False, Hex => [others => '0']);
   type Evidence_Context is limited record
      Active : Boolean := False;
      Rows : Natural := 0;
      Hash : CryptoLib.Hashes.SHA256_Context;
   end record;
end Ada_Quality.Operation_Journal;
