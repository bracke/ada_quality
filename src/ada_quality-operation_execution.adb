with Ada.Exceptions;
with Ada.Strings.Unbounded;
with Ada_Quality.Operation_Journal;
with Ada_Quality.Checks;
with Ada_Quality.Operation_Inputs;
with Ada_Quality.Storage.Registry;
with Ada_Quality.Types;
with Ada_Quality.Workspaces;

package body Ada_Quality.Operation_Execution is
   use Ada.Strings.Unbounded;
   use type O.Operation_State;
   use type O.Validation_Code;
   use type O.Assessment_Scope;
   package S renames Storage.Operations;

   function Bind_Subject
     (Item : in out Storage.Store; Operation : O.Operation_Id; Project : Positive;
      Value : Policy.Quality_Policy; Attempt : String;
      Source : Candidate_Sources.View := Candidate_Sources.No_Candidate) return O.Assessment_Request
   is
      Registered : constant Storage.Project_Info := Storage.Registry.Project (Item, Project);
      Root : constant String := To_String (Registered.Path);
      Request : O.Assessment_Request;
      Is_Candidate : constant Boolean := Candidate_Sources.Identity (Source)'Length > 0;
   begin
      if not Registered.Enabled or else Registered.Removed then
         raise O.Invalid_Request with "assessment requires an enabled registered project";
      end if;
      if Is_Candidate and then
        (Candidate_Sources.Registered_Path (Source) /= Root or else not Candidate_Sources.Is_Current (Source))
      then
         raise O.Invalid_Request with "candidate does not bind the exact current registered project";
      end if;
      Request.Operation := Operation;
      Request.Database_Identity := To_Unbounded_String (S.Database_Identity (Item));
      Request.Project := O.Project_Id (Project);
      Request.Project_Path := Registered.Path;
      if Is_Candidate then
         Request.Scope := O.Candidate_Source;
         Request.Scope_Identity := To_Unbounded_String (Candidate_Sources.Identity (Source));
         Request.Candidate_Manifest := Candidate_Sources.Manifest (Source);
      end if;
      Request.Source_Fingerprint := To_Unbounded_String
        (if Is_Candidate then Candidate_Sources.Fingerprint (Source) else Checks.Source_Fingerprint (Root));
      Request.Policy_Fingerprint := To_Unbounded_String (Policy.Fingerprint (Value));
      Request.Toolchain_Fingerprint := To_Unbounded_String (Checks.Current_Toolchain_Fingerprint (Root));
      Request.Dependency_Fingerprint := To_Unbounded_String (Operation_Inputs.Dependencies (Root, Source));
      Request.Profile_Fingerprint := To_Unbounded_String
        (if Is_Candidate then Operation_Inputs.Candidate_Profile (Value, Source) else Operation_Inputs.Profile (Value));
      Request.Attempt_Identity := To_Unbounded_String (Attempt);
      declare
         Validation : constant O.Validation_Result := O.Validate (Request);
      begin
         if Validation.Code /= O.Valid_Request then
            raise O.Invalid_Request with Validation.Code'Image & " in " & Validation.Field'Image;
         end if;
      end;
      return Request;
   end Bind_Subject;

   function Bind_Request
     (Item : in out Storage.Store; Operation : O.Operation_Id; Project : Positive;
      Value : Policy.Quality_Policy; Attempt : String) return O.Assessment_Request
   is (Bind_Subject (Item, Operation, Project, Value, Attempt));

   function Bind_Candidate_Request
     (Item : in out Storage.Store; Operation : O.Operation_Id; Project : Positive;
      Source : Candidate_Sources.View; Value : Policy.Quality_Policy; Attempt : String)
      return O.Assessment_Request
   is
   begin
      if Candidate_Sources.Identity (Source)'Length = 0 then
         raise O.Invalid_Request with "candidate request requires complete immutable source evidence";
      end if;
      return Bind_Subject (Item, Operation, Project, Value, Attempt, Source);
   end Bind_Candidate_Request;

   function Execute_Subject
     (Item : in out Storage.Store; Request : O.Assessment_Request; Worker : O.Worker_Id;
      Value : Policy.Quality_Policy; Source : Candidate_Sources.View) return S.Snapshot
   is
      Current : S.Snapshot :=
        (if Request.Scope = O.Candidate_Source then S.Prepare_Candidate (Item, Request) else S.Prepare (Item, Request));

      --  Keep a pristine reference through publication. Assess_Subject
      --  builds in its own disposable copy, where tools may rewrite locks.
      Reference : Workspaces.Workspace;

      function Bindings_Match return Boolean is
         Registered : constant Storage.Project_Info := Storage.Registry.Project (Item, Positive (Request.Project));
      begin
         return Registered.Enabled and then not Registered.Removed and then Registered.Path = Request.Project_Path
           and then (if Request.Scope = O.Registered_Source
                     then Operation_Inputs.Snapshot_Matches (Request, Value, Reference)
                     else Operation_Inputs.Match (Request, Value, Source));
      end Bindings_Match;

      procedure Capture_Reference is
      begin
         if Request.Scope = O.Registered_Source then
            Workspaces.Prepare (Reference, To_String (Request.Project_Path), "reference");
         end if;
      end Capture_Reference;

      function Assess_Owned return S.Snapshot is
         Owned_Fence : constant O.Fencing_Token := Current.Fence;
         protected Control is
            procedure Mark_Lost;
            function Lost return Boolean;
         private
            Ownership_Lost : Boolean := False;
         end Control;
         protected body Control is
            procedure Mark_Lost is
            begin
               Ownership_Lost := True;
            end Mark_Lost;
            function Lost return Boolean is (Ownership_Lost);
         end Control;
         task Heartbeat is
            entry Stop;
         end Heartbeat;
         task body Heartbeat is
         begin
            loop
               select
                  accept Stop;
                  exit;
               or
                  delay 10.0;
                  if not Control.Lost then
                     begin
                        declare
                           Renewed : constant S.Snapshot := S.Renew
                             (Item, Request.Operation, Worker, Owned_Fence);
                           pragma Unreferenced (Renewed);
                        begin
                           null;
                        end;
                     exception
                        when S.Operation_Busy => null;
                        when others => Control.Mark_Lost;  --  AQ: audited exception boundary
                     end;
                  end if;
               end select;
            end loop;
         end Heartbeat;
         Stopped : Boolean := False;

         procedure Stop_Heartbeat is
         begin
            if not Stopped then Heartbeat.Stop; Stopped := True; end if;
         end Stop_Heartbeat;

      begin
         Capture_Reference;
         if not Bindings_Match then
            Stop_Heartbeat;
            return S.Fail (Item, Request.Operation, Worker, Current.Fence, "immutable execution bindings changed");
         end if;
         if Current.State = O.Recovering then
            Current := S.Resume (Item, Request.Operation, Worker, Current.Fence);
         end if;
         declare
            Result : Types.Assessment :=
              (if Request.Scope = O.Candidate_Source then Checks.Assess_Candidate
                 (Natural (Request.Project), Source, Value)
               else Checks.Assess_Snapshot
                 (Natural (Request.Project), Workspaces.Path (Reference), To_String (Request.Project_Path), Value));
            Still_Bound : constant Boolean := Bindings_Match;
         begin
            Result.Id := Current.Run_Id;
            Stop_Heartbeat;
            if Control.Lost then raise S.Lease_Lost with "assessment heartbeat lost ownership"; end if;
            if not Still_Bound then
               return S.Fail (Item, Request.Operation, Worker, Current.Fence, "execution bindings drifted during work");
            end if;
            --  Publication writes and verifies the entire evidence set in
            --  one transaction. The heartbeat cannot renew inside that
            --  transaction. Reserve time while the original fence is live.
            Current := S.Renew (Item, Request.Operation, Worker, Owned_Fence, Seconds => 600);
            return S.Publish (Item, Request.Operation, Worker, Current.Fence, Result);
         end;
      exception
         when S.Lease_Lost => Stop_Heartbeat; raise;
         when Error : others =>  --  AQ: audited exception boundary
            Stop_Heartbeat;
            if Control.Lost then raise S.Lease_Lost with "assessment heartbeat lost ownership"; end if;
            declare
               Persisted : constant S.Snapshot := S.Lookup (Item, Request.Operation);
            begin
               if Persisted.Found and then O.Is_Terminal (Persisted.State) then return Persisted; end if;
            end;
            return S.Fail
              (Item, Request.Operation, Worker, Current.Fence,
               Operation_Journal.Failure_Reason
                 (Ada.Exceptions.Exception_Name (Error), Ada.Exceptions.Exception_Message (Error)));
      end Assess_Owned;
   begin
      if O.Is_Terminal (Current.State) then return Current; end if;
      Current := S.Claim (Item, Request.Operation, Worker);
      if O.Is_Terminal (Current.State) then return Current; end if;
      return Assess_Owned;
   end Execute_Subject;

   function Execute
     (Item : in out Storage.Store; Request : O.Assessment_Request; Worker : O.Worker_Id;
      Value : Policy.Quality_Policy) return S.Snapshot
   is
   begin
      if Request.Scope /= O.Registered_Source then
         raise O.Invalid_Request with "registered execution cannot accept candidate scope";
      end if;
      return Execute_Subject (Item, Request, Worker, Value, Candidate_Sources.No_Candidate);
   end Execute;

   function Execute_Candidate
     (Item : in out Storage.Store; Request : O.Assessment_Request; Worker : O.Worker_Id;
      Source : Candidate_Sources.View; Value : Policy.Quality_Policy) return S.Snapshot
   is
   begin
      if Request.Scope /= O.Candidate_Source or else Candidate_Sources.Identity (Source)'Length = 0 then
         raise O.Invalid_Request with "candidate execution requires an explicit candidate source subject";
      end if;
      return Execute_Subject (Item, Request, Worker, Value, Source);
   end Execute_Candidate;
end Ada_Quality.Operation_Execution;
