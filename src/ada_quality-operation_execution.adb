with Ada.Strings.Unbounded;
with Ada_Quality.Checks;
with Ada_Quality.Operation_Inputs;
with Ada_Quality.Storage.Registry;
with Ada_Quality.Types;

package body Ada_Quality.Operation_Execution is
   use Ada.Strings.Unbounded;
   use type O.Operation_State;
   use type O.Validation_Code;
   package S renames Storage.Operations;

   function Bind_Request
     (Item : in out Storage.Store; Operation : O.Operation_Id; Project : Positive;
      Value : Policy.Quality_Policy; Attempt : String) return O.Assessment_Request
   is
      Registered : constant Storage.Project_Info := Storage.Registry.Project (Item, Project);
      Root : constant String := To_String (Registered.Path);
      Request : O.Assessment_Request;
   begin
      if not Registered.Enabled or else Registered.Removed then
         raise O.Invalid_Request with "assessment requires an enabled registered project";
      end if;
      Request.Operation := Operation;
      Request.Database_Identity := To_Unbounded_String (S.Database_Identity (Item));
      Request.Project := O.Project_Id (Project);
      Request.Project_Path := Registered.Path;
      Request.Source_Fingerprint := To_Unbounded_String (Checks.Source_Fingerprint (Root));
      Request.Policy_Fingerprint := To_Unbounded_String (Policy.Fingerprint (Value));
      Request.Toolchain_Fingerprint := To_Unbounded_String (Checks.Current_Toolchain_Fingerprint (Root));
      Request.Dependency_Fingerprint := To_Unbounded_String (Operation_Inputs.Dependencies (Root));
      Request.Profile_Fingerprint := To_Unbounded_String (Operation_Inputs.Profile (Value));
      Request.Attempt_Identity := To_Unbounded_String (Attempt);
      declare
         Validation : constant O.Validation_Result := O.Validate (Request);
      begin
         if Validation.Code /= O.Valid_Request then
            raise O.Invalid_Request with Validation.Code'Image & " in " & Validation.Field'Image;
         end if;
      end;
      return Request;
   end Bind_Request;

   function Execute
     (Item : in out Storage.Store; Request : O.Assessment_Request; Worker : O.Worker_Id;
      Value : Policy.Quality_Policy) return S.Snapshot
   is
      Current : S.Snapshot := S.Prepare (Item, Request);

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

         function Bindings_Match return Boolean is
            Registered : constant Storage.Project_Info := Storage.Registry.Project (Item, Positive (Request.Project));
         begin
            return Registered.Enabled and then not Registered.Removed and then Registered.Path = Request.Project_Path
              and then Operation_Inputs.Match (Request, Value);
         end Bindings_Match;
      begin
         if not Bindings_Match then
            Stop_Heartbeat;
            return S.Fail (Item, Request.Operation, Worker, Current.Fence, "immutable execution bindings changed");
         end if;
         if Current.State = O.Recovering then
            Current := S.Resume (Item, Request.Operation, Worker, Current.Fence);
         end if;
         declare
            Result : Types.Assessment := Checks.Assess
              (Natural (Request.Project), To_String (Request.Project_Path), Value, Coverage_Evidence_Enabled => True);
            Still_Bound : constant Boolean := Bindings_Match;
         begin
            Result.Id := Current.Run_Id;
            Stop_Heartbeat;
            if Control.Lost then raise S.Lease_Lost with "assessment heartbeat lost ownership"; end if;
            if not Still_Bound then
               return S.Fail (Item, Request.Operation, Worker, Current.Fence, "execution bindings drifted during work");
            end if;
            return S.Publish (Item, Request.Operation, Worker, Current.Fence, Result);
         end;
      exception
         when S.Lease_Lost => Stop_Heartbeat; raise;
         when others =>  --  AQ: audited exception boundary
            Stop_Heartbeat;
            if Control.Lost then raise S.Lease_Lost with "assessment heartbeat lost ownership"; end if;
            declare
               Persisted : constant S.Snapshot := S.Lookup (Item, Request.Operation);
            begin
               if Persisted.Found and then O.Is_Terminal (Persisted.State) then return Persisted; end if;
            end;
            return S.Fail (Item, Request.Operation, Worker, Current.Fence, "assessment execution raised an exception");
      end Assess_Owned;
   begin
      if O.Is_Terminal (Current.State) then return Current; end if;
      Current := S.Claim (Item, Request.Operation, Worker);
      if O.Is_Terminal (Current.State) then return Current; end if;
      return Assess_Owned;
   end Execute;
end Ada_Quality.Operation_Execution;
