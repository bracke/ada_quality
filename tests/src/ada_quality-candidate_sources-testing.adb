with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Text_IO;
with Ada_Quality.Candidate_Hashes;
with Ada_Quality.Bounded_Files;
with Ada_Quality.Operation_Execution;
with Ada_Quality.Operation_Inputs;
with Ada_Quality.Policy;
with Ada_Quality.Reporting;
with Ada_Quality.Reporting.Candidates;
with Ada_Quality.Storage.Assessments;
with Ada_Quality.Storage.Integrity;
with Ada_Quality.Storage.Operations;
with Ada_Quality.Storage.Registry;
with Ada_Quality.Temporary_Directories;
with Ada_Quality.Types;
with Ada_Quality.Workspaces;
with AUnit.Assertions;
with Project_Tools.Files;

package body Ada_Quality.Candidate_Sources.Testing is
   package O renames Assessment_Operations;
   package H renames Ada_Quality.Candidate_Hashes;
   use AUnit.Assertions;
   use type O.Operation_State;
   use type O.Assessment_Scope;
   use type O.Fencing_Token;
   use type O.Manifest_Digest;
   use type O.Assessment_Request;
   use type O.Request_Digest;
   package S renames Ada_Quality.Storage.Operations;
   package E renames Ada_Quality.Operation_Execution;
   LF : constant Character := ASCII.LF;
   Maximum_Response : constant := 8 * 1_024 * 1_024;
   Maximum_File : constant := 256 * 1_024 * 1_024;
   Metadata_Keys : constant Text_Vectors.Vector :=
     [To_Unbounded_String ("agent"), To_Unbounded_String ("answer_sha256"), To_Unbounded_String ("base"),
      To_Unbounded_String ("binding_sha256"), To_Unbounded_String ("configuration_fingerprint"),
      To_Unbounded_String ("context"), To_Unbounded_String ("context_sha256"), To_Unbounded_String ("file_count"),
      To_Unbounded_String ("generation"), To_Unbounded_String ("id"), To_Unbounded_String ("invocation"),
      To_Unbounded_String ("invocation_sha256"), To_Unbounded_String ("project"), To_Unbounded_String ("selection"),
      To_Unbounded_String ("source_fingerprint"), To_Unbounded_String ("task"), To_Unbounded_String ("workspace")];

   function Image (Value : Natural) return String
   is (Ada.Strings.Fixed.Trim (Value'Image, Ada.Strings.Both));

   procedure Serve is
      Root : constant String := Ada.Directories.Current_Directory;
      Fixtures : constant String := Root & "/.model_runner/owner-fixture/";
   begin
      if Ada.Command_Line.Argument_Count < 2 or else Ada.Command_Line.Argument (1) /= "work"
        or else H.File_Digest (Root & "/src/probe.ads", 1_024) /=
          Bounded_Files.Read (Fixtures & "original.sha256", 64)
      then
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;
      declare
         Command : constant String := Ada.Command_Line.Argument (2);
      begin
         if Command not in "capabilities" | "candidate-status" | "inspect" then
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;
         Ada.Text_IO.Put (Bounded_Files.Read (Fixtures & Command & ".json", Maximum_Response));
      end;
   exception
      when others =>  --  A failed fixture process must be observed as failed evidence.
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end Serve;

   procedure Check is
      package T renames Ada_Quality.Temporary_Directories;
      Temp : T.Temporary_Directory;
      Store : Storage.Store;
      Project : Positive;
      Root, Tree, Fixture, Descriptor, Good_Capabilities : Unbounded_String;
      Subject : View;
      Caller : O.Operation_Id;
      Worker : O.Worker_Id;
      Request : O.Assessment_Request;
      State, Replay : S.Snapshot;
      Policy : Ada_Quality.Policy.Quality_Policy := Ada_Quality.Policy.Default;
      Native_Id : constant String (1 .. 64) := [others => 'a'];
      Manifest_Text : constant String := "name = ""candidate_fixture""" & LF
        & "version = ""0.1.0""" & LF & "description = ""Immutable assessment fixture""" & LF
        & "licenses = ""MIT""" & LF & "project-files = [""candidate_fixture.gpr""]" & LF;
      Project_Text : constant String := "project Candidate_Fixture is" & LF
        & "   for Source_Dirs use (""src"");" & LF & "   for Object_Dir use ""obj"";" & LF
        & "end Candidate_Fixture;" & LF;
      Original : constant String := "package Probe is" & LF & "   Answer : constant := 41;" & LF
        & "end Probe;" & LF;
      Changed : constant String := "package Probe is" & LF & "   Answer : constant := 42;" & LF
        & "end Probe;" & LF;
      Runner : constant String := Ada.Directories.Containing_Directory
        (Ada.Directories.Full_Name (Ada.Command_Line.Command_Name)) & "/candidate_owner_fixture";

      function Q (Text : String) return String is ('"' & Text & '"');

      procedure Write (Path, Text : String) is
      begin
         Ada.Directories.Create_Path (Ada.Directories.Containing_Directory (Path));
         Project_Tools.Files.Write_Raw_File (Path, Text);
      end Write;

      function File_JSON (Name : String) return String is
         Path : constant String := To_String (Tree) & "/" & Name;
      begin
         return "{""path"":" & Q (Name) & ",""sha256"":" & Q (H.File_Digest (Path, Maximum_File))
           & ",""size"":" & Image (Natural (Ada.Directories.Size (Path))) & ",""executable"":0}";
      end File_JSON;

      procedure Expect_Rejected (Why : String) is
         Rejected : Boolean := False;
      begin
         begin
            Subject := Resolve (To_String (Root), Native_Id, Runner);
         exception
            when Incompatible_Candidate => Rejected := True;
         end;
         Assert (Rejected, Why);
      end Expect_Rejected;

      procedure Check_Protocol_Failures is
         procedure Alter (Before, After, Why : String) is
            Data : constant String := To_String (Descriptor);
            Position : constant Natural := Ada.Strings.Fixed.Index (Data, Before);
         begin
            Assert (Position > 0, "missing protocol fault fixture token");
            Write (To_String (Fixture) & "/candidate-status.json",
                   Data (Data'First .. Position - 1) & After & Data (Position + Before'Length .. Data'Last));
            Expect_Rejected (Why);
            Write (To_String (Fixture) & "/candidate-status.json", Data);
         end Alter;
      begin
         Write (To_String (Fixture) & "/candidate-status.json", "{""schema_version"":2}");
         Expect_Rejected ("unsupported candidate schema accepted");
         Write (To_String (Fixture) & "/candidate-status.json", "{""schema_version"":1,""schema_version"":1}");
         Expect_Rejected ("duplicate candidate JSON accepted");
         Write (To_String (Fixture) & "/candidate-status.json", To_String (Descriptor));
         Write (To_String (Fixture) & "/capabilities.json", "{""schema_version"":1}");
         Expect_Rejected ("missing immutable owner capability accepted");
         Write (To_String (Fixture) & "/capabilities.json", To_String (Good_Capabilities));
         Alter ("""file_count"":""3""", """file_count"":""4""", "mismatched file count accepted");
         Alter ("""path"":""src/probe.ads""", """path"":""../escape""", "candidate traversal path accepted");
         Alter ("""size"":", """unexpected"":0,""size"":", "unknown candidate file schema accepted");
         Write (To_String (Tree) & "/src/probe.ads", Original);
         Expect_Rejected ("candidate bytes differing from their declared digest accepted");
         Write (To_String (Tree) & "/src/probe.ads", Changed);
         Write (To_String (Root) & "/src/probe.ads", Changed);
         Expect_Rejected ("stale native original source accepted");
         Write (To_String (Root) & "/src/probe.ads", Original);
      end Check_Protocol_Failures;

      procedure Check_Capability_Extensions is
         Baseline : constant View := Resolve (To_String (Root), Native_Id, Runner);
         Integration : constant String :=
           ",""qualified_integration_contract"":""qualified-integration-v1""";
         Current_Integration : constant String :=
           ",""qualified_integration_contract"":""qualified-integration-v2""";
         Recovery : constant String :=
           ",""qualified_recovery_contract"":""qualified-recovery-v1""";
         procedure Try_Extension (Extra : String; Accepted : Boolean) is
            Good : constant String := To_String (Good_Capabilities);
         begin
            Write (To_String (Fixture) & "/capabilities.json", Good (Good'First .. Good'Last - 1) & Extra & "}");
            if Accepted then
               Subject := Resolve (To_String (Root), Native_Id, Runner);
               Assert (Identity (Subject) = Identity (Baseline) and then Manifest (Subject) = Manifest (Baseline),
                       "a declared owner capability extension changed candidate identity");
            else
               Expect_Rejected ("unsupported native capability extension was accepted: " & Extra);
            end if;
            Write (To_String (Fixture) & "/capabilities.json", Good);
         end Try_Extension;
      begin
         Try_Extension (Integration, True);
         Try_Extension (Integration & Recovery, True);
         Try_Extension (Recovery, False);
         Try_Extension (Current_Integration, True);
         Try_Extension (Current_Integration & Recovery, True);
         Try_Extension (",""qualified_integration_contract"":""qualified-integration-v3""", False);
         Try_Extension (Integration & ",""qualified_recovery_contract"":""qualified-recovery-v2""", False);
         Try_Extension (",""qualified_integration_contract"":true", False);
         Try_Extension (Integration & ",""unexpected_contract"":""unknown-v1""", False);
         Try_Extension (Integration & Integration, False);
      end Check_Capability_Extensions;

      procedure Check_Stage is
         Stage : Workspaces.Workspace;
         Refused : Boolean := False;
         Occupied : constant String := T.Child (Temp, "occupied");
      begin
         Subject := Resolve (To_String (Root), Native_Id, Runner);
         Assert (Identity (Subject) = Native_Id and then Is_Current (Subject), "resolved subject is not current");
         Assert (O.Is_Present (Manifest (Subject)), "candidate manifest is absent");
         Workspaces.Prepare_Candidate (Stage, Subject, "native-candidate-fixture");
         Assert (Bounded_Files.Read (Workspaces.Path (Stage) & "/src/probe.ads", 1_024) = Changed,
                 "staging copied registered source instead of candidate source");
         Assert (Bounded_Files.Read (To_String (Root) & "/src/probe.ads", 1_024) = Original,
                 "candidate staging changed authoritative source");
         Workspaces.Cleanup (Stage);
         Write (Occupied & "/preserved", "unrelated state");
         begin
            Copy_Into (Subject, Occupied);
         exception
            when Incompatible_Candidate => Refused := True;
         end;
         Assert (Refused and then Bounded_Files.Read (Occupied & "/preserved", 1_024) = "unrelated state",
                 "failed staging replaced unrelated state");
      end Check_Stage;

      procedure Check_Durable_Scope is
         Legacy : Ada_Quality.Types.Assessment;
         Count : Natural;
         Refused : Boolean := False;

         procedure Check_Reporting is
            Report : Reporting.Session;
            Rejected : Boolean := False;
         begin
            Reporting.Open (Report, T.Child (Temp, "assessment.db"));
            declare
               Reported : constant Reporting.Candidates.Assessment_Record :=
                 Reporting.Candidates.Read (Report, State.Run_Id, Native_Id, Manifest (Subject));
            begin
               Assert (Reported.Request = Request and then Reported.Digest = O.Digest (Request)
                       and then Reported.Evidence.Run.Candidate_Source,
                       "explicit candidate reporting erased or substituted immutable request bindings");
               Assert (Natural (Reporting.Candidates.Runs (Report, Project).Length) = 1
                       and then Reporting.Candidates.Runs (Report, Project + 1).Is_Empty,
                       "candidate reporting enumeration mixed project owners");
            end;
            begin
               declare
                  Wrong : constant Reporting.Candidates.Assessment_Record :=
                    Reporting.Candidates.Read (Report, State.Run_Id, "wrong-native-identity", Manifest (Subject));
                  pragma Unreferenced (Wrong);
               begin
                  null;
               end;
            exception
               when Reporting.Reporting_Error => Rejected := True;
            end;
            Assert (Rejected, "candidate reporting accepted another native identity");
            Assert (Reporting.Runs (Report).Is_Empty and then Reporting.History_Items (Report).Is_Empty,
                    "reporting promoted candidate evidence to registered history");
            Assert (Reporting.All_Results (Report).Is_Empty and then Reporting.All_Events (Report).Is_Empty,
                    "registered reporting enumerated candidate child evidence");
            Reporting.Close (Report);
         end Check_Reporting;
      begin
         Storage.Open (Store, T.Child (Temp, "assessment.db"));
         Project := Storage.Registry.Add_Project (Store, To_String (Root));
         Assert (O.Parse_Operation_Id ("candidate:fixture", Caller), "candidate caller identity");
         Assert (O.Parse_Worker_Id ("candidate-worker", Worker), "candidate worker identity");
         Policy.Require_Clean_Worktree := False;
         Policy.Process_Timeout_Seconds := 5;
         Request := E.Bind_Candidate_Request (Store, Caller, Project, Subject, Policy, "attempt-1");
         Assert (Request.Scope = O.Candidate_Source and then Request.Scope_Identity = Native_Id
                 and then Request.Candidate_Manifest = Manifest (Subject), "candidate request lost its scope");
         Assert (Operation_Inputs.Match (Request, Policy, Subject), "candidate request does not match itself");
         begin
            State := E.Execute (Store, Request, Worker, Policy);
         exception
            when O.Invalid_Request => Refused := True;
         end;
         Assert (Refused and then not S.Lookup (Store, Caller).Found,
                 "registered execution allocated a candidate request");
         State := S.Prepare_Candidate (Store, Request);
         State := S.Claim (Store, Caller, Worker);
         State := S.Interrupt (Store, Caller, Worker, State.Fence, "candidate recovery fixture");
         Assert (State.State = O.Interrupted and then State.Fence = 1,
                 "candidate interruption lost its durable allocation");
         State := E.Execute_Candidate (Store, Request, Worker, Subject, Policy);
         Assert (State.State = O.Completed and then State.Fence = 2,
                 "existing measurement engine did not publish candidate-scoped evidence");
         Replay := E.Execute_Candidate (Store, Request, Worker, Subject, Policy);
         Assert (Replay.Run_Id = State.Run_Id and then Replay.Fence = State.Fence
                 and then Replay.State = State.State, "candidate replay allocated or executed again");
         Assert (Storage.Assessments.Results (Store).Is_Empty and then
                   not Storage.Assessments.Results (Store, State.Run_Id).Is_Empty,
                 "candidate measurements leaked into unscoped registered result enumeration");
         Assert (Storage.Assessments.History (Store).Is_Empty, "candidate appeared in registered history");
         Refused := False;
         begin
            Storage.Assessments.Add_Alias (Store, State.Run_Id, "latest");
         exception
            when Storage.Storage_Error => Refused := True;
         end;
         Assert (Refused, "registered alias accepted candidate evidence");
         Legacy.Scope := O.Candidate_Source;
         Refused := False;
         begin
            Count := Storage.Assessments.Publish (Store, Legacy);
         exception
            when Storage.Storage_Error => Refused := True;
         end;
         Assert (Refused, "legacy publication accepted candidate evidence");
         Storage.Assessments.Recover (Store, Count);
         Assert (Count = 0, "legacy recovery modified a durable candidate operation");
         Storage.Integrity.Check (Store);
         Storage.Close (Store);
         Storage.Open (Store, T.Child (Temp, "assessment.db"));
         Replay := S.Lookup (Store, Caller);
         Assert (Replay.State = O.Completed and then Replay.Run_Id = State.Run_Id,
                 "candidate receipt did not survive database reopening");
         Storage.Close (Store);
         Check_Reporting;
      end Check_Durable_Scope;
   begin
      T.Create (Temp, "candidate-source-contract");
      Root := To_Unbounded_String (T.Child (Temp, "registered"));
      Fixture := Root & "/.model_runner/owner-fixture";
      Tree := Root & "/.model_runner/runtime/candidates/" & Native_Id & "/tree";
      Write (To_String (Root) & "/alire.toml", Manifest_Text);
      Write (To_String (Root) & "/alire/alire.lock", "[solution.context]" & LF & "solved = true" & LF);
      Write (To_String (Root) & "/candidate_fixture.gpr", Project_Text);
      Write (To_String (Root) & "/src/probe.ads", Original);
      Write (To_String (Tree) & "/alire.toml", Manifest_Text);
      Write (To_String (Tree) & "/candidate_fixture.gpr", Project_Text);
      Write (To_String (Tree) & "/src/probe.ads", Changed);
      Write (To_String (Fixture) & "/original.sha256", H.File_Digest (To_String (Root) & "/src/probe.ads", 1_024));
      Good_Capabilities := To_Unbounded_String
        ("{""schema_version"":1,""kind"":""work-capabilities"",""noninteractive"":true,"
         & """idempotent_operations"":true,""operation_lookup"":true,""workspace_isolation"":true,"
         & """semantic_conflict_resolution"":false,""commands"":[""candidate-status""],"
         & """candidate_contract"":""native-candidate-v1"",""immutable_candidates"":true}");
      Write (To_String (Fixture) & "/capabilities.json", To_String (Good_Capabilities));
      Write (To_String (Fixture) & "/inspect.json",
             "{""schema_version"":1,""kind"":""work-operation"",""operation_id"":""fixture"","
             & """project_identity"":""PROJECT-FIXTURE"",""source_fingerprint"":""native-original"","
             & """task_id"":""TASK-001"",""task_revision"":""r1"",""effective_task_revision"":""r1"","
             & """execution_policy"":""p1"",""execution_generation"":""1"","
             & """execution_state"":""awaiting_integration"","
             & """native_task_state"":""verification"",""core_state"":""verification"",""ready"":false,"
             & """readiness_reasons"":[],""workspace_id"":""WS-000001"",""workspace_state"":""active"","
             & """result"":""observed"",""diagnostics"":[],""audit_reference"":""""}");
      Descriptor := To_Unbounded_String
        ("{""schema_version"":1,""kind"":""candidate-export"",""contract"":""native-candidate-v1"","
         & """source_root"":" & Q (To_String (Tree)) & ",""metadata"":{");
      for Index in Metadata_Keys.First_Index .. Metadata_Keys.Last_Index loop
         declare
            Key : constant String := To_String (Metadata_Keys (Index));
            Value : constant String :=
              (if Key = "agent" then "AG-000001" elsif Key = "base" then "native-original"
               elsif Key = "configuration_fingerprint" then "configuration-1"
               elsif Key = "context" then "CTX-FIXTURE" elsif Key = "file_count" then "3"
               elsif Key = "generation" then "1" elsif Key = "invocation" then "INV-000001"
               elsif Key = "project" then "PROJECT-FIXTURE" elsif Key = "selection" then "native-repository-default-v1"
               elsif Key = "source_fingerprint" then "native-original" elsif Key = "task" then "TASK-001"
               elsif Key = "workspace" then "WS-000001" else Native_Id);
         begin
            if Index > Metadata_Keys.First_Index then Append (Descriptor, ","); end if;
            Append (Descriptor, Q (Key) & ":" & Q (Value));
         end;
      end loop;
      Append (Descriptor, "},""files"":[" & File_JSON ("alire.toml") & "," & File_JSON ("candidate_fixture.gpr")
              & "," & File_JSON ("src/probe.ads") & "]}");
      Write (To_String (Fixture) & "/candidate-status.json", To_String (Descriptor));
      Check_Protocol_Failures;
      Check_Capability_Extensions;
      Check_Stage;
      Check_Durable_Scope;
      Assert (Bounded_Files.Read (To_String (Root) & "/src/probe.ads", 1_024) = Original,
              "candidate assessment modified registered source");
   end Check;
end Ada_Quality.Candidate_Sources.Testing;
