separate (Ada_Quality.Storage.Operations.Testing)
procedure Check_Preparation_Migration (Item : in out S.Store; Path : String) is
   Tx : Database.Transactions.Transaction;
   Cursor : P.Entity_Tables.Cursor;
   Rows : P.Entity_Vectors.Vector;
   Original_Identity : constant String := Database_Identity (Item);
   Count : Natural := 0;
   Refused : Boolean := False;

   procedure Check_Old_Rows is
      Metadata : P.Entity;
   begin
      Database.Transactions.Begin_Read (Item.DB, Tx);
      Require_OK (P.Entity_Tables.Find (Tx, Item.DB, Item.Schemas (P.Metadata_Table), 1, Metadata),
                  "inspect prepared schema-7 migration rollback");
      Assert (P.S (Metadata.Payload) = "7" and then P.Database_Identity (Metadata) = Original_Identity,
              "failed prepared migration changed schema metadata or database identity");
      for Expected of Rows loop
         declare
            Actual : P.Entity;
            use type P.Entity;
         begin
            Require_OK (P.Entity_Tables.Find (Tx, Item.DB, Item.Schemas (P.Assessments_Table), Expected.Id, Actual),
                        "inspect rolled-back prepared allocation");
            Assert (Actual = Expected, "failed prepared migration retained a partial redundant head");
         end;
      end loop;
      Require_OK (Database.Transactions.Commit (Tx), "complete prepared migration rollback inspection");
   end Check_Old_Rows;
begin
   --  Reconstruct the genuine schema-7 allocation format. Immutable operation and initial-event bytes are unchanged.
   Database.Transactions.Begin_Write (Item.DB, Tx);
   Require_OK (P.Entity_Tables.Scan (Tx, Item.DB, Item.Schemas (P.Assessments_Table),
               Database.Predicates.True_Predicate, Cursor), "load prepared allocations for schema-7 fixture");
   while P.Entity_Tables.Has_Element (Cursor) loop
      declare
         Row : P.Entity := P.Entity_Tables.Element (Cursor);
         Data : P.Assessment_Payload_Data;
      begin
         Assert (P.Decode_Assessment_Payload (P.S (Row.Payload), Data), "decode original allocation");
         if Length (Data.Operation_Head) > 0 then
            Count := Count + 1;
            Row.Payload := P.WW (P.Assessment_Payload
              (To_String (Data.Source_Fingerprint), To_String (Data.Policy_Fingerprint),
               To_String (Data.Toolchain_Fingerprint), P.Field (P.S (Row.Payload), "started_at"),
               P.Field (P.S (Row.Payload), "finished_at"), Data.Lossless));
         end if;
         Rows.Append (Row);
      end;
      Require_OK (P.Entity_Tables.Next (Tx, Item.DB, Item.Schemas (P.Assessments_Table),
                  Database.Predicates.True_Predicate, Cursor), "advance prepared migration fixture scan");
   end loop;
   for Row of Rows loop
      Require_OK (P.Entity_Tables.Update (Tx, Item.DB, Item.Schemas (P.Assessments_Table), Row),
                  "restore schema-7 prepared allocation format");
   end loop;
   Require_OK (Database.Transactions.Commit (Tx), "commit schema-7 allocation fixture");
   Assert (Count > 0, "prepared migration fixture has no operations");
   F.Set_Schema_Version (Item, 7);
   S.Close (Item);
   F.Inject_Next_Fault (Item, F.Schema_Migration);
   begin
      S.Open (Item, Path, Create_If_Missing => False);
   exception
      when S.Storage_Error => Refused := True;
   end;
   Assert (Refused and then not S.Is_Open (Item), "prepared migration did not stop at commit fault");
   --  Raw open bypasses automatic migration solely to inspect the failed transaction's unchanged bytes.
   Database.Open (Item.DB, P.Encode (Path));
   Require_OK (Database.Last_Result (Item.DB), "inspect prepared migration database");
   Check_Old_Rows;
   Database.Close (Item.DB);
   S.Open (Item, Path, Create_If_Missing => False);
   Assert (I.Schema_Version (Item) = 8 and then Database_Identity (Item) = Original_Identity,
           "schema-7 migration changed its authoritative database identity");
   I.Check (Item);
exception
   when others =>  --  AQ: audited exception boundary
      if Database.Transactions.Is_Active (Tx) then Database.Transactions.Rollback (Tx); end if;
      raise;
end Check_Preparation_Migration;
