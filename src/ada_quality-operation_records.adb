with Ada.Streams;
with Ada.Containers.Ordered_Maps;
with Ada.Containers.Indefinite_Ordered_Sets;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with Interfaces;
with CryptoLib.Hashes;
with Ada_Quality.Types;

package body Ada_Quality.Operation_Records is
   use Ada.Strings.Unbounded;
   use type Ada.Streams.Stream_Element_Offset;
   use type Interfaces.Unsigned_64;
   use type O.Validation_Code;
   use type O.Assessment_Scope;
   use type Ada_Quality.Types.Assessment_Status;
   package P renames Ada_Quality.Persistence;
   LF : constant Character := ASCII.LF;

   function Key_For (Database_Identity : String; Operation : O.Operation_Id) return Operation_Key is
   begin
      if Database_Identity'Length not in 1 .. O.Maximum_Binding_Bytes
        or else (for some Byte of Database_Identity => Byte not in '!' .. '~')
        or else not O.Is_Present (Operation)
      then
         raise O.Invalid_Request;
      end if;
      declare
         Database : constant String := Database_Identity;
         Caller : constant String := O.Image (Operation);
         Data : Ada.Streams.Stream_Element_Array
           (1 .. 24 + Idempotency_Domain'Length + Database'Length + Caller'Length);
         Cursor : Ada.Streams.Stream_Element_Offset := Data'First;

         procedure Frame (Text : String) is
            Count : constant Interfaces.Unsigned_64 := Interfaces.Unsigned_64 (Text'Length);
         begin
            for Shift in reverse 0 .. 7 loop
               Data (Cursor) := Ada.Streams.Stream_Element (Interfaces.Shift_Right (Count, Shift * 8) and 255);
               Cursor := Cursor + 1;
            end loop;
            for Byte of Text loop
               Data (Cursor) := Character'Pos (Byte);
               Cursor := Cursor + 1;
            end loop;
         end Frame;
      begin
         Frame (Idempotency_Domain);
         Frame (Database);
         Frame (Caller);
         declare
            Bytes : constant CryptoLib.Hashes.SHA256_Digest := CryptoLib.Hashes.SHA256 (Data);
            Hex : constant String := "0123456789abcdef";
            Result : Operation_Key := (Present => True, Hex => [others => '0']);
            Position : Positive := 1;
         begin
            for Byte of Bytes loop
               Result.Hex (Position) := Hex (Natural (Byte) / 16 + 1);
               Result.Hex (Position + 1) := Hex (Natural (Byte) mod 16 + 1);
               Position := Position + 2;
            end loop;
            return Result;
         end;
      end;
   end Key_For;

   function Key_For (Request : O.Assessment_Request) return Operation_Key is
   begin
      if O.Validate (Request).Code /= O.Valid_Request then raise O.Invalid_Request; end if;
      return Key_For (To_String (Request.Database_Identity), Request.Operation);
   end Key_For;

   function Image (Key : Operation_Key) return String is
   begin
      if not Key.Present then raise O.Invalid_Request with "absent operation lookup identity"; end if;
      return Key.Hex;
   end Image;

   function Encode_Request (Request : O.Assessment_Request) return String is
   begin
      if O.Validate (Request).Code /= O.Valid_Request then raise O.Invalid_Request; end if;
      return "version=" & Ada.Strings.Fixed.Trim (Request.Version'Image, Ada.Strings.Both) & LF
        & "operation=" & O.Image (Request.Operation) & LF
        & "database=" & To_String (Request.Database_Identity) & LF
        & "project=" & Ada.Strings.Fixed.Trim (Request.Project'Image, Ada.Strings.Both) & LF
        & "project_path=" & To_String (Request.Project_Path) & LF
        & "scope=" & O.Image (Request.Scope) & LF
        & "scope_identity=" & To_String (Request.Scope_Identity) & LF
        & "candidate_manifest_sha256="
        & (if O.Is_Present (Request.Candidate_Manifest) then O.Image (Request.Candidate_Manifest) else "") & LF
        & "source=" & To_String (Request.Source_Fingerprint) & LF
        & "policy=" & To_String (Request.Policy_Fingerprint) & LF
        & "toolchain=" & To_String (Request.Toolchain_Fingerprint) & LF
        & "dependency=" & To_String (Request.Dependency_Fingerprint) & LF
        & "profile=" & To_String (Request.Profile_Fingerprint) & LF
        & "attempt=" & To_String (Request.Attempt_Identity);
   end Encode_Request;

   function Read_Identities (Payload : String; Request : in out O.Assessment_Request) return Boolean is
      Manifest : constant String := P.Field (Payload, "candidate_manifest_sha256");
   begin
      if not O.Parse_Operation_Id (P.Field (Payload, "operation"), Request.Operation)
        or else not O.Parse_Scope (P.Field (Payload, "scope"), Request.Scope)
      then
         return False;
      end if;
      Request.Version := Natural'Value (P.Field (Payload, "version"));
      Request.Project := O.Project_Id'Value (P.Field (Payload, "project"));
      return Manifest = "" or else O.Parse_Manifest_Digest (Manifest, Request.Candidate_Manifest);
   end Read_Identities;

   procedure Read_Bindings (Payload : String; Request : in out O.Assessment_Request) is
   begin
      Request.Database_Identity := To_Unbounded_String (P.Field (Payload, "database"));
      Request.Project_Path := To_Unbounded_String (P.Field (Payload, "project_path"));
      Request.Scope_Identity := To_Unbounded_String (P.Field (Payload, "scope_identity"));
      Request.Source_Fingerprint := To_Unbounded_String (P.Field (Payload, "source"));
      Request.Policy_Fingerprint := To_Unbounded_String (P.Field (Payload, "policy"));
      Request.Toolchain_Fingerprint := To_Unbounded_String (P.Field (Payload, "toolchain"));
      Request.Dependency_Fingerprint := To_Unbounded_String (P.Field (Payload, "dependency"));
      Request.Profile_Fingerprint := To_Unbounded_String (P.Field (Payload, "profile"));
      Request.Attempt_Identity := To_Unbounded_String (P.Field (Payload, "attempt"));
   end Read_Bindings;

   function Decode_Request (Payload : String; Request : out O.Assessment_Request) return Boolean is
      Decoded : O.Assessment_Request;
   begin
      Request := (others => <>);
      if Payload'Length not in 1 .. Maximum_Payload_Bytes then return False; end if;
      if not Read_Identities (Payload, Decoded) then return False; end if;
      Read_Bindings (Payload, Decoded);
      if O.Validate (Decoded).Code /= O.Valid_Request or else Encode_Request (Decoded) /= Payload then
         return False;
      end if;
      Request := Decoded;
      return True;
   exception
      when Constraint_Error | O.Invalid_Request => return False;
   end Decode_Request;

   function Prepared_Event (Run_Id : Positive; Digest : O.Request_Digest) return String is
     ("version=1" & LF & "run=" & Ada.Strings.Fixed.Trim (Run_Id'Image, Ada.Strings.Both) & LF
      & "request_sha256=" & O.Image (Digest) & LF & "fence=0");

   procedure Validate_Preparations
     (Definitions, Events, Runs : P.Entity_Vectors.Vector; Database_Identity : String)
   is
      type Binding is record
         Run_Id : Positive;
         Digest : O.Request_Digest;
         Seen : Boolean := False;
      end record;
      package Bindings is new Ada.Containers.Ordered_Maps (Positive, Binding);
      package Positions is new Ada.Containers.Ordered_Maps (Positive, Positive);
      package Keys is new Ada.Containers.Indefinite_Ordered_Sets (String);
      By_Id : Bindings.Map;
      By_Run : Positions.Map;
      Claimed_Runs : Positions.Map;
      Caller_Keys : Keys.Set;

      procedure Invalid (Why : String) is
      begin
         raise Invalid_Persisted_Operation with Why;
      end Invalid;

      function Canonical_Definition (Row : P.Entity; Request : O.Assessment_Request) return Boolean is
        (To_String (Request.Database_Identity) = Database_Identity
         and then P.S (Row.Kind) = Image (Key_For (Request)) and then P.S (Row.State) = O.Image (O.Digest (Request)));

      function Matching_Run (Run : P.Entity; Request : O.Assessment_Request) return Boolean is
         Payload : P.Assessment_Payload_Data;
         State : Ada_Quality.Types.Assessment_Status;
      begin
         return P.Decode_Assessment_Row (Run, Payload, State)
           and then P.S (Run.Kind) =
             (if Request.Scope = O.Candidate_Source then "candidate-assessment-v1" else "assessment")
           and then State = Ada_Quality.Types.Assessment_Running and then Payload.Started_At.Present
           and then Run.Parent_Id = Natural (Request.Project)
           and then Payload.Source_Fingerprint = Request.Source_Fingerprint
           and then Payload.Policy_Fingerprint = Request.Policy_Fingerprint;
      end Matching_Run;

      procedure Check_Definition (Row : P.Entity) is
         Request : O.Assessment_Request;
      begin
         if not Row.Active or else Row.Parent_Id = 0 or else not Decode_Request (P.S (Row.Payload), Request) then
            Invalid ("invalid operation definition");
         end if;
         if not Canonical_Definition (Row, Request) then
            Invalid ("operation identity, scope or request binding mismatch");
         end if;
         if By_Id.Contains (Row.Id) or else Caller_Keys.Contains (P.S (Row.Kind))
           or else Claimed_Runs.Contains (Row.Parent_Id) or else not By_Run.Contains (Row.Parent_Id)
         then
            Invalid ("duplicate operation identity or missing assessment allocation");
         end if;
         declare
            Run : constant P.Entity := Runs (By_Run (Row.Parent_Id));
         begin
            if not Matching_Run (Run, Request) then
               Invalid ("prepared operation does not bind its uncompleted assessment allocation");
            end if;
         end;
         By_Id.Insert (Row.Id, (Run_Id => Row.Parent_Id, Digest => O.Digest (Request), Seen => False));
         Claimed_Runs.Insert (Row.Parent_Id, Row.Id);
         Caller_Keys.Insert (P.S (Row.Kind));
      end Check_Definition;

      procedure Check_Event (Row : P.Entity) is
      begin
         if Row.Parent_Id = 0 or else not By_Id.Contains (Row.Parent_Id) then
            Invalid ("operation event has no immutable request");
         end if;
         declare
            Held : Binding := By_Id (Row.Parent_Id);
         begin
            if Held.Seen or else not Row.Active or else P.S (Row.Kind) /= "prepared-v1"
              or else P.S (Row.State) /= "prepared"
              or else P.S (Row.Payload) /= Prepared_Event (Held.Run_Id, Held.Digest)
            then
               Invalid ("duplicate, inconsistent or unsupported prepared operation event");
            end if;
            Held.Seen := True;
            By_Id.Replace (Row.Parent_Id, Held);
         end;
      end Check_Event;
   begin
      for Index in Runs.First_Index .. Runs.Last_Index loop
         if P.Has_Field (P.S (Runs (Index).Payload), "operation_head") then
            Invalid ("legacy preparation contains an unsupported runtime head");
         end if;
         if By_Run.Contains (Runs (Index).Id) then Invalid ("duplicate assessment allocation identity"); end if;
         By_Run.Insert (Runs (Index).Id, Index);
      end loop;
      for Row of Definitions loop Check_Definition (Row); end loop;
      for Row of Events loop Check_Event (Row); end loop;
      for Value of By_Id loop
         if not Value.Seen then Invalid ("operation has no atomically persisted initial event"); end if;
      end loop;
   end Validate_Preparations;
end Ada_Quality.Operation_Records;
