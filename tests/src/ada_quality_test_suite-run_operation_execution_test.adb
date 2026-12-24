with Ada.Real_Time;

separate (Ada_Quality_Test_Suite)
procedure Run_Operation_Execution_Test is
   package E renames Ada_Quality.Operation_Execution;
   package O renames Ada_Quality.Assessment_Operations;
   package S renames Ada_Quality.Storage.Operations;
   package T renames Ada_Quality.Temporary_Directories;
   use type O.Operation_State;
   use type O.Fencing_Token;
   use type O.Lease_Instant;
   Temp : T.Temporary_Directory;
   Store : Ada_Quality.Storage.Store;
   Project : Positive;
   Caller : O.Operation_Id;
   Worker : O.Worker_Id;
   Value : Ada_Quality.Policy.Quality_Policy := Ada_Quality.Policy.Default;
   Request : O.Assessment_Request;
   State : S.Snapshot;
   Root : Ada.Strings.Unbounded.Unbounded_String;
   LF : constant Character := ASCII.LF;

   procedure Write (Name, Text : String) is
   begin
      Project_Tools.Files.Write_Raw_File (To_String (Root) & "/" & Name, Text);
   end Write;

   procedure Check_Changed_Source is
   begin
      Assert (O.Parse_Operation_Id ("execution:changed", Caller), "execution caller identity");
      Request := E.Bind_Request (Store, Caller, Project, Value, "attempt-1");
      Write ("README.md", "changed after request binding" & LF);
      State := E.Execute (Store, Request, Worker, Value);
      Assert (State.State = O.Failed and then State.Fence = 1,
              "changed source must produce durable failure before assessment execution");
      State := E.Execute (Store, Request, Worker, Value);
      Assert (State.State = O.Failed and then State.Fence = 1,
              "terminal failure replay acquired or executed again");
   end Check_Changed_Source;

   procedure Check_Dependency_Snapshot is
      package W renames Ada_Quality.Workspaces;
      package Inputs renames Ada_Quality.Operation_Inputs;
      Reference, Build : W.Workspace;
      Library : constant String := T.Child (Temp, "fixture_lib");
      Manifest : constant String := Ada_Quality.Bounded_Files.Read
        (To_String (Root) & "/alire.toml", Ada_Quality.Resource_Limits.Maximum_File_Bytes);
   begin
      Ada.Directories.Create_Path (Library & "/alire");
      Project_Tools.Files.Write_Raw_File
        (Library & "/alire.toml", "name = ""fixture_lib""" & LF & "version = ""0.1.0""" & LF
         & "description = ""Snapshot dependency fixture""" & LF & "licenses = ""MIT""" & LF);
      Project_Tools.Files.Write_Raw_File
        (Library & "/alire/alire.lock", "[solution.context]" & LF & "solved = true" & LF);
      Write ("alire.toml", Manifest & "[[pins]]" & LF & "fixture_lib = { path = ""../fixture_lib"" }" & LF);
      Assert (O.Parse_Operation_Id ("execution:snapshot", Caller), "snapshot caller identity");
      Request := E.Bind_Request (Store, Caller, Project, Value, "snapshot");
      W.Prepare (Reference, To_String (Root), "test-reference");
      Assert (Inputs.Snapshot_Matches (Request, Value, Reference), "snapshot lost registered pin identity");
      W.Prepare_Build (Build, Reference, "test-build");
      declare
         Pin : constant String := Ada.Directories.Containing_Directory (W.Path (Build)) & "/fixture_lib";
      begin
         Assert (Inputs.Snapshot_Matches (Request, Value, Build), "build did not inherit captured inputs");
         Project_Tools.Files.Write_Raw_File (Pin & "/alire/alire.lock", "changed build lock" & LF);
         Ada.Directories.Delete_File (Pin & "/alire.toml");
         Assert (Ada.Directories.Exists (Library & "/alire.toml"), "build removed live dependency");
      end;
      W.Cleanup (Build);
      Assert (Inputs.Snapshot_Matches (Request, Value, Reference), "build cleanup damaged the reference");
      Project_Tools.Files.Write_Raw_File (Library & "/README.md", "live change" & LF);
      Assert (not Inputs.Match (Request, Value), "live dependency edit was invisible");
      Assert (Inputs.Snapshot_Matches (Request, Value, Reference), "live edit invalidated a captured pin");
      Project_Tools.Files.Write_Raw_File
        (Ada.Directories.Containing_Directory (W.Path (Reference)) & "/fixture_lib/README.md", "tampered" & LF);
      Assert (not Inputs.Snapshot_Matches (Request, Value, Reference), "modified snapshot accepted");
      W.Cleanup (Reference);
      Write ("alire.toml", Manifest);
   end Check_Dependency_Snapshot;

   procedure Check_Existing_Engine is
      Run : Natural;
   begin
      Write ("operation_fixture.gpr", "project Operation_Fixture is" & LF
             & "   for Source_Dirs use (""src"");" & LF & "   for Object_Dir use ""obj"";" & LF
             & "   for Exec_Dir use ""bin"";" & LF & "   for Main use (""check_all.adb"");" & LF
             & "end Operation_Fixture;" & LF);
      Write ("src/check_all.adb", "procedure Check_All is" & LF
             & "   --  Bounded real child execution that crosses a heartbeat interval." & LF
             & "begin" & LF & "   delay 15.0;" & LF & "end Check_All;" & LF);
      Value.Process_Timeout_Seconds := 30;
      Assert (O.Parse_Operation_Id ("execution:real-engine", Caller), "real engine caller identity");
      Request := E.Bind_Request (Store, Caller, Project, Value, "attempt-2");
      Assert (Ada_Quality.Operation_Inputs.Match (Request, Value), "producer-derived request did not match itself");
      declare
         protected Observation is
            procedure Record_Result (Renewed : Boolean);
            function Passed return Boolean;
         private
            Saw_Renewal : Boolean := False;
         end Observation;
         protected body Observation is
            procedure Record_Result (Renewed : Boolean) is
            begin
               Saw_Renewal := Renewed;
            end Record_Result;
            function Passed return Boolean is (Saw_Renewal);
         end Observation;
         task Observer;
         task body Observer is
            use type Ada.Real_Time.Time;
            First : S.Snapshot;
            Later : S.Snapshot;

            function Read return S.Snapshot is
               Deadline : constant Ada.Real_Time.Time := Ada.Real_Time.Clock + Ada.Real_Time.Seconds (5);
            begin
               loop
                  begin
                     return S.Lookup (Store, Request.Operation);
                  exception
                     when S.Operation_Busy =>
                        if Ada.Real_Time.Clock >= Deadline then raise; end if;
                  end;
                  delay 0.01;
               end loop;
            end Read;
         begin
            delay 0.5;
            First := Read;
            declare
               Peer : Ada_Quality.Storage.Store;
            begin
               Ada_Quality.Storage.Open (Peer, T.Child (Temp, "operations.db"), Create_If_Missing => False);
               Ada_Quality.Storage.Registry.Add_Tag (Peer, Project, "concurrent");
               Ada_Quality.Storage.Close (Peer);
            end;
            delay 11.0;
            Later := Read;
            --  Publication must still describe the tree captured before the child started.
            Write ("README.md", "live edit during assessment" & LF);
            Observation.Record_Result
              (First.State = O.Running and then Later.State = O.Running and then First.Fence = 1
               and then Later.Fence = 1 and then Later.Lease_Expires_At > First.Lease_Expires_At);
         exception
            when others => Observation.Record_Result (False);  --  AQ: audited exception boundary
         end Observer;
      begin
         State := E.Execute (Store, Request, Worker, Value);
         while not Observer'Terminated loop delay 0.01; end loop;
         Assert (Observation.Passed, "real child execution did not retain and renew its live ownership fence; final="
                 & O.Image (State.State) & "; fence=" & State.Fence'Image);
      end;
      Assert (State.State = O.Completed,
              "existing assessment engine did not publish its complete outcome: " & O.Image (State.State));
      Assert (Ada_Quality.Storage.Registry.Has_Tag (Ada_Quality.Storage.Registry.Project (Store, Project),
                                                    "concurrent"), "concurrent registry update lost");
      Run := State.Run_Id;
      Write ("README.md", "source changed after terminal publication" & LF);
      State := E.Execute (Store, Request, Worker, Value);
      Assert (State.State = O.Completed and then State.Run_Id = Run and then State.Fence = 1,
              "terminal replay re-bound changed source or repeated assessment execution");
      Ada_Quality.Storage.Integrity.Check (Store);
   end Check_Existing_Engine;

   procedure Check_Input_Bindings is
      Lock_Path : constant String := To_String (Root) & "/alire/alire.lock";
      Original_Lock : constant String := Ada_Quality.Bounded_Files.Read
        (Lock_Path, Ada_Quality.Resource_Limits.Maximum_File_Bytes);
      Before : constant String := Ada_Quality.Operation_Inputs.Dependencies (To_String (Root));
      Changed : Ada_Quality.Policy.Quality_Policy := Value;
      Refused : Boolean := False;
   begin
      Changed.Maximum_Output_Bytes := Changed.Maximum_Output_Bytes + 1;
      Assert (Ada_Quality.Operation_Inputs.Profile (Value) /= Ada_Quality.Operation_Inputs.Profile (Changed),
              "resolved resource limits did not change the execution profile identity");
      Write ("alire/alire.lock", "[solution.context]" & LF & "solved = false" & LF);
      begin
         declare
            Unexpected : constant String := Ada_Quality.Operation_Inputs.Dependencies (To_String (Root));
            pragma Unreferenced (Unexpected);
         begin
            null;
         end;
      exception
         when O.Invalid_Request => Refused := True;
      end;
      Assert (Refused, "an unsolved lock was accepted as authoritative dependency evidence");
      Write ("alire/alire.lock", Original_Lock);
      Assert (Ada_Quality.Operation_Inputs.Dependencies (To_String (Root)) = Before,
              "restoring exact dependency bytes did not restore their identity");
      Ada.Directories.Delete_File (Lock_Path);
      Refused := False;
      begin
         declare
            Unexpected : constant String := Ada_Quality.Operation_Inputs.Dependencies (To_String (Root));
            pragma Unreferenced (Unexpected);
         begin
            null;
         end;
      exception
         when O.Invalid_Request => Refused := True;
      end;
      Write ("alire/alire.lock", Original_Lock);
      Assert (Refused, "missing dependency evidence did not produce the supported request error");
      Ada_Quality.Storage.Registry.Set_Enabled (Store, Project, False);
      Refused := False;
      begin
         Request := E.Bind_Request (Store, Caller, Project, Value, "disabled-attempt");
      exception
         when O.Invalid_Request => Refused := True;
      end;
      Ada_Quality.Storage.Registry.Set_Enabled (Store, Project, True);
      Assert (Refused, "disabled project was rebound for execution");
   end Check_Input_Bindings;
begin
   T.Create (Temp, "assessment-operation-execution");
   Root := To_Unbounded_String (T.Child (Temp, "operation_fixture"));
   Ada.Directories.Create_Path (To_String (Root) & "/src");
   Ada.Directories.Create_Path (To_String (Root) & "/alire");
   Write ("alire.toml", "name = ""operation_fixture""" & LF & "version = ""0.1.0""" & LF
          & "description = ""Real assessment operation execution fixture""" & LF
          & "licenses = ""MIT""" & LF
          & "project-files = [""operation_fixture.gpr""]" & LF);
   Write ("alire/alire.lock", "[solution.context]" & LF & "solved = true" & LF);
   Write ("operation_fixture.gpr", "project Operation_Fixture is" & LF
          & "   for Source_Dirs use (""src"");" & LF & "   for Object_Dir use ""obj"";" & LF
          & "end Operation_Fixture;" & LF);
   Write ("src/operation_fixture.ads", "--  A real source fixture for the existing measurement engine." & LF
          & "package Operation_Fixture is" & LF & "   Answer : constant := 42;" & LF
          & "end Operation_Fixture;" & LF);
   Ada_Quality.Storage.Open (Store, T.Child (Temp, "operations.db"));
   Project := Ada_Quality.Storage.Registry.Add_Project (Store, To_String (Root));
   Value.Require_Clean_Worktree := False;
   Value.Process_Timeout_Seconds := 5;
   Assert (O.Parse_Worker_Id ("execution-worker", Worker), "execution worker identity");
   Check_Changed_Source;
   Check_Input_Bindings;
   Check_Dependency_Snapshot;
   Check_Existing_Engine;
   Ada_Quality.Storage.Close (Store);
end Run_Operation_Execution_Test;
