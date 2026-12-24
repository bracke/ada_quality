with Ada.Directories;
with Ada.Strings.Fixed;
with Ada.Strings.Wide_Wide_Unbounded;
with Ada_Quality.Finding_Identity;
with Ada_Quality.Indicators;
with Ada_Quality.Persistence;
with Ada_Quality.Storage.Operation_Migrations;
with Database.Catalog;
with Database.Predicates;
with Database.Sessions;
with Database.Transactions;

package body Ada_Quality.Storage is
   use Ada.Strings.Unbounded;
   use Ada.Strings.Wide_Wide_Unbounded;
   use Ada_Quality.Persistence;
   use Ada_Quality.Types;

   Current_Schema_Version  : constant String :=
     Ada.Strings.Fixed.Trim (Positive'Image (Ada_Quality.Persistence.Current_Schema_Version), Ada.Strings.Both);
   function Measurement_State (Id : Indicator_Id; Kind : Value_Kind) return String is
      Registry : constant Ada_Quality.Indicators.Descriptor_Array := Ada_Quality.Indicators.Registry;
      Descriptor : constant Ada_Quality.Indicators.Indicator_Descriptor :=
        Registry (Id);
      function Trimmed (Value : Positive) return String is
        (Ada.Strings.Fixed.Trim (Positive'Image (Value), Ada.Strings.Both));
   begin
      return Value_Kind'Image (Kind) & ";indicator_version=" & Trimmed (Descriptor.Version) &
        ";method_version=" & Trimmed (Descriptor.Measurement_Version);
   end Measurement_State;

   procedure Trigger_Testing_Fault (Item : in out Store; Point : Testing_Fault_Point) is
   begin
      if Item.Next_Testing_Fault = Point then
         Item.Next_Testing_Fault := No_Testing_Fault;
         raise Storage_Error with "injected storage fault at " & Testing_Fault_Point'Image (Point);
      end if;
   end Trigger_Testing_Fault;

   procedure Initialize_Identifiers (Item : in out Store; Only : Natural := 0);

   procedure Require_OK (Status : Database.Status.Result; Context : String) is
   begin
      if not Database.Status.Is_Ok (Status) then
         raise Storage_Error with Context & ": " & Decode (To_Wide_Wide_String (Status.Message));
      end if;
   end Require_OK;

   procedure Register_Schemas (Item : in out Store) is
      Status : Database.Status.Result;
      Tx : Database.Transactions.Transaction;
   begin
      Database.Transactions.Begin_Write (Item.DB, Tx);
      for J in Item.Schemas'Range loop
         Item.Schemas (J) := New_Schema (Table_Name (J));
         Status := Entity_Tables.Register (Tx, Item.DB, Item.Schemas (J));
         Require_OK (Status, "register " & Decode (Table_Name (J)));
      end loop;

      Status := Entity_Tables.Insert
           (Tx, Item.DB, Item.Schemas (Metadata_Table),
            (Id => 1, Parent_Id => 0, Kind => WW ("schema_version"),
             State => WW ("database_id=" & New_Database_Identity),
             Payload => WW (Current_Schema_Version), Active => True));
      if not Database.Status.Is_Ok (Status) then
         Database.Transactions.Rollback (Tx);
         Require_OK (Status, "write schema metadata");
      end if;
      Trigger_Testing_Fault (Item, Schema_Creation_Commit);
      Require_OK (Database.Transactions.Commit (Tx), "commit schema metadata");
   exception
      when others =>  --  AQ: audited exception boundary
         if Database.Transactions.Is_Active (Tx) then Database.Transactions.Rollback (Tx); end if;
         raise;
   end Register_Schemas;

   procedure Load_Schemas
     (Item : in out Store; First : Positive := 1; Last : Positive := Legacy_Table_Count)
   is
      Status : Database.Status.Result;
   begin
      for J in First .. Last loop
         Status := Database.Catalog.Find_By_Name
           (Database.Catalog_State_Key (Item.DB), Table_Name (J), Item.Schemas (J));
         Require_OK (Status, "load " & Decode (Table_Name (J)));
      end loop;
   end Load_Schemas;

   procedure Migrate_Legacy_Assessments
     (Item : in out Store; Tx : in out Database.Transactions.Transaction) is
      Cursor : Entity_Tables.Cursor;
      Legacy : Entity_Vectors.Vector;
      Status : Database.Status.Result;
   begin
      Status := Entity_Tables.Scan
        (Tx, Item.DB, Item.Schemas (Assessments_Table), Database.Predicates.True_Predicate, Cursor);
      Require_OK (Status, "scan legacy assessments");
      while Entity_Tables.Has_Element (Cursor) loop
         Legacy.Append (Entity_Tables.Element (Cursor));
         Status := Entity_Tables.Next
           (Tx, Item.DB, Item.Schemas (Assessments_Table), Database.Predicates.True_Predicate, Cursor);
         Require_OK (Status, "advance legacy assessment scan");
      end loop;
      for Assessment_Row of Legacy loop
         declare
            Payload : constant String := S (Assessment_Row.Payload);
            Split   : constant Natural := Ada.Strings.Fixed.Index (Payload, "|");
            Updated : Entity := Assessment_Row;
         begin
            if Field (Payload, "source") = ""
              and then Split > Payload'First
              and then Split < Payload'Last
            then
               Updated.Payload := WW
                 (Assessment_Payload
                    (Payload (Payload'First .. Split - 1), Payload (Split + 1 .. Payload'Last), ""));
               Require_OK
                 (Entity_Tables.Update (Tx, Item.DB, Item.Schemas (Assessments_Table), Updated),
                  "migrate legacy assessment fingerprints");
            end if;
         end;
      end loop;
   end Migrate_Legacy_Assessments;

   procedure Migrate_Project_Tags
     (Item : in out Store; Tx : in out Database.Transactions.Transaction) is
      Cursor   : Entity_Tables.Cursor;
      Projects : Entity_Vectors.Vector;
      Status   : Database.Status.Result;
   begin
      Status := Entity_Tables.Scan
        (Tx, Item.DB, Item.Schemas (Projects_Table), Database.Predicates.True_Predicate, Cursor);
      Require_OK (Status, "scan projects for tag migration");
      while Entity_Tables.Has_Element (Cursor) loop
         Projects.Append (Entity_Tables.Element (Cursor));
         Status := Entity_Tables.Next
           (Tx, Item.DB, Item.Schemas (Projects_Table), Database.Predicates.True_Predicate, Cursor);
         Require_OK (Status, "advance project tag migration");
      end loop;
      for Project_Row of Projects loop
         declare
            Updated : Entity := Project_Row;
            Existing_Path, Existing_Tags : Unbounded_String;
         begin
            if not Decode_Project_Payload
              (S (Project_Row.Payload), Existing_Path, Existing_Tags)
            then
               Updated.Payload := WW (Project_Payload (S (Project_Row.Payload), ""));
            end if;
            Require_OK
              (Entity_Tables.Update (Tx, Item.DB, Item.Schemas (Projects_Table), Updated),
               "migrate project tags");
         end;
      end loop;
   end Migrate_Project_Tags;

   procedure Migrate_Measurement_Semantics
     (Item : in out Store; Tx : in out Database.Transactions.Transaction) is
      Cursor       : Entity_Tables.Cursor;
      Measurements : Entity_Vectors.Vector;
      Status       : Database.Status.Result;
   begin
      Status := Entity_Tables.Scan
        (Tx, Item.DB, Item.Schemas (Measurements_Table), Database.Predicates.True_Predicate, Cursor);
      Require_OK (Status, "scan legacy measurement semantics");
      while Entity_Tables.Has_Element (Cursor) loop
         Measurements.Append (Entity_Tables.Element (Cursor));
         Status := Entity_Tables.Next
           (Tx, Item.DB, Item.Schemas (Measurements_Table), Database.Predicates.True_Predicate, Cursor);
         Require_OK (Status, "advance legacy measurement semantics scan");
      end loop;
      for Measurement_Row of Measurements loop
         declare
            Existing  : constant String := S (Measurement_Row.State);
            Canonical : constant String := Measurement_Semantic_Identity (Existing);
            Updated   : Entity := Measurement_Row;
         begin
            if Ada.Strings.Fixed.Index (Existing, ";") = 0 then
               if Canonical = "" then
                  raise Storage_Error with
                    "legacy measurement has invalid semantics" & Positive'Image (Measurement_Row.Id);
               end if;
               Updated.State := WW (Canonical);
               Require_OK
                 (Entity_Tables.Update (Tx, Item.DB, Item.Schemas (Measurements_Table), Updated),
                  "migrate legacy measurement semantics");
            end if;
         end;
      end loop;
   end Migrate_Measurement_Semantics;

   procedure Migrate_Finding_Identities
     (Item : in out Store; Tx : in out Database.Transactions.Transaction) is
      Cursor   : Entity_Tables.Cursor;
      Findings : Entity_Vectors.Vector;
      Status   : Database.Status.Result;

      function Canonical_Suffix (Existing, Legacy_Base : String) return String is
         First : constant Natural := Legacy_Base'Length + Existing'First;
      begin
         if Existing = Legacy_Base then
            return "";
         elsif Existing'Length <= Legacy_Base'Length + 1
           or else Existing (Existing'First .. First - 1) /= Legacy_Base
           or else Existing (First) /= '#'
         then
            raise Storage_Error with "unsupported legacy finding identity";
         end if;
         declare
            Text  : constant String := Existing (First + 1 .. Existing'Last);
            Value : constant Positive := Positive'Value (Text);
            Image : constant String := Ada.Strings.Fixed.Trim (Positive'Image (Value), Ada.Strings.Both);
         begin
            if Value < 2 or else Image /= Text then
               raise Storage_Error with "invalid legacy finding identity suffix";
            end if;
            return "#" & Text;
         end;
      exception
         when Constraint_Error =>
            raise Storage_Error with "invalid legacy finding identity suffix";
      end Canonical_Suffix;
   begin
      Status := Entity_Tables.Scan
        (Tx, Item.DB, Item.Schemas (Findings_Table), Database.Predicates.True_Predicate, Cursor);
      Require_OK (Status, "scan legacy finding identities");
      while Entity_Tables.Has_Element (Cursor) loop
         Findings.Append (Entity_Tables.Element (Cursor));
         Status := Entity_Tables.Next
           (Tx, Item.DB, Item.Schemas (Findings_Table), Database.Predicates.True_Predicate, Cursor);
         Require_OK (Status, "advance legacy finding identity scan");
      end loop;
      for Finding_Row of Findings loop
         declare
            Value : Finding;
         begin
            if Decode_Finding_Payload (S (Finding_Row.Payload), Value)
              and then not Ada_Quality.Finding_Identity.Matches
                (S (Finding_Row.Kind), Value.Indicator, To_String (Value.Rule),
                 To_String (Value.Relative_Path), To_String (Value.Message))
            then
               declare
                  Existing : constant String := S (Finding_Row.Kind);
                  Legacy   : constant String :=
                    Image (Value.Indicator) & ":" & To_String (Value.Rule) & ":"
                    & To_String (Value.Relative_Path) & ":" & To_String (Value.Message);
                  Updated  : Entity := Finding_Row;
                  Occurrence : Positive := 1;
               begin
                  for Other_Row of Findings loop
                     if Other_Row.Parent_Id = Finding_Row.Parent_Id
                       and then Other_Row.Id < Finding_Row.Id
                     then
                        declare
                           Other : Finding;
                        begin
                           if Decode_Finding_Payload (S (Other_Row.Payload), Other)
                             and then Other.Indicator = Value.Indicator
                             and then Other.Rule = Value.Rule
                             and then Other.Relative_Path = Value.Relative_Path
                             and then Other.Message = Value.Message
                           then
                              Occurrence := Occurrence + 1;
                           end if;
                        end;
                     end if;
                  end loop;
                  declare
                     Validated_Legacy_Suffix : constant String := Canonical_Suffix (Existing, Legacy);
                     pragma Unreferenced (Validated_Legacy_Suffix);
                     Suffix : constant String :=
                       (if Occurrence = 1 then "" else "#" & Ada.Strings.Fixed.Trim
                          (Positive'Image (Occurrence), Ada.Strings.Both));
                  begin
                     Updated.Kind := WW
                       (Ada_Quality.Finding_Identity.Create
                          (Value.Indicator, To_String (Value.Rule), To_String (Value.Relative_Path),
                           To_String (Value.Message))
                        & Suffix);
                     Require_OK
                       (Entity_Tables.Update (Tx, Item.DB, Item.Schemas (Findings_Table), Updated),
                        "migrate legacy finding identity");
                  end;
               exception
                  when Storage_Error =>
                     raise Storage_Error with
                       "legacy finding identity cannot be migrated" & Positive'Image (Finding_Row.Id);
               end;
            end if;
         end;
      end loop;
   end Migrate_Finding_Identities;

   procedure Check_Migration_Inventory
     (Item : in out Store; Tx : in out Database.Transactions.Transaction; Legacy : Boolean)
   is
      Count : constant Natural := Database.Catalog.Table_Count (Database.Catalog_State_Key (Item.DB));
      Cursor : Entity_Tables.Cursor;
   begin
      if Legacy and then Count = Legacy_Table_Count then return; end if;
      if Count /= Logical_Table_Count then
         raise Storage_Error with "unsupported logical table inventory";
      end if;
      Load_Schemas (Item, Operations_Table, Logical_Table_Count);
      if Legacy then
         for J in Operations_Table .. Logical_Table_Count loop
            Require_OK (Entity_Tables.Scan (Tx, Item.DB, Item.Schemas (J),
                        Database.Predicates.True_Predicate, Cursor), "check legacy operation tables");
            if Entity_Tables.Has_Element (Cursor) then
               raise Storage_Error with "operation data is incompatible with legacy schema metadata";
            end if;
         end loop;
      end if;
   end Check_Migration_Inventory;

   procedure Migrate (Item : in out Store) is
      Tx     : Database.Transactions.Transaction;
      Row    : Entity;
      Status : Database.Status.Result;
   begin
      Database.Transactions.Begin_Write (Item.DB, Tx);
      Status := Entity_Tables.Find (Tx, Item.DB, Item.Schemas (Metadata_Table), 1, Row);
      Require_OK (Status, "read schema version for migration");
      if S (Row.Payload) = Current_Schema_Version then
         if not Metadata_Row_Is_Valid (Row) then
            Database.Transactions.Rollback (Tx);
            raise Storage_Error with "current schema metadata is malformed";
         end if;
         Check_Migration_Inventory (Item, Tx, Legacy => False);
         Require_OK (Database.Transactions.Commit (Tx), "complete schema version check");
      elsif S (Row.Payload) in "1" | "2" | "3" | "4" | "5" | "6" | "7" then
         if not Metadata_Row_Is_Valid (Row) then
            Database.Transactions.Rollback (Tx);
            raise Storage_Error with "legacy schema metadata is malformed";
         end if;
         Check_Migration_Inventory (Item, Tx, Legacy => S (Row.Payload) /= "7");
         if S (Row.Payload) = "1" then
            Migrate_Legacy_Assessments (Item, Tx);
         end if;
         --  Early schema-3 databases predate explicit measurement semantic versions. Bare canonical value kinds
         --  denote the original indicator and method contracts (v1/v1) and are normalized atomically here.
         if S (Row.Payload) not in "6" | "7" then
            Migrate_Measurement_Semantics (Item, Tx);
            --  Structured findings retain their exact authoritative identities.
            Migrate_Finding_Identities (Item, Tx);
            --  Preserve registered paths while introducing the legacy empty tag set.
            Migrate_Project_Tags (Item, Tx);
            Row.State := WW ("database_id=" & New_Database_Identity);
         end if;
         if S (Row.Payload) /= "7" then
            for J in Operations_Table .. Logical_Table_Count loop
               Item.Schemas (J) := New_Schema (Table_Name (J));
               Require_OK (Entity_Tables.Register (Tx, Item.DB, Item.Schemas (J)), "migrate operation schema");
            end loop;
         end if;
         Ada_Quality.Storage.Operation_Migrations.Add_Heads (Item, Tx);
         Row.Payload := WW (Current_Schema_Version);
         Status := Entity_Tables.Update (Tx, Item.DB, Item.Schemas (Metadata_Table), Row);
         Require_OK (Status, "migrate schema metadata to the current version");
         Trigger_Testing_Fault (Item, Schema_Migration_Commit);
         Require_OK (Database.Transactions.Commit (Tx), "commit schema migration");
      else
         Database.Transactions.Rollback (Tx);
         raise Storage_Error with "unsupported schema version: " & S (Row.Payload);
      end if;
   exception
      when others =>  --  AQ: audited exception boundary
         if Database.Transactions.Is_Active (Tx) then Database.Transactions.Rollback (Tx); end if;
         raise;
   end Migrate;

   procedure Open (Item : in out Store; Path : String; Create_If_Missing : Boolean := True) is
      Exists : constant Boolean := Ada.Directories.Exists (Path);
   begin
      if Length (Item.Detached_Identity) > 0 then raise Storage_Error with "assessment active"; end if;
      if Item.Opened then Close (Item); end if;
      Item.Location := To_Unbounded_String (Ada.Directories.Full_Name (Path));
      if Exists then
         Database.Open (Item.DB, Encode (Path));
      elsif Create_If_Missing then
         Database.Create (Item.DB, Encode (Path));
      else
         raise Storage_Error with "database not found: " & Path;
      end if;
      Require_OK (Database.Last_Result (Item.DB), "open database");
      Item.Opened := True;
      if Exists then
         Load_Schemas (Item);
         Migrate (Item);
      else
         Register_Schemas (Item);
      end if;
      Initialize_Identifiers (Item);
   exception
      when others =>  --  AQ: audited exception boundary
         if Database.Is_Open (Item.DB) then Database.Close (Item.DB); end if;
         Item.Opened := False;
         raise;
   end Open;

   procedure Reconnect (Item : in out Store; Path : String; Read_Only, Heartbeat : Boolean) is
   begin
      Database.Sessions.Open_Wait (Item.DB, Encode (Path), Read_Only, 120.0);
      Require_OK (Database.Last_Result (Item.DB), "reopen operation database");
      Item.Opened := True;
      Load_Schemas (Item, Last => Item.Schemas'Last);
      if not Read_Only then
         Initialize_Identifiers (Item, (if Heartbeat then Operation_Events_Table else 0));
      end if;
   exception
      when others =>  --  AQ: audited exception boundary
         if Database.Is_Open (Item.DB) then Database.Close (Item.DB); end if;
         Item.Opened := False;
         raise;
   end Reconnect;

   procedure Close (Item : in out Store) is
   begin
      if Item.Opened then
         Database.Close (Item.DB);
         Item.Opened := False;
      end if;
   end Close;

   function Is_Open (Item : Store) return Boolean is (Item.Opened);

   overriding procedure Finalize (Item : in out Store) is
   begin
      Close (Item);
   end Finalize;

   procedure Initialize_Identifiers (Item : in out Store; Only : Natural := 0) is
      Tx     : Database.Transactions.Transaction;
      Cursor : Entity_Tables.Cursor;
      Status : Database.Status.Result;
   begin
      Database.Transactions.Begin_Read (Item.DB, Tx);
      for Table in (if Only = 0 then Item.Schemas'First else Only) ..
        (if Only = 0 then Item.Schemas'Last else Only)
      loop
         declare
            Max_Id : Natural := 0;
         begin
            Status := Entity_Tables.Scan
              (Tx, Item.DB, Item.Schemas (Table), Database.Predicates.True_Predicate, Cursor);
            Require_OK (Status, "initialize table identifier");
            while Entity_Tables.Has_Element (Cursor) loop
               Max_Id := Natural'Max (Max_Id, Entity_Tables.Element (Cursor).Id);
               Status := Entity_Tables.Next
                 (Tx, Item.DB, Item.Schemas (Table), Database.Predicates.True_Predicate, Cursor);
               Require_OK (Status, "advance identifier initialization");
            end loop;
            if Max_Id = Positive'Last then
               raise Storage_Error with "identifier space exhausted for " & Decode (Table_Name (Table));
            end if;
            Item.Next_Identifiers (Table) := Max_Id + 1;
         end;
      end loop;
      Require_OK (Database.Transactions.Commit (Tx), "complete identifier initialization");
   exception
      when others =>  --  AQ: audited exception boundary
         if Database.Transactions.Is_Active (Tx) then Database.Transactions.Rollback (Tx); end if;
         raise;
   end Initialize_Identifiers;

   function Reserve_Ids
     (Item : in out Store; Table : Positive; Count : Natural) return Positive
   is
      Result : constant Positive := Item.Next_Identifiers (Table);
   begin
      if Count > Natural (Positive'Last - Result) then
         raise Storage_Error with "identifier space exhausted for " & Decode (Table_Name (Table));
      end if;
      --  The store owns an exclusive database lock, so reserving from this
      --  open-session high-water mark is collision-free. Failed transactions
      --  may leave harmless gaps but never reuse an identifier.
      Item.Next_Identifiers (Table) := Result + Count;
      return Result;
   end Reserve_Ids;

   function Next_Id (Item : in out Store; Table : Positive) return Positive is
   begin
      return Reserve_Ids (Item, Table, 1);
   end Next_Id;

   function Assessment_Status_Image (Value : Assessment_Status) return String is
   begin
      case Value is
         when Assessment_Running => return "running";
         when Assessment_Completed => return "completed";
         when Assessment_Invalid => return "invalid";
         when Assessment_Interrupted => return "interrupted";
      end case;
   end Assessment_Status_Image;

   procedure Testing_Set_Schema_Version (Item : in out Store; Version : Positive) is
      Row    : Entity;
      Tx     : Database.Transactions.Transaction;
      Status : Database.Status.Result;
   begin
      Database.Transactions.Begin_Write (Item.DB, Tx);
      Status := Entity_Tables.Find (Tx, Item.DB, Item.Schemas (Metadata_Table), 1, Row);
      Require_OK (Status, "read schema version for migration fixture");
      Row.Payload := WW (Ada.Strings.Fixed.Trim (Positive'Image (Version), Ada.Strings.Both));
      if Version in 1 .. 5 then
         Row.State := WW ("active");
      end if;
      Status := Entity_Tables.Update (Tx, Item.DB, Item.Schemas (Metadata_Table), Row);
      Require_OK (Status, "write schema version migration fixture");
      Require_OK (Database.Transactions.Commit (Tx), "commit schema version migration fixture");
   exception
      when others =>  --  AQ: audited exception boundary
         if Database.Transactions.Is_Active (Tx) then Database.Transactions.Rollback (Tx); end if;
         raise;
   end Testing_Set_Schema_Version;

   procedure Testing_Inject_Next_Fault (Item : in out Store; Point : Testing_Fault_Point) is
   begin
      Item.Next_Testing_Fault := Point;
   end Testing_Inject_Next_Fault;

   procedure Testing_Use_Legacy_Evidence (Item : in out Store; Enabled : Boolean) is
   begin
      Item.Legacy_Testing_Evidence := Enabled;
   end Testing_Use_Legacy_Evidence;

   procedure Find_Testing_Evidence
     (Item   : in out Store;
      Tx     : in out Database.Transactions.Transaction;
      Table  : Positive;
      Run_Id : Positive;
      Target : out Entity;
      Found  : out Boolean)
   is
      Cursor : Entity_Tables.Cursor;
      Status : Database.Status.Result;
   begin
      Found := False;
      Status := Entity_Tables.Scan
        (Tx, Item.DB, Item.Schemas (Table), Database.Predicates.True_Predicate, Cursor);
      Require_OK (Status, "scan rows to corrupt");
      while not Found and then Entity_Tables.Has_Element (Cursor) loop
         if Entity_Tables.Element (Cursor).Parent_Id = Run_Id then
            Target := Entity_Tables.Element (Cursor);
            Found := True;
         else
            Status := Entity_Tables.Next
              (Tx, Item.DB, Item.Schemas (Table), Database.Predicates.True_Predicate, Cursor);
            Require_OK (Status, "advance rows to corrupt");
         end if;
      end loop;
   end Find_Testing_Evidence;

   function Testing_Corruption_Table (Kind : Testing_Corruption) return Positive is
     (case Kind is
         when Duplicate_Result | Missing_Result | Inconsistent_Result | Contradictory_Result_Active |
           Nonterminal_Result | Noncanonical_Result | Noncanonical_Indicator =>
            Indicator_Results_Table,
         when Invalid_Measurement | Contradictory_Measurement_Active | Noncanonical_Measurement |
           Missing_Measurement_Semantics | Noncanonical_Measurement_Semantics => Measurements_Table,
         when Duplicate_Finding | Malformed_Finding | Noncanonical_Finding | Inactive_Finding |
           Mismatched_Finding | Legacy_Finding_Identity => Findings_Table,
         when Malformed_Execution | Noncanonical_Execution => Executions_Table,
         when Invalid_Run_State | Unsupported_Evidence_Format | Malformed_Run_Timestamp |
           Incomplete_Run_Timestamps | Orphaned_Run_Finish | Inverted_Run_Timestamps =>
            Assessments_Table,
         when Missing_Terminal_Event => Events_Table,
         when Malformed_Metadata | Extra_Metadata => Metadata_Table);

   procedure Testing_Corrupt
     (Item : in out Store; Run_Id : Positive; Kind : Testing_Corruption) is separate;
end Ada_Quality.Storage;
