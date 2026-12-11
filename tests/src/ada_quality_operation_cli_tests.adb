with Ada.Directories;
with Ada.Containers;
with Ada.Strings.Unbounded;
with Ada.Text_IO;
with AUnit.Assertions;
with Ada_Quality.Assessment_Operations;
with Ada_Quality.CLI;
with Ada_Quality.CLI_Arguments;
with Ada_Quality.Operation_Execution;
with Ada_Quality.Operation_Protocol;
with Ada_Quality.Policy;
with Ada_Quality.Storage.Assessments;
with Ada_Quality.Storage.Integrity;
with Ada_Quality.Storage.Operations;
with Ada_Quality.Storage.Registry;
with Ada_Quality.Storage.Testing;
with Ada_Quality.Reporting;
with Ada_Quality.Temporary_Directories;
with Jsonlib.Documents;
with Jsonlib.Errors;
with Jsonlib.Parsers;
with Project_Tools.Files;

package body Ada_Quality_Operation_CLI_Tests is
   use Ada.Strings.Unbounded;
   use AUnit.Assertions;
   use Jsonlib.Documents;
   package O renames Ada_Quality.Assessment_Operations;
   package P renames Ada_Quality.Operation_Protocol;
   package E renames Ada_Quality.Operation_Execution;
   package S renames Ada_Quality.Storage.Operations;
   package T renames Ada_Quality.Temporary_Directories;
   use type O.Operation_State;
   use type O.Fencing_Token;
   use type O.Request_Digest;
   use type Ada.Containers.Count_Type;
   use type Project_Tools.Files.Name_List;
   type Reply is record
      Code : Natural;
      Output, Errors : Unbounded_String;
   end record;

   procedure Run is
      Temp : T.Temporary_Directory;
      Store : Ada_Quality.Storage.Store;
      Root, Database_Path, Policy_Path, Request_Path : Unbounded_String;
      Policy : Ada_Quality.Policy.Quality_Policy := Ada_Quality.Policy.Default;
      Original : O.Assessment_Request;
      Project : Positive;
      LF : constant Character := ASCII.LF;

      procedure Write (Path, Text : String) is
      begin
         Project_Tools.Files.Write_Raw_File (Path, Text);
      end Write;

      function Invoke (Words : Project_Tools.Files.Name_List) return Reply is
         Saved_Out : constant Ada.Text_IO.File_Type := Ada.Text_IO.Current_Output;
         Saved_Error : constant Ada.Text_IO.File_Type := Ada.Text_IO.Current_Error;
         Output, Errors : Ada.Text_IO.File_Type;
         Out_Path : constant String := T.Child (Temp, "stdout.txt");
         Error_Path : constant String := T.Child (Temp, "stderr.txt");
         Code : Natural;
      begin
         Ada.Text_IO.Create (Output, Ada.Text_IO.Out_File, Out_Path);
         Ada.Text_IO.Create (Errors, Ada.Text_IO.Out_File, Error_Path);
         Ada.Text_IO.Set_Output (Output);
         Ada.Text_IO.Set_Error (Errors);
         Code := Ada_Quality.CLI.Run
           (Ada_Quality.CLI_Arguments.Create (Ada_Quality.CLI_Arguments.Argument_Array (Words)));
         Ada.Text_IO.Set_Output (Saved_Out);
         Ada.Text_IO.Set_Error (Saved_Error);
         Ada.Text_IO.Close (Output);
         Ada.Text_IO.Close (Errors);
         return (Code, To_Unbounded_String (Project_Tools.Files.Read_Raw_File (Out_Path)),
                 To_Unbounded_String (Project_Tools.Files.Read_Raw_File (Error_Path)));
      exception
         when others =>  --  AQ: audited exception boundary
            Ada.Text_IO.Set_Output (Saved_Out);
            Ada.Text_IO.Set_Error (Saved_Error);
            if Ada.Text_IO.Is_Open (Output) then Ada.Text_IO.Close (Output); end if;
            if Ada.Text_IO.Is_Open (Errors) then Ada.Text_IO.Close (Errors); end if;
            raise;
      end Invoke;

      procedure Check_Reply (Value : Reply; Code : Natural; Classification : String) is
         Doc : Document;
         Error : Jsonlib.Errors.Error_Info;
      begin
         Assert (Value.Code = Code, "unexpected operation exit class:" & Value.Code'Image
                 & " " & To_String (Value.Errors));
         Jsonlib.Parsers.Parse
           ((if Code = 0 or else Classification = "failed" then To_String (Value.Output)
             else To_String (Value.Errors)), Doc, Error);
         Assert (not Jsonlib.Errors.Failed (Error), "operation response is not strict JSON");
         Assert (Doc.As_String (Doc.Member (Doc.Root, "contract")) = P.Contract,
                 "operation response has the wrong contract discriminator");
         Assert (Doc.As_String (Doc.Member (Doc.Root, "classification")) = Classification,
                 "operation classification was inferred incorrectly from exit status");
      end Check_Reply;

      function Command (Action : String) return Project_Tools.Files.Name_List is
        ([To_Unbounded_String ("assessment-operation"), To_Unbounded_String (Action),
          To_Unbounded_String ("--database"), Database_Path]);

      function New_Request (Name : String) return O.Assessment_Request is
         Caller : O.Operation_Id;
         Expected : O.Assessment_Request;
         Before : Ada.Containers.Count_Type;
      begin
         Assert (O.Parse_Operation_Id (Name, Caller), "CLI fixture caller identity");
         Ada_Quality.Storage.Open (Store, To_String (Database_Path), Create_If_Missing => False);
         Expected := E.Bind_Request (Store, Caller, Project, Policy, "cli-attempt");
         Before := Ada_Quality.Storage.Assessments.History (Store).Length;
         Ada_Quality.Storage.Close (Store);
         declare
            Bound : constant Reply := Invoke (Command ("request") &
              [To_Unbounded_String ("--operation"), To_Unbounded_String (Name),
               To_Unbounded_String ("--project"), To_Unbounded_String (Project'Image),
               To_Unbounded_String ("--attempt"), To_Unbounded_String ("cli-attempt"),
               To_Unbounded_String ("--policy"), Policy_Path]);
         begin
            Assert (Bound.Code = 0, "CLI request binding failed: " & To_String (Bound.Errors));
            Ada_Quality.Storage.Open (Store, To_String (Database_Path), Create_If_Missing => False);
            Assert (Ada_Quality.Storage.Assessments.History (Store).Length = Before,
                    "request generation allocated execution work");
            Ada_Quality.Storage.Close (Store);
            declare
               Value : constant O.Assessment_Request := P.Parse_Request (To_String (Bound.Output));
            begin
               Assert (O.Digest (Value) = O.Digest (Expected), "CLI request duplicated or changed owner identities");
               return Value;
            end;
         end;
      end New_Request;

      procedure Check_Capabilities_And_Input is
         Doc : Document;
         Error : Jsonlib.Errors.Error_Info;
         Value : constant Reply := Invoke
           ([To_Unbounded_String ("assessment-operation"), To_Unbounded_String ("capabilities")]);
         Missing : constant String := T.Child (Temp, "not-created.db");
      begin
         Assert (Value.Code = 0
                 and then (for all Byte of To_String (Value.Errors) => Byte in ' ' | ASCII.LF | ASCII.CR | ASCII.HT),
                 "capabilities failed without requiring database access:" & Value.Code'Image
                 & " " & To_String (Value.Errors));
         Jsonlib.Parsers.Parse (To_String (Value.Output), Doc, Error);
         Assert (not Jsonlib.Errors.Failed (Error)
                 and then not Doc.As_Boolean (Doc.Member (Doc.Root, "candidate_source")),
                 "capabilities advertised an unqualified service");
         Check_Reply (Invoke
           ([To_Unbounded_String ("assessment-operation"), To_Unbounded_String ("status"),
             To_Unbounded_String ("--operation"), To_Unbounded_String ("missing"),
             To_Unbounded_String ("--database"), To_Unbounded_String (Missing)]), 4, "error");
         Assert (not Ada.Directories.Exists (Missing), "status created a missing database");
         Check_Reply (Invoke (Command ("status") &
           [To_Unbounded_String ("--operation"), To_Unbounded_String ("bad/id")]), 2, "error");
         Check_Reply (Invoke (Command ("status") &
           [To_Unbounded_String ("--operation"), To_Unbounded_String ("absent")]), 0, "absent");
         Check_Reply (Invoke (Command ("unknown")), 4, "error");
         Write (To_String (Request_Path), "{""schema_version"":2,""contract"":""assessment-operation-v1"","
                & """kind"":""assessment-operation-request"",""request"":{}}");
         Check_Reply (Invoke (Command ("start") &
           [To_Unbounded_String ("--request"), Request_Path, To_Unbounded_String ("--worker"),
            To_Unbounded_String ("cli-worker"), To_Unbounded_String ("--policy"), Policy_Path]), 4, "error");
      end Check_Capabilities_And_Input;

      procedure Check_Start_And_Replay is
         State : S.Snapshot;
         Id : Natural;
         Words : constant Project_Tools.Files.Name_List := Command ("start") &
           [To_Unbounded_String ("--request"), Request_Path, To_Unbounded_String ("--worker"),
            To_Unbounded_String ("cli-worker"), To_Unbounded_String ("--policy"), Policy_Path];
      begin
         Original := New_Request ("cli:start");
         Write (To_String (Request_Path), P.Render_Request (Original));
         --  Delivery fails after the real engine has published. Retrying must adopt its existing evidence.
         Check_Reply (Invoke (Words & [To_Unbounded_String ("--output"),
           To_Unbounded_String (T.Path (Temp))]), 2, "error");
         Ada_Quality.Storage.Open (Store, To_String (Database_Path), Create_If_Missing => False);
         State := S.Lookup (Store, Original.Operation);
         Assert (State.State = O.Completed, "response delivery failed before real assessment publication");
         Id := State.Run_Id;
         Ada_Quality.Storage.Close (Store);
         Write (To_String (Root) & "/README.md", "changed after publication" & LF);
         Check_Reply (Invoke (Words), 0, "completed");
         Check_Reply (Invoke (Command ("status") &
           [To_Unbounded_String ("--operation"), To_Unbounded_String (O.Image (Original.Operation))]), 0, "completed");
         Ada_Quality.Storage.Open (Store, To_String (Database_Path), Create_If_Missing => False);
         State := S.Lookup (Store, Original.Operation);
         Assert (State.Run_Id = Id and then State.Fence = 1
                 and then Ada_Quality.Storage.Assessments.History (Store).Length = 1,
                 "lost response replay allocated or executed another assessment");
         Ada_Quality.Storage.Integrity.Check (Store);
         Ada_Quality.Storage.Close (Store);
         Original.Source_Fingerprint := To_Unbounded_String ("conflicting-source");
         Write (To_String (Request_Path), P.Render_Request (Original));
         Check_Reply (Invoke (Words), 4, "error");
      end Check_Start_And_Replay;

      procedure Check_Cancel is
         Value : O.Assessment_Request := New_Request ("cli:cancel");
         State : S.Snapshot;
         Words : constant Project_Tools.Files.Name_List := Command ("cancel") &
           [To_Unbounded_String ("--operation"), To_Unbounded_String (O.Image (Value.Operation)),
            To_Unbounded_String ("--worker"), To_Unbounded_String ("cli-worker"),
            To_Unbounded_String ("--fence"), To_Unbounded_String ("0"),
            To_Unbounded_String ("--reason"), To_Unbounded_String ("explicit caller cancellation")];
      begin
         Ada_Quality.Storage.Open (Store, To_String (Database_Path), Create_If_Missing => False);
         State := S.Prepare (Store, Value);
         Assert (State.Created, "prepare cancellation fixture");
         Ada_Quality.Storage.Close (Store);
         Check_Reply (Invoke (Words), 0, "cancelled");
         Check_Reply (Invoke (Words), 0, "cancelled");
         Value := New_Request ("cli:stale-cancel");
         declare
            Worker : O.Worker_Id;
         begin
            Assert (O.Parse_Worker_Id ("cli-worker", Worker), "cancel worker fixture");
            Ada_Quality.Storage.Open (Store, To_String (Database_Path), Create_If_Missing => False);
            State := S.Prepare (Store, Value);
            Assert (State.Created, "prepare stale cancellation fixture");
            State := S.Claim (Store, Value.Operation, Worker);
            Assert (State.Fence = 1, "claim stale cancellation fixture");
            Ada_Quality.Storage.Close (Store);
         end;
         Check_Reply (Invoke (Command ("cancel") &
           [To_Unbounded_String ("--operation"), To_Unbounded_String (O.Image (Value.Operation)),
            To_Unbounded_String ("--worker"), To_Unbounded_String ("cli-worker"),
            To_Unbounded_String ("--fence"), To_Unbounded_String ("0"),
            To_Unbounded_String ("--reason"), To_Unbounded_String ("obsolete fence")]), 3, "error");
      end Check_Cancel;

      procedure Check_Recovery is
         Value : constant O.Assessment_Request := New_Request ("cli:recover");
         State : S.Snapshot;
         Worker : O.Worker_Id;
         Words : constant Project_Tools.Files.Name_List := Command ("recover") &
           [To_Unbounded_String ("--operation"), To_Unbounded_String (O.Image (Value.Operation)),
            To_Unbounded_String ("--worker"), To_Unbounded_String ("recovering-worker"),
            To_Unbounded_String ("--policy"), Policy_Path];
         Id : Natural;
      begin
         Assert (O.Parse_Worker_Id ("prior-worker", Worker), "recovery worker fixture");
         Ada_Quality.Storage.Open (Store, To_String (Database_Path), Create_If_Missing => False);
         State := S.Prepare (Store, Value);
         Assert (State.Created, "prepare recovery fixture");
         State := S.Claim (Store, Value.Operation, Worker, 1);
         Id := State.Run_Id;
         Ada_Quality.Storage.Close (Store);
         Check_Reply (Invoke (Words), 3, "error");
         delay 1.1;
         Check_Reply (Invoke (Words), 0, "completed");
         Ada_Quality.Storage.Open (Store, To_String (Database_Path), Create_If_Missing => False);
         State := S.Lookup (Store, Value.Operation);
         Assert (State.Run_Id = Id and then State.Fence = 2, "CLI recovery changed run or lost the ownership epoch");
         Ada_Quality.Storage.Close (Store);
      end Check_Recovery;

      procedure Check_Failed_And_Candidate is
         Value : O.Assessment_Request := New_Request ("cli:failed");
         Words : constant Project_Tools.Files.Name_List := Command ("start") &
           [To_Unbounded_String ("--request"), Request_Path, To_Unbounded_String ("--worker"),
            To_Unbounded_String ("cli-worker"), To_Unbounded_String ("--policy"), Policy_Path];
         Before : Ada.Containers.Count_Type;
      begin
         Value.Source_Fingerprint := To_Unbounded_String ("unavailable-requested-source");
         Write (To_String (Request_Path), P.Render_Request (Value));
         Check_Reply (Invoke (Words), 3, "failed");
         Check_Reply (Invoke (Words), 3, "failed");
         Value := New_Request ("cli:candidate");
         Value.Scope := O.Candidate_Source;
         Value.Scope_Identity := To_Unbounded_String ("candidate-1");
         Assert (O.Parse_Manifest_Digest ([1 .. 64 => '0'], Value.Candidate_Manifest), "candidate refusal fixture");
         Write (To_String (Request_Path), P.Render_Request (Value));
         Ada_Quality.Storage.Open (Store, To_String (Database_Path), Create_If_Missing => False);
         Before := Ada_Quality.Storage.Assessments.History (Store).Length;
         Ada_Quality.Storage.Close (Store);
         Check_Reply (Invoke (Words), 4, "error");
         Ada_Quality.Storage.Open (Store, To_String (Database_Path), Create_If_Missing => False);
         Assert (Ada_Quality.Storage.Assessments.History (Store).Length = Before
                 and then not S.Lookup (Store, Value.Operation).Found,
                 "unqualified candidate CLI request allocated work");
         Ada_Quality.Storage.Close (Store);
      end Check_Failed_And_Candidate;

      procedure Check_Unsupported_Database is
         Path : constant String := T.Child (Temp, "schema7.db");
         Legacy : Ada_Quality.Storage.Store;
         Refused : Boolean := False;
      begin
         Ada_Quality.Storage.Open (Legacy, Path);
         Ada_Quality.Storage.Testing.Set_Schema_Version (Legacy, 7);
         Ada_Quality.Storage.Close (Legacy);
         Check_Reply (Invoke
           ([To_Unbounded_String ("assessment-operation"), To_Unbounded_String ("status"),
             To_Unbounded_String ("--operation"), To_Unbounded_String ("absent"),
             To_Unbounded_String ("--database"), To_Unbounded_String (Path)]), 4, "error");
         declare
            Session : Ada_Quality.Reporting.Session;
         begin
            Ada_Quality.Reporting.Open (Session, Path);
         exception
            when Ada_Quality.Reporting.Schema_Error => Refused := True;
         end;
         Assert (Refused, "failed operation status implicitly migrated an unsupported schema");
      end Check_Unsupported_Database;

   begin
      T.Create (Temp, "assessment-operation-cli");
      Root := To_Unbounded_String (T.Child (Temp, "operation_fixture"));
      Database_Path := To_Unbounded_String (T.Child (Temp, "operations.db"));
      Policy_Path := To_Unbounded_String (T.Child (Temp, "policy.toml"));
      Request_Path := To_Unbounded_String (T.Child (Temp, "request.json"));
      Ada.Directories.Create_Path (To_String (Root) & "/src");
      Ada.Directories.Create_Path (To_String (Root) & "/alire");
      Write (To_String (Root) & "/alire.toml", "name = ""operation_fixture""" & LF & "version = ""0.1.0""" & LF
             & "description = ""Real operation CLI fixture""" & LF & "licenses = ""MIT""" & LF
             & "project-files = [""operation_fixture.gpr""]" & LF);
      Write (To_String (Root) & "/alire/alire.lock", "[solution.context]" & LF & "solved = true" & LF);
      Write (To_String (Root) & "/operation_fixture.gpr", "project Operation_Fixture is" & LF
             & "   for Source_Dirs use (""src"");" & LF & "   for Object_Dir use ""obj"";" & LF
             & "end Operation_Fixture;" & LF);
      Write (To_String (Root) & "/src/operation_fixture.ads", "--  Source for the actual native assessment engine." & LF
             & "package Operation_Fixture is" & LF & "   Answer : constant := 42;" & LF
             & "end Operation_Fixture;" & LF);
      Policy.Require_Clean_Worktree := False;
      Policy.Process_Timeout_Seconds := 5;
      Write (To_String (Policy_Path), Ada_Quality.Policy.Render (Policy));
      Ada_Quality.Storage.Open (Store, To_String (Database_Path));
      Project := Ada_Quality.Storage.Registry.Add_Project (Store, To_String (Root));
      Ada_Quality.Storage.Close (Store);
      Check_Capabilities_And_Input;
      Check_Start_And_Replay;
      Check_Cancel;
      Check_Recovery;
      Check_Failed_And_Candidate;
      Check_Unsupported_Database;
   end Run;
end Ada_Quality_Operation_CLI_Tests;
