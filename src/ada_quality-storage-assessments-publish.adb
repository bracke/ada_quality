separate (Ada_Quality.Storage.Assessments)
function Publish (Item : in out Store; Value : Assessment) return Positive is
   Run_Id : Positive := 1;
   Tx : Database.Transactions.Transaction;
begin
   if Value.Scope /= Ada_Quality.Assessment_Operations.Registered_Source then
      raise Storage_Error with "candidate evidence requires its fenced candidate operation";
   end if;
   if Value.Id /= 0 and then Ada_Quality.Storage.Operations.Is_Managed_Run (Item, Positive (Value.Id)) then
      raise Storage_Error with "operation-owned assessments require fenced operation publication";
   end if;
   if not Is_Publishable (Value) then
      raise Storage_Error with "assessment is not a complete valid terminal result set";
   end if;
   if Value.Id = 0 then
      declare
         Registered : constant Project_Info :=
           Ada_Quality.Storage.Registry.Project (Item, Positive (Value.Project_Id));
         pragma Unreferenced (Registered);
      begin
         null;
      end;
   end if;
   Run_Id := (if Value.Id = 0 then Next_Id (Item, Assessments_Table) else Positive (Value.Id));
   Database.Transactions.Begin_Write (Item.DB, Tx);
   Ada_Quality.Storage.Assessment_Publication.Write_Within (Item, Tx, Value, Run_Id);
   Trigger_Testing_Fault (Item, Assessment_Publication_Commit);
   Require_OK (Database.Transactions.Commit (Tx), "publish assessment");
   return Run_Id;
exception
   when others =>  --  AQ: audited exception boundary
      if Database.Transactions.Is_Active (Tx) then Database.Transactions.Rollback (Tx); end if;
      raise;
end Publish;
