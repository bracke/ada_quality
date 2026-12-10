separate (Ada_Quality.Storage.Operations.Testing)
procedure Check_Durable_Leases (Item : in out S.Store; Request : O.Assessment_Request; Path : String) is
   use type O.Lease_Instant;
   use type O.Worker_Id;
   use Ada_Quality.Types;
   First, Second : O.Worker_Id;
   State : Snapshot := Prepare (Item, Request);
   Original_Run : constant Natural := State.Run_Id;
   Refused : Boolean := False;

   procedure Reject_Stale is
      Before : constant Snapshot := Lookup (Item, Request.Operation);
   begin
      Refused := False;
      begin
         State := Renew (Item, Request.Operation, First, 1);
      exception
         when Lease_Lost => Refused := True;
      end;
      Assert (Refused and then Lookup (Item, Request.Operation).Fence = Before.Fence,
              "stale holder renewed or changed the durable fence");
   end Reject_Stale;

   procedure Check_Claim_And_Renew is
      Deadline : O.Lease_Instant;
   begin
      State := Claim (Item, Request.Operation, First);
      Assert (State.State = O.Running and then State.Fence = 1 and then State.Worker = First
              and then State.Lease_Expires_At > 0, "claim did not establish first durable ownership");
      Deadline := State.Lease_Expires_At;
      State := Renew (Item, Request.Operation, First, State.Fence, 120);
      Assert (State.Fence = 1 and then State.Lease_Expires_At > Deadline, "renewal changed fence or lost extension");
      Refused := False;
      begin
         State := Claim (Item, Request.Operation, Second);
      exception
         when Operation_Busy => Refused := True;
      end;
      Assert (Refused, "second worker acquired a live operation");
      Refused := False;
      begin
         State := Renew (Item, Request.Operation, First, 2);
      exception
         when Lease_Lost => Refused := True;
      end;
      Assert (Refused, "fabricated fence renewed a live operation");
      F.Inject_Next_Fault (Item, F.Assessment_Recovery);
      Refused := False;
      begin
         State := Interrupt (Item, Request.Operation, First, 1, "rollback fixture");
      exception
         when S.Storage_Error => Refused := True;
      end;
      S.Close (Item);
      S.Open (Item, Path, Create_If_Missing => False);
      State := Lookup (Item, Request.Operation);
      Assert (Refused and then State.State = O.Running and then State.Fence = 1
              and then State.Lease_Expires_At > Deadline, "failed transition retained a partial journal append");
   end Check_Claim_And_Renew;

   procedure Check_Recovery is
   begin
      State := Interrupt (Item, Request.Operation, First, 1, "worker shutdown");
      Assert (State.State = O.Interrupted and then State.Fence = 1 and then not O.Is_Present (State.Worker),
              "interruption discarded fence or retained ownership");
      S.Close (Item);
      S.Open (Item, Path, Create_If_Missing => False);
      State := Claim (Item, Request.Operation, Second);
      Assert (State.State = O.Recovering and then State.Fence = 2 and then State.Run_Id = Original_Run,
              "recovery failed to fence the previous holder or allocated another run");
      Reject_Stale;
      State := Resume (Item, Request.Operation, Second, 2);
      Assert (State.State = O.Running and then State.Fence = 2, "recovery did not resume under its existing fence");
      State := Cancel (Item, Request.Operation, Second, 2, "explicit caller cancellation");
      Assert (State.State = O.Cancelled and then State.Fence = 2 and then not O.Is_Present (State.Worker),
              "cancellation retained ownership or discarded its fence");
      I.Check (Item);
      State := Claim (Item, Request.Operation, First);
      Assert (State.State = O.Cancelled and then State.Run_Id = Original_Run,
              "terminal replay acquired or allocated new execution");
      Reject_Stale;
   end Check_Recovery;

   procedure Check_Expiry is
      Other : O.Assessment_Request := Request;
   begin
      Assert (O.Parse_Operation_Id ("qm:durable:expiry", Other.Operation), "expiry identity");
      State := Prepare (Item, Other);
      State := Claim (Item, Other.Operation, First, 1);
      delay 1.1;
      Refused := False;
      begin
         State := Renew (Item, Other.Operation, First, 1);
      exception
         when Lease_Lost => Refused := True;
      end;
      Assert (Refused, "expired worker renewed its own lease");
      State := Claim (Item, Other.Operation, Second);
      Assert (State.State = O.Recovering and then State.Fence = 2, "expiry did not fence and reconcile ownership");
      State := Fail (Item, Other.Operation, Second, 2, "reconciled execution failure");
      Assert (State.State = O.Failed, "execution failure did not retain terminal evidence");
      I.Check (Item);
   end Check_Expiry;

   procedure Check_Publication is
      Other : O.Assessment_Request := Request;
      Value : Assessment;
   begin
      Assert (O.Parse_Operation_Id ("qm:durable:publication", Other.Operation), "publication identity");
      State := Prepare (Item, Other);
      State := Claim (Item, Other.Operation, First);
      Value.Id := State.Run_Id;
      Value.Project_Id := Natural (Other.Project);
      Value.Project_Path := Other.Project_Path;
      Value.Source_Fingerprint := Other.Source_Fingerprint;
      Value.Policy_Fingerprint := Other.Policy_Fingerprint;
      Value.Toolchain_Fingerprint := Other.Toolchain_Fingerprint;
      Value.Status := Assessment_Completed;
      for Indicator in Indicator_Id loop
         Value.Results.Append
           (Indicator_Result'(Indicator => Indicator, Execution => Succeeded, Compliance => Pass,
            Applicable => True, Summary => To_Unbounded_String ("pass"), Evidence => To_Unbounded_String ("test"),
            Measurement => (Kind => Boolean_Value, Boolean_Data => True), Findings => <>));
      end loop;
      Value.Toolchain_Fingerprint := To_Unbounded_String ("wrong-toolchain");
      Refused := False;
      begin
         State := Publish (Item, Other.Operation, First, 1, Value);
      exception
         when Operation_Conflict => Refused := True;
      end;
      Assert (Refused and then Lookup (Item, Other.Operation).State = O.Running,
              "conflicting publication mutated operation state");
      Value.Toolchain_Fingerprint := Other.Toolchain_Fingerprint;
      R.Set_Enabled (Item, Positive (Other.Project), False);
      Refused := False;
      begin
         State := Publish (Item, Other.Operation, First, 1, Value);
      exception
         when S.Storage_Error => Refused := True;
      end;
      Assert (Refused and then Lookup (Item, Other.Operation).State = O.Running,
              "publication ignored the active registry binding inside its transaction");
      R.Set_Enabled (Item, Positive (Other.Project), True);
      F.Inject_Next_Fault (Item, F.Assessment_Publication);
      Refused := False;
      begin
         State := Publish (Item, Other.Operation, First, 1, Value);
      exception
         when S.Storage_Error => Refused := True;
      end;
      Assert (Refused and then Lookup (Item, Other.Operation).State = O.Running,
              "publication rollback retained partial terminal evidence");
      F.Inject_Next_Fault (Item, F.Assessment_Publication_Response);
      Refused := False;
      begin
         State := Publish (Item, Other.Operation, First, 1, Value);
      exception
         when Error : S.Storage_Error =>
            Refused := Ada.Strings.Fixed.Index
              (Ada.Exceptions.Exception_Message (Error), "OPERATION_PUBLICATION_RESPONSE") > 0;
      end;
      Assert (Refused, "publication did not lose its response after the durable commit");
      S.Close (Item);
      S.Open (Item, Path, Create_If_Missing => False);
      State := Lookup (Item, Other.Operation);
      Assert (State.State = O.Completed and then State.Fence = 1, "publication did not complete under its fence");
      I.Check (Item);
      S.Close (Item);
      S.Open (Item, Path, Create_If_Missing => False);
      State := Prepare (Item, Other);
      Assert (State.State = O.Completed and then State.Run_Id = Value.Id and then not State.Created,
              "lost publication response allocated or re-executed another run");
      A.Add_Alias (Item, Positive (Value.Id), "operation-publication");
      State := Lookup (Item, Other.Operation);
      Assert (State.State = O.Completed and then State.Run_Id = Value.Id,
              "append-only alias metadata invalidated immutable assessment evidence");
      I.Check (Item);
   end Check_Publication;

   procedure Check_Missing_Tail is
      package J renames Ada_Quality.Operation_Journal;
      Tx : Database.Transactions.Transaction;
      Run, Event : P.Entity;
      Head : J.Head;
      Other : O.Assessment_Request := Request;
   begin
      Assert (O.Parse_Operation_Id ("qm:durable:publication", Other.Operation), "tail fixture identity");
      State := Lookup (Item, Other.Operation);
      Database.Transactions.Begin_Write (Item.DB, Tx);
      Require_OK (P.Entity_Tables.Find (Tx, Item.DB, Item.Schemas (P.Assessments_Table), State.Run_Id, Run),
                  "read redundant tail fixture head");
      Assert (J.Decode (P.Field (P.S (Run.Payload), "operation_head"), Head), "decode tail fixture head");
      Require_OK (P.Entity_Tables.Find
        (Tx, Item.DB, Item.Schemas (P.Operation_Events_Table), Head.Last_Event, Event), "retain fixture tail event");
      Require_OK (P.Entity_Tables.Delete
        (Tx, Item.DB, Item.Schemas (P.Operation_Events_Table), Head.Last_Event), "remove terminal fixture event");
      Require_OK (Database.Transactions.Commit (Tx), "commit deliberate missing-tail corruption");
      Refused := False;
      begin
         State := Lookup (Item, Other.Operation);
      exception
         when S.Storage_Error => Refused := True;
      end;
      Assert (Refused, "missing journal tail silently reset operation authority");
      Refused := False;
      begin
         I.Check (Item);
      exception
         when S.Storage_Error => Refused := True;
      end;
      Assert (Refused, "integrity accepted terminal evidence whose operation tail was removed");
      Database.Transactions.Begin_Write (Item.DB, Tx);
      Require_OK (P.Entity_Tables.Insert (Tx, Item.DB, Item.Schemas (P.Operation_Events_Table), Event),
                  "restore exact fixture tail event");
      Require_OK (Database.Transactions.Commit (Tx), "restore undamaged operation journal");
      I.Check (Item);
   exception
      when others =>  --  AQ: audited exception boundary
         if Database.Transactions.Is_Active (Tx) then Database.Transactions.Rollback (Tx); end if;
         raise;
   end Check_Missing_Tail;
begin
   Assert (O.Parse_Worker_Id ("worker-first", First) and then O.Parse_Worker_Id ("worker-second", Second),
           "parse independent workers");
   Check_Claim_And_Renew;
   Check_Recovery;
   Check_Expiry;
   Check_Publication;
   Check_Missing_Tail;
end Check_Durable_Leases;
