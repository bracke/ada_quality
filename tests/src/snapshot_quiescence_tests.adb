with Ada.Command_Line;
with Ada.Directories;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with AUnit;
with AUnit.Assertions; use AUnit.Assertions;
with AUnit.Reporter.Text;
with AUnit.Run;
with AUnit.Test_Caller;
with AUnit.Test_Fixtures;
with AUnit.Test_Suites;
with Ada_Quality.Assessment_Operations;
with Ada_Quality.Reporting;
with Ada_Quality.Reporting.Snapshots;
with Ada_Quality.Storage;
with Ada_Quality.Storage.Assessments;
with Ada_Quality.Storage.Operations;
with Ada_Quality.Storage.Registry;
with Ada_Quality.Storage.Testing;
with Ada_Quality.Temporary_Directories;
with GNAT.SHA256;
with Hostkit;
with Hostkit.Process;
with Project_Tools.Files;

--  Synthetic local fixtures; no production, remediation, or activation credit.
procedure Snapshot_Quiescence_Tests is
   package R renames Ada_Quality.Reporting;
   package Q renames R.Snapshots;
   package S renames Ada_Quality.Storage;
   package T renames Ada_Quality.Temporary_Directories;
   package O renames Ada_Quality.Assessment_Operations;
   package J renames S.Operations;
   use type O.Operation_State;
   use type AUnit.Status;
   type Fixture is new AUnit.Test_Fixtures.Test_Fixture with null record;
   package Caller is new AUnit.Test_Caller (Fixture);

   function Digest (Path : String) return String is
     (GNAT.SHA256.Digest (Project_Tools.Files.Read_Raw_File (Path)));

   function Writer (Path : String) return Integer is
      Outcome : Hostkit.Process.Process_Outcome;
      Args : Hostkit.String_Vectors.Vector;
   begin
      Args.Append (To_Unbounded_String ("--try-writer"));
      Args.Append (To_Unbounded_String (Path));
      Outcome := Hostkit.Process.Run_Captured
        (Ada.Directories.Full_Name (Ada.Command_Line.Command_Name), Args, Timeout_Ms => 10_000);
      Assert (Outcome.Started and then not Outcome.Timed_Out, "separate writer process must actually finish");
      return Outcome.Exit_Status;
   end Writer;

   function Snapshot_Probe (Path, Identity : String) return Integer is
      Outcome : Hostkit.Process.Process_Outcome;
      Args : Hostkit.String_Vectors.Vector;
   begin
      Args.Append (To_Unbounded_String ("--try-snapshot"));
      Args.Append (To_Unbounded_String (Path));
      Args.Append (To_Unbounded_String (Identity));
      Outcome := Hostkit.Process.Run_Captured
        (Ada.Directories.Full_Name (Ada.Command_Line.Command_Name), Args, Timeout_Ms => 10_000);
      Assert (Outcome.Started and then not Outcome.Timed_Out, "separate snapshot process must actually finish");
      return Outcome.Exit_Status;
   end Snapshot_Probe;

   procedure Create
     (Temp : in out T.Temporary_Directory; Label : String;
      Path, Identity : out Unbounded_String; Project : out Positive) is
      Store : S.Store;
      View : R.Session;
   begin
      T.Create (Temp, Label);
      Path := To_Unbounded_String (T.Child (Temp, "state.db"));
      Ada.Directories.Create_Directory (T.Child (Temp, "project"));
      Project_Tools.Files.Write_Raw_File
        (T.Child (Temp, "project/alire.toml"), "name = ""snapshot_fixture""" & ASCII.LF
         & "version = ""0.1.0""" & ASCII.LF);
      S.Open (Store, To_String (Path));
      Project := S.Registry.Add_Project (Store, T.Child (Temp, "project"));
      S.Close (Store);
      R.Open (View, To_String (Path));
      Identity := To_Unbounded_String (R.Database_Identity (View));
      R.Close (View);
   end Create;

   procedure Refuse (Path, Identity : String) is
      Rejected : Boolean := False;
   begin
      begin
         declare
            Guard : constant Q.Guard := Q.Hold (Path, Identity);
         begin
            Assert (Q.Ready (Guard), "a returned guard cannot represent missing evidence");
         end;
      exception
         when Q.Refused | R.Reporting_Error | R.Schema_Error | R.Integrity_Error | R.Busy_Error =>
            Rejected := True;
      end;
      Assert (Rejected, "unproven quiescence request was accepted");
   end Refuse;

   procedure Check_Exclusion (Item : in out Fixture) is
      pragma Unreferenced (Item);
      Temp : T.Temporary_Directory;
      Path, Identity, Before : Unbounded_String;
      Project : Positive;
      View : R.Session;
      Store : S.Store;
   begin
      Create (Temp, "aq-snapshot-writers", Path, Identity, Project);
      Assert (Project = 1, "fixture project identity");
      S.Open (Store, To_String (Path), Create_If_Missing => False);
      Assert (Snapshot_Probe (To_String (Path), To_String (Identity)) = 23,
              "an existing writer must exclude an actual separate snapshot acquirer");
      S.Close (Store);
      Before := To_Unbounded_String (Digest (To_String (Path)));
      declare
         Guard : Q.Guard := Q.Hold (To_String (Path), To_String (Identity));
      begin
         Assert (Q.Ready (Guard) and then Q.Identity (Guard) = To_String (Identity)
                 and then Q.Schema_Version (Guard) = 8 and then Q.Snapshot_Identity (Guard) /= ""
                 and then Q.Generation (Guard) > 0
                 and then Q.Location (Guard) = Ada.Directories.Full_Name (To_String (Path)),
                 "guard retains validated producer identity, schema and snapshot generation");
         Assert (Writer (To_String (Path)) = 23, "held snapshot must exclude an actual separate writer");
         R.Open (View, To_String (Path));
         Assert (R.Database_Identity (View) = To_String (Identity), "shared readers retain the same owner identity");
         R.Close (View);
         Assert (Digest (To_String (Path)) = To_String (Before), "quiescence never changes authoritative bytes");
         Q.Release (Guard);
         Assert (not Q.Ready (Guard) and then Q.Identity (Guard) = "" and then Q.Schema_Version (Guard) = 0
                 and then Q.Generation (Guard) = 0 and then Q.Location (Guard) = ""
                 and then Q.Snapshot_Identity (Guard) = "",
                 "released guards expose no usable descriptor");
         Q.Release (Guard);
         Assert (Writer (To_String (Path)) = 0, "explicit release must permit a new writer");
      end;
      T.Cleanup (Temp);
   end Check_Exclusion;

   procedure Check_Refusals (Item : in out Fixture) is
      pragma Unreferenced (Item);
      Temp : T.Temporary_Directory;
      Path, Identity, Before : Unbounded_String;
      Project : Positive;
      Store : S.Store;
   begin
      Create (Temp, "aq-snapshot-refusals", Path, Identity, Project);
      Assert (Project = 1, "fixture project identity");
      Before := To_Unbounded_String (Digest (To_String (Path)));
      Refuse (T.Child (Temp, "missing.db"), To_String (Identity));
      Assert (not Ada.Directories.Exists (T.Child (Temp, "missing.db")), "missing state is never created");
      Refuse (To_String (Path), "");
      Refuse (To_String (Path), "different-owner-identity");
      Assert (Digest (To_String (Path)) = To_String (Before), "identity refusal preserves all state bytes");
      Assert (Writer (To_String (Path)) = 0, "failed acquisition must release its process lock");
      Project_Tools.Files.Write_Raw_File (To_String (Path) & ".wal", "explicit corrupt disposable WAL fixture");
      Refuse (To_String (Path), To_String (Identity));
      Assert (Digest (To_String (Path)) = To_String (Before)
              and then Project_Tools.Files.Read_Raw_File (To_String (Path) & ".wal")
                = "explicit corrupt disposable WAL fixture", "snapshot refusal never performs recovery");
      Ada.Directories.Delete_File (To_String (Path) & ".wal");
      S.Open (Store, To_String (Path), Create_If_Missing => False);
      S.Testing.Set_Schema_Version (Store, 7);
      S.Close (Store);
      Before := To_Unbounded_String (Digest (To_String (Path)));
      Refuse (To_String (Path), To_String (Identity));
      Assert (Digest (To_String (Path)) = To_String (Before), "unsupported schema is never migrated");
      T.Cleanup (Temp);
   end Check_Refusals;

   procedure Check_External_Work (Item : in out Fixture) is
      pragma Unreferenced (Item);
      Temp : T.Temporary_Directory;
      Path, Identity, Before : Unbounded_String;
      Project, Run : Positive;
      Store : S.Store;
   begin
      Create (Temp, "aq-snapshot-active-work", Path, Identity, Project);
      S.Open (Store, To_String (Path), Create_If_Missing => False);
      Run := S.Assessments.Start (Store, Project, "synthetic-source", "synthetic-policy");
      S.Close (Store);
      Before := To_Unbounded_String (Digest (To_String (Path)));
      Refuse (To_String (Path), To_String (Identity));
      Assert (Digest (To_String (Path)) = To_String (Before), "active-work refusal preserves the durable run");
      S.Open (Store, To_String (Path), Create_If_Missing => False);
      S.Assessments.Interrupt (Store, Run, "synthetic external worker explicitly stopped");
      S.Close (Store);
      declare
         Guard : constant Q.Guard := Q.Hold (To_String (Path), To_String (Identity));
      begin
         Assert (Q.Ready (Guard), "a terminal interrupted legacy run does not imply active external work");
      end;
      Assert (Writer (To_String (Path)) = 0, "scope finalization must release quiescence");
      T.Cleanup (Temp);
   end Check_External_Work;

   procedure Check_Operation_Journal (Item : in out Fixture) is
      pragma Unreferenced (Item);
      Temp : T.Temporary_Directory;
      Path, Identity : Unbounded_String;
      Project : Positive;
      Store : S.Store;
      Request : O.Assessment_Request;
      State : J.Snapshot;
      First, Second : O.Worker_Id;

      procedure Refuse_Current is
         Before : constant String := Digest (To_String (Path));
      begin
         Refuse (To_String (Path), To_String (Identity));
         Assert (Digest (To_String (Path)) = Before, "unresolved operation evidence is never rewritten");
      end Refuse_Current;

      procedure Accept_Current is
         Guard : constant Q.Guard := Q.Hold (To_String (Path), To_String (Identity));
      begin
         Assert (Q.Ready (Guard), "unlaunched or terminal operation permits a stable state snapshot");
      end Accept_Current;
   begin
      Create (Temp, "aq-snapshot-operation-journal", Path, Identity, Project);
      Assert (O.Parse_Operation_Id ("snapshot:fixture:1", Request.Operation), "fixture operation identity");
      Assert (O.Parse_Worker_Id ("snapshot-worker-first", First)
              and then O.Parse_Worker_Id ("snapshot-worker-second", Second), "fixture worker identities");
      Request.Database_Identity := Identity;
      Request.Project := O.Project_Id (Project);
      Request.Project_Path := To_Unbounded_String (T.Child (Temp, "project"));
      Request.Source_Fingerprint := To_Unbounded_String ("synthetic-source");
      Request.Policy_Fingerprint := To_Unbounded_String ("synthetic-policy");
      Request.Toolchain_Fingerprint := To_Unbounded_String ("synthetic-toolchain");
      Request.Dependency_Fingerprint := To_Unbounded_String ("synthetic-dependencies");
      Request.Profile_Fingerprint := To_Unbounded_String ("synthetic-profile");
      Request.Attempt_Identity := To_Unbounded_String ("synthetic-attempt");
      S.Open (Store, To_String (Path), Create_If_Missing => False);
      State := J.Prepare (Store, Request);
      Assert (State.State = O.Prepared, "fixture operation remains unlaunched");
      S.Close (Store);
      Accept_Current;
      S.Open (Store, To_String (Path), Create_If_Missing => False);
      State := J.Claim (Store, Request.Operation, First);
      Assert (State.State = O.Running, "fixture records live execution ownership");
      S.Close (Store);
      Refuse_Current;
      S.Open (Store, To_String (Path), Create_If_Missing => False);
      State := J.Interrupt (Store, Request.Operation, First, State.Fence, "synthetic unresolved worker shutdown");
      Assert (State.State = O.Interrupted, "fixture retains unresolved operation history");
      S.Close (Store);
      Refuse_Current;
      S.Open (Store, To_String (Path), Create_If_Missing => False);
      State := J.Claim (Store, Request.Operation, Second);
      Assert (State.State = O.Recovering, "fixture records active recovery ownership");
      S.Close (Store);
      Refuse_Current;
      S.Open (Store, To_String (Path), Create_If_Missing => False);
      State := J.Cancel (Store, Request.Operation, Second, State.Fence, "synthetic recovery reconciled cancellation");
      Assert (State.State = O.Cancelled, "fixture reaches a terminal operation without quality success");
      S.Close (Store);
      Accept_Current;
      T.Cleanup (Temp);
   end Check_Operation_Journal;

   function Suite return AUnit.Test_Suites.Access_Test_Suite is
      Result : constant AUnit.Test_Suites.Access_Test_Suite := new AUnit.Test_Suites.Test_Suite;
   begin
      Result.Add_Test (Caller.Create ("AQ snapshot excludes actual external writers", Check_Exclusion'Access));
      Result.Add_Test (Caller.Create ("AQ snapshot refuses unproven evidence without mutation", Check_Refusals'Access));
      Result.Add_Test (Caller.Create ("AQ snapshot refuses active external work", Check_External_Work'Access));
      Result.Add_Test
        (Caller.Create ("AQ snapshot checks durable operation ownership", Check_Operation_Journal'Access));
      return Result;
   end Suite;
   function Execute is new AUnit.Run.Test_Runner_With_Status (Suite);
   Reporter : AUnit.Reporter.Text.Text_Reporter;
begin
   if Ada.Command_Line.Argument_Count = 2 and then Ada.Command_Line.Argument (1) = "--try-writer" then
      declare
         Store : S.Store;
      begin
         S.Open (Store, Ada.Command_Line.Argument (2), Create_If_Missing => False);
         S.Close (Store);
      exception
         when S.Storage_Error => Ada.Command_Line.Set_Exit_Status (23);
      end;
      return;
   end if;
   if Ada.Command_Line.Argument_Count = 3 and then Ada.Command_Line.Argument (1) = "--try-snapshot" then
      begin
         declare
            Guard : constant Q.Guard := Q.Hold (Ada.Command_Line.Argument (2), Ada.Command_Line.Argument (3));
         begin
            if not Q.Ready (Guard) then Ada.Command_Line.Set_Exit_Status (24); end if;
         end;
      exception
         when Q.Refused | R.Reporting_Error | R.Schema_Error | R.Integrity_Error | R.Busy_Error =>
            Ada.Command_Line.Set_Exit_Status (23);
      end;
      return;
   end if;
   if Execute (Reporter) = AUnit.Failure then Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure); end if;
end Snapshot_Quiescence_Tests;
