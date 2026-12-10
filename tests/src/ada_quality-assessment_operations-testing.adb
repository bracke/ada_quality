with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with AUnit.Assertions;
with Ada_Quality.Operation_Records;
with Ada_Quality.Persistence;

package body Ada_Quality.Assessment_Operations.Testing is
   use Ada.Strings.Unbounded;
   use AUnit.Assertions;
   use type Operation_Records.Operation_Key;
   package C renames Ada_Quality.Operation_Records;
   package P renames Ada_Quality.Persistence;
   LF : constant Character := ASCII.LF;

   function Base_Request return Assessment_Request is
      Result : Assessment_Request;
   begin
      Assert (Parse_Operation_Id ("qm:assessment:1", Result.Operation), "parse persistence caller identity");
      Result.Database_Identity := To_Unbounded_String ("registry-1");
      Result.Project := 17;
      Result.Project_Path := To_Unbounded_String ("/projects/alpha");
      Result.Source_Fingerprint := To_Unbounded_String ("opaque-source-v2:a");
      Result.Policy_Fingerprint := To_Unbounded_String ("policy-1");
      Result.Toolchain_Fingerprint := To_Unbounded_String ("toolchain-1");
      Result.Dependency_Fingerprint := To_Unbounded_String ("dependencies-1");
      Result.Profile_Fingerprint := To_Unbounded_String ("profile-1");
      Result.Attempt_Identity := To_Unbounded_String ("attempt-1");
      return Result;
   end Base_Request;

   procedure Check_Round_Trips is
      Request : Assessment_Request := Base_Request;
      Decoded : Assessment_Request;
   begin
      Request.Policy_Fingerprint := To_Unbounded_String ("policy=a\b|c");
      Request.Project_Path := To_Unbounded_String ("/projects/" & Character'Val (16#C3#) & Character'Val (16#A5#));
      Assert (C.Decode_Request (C.Encode_Request (Request), Decoded), "registered request storage round trip");
      Assert (Digest (Decoded) = Digest (Request), "storage changed exact UTF-8 bytes or punctuation");
      Request.Scope := Candidate_Source;
      Request.Scope_Identity := To_Unbounded_String ("immutable-workspace-1");
      Assert (Parse_Manifest_Digest ([1 .. 64 => '0'], Request.Candidate_Manifest), "parse candidate manifest");
      Assert (C.Decode_Request (C.Encode_Request (Request), Decoded), "candidate request storage round trip");
      Assert (Digest (Decoded) = Digest (Request), "storage lost candidate scope or explicit manifest presence");
   end Check_Round_Trips;

   procedure Check_Lookup_Keys is
      Request : Assessment_Request := Base_Request;
      Initial : constant C.Operation_Key := C.Key_For (Request);
      First_Digest : constant Request_Digest := Digest (Request);
   begin
      --  Independently calculated with SHA-256 over three explicit eight-byte
      --  big-endian frames: the 37-byte domain, registry-1 and qm:assessment:1.
      Assert (C.Image (Initial) = "0578b492e306a9bc9201b3f8a5c3075ddf261f37915b1c0c2a35f5deeef9bcf1",
              "stable lookup identity agrees with the independent framed SHA-256 vector");
      Request.Project := 18;
      Request.Source_Fingerprint := To_Unbounded_String ("another-source");
      Assert (C.Key_For (Request) = Initial and then Digest (Request) /= First_Digest,
              "a conflicting request must address the same lookup key, allowing conflict detection");
      Request.Database_Identity := To_Unbounded_String ("another-registry");
      Assert (C.Key_For (Request) /= Initial, "database identity separates caller namespaces");
      Request.Database_Identity := To_Unbounded_String ("ab");
      Assert (Parse_Operation_Id ("c", Request.Operation), "parse first framing collision input");
      declare
         Left : constant C.Operation_Key := C.Key_For (Request);
      begin
         Request.Database_Identity := To_Unbounded_String ("a");
         Assert (Parse_Operation_Id ("bc", Request.Operation), "parse second framing collision input");
         Assert (C.Key_For (Request) /= Left, "lookup key framing prevents concatenation collisions");
      end;
   end Check_Lookup_Keys;

   procedure Check_Malformed_Payloads is
      Request : Assessment_Request := Base_Request;
      Payload : constant String := C.Encode_Request (Request);

      procedure Refuse (Text : String) is
      begin
         Request := Base_Request;
         Assert (not C.Decode_Request (Text, Request), "malformed request storage was accepted");
         Assert (not Is_Present (Request.Operation) and then Validate (Request).Code /= Valid_Request,
                 "a failed decode retained a previous valid request");
      end Refuse;

      procedure Missing (Name : String) is
         First : constant Positive := Ada.Strings.Fixed.Index (Payload, Name & "=");
         Last : constant Natural := Ada.Strings.Fixed.Index (Payload, [1 => LF], From => First);
      begin
         if Last = 0 then
            Refuse (Payload (Payload'First .. First - 2));
         else
            Refuse (Payload (Payload'First .. First - 1) & Payload (Last + 1 .. Payload'Last));
         end if;
      end Missing;
   begin
      Missing ("version");
      Missing ("operation");
      Missing ("database");
      Missing ("project");
      Missing ("project_path");
      Missing ("scope");
      Missing ("scope_identity");
      Missing ("candidate_manifest_sha256");
      Missing ("source");
      Missing ("policy");
      Missing ("toolchain");
      Missing ("dependency");
      Missing ("profile");
      Missing ("attempt");
      Refuse ("");
      Refuse (Payload & LF);
      Refuse (Payload & LF & "future=value");
      Refuse (Payload & LF & "database=registry-1");
      Refuse ("version=2" & Payload (10 .. Payload'Last));
      Refuse ("version=01" & Payload (10 .. Payload'Last));
      Refuse ([1 .. C.Maximum_Payload_Bytes + 1 => 'x']);
   end Check_Malformed_Payloads;

   procedure Check_Absent_Identities is
      Absent : C.Operation_Key;
      Rejected : Boolean := False;
   begin
      begin
         Assert (False, "absent lookup key encoded as " & C.Image (Absent));
      exception
         when Invalid_Request => Rejected := True;
      end;
      Assert (Rejected, "absent lookup key must not represent success");
      Rejected := False;
      begin
         declare
            Unexpected : constant String := C.Encode_Request ((others => <>));
         begin
            Assert (False, "invalid request encoded as " & Unexpected);
         end;
      exception
         when Invalid_Request => Rejected := True;
      end;
      Assert (Rejected, "invalid requests fail before persistence encoding");
   end Check_Absent_Identities;

   procedure Check_Journal_Bindings is
      Request : constant Assessment_Request := Base_Request;
      Definition : constant P.Entity :=
        (1, 23, P.WW (C.Image (C.Key_For (Request))), P.WW (Image (Digest (Request))),
         P.WW (C.Encode_Request (Request)), True);
      Event : constant P.Entity :=
        (1, 1, P.WW ("prepared-v1"), P.WW ("prepared"), P.WW (C.Prepared_Event (23, Digest (Request))), True);
      Run : constant P.Entity :=
        (23, 17, P.WW ("assessment"), P.WW ("running"),
         P.WW (P.Assessment_Payload
           (To_String (Request.Source_Fingerprint), "policy-1", "", Started_At => "2026-12-10T00:00:00Z")), False);
      Definitions, Events, Runs : P.Entity_Vectors.Vector;

      procedure Reset is
      begin
         Definitions.Clear;
         Events.Clear;
         Runs.Clear;
         Definitions.Append (Definition);
         Events.Append (Event);
         Runs.Append (Run);
      end Reset;

      procedure Refuse (Reason : String; Database_Id : String := "registry-1") is
         Rejected : Boolean := False;
      begin
         begin
            C.Validate_Preparations (Definitions, Events, Runs, Database_Id);
         exception
            when C.Invalid_Persisted_Operation => Rejected := True;
         end;
         Assert (Rejected, "accepted corrupt operation journal: " & Reason);
         Reset;
      end Refuse;

      Changed : P.Entity;
   begin
      Reset;
      C.Validate_Preparations (Definitions, Events, Runs, "registry-1");
      Refuse ("database substitution", "another-registry");
      Events.Clear;
      Refuse ("missing preparation event");
      Definitions.Clear;
      Refuse ("orphan event");
      Runs.Clear;
      Refuse ("missing run");
      Events.Append (Event);
      Refuse ("duplicate preparation event");
      Definitions.Append (Definition);
      Refuse ("duplicate operation definition");
      Runs.Append (Run);
      Refuse ("duplicate run");
      Changed := Event;
      Changed.Parent_Id := 99;
      Events.Replace_Element (1, Changed);
      Refuse ("event bound to another operation");
      Changed := Event;
      Changed.State := P.WW ("completed");
      Events.Replace_Element (1, Changed);
      Refuse ("unimplemented lifecycle state");
      Changed := Event;
      Changed.Payload := P.WW (C.Prepared_Event (23, Digest (Request)) & "1");
      Events.Replace_Element (1, Changed);
      Refuse ("unowned preparation with a nonzero fence");
      Changed := Definition;
      Changed.State := P.WW ([1 .. 64 => '0']);
      Definitions.Replace_Element (1, Changed);
      Refuse ("request digest substitution");
      Changed := Definition;
      Changed.Active := False;
      Definitions.Replace_Element (1, Changed);
      Refuse ("inactive immutable definition");
      Changed := Run;
      Changed.Parent_Id := 18;
      Runs.Replace_Element (1, Changed);
      Refuse ("project substitution");
      Changed := Run;
      Changed.Payload := P.WW (P.Assessment_Payload
        ("another-source", "policy-1", "", Started_At => "2026-12-10T00:00:00Z"));
      Runs.Replace_Element (1, Changed);
      Refuse ("source substitution");
      Changed := Run;
      Changed.Payload := P.WW (P.S (Run.Payload) & LF & "future=value");
      Runs.Replace_Element (1, Changed);
      Refuse ("unknown assessment payload field");
      Changed := Run;
      Changed.Payload := P.WW (P.Assessment_Payload (To_String (Request.Source_Fingerprint), "policy-1", ""));
      Runs.Replace_Element (1, Changed);
      Refuse ("missing operation allocation timestamp");
      Changed := Run;
      Changed.Active := True;
      Runs.Replace_Element (1, Changed);
      Refuse ("preparation claiming published quality evidence");
   end Check_Journal_Bindings;

   procedure Check_Request_Persistence is
   begin
      Check_Round_Trips;
      Check_Lookup_Keys;
      Check_Malformed_Payloads;
      Check_Absent_Identities;
      Check_Journal_Bindings;
   end Check_Request_Persistence;
end Ada_Quality.Assessment_Operations.Testing;
