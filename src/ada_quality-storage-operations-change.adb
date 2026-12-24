separate (Ada_Quality.Storage.Operations)
function Change
  (Item : in out Store; Operation : O.Operation_Id; Worker : O.Worker_Id; Fence : O.Fencing_Token;
   Action : Mutation; Seconds : Lease_Seconds := 60; Reason : String := "";
   Value : Types.Assessment := (others => <>)) return Snapshot
is
   Guard : Operation_Guard (Item.Operation_Control'Access, Action = Extend);
   pragma Unreferenced (Guard);
   Tx : Database.Transactions.Transaction;
   Current : Snapshot;
   Run : Entity;
   Head : J.Head;
   Now : O.Lease_Instant;
   Commit_Deadline : O.Lease_Instant := 0;

   function Clock return O.Lease_Instant is
      use type Interfaces.C.long_long;
      Nanoseconds : constant Interfaces.C.long_long :=
        Ada.Calendar.Conversions.To_Unix_Nano_Time (Ada.Calendar.Clock);
   begin
      if Nanoseconds <= 0 then raise Lease_Lost with "UTC clock precedes the lease epoch"; end if;
      return O.Lease_Instant (Nanoseconds / 1_000_000);
   end Clock;

   function Deadline return O.Lease_Instant is
      Period : constant O.Lease_Instant := O.Lease_Instant (Seconds) * 1_000;
   begin
      if Now > O.Lease_Instant'Last - Period then raise Lease_Lost with "lease clock overflow"; end if;
      return Now + Period;
   end Deadline;

   procedure Append
     (Into : O.Operation_State; Until_Time : O.Lease_Instant := 0; Why : String := "";
      Outcome : J.Evidence_Digest := J.No_Evidence; Renewal : Boolean := False)
   is
      Event : constant Entity := J.Make_Event
        (Head, Next_Id (Item, Operation_Events_Table), Head.Operation, Head.Run, Head.Request,
         Into, Worker, Now, Until_Time, Why, Outcome, Renewal);
   begin
      Head := J.Apply (Head, Event, Head.Operation, Head.Run, Head.Request);
      Require_OK (Entity_Tables.Insert (Tx, Item.DB, Item.Schemas (Operation_Events_Table), Event),
                  "append fenced operation event");
      Run.Payload := WW (With_Field (S (Run.Payload), "operation_head", J.Encode (Head)));
      Require_OK (Entity_Tables.Update (Tx, Item.DB, Item.Schemas (Assessments_Table), Run),
                  "advance redundant operation head");
   end Append;

   procedure Require_Ownership is
   begin
      if not O.Is_Current_Fence (Head.Fence, Fence) or else Worker /= Head.Owner
        or else Head.State not in O.Running | O.Recovering or else Now >= Head.Until_Time
      then
         raise Lease_Lost with "operation worker does not own the current live fence";
      end if;
      Commit_Deadline := Head.Until_Time;
   end Require_Ownership;

   procedure Acquire_Lease is
   begin
      if Head.State in O.Running | O.Recovering then
         if Now < Head.Until_Time then
            raise Operation_Busy with "operation has a live lease";
         end if;
         Append (O.Interrupted, Why => "lease_expired");
      end if;
      case Head.State is
         when O.Prepared => Append (O.Running, Deadline);
         when O.Interrupted => Append (O.Recovering, Deadline);
         when others => raise Lease_Lost with "operation cannot acquire ownership in its current state";
      end case;
      Commit_Deadline := Head.Until_Time;
   end Acquire_Lease;

   function Outcome return J.Evidence_Digest is
      Children : V.Child_Tables;
      Rows_Read, Bytes_Read : Natural := 0;
      Cursor : Entity_Tables.Cursor;
   begin
      for Table in Children'Range loop
         Require_OK (Entity_Tables.Scan (Tx, Item.DB, Item.Schemas (Table),
                     Database.Predicates.True_Predicate, Cursor), "load terminal operation evidence");
         while Entity_Tables.Has_Element (Cursor) loop
            declare
               Row : constant Entity := Entity_Tables.Element (Cursor);
               Bytes : constant Natural := S (Row.Kind)'Length + S (Row.State)'Length + S (Row.Payload)'Length;
            begin
               if Rows_Read >= Ada_Quality.Resource_Limits.Maximum_Database_Rows
                 or else Bytes > Ada_Quality.Resource_Limits.Maximum_Database_Text_Bytes - Bytes_Read
               then
                  raise Storage_Error with "terminal operation evidence exceeds resource limits";
               end if;
               Rows_Read := Rows_Read + 1;
               Bytes_Read := Bytes_Read + Bytes;
               if Row.Parent_Id = Run.Id then Children (Table).Append (Row); end if;
            end;
            Require_OK (Entity_Tables.Next (Tx, Item.DB, Item.Schemas (Table),
                        Database.Predicates.True_Predicate, Cursor), "advance terminal operation evidence");
         end loop;
      end loop;
      return V.Outcome_For (Run, Children, Head);
   end Outcome;

   procedure Retain_Interruption is
   begin
      Run.State := WW ("interrupted");
      Run.Active := False;
      Run.Payload := WW (Assessment_Payload
        (To_String (Current.Request.Source_Fingerprint), To_String (Current.Request.Policy_Fingerprint), "",
         Started_At => Field (S (Run.Payload), "started_at"), Finished_At => UTC_Now));
      Require_OK (Entity_Tables.Update (Tx, Item.DB, Item.Schemas (Assessments_Table), Run),
                  "retain terminal operation interruption");
      Require_OK (Entity_Tables.Insert
        (Tx, Item.DB, Item.Schemas (Events_Table),
         (Id => Next_Id (Item, Events_Table), Parent_Id => Run.Id, Kind => WW ("interrupted"),
          State => WW ("interrupted"), Payload => WW (Reason), Active => True)), "retain interruption event");
   end Retain_Interruption;

   procedure End_Without_Result is
   begin
      if Head.State in O.Prepared | O.Interrupted and then Action = Cancel_Work then
         if Fence /= Head.Fence then raise Lease_Lost with "cancellation presents an obsolete fence"; end if;
      else
         Require_Ownership;
      end if;
      Retain_Interruption;
      Append ((if Action = Cancel_Work then O.Cancelled else O.Failed), Why => Reason, Outcome => Outcome);
   end End_Without_Result;

   procedure Publish_Result is
   begin
      Require_Ownership;
      Check_Project (Item, Tx, Current.Request);
      if Value.Id /= Run.Id or else Value.Project_Id /= Natural (Current.Request.Project)
        or else Value.Project_Path /= Current.Request.Project_Path
        or else Value.Source_Fingerprint /= Current.Request.Source_Fingerprint
        or else Value.Policy_Fingerprint /= Current.Request.Policy_Fingerprint
        or else Value.Toolchain_Fingerprint /= Current.Request.Toolchain_Fingerprint
        or else Value.Scope /= Current.Request.Scope
        or else Value.Scope_Identity /= Current.Request.Scope_Identity
        or else Value.Candidate_Manifest /= Current.Request.Candidate_Manifest
      then
         raise Operation_Conflict with "assessment does not match the operation's exact immutable bindings";
      end if;
      Assessment_Publication.Write_Within (Item, Tx, Value, Run.Id);
      Require_OK (Entity_Tables.Find (Tx, Item.DB, Item.Schemas (Assessments_Table), Run.Id, Run),
                  "read persisted assessment publication");
      Append ((if Value.Status = Types.Assessment_Completed then O.Completed else O.Failed),
              Why => (if Value.Status = Types.Assessment_Completed then "" else "assessment_invalid"),
              Outcome => Outcome);
   end Publish_Result;

   procedure Mutate is
   begin
      case Action is
         when Acquire => Acquire_Lease;
         when Extend =>
            Require_Ownership;
            if Deadline > Head.Until_Time then
               Append (Head.State, Deadline, Renewal => True);
               Commit_Deadline := Head.Until_Time;
            end if;
         when Restart =>
            Require_Ownership;
            if Head.State = O.Recovering then Append (O.Running, Head.Until_Time); end if;
         when Relinquish => Require_Ownership; Append (O.Interrupted, Why => Reason);
         when Cancel_Work | Fail_Work => End_Without_Result;
         when Publish_Work => Publish_Result;
      end case;
   end Mutate;

   procedure Check_Commit_Clock is
      Final_Time : constant O.Lease_Instant := Clock;
   begin
      if Final_Time < Now or else (Commit_Deadline /= 0 and then Final_Time >= Commit_Deadline) then
         raise Lease_Lost with "lease expired or UTC clock regressed before commit";
      end if;
   end Check_Commit_Clock;
begin
   if not O.Is_Present (Operation) or else not O.Is_Present (Worker) then raise O.Invalid_Request; end if;
   if Action = Extend and then Length (Item.Detached_Identity) > 0 then
      declare
         Writer : Store;
         Updated : Snapshot;
      begin
         Connect (Writer, To_String (Item.Location), To_String (Item.Detached_Identity), False, True);
         Updated := Change (Writer, Operation, Worker, Fence, Extend, Seconds);
         Close (Writer);
         Require_OK (Database.Last_Result (Writer.DB), "release heartbeat writer");
         return Updated;
      end;
   end if;
   if not Item.Opened then raise Storage_Error with "database is not open"; end if;
   begin
      Database.Transactions.Begin_Write (Item.DB, Tx);
      Current := Find (Item, Tx, C.Image (C.Key_For (Identity (Item, Tx), Operation)));
      if not Current.Found then raise Operation_Conflict with "assessment operation does not exist"; end if;
      if O.Is_Terminal (Current.State) and then Action = Acquire then
         Require_OK (Database.Transactions.Commit (Tx), "adopt terminal operation replay");
         return Current;
      end if;
      Require_OK (Entity_Tables.Find (Tx, Item.DB, Item.Schemas (Assessments_Table), Current.Run_Id, Run),
                  "read fenced operation allocation");
      if not J.Decode (Field (S (Run.Payload), "operation_head"), Head) then
         raise Storage_Error with "invalid fenced operation head";
      end if;
      Now := Clock;
      if Now < Head.At_Time then raise Lease_Lost with "UTC clock regressed behind durable ownership"; end if;
      Mutate;
      Check_Commit_Clock;
      Trigger_Testing_Fault
        (Item, (if Action = Publish_Work then Assessment_Publication_Commit else Assessment_Recovery_Commit));
      Require_OK (Database.Transactions.Commit (Tx), "commit fenced operation change");
      if Action = Publish_Work then Trigger_Testing_Fault (Item, Operation_Publication_Response); end if;
      Current.Created := False;
      Current.State := Head.State;
      Current.Fence := Head.Fence;
      Current.Worker := Head.Owner;
      Current.Lease_Expires_At := Head.Until_Time;
      return Current;
   exception
      when others =>  --  AQ: audited exception boundary
         if Database.Transactions.Is_Active (Tx) then Database.Transactions.Rollback (Tx); end if;
         raise;
   end;
end Change;
