with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with AUnit.Assertions;
with Ada_Quality.Operation_Records;
with Ada_Quality.Operation_Journal;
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
      Worker : Worker_Id;
      Rejected : Boolean := False;
   begin
      Assert (not Is_Present (Worker), "a default worker must not own a lease");
      begin
         Assert (False, "absent worker encoded as " & Image (Worker));
      exception
         when Invalid_Request => Rejected := True;
      end;
      Assert (Rejected, "an absent worker was given ownership authority");
      Assert (Parse_Worker_Id ("qm:worker-1", Worker) and then Image (Worker) = "qm:worker-1",
              "worker identity must retain its exact spelling");
      Assert (Parse_Worker_Id ([1 .. Maximum_Operation_Id_Bytes => 'a'], Worker), "bounded worker identity");
      Assert (not Parse_Worker_Id ([1 .. Maximum_Operation_Id_Bytes + 1 => 'a'], Worker)
              and then not Is_Present (Worker), "oversized worker must clear prior ownership");
      Assert (not Parse_Worker_Id ("../worker", Worker), "worker identity must not be a path");
      Rejected := False;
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

   procedure Check_Lease_Journal is
      package J renames Ada_Quality.Operation_Journal;
      use type J.Head;
      use type J.Evidence_Digest;
      Request : constant Assessment_Request := Base_Request;
      Request_Hash : constant Request_Digest := Digest (Request);
      Initial : constant P.Entity :=
        (Id => 1, Parent_Id => 7, Kind => P.WW ("prepared-v1"), State => P.WW ("prepared"),
         Payload => P.WW (C.Prepared_Event (17, Request_Hash)), Active => True);
      Current : J.Head := J.Prepared (Initial, 7, 17, Request_Hash);
      Decoded : J.Head;
      First_Worker, Second_Worker : Worker_Id;
      Context : J.Evidence_Context;
      Evidence : J.Evidence_Digest;
      Rejected : Boolean := False;

      procedure Append
        (Into : Operation_State; Worker : Worker_Id; At_Time, Until_Time : Lease_Instant;
         Reason : String := ""; Outcome : J.Evidence_Digest := J.No_Evidence; Renew : Boolean := False) is
         Row : constant P.Entity := J.Make_Event
           (Current, Current.Last_Event + 1, 7, 17, Request_Hash, Into, Worker, At_Time, Until_Time,
            Reason, Outcome, Renew);
      begin
         Current := J.Apply (Current, Row, 7, 17, Request_Hash);
         Assert (J.Decode (J.Encode (Current), Decoded) and then Decoded = Current, "durable lease-head round trip");
      end Append;

      procedure Refuse
        (Into : Operation_State; Worker : Worker_Id; At_Time, Until_Time : Lease_Instant;
         Reason : String := ""; Outcome : J.Evidence_Digest := J.No_Evidence; Renew : Boolean := False) is
         Failed : Boolean := False;
      begin
         begin
            declare
               Unexpected : constant P.Entity := J.Make_Event
                 (Current, Current.Last_Event + 1, 7, 17, Request_Hash, Into, Worker, At_Time, Until_Time,
                  Reason, Outcome, Renew);
               pragma Unreferenced (Unexpected);
            begin
               null;
            end;
         exception
            when J.Invalid_Journal => Failed := True;
         end;
         Assert (Failed, "invalid ownership, expiry, transition or evidence was admitted");
      end Refuse;

      procedure Refuse_Row (Row : P.Entity) is
         Failed : Boolean := False;
      begin
         begin
            declare
               Unexpected : constant J.Head := J.Apply (Current, Row, 7, 17, Request_Hash);
               pragma Unreferenced (Unexpected);
            begin
               null;
            end;
         exception
            when J.Invalid_Journal => Failed := True;
         end;
         Assert (Failed, "malformed or unbound persisted event was accepted");
      end Refuse_Row;
   begin
      Assert (Parse_Worker_Id ("worker:one", First_Worker) and then Parse_Worker_Id ("worker:two", Second_Worker),
              "parse lease holders");
      Assert (J.Decode (J.Encode (Current), Decoded) and then Decoded = Current, "prepared head retains allocation");
      Assert (not J.Decode ("", Decoded) and then Decoded.Last_Event = 0, "missing lease head retained authority");
      Assert (not J.Decode ("v2|", Decoded) and then Decoded.Last_Event = 0,
              "unsupported lease head retained authority");
      begin
         Evidence := J.End_Evidence (Context);
      exception
         when J.Invalid_Journal => Rejected := True;
      end;
      Assert (Rejected, "uninitialized evidence context claimed an outcome");
      J.Begin_Evidence (Context, Request_Hash);
      Rejected := False;
      begin
         Evidence := J.End_Evidence (Context);
      exception
         when J.Invalid_Journal => Rejected := True;
      end;
      Assert (Rejected, "empty evidence claimed an outcome");
      J.Add_Evidence (Context, "assessment_runs", Initial);
      Evidence := J.End_Evidence (Context);
      declare
         Other : J.Evidence_Context;
         Changed : Assessment_Request := Request;
      begin
         Changed.Attempt_Identity := To_Unbounded_String ("another-attempt");
         J.Begin_Evidence (Other, Digest (Changed));
         J.Add_Evidence (Other, "assessment_runs", Initial);
         Assert (J.End_Evidence (Other) /= Evidence, "terminal evidence did not bind the exact logical attempt");
      end;
      Rejected := False;
      begin
         J.Add_Evidence (Context, "assessment_runs", Initial);
      exception
         when J.Invalid_Journal => Rejected := True;
      end;
      Assert (Rejected, "finalized outcome was mutable");
      Refuse (Completed, First_Worker, 100, 0, Outcome => Evidence);
      Refuse (Running, First_Worker, 100, 100);
      Refuse (Running, First_Worker, 100, 3_600_101);
      Append (Running, First_Worker, 100, 200);
      Assert (Current.Fence = 1 and then Current.Owner = First_Worker, "initial ownership was not fenced");
      Refuse (Running, Second_Worker, 120, 250, Renew => True);
      Refuse (Running, First_Worker, 99, 250, Renew => True);
      Append (Running, First_Worker, 120, 250, Renew => True);
      Assert (Current.Fence = 1, "renewal allocated another ownership generation");
      declare
         Valid : constant P.Entity := J.Make_Event
           (Current, 4, 7, 17, Request_Hash, Running, First_Worker, 130, 300, Renew => True);
         Changed : P.Entity := Valid;
      begin
         Changed.Parent_Id := 8;
         Refuse_Row (Changed);
         Changed := Valid;
         Changed.Payload := P.WW (P.S (Valid.Payload) & LF & "unknown=extension");
         Refuse_Row (Changed);
         Changed := Valid;
         Changed.Id := Current.Last_Event;
         Refuse_Row (Changed);
         Rejected := False;
         begin
            declare
               Unexpected : constant P.Entity := J.Make_Event
                 (Current, 4, 7, 18, Request_Hash, Running, First_Worker, 130, 300, Renew => True);
               pragma Unreferenced (Unexpected);
            begin
               null;
            end;
         exception
            when J.Invalid_Journal => Rejected := True;
         end;
         Assert (Rejected, "lease event moved to another assessment allocation");
      end;
      Refuse (Completed, First_Worker, 200, 0);
      Refuse (Completed, First_Worker, 250, 0, Outcome => Evidence);
      Refuse (Interrupted, Second_Worker, 249, 0, "lease_expired");
      Append (Interrupted, Second_Worker, 250, 0, "lease_expired");
      Assert (Current.Fence = 1 and then not Is_Present (Current.Owner), "expiry erased the ownership generation");
      Append (Recovering, Second_Worker, 251, 400);
      Assert (Current.Fence = 2, "recovery reused an expired fencing token");
      Refuse (Completed, First_Worker, 260, 0, Outcome => Evidence);
      Append (Running, Second_Worker, 260, 400);
      Append (Completed, Second_Worker, 270, 0, Outcome => Evidence);
      Assert (Current.Fence = 2 and then Current.Outcome = Evidence and then not Is_Present (Current.Owner),
              "publication lost its exact immutable outcome or retained ownership");
      Refuse (Running, Second_Worker, 280, 500);
      Refuse (Completed, Second_Worker, 280, 0, Outcome => Evidence);
      declare
         Accepted : constant Boolean := J.Decode (J.Encode (Current) & "|extra", Decoded);
      begin
         Assert (not Accepted, "head accepted an unknown schema extension");
         Assert (Decoded.Last_Event = 0 and then Decoded.Fence = 0 and then not Is_Present (Decoded.Owner),
                 "a refused head retained prior event, fence or worker authority");
      end;
   end Check_Lease_Journal;

   procedure Check_Failure_Reason is
      function Reason (Name, Message : String) return String
        renames Ada_Quality.Operation_Journal.Failure_Reason;
      Long : constant String := Reason ("USE_ERROR", [1 .. 600 => 'x']);
   begin
      Assert (Long'Length = 512 and then Long (1 .. 11) = "USE_ERROR: ", "bounded journal failure reason");
      Assert (Reason ("PROGRAM_ERROR", "") = "PROGRAM_ERROR", "keep exception without message");
      Assert (Reason ("NAME_ERROR", "a" & ASCII.LF & "b" & Character'Val (255)) = "NAME_ERROR: a b ",
              "journal failure reason must contain only printable ASCII");
   end Check_Failure_Reason;

   procedure Check_Request_Persistence is
   begin
      Check_Round_Trips;
      Check_Lookup_Keys;
      Check_Malformed_Payloads;
      Check_Absent_Identities;
      Check_Journal_Bindings;
      Check_Lease_Journal;
      Check_Failure_Reason;
   end Check_Request_Persistence;
end Ada_Quality.Assessment_Operations.Testing;
