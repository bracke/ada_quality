with Ada.Containers.Ordered_Maps;
with Ada_Quality.Assessment_Operations;
with Ada_Quality.Operation_Journal;
with Ada_Quality.Operation_Records;
with Ada_Quality.Persistence;
with Ada_Quality.Resource_Limits;
with Database.Predicates;

package body Ada_Quality.Storage.Operation_Migrations is
   use Ada_Quality.Persistence;
   package C renames Ada_Quality.Operation_Records;
   package J renames Ada_Quality.Operation_Journal;

   procedure Add_Heads (Item : in out Store; Tx : in out Database.Transactions.Transaction) is
      Definitions, Events, Runs : Entity_Vectors.Vector;
      Metadata : Entity;
      package Positions is new Ada.Containers.Ordered_Maps (Positive, Positive);
      By_Run, By_Operation : Positions.Map;
      Rows_Read, Bytes_Read : Natural := 0;

      procedure Load (Table : Positive; Into : in out Entity_Vectors.Vector) is
         Cursor : Entity_Tables.Cursor;
      begin
         Require_OK (Entity_Tables.Scan (Tx, Item.DB, Item.Schemas (Table),
                     Database.Predicates.True_Predicate, Cursor), "load operation migration journal");
         while Entity_Tables.Has_Element (Cursor) loop
            declare
               Row : constant Entity := Entity_Tables.Element (Cursor);
               Bytes : constant Natural := S (Row.Kind)'Length + S (Row.State)'Length + S (Row.Payload)'Length;
            begin
               if Rows_Read >= Ada_Quality.Resource_Limits.Maximum_Database_Rows
                 or else Bytes > Ada_Quality.Resource_Limits.Maximum_Database_Text_Bytes - Bytes_Read
               then
                  raise Storage_Error with "operation migration exceeds its resource limits";
               end if;
               Rows_Read := Rows_Read + 1;
               Bytes_Read := Bytes_Read + Bytes;
               Into.Append (Row);
            end;
            Require_OK (Entity_Tables.Next (Tx, Item.DB, Item.Schemas (Table),
                        Database.Predicates.True_Predicate, Cursor), "advance operation migration journal");
         end loop;
      end Load;
   begin
      Load (Operations_Table, Definitions);
      Load (Operation_Events_Table, Events);
      Load (Assessments_Table, Runs);
      Require_OK (Entity_Tables.Find (Tx, Item.DB, Item.Schemas (Metadata_Table), 1, Metadata),
                  "read operation migration database identity");
      C.Validate_Preparations (Definitions, Events, Runs, Database_Identity (Metadata));
      for Index in Runs.First_Index .. Runs.Last_Index loop By_Run.Insert (Runs (Index).Id, Index); end loop;
      for Index in Events.First_Index .. Events.Last_Index loop
         By_Operation.Insert (Events (Index).Parent_Id, Index);
      end loop;
      for Definition of Definitions loop
         declare
            Request : Ada_Quality.Assessment_Operations.Assessment_Request;
            Run : Entity := Runs (By_Run (Definition.Parent_Id));
         begin
            if not C.Decode_Request (S (Definition.Payload), Request) then
               raise Storage_Error with "invalid operation request during migration";
            end if;
            declare
               Head : constant J.Head := J.Prepared
                 (Events (By_Operation (Definition.Id)), Definition.Id, Run.Id,
                  Ada_Quality.Assessment_Operations.Digest (Request));
            begin
               Run.Payload := WW (With_Field (S (Run.Payload), "operation_head", J.Encode (Head)));
               Require_OK (Entity_Tables.Update (Tx, Item.DB, Item.Schemas (Assessments_Table), Run),
                           "annotate operation allocation with its journal head");
            end;
         end;
      end loop;
   exception
      when C.Invalid_Persisted_Operation | J.Invalid_Journal =>
         raise Storage_Error with "legacy operation journal cannot be migrated";
   end Add_Heads;
end Ada_Quality.Storage.Operation_Migrations;
