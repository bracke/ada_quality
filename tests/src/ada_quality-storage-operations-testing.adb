with Ada.Directories;
with Ada.Exceptions;
with Ada.Real_Time;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;
with AUnit.Assertions;
with Ada_Quality.Persistence;
with Ada_Quality.Operation_Journal;
with Ada_Quality.Reporting;
with Ada_Quality.Storage.Assessments;
with Ada_Quality.Storage.Integrity;
with Ada_Quality.Storage.Registry;
with Ada_Quality.Storage.Testing;
with Ada_Quality.Storage.Transfer;
with Ada_Quality.Temporary_Directories;
with Database;
with Database.Catalog;
with Database.Predicates;
with Database.Transactions;
with Project_Tools.Files;

package body Ada_Quality.Storage.Operations.Testing is
   use Ada.Strings.Unbounded;
   use AUnit.Assertions;
   use type Ada.Containers.Count_Type;
   use type O.Request_Digest;
   use type O.Operation_State;
   use type O.Fencing_Token;
   package S renames Ada_Quality.Storage;
   package A renames S.Assessments;
   package I renames S.Integrity;
   package R renames S.Registry;
   package F renames S.Testing;
   package P renames Ada_Quality.Persistence;
   package D renames Ada.Directories;
   package T renames Ada_Quality.Temporary_Directories;
   LF : constant Character := ASCII.LF;

   procedure Check_Durable_Leases (Item : in out S.Store; Request : O.Assessment_Request; Path : String) is separate;
   procedure Check_Preparation_Migration (Item : in out S.Store; Path : String) is separate;

   procedure Check_Durable_Preparation is
      Temp : T.Temporary_Directory;
      Item : S.Store;
      Root, Path : Unbounded_String;
      Project : Positive := 1;

      function Request_For (Caller : String) return O.Assessment_Request is
         Value : O.Assessment_Request;
      begin
         Assert (O.Parse_Operation_Id (Caller, Value.Operation), "parse durable caller identity");
         Value.Database_Identity := To_Unbounded_String (Database_Identity (Item));
         Value.Project := O.Project_Id (Project);
         Value.Project_Path := Root;
         Value.Source_Fingerprint := To_Unbounded_String ("source-1");
         Value.Policy_Fingerprint := To_Unbounded_String ("policy-1");
         Value.Toolchain_Fingerprint := To_Unbounded_String ("toolchain-1");
         Value.Dependency_Fingerprint := To_Unbounded_String ("dependencies-1");
         Value.Profile_Fingerprint := To_Unbounded_String ("profile-1");
         Value.Attempt_Identity := To_Unbounded_String ("attempt-1");
         return Value;
      end Request_For;

      procedure Check_Replay_And_Conflicts is
         Request : O.Assessment_Request := Request_For ("qm:durable:1");
         First : constant Snapshot := Prepare (Item, Request);
         Refused : Boolean := False;
      begin
         Assert (First.Found and then First.Created and then First.Run_Id = 1
                 and then First.State = O.Prepared and then First.Fence = 0,
                 "preparation must allocate an unowned intent, not completed quality evidence");
         S.Close (Item);
         S.Open (Item, To_String (Path), Create_If_Missing => False);
         declare
            Replayed : constant Snapshot := Prepare (Item, Request);
            Read_Back : constant Snapshot := Lookup (Item, Request.Operation);
         begin
            Assert (Replayed.Found and then not Replayed.Created and then Replayed.Run_Id = First.Run_Id
                    and then Replayed.Digest = First.Digest and then Read_Back.Digest = First.Digest,
                    "restart and lost response replay must resolve the exact original run");
            Assert (A.History (Item).Length = 1 and then A.Events (Item).Length = 1,
                    "replay allocated another assessment or legacy start event");
         end;
         Request.Source_Fingerprint := To_Unbounded_String ("conflicting-source");
         begin
            declare
               Unexpected : constant Snapshot := Prepare (Item, Request);
               pragma Unreferenced (Unexpected);
            begin
               null;
            end;
         exception
            when Operation_Conflict => Refused := True;
         end;
         Assert (Refused and then A.History (Item).Length = 1, "conflicting caller request mutated allocation");
         I.Check (Item);
      end Check_Replay_And_Conflicts;

      procedure Check_Rollback is
         Request : constant O.Assessment_Request := Request_For ("qm:durable:2");
         Refused : Boolean := False;
      begin
         F.Inject_Next_Fault (Item, F.Assessment_Start);
         begin
            declare
               Unexpected : constant Snapshot := Prepare (Item, Request);
               pragma Unreferenced (Unexpected);
            begin
               null;
            end;
         exception
            when S.Storage_Error => Refused := True;
         end;
         S.Close (Item);
         S.Open (Item, To_String (Path), Create_If_Missing => False);
         Assert (Refused and then not Lookup (Item, Request.Operation).Found and then A.History (Item).Length = 1,
                 "failed commit must roll back request, run and both initial events together");
         declare
            Retried : constant Snapshot := Prepare (Item, Request);
         begin
            Assert (Retried.Created and then Retried.Run_Id = 2, "retry did not allocate one clean durable run");
         end;
         I.Check (Item);
      end Check_Rollback;

      procedure Check_Legacy_Guards is
         Request : constant O.Assessment_Request := Request_For ("qm:durable:1");
         Held : constant Snapshot := Lookup (Item, Request.Operation);
         Value : Ada_Quality.Types.Assessment;
         Refused : Boolean := False;
         Legacy : Positive;
         Recovered : Natural;
      begin
         begin
            A.Interrupt (Item, Positive (Held.Run_Id), "unfenced caller");
         exception
            when Error : S.Storage_Error =>
               Refused := Ada.Strings.Fixed.Index (Ada.Exceptions.Exception_Message (Error), "fenced") > 0;
         end;
         Assert (Refused, "legacy interruption bypassed operation ownership");
         Refused := False;
         Value.Id := Held.Run_Id;
         begin
            declare
               Unexpected : constant Positive := A.Publish (Item, Value);
               pragma Unreferenced (Unexpected);
            begin
               null;
            end;
         exception
            when Error : S.Storage_Error =>
               Refused := Ada.Strings.Fixed.Index (Ada.Exceptions.Exception_Message (Error), "fenced") > 0;
         end;
         Assert (Refused, "legacy publication bypassed the required fenced publisher");
         Legacy := A.Start (Item, Project, "legacy-source", "legacy-policy");
         A.Recover (Item, Recovered);
         Assert (Recovered = 1 and then not Is_Managed_Run (Item, Legacy),
                 "legacy recovery must recover its own run and preserve operation-owned runs");
         Assert (Lookup (Item, Request.Operation).State = O.Prepared, "legacy recovery rewrote operation intent");
         I.Check (Item);
      end Check_Legacy_Guards;

      procedure Check_Concurrent_Callers is
         Request : constant O.Assessment_Request := Request_For ("qm:durable:concurrent");
         protected Counts is
            procedure Record_Result (Created, Busy, Error : Boolean);
            function Valid return Boolean;
         private
            Creations, Returns, Errors : Natural := 0;
         end Counts;
         protected body Counts is
            procedure Record_Result (Created, Busy, Error : Boolean) is
               pragma Unreferenced (Busy);
            begin
               Returns := Returns + 1;
               if Created then Creations := Creations + 1; end if;
               if Error then Errors := Errors + 1; end if;
            end Record_Result;
            function Valid return Boolean is (Creations = 1 and then Returns = 2 and then Errors = 0);
         end Counts;
         task type Caller is
            entry Start;
         end Caller;
         task body Caller is
         begin
            accept Start;
            declare
               Result : constant Snapshot := Prepare (Item, Request);
            begin
               Counts.Record_Result (Result.Created, False, False);
            end;
         exception
            when Operation_Busy => Counts.Record_Result (False, True, False);
            when others =>  --  AQ: audited exception boundary
               Counts.Record_Result (False, False, True);
         end Caller;
      begin
         declare
            First, Second : Caller;
         begin
            First.Start;
            Second.Start;
         end;
         Assert (Counts.Valid and then Lookup (Item, Request.Operation).Found,
                 "concurrent callers must allocate once and replay or explicitly defer the other caller");
         I.Check (Item);
      end Check_Concurrent_Callers;

      procedure Check_Busy_Guard is
         Request : constant O.Assessment_Request := Request_For ("qm:durable:busy");
         Granted, Refused : Boolean := False;
      begin
         select
            Item.Operation_Control.Seize;
            Granted := True;
         else
            null;
         end select;
         Assert (Granted, "take the owned test gate");
         begin
            declare
               Unexpected : constant Snapshot := Prepare (Item, Request);
               pragma Unreferenced (Unexpected);
            begin
               null;
            end;
         exception
            when Operation_Busy => Refused := True;
         end;
         Item.Operation_Control.Release;
         Assert (Refused and then not Lookup (Item, Request.Operation).Found,
                 "a busy operation call must return explicitly without writing intent");
      end Check_Busy_Guard;

      procedure Check_Aborted_Caller is
         use type Ada.Real_Time.Time;
         Request : constant O.Assessment_Request := Request_For ("qm:durable:aborted");
         Tx : Database.Transactions.Transaction;
         Held : Boolean := False;
         Deadline : constant Ada.Real_Time.Time := Ada.Real_Time.Clock + Ada.Real_Time.Seconds (10);
         task Caller is
            entry Start;
         end Caller;
         task body Caller is
         begin
            accept Start;
            declare
               Result : constant Snapshot := Prepare (Item, Request);
               pragma Unreferenced (Result);
            begin
               null;
            end;
         end Caller;
      begin
         Database.Transactions.Begin_Write (Item.DB, Tx);
         Caller.Start;
         loop
            declare
               Granted : Boolean := False;
            begin
               select
                  Item.Operation_Control.Seize;
                  Granted := True;
               else
                  null;
               end select;
               Held := not Granted;
               if Granted then Item.Operation_Control.Release; end if;
            end;
            exit when Held or else Ada.Real_Time.Clock >= Deadline;
            delay 0.001;
         end loop;
         abort Caller;
         Database.Transactions.Rollback (Tx);
         Assert (Held, "aborted-call fixture did not reach the blocked database transaction");
         --  Waiting for task termination makes controlled finalization observable.
         while not Caller'Terminated loop
            Assert (Ada.Real_Time.Clock < Deadline, "aborted operation caller failed to terminate");
            delay 0.001;
         end loop;
         Assert (not Lookup (Item, Request.Operation).Found,
                 "an aborted caller committed a prepared allocation");
         declare
            Retried : constant Snapshot := Prepare (Item, Request);
         begin
            Assert (Retried.Created, "aborting a blocked caller stranded its operation guard");
         end;
         I.Check (Item);
      end Check_Aborted_Caller;

      procedure Check_Current_Ownership is
         Existing : constant O.Assessment_Request := Request_For ("qm:durable:1");
         Request : constant O.Assessment_Request := Request_For ("qm:durable:cache");
         Known : constant Snapshot := Lookup (Item, Existing.Operation);
         Refused : Boolean := False;
      begin
         Assert (Is_Managed_Run (Item, Positive (Known.Run_Id)), "inspect existing operation ownership");
         declare
            Created : constant Snapshot := Prepare (Item, Request);
         begin
            Assert (Is_Managed_Run (Item, Positive (Created.Run_Id)),
                    "new committed allocation was missing from the current operation journal");
            begin
               A.Interrupt (Item, Positive (Created.Run_Id), "prior inspection must not authorize this");
            exception
               when S.Storage_Error => Refused := True;
            end;
            Assert (Refused, "a prior ownership inspection permitted unfenced interruption of a new run");
         end;
      end Check_Current_Ownership;

      procedure Check_Request_Boundaries is
         Request : O.Assessment_Request := Request_For ("qm:durable:invalid");
         Refused : Boolean := False;
      begin
         Request.Database_Identity := To_Unbounded_String ("another-database");
         begin
            declare
               Unexpected : constant Snapshot := Prepare (Item, Request);
               pragma Unreferenced (Unexpected);
            begin
               null;
            end;
         exception
            when Operation_Conflict => Refused := True;
         end;
         Assert (Refused and then not Lookup (Item, Request.Operation).Found,
                 "database substitution allocated work");
         Request := Request_For ("qm:durable:invalid");
         Request.Project_Path := To_Unbounded_String (To_String (Root) & "/another");
         Refused := False;
         begin
            declare
               Unexpected : constant Snapshot := Prepare (Item, Request);
               pragma Unreferenced (Unexpected);
            begin
               null;
            end;
         exception
            when S.Storage_Error => Refused := True;
         end;
         Assert (Refused and then not Lookup (Item, Request.Operation).Found,
                 "project path substitution allocated work");
         Request := Request_For ("qm:durable:candidate");
         Request.Scope := O.Candidate_Source;
         Request.Scope_Identity := To_Unbounded_String ("candidate-1");
         Assert (O.Parse_Manifest_Digest ([1 .. 64 => '0'], Request.Candidate_Manifest), "candidate boundary fixture");
         Refused := False;
         begin
            declare
               Unexpected : constant Snapshot := Prepare (Item, Request);
               pragma Unreferenced (Unexpected);
            begin
               null;
            end;
         exception
            when S.Storage_Error => Refused := True;
         end;
         Assert (Refused and then not Lookup (Item, Request.Operation).Found,
                 "unqualified candidate scope allocated work");
         R.Set_Enabled (Item, Project, False);
         Request := Request_For ("qm:durable:1");
         Assert (Prepare (Item, Request).Found, "disabling a project lost its existing caller receipt");
         Request := Request_For ("qm:durable:disabled");
         Refused := False;
         begin
            declare
               Unexpected : constant Snapshot := Prepare (Item, Request);
               pragma Unreferenced (Unexpected);
            begin
               null;
            end;
         exception
            when S.Storage_Error => Refused := True;
         end;
         Assert (Refused and then not Lookup (Item, Request.Operation).Found,
                 "disabled project accepted a new operation");
         R.Set_Enabled (Item, Project, True);
      end Check_Request_Boundaries;

      procedure Check_Transfer_Guards is
         Other : S.Store;
         Other_Path : constant String := T.Child (Temp, "other.db");
         Snapshot_Path : constant String := T.Child (Temp, "operations-snapshot");
         Restored_Path : constant String := T.Child (Temp, "restored.db");
         Request : constant O.Assessment_Request := Request_For ("qm:durable:1");
         Original : constant Snapshot := Lookup (Item, Request.Operation);
         Projects, Assessments : Natural;
         Refused : Boolean := False;
      begin
         S.Open (Other, Other_Path);
         S.Close (Other);
         begin
            S.Transfer.Merge (Item, Other_Path, Projects, Assessments);
         exception
            when S.Storage_Error => Refused := True;
         end;
         Assert (Refused and then Lookup (Item, Request.Operation).Digest = Original.Digest,
                 "merge into an operation-bearing target changed its caller binding");
         S.Transfer.Backup (Item, Snapshot_Path);
         S.Transfer.Restore (Snapshot_Path, Restored_Path);
         S.Open (Other, Other_Path, Create_If_Missing => False);
         Refused := False;
         begin
            S.Transfer.Merge (Other, Restored_Path, Projects, Assessments);
         exception
            when S.Storage_Error => Refused := True;
         end;
         Assert (Refused and then A.History (Other).Is_Empty and then R.Projects (Other).Is_Empty,
                 "merge dropped the operation journal while importing its assessment rows");
         S.Close (Other);
         S.Open (Other, Restored_Path, Create_If_Missing => False);
         Assert (Database_Identity (Other) = To_String (Request.Database_Identity)
                 and then Lookup (Other, Request.Operation).Digest = Original.Digest,
                 "identity-preserving restore changed a durable operation binding");
         I.Check (Other);
         S.Close (Other);
      end Check_Transfer_Guards;

      procedure Check_Migration_Rollback is
         Legacy_Path : constant String := T.Child (Temp, "schema6.db");
         Legacy_Id : constant String := "11111111-2222-4333-8444-555555555555";
         Raw : Database.Handle;
         Tables : S.Schema_Array;
         Tx : Database.Transactions.Transaction;
         Legacy_Store : S.Store;
         Refused : Boolean := False;

         procedure Insert (Table : Positive; Row : P.Entity) is
         begin
            Require_OK (P.Entity_Tables.Insert (Tx, Raw, Tables (Table), Row), "construct genuine schema-6 fixture");
         end Insert;

         procedure Create_Legacy is
         begin
            Database.Create (Raw, P.Encode (Legacy_Path));
            Require_OK (Database.Last_Result (Raw), "create schema-6 database");
            Database.Transactions.Begin_Write (Raw, Tx);
            for Table in 1 .. P.Legacy_Table_Count loop
               Tables (Table) := P.New_Schema (P.Table_Name (Table));
               Require_OK (P.Entity_Tables.Register (Tx, Raw, Tables (Table)), "register legacy table");
            end loop;
            Insert (P.Metadata_Table,
              (1, 0, P.WW ("schema_version"), P.WW ("database_id=" & Legacy_Id), P.WW ("6"), True));
            Insert (P.Projects_Table,
              (1, 0, P.WW ("ada_project"), P.WW ("registered"), P.WW (P.Project_Payload (To_String (Root), "")), True));
            Insert (P.Assessments_Table,
              (91, 1, P.WW ("assessment"), P.WW ("running"),
               P.WW (P.Assessment_Payload
                 ("historical-source", "historical-policy", "", Started_At => P.UTC_Now)), False));
            Insert (P.Events_Table,
              (76, 91, P.WW ("started"), P.WW ("running"), P.WW ("historical event bytes"), True));
            Require_OK (Database.Transactions.Commit (Tx), "commit schema-6 fixture");
            Database.Close (Raw);
         end Create_Legacy;

         procedure Verify_Rollback is
            Metadata, Run : P.Entity;
         begin
            Database.Open_Read_Only (Raw, P.Encode (Legacy_Path));
            Require_OK (Database.Last_Result (Raw), "inspect failed migration read-only");
            Assert (Database.Catalog.Table_Count (Database.Catalog_State_Key (Raw)) = P.Legacy_Table_Count,
                    "failed migration retained partially registered operation tables");
            Database.Transactions.Begin_Read (Raw, Tx);
            Require_OK (P.Entity_Tables.Find (Tx, Raw, Tables (P.Metadata_Table), 1, Metadata), "read legacy metadata");
            Require_OK (P.Entity_Tables.Find (Tx, Raw, Tables (P.Assessments_Table), 91, Run), "read historical run");
            Assert (P.S (Metadata.Payload) = "6" and then P.Database_Identity (Metadata) = Legacy_Id,
                    "failed migration rewrote the version or authoritative database identity");
            Assert (Run.Id = 91 and then P.Field (P.S (Run.Payload), "source") = "historical-source",
                    "failed migration rewrote historical evidence");
            Require_OK (Database.Transactions.Commit (Tx), "complete failed migration inspection");
            Database.Close (Raw);
         end Verify_Rollback;
      begin
         Create_Legacy;
         F.Inject_Next_Fault (Legacy_Store, F.Schema_Migration);
         begin
            S.Open (Legacy_Store, Legacy_Path, Create_If_Missing => False);
         exception
            when Error : S.Storage_Error =>
               Refused := Ada.Strings.Fixed.Index
                 (Ada.Exceptions.Exception_Message (Error), "SCHEMA_MIGRATION_COMMIT") > 0;
         end;
         Assert (Refused and then not S.Is_Open (Legacy_Store), "migration did not stop at the injected commit fault");
         Verify_Rollback;
         S.Open (Legacy_Store, Legacy_Path, Create_If_Missing => False);
         Assert (I.Schema_Version (Legacy_Store) = 8 and then Database_Identity (Legacy_Store) = Legacy_Id,
                 "migration retry changed the authoritative database identity");
         Assert (A.History (Legacy_Store).Length = 1 and then A.History (Legacy_Store).First_Element.Id = 91,
                 "migration retry changed historical run identity");
         Assert (A.Events (Legacy_Store).First_Element.Id = 76,
                 "migration retry rewrote historical lifecycle identities");
         I.Check (Legacy_Store);
         S.Close (Legacy_Store);
      exception
         when others =>  --  AQ: audited exception boundary
            if Database.Transactions.Is_Active (Tx) then Database.Transactions.Rollback (Tx); end if;
            if Database.Is_Open (Raw) then Database.Close (Raw); end if;
            S.Close (Legacy_Store);
            raise;
      end Check_Migration_Rollback;
   begin
      T.Create (Temp, "assessment-operation-preparation");
      Root := To_Unbounded_String (T.Child (Temp, "project"));
      Path := To_Unbounded_String (T.Child (Temp, "operations.db"));
      D.Create_Path (To_String (Root));
      Project_Tools.Files.Write_Text_File
        (To_String (Root) & "/alire.toml", "name = ""operation_fixture""" & LF & "version = ""0.1.0""" & LF);
      S.Open (Item, To_String (Path));
      Project := R.Add_Project (Item, To_String (Root));
      Check_Replay_And_Conflicts;
      Check_Rollback;
      Check_Legacy_Guards;
      Check_Concurrent_Callers;
      Check_Busy_Guard;
      Check_Aborted_Caller;
      Check_Current_Ownership;
      Check_Request_Boundaries;
      Check_Transfer_Guards;
      Check_Migration_Rollback;
      Check_Preparation_Migration (Item, To_String (Path));
      Check_Durable_Leases (Item, Request_For ("qm:durable:leases"), To_String (Path));
      S.Close (Item);
      declare
         Session : Ada_Quality.Reporting.Session;
      begin
         Ada_Quality.Reporting.Open (Session, To_String (Path));
         Assert (Ada_Quality.Reporting.Has_Operations (Session),
                 "validated read-only snapshot lost its operation journal");
      end;
   end Check_Durable_Preparation;
end Ada_Quality.Storage.Operations.Testing;
